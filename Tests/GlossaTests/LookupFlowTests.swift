import AppKit
import GlossaCore
import Testing
@testable import Glossa

@Test func switchingBetweenSentenceAndWordIgnoresLateReplies() throws {
    let text = "Move to hover over a link."
    let sentence = SourceText(text: text, origin: .hover, focusRange: text.range(of: "hover"))
    var model = PopoverModel()
    _ = model.send(.begin(sentence, target: nil, engine: .apple, recents: []))
    let original = model.generation
    _ = model.send(.toggleWord)
    #expect(model.source?.text == "hover")
    #expect(model.detectedSource == "en")
    #expect(model.isLookingUpWord)
    _ = model.send(.event(.piece("late"), generation: original))
    #expect(model.translation.isEmpty)
    _ = model.send(.pickTarget("ja"))
    _ = model.send(.toggleWord)
    #expect(model.source == sentence)
    #expect(model.target == "ja")
    #expect(!model.isLookingUpWord)
    _ = model.send(.capturing)
    #expect(model.sentence == nil)
    #expect(model.detectedSource == nil)
}

@Test func manualSourceUpdatesOnlyAnAutomaticTarget() {
    var model = PopoverModel()
    _ = model.send(.begin(.init(text: "bonjour", origin: .selection), target: nil, engine: .apple, recents: []))
    #expect(model.send(.pickEngine(.apple)).isEmpty)
    _ = model.send(.pickSource("zh-Hant"))
    #expect(model.target == "en")
    _ = model.send(.pickTarget("fr"))
    _ = model.send(.pickSource(nil))
    #expect(model.target == "fr")
}

@MainActor @Test func changingConfigurationOrCredentialsInvalidatesTranslations() async throws {
    let suite = "glossa-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = SettingsStore(defaults: defaults)
    let first = store.translations
    store.settings.recentTargets = ["ja"]
    #expect(first === store.translations)
    store.settings.engines.apiKey.model = "other"
    #expect(first !== store.translations)
    let second = store.translations
    let setup = EngineSetup(environment: .stubbed(), store: store)
    try await setup.saveSecret(nil, for: .apiKey)
    #expect(second !== store.translations)
    let third = store.translations
    try await setup.signOutChatGPT()
    #expect(third !== store.translations)
}

@MainActor @Test func plainTextCopyPreservesLineBreaksAndIdentifiesExplicitCopies() {
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    #expect(TextClipboard.write("hello\n复制 🌍", to: pasteboard))
    #expect(pasteboard.string(forType: .string) == "hello\n复制 🌍")
    #expect(pasteboard.string(forType: .init("org.nspasteboard.source")) == AppIdentity.bundleID)
    #expect(pasteboard.data(forType: .rtf) == nil)
    #expect(!TextClipboard.write("", to: pasteboard))
    #expect(pasteboard.string(forType: .string) == "hello\n复制 🌍")
}

@MainActor @Test func aStreamKeepsSelectionUntilTheResultChanges() {
    let view = ResultTextView(frame: .zero)
    let start = "Translate 🌍 这里"
    view.display(start, generation: 1, original: false, highlight: nil)
    let selected = (start as NSString).range(of: "🌍 这里")
    view.setSelectedRange(selected)
    view.display(start + "继续", generation: 1, original: false, highlight: nil)
    #expect(view.selectedText == "🌍 这里")
    #expect(view.selectedRange() == selected)
    view.display(start + "继续。", generation: 2, original: false, highlight: nil)
    #expect(view.selectedText == nil)
    view.selectAll(nil)
    #expect(view.selectedText == start + "继续。")
    view.display("Replacement", generation: 2, original: false, highlight: nil)
    #expect(view.selectedText == nil)
}

@MainActor @Test func accessibilityCanProbeReadOnlyViewsWithANilSelector() {
    let views: [NSTextView] = [ResultTextView(frame: .zero), SelectableTextView(frame: .zero, textContainer: nil)]
    for view in views {
        #expect(!view.responds(to: nil))
        #expect(!view.responds(to: #selector(NSText.paste(_:))))
        #expect(view.responds(to: #selector(NSText.copy(_:))))
    }
}

