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
        guard !isWriting, old.pieces.count == new.pieces.count, old != new, await FieldWriter.keysAreReleased(), !Task.isCancelled else {
            return FieldWriter.refused("draft not ready")
        }
        isWriting = true
        // WHY: Stopping halfway would leave the message deleted. Once writing starts it runs to the end, even after Escape.
        return await Task {
            defer { isWriting = false }
            guard field.facts.isTerminal else { return await rewriteRuns(old, as: new, in: field) }
            let cover = await TerminalCover.place(over: field)
            var result = WriteResult.refused
            // WHY: The user may have kept typing while the engine answered, or while the caret moved.
            if !old.hasMarkers, await !moveToEnd(of: old, in: field) { await cover.lift(); return FieldWriter.refused("caret not at the end") }
            let terminal = FieldTerminal(field: field)
            defer { terminal.stop() }
            var now = await screen(of: field)
            // WHY: A copy taken while the agent redraws can hold half a screen.
            for _ in 0..<2 where now != old && terminal.isUntouched { now = await screen(of: field) }
            if now == old {
                if old.hasMarkers {
                    result = await MarkerRewrite.run(old, as: new, in: terminal) ? .written : .failed
                    if terminal.isUntouched { await press(keyCodeE, .maskControl, in: field) }
                } else if terminal.isUntouched { result = await rewriteAll(old, as: new, in: field, watching: terminal) }
            } else if now != nil {
                result = FieldWriter.refused("draft changed")
                await press(keyCodeE, .maskControl, in: field)
            }
            await cover.lift()
            return result
        }.value
    }

    private static func screen(of field: InputField) async -> WritingDraft? {
        guard let text = await copy(of: field) else { return nil }
        if let draft = WritingDraft(terminalScreen: text) { return draft }
        let terminal = FieldTerminal(field: field)
        defer { terminal.stop() }
        return await PagedDraft.read(text, in: terminal)
    }

    private static func copy(of field: InputField) async -> String? {
        // WHY: A working agent keeps redrawing, and a redraw drops the selection before it is copied.
        for _ in 0..<4 {
            guard await field.isStillFocused(), !Task.isCancelled else { return nil }
            let text = await SimulatedCopy.copiedString(from: SystemPasteboard(), target: .frontmost(), timeout: .milliseconds(500), postCopy: {
                FieldWriter.postCommand(FieldWriter.keyCodeA)
                FieldWriter.postCommand(SelectionReader.keyCodeC)
            })
            if let text { return text }
        }
        return nil
    }

    private static func rewriteAll(_ old: WritingDraft, as new: WritingDraft, in field: InputField, watching terminal: FieldTerminal) async -> WriteResult {
        let end = await field.frame()
        // WHY: One press clears one row or one line break. Extra presses do nothing in an empty box.
        // WHY: Focus can leave after the first rows are gone. Only a failure offers the original.
        guard await press(keyCodeU, .maskControl, old.rowPresses, in: field, while: { terminal.isUntouched }) else { return .failed }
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
        var typed = WriteResult.refused, isExpanded: Bool? = false
        if old.keepsMarkersByName, !new.hasMarkers, new.pasteParts.count > 2 {
            isExpanded = await typeAndExpand(new.text, into: field, watching: terminal)
            // WHY: The box may now hold words the user typed, so nothing is cleared or put back.
            guard let isExpanded else { return .failed }
            if isExpanded { typed = .sent }
        }
        if isExpanded == false { typed = await type(new, into: field, trustsCaret: isSettled) }
        let hasArrived = typed == .written || typed == .sent
        var now: WritingDraft?, outcome: WritingDraft.Outcome?
        for attempt in 0..<10 {
            if attempt > 0 { await FieldWriter.pause(.milliseconds(60)) }
            guard let seen = await screen(of: field) else {
                // WHY: English can grow past the visible box, which cannot be read back.
                if typed == .written, isExpanded == false { return .written }
                continue
            }
            (now, outcome) = (seen, seen.outcome(from: old, to: new))
            if outcome == .landed { break }
        }
        // WHY: A second paste that did not expand the first one leaves the text twice.
        if outcome == .landed, isExpanded == true ? now?.isSame(as: new) != true : !hasArrived && now?.hasMarkers == true { outcome = .mixed }
        switch outcome {
        case .landed:
            await press(keyCodeE, .maskControl, in: field)
            return .written
        case .partial:
            if let now, await moveToEnd(of: now, in: field), await press(keyCodeU, .maskControl, now.rowPresses, in: field, while: { terminal.isUntouched }) {
                _ = await type(old, into: field)
            }
        // WHY: Codex brings back only the last cleared row with Control-Y, so paste the message and use the key as a fallback.
        case .missing:
            let back = await type(old, into: field)
            if back != .written, back != .sent { await press(keyCodeY, .maskControl, in: field) }
        // WHY: The box may hold words the user just typed. The toast offers the original, so nothing is deleted here.
        case .mixed, .untouched: await press(keyCodeE, .maskControl, in: field)
        // WHY: A folded paste that was never seen expanded is not the translation.
        case nil: return hasArrived && isExpanded == false ? typed : .failed
        }
        return .failed
    }

    // WHY: Claude Code folds a long paste into a marker and offers to expand it when the same text is pasted again.
    // Two pastes then do the work of one paste for every three lines. False means the box is empty again and takes the
    // text in parts. Nil means the box holds something that was not expected, which may be the user's, so nothing more is sent.
    private static func typeAndExpand(_ text: String, into field: InputField, watching terminal: FieldTerminal) async -> Bool? {
        let first = await FieldWriter.type(text, into: field)
        guard first == .written || first == .sent else { return nil }
        for _ in 0..<10 {
            await FieldWriter.pause(.milliseconds(50))
            guard let screen = await copy(of: field), let box = WritingDraft(terminalScreen: screen) else { continue }
            if box.isSame(as: WritingDraft(marking: text)) { return true }
            guard box.hasMarkers else { continue }
            guard box.pieces.count == 1 else { return nil }
            // WHY: The offer stands below the box. The same words further up are an older conversation.
            if screen.split(separator: "\n").suffix(4).contains(where: { $0.contains("paste again to expand") }) {
                let second = await FieldWriter.type(text, into: field)
                return second == .written || second == .sent ? true : nil
            }
            // WHY: Without the offer the box holds only the folded paste on one row.
            return await press(keyCodeU, .maskControl, 2, in: field, while: { terminal.isUntouched }) ? false : nil
        }
        return nil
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

    private static func rewriteRuns(_ old: WritingDraft, as new: WritingDraft, in field: InputField) async -> WriteResult {
        guard let field = await field.refreshed(wholeField: true) else { return FieldWriter.refused("draft changed before writing") }
        let result = await rewriteEachRun(old, as: new, in: field)
        // WHY: A run left selected would be deleted by the next key.
        if result == .refused || result == .failed, let caret = field.facts.selection { await field.select(caret) }
        return result
    }

    private static func rewriteEachRun(_ old: WritingDraft, as new: WritingDraft, in field: InputField) async -> WriteResult {
        var changed: [(index: Int, text: String)] = []
        var hasWritten = false
        let watch = InputWatch()
        defer { watch.stop() }
        for index in old.pieces.indices.reversed() where old.pieces[index] != new.pieces[index] {
            guard case .text(let before) = old.pieces[index], case .text(let after) = new.pieces[index], !Task.isCancelled,
                  let run = await field.selectRun(before, at: index, tries: 2) else {
                // WHY: After a key or click by the user, the runs may hold their words.
                if watch.isUntouched { await putBack(changed, of: old, in: field) }
                return hasWritten ? .failed : FieldWriter.refused("run not selected")
            }
            let result = await FieldWriter.replace(after, in: run, wholeField: false)
            // WHY: The answer comes before the paste is finished. Selecting the next run too early could disturb it.
            await SimulatedCopy.exclusively {}
            // WHY: The editor may have changed quotes in the run or cut it short, and only its own spelling finds the run again.
            let landed = await field.current()?.facts.draft?.pieces
            if let text = landed.flatMap({ $0.indices.contains(index) ? $0[index].text : nil }), text != before { changed.append((index, text)) }
            guard result == .written || result == .sent else {
                if watch.isUntouched { await putBack(changed, of: old, in: field) }
                return hasWritten ? .failed : result
            }
            hasWritten = true
        }
        return hasWritten ? .written : .refused
    }

    // WHY: A message half in English is worse than an untouched one. A run the editor or the user changed is left alone.
    private static func putBack(_ runs: [(index: Int, text: String)], of old: WritingDraft, in field: InputField) async {
        for (index, text) in runs {
            guard let run = await field.selectRun(text, at: index) else { continue }
            _ = await FieldWriter.replace(old.pieces[index].text, in: run, wholeField: false)
            await SimulatedCopy.exclusively {}
        }
    }

    // WHY: The user may have switched windows since the last step. These keys would edit whatever is in front.
    @discardableResult
    private static func press(_ key: CGKeyCode, _ flags: CGEventFlags = [], _ times: Int = 1, in field: InputField,
                              while isUntouched: () -> Bool = { true }) async -> Bool {
        guard await field.isStillFocused(), isUntouched() else { return false }
        for index in 0..<max(0, times) {
            // WHY: Claude Code ignores a long run of the same key when it arrives in one piece.
            if index > 0, index % 16 == 0 {
                await FieldWriter.pause(.milliseconds(40))
                // WHY: Once deleting has begun, stopping would leave half a message.
                guard await field.isStillFocused() else { return false }
            }
            FieldWriter.press(key, flags)
        }
        return true
    }

    @MainActor
    private final class FieldTerminal: DraftTerminal {
        private let field: InputField
        // WHY: A key or click by the user moves the caret, and the next deletion could then hit an image.
        private let watch = InputWatch()
        var isUntouched: Bool { watch.isUntouched }

        init(field: InputField) { self.field = field }
        func stop() { watch.stop() }

        func press(_ key: DraftKey, _ times: Int) async -> Bool {
            let (code, flags): (CGKeyCode, CGEventFlags) = switch key {
            case .left: (FieldWriter.keyCodeLeft, [])
            case .up: (keyCodeUp, [])
            case .pastLineEnd: (keyCodeE, .maskControl)
            case .right: (keyCodeRight, [])
            case .clearAfter: (keyCodeK, .maskControl)
            case .deleteBefore: (keyCodeDelete, [])
            case .deleteAfter: (keyCodeForwardDelete, [])
            }
            guard await field.isStillFocused(), isUntouched else { return false }
            for index in 0..<max(0, times) {
                if index > 0, index % 16 == 0 {
                    await FieldWriter.pause(.milliseconds(40))
                    guard await field.isStillFocused(), isUntouched else { return false }
                }
                FieldWriter.press(code, flags)
                if key == .pastLineEnd { FieldWriter.press(keyCodeRight, []) }
            }
            return true
        }
        func paste(_ draft: WritingDraft) async -> Bool {
            for part in draft.pasteParts {
                guard isUntouched else { return false }
                let result = await FieldWriter.type(part, into: field)
                guard result == .written || result == .sent else { return false }
            }
            return true
        }
        func screen() async -> String? { isUntouched ? await DraftWriter.copy(of: field) : nil }
        func pause() async { await FieldWriter.pause(.milliseconds(isUntouched ? 50 : 1)) }
    }

    private static let keyCodeU: CGKeyCode = 0x20
    private static let keyCodeK: CGKeyCode = 0x28
    private static let keyCodeForwardDelete: CGKeyCode = 0x75
    private static let keyCodeY: CGKeyCode = 0x10
    private static let keyCodeE: CGKeyCode = 0x0E
    private static let keyCodeRight: CGKeyCode = 0x7C
    private static let keyCodeUp: CGKeyCode = 0x7E
    private static let keyCodeDelete: CGKeyCode = 0x33
}
