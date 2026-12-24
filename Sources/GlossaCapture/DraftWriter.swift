import AppKit
import GlossaCore

@MainActor
public enum DraftWriter {
    public private(set) static var isWriting = false

    // WHY: Reading selects the whole terminal. Control-E does nothing at the end of a line, but it removes that highlight.
    public static func read(_ field: InputField) async -> WritingDraft? {
        guard field.facts.isTerminal else { return field.facts.draft }
        guard await FieldWriter.keysAreReleased() else { return nil }
        let cover = await TerminalCover.place(over: field)
        let draft = await screen(of: field)
        if draft != nil { await press(keyCodeE, .maskControl, in: field) }
        Task { await cover.lift() }
        return draft
    }

    public static func rewrite(_ old: WritingDraft, as new: WritingDraft, in field: InputField) async -> WriteResult {
        guard !isWriting, old.pieces.count == new.pieces.count, old != new, await FieldWriter.keysAreReleased(), !Task.isCancelled else { return .refused }
        isWriting = true
        // WHY: Stopping halfway would leave the message deleted. Once writing starts it runs to the end, even after Escape.
        return await Task {
            defer { isWriting = false }
            guard field.facts.isTerminal else { return await rewriteRuns(old, as: new, in: field) }
            let cover = await TerminalCover.place(over: field)
            var result = WriteResult.refused
            // WHY: The user may have kept typing while the engine answered, or while the caret moved.
            guard await moveToEnd(of: old, in: field) else { await cover.lift(); return .refused }
            let now = await screen(of: field)
            if now == old {
                result = old.hasMarkers ? await rewriteAroundMarkers(old, as: new, in: field)
                    : await rewriteAll(old, as: new, in: field)
            } else if now != nil {
                await press(keyCodeE, .maskControl, in: field)
            }
            await cover.lift()
            return result
        }.value
    }

    private static func screen(of field: InputField) async -> WritingDraft? {
        // WHY: A working agent keeps redrawing, and a redraw drops the selection before it is copied.
        for _ in 0..<4 {
            guard await field.isStillFocused(), !Task.isCancelled else { return nil }
            let text = await SimulatedCopy.copiedString(from: SystemPasteboard(), target: .frontmost(), timeout: .milliseconds(500), postCopy: {
                FieldWriter.postCommand(FieldWriter.keyCodeA)
                FieldWriter.postCommand(SelectionReader.keyCodeC)
            })
            if let text { return WritingDraft(terminalScreen: text) }
        }
        return nil
    }

    private static func rewriteAll(_ old: WritingDraft, as new: WritingDraft, in field: InputField) async -> WriteResult {
        let end = await field.frame()
        // WHY: One press clears one row or one line break. Extra presses do nothing in an empty box.
        guard await press(keyCodeU, .maskControl, old.rowPresses, in: field) else { return .refused }
        // WHY: The caret jumping back to the start must not look like the paste arriving.
        var isSettled = false
        if field.facts.reportsCaret {
            for _ in 0..<12 where !isSettled {
                isSettled = await field.frame() != end
                if !isSettled { await FieldWriter.pause(.milliseconds(15)) }
            }
        }
        // WHY: An empty box can show a suggestion in any language, even the message that was just cleared, and a copy loses its
        // grey colour. A paste removes the suggestion, so only the box after the paste can tell what happened.
        let typed = await type(new, into: field, trustsCaret: isSettled), hasArrived = typed == .written || typed == .sent
        var now: WritingDraft?, outcome: WritingDraft.Outcome?
        for attempt in 0..<10 {
            if attempt > 0 { await FieldWriter.pause(.milliseconds(60)) }
            guard let seen = await screen(of: field) else {
                // WHY: English can grow past the visible box, which cannot be read back.
                if typed == .written { return .written }
                continue
            }
            (now, outcome) = (seen, seen.outcome(from: old, to: new))
            if outcome == .landed { break }
        }
        if outcome == .landed, !hasArrived, now?.hasMarkers == true { outcome = .mixed }
        switch outcome {
        case .landed:
            await press(keyCodeE, .maskControl, in: field)
            return .written
        case .partial:
            if let now, await moveToEnd(of: now, in: field), await press(keyCodeU, .maskControl, now.rowPresses, in: field) {
                _ = await type(old, into: field)
            }
        // WHY: Codex brings back only the last cleared row with Control-Y, so paste the message and use the key as a fallback.
        case .missing:
            let back = await type(old, into: field)
            if back != .written, back != .sent { await press(keyCodeY, .maskControl, in: field) }
        // WHY: The box may hold words the user just typed. The toast offers the original, so nothing is deleted here.
        case .mixed, .untouched: await press(keyCodeE, .maskControl, in: field)
        case nil: return hasArrived ? typed : .failed
        }
        return .failed
    }

    private static func type(_ draft: WritingDraft, into field: InputField, trustsCaret: Bool = false) async -> WriteResult {
        var result = WriteResult.refused
        for part in draft.pasteParts {
            result = await FieldWriter.type(part, into: field, trustsCaret: trustsCaret)
            guard result == .written || result == .sent else { break }
        }
        return result
    }

    // WHY: Deleting starts at the caret. From an earlier line it would run into an image. Both keys do nothing at the end.
    private static func moveToEnd(of draft: WritingDraft, in field: InputField) async -> Bool {
        for _ in 0..<draft.rowPresses {
            guard await press(keyCodeE, .maskControl, in: field), await press(keyCodeRight, in: field) else { return false }
        }
        return await press(keyCodeE, .maskControl, in: field)
    }

