import Foundation

// WHY: Claude Code scrolls a message that is taller than its box, so one screen shows only a part. Its rules count the hidden
// rows, so every screen says exactly which rows it shows. Reading starts at the end and walks up, because a key pressed
// too often at the end does nothing, while one at the top would leave the message for an older one.
@MainActor
public enum PagedDraft {
    public static func read(_ screen: String, in terminal: any DraftTerminal) async -> WritingDraft? {
        guard let first = WritingDraft.page(ofTerminalScreen: screen), first.total <= 300 else {
            guard let first = WritingDraft.codexPage(ofTerminalScreen: screen) else { return nil }
            let draft = await codexRows(in: terminal).map { WritingDraft(rows: $0, width: first.width, isClaude: false) }
            if draft == nil { _ = await codexEnd(in: terminal) }
            // WHY: Words around an image are replaced piece by piece, and each piece is checked on one screen.
            return draft?.hasMarkers == true ? nil : draft
        }
        let draft = await rows(like: first, in: terminal).map { WritingDraft(rows: $0, width: first.width) }
        // WHY: A reading that stopped halfway must not leave the caret in the middle of the message.
        if draft == nil { _ = await toEnd(first.total, in: terminal) }
        return draft
    }

    private static func rows(like first: WritingDraft.Page, in terminal: any DraftTerminal) async -> [String]? {
        let total = first.total
        var rows = [String?](repeating: nil, count: total)
        // WHY: A window that changed its size wraps the rows differently, and rows of two layouts must not be mixed.
        func page(_ isNext: (WritingDraft.Page) -> Bool) async -> WritingDraft.Page? {
            for _ in 0..<30 {
                if let text = await terminal.screen(), let page = WritingDraft.page(ofTerminalScreen: text), page.total == total, page.width == first.width,
                   isNext(page) { return page }
                await terminal.pause()
            }
            return nil
        }
        func keep(_ page: WritingDraft.Page) -> Bool {
            for (index, row) in page.rows.enumerated() {
                guard rows[page.above + index] ?? row == row else { return false }
                rows[page.above + index] = row
            }
            return true
        }
        // WHY: The box scrolls only when the caret leaves it, so the caret has to go to the row that should come into view.
        // It starts in the last row, and one step is one row, so it can never pass the first row.
        guard await toEnd(total, in: terminal), var now = await page({ $0.below == 0 }) else { return nil }
        // WHY: Claude Code keeps the caret near the middle of the box. The first step shows where, and later steps go as far
        // as they can without leaving a row unseen. A row that is missed anyway makes the whole reading fail.
        var caret = total - 1, place = now.rows.count - 1
        while keep(now), now.above > 0 {
            let above = now.above, goal = max(0, min(above - 1, above - now.rows.count + place))
            guard await terminal.press(.up, caret - goal), let next = await page({ $0.above < above }), next.above + next.rows.count >= above else { return nil }
            (now, caret, place) = (next, goal, max(place, goal - next.above))
        }
        let all = rows.compactMap(\.self)
        // WHY: The last look at the end shows whether the message changed while it was read.
        guard all.count == total, await toEnd(total, in: terminal), let last = await page({ $0.below == 0 }), keep(last) else { return nil }
        return all
    }

    // WHY: Codex does not count its hidden rows. The caret starts in the last row and one step is one row, so the keys
    // sent say how far the box scrolled as soon as a screen with hidden rows below shows how tall the box is. Blank rows
    // at the end of the message look like the space below the box, so the first screen cannot show that.
    private static func codexRows(in terminal: any DraftTerminal) async -> [String]? {
        guard let bottom = await codexEnd(in: terminal), bottom.rows.count > 2 else { return nil }
        let step = max(1, bottom.rows.count / 2)
        var rows = bottom.rows, shown = bottom, height: Int?, sent = 0
        while shown.above > 0 {
            var next: (page: WritingDraft.Page, shift: Int)?
            // WHY: With blank rows at the end the caret needs more steps before it reaches the first visible row. Once the
            // height is known, a screen that does not change is a message that repeats itself, and that is left alone.
            for _ in 0..<(height == nil ? 4 : 1) where next == nil {
                let keys = sent == 0 ? bottom.rows.count - 1 + step : step
                guard rows.count <= 300, await terminal.press(.up, keys) else { return nil }
                sent += keys
                let total = sent, isFirst = height == nil
                next = await codexStep(in: terminal, tries: isFirst ? 8 : 30, after: shown) { isFirst ? ($0.below > 0 ? total - ($0.rows.count - 1) : 0) : step }
            }
            guard let next, height ?? next.page.rows.count == next.page.rows.count else { return nil }
            rows = next.page.rows[..<next.shift] + rows
            (shown, height) = (next.page, next.page.rows.count)
        }
        guard let last = await codexEnd(in: terminal), last.rows == bottom.rows else { return nil }
        // WHY: Clearing the box takes one key for every row, the blank ones at the end included.
        return rows + [String](repeating: "", count: max(0, (height ?? 0) - bottom.rows.count))
    }

    // WHY: A screen copied in the middle of a scroll shows a step that was not asked for. Two equal screens are the settled
    // one, and it has to continue the screen before by exactly the rows the keys moved. Only the step that reaches the top
    // may be shorter, and then a single length has to fit. Where the rows repeat so that a shorter step would fit as well,
    // only a screen that stays for longer counts.
    private static func codexStep(in terminal: any DraftTerminal, tries: Int, after shown: WritingDraft.Page,
                                  far: (WritingDraft.Page) -> Int) async -> (page: WritingDraft.Page, shift: Int)? {
        var last: WritingDraft.Page?, same = 0
        for _ in 0..<tries {
            await terminal.pause()
            let page = await terminal.screen().flatMap { WritingDraft.codexPage(ofTerminalScreen: $0) }
            same = page == last ? same + 1 : 0
            last = page
            guard let page, same > 0, page != shown, page.rows.count >= shown.rows.count else { continue }
            let tall = page.rows.count, far = far(page), before = shown.rows + [String](repeating: "", count: tall - shown.rows.count)
            guard far > 0, far < tall else { continue }
            let fits = (1...far).filter { Array(page.rows[$0...]) == Array(before[..<(tall - $0)]) }
            if page.above == 0, fits.count == 1 { return (page, fits[0]) }
            if page.above > 0, fits == [far] || fits.contains(far) && same >= 5 { return (page, far) }
        }
        return nil
    }

    private static func codexEnd(in terminal: any DraftTerminal) async -> WritingDraft.Page? {
        for _ in 0..<12 {
            guard await terminal.press(.pastLineEnd, 40) else { return nil }
            // WHY: The last row can come into view while the caret is still at its start.
            if let page = await codexPage(in: terminal, tries: 6, { $0.below == 0 }) { return await terminal.press(.pastLineEnd, 2) ? page : nil }
        }
        return nil
    }

    private static func codexPage(in terminal: any DraftTerminal, tries: Int, _ isNext: (WritingDraft.Page) -> Bool) async -> WritingDraft.Page? {
        var last: WritingDraft.Page?
        for _ in 0..<tries {
            await terminal.pause()
            let page = await terminal.screen().flatMap { WritingDraft.codexPage(ofTerminalScreen: $0) }
            if let page, page == last, isNext(page) { return page }
            last = page
        }
        return nil
    }

    private static func toEnd(_ rows: Int, in terminal: any DraftTerminal) async -> Bool {
        for start in stride(from: 0, to: rows + 2, by: 40) {
            if start > 0 { await terminal.pause() }
            guard await terminal.press(.pastLineEnd, min(40, rows + 2 - start)) else { return false }
        }
        return true
    }
}
