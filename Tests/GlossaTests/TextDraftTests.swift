import AppKit
import GlossaCore
import Testing
@testable import Glossa

@Suite @MainActor struct TextDraftTests {
    private let suite = "glossa-input-\(UUID())"
    private let defaults: UserDefaults
    private let controller: TranslationController

    init() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        self.defaults = defaults
        let store = SettingsStore(defaults: defaults)
        controller = TranslationController(environment: .stubbed(), store: store)
        controller.enterText(at: .zero)
    }

    private func finish() {
        controller.close()
        defaults.removePersistentDomain(forName: suite)
    }

    @Test func newTextReplacesAnOldAnswerWithoutLeavingTheEditor() async throws {
        defer { finish() }
        controller.submitText("hello")
        await controller.task?.value
        let old = controller.displayed.generation
        try #require(controller.displayed.phase == .done)
        controller.updateDraft(.init(text: "苹果", engine: .apple))
        #expect(controller.displayed.translation.isEmpty)
        controller.send(.event(.piece("obsolete"), generation: old))
        let focus = controller.focusRequest
        controller.enterText(at: CGPoint(x: 45, y: 30))
        #expect(controller.focusRequest > focus)
        #expect(controller.draft?.text == "苹果")
        await controller.draftTask?.value
        await controller.task?.value
        #expect(controller.displayed.phase == .done)
        #expect(!controller.displayed.translation.contains("obsolete"))
        #expect(controller.displayed.source?.text == "苹果")
        #expect(controller.displayed.target == "en")
        let answer = controller.displayed.translation
        controller.send(.swapLanguages)
        #expect(controller.draft?.text == answer)
        #expect(controller.draft?.target == "zh-Hans")
        #expect(controller.draft?.source == "en")
        controller.clearDraft()
        #expect(controller.displayed.phase == .entering)
        #expect(controller.draft?.text == "" && controller.displayed.translation.isEmpty)
        #expect(controller.task == nil)
    }

    @Test func speculativeWorkIsLimitedToShortOnDeviceDrafts() {
        defer { finish() }
        #expect(TranslationDraft(text: "hello", engine: .apple).translatesLocally)
        #expect(!TranslationDraft(text: String(repeating: "山", count: 1500), engine: .apple).translatesLocally)
        for engine in EngineKind.allCases where engine != .apple {
            #expect(!TranslationDraft(text: "hello", engine: engine).translatesLocally)
        }
    }

    @Test func markedAndRemoteDraftsWaitForAnExplicitAction() async throws {
        defer { finish() }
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
        defer { finish() }
        controller.updateDraft(.init(text: "do not submit", engine: .apple))
        let closing = try #require(controller.draftTask)
        controller.close()
        await closing.value
        #expect(closing.isCancelled && controller.draftTask == nil)
        #expect(controller.draft == nil && controller.displayed.phase == .hidden)
        controller.enterText(at: .zero)
        #expect(controller.draft?.text.isEmpty == true)
        controller.updateDraft(.init(text: "not this one", engine: .apple))
        let switching = try #require(controller.draftTask)
        controller.translate(.init(text: "keyboard", origin: .hover), at: .zero)
        await switching.value
        #expect(switching.isCancelled && controller.draftTask == nil)
        #expect(controller.draft == nil && controller.model.source?.text == "keyboard")
    }

    @Test func anEditKeepsTheOriginalUntilExplicitSubmission() async throws {
        defer { finish() }
        controller.translate(.init(text: "hello", origin: .hover), at: .zero, engine: .apple)
        await controller.task?.value
        let previous = controller.displayed
        try #require(previous.phase == .done)
        controller.editOriginal()
        controller.updateDraft(.init(text: "苹果", engine: .apple))
        await controller.draftTask?.value
        #expect(controller.isEditing && controller.draft?.detected == "zh-Hans")
        // WHY: The engine list may refresh independently of the lookup.
        func checkOriginal() {
            #expect(controller.displayed.generation == previous.generation)
            #expect(controller.displayed.phase == previous.phase)
            #expect(controller.displayed.source == previous.source)
            #expect(controller.displayed.translation == previous.translation)
        }
        checkOriginal()
        controller.escape()
        #expect(controller.draft == nil)
        checkOriginal()
        controller.editOriginal()
        controller.updateDraft(.init(text: "apple", engine: .apple))
        controller.translateDraft()
        await controller.task?.value
        #expect(!controller.isEditing && controller.displayed.source?.text == "apple")
    }

    @Test func switchingAnAutomaticResultToARemoteEngineWaitsForReturn() async throws {
        defer { finish() }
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

    @Test func inputAndLookupSizesAreIndependent() {
        defer { finish() }
        let lookup = PopoverSize(defaults: defaults)
        let editor = PopoverSize(defaults: defaults, input: true)
        let lookupSize = CGSize(width: lookup.width, height: lookup.translationHeight)
        #expect(editor.width > lookup.width && editor.width >= PopoverSize.splitThreshold)
        editor.resize(from: .init(width: editor.width, height: editor.translationHeight), by: .init(width: -800, height: 55))
        let restored = PopoverSize(defaults: defaults, input: true)
        #expect(restored.width == PopoverSize.splitThreshold && restored.translationHeight == editor.translationHeight)
        let other = PopoverSize(defaults: defaults)
        #expect(other.width == lookupSize.width && other.translationHeight == lookupSize.height && !other.heightIsFixed)
    }
}