    // WHY: Clearing the box would drop attached images. Walk back from the end and touch only the text between them.
    private static func rewriteAroundMarkers(_ old: WritingDraft, as new: WritingDraft, in field: InputField) async -> WriteResult {
        guard let first = old.pieces.indices.first(where: { old.pieces[$0] != new.pieces[$0] }) else { return .refused }
        var now = old
        for index in old.pieces.indices.reversed() where index >= first {
            guard case .text(let written) = old.pieces[index], case .text(let after) = new.pieces[index] else {
                guard await stepOverMarker(in: field) else { return .failed }
                continue
            }
            let isLast = index == old.pieces.count - 1
            let trailing = isLast ? 0 : written.reversed().prefix { $0.isWhitespace }.count
            guard written != after else {
                guard await press(FieldWriter.keyCodeLeft, written.count, in: field) else { return .failed }
                continue
            }
            let core = written.trimmingCharacters(in: .whitespacesAndNewlines)
            guard await press(FieldWriter.keyCodeLeft, trailing, in: field), await press(keyCodeDelete, core.count, in: field) else { return .failed }
            let before = now
            now.pieces[index] = .text("")
            guard await deletesRest(until: now, from: before, in: field) else { return .failed }
            let emptied = now
            let result = await type(WritingDraft(pieces: [.text(after.trimmingCharacters(in: .whitespacesAndNewlines))]), into: field)
            now.pieces[index] = .text(after)
            guard await reaches(field, { $0.isSame(as: now) }) else {
                if result != .written, await screen(of: field)?.isSame(as: emptied) == true { _ = await type(WritingDraft(pieces: [.text(core)]), into: field) }
                return .failed
            }
            if index > first, await !press(FieldWriter.keyCodeLeft, after.count - trailing, in: field) { return .failed }
        }
        await press(keyCodeE, .maskControl, in: field)
        return .written
    }

    // WHY: A slow redraw still shows the deleted text. Deleting again on that evidence would eat the image.
    private static func deletesRest(until goal: WritingDraft, from before: WritingDraft, in field: InputField) async -> Bool {
        var before = before, previous: WritingDraft?
        for _ in 0..<16 {
            await FieldWriter.pause(.milliseconds(80))
            guard !Task.isCancelled, let now = await screen(of: field) else { return false }
            if now.isSame(as: goal) { return true }
            defer { previous = now }
            guard now == previous, !now.isSame(as: before) else { continue }
            let rest = FieldWriter.plain(now.text).count - FieldWriter.plain(goal.text).count
            guard rest > 0, rest < FieldWriter.plain(before.text).count - FieldWriter.plain(goal.text).count else { return false }
            guard await press(keyCodeDelete, rest, in: field) else { return false }
            (before, previous) = (now, nil)
        }
        return false
    }

    // WHY: Agents may keep an invisible space beside an image. The caret jumps many columns only when it crosses the image.
    private static func stepOverMarker(in field: InputField) async -> Bool {
        guard var before = await settledCaret(of: field) else { return false }
        for _ in 0..<4 {
            guard await press(FieldWriter.keyCodeLeft, in: field), let after = await settledCaret(of: field) else { return false }
            if after.minY != before.minY || before.minX - after.minX > before.width * 4 { return true }
            before = after
        }
        return false
    }

    // WHY: The caret follows the keys with a delay. Reading it too early would count one press as none.
    private static func settledCaret(of field: InputField) async -> CGRect? {
        await FieldWriter.pause(.milliseconds(120))
        var last = await field.frame()
        for _ in 0..<12 {
            await FieldWriter.pause(.milliseconds(50))
            let now = await field.frame()
            if now == last { return now }
            last = now
        }
        return nil
    }

    private static func rewriteRuns(_ old: WritingDraft, as new: WritingDraft, in field: InputField) async -> WriteResult {
        guard await field.isUnchanged() else { return .refused }
        var changed = false
        for index in old.pieces.indices.reversed() where old.pieces[index] != new.pieces[index] {
            guard case .text(let before) = old.pieces[index], case .text(let after) = new.pieces[index], !Task.isCancelled,
                  let run = await field.selectRun(before, at: index) else { return changed ? .failed : .refused }
            let result = await FieldWriter.replace(after, in: run, wholeField: false)
            // WHY: The answer comes before the paste is finished. Selecting the next run too early could disturb it.
            await SimulatedCopy.exclusively {}
            guard result == .written else { return changed ? .failed : result }
            changed = true
        }
        return changed ? .written : .refused
    }

    private static func reaches(_ field: InputField, _ goal: (WritingDraft) -> Bool) async -> Bool {
        for _ in 0..<10 {
            await FieldWriter.pause(.milliseconds(60))
            if let now = await screen(of: field), goal(now) { return true }
        }
        return false
    }

    // WHY: The user may have switched windows since the last step. These keys would edit whatever is in front.
    @discardableResult
    private static func press(_ key: CGKeyCode, _ flags: CGEventFlags = [], _ times: Int = 1, in field: InputField) async -> Bool {
        guard await field.isStillFocused() else { return false }
        for _ in 0..<max(0, times) { FieldWriter.press(key, flags) }
        return true
    }

    private static func press(_ key: CGKeyCode, _ times: Int, in field: InputField) async -> Bool {
        await press(key, [], times, in: field)
    }

    private static let keyCodeU: CGKeyCode = 0x20
    private static let keyCodeY: CGKeyCode = 0x10
    private static let keyCodeE: CGKeyCode = 0x0E
    private static let keyCodeRight: CGKeyCode = 0x7C
    private static let keyCodeDelete: CGKeyCode = 0x33
}
