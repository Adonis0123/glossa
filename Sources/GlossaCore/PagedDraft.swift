import Foundation

// WHY: Claude Code scrolls a message that is taller than its box, so one screen shows only a part. Its rules count the hidden
// rows, so every screen says exactly which rows it shows. Reading starts at the end and walks up, because a key pressed
// too often at the end does nothing, while one at the top would leave the message for an older one.
@MainActor
public enum PagedDraft {
    public static func read(_ screen: String, in terminal: any DraftTerminal) async -> WritingDraft? {
        guard let first = WritingDraft.page(ofTerminalScreen: screen), first.total <= 300 else { return nil }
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

    private static func toEnd(_ rows: Int, in terminal: any DraftTerminal) async -> Bool {
        for start in stride(from: 0, to: rows + 2, by: 40) {
            if start > 0 { await terminal.pause() }
            guard await terminal.press(.pastLineEnd, min(40, rows + 2 - start)) else { return false }
        }
        return true
    }
}