@Test func editingAnOriginalRetainsChoicesButDropsOldResults() {
    var model = PopoverModel()
    _ = model.send(.begin(.init(text: "hover", origin: .selection), target: "ja", engine: .apple,
                          recents: [], sourceLanguage: "en"))
    let previous = model.generation
    #expect(model.send(.submitText(" \n ")).isEmpty)
    #expect(previous == model.generation)
    let effects = model.send(.submitText("  hello\nworld  "))
    #expect(model.source?.text == "hello\nworld")
    #expect(model.pickedSource == "en")
    #expect(model.target == "ja")
    #expect(effects.count == 1)
    _ = model.send(.event(.piece("old answer"), generation: previous))
    #expect(model.translation.isEmpty)
    _ = model.send(.close)
    #expect(model.send(.submitText("stale")).isEmpty)
}

@Test func tryEnglishOnlyAppearsForAnAutomaticLatinLookupThatFailed() {
    var model = PopoverModel()
    _ = model.send(.begin(.init(text: "bonjour", origin: .selection), target: nil, engine: .apple, recents: []))
    #expect(!model.canTryEnglish)
    _ = model.send(.failed(.languagePackMissing(.init(source: "fr", target: "zh-Hans")), generation: model.generation))
    #expect(model.canTryEnglish)
    _ = model.send(.pickSource("fr"))
    _ = model.send(.failed(.failed("missing"), generation: model.generation))
    #expect(!model.canTryEnglish)
    _ = model.send(.begin(.init(text: "東京", origin: .selection), target: nil, engine: .apple, recents: []))
    _ = model.send(.failed(.failed("missing"), generation: model.generation))
    #expect(!model.canTryEnglish)
}

@MainActor @Test func typedTextRequiresSubmissionAndOptingOutClearsRecognition() async throws {
    let suite = "glossa-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = SettingsStore(defaults: defaults)
    store.chooseEngine(.apple)
    let controller = TranslationController(environment: .stubbed(), store: store)
    controller.enterText(at: .zero)
    controller.submitText("  \n ")
    #expect(controller.model.phase == .entering)
    #expect(controller.task == nil)
    controller.submitText(" hover ")
    await controller.task?.value
    #expect(controller.model.phase == .done)
    #expect(store.translations.analysis(for: "hover")?.source == TargetLanguageRule.english)
    #expect(store.translations.analysis(for: "Hover") == nil)
    store.reusesTranslations = false
    #expect(store.translations.analysis(for: "hover") == nil)
    #expect(controller.makeTranslator(.apple).cache == nil)
    #expect(!SettingsStore(defaults: defaults).reusesTranslations)
    controller.close()
    controller.submitText("stale")
    #expect(controller.task == nil)
}

private struct DeferredEngine: TranslationEngine {
    let kind: EngineKind
    let displayName = "Deferred"
    let stream: AsyncThrowingStream<String, Error>
    func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> { stream }
}

private struct PreviewProvider: EngineProviding {
    let remote: DeferredEngine
    let slowStatus: Bool

    func engine(_ kind: EngineKind, settings: EngineSettings) -> any TranslationEngine {
        if kind == remote.kind { return remote }
        return DeferredEngine(kind: .apple, stream: AsyncThrowingStream {
            $0.yield("本机预览")
            $0.finish()
        })
    }

    func status(of kind: EngineKind, settings: EngineSettings) async -> EngineStatus {
        if slowStatus, kind == remote.kind {
            try? await Task.sleep(for: .milliseconds(350))
        }
        return .ready
    }
}

