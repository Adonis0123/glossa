import AppKit
import GlossaCore

@MainActor
public enum DraftWriter {
    public private(set) static var isWriting = false

    // WHY: Without a key or click since it was read, the message is still the same. Both texts are compared on the screen before
    // anything is cleared, so a change from elsewhere is noticed as well.
    private static var lastRead: (draft: WritingDraft, cover: TerminalCover, watch: InputWatch)? { didSet { oldValue?.watch.stop() } }

    // WHY: Reading selects the whole terminal. Control-E does nothing at the end of a line, but it removes that highlight.
    public static func read(_ field: InputField) async -> WritingDraft? {
        guard field.facts.isTerminal else { return field.facts.draft }
        guard await FieldWriter.keysAreReleased() else { return nil }
        let watch = InputWatch(), cover = await TerminalCover.place(over: field)
        let read = await FieldTerminal.open(field) { terminal in
            let draft = await message(in: terminal)
            if draft != nil { _ = await terminal.press(.rowEnd, 1) }
            return draft
        }
        Task { await cover.lift() }
        guard let draft = read ?? nil else { watch.stop(); return nil }
        lastRead = (draft, cover, watch)
        // WHY: The user may cancel, and then nobody asks for the picture again.
        Task {
            await FieldWriter.pause(.seconds(60))
            if lastRead?.watch === watch { lastRead = nil }
        }
        return draft
    }

    public static func rewrite(_ old: WritingDraft, as new: WritingDraft, in field: InputField) async -> WriteResult {
        guard !isWriting, old.pieces.count == new.pieces.count, old != new, await FieldWriter.keysAreReleased(), !Task.isCancelled else {
            return FieldWriter.refused("draft not ready")
        }
        isWriting = true
        // WHY: Stopping halfway would leave both texts in the box. Once writing starts it runs to the end, even after Escape.
        return await Task {
            defer { isWriting = false }
            guard field.facts.isTerminal else { return await rewriteRuns(old, as: new, in: field) }
            // WHY: First of all steps. A key that slips in between can start an input method, and then no copy is answered.
            let hold = InputHold.start()
            let known = lastRead.flatMap { $0.draft == old && $0.watch.isUntouched ? $0 : nil }
            lastRead = nil
            let cover = if let known { await known.cover.again() } else { await TerminalCover.place(over: field) }
            let result = await FieldTerminal.open(field, hold: hold) { terminal in await rewrite(old, as: new, in: terminal, isKnown: known != nil) }
            hold.release(withReturn: result != .failed)
            Task { await cover.lift() }
            return result ?? FieldWriter.refused("clipboard unreadable")
        }.value
    }

    private static func rewrite(_ old: WritingDraft, as new: WritingDraft, in terminal: FieldTerminal, isKnown: Bool) async -> WriteResult {
        // WHY: The agent may have quit while the engine was busy, and a shell would take the text as commands. One look is enough.
        let isThere = isKnown ? await terminal.screen().map { TailRewrite.shows(old, $0) } ?? false : false
        var now = isThere ? old : await message(in: terminal)
        // WHY: A copy taken while the agent redraws can hold half a screen.
        for _ in 0..<2 where now != nil && now != old && terminal.isUntouched { now = await message(in: terminal) }
        guard now == old else {
            if now != nil { _ = await terminal.press(.rowEnd, 1) }
            return FieldWriter.refused(now == nil ? "draft unreadable" : "draft changed")
        }
        let result: WriteResult
        if old.keepsMarkersByName || !new.rewritesMarkers(of: old) {
            result = switch await TailRewrite.run(old, as: new, in: terminal) {
            case .written: .written
            case .untouched: FieldWriter.refused("text not taken")
            case .failed: .failed
            }
        } else {
            result = await MarkerRewrite.run(old, as: new, in: terminal) ? .written : .failed
        }
        // WHY: The last look at the screen left it selected. This comes before the keys the user pressed meanwhile.
        _ = await terminal.press(.rowEnd, 1)
        return result
    }

