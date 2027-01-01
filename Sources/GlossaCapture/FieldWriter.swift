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
    // WHY: "Refused" has many causes that look the same on the toast. The app logs the step, never the text.
    private static var lastRefusal: String?
    static func refused(_ step: String) -> WriteResult {
        lastRefusal = step
        return .refused
    }
    public static func takeRefusal() -> String? {
        defer { lastRefusal = nil }
        return lastRefusal
    }

    static let quietPeriod: Duration = .milliseconds(200)
    static let earliestRestore: Duration = .milliseconds(300)
    static let earlyReadDelay: Duration = .seconds(1)
    static let lateLanding: Duration = .seconds(2)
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
            guard await keysAreReleased() else { return refused("keys held down") }
            var result = WriteResult.refused
            // WHY: Nothing was pasted after a refusal, so one more try is safe. It starts by checking the text again.
            for attempt in 0..<2 where result == .refused && !Task.isCancelled {
                if attempt > 0 { await pause(.milliseconds(150)) }
                guard isFrontmost(field) else { return refused("another app in front") }
                guard let now = await field.refreshed(wholeField: wholeField) else {
                    result = refused("field changed before the paste")
                    continue
                }
                result = await overwriteOnce(text, in: now, wholeField: wholeField, landed: landed)
            }
            return result
        }
    }

    private static func overwriteOnce(_ text: String, in field: InputField, wholeField: Bool, landed: @MainActor () -> Void) async -> WriteResult {
        if wholeField {
            postCommand(keyCodeA)
            guard await selectsEverything(in: field) else {
                await undoSelection(in: field)
                return refused("select all")
            }
        }
        let result = await post(text, into: field, landed: landed) {
            if wholeField { return await selectsEverything(in: field, tries: 1) }
            return await field.refreshed() != nil
        }
        if wholeField, result == .refused || result == .failed { await undoSelection(in: field) }
        return result
    }

    private static func post(_ text: String, into field: InputField, landed: @MainActor () -> Void = {},
                             isReady: @MainActor () async -> Bool) async -> WriteResult {
        await post(text, before: field.facts.value, readable: !field.facts.isTerminal, on: PasteOffer(),
                   isReady: { await isReady() && isFrontmost(field) && !Task.isCancelled }, postPaste: { postCommand(keyCodeV) },
                   value: {
                       guard let facts = await field.current()?.facts else { return nil }
                       return facts.value == facts.placeholder ? "" : facts.value
                   }, landed: landed)
    }

    static func post(_ text: String, before: String?, readable: Bool, on board: any PasteOffering,
                     isReady: @MainActor () async -> Bool, postPaste: @MainActor () -> Void,
                     value: @MainActor () async -> String?,
                     landed report: @MainActor () -> Void = {}, endsOnLanding: Bool = false,
                     now: @MainActor () -> ContinuousClock.Instant = { .now },
                     sleep: @MainActor (Duration) async -> Void = { await pause($0) }) async -> WriteResult {
        let count = board.changeCount
        // WHY: Without a complete copy of the clipboard, restoring it would lose something the user copied.
        guard let original = board.snapshot() else { return refused("clipboard unreadable") }
        // WHY: Saving a large clipboard takes time, and the user may have moved to another field meanwhile.
        guard await isReady(), board.changeCount == count else { return refused("not ready for the paste") }
        ClipboardLoan.begin(on: board.boardName)
        defer { ClipboardLoan.end(on: board.boardName) }
        guard board.offer(text) else {
            if board.changeCount == count + 1 { ClipboardLoan.giveBack(original, from: count, to: board) }
            return refused("clipboard not writable")
        }
        let ours = board.changeCount
        let posted = now()
        postPaste()
        var landed = false
        var latestValue = before
        // WHY: A fixed delay can restore the clipboard before a busy app reads it, which pastes the user's old text.
        while now() - posted < latestRestore, board.changeCount == ours {
            await sleep(.milliseconds(25))
            if readable || endsOnLanding, !landed {
                let current = await value()
                latestValue = current
                landed = lands(text, before: before, now: current)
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
                // WHY: A busy app can take the text and show it much later. Leaving early would drop the selection under the paste.
                if !readable || elapsed >= (latestValue == before ? lateLanding : earlyReadDelay) { break }
            }
        }
        if !landed, readable || endsOnLanding {
            let current = await value()
            latestValue = current
            landed = lands(text, before: before, now: current)
            if landed { report() }
        }
        if board.changeCount == ours { ClipboardLoan.giveBack(original, from: count, to: board) }
        if landed { return .written }
        guard let read = board.lastRead else { return .failed }
        guard readable, before != nil else { return .sent }
        // WHY: If the app read our clipboard after Cmd+V and the field is now empty or unreadable (e.g. sent via Return or rebuilt AX node), do not claim rejection.
        if read >= posted, latestValue == nil || plain(latestValue ?? "").isEmpty { return .sent }
        return .failed
    }

    nonisolated static func lands(_ text: String, before: String?, now: String?) -> Bool {
        guard let now, now != before else { return false }
        if plain(now).contains(plain(text)) { return true }
        let expected = normalized(text)
        guard !expected.isEmpty else { return false }
        return normalized(now).contains(expected)
    }

    nonisolated static func matches(_ actual: String, expected: String) -> Bool {
        let plainExpected = plain(expected)
        guard !plainExpected.isEmpty else { return false }
        if plain(actual) == plainExpected { return true }
        let normExpected = normalized(expected)
        return !normExpected.isEmpty && normalized(actual) == normExpected
    }

    // WHY: An editor may stop drawing bullets once everything is selected, which changes what it reports but not what was typed.
    nonisolated static func isSameText(_ now: InputField.Facts, _ start: InputField.Facts) -> Bool {
        now.value == start.value && now.blocks == start.blocks && (now.drawsBullets || start.drawsBullets || now.reported == start.reported)
    }

    nonisolated static func plain(_ text: String) -> String { WritingText.plain(text) }

    // WHY: Rich-text editors (such as TipTap/ProseMirror) strip Markdown syntax, list markers, and normalize smart typography on paste.
    nonisolated static func normalized(_ text: String) -> String {
        var result = ""
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var line = unwrapWebLinks(String(rawLine))
                .replacingOccurrences(of: "*", with: "")
                .replacingOccurrences(of: "_", with: "")
                .replacingOccurrences(of: "`", with: "")
                .replacingOccurrences(of: "~", with: "")
            line = stripLinePrefixes(line)
            if line.count >= 3, line.allSatisfy({ $0 == "-" }) { continue }
            for scalar in line.unicodeScalars {
                switch scalar {
                case "\u{201C}", "\u{201D}": result.append("\"")
                case "\u{2018}", "\u{2019}": result.append("'")
                case "\u{2013}", "\u{2014}": result.append("-")
                case "\u{2026}": result.append("...")
                case "\u{200B}", "\u{200C}", "\u{200D}", "\u{FEFF}", "\u{00AD}", "\u{2060}", "\u{FFFC}":
                    break
                default:
                    if !CharacterSet.whitespacesAndNewlines.contains(scalar) {
                        result.unicodeScalars.append(scalar)
                    }
                }
            }
        }
        return result
    }

    private nonisolated static let webLinkPattern = try! NSRegularExpression(pattern: #"\[([^\]]+)\]\(https?://[^)\s]+\)"#)

    private nonisolated static func unwrapWebLinks(_ line: String) -> String {
        guard line.contains("](") else { return line }
        let range = NSRange(line.startIndex..., in: line)
        return webLinkPattern.stringByReplacingMatches(in: line, range: range, withTemplate: "$1")
    }

    private nonisolated static func stripLinePrefixes(_ input: String) -> String {
        var s = input[...]
        while true {
            s = s.drop(while: \.isWhitespace)
            if let first = s.first, first == ">" {
                s = s.drop(while: { $0 == ">" })
                continue
            }
            if let first = s.first, first == "#" {
                let after = s.drop(while: { $0 == "#" })
                if after.isEmpty || after.first?.isWhitespace == true {
                    s = after
                    continue
                }
            }
            if let first = s.first, ["-", "+", "•", "◦", "▪", "–", "—"].contains(first),
               s.dropFirst().first?.isWhitespace == true {
                s = s.dropFirst()
                continue
            }
            let digits = s.prefix(while: { $0.isASCII && $0.isNumber })
            if !digits.isEmpty {
                let afterDigits = s.dropFirst(digits.count)
                if let punct = afterDigits.first, punct == "." || punct == ")",
                   afterDigits.dropFirst().first?.isWhitespace == true {
                    s = afterDigits.dropFirst()
                    continue
                }
            }
            break
        }
        return String(s)
    }

    private static func isFrontmost(_ field: InputField) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == field.pid
    }

    // WHY: Return, keypad Enter, the function keys and every modifier.
    private static let heldKeys: [CGKeyCode] = [36, 76] + KeyChord.functionKeyCodes.map { CGKeyCode($0) } + [54, 55, 56, 58, 59, 60, 61, 62]

    // WHY: A held Return would repeat into the chat box and send the message. Held modifiers would change the shortcut.
    static func keysAreReleased() async -> Bool {
        for _ in 0..<300 {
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

    // WHY: A busy app selects late. A short wait would report a field the user never touched as changed. Once the
    // selection has moved, the whole message must not stay selected for long: one key would delete it.
    private static func selectsEverything(in field: InputField, tries: Int = 80) async -> Bool {
        let expected = plain(field.facts.value ?? ""), deadline = ContinuousClock.now + .seconds(2)
        var moved = 0
        for _ in 0..<tries where moved < 12 && ContinuousClock.now < deadline {
            await pause(.milliseconds(25))
            guard !Task.isCancelled else { return false }
            // WHY: A busy app misses single answers. That says nothing about its text.
            guard let now = await field.current()?.facts else { moved += 1; continue }
            let isSame = isSameText(now, field.facts) && now.hasAttachments == field.facts.hasAttachments
            if isSame, let selected = now.selectedText, plain(selected) == expected { return true }
            // WHY: After the user typed, Command-A may still be on its way. Leaving at once would skip undoing it.
            if !isSame || now.selection != field.facts.selection || now.selectedText != field.facts.selectedText { moved += 1 }
        }
        return false
    }

    // WHY: Leaving everything selected would let the next key the user types erase the field.
    private static func undoSelection(in field: InputField) async {
        if let now = await field.current(), now.facts.selection?.length == 0 { return }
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
    private let board: NSPasteboard
    private let access: SystemPasteboard
    private var text = ""
    private(set) var lastRead: ContinuousClock.Instant?

    init(_ board: NSPasteboard = .general) {
        self.board = board
        access = SystemPasteboard(board)
    }

    var changeCount: Int { access.changeCount }
    var boardName: NSPasteboard.Name { access.boardName }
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
