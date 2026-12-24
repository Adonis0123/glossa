import AppKit
import GlossaCapture
import GlossaCore
import Testing
@testable import Glossa

@Suite @MainActor final class TextDraftTests {
    private let cleanUp: () -> Void
    private let controller: TranslationController

    init() throws {
        let (store, _, cleanUp) = try temporaryStore(.apple)
        self.cleanUp = cleanUp
        controller = TranslationController(environment: .stubbed(), store: store)
        controller.enterText(at: .zero)
    }

    isolated deinit {
        controller.close()
        cleanUp()
    }

    @Test func returnPastesOnlyChineseWritingAndKeepsItWhenRefused() async throws {
        var pasted = [String](), result = WriteResult.refused
        controller.enterText(at: .zero, pastingInto: PasteTarget(appName: "Orca") { pasted.append($0); return result })
        controller.updateDraft(.init(text: "hello", engine: .apple))
        controller.translateDraft()
        await controller.task?.value
        #expect(controller.displayed.phase == .done && pasted.isEmpty && !controller.pastesBack)
        controller.updateDraft(.init(text: "苹果", engine: .apple))
        await controller.draftTask?.value
        await controller.task?.value
        #expect(controller.displayed.phase == .done && pasted.isEmpty && !controller.pasteFailed)
        controller.translateDraft()
        await controller.task?.value
        await controller.pasteTask?.value
        #expect(pasted.count == 1 && controller.pasteFailed && controller.draft?.text == "苹果")
        result = .sent
        controller.translateDraft()
        await controller.pasteTask?.value
        #expect(pasted.count == 2 && pasted[0] == pasted[1] && !controller.model.isVisible && controller.pasteTarget == nil)
    }

    @Test func pendingPasteNeverReachesAnotherFieldOrOutlivesEscape() async throws {
        var pasted = [String]()
        func target(_ name: String) -> PasteTarget {
            PasteTarget(appName: name) { _ in
                await FieldWriter.pause(.milliseconds(30))
                if !Task.isCancelled { pasted.append(name) }
                return .refused
            }
        }
        controller.enterText(at: .zero, pastingInto: target("A"))
        controller.updateDraft(.init(text: "I love 北京", engine: .apple))
        #expect(!controller.pastesBack)
        controller.updateDraft(.init(text: "苹果", engine: .apple))
        controller.translateDraft()
        #expect(controller.pasteWaits || controller.pasteTask != nil)
        controller.enterText(at: .zero, pastingInto: target("B"))
        await controller.task?.value
        #expect(controller.pasteTask == nil && !controller.pasteWaits)
        controller.translateDraft()
        let paste = try #require(controller.pasteTask)
        controller.escape()
        await paste.value
        #expect(pasted.isEmpty)
        controller.enterText(at: .zero, pastingInto: target("A"))
        controller.updateDraft(.init(text: "香蕉", engine: .apple))
        controller.translateDraft()
        controller.send(.pickTarget("ja"))
        await controller.task?.value
        #expect(controller.pasteTask == nil && !controller.pasteWaits && controller.model.isVisible)
        controller.enterText(at: .zero)
        #expect(controller.pasteTarget == nil)
    }

    @Test func newTextReplacesAnOldAnswerWithoutLeavingTheEditor() async throws {
        #expect(controller.speechRequest(.original) == nil)
        controller.submitText(String(repeating: "hello\n", count: 12))
        await controller.task?.value
        let old = controller.displayed.generation
        try #require(controller.displayed.phase == .done)
        #expect(controller.textSize.popoverScale(width: 780, height: 152, for: controller) == 1)
        controller.updateDraft(.init(text: "苹果", engine: .apple))
        #expect(controller.displayed.translation.isEmpty)
        controller.send(.event(.piece("obsolete"), generation: old))
        let focus = controller.focusRequest
        controller.enterText(at: CGPoint(x: 45, y: 30))
        #expect(controller.focusRequest > focus && controller.draft?.text == "苹果")
        await controller.draftTask?.value
        await controller.task?.value
        #expect(controller.displayed.phase == .done)
        #expect(!controller.displayed.translation.contains("obsolete"))
        #expect(controller.displayed.source?.text == "苹果" && controller.keepsPopoverOpen)
        #expect(controller.displayed.target == "en")
        let answer = controller.displayed.translation
        controller.send(.swapLanguages)
        #expect(controller.draft?.text == answer)
        #expect(controller.draft?.source == "en" && controller.draft?.target == "zh-Hans")
        controller.clearDraft()
        #expect(controller.displayed.phase == .entering)
        #expect(controller.draft?.text == "" && controller.displayed.translation.isEmpty)
        #expect(controller.task == nil)
    }