@MainActor @Test(arguments: [false, true])
func aLocalPreviewDoesNotCompleteOrChangeTheRequestedTranslation(slowStatus: Bool) async throws {
    let suite = "glossa-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = SettingsStore(defaults: defaults)
    store.chooseEngine(.googleCloud)
    let (stream, reply) = AsyncThrowingStream<String, Error>.makeStream()
    var environment = AppEnvironment.stubbed()
    environment.engines = PreviewProvider(remote: DeferredEngine(kind: .googleCloud, stream: stream), slowStatus: slowStatus)
    let controller = TranslationController(environment: environment, store: store)
    controller.translate(.init(text: "hello", origin: .selection), at: .zero)
    // Other main-actor AppKit fixtures can occupy several seconds in a
    // parallel run. This test checks ordering against a held response.
    let deadline = ContinuousClock.now.advanced(by: .seconds(8))
    while controller.model.preview == nil, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(controller.model.phase == .loading)
    #expect(controller.model.preview == "本机预览")
    #expect(controller.model.translation.isEmpty)
    #expect(controller.model.answeringEngine == .googleCloud)
    reply.yield("你好")
    reply.finish()
    await controller.task?.value
    #expect(controller.model.preview == nil)
    #expect(controller.model.translation == "你好")
    #expect(controller.model.phase == .done)
    controller.close()
}

@Test func aLateLocalPreviewCannotReplaceAnAnswerOrAnotherLookup() {
    var model = PopoverModel()
    _ = model.send(.begin(.init(text: "hello", origin: .selection), target: nil, engine: .chatGPT, recents: []))
    let first = model.generation
    _ = model.send(.submitText("goodbye"))
    _ = model.send(.preview("late", generation: first))
    #expect(model.preview == nil)
    _ = model.send(.event(.piece("再"), generation: model.generation))
    _ = model.send(.preview("late", generation: model.generation))
    #expect(model.preview == nil)
    #expect(model.translation == "再")
    _ = model.send(.event(.fellBack(from: .chatGPT, to: .apple, reason: .timeout), generation: model.generation))
    _ = model.send(.preview("late", generation: model.generation))
    #expect(model.preview == nil)
    #expect(model.translation.isEmpty)
}

@MainActor @Test func canonicallyEquivalentReplacementsCopyTheExactUnicodeText() {
    let view = ResultTextView(frame: .zero)
    view.display("Cafe\u{301}", generation: 1, original: false, highlight: nil)
    view.display("Café!", generation: 1, original: false, highlight: nil)
    #expect(Array(view.string.utf16) == Array("Café!".utf16))
}

@MainActor @Test func readyEnginesAreOfferedWithoutChangingTheDefault() throws {
    let suite = "glossa-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = SettingsStore(defaults: defaults)
    store.noteEngineStatuses([.apple: .ready, .chatGPT: .ready])
    #expect(store.settings.engines.preferred == .apple)
    #expect(store.recentlyReady == [.chatGPT, .apple])
}

@MainActor @Test func quickLookupsSkipTheSpinnerAndCancelledReadsNeverReopenThePanel() async throws {
    let suite = "glossa-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = SettingsStore(defaults: defaults)
    store.chooseEngine(.apple)
    let controller = TranslationController(environment: .stubbed(), store: store)
    var shown: [CGPoint] = []
    controller.present = { shown.append($0) }
    let first = SourceText(text: "hello", origin: .selection)
    let point = CGPoint(x: 100, y: 50)
    controller.translate(first, at: point)
    #expect(controller.model.phase == .loading)
    #expect(controller.displayed.phase == .hidden)
    await controller.task?.value
    #expect(controller.displayed.phase == .done)
    #expect(shown == [point])
    let original = controller.model.translation

    controller.translate(.init(text: "other", origin: .selection), at: .zero)
    controller.translate(first, at: point)
    #expect(controller.task == nil)
    #expect(controller.displayed.phase == .done)
    #expect(controller.displayed.translation == original)
    #expect(shown == [point, point])
    controller.translate(.init(text: "cancel", origin: .selection), at: .zero)
    controller.close()
    try await Task.sleep(for: .milliseconds(50))
    #expect(shown == [point, point])
    #expect(controller.displayed.phase == .hidden)
    #expect(controller.displayed.source == nil)
}

@Test func fallbackHighlightsAppleEvenWhenReadinessHasNotArrived() {
    var model = PopoverModel()
    _ = model.send(.begin(.init(text: "hello", origin: .selection), target: nil, engine: .claudeCode, recents: []))
    #expect(model.activeEngine == .claudeCode)
    _ = model.send(.event(.fellBack(from: .claudeCode, to: .apple, reason: .timeout), generation: model.generation))
    #expect(model.requestedEngine == .claudeCode)
    #expect(model.activeEngine == .apple)
    #expect(model.engineChoices == [.claudeCode, .apple])
    _ = model.send(.readyEngines([.claudeCode, .apple]))
    #expect(model.engineChoices == [.claudeCode, .apple])
    _ = model.send(.pickEngine(.claudeCode))
    #expect(model.activeEngine == .claudeCode)
    #expect(model.fallbackNote == nil)
}