    private static func message(in terminal: FieldTerminal) async -> WritingDraft? {
        guard let text = await terminal.screen() else { return nil }
        if let draft = WritingDraft(terminalScreen: text) { return draft }
        return await PagedDraft.read(text, in: terminal)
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

    // WHY: One loan covers the whole rewrite. Saving and returning a large clipboard around every step took longer than the steps.
    @MainActor
    private final class FieldTerminal: DraftTerminal {
        private let field: InputField, target = CopyTarget.frontmost(), board = SystemPasteboard()
        // WHY: A key or click by the user moves the caret, and the next step would hit the wrong place.
        private let watch = InputWatch()
        private var lastWrite: Int, unanswered = 0, keysInARow = 0
        var isUntouched: Bool { watch.isUntouched && hold?.isSilent != true }

        private let hold: InputHold?

        private init(field: InputField, count: Int, hold: InputHold?) { (self.field, lastWrite, self.hold) = (field, count, hold) }

        static func open<Result>(_ field: InputField, hold: InputHold? = nil, _ body: @MainActor (FieldTerminal) async -> Result) async -> Result? {
            await SimulatedCopy.exclusively {
                let board = SystemPasteboard(), count = board.changeCount
                // WHY: Without a complete copy of the clipboard, restoring it would lose something the user copied.
                guard let original = board.snapshot(), board.changeCount == count else { return nil }
                ClipboardLoan.begin(on: board.boardName)
                defer { ClipboardLoan.end(on: board.boardName) }
                let terminal = FieldTerminal(field: field, count: count, hold: hold)
                let result = await body(terminal)
                if terminal.unanswered > 0 { await terminal.takeLateCopies() }
                terminal.watch.stop()
                if board.changeCount == terminal.lastWrite, board.changeCount != count { ClipboardLoan.giveBack(original, from: count, to: board) }
                return result
            }
        }

        func press(_ key: DraftKey, _ times: Int) async -> Bool {
            let keys: [(CGKeyCode, CGEventFlags)] = switch key {
            case .left: [(FieldWriter.keyCodeLeft, [])]
            case .right: [(FieldWriter.keyCodeRight, [])]
            case .up: [(keyCodeUp, [])]
            case .down: [(keyCodeDown, [])]
            case .rowUp: [(FieldWriter.keyCodeA, .maskControl), (FieldWriter.keyCodeLeft, [])]
            case .rowEnd: [(keyCodeE, .maskControl)]
            case .pastLineEnd: [(keyCodeE, .maskControl), (FieldWriter.keyCodeRight, [])]
            case .clearAfter: [(keyCodeK, .maskControl), (FieldWriter.keyCodeLeft, []), (FieldWriter.keyCodeRight, [])]
            case .deleteBefore: [(keyCodeDelete, [])]
            case .deleteAfter: [(keyCodeForwardDelete, [])]
            }
            guard await field.hasKeyboard(), isUntouched else { return false }
            for _ in 0..<max(0, times) {
                // WHY: A terminal buffers about a thousand bytes. What does not fit is lost, or cuts one arrow key in two.
                if keysInARow >= 200 {
                    await FieldWriter.pause(.milliseconds(40))
                    guard await field.hasKeyboard(), isUntouched else { return false }
                    keysInARow = 0
                }
                for (code, flags) in keys { FieldWriter.press(code, flags) }
                keysInARow += keys.count
            }
            return true
        }

        // WHY: Keys arrive in order, so the next part can follow as soon as the terminal has taken the one before.
        func paste(_ parts: [String]) async -> Bool {
            for part in parts {
                guard await field.hasKeyboard(), isUntouched, board.changeCount == lastWrite else { return false }
                let offer = PasteOffer()
                guard offer.offer(part) else {
                    // WHY: A failed write has already emptied the clipboard, and it is given back only when the last change was ours.
                    lastWrite = offer.claimed ?? lastWrite
                    return false
                }
                lastWrite = board.changeCount
                FieldWriter.postCommand(FieldWriter.keyCodeV)
                for _ in 0..<600 where offer.lastRead == nil && isUntouched { await FieldWriter.pause(.milliseconds(5)) }
                guard offer.lastRead != nil else { return false }
            }
            // WHY: A clipboard manager may have taken the text first. The next copy must not replace it before the terminal has it.
            await FieldWriter.pause(.milliseconds(30))
            return true
        }

        func screen() async -> String? {
            // WHY: A working agent keeps redrawing, and a redraw drops the selection before it is copied.
            for _ in 0..<4 {
                guard await field.hasKeyboard(), isUntouched, board.changeCount == lastWrite else { return nil }
                unanswered += 1
                FieldWriter.postCommand(FieldWriter.keyCodeA)
                FieldWriter.postCommand(SelectionReader.keyCodeC)
                for _ in 0..<100 where board.changeCount == lastWrite { await FieldWriter.pause(.milliseconds(5)) }
                guard board.changeCount != lastWrite else { continue }
                guard takesCopies() else { return nil }
                if let text = board.string() {
                    keysInARow = 0
                    hold?.noteAnswer()
                    return text
                }
            }
            return nil
        }

        func pause() async { await FieldWriter.pause(.milliseconds(isUntouched ? 25 : 1)) }

        // WHY: Each unanswered Copy may still write once. Anything beyond that is a copy by the user, and it stays.
        private func takesCopies() -> Bool {
            let writes = board.changeCount - lastWrite
            guard SimulatedCopy.isOurs(board, before: lastWrite, target: target, pending: unanswered) else { return false }
            unanswered -= writes
            lastWrite += writes
            return true
        }

        private func takeLateCopies() async {
            for _ in 0..<100 where unanswered > 0 {
                await FieldWriter.pause(.milliseconds(10))
                guard board.changeCount != lastWrite else { continue }
                // WHY: The user may copy something in the same terminal right now. Ours is always the whole screen.
                guard watch.isUntouched || board.string().map(TailRewrite.isMessageBox) == true, takesCopies() else { return }
            }
        }
    }

    private static let keyCodeK: CGKeyCode = 0x28
    private static let keyCodeForwardDelete: CGKeyCode = 0x75
    private static let keyCodeE: CGKeyCode = 0x0E
    private static let keyCodeUp: CGKeyCode = 0x7E
    private static let keyCodeDown: CGKeyCode = 0x7D
    private static let keyCodeDelete: CGKeyCode = 0x33
}
