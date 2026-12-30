import Foundation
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
                      field("看图") { $0.hasAttachments = true }, field(String(repeating: "长", count: 2001))] {
            #expect(route == .compose(pastes: true))
        }
        #expect(field("你好") { $0.selection = NSRange(location: 0, length: 2); $0.selectedText = nil } == .compose(pastes: false))
        #expect(field("你好 world") { $0.selection = nil; $0.selectedText = "world" } == .compose(pastes: false))
    }

    @Test func explainsInsteadOfOpeningAnEmptyWindow() {
        #expect(InputField.obstacle(facts("Hello")) == .noChinese && InputField.obstacle(facts("你好 Hello", selected: "Hello")) == .noChinese)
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
        #expect(InputField.holds("Hello", facts("Hello\n")) == .replace("Hello\n", wholeField: true))
        #expect(InputField.holds("Hello", facts("Hello you", selected: "Hello")) == .replace("Hello", wholeField: false))
        #expect(InputField.holds("Hello", facts("Hello you")) == nil && InputField.holds("Hello", facts("Hello") { $0.hasAttachments = true }) == nil)
        // WHY: A bullet the editor only draws goes away once everything is selected. It must neither count as an edit nor reach the message.
        let leaves: [(line: Int, piece: WritingDraft.Piece)] = [(0, .text("Plan")), (1, .text("  ")), (1, .text("-")), (1, .text("•")), (1, .text(" a b")), (4, .text("你好"))]
        let typed = "Plan\n  - a b\n\n\n你好", start = facts(typed) { $0.drawsBullets = true }, all = facts("Plan  \n- a b\n你好") { $0.typed = InputField.typed($0.value!, leaves: leaves.filter { $0.piece != .text("•") }) }
        #expect(InputField.typed("Plan  \n-\n•\n a b\n你好", leaves: leaves) == typed && FieldWriter.isSameText(all, start) && !FieldWriter.isSameText(all, facts(typed)) && !FieldWriter.isSameText(facts(typed) { $0.typed = typed + "\n" }, start))
        #expect(InputField.typed("Plan  \n-\n•\n ab\n你好", leaves: leaves) == nil && InputField.typed("a\nb", leaves: [(0, .text("a")), (0, .text("b"))]) == nil && InputField.typed("-•", leaves: [(0, .text("-")), (0, .marker("•"))]) == "-•" && InputField.typed("- a\nb", leaves: [(0, .text("-")), (0, .text(" a\nb"))]) == "- a\nb")
    }

    @MainActor @Test func tellsWhetherThePasteReplacedTheMessage() {
        for (box, outcome) in [("Run the tests /go", .landed), ("先跑测试 /go", .untouched), ("再检查一下发送记录", .missing), ("", .missing), ("Run the tests /go谢谢", .landed), ("Run the tests /go/", .landed), ("Run the", .partial),
                               ("先跑测Run the tests /go", .mixed), ("Run the 好 tests /go", .mixed), ("先跑测试", .mixed), ("[Pasted text #1 +9 lines]", .landed)] as [(String, WritingDraft.Outcome)] {
            #expect(WritingDraft(marking: box).outcome(from: .init(marking: "先跑测试 /go"), to: .init(marking: "Run the tests /go")) == outcome, "\(box)") }
    }

    @Test func neverReplacesTerminalsUnknownElementsOrPasswords() {
        #expect(field("ls 你好") { $0.classes = ["xterm-helper-textarea"] } == .compose(pastes: true))
        #expect(field("ls 你好") { $0.bundleID = "com.mitchellh.ghostty" } == .compose(pastes: true))
        #expect(field("你好") { $0.role = "AXGroup" } == .compose(pastes: false))
        #expect(InputField.route(nil) == .compose(pastes: false))
        #expect(field("你好") { $0.subrole = "AXSecureTextField" } == .ignore)
        #expect(!InputField.isAttachment(role: "AXGroup", classes: []) && InputField.isAttachment(role: "AXImage", classes: []))
        #expect(InputField.isAttachment(role: "AXGroup", classes: ["skill-chip"]))
        #expect(InputField.isAttachment(role: "AXGroup", classes: ["react-renderer", "node-nativeChatImageReference"]))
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