@Test func arbitrarySelectionCanReturnToTheCompletedSentenceWithoutAnotherRequest() {
    var model = PopoverModel()
    let source = SourceText(text: "This is a whole sentence to translate.", origin: .selection)
    _ = model.send(.begin(source, target: nil, engine: .apple, recents: []))
    _ = model.send(.event(.piece("这是需要翻译的完整句子。"), generation: model.generation))
    _ = model.send(.finished(generation: model.generation))
    #expect(model.send(.lookupSelection("unrelated")).isEmpty)
    let first = model.generation
    _ = model.send(.lookupSelection("  whole sentence  "))
    #expect(model.source?.text == "whole sentence" && model.isLookingUpWord)
    #expect(model.generation != first)
    let word = model.generation
    #expect(model.send(.toggleWord) == [.cancel])
    #expect(model.phase == .done)
    #expect(model.source == source && !model.isLookingUpWord)
    _ = model.send(.event(.piece("late"), generation: word))
    #expect(model.translation == "这是需要翻译的完整句子。")
    _ = model.send(.lookupSelection("translate"))
    _ = model.send(.pickEngine(.chatGPT))
    let changed = model.send(.toggleWord)
    #expect(changed.contains { if case .translate(_, .chatGPT, _) = $0 { true } else { false } })
    #expect(model.phase == .loading && model.translation.isEmpty)
}

@Test func swapRequiresAFinishedAnswerAndReversesBothTheTextAndLanguages() {
    var model = PopoverModel()
    _ = model.send(.begin(.init(text: "This is our little house.", origin: .selection),
                          target: "zh-Hans", engine: .apple, recents: ["ja"], sourceLanguage: "en"))
    _ = model.send(.event(.piece("这是我们的小屋。"), generation: model.generation))
    #expect(model.send(.swapLanguages).isEmpty)
    _ = model.send(.finished(generation: model.generation))
    let effects = model.send(.swapLanguages)
    #expect(model.source?.text == "这是我们的小屋。")
    #expect(model.pickedSource == "zh-Hans" && model.target == "en")
    #expect(model.translation.isEmpty && model.phase == .loading)
    #expect(effects.contains(.saveRecents(["en", "ja"])))
}

@MainActor
@Test func editingCanBeCancelledOrSubmittedWithAnExplicitProvider() async throws {
    let suite = "glossa-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = SettingsStore(defaults: defaults)
    store.chooseEngine(.apple)
    let controller = TranslationController(environment: .stubbed(), store: store)
    defer { controller.close() }
    controller.translate(.init(text: "This is English.", origin: .selection), at: .zero)
    await controller.task?.value
    let completed = controller.displayed
    try #require(completed.phase == .done)
    controller.editOriginal()
    #expect(controller.isEditing)
    controller.submitDraft("  ", source: nil, target: nil, engine: .chatGPT)
    #expect(controller.isEditing)
    controller.escape()
    #expect(!controller.isEditing && controller.displayed == completed)
    controller.editOriginal()
    controller.submitDraft("New words.", source: "en", target: "fr", engine: .claudeCode)
    #expect(!controller.isEditing)
    #expect(controller.model.pickedSource == "en" && controller.model.target == "fr")
    #expect(controller.model.source?.text == "New words.")
    #expect(controller.model.requestedEngine == .claudeCode)
    #expect(store.settings.engines.preferred == .apple)
    #expect(store.settings.recentTargets.first == "fr")
}

@Test func aTransportOrEngineSetupErrorNeverRecommendsChangingLanguage() {
    for problem in [PopoverProblem.failed("Offline"), .engineNotSetUp("Model")] {
        var model = PopoverModel()
        _ = model.send(.begin(.init(text: "AI", origin: .selection), target: "zh-Hans", engine: .apple, recents: []))
        _ = model.send(.failed(problem, generation: model.generation))
        #expect(!model.canTryEnglish)
    }
}

