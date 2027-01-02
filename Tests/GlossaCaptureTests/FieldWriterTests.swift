import CoreGraphics
import Foundation
import Synchronization
import Testing
import GlossaCore
@testable import GlossaCapture

@Suite struct InputFieldRouteTests {
    private func facts(_ value: String?, selected: String = "", change: (inout InputField.Facts) -> Void = { _ in }) -> InputField.Facts {
        var facts = InputField.Facts(role: "AXTextArea", value: value, selectedText: selected, selection: NSRange(location: 0, length: selected.count))
        change(&facts)
        return facts
    }
    private func field(_ value: String?, change: (inout InputField.Facts) -> Void = { _ in }) -> WriteRoute { InputField.route(facts(value, change: change)) }

    @Test func replacesOnlyPlainChineseInARecognisedField() {
        #expect(field("你好") == .replace("你好", wholeField: true))
        #expect(field("你好 world") { $0.selection = NSRange(location: 0, length: 2); $0.selectedText = "你好" } == .replace("你好", wholeField: false))
        for route in [field(""), field("hello"), field(nil), field("输入消息") { $0.placeholder = "输入消息" },
                      field("看图") { $0.hasAttachments = true }, field(String(repeating: "长", count: 6001))] {
            #expect(route == .compose(pastes: true))
        }
        #expect(field("你好") { $0.selection = NSRange(location: 0, length: 2); $0.selectedText = nil } == .compose(pastes: false) && field("你好 world") { $0.selection = nil; $0.selectedText = "world" } == .compose(pastes: false))
    }

