import AppKit
import Foundation
import GlossaCore

public enum WriteResult: Sendable, Equatable {
    case written
    case sent
    case refused
    case failed
}

@MainActor
protocol PasteOffering: PasteboardAccess {
    var lastRead: ContinuousClock.Instant? { get }
    func offer(_ text: String) -> Bool
}

@MainActor
public enum FieldWriter {
    static let quietPeriod: Duration = .milliseconds(200)
    static let earliestRestore: Duration = .milliseconds(300)
    static let earlyReadDelay: Duration = .seconds(1)
    static let latestRestore: Duration = .seconds(8)

    public static func paste(_ text: String, into field: InputField, reveal: @MainActor () -> Void) async -> WriteResult {
        // WHY: Without bracketed paste, a shell runs every line it receives.
        let text = text.trimmingCharacters(in: .newlines)
        guard !text.isEmpty, !(field.facts.isTerminal && text.contains(where: \.isNewline)) else { return .refused }
        return await SimulatedCopy.exclusively {
            guard await keysAreReleased(), !Task.isCancelled, isFrontmost(field) else { return .refused }
            reveal()
            guard await settles(field) else { return .refused }
            return await post(text, into: field) { await field.isReadyForPaste() }
        }
    }

    // WHY: The user waits for the text, not for the clipboard. Answer once it lands and return the clipboard afterwards.
    public static func replace(_ text: String, in field: InputField, wholeField: Bool) async -> WriteResult {
        let answer = FirstAnswer()
        let work = Task {
            answer.give(await overwrite(text, in: field, wholeField: wholeField, landed: { answer.give(.written) }))
        }
        return await withTaskCancellationHandler { await answer.value() } onCancel: { work.cancel() }
    }

    private static func overwrite(_ text: String, in field: InputField, wholeField: Bool,
                                  landed: @escaping @MainActor () -> Void) async -> WriteResult {
        await SimulatedCopy.exclusively {
            guard await keysAreReleased(), isFrontmost(field), await field.isUnchanged(), !Task.isCancelled else { return .refused }
            if wholeField {
                postCommand(keyCodeA)
                guard await selectsEverything(in: field) else {
                    await undoSelection(in: field)
                    return .refused
                }
            }
            let result = await post(text, into: field, landed: landed) {
                if wholeField { return await selectsEverything(in: field, tries: 1) }
                return await field.isUnchanged()
            }
            if wholeField, result == .refused || result == .failed { await undoSelection(in: field) }
            return result
        }
    }

    private static func post(_ text: String, into field: InputField, landed: @MainActor () -> Void = {},
                             isReady: @MainActor () async -> Bool) async -> WriteResult {
        await post(text, before: field.facts.value, readable: !field.facts.isTerminal, on: PasteOffer(),
                   isReady: { await isReady() && isFrontmost(field) && !Task.isCancelled }, postPaste: { postCommand(keyCodeV) },
                   value: { await field.current()?.facts.value }, landed: landed)
    }

    static func post(_ text: String, before: String?, readable: Bool, on board: any PasteOffering,
                     isReady: @MainActor () async -> Bool, postPaste: @MainActor () -> Void,
                     value: @MainActor () async -> String?,
                     landed report: @MainActor () -> Void = {}, endsOnLanding: Bool = false,
                     now: @MainActor () -> ContinuousClock.Instant = { .now },
                     sleep: @MainActor (Duration) async -> Void = { await pause($0) }) async -> WriteResult {
        let count = board.changeCount
        // WHY: Without a complete copy of the clipboard, restoring it would lose something the user copied.
        guard let original = board.snapshot() else { return .refused }
        // WHY: Saving a large clipboard takes time, and the user may have moved to another field meanwhile.
        guard await isReady(), board.changeCount == count else { return .refused }
        guard board.offer(text) else {
            if board.changeCount == count + 1 { board.restore(original) }
            return .refused
        }
        let ours = board.changeCount
        let posted = now()
        postPaste()
        var landed = false
        // WHY: A fixed delay can restore the clipboard before a busy app reads it, which pastes the user's old text.
        while now() - posted < latestRestore, board.changeCount == ours {
            await sleep(.milliseconds(25))
            if readable || endsOnLanding, !landed {
                landed = lands(text, before: before, now: await value())
                if landed { report() }
                if landed, endsOnLanding { break }
            }
            let elapsed = now() - posted
            guard elapsed >= earliestRestore else { continue }
            guard let read = board.lastRead else {
                if landed { break }
                continue
            }
            if landed, now() - read >= quietPeriod { break }
            // WHY: The system asks for the text once. A clipboard manager may have taken that call before the paste.
            if read >= posted ? now() - read >= quietPeriod : elapsed >= earlyReadDelay {
                if !readable || elapsed >= earlyReadDelay { break }
            }
        }
        if board.changeCount == ours { board.restore(original) }
        if landed { return .written }
        return readable && before != nil ? .failed : board.lastRead == nil ? .failed : .sent
    }

    static func lands(_ text: String, before: String?, now: String?) -> Bool {
        guard let now, now != before else { return false }
        return plain(now).contains(plain(text))
    }

    nonisolated static func plain(_ text: String) -> String { WritingText.plain(text) }