@MainActor @Test func disjointSelectionsSurviveStreamingAndCopyAsSeparateLines() {
    let view = ResultTextView(frame: .zero)
    let value = "Alpha beta gamma"
    view.display(value, generation: 6, original: false, highlight: nil)
    let ranges = [NSValue(range: NSRange(location: 0, length: 5)), NSValue(range: NSRange(location: 11, length: 5))]
    view.setSelectedRanges(ranges, affinity: .downstream, stillSelecting: false)
    #expect(view.selectedText == "Alpha\ngamma")
    view.display(value + " delta", generation: 6, original: false, highlight: nil)
    #expect(view.selectedRanges == ranges)
    #expect(view.selectedText == "Alpha\ngamma")
}

@Test func contextKeepsTheOriginalAndItsCorrespondingTranslationTogether() throws {
    let text = "Keep consistent shots."
    let answer = "保持镜头一致。"
    let source = try #require(text.range(of: "shots"))
    let target = try #require(answer.range(of: "镜头"))
    let mapping = [NSRange(source, in: text): NSRange(target, in: answer)]
    let sentence = SourceText(text: text, origin: .hover, focusRange: source)
    var model = PopoverModel()
    _ = model.send(.begin(sentence, target: "zh-Hans", engine: .apple, recents: [], sourceLanguage: "en"))
    let generation = model.generation
    #expect(model.canAlign && model.meaning == nil)
    _ = model.send(.event(.piece(answer), generation: generation))
    _ = model.send(.event(.wordAlignment(mapping), generation: generation))
    _ = model.send(.finished(generation: generation))
    #expect(model.translation == answer)
    #expect(model.meaning == "镜头" && model.translationFocus == target)
    #expect(model.send(.toggleWord) == [.cancel])
    #expect(model.translation == "镜头" && model.meaning == nil)
    #expect(model.send(.toggleWord) == [.cancel])
    #expect(model.translation == answer && model.meaning == "镜头")
    _ = model.send(.pickEngine(.chatGPT))
    _ = model.send(.event(.piece("另一条回答"), generation: model.generation))
    _ = model.send(.finished(generation: model.generation))
    _ = model.send(.event(.wordAlignment(mapping), generation: generation))
    #expect(!model.canAlign && model.meaning == nil)
    _ = model.send(.close)
    #expect(!model.canAlign && model.meaning == nil)
}

@MainActor @Test func localContextDoesNotReopenAClosedLookup() async throws {
    let suite = "glossa-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = SettingsStore(defaults: defaults)
    store.chooseEngine(.apple)
    let controller = TranslationController(environment: .stubbed(), store: store)
    let text = "This is a fast train."
    let sentence = SourceText(text: text, origin: .hover, focusRange: text.range(of: "train"))
    controller.translate(sentence, at: .zero)
    await controller.task?.value
    #expect(controller.displayed.phase == .done && controller.displayed.meaning == nil)
    controller.translate(sentence, at: .zero, engine: .chatGPT)
    let pending = controller.task
    controller.close()
    await pending?.value
    #expect(controller.displayed.phase == .hidden && controller.displayed.meaning == nil)
}

@Test func aSelectedOccurrenceUsesItsOwnMeaningAndSurvivesTheReturnTrip() throws {
    let text = "The duck will duck."
    let first = try #require(text.range(of: "duck"))
    let second = try #require(text.range(of: "duck", options: .backwards))
    let sentence = SourceText(text: text, origin: .hover, focusRange: first)
    let answer = "鸭子会躲开。"
    let firstRange = NSRange(first, in: text)
    let secondRange = NSRange(second, in: text)
    var model = PopoverModel()
    _ = model.send(.begin(sentence, target: "zh-Hans", engine: .apple, recents: []))
    let generation = model.generation
    _ = model.send(.event(.piece(answer), generation: generation))
    _ = model.send(.event(.wordAlignment([firstRange: NSRange(location: 0, length: 2),
                                         secondRange: NSRange(location: 3, length: 2)]), generation: generation))
    _ = model.send(.finished(generation: generation))
    #expect(model.meaning == "鸭子")
    #expect(model.translationFocus(for: secondRange) == answer.range(of: "躲开"))
    #expect(model.send(.lookupSelection("duck", range: secondRange)) == [.cancel])
    #expect(model.translation == "躲开")
    #expect(model.send(.toggleWord) == [.cancel])
    #expect(model.translation == answer && model.meaning == "鸭子")
    #expect(model.translationFocus(for: secondRange) == answer.range(of: "躲开"))
    #expect(model.send(.lookupSelection("will", range: secondRange)) != [.cancel])
    #expect(model.translation.isEmpty && model.phase == .loading)
}

