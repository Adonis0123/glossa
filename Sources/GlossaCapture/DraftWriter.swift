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
                    : await rewriteAll(old, as: new, in: field, landed: { await cover.lift() })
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

    private static func rewriteAll(_ old: WritingDraft, as new: WritingDraft, in field: InputField,
                                   landed: @escaping @MainActor () async -> Void) async -> WriteResult {
        // WHY: One press clears one row or one line break. Extra presses do nothing in an empty box.
        guard await press(keyCodeU, .maskControl, rows(of: old), in: field) else { return .refused }
        guard await reaches(field, { isCleared($0, from: old) }) else {
            await press(keyCodeY, .maskControl, in: field)
            return .failed
        }
        let start = await field.frame()
        // WHY: Typing waits for the clipboard to be safe again. The user should see the English before that.
        let watch = Task {
            for _ in 0..<40 {
                await FieldWriter.pause(.milliseconds(25))
                if await field.frame() != start { return await landed() }
            }
        }
        defer { watch.cancel() }
        let result = await FieldWriter.type(new.text, into: field)
        if result == .written { return .written }
        // WHY: Some terminals never report a moving caret. Yanking after a paste that did arrive would leave both languages.
        guard let now = await screen(of: field) else { return .failed }
        if now.isSame(as: new) { await press(keyCodeE, .maskControl, in: field); return .written }
        if isCleared(now, from: old) { await press(keyCodeY, .maskControl, in: field) }
        return .failed
    }

    private static func rows(of draft: WritingDraft) -> Int { draft.text.count { $0.isNewline } * 2 + draft.text.count / 30 + 2 }

    // WHY: Deleting starts at the caret. From an earlier line it would run into an image. Both keys do nothing at the end.
    private static func moveToEnd(of draft: WritingDraft, in field: InputField) async -> Bool {
        for _ in 0..<rows(of: draft) {
            guard await press(keyCodeE, .maskControl, in: field), await press(keyCodeRight, in: field) else { return false }
        }
        return await press(keyCodeE, .maskControl, in: field)
    }

    static func isCleared(_ now: WritingDraft, from old: WritingDraft) -> Bool {
        let rest = FieldWriter.plain(now.text)
        // WHY: An empty box shows a hint in English. Anything left over from the message means the caret was not at its end.
        return rest.isEmpty || (now.chinese.isEmpty && !FieldWriter.plain(old.text).contains(rest))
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
            let result = await FieldWriter.type(after.trimmingCharacters(in: .whitespacesAndNewlines), into: field)
            now.pieces[index] = .text(after)
            guard await reaches(field, { $0.isSame(as: now) }) else {
                if result != .written, await screen(of: field)?.isSame(as: emptied) == true { _ = await FieldWriter.type(core, into: field) }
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

extension WritingDraft {
    public func isSame(as other: WritingDraft) -> Bool { FieldWriter.plain(text) == FieldWriter.plain(other.text) }
}