    private static func isFrontmost(_ field: InputField) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == field.pid
    }

    // WHY: Return, keypad Enter, the function keys and every modifier.
    private static let heldKeys: [CGKeyCode] = [36, 76] + KeyChord.functionKeyCodes.map { CGKeyCode($0) } + [54, 55, 56, 58, 59, 60, 61, 62]

    // WHY: A held Return would repeat into the chat box and send the message. Held modifiers would change the shortcut.
    static func keysAreReleased() async -> Bool {
        for _ in 0..<100 {
            if !heldKeys.contains(where: { CGEventSource.keyState(.hidSystemState, key: $0) }) { return true }
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return false }
        }
        return false
    }

    private static func settles(_ field: InputField) async -> Bool {
        for _ in 0..<20 {
            if NSApp?.keyWindow == nil, isFrontmost(field), await field.isStillFocused() { return true }
            try? await Task.sleep(for: .milliseconds(15))
        }
        return false
    }

    // WHY: Once text is on the clipboard or selected, a cancelled task still has to put things back.
    package nonisolated static func pause(_ time: Duration) async {
        await Task.detached { try? await Task.sleep(for: time) }.value
    }

    private static func selectsEverything(in field: InputField, tries: Int = 12) async -> Bool {
        let expected = plain(field.facts.value ?? "")
        for _ in 0..<tries {
            await pause(.milliseconds(25))
            guard !Task.isCancelled, let now = await field.current()?.facts else { return false }
            if now.value == field.facts.value, now.hasAttachments == field.facts.hasAttachments, let selected = now.selectedText, plain(selected) == expected { return true }
        }
        return false
    }

    // WHY: Leaving everything selected would let the next key the user types erase the field.
    private static func undoSelection(in field: InputField) async {
        guard let now = await field.current(), (now.facts.selection?.length ?? 1) > 0 else { return }
        if let selection = field.facts.selection {
            await field.select(selection)
            await pause(.milliseconds(40))
            if await field.current()?.facts.selection == selection { return }
        }
        if isFrontmost(field) { press(keyCodeRight) }
    }

    // WHY: A user may assign Command-V to Glossa. Its own paste must still reach the app.
    nonisolated static let ownEvent: Int64 = 0x474C_4F53
    static let keyCodeA: CGKeyCode = 0x00
    static let keyCodeV: CGKeyCode = 0x09
    static let keyCodeLeft: CGKeyCode = 0x7B
    static let keyCodeRight: CGKeyCode = 0x7C
    static let keyCodeControl: CGKeyCode = 0x3B
    static let keyCodeCommand: CGKeyCode = 0x37

    // WHY: Without its own key-up, macOS keeps Command down after the paste. The next write would wait for a key nobody holds.
    static func postCommand(_ key: CGKeyCode) {
        post([(keyCodeCommand, true, .maskCommand), (key, true, .maskCommand), (key, false, .maskCommand), (keyCodeCommand, false, [])])
    }

    static func press(_ key: CGKeyCode, _ flags: CGEventFlags = []) {
        guard flags == .maskControl else { return post([(key, true, flags), (key, false, flags)]) }
        post([(keyCodeControl, true, flags), (key, true, flags), (key, false, flags), (keyCodeControl, false, [])])
    }

    // WHY: Only for a message box that was just recognised. It takes several lines as one paste, unlike a shell.
    static func type(_ text: String, into field: InputField, trustsCaret: Bool = false) async -> WriteResult {
        await SimulatedCopy.exclusively {
            // WHY: A terminal's text cannot be read back cheaply. A caret that moved after the text was taken shows that it arrived.
            // A caret in the same place proves nothing, because two parts can end in the same column.
            let caret = await field.frame(), board = PasteOffer()
            return await post(text, before: "", readable: false, on: board,
                              isReady: { await field.isStillFocused() && isFrontmost(field) }, postPaste: { postCommand(keyCodeV) },
                              value: {
                                  guard board.lastRead != nil else { return "" }
                                  return await field.frame() == caret ? "" : text
                              }, endsOnLanding: trustsCaret && field.facts.reportsCaret)
        }
    }

    private static func post(_ keys: [(code: CGKeyCode, isDown: Bool, flags: CGEventFlags)]) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for key in keys {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key.code, keyDown: key.isDown) else { continue }
            event.flags = key.flags
            event.setIntegerValueField(.eventSourceUserData, value: ownEvent)
            event.post(tap: .cghidEventTap)
        }
    }
}

@MainActor
private final class FirstAnswer {
    private var result: WriteResult?
    private var waiting: CheckedContinuation<WriteResult, Never>?

    func give(_ result: WriteResult) {
        guard self.result == nil else { return }
        self.result = result
        waiting?.resume(returning: result)
        waiting = nil
    }

    func value() async -> WriteResult {
        if let result { return result }
        return await withCheckedContinuation { waiting = $0 }
    }
}

@MainActor
final class PasteOffer: NSObject, PasteOffering, NSPasteboardItemDataProvider {
    private let board = NSPasteboard.general
    private lazy var access = SystemPasteboard(board)
    private var text = ""
    private(set) var lastRead: ContinuousClock.Instant?

    var changeCount: Int { access.changeCount }
    func snapshot() -> [PasteboardItemSnapshot]? { access.snapshot() }
    func restore(_ items: [PasteboardItemSnapshot]) { access.restore(items) }
    func string() -> String? { access.string() }
    func data(forType type: String) -> Data? { access.data(forType: type) }

    func offer(_ text: String) -> Bool {
        self.text = text
        let item = NSPasteboardItem()
        guard item.setDataProvider(self, forTypes: [.string]),
              item.setString(AppIdentity.bundleID, forType: .init("org.nspasteboard.source")),
              item.setString("", forType: .init("org.nspasteboard.TransientType")) else { return false }
        board.prepareForNewContents(with: .currentHostOnly)
        return board.writeObjects([item])
    }

    nonisolated func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        // WHY: AppKit asks on the main thread, where the promise was made.
        nonisolated(unsafe) let item = item
        MainActor.assumeIsolated {
            _ = item.setString(text, forType: type)
            lastRead = .now
        }
    }
}