@MainActor
@Test func longLookupRevealsFocusWhenTheViewportArrivesLateAndRespectsManualScrolling() async throws {
    let text = String(repeating: "A small boat is still visible near the shore.\n", count: 14) + "The lighthouse"
    let focus = (text as NSString).range(of: "lighthouse")
    let view = ResultTextView(frame: NSRect(x: 0, y: 0, width: 360, height: 480))
    view.isEditable = false
    view.isVerticallyResizable = true
    view.textContainer?.widthTracksTextView = true
    view.display(text, generation: 1, original: true, highlight: focus)
    // AppKit may not attach the scroll view until after the first main queue turn.
    await withCheckedContinuation { resumed in
        DispatchQueue.main.async { resumed.resume() }
    }
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 360, height: 88))
    scroll.documentView = view
    let manager = try #require(view.layoutManager)
    let container = try #require(view.textContainer)
    manager.ensureLayout(for: container)
    let glyphs = manager.glyphRange(forCharacterRange: focus, actualCharacterRange: nil)
    let word = manager.boundingRect(forGlyphRange: glyphs, in: container)
    view.setFrameSize(NSSize(width: 360, height: ceil(manager.usedRect(for: container).height)))
    scroll.layoutSubtreeIfNeeded()
    view.viewWillDraw()
    #expect(word.minY > scroll.contentSize.height)
    #expect(view.visibleRect.contains(word))

    view.scroll(.zero)
    scroll.setFrameSize(NSSize(width: 280, height: 88))
    view.setFrameSize(NSSize(width: 280, height: view.frame.height))
    manager.ensureLayout(for: container)
    scroll.layoutSubtreeIfNeeded()
    view.display(text, generation: 1, original: true, highlight: focus)
    view.viewWillDraw()
    #expect(view.visibleRect.minY == 0)

    // Dragging hides the highlight. Deselecting restores it, not the initial scroll position.
    view.setSelectedRange(NSRange(location: 0, length: 7))
    view.display(text, generation: 1, original: true, highlight: nil)
    view.viewWillDraw()
    #expect(view.selectedText == "A small")
    view.setSelectedRange(NSRange(location: 0, length: 0))
    view.display(text, generation: 1, original: true, highlight: focus)
    view.viewWillDraw()
    #expect(view.visibleRect.minY == 0)

    view.display(text, generation: 2, original: true, highlight: focus)
    view.setSelectedRange(NSRange(location: 0, length: 7))
    view.viewWillDraw()
    #expect(view.visibleRect.minY == 0)
    #expect(view.selectedText == "A small")

    // A genuinely new lookup may point at the same UTF-16 range.
    view.display(text, generation: 3, original: true, highlight: focus)
    view.viewWillDraw()
    #expect(view.visibleRect.minY > 0)
}

@MainActor @Test func hoverAfterSlowCaptureStartsBeforeAnotherLoadingLayout() async throws {
    let suite = "glossa-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = SettingsStore(defaults: defaults)
    store.chooseEngine(.apple)
    let controller = TranslationController(environment: .stubbed(), store: store)
    controller.send(.capturing)
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while controller.displayed.phase == .hidden, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(controller.displayed.phase == .loading)
    let text = StubPointerTextReader.sample
    let source = SourceText(text: text, origin: .hover, focusRange: text.range(of: "jumps"))
    controller.translate(source, at: .zero)
    #expect(controller.model.source?.text == text)
    #expect(controller.displayed.source == nil)
    await controller.task?.value
    #expect(controller.displayed.source?.text == text)
    #expect(controller.displayed.phase == .done)
    #expect(!controller.displayed.translation.isEmpty)
}