    @Test func explainsInsteadOfOpeningAnEmptyWindow() {
        #expect(InputField.obstacle(facts("Hello")) == .noChinese && InputField.obstacle(facts("你好 Hello", selected: "Hello")) == .noChinese && InputField.obstacle(facts("你好", selected: "你好")) == .unreadable)
        #expect(InputField.obstacle(facts("看图") { $0.hasAttachments = true }) == .needsSelection)
        #expect(InputField.route(facts("看图 Image #1", selected: "看图 Image #1") {
            $0.hasAttachments = true
            $0.draft = WritingDraft(pieces: [.text("看图 "), .marker("Image #1")])
        }) == .compose(pastes: false))
        for (draft, isWhole) in [(WritingDraft(marking: "你好 [Image #1] hello"), false), (nil, false), (WritingDraft(marking: "你好 [Image #1] hel"), true)] {
            let selected = facts("你好 Image #1 hello", selected: "hello") { ($0.hasAttachments, $0.draft) = (true, draft) }
            #expect(selected.isWholeMessage == isWhole && InputField.route(selected) == .compose(pastes: false))
        }
        #expect(InputField.obstacle(facts("你好") { $0.classes = ["xterm-helper-textarea"] }) == .unreadable)
        // WHY: Editors drop Markdown from a paste, users fix single characters. Only the first may be undone.
        for (now, landed, isExact) in [("Hello", nil, true), ("Hello\n", nil, false), ("Check foobar", nil, false), ("Check foobar", "Check foobar", true), ("Check foo_bar", "Check foobar", false), ("Checkfoo_bar", nil, false), ("Hello you", nil, nil)] as [(String, String?, Bool?)] {
            #expect(InputField.holds(now.hasPrefix("H") ? "Hello" : "Check foo_bar", landing: landed.map { .init(text: $0, value: $0) }, facts(now))?.isExact == isExact, "\(now)") }
        #expect(InputField.holds("Hello", landing: .init(text: "Hello", value: "Hello you"), facts("Hello you", selected: "Hello")).map { !$0.wholeField && $0.isExact } == true && InputField.holds("Hello", landing: .init(text: "Hello", value: "Hello Hello"), facts("Hello Hello", selected: "Hello"))?.isExact == false && InputField.holds("Hello", landing: .init(text: "Hello", value: "Hello Hello"), facts("Hello", selected: "Hello"))?.isExact == false && InputField.holds("Hello", facts("Hello") { $0.hasAttachments = true }) == nil && Replacement.changed("你好", in: "a 你好 b", now: "a Hello b") == "Hello" && Replacement.changed("你好", in: "a 你好 b", now: "a Hello c") == nil)
        // WHY: Bullets that are only drawn, and blank lines the app leaves out, must neither count as an edit nor get lost.
        let bulleted = InputField.bulletedLines([(0, .text("Plan")), (1, .text(" ")), (1, .text("-")), (1, .text("•")), (1, .text(" a b")), (2, .text("-")), (2, .marker("•"))]), lines = ["Plan", " - a b", "", "", "你好", ""]
        let typed = lines.joined(separator: "\n"), start = facts(typed) { ($0.reported, $0.blocks) = ("Plan\n- a b\n你好", 6) }
        #expect(bulleted == [1: " - a b"] && InputField.typed("Plan \n-\n•\n a b\n你好", lines: lines) == typed && InputField.typed("Plan \n- ab\n你好", lines: lines) == nil && InputField.route(facts(typed, selected: "- a b你好")) == .replace("- a b\n\n\n你好", wholeField: false) && InputField.spelled("a", in: "a a") == "a" && InputField.spelled(" 你好 ", in: "a 你好 b") == " 你好 " && InputField.holds("Hello", facts("Hello ", selected: "Hello "))?.isExact == false)
        for (change, isSame) in [({ _ in }, true), ({ $0.value = typed + "\n" }, false), ({ $0.blocks = 5 }, false), ({ $0.reported = "Plan" }, false), ({ ($0.reported, $0.drawsBullets) = ("Plan", true) }, true)] as [((inout InputField.Facts) -> Void, Bool)] {
            var now = start; change(&now); #expect(FieldWriter.isSameText(now, start) == isSame && FieldWriter.isSameText(start, now) == isSame) }
    }

    // WHY: A key pressed during a rewrite used to end up between the new and the old text, or to stop it halfway.
    @Test func keepsTheUsersKeysInOrderUntilTheRewriteIsDone() throws {
        let replayed = Mutex<[Int64]>([]), controls = Mutex<[Bool]>([])
        func key(_ code: CGKeyCode, own: Bool = false, control: Bool = false) throws -> CGEvent {
            let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
            event.flags = control ? .maskControl : []
            if own { event.setIntegerValueField(.eventSourceUserData, value: FieldWriter.ownEvent) }
            return event
        }
        let hold = InputHold { event in
            controls.withLock { $0.append(event.flags.contains(.maskControl)) }
            replayed.withLock { $0.append(event.getIntegerValueField(.keyboardEventKeycode)) }
        }
        #expect(try hold.takes(key(1, control: true)) && !hold.takes(key(2, own: true)) && hold.takes(key(3)) && replayed.withLock { $0.isEmpty })
        let pressed = try key(0x3B, control: true)
        pressed.type = .flagsChanged
        #expect(try !hold.takes(pressed) && hold.takes(key(8, control: true)))
        hold.release()
        #expect(try replayed.withLock { $0 } == [1, 3, 8] && !hold.takes(key(4)))
        // WHY: The Control of the rewrite itself turned a “y” into Control-Y.
        #expect(controls.withLock { $0 } == [false, false, true])
    }

    @Test func neverReplacesTerminalsUnknownElementsOrPasswords() {
        #expect(field("ls 你好") { $0.classes = ["xterm-helper-textarea"] } == .compose(pastes: true) && field("ls 你好") { $0.bundleID = "com.mitchellh.ghostty" } == .compose(pastes: true))
        #expect(field("你好") { $0.role = "AXGroup" } == .compose(pastes: false))
        #expect(InputField.route(nil) == .compose(pastes: false) && field("你好") { $0.subrole = "AXSecureTextField" } == .ignore)
        #expect(!InputField.isAttachment(role: "AXGroup", classes: []) && InputField.isAttachment(role: "AXImage", classes: []))
        #expect(InputField.isAttachment(role: "AXGroup", classes: ["skill-chip"]) && !InputField.isAttachment(role: "AXGroup", classes: ["text-token-text-primary"]) && InputField.isAttachment(role: "AXGroup", classes: ["react-renderer", "node-nativeChatImageReference"]))
    }
}