    @Test func markedRemoteAndLongDraftsAvoidSpeculativeTranslation() async throws {
        #expect(TranslationDraft(text: "hello", engine: .apple).translatesLocally)
        #expect(!TranslationDraft(text: String(repeating: "山", count: 1500), engine: .apple).translatesLocally)
        for engine in EngineKind.allCases where engine != .apple {
            #expect(!TranslationDraft(text: "hello", engine: engine).translatesLocally)
        }

        controller.updateDraft(.init(text: "to cancel", engine: .apple))
        let previous = try #require(controller.draftTask)
        controller.updateDraft(.init(text: "ping", engine: .apple), composing: true)
        await previous.value
        #expect(previous.isCancelled && controller.draftTask == nil)
        #expect(controller.task == nil && controller.displayed.source == nil)
        controller.updateDraft(.init(text: "苹果", engine: .chatGPT))
        await controller.draftTask?.value
        #expect(controller.task == nil && controller.displayed.source == nil)
        controller.translateDraft()
        #expect(controller.displayed.requestedEngine == .chatGPT)
        #expect(controller.displayed.source?.text == "苹果")
        controller.send(.pickEngine(.apple))
        #expect(controller.draft?.engine == .apple)
        #expect(controller.defaultEngine == .apple)
    }

    @Test func closingOrLookingUpAnotherWordRetiresPendingDrafts() async throws {
        controller.updateDraft(.init(text: "do not submit", engine: .apple))
        #expect(controller.keepsPopoverOpen)
        let closing = try #require(controller.draftTask)
        controller.close()
        await closing.value
        #expect(closing.isCancelled && controller.draftTask == nil)
        #expect(controller.draft == nil && controller.displayed.phase == .hidden)
        controller.enterText(at: .zero)
        #expect(controller.draft?.text.isEmpty == true && !controller.keepsPopoverOpen)
        controller.updateDraft(.init(text: "not this one", engine: .apple))
        let switching = try #require(controller.draftTask)
        controller.translate(.init(text: "keyboard", origin: .hover), at: .zero)
        await switching.value
        #expect(switching.isCancelled && controller.draftTask == nil)
        #expect(controller.draft == nil && controller.model.source?.text == "keyboard")
        #expect(!controller.keepsPopoverOpen)
        controller.isPinned = true
        #expect(controller.keepsPopoverOpen)
    }

    @Test func anEditKeepsTheOriginalUntilExplicitSubmission() async throws {
        controller.translate(.init(text: "hello", origin: .hover), at: .zero, engine: .apple)
        await controller.task?.value
        var previous = controller.displayed
        try #require(previous.phase == .done)
        controller.editOriginal()
        controller.updateDraft(.init(text: "苹果", engine: .apple))
        await controller.draftTask?.value
        #expect(controller.isEditing && controller.draft?.detected == "zh-Hans")
        // WHY: The engine list may refresh independently of the lookup.
        previous.readyEngines = controller.displayed.readyEngines
        controller.clearDraft()
        #expect(controller.displayed == previous && controller.keepsPopoverOpen)
        controller.escape()
        #expect(controller.draft == nil && controller.displayed == previous)
        controller.editOriginal()
        controller.updateDraft(.init(text: "apple", engine: .apple))
        controller.translateDraft()
        await controller.task?.value
        #expect(!controller.isEditing && controller.displayed.source?.text == "apple")
    }

    @Test func switchingAnAutomaticResultToARemoteEngineWaitsForReturn() async throws {
        controller.updateDraft(.init(text: "苹果", engine: .apple))
        await controller.draftTask?.value
        await controller.task?.value
        try #require(controller.displayed.phase == .done)
        controller.send(.pickEngine(.chatGPT))
        await controller.draftTask?.value
        #expect(controller.task == nil && controller.displayed.phase == .entering)
        #expect(controller.draft?.engine == .chatGPT && controller.draft?.text == "苹果")
        controller.translateDraft()
        #expect(controller.displayed.requestedEngine == .chatGPT)
        #expect(controller.displayed.source?.text == "苹果")
    }
}