let aiEngines: [EngineKind] = [.chatGPT, .apiKey, .claudeCode, .gemini]

@MainActor @Test(arguments: aiEngines)
func failedAIStaysSelectedUntilTheUserChoosesApple(kind: EngineKind) async throws {
    let name = "glossa-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let store = SettingsStore(defaults: defaults)
    store.chooseEngine(.apple)
    let (stream, reply) = AsyncThrowingStream<String, Error>.makeStream()
    var environment = AppEnvironment.stubbed()
    environment.engines = PreviewProvider(remote: DeferredEngine(kind: kind, stream: stream), slowStatus: false)
    let controller = TranslationController(environment: environment, store: store)
    defer { controller.close() }

    controller.translate(.init(text: "Glossa", origin: .selection), at: .zero, engine: kind)
    let translator = controller.makeTranslator(kind)
    #expect(translator.fallback == nil)
    reply.finish(throwing: EngineError.timeout)
    await controller.task?.value
    #expect(controller.model.activeEngine == kind)
    #expect(controller.model.phase == .problem(PopoverProblem(EngineError.timeout)))
    #expect(controller.model.translation.isEmpty)
    #expect(controller.model.fallbackNote == nil)
    controller.send(.pickEngine(.apple))
    await controller.task?.value
    #expect(controller.model.activeEngine == .apple)
    #expect(controller.model.phase == .done)
    #expect(controller.model.translation == "本机预览")
    #expect(store.settings.engines.preferred == .apple)
}

@Test(arguments: ["Glossa", "hover", "AI", "e-mail", "don’t"], aiEngines)
func aiGlossOnlyAppliesToIsolatedTerms(text: String, kind: EngineKind) throws {
    var model = PopoverModel()
    let effects = model.send(.begin(SourceText(text: text, origin: .hover), target: "zh-Hans",
                                    engine: kind, recents: [], sourceLanguage: "en"))
    guard case .translate(let request, _, _) = effects.last else { Issue.record("No request"); return }
    #expect(request.isTermLookup)
    _ = model.send(.event(.piece(text), generation: model.generation))
    _ = model.send(.finished(generation: model.generation))
    #expect(model.unchangedTerm)
    guard case .translate(let local, _, _) = model.send(.pickEngine(.apple)).last else {
        Issue.record("No manual local request")
        return
    }
    #expect(!local.isTermLookup)
    #expect(!model.unchangedTerm)
}

@Test(arguments: ["AI VIDEO AGENT,", "https://example.org", "AX-941", "这是一个完整句子", "32", "user@example.com"], aiEngines)
func aiTranslatesSentencesAndIdentifiersWithoutAGloss(text: String, kind: EngineKind) {
    var model = PopoverModel()
    let effects = model.send(.begin(SourceText(text: text, origin: .selection), target: "zh-Hans",
                                    engine: kind, recents: []))
    guard case .translate(let request, _, _) = effects.last else { Issue.record("No request"); return }
    #expect(!request.isTermLookup)
    #expect(!model.isSingleTerm)
}

@MainActor @Test(arguments: aiEngines)
func slowAIResponseStaysInPlaceAndNextLookupUsesApple(kind: EngineKind) async throws {
    let name = "glossa-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let store = SettingsStore(defaults: defaults)
    store.chooseEngine(.apple)
    let (stream, reply) = AsyncThrowingStream<String, Error>.makeStream()
    var environment = AppEnvironment.stubbed()
    environment.engines = PreviewProvider(remote: DeferredEngine(kind: kind, stream: stream), slowStatus: false)
    let controller = TranslationController(environment: environment, store: store)
    defer { controller.close() }
    let text = SourceText(text: "Glossa", origin: .selection)
    controller.translate(text, at: .zero, engine: kind)
    try await Task.sleep(for: .milliseconds(200))
    #expect(controller.model.phase == .loading)
    #expect(controller.model.activeEngine == kind)
    #expect(controller.model.preview == nil)
    reply.yield("Glossa（专名）")
    reply.finish()
    await controller.task?.value
    #expect(controller.model.translation == "Glossa（专名）")
    #expect(controller.model.phase == .done)
    controller.translate(text, at: .zero, engine: kind)
    #expect(controller.task == nil)
    #expect(controller.displayed.translation == "Glossa（专名）")
    controller.translate(text, at: .zero)
    await controller.task?.value
    #expect(controller.model.activeEngine == .apple)
    #expect(controller.model.translation == "本机预览")
}