@MainActor
private final class OfferBoard: PasteOffering {
    var items = [PasteboardItemSnapshot(representations: [.init(type: "public.utf8-plain-text", data: Data("old".utf8))])]
    var changeCount = 0, canSnapshot = true, canOffer = true, isReady = true
    var lastRead: ContinuousClock.Instant?
    var time = ContinuousClock.now, restoredAfter: Duration?, reported: Duration?
    let start = ContinuousClock.now
    init() { time = start }
    func snapshot() -> [PasteboardItemSnapshot]? { canSnapshot ? items : nil }
    func restore(_ items: [PasteboardItemSnapshot]) { self.items = items; changeCount += 1; restoredAfter = time - start }
    func string() -> String? { nil }
    func data(forType: String) -> Data? { nil }
    func offer(_: String) -> Bool { items = []; changeCount += 1; return canOffer }

    func paste(readable: Bool = false, readAt: Int?, landsAt: Int? = nil, copyAt: Int? = nil,
               text: String = "Hello", landedValue: String? = "Hello\n", idleValue: String? = "你好") async -> WriteResult {
        await FieldWriter.post(text, before: readable ? "你好" : nil, readable: readable, on: self, isReady: { self.isReady },
                               postPaste: { if readAt == -1 { self.lastRead = self.start - .milliseconds(1) } },
                               value: { landsAt.map { self.time - self.start >= .milliseconds($0) } == true ? landedValue : idleValue },
                               landed: { self.reported = self.reported ?? self.time - self.start }, now: { self.time }, sleep: { self.advance($0, readAt: readAt, copyAt: copyAt) })
    }

    private func advance(_ step: Duration, readAt: Int?, copyAt: Int?) {
        let before = time
        time += step
        func passes(_ mark: Int?) -> Bool { mark.map { before - start < .milliseconds($0) && time - start >= .milliseconds($0) } == true }
        if passes(readAt) { lastRead = time }
        if passes(copyAt) { changeCount += 1 }
    }
}

@MainActor
@Suite struct FieldWriterTests {
    // WHY: Restoring before the app reads the clipboard would paste what the user had copied, possibly a password.
    @Test(arguments: [(50, 300), (3000, 3200), (-1, 1000)])
    func waitsForTheReaderBeforeRestoring(_ readAt: Int, _ earliest: Int) async throws {
        let board = OfferBoard()
        #expect(await board.paste(readAt: readAt) == .sent)
        #expect(board.items == OfferBoard().items)
        let restored = try #require(board.restoredAfter)
        #expect(restored >= .milliseconds(earliest) && restored <= .milliseconds(earliest + 100))
    }

    @Test func keepsANewerCopyAndReportsWhatHappened() async {
        let copied = OfferBoard()
        _ = await copied.paste(readAt: nil, copyAt: 100)
        #expect(copied.restoredAfter == nil)
        #expect(await OfferBoard().paste(readable: true, readAt: 50, landsAt: 400) == .written)
        #expect(await OfferBoard().paste(readable: true, readAt: 50) == .failed)
        let rich = "### 1. **Bottom Lines**\n\n1. Read “existing” code — [docs](https://example.com)"
        #expect(await OfferBoard().paste(readable: true, readAt: 50, landsAt: 75, text: rich, landedValue: "1. Bottom Lines\nRead \"existing\" code - docs") == .written)
        #expect(await OfferBoard().paste(readable: true, readAt: 50, landsAt: 75, text: rich, landedValue: "1. Bottom Lines") == .failed)
        #expect(await OfferBoard().paste(readable: true, readAt: 50, landsAt: 75, landedValue: "") == .sent)
        #expect(await OfferBoard().paste(readable: true, readAt: 50, landsAt: 75, landedValue: nil) == .sent)
        #expect(await OfferBoard().paste(readable: true, readAt: -1, landsAt: 75, landedValue: "") == .failed)
        let late = OfferBoard()
        #expect(await late.paste(readable: true, readAt: 275, landsAt: 290) == .written)
        #expect(late.restoredAfter.map { $0 >= .milliseconds(475) } == true && late.reported == .milliseconds(300))
        for flag in [\OfferBoard.canSnapshot, \.isReady, \.canOffer] {
            let board = OfferBoard(); board[keyPath: flag] = false
            #expect(await board.paste(readAt: 50) == .refused && board.items == OfferBoard().items && (flag == \.canOffer || board.changeCount == 0))
        }
    }
}