@Test func menuMeaningsKeepTheOriginalAnswerVisibleAndOnlyApplyToSingleEnglishWords() {
    var model = PopoverModel()
    for (text, answer, expected) in [("Open", "户外", "打开"), ("Paste", "糊", "粘贴"),
                                     ("Copy", "复制", nil), ("Save the file", "保存文件", nil)] {
        _ = model.send(.begin(SourceText(text: text, origin: .selection), target: "zh-Hans",
                              engine: .apple, recents: [], sourceLanguage: "en"))
        #expect(model.commandMeaning == nil)
        _ = model.send(.event(.piece(answer), generation: model.generation))
        _ = model.send(.finished(generation: model.generation))
        #expect(model.commandMeaning == expected)
        #expect(model.translation == answer)
        model.target = "fr"
        #expect(model.commandMeaning == nil)
    }
}

@MainActor @Test(arguments: aiEngines)
func incompleteAIAnswerClearsPartialTextAndKeepsTheDefault(kind: EngineKind) async throws {
    let suite = "glossa-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = SettingsStore(defaults: defaults)
    let (stream, reply) = AsyncThrowingStream<String, Error>.makeStream()
    var environment = AppEnvironment.stubbed()
    environment.engines = PreviewProvider(remote: DeferredEngine(kind: kind, stream: stream), slowStatus: false)
    let controller = TranslationController(environment: environment, store: store)
    defer { controller.close() }
    controller.translate(.init(text: "Open", origin: .selection), at: .zero, engine: kind)
    #expect(controller.makeTranslator(kind).fallback == nil)
    reply.yield("half")
    reply.finish(throwing: EngineError.incomplete)
    await controller.task?.value
    #expect(controller.model.activeEngine == kind)
    #expect(controller.model.phase == .problem(PopoverProblem(EngineError.incomplete)))
    #expect(controller.model.translation.isEmpty)
    #expect(controller.model.preview == nil)
    #expect(store.settings.engines.preferred == .apple)
}

@MainActor @Test func trialIgnoresDuplicateClicksAndDiscardsLateAnswers() async throws {
    let trial = EngineTrial()
    let (old, late) = AsyncThrowingStream<String, Error>.makeStream()
    let original = PreviewProvider(remote: DeferredEngine(kind: .gemini, stream: old), slowStatus: false)
    trial.start(.gemini, provider: original, settings: .init())
    let first = try #require(trial.task)
    trial.start(.gemini, provider: original, settings: .init())
    #expect(first == trial.task)
    trial.stop()
    #expect(trial.phase == .idle)
    let (fresh, reply) = AsyncThrowingStream<String, Error>.makeStream()
    trial.start(.chatGPT, provider: PreviewProvider(remote: .init(kind: .chatGPT, stream: fresh), slowStatus: false), settings: .init())
    late.yield("stale")
    late.finish()
    reply.yield(" ")
    reply.yield("会议")
    reply.yield("在 9:30 开始。")
    reply.finish()
    await first.value
    await trial.task?.value
    #expect(trial.translation == "会议在 9:30 开始。")
    guard case let .finished(firstMS, total) = trial.phase else { Issue.record("Missing timings"); return }
    #expect(total >= firstMS && firstMS >= 0)
}

@MainActor @Test func failedTrialIsNotAResponseFromApple() async {
    let trial = EngineTrial()
    let (stream, reply) = AsyncThrowingStream<String, Error>.makeStream()
    trial.start(.gemini, provider: PreviewProvider(remote: .init(kind: .gemini, stream: stream), slowStatus: false), settings: .init())
    reply.yield("partial")
    reply.finish(throwing: EngineError.rateLimited)
    await trial.task?.value
    #expect(trial.phase == .failed(PopoverProblem(EngineError.rateLimited)))
    #expect(trial.translation.isEmpty)
}
