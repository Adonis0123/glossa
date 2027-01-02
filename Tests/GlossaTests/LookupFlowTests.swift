import AppKit
import AVFAudio
import GlossaCore
import GlossaEngines
import Synchronization
import Testing
@testable import Glossa

@MainActor func temporaryStore(_ engine: EngineKind) throws -> (SettingsStore, UserDefaults, () -> Void) {
    let suite = "glossa-\(UUID())"; let defaults = try #require(UserDefaults(suiteName: suite))
    let store = SettingsStore(defaults: defaults); store.chooseEngine(engine)
    return (store, defaults, { defaults.removePersistentDomain(forName: suite) })
}

@Test func switchingBetweenSentenceAndWordIgnoresLateReplies() throws {
    let text = "Move to hover over a link."; let sentence = SourceText(text: text, origin: .hover, focusRange: text.range(of: "hover"))
    var model = PopoverModel(); _ = model.send(.begin(sentence, target: nil, engine: .apple, recents: []))
    let original = model.generation; _ = model.send(.toggleWord)
    #expect(model.source?.text == "hover" && model.detectedSource == "en" && model.isLookingUpWord)
    _ = model.send(.event(.piece("late"), generation: original)); #expect(model.translation.isEmpty)
    _ = model.send(.pickTarget("ja")); _ = model.send(.toggleWord)
    #expect(model.source == sentence && model.target == "ja" && !model.isLookingUpWord)
    _ = model.send(.capturing); #expect(model.sentence == nil && model.detectedSource == nil)
}

@MainActor @Test func changingConfigurationOrCredentialsInvalidatesTranslations() async throws {
    let (store, _, cleanUp) = try temporaryStore(.apple); defer { cleanUp() }
    let first = store.translations; store.settings.recentTargets = ["ja"]; #expect(first === store.translations)
    store.settings.engines.apiKey.model = "other"; #expect(first !== store.translations)
    let second = store.translations; let environment = AppEnvironment.stubbed(); let setup = EngineSetup(environment: environment, store: store)
    try await setup.saveSecret("  test-key\n", for: .apiKey); #expect(try environment.secrets.secret(for: .apiKey) == "test-key")
    try await setup.saveSecret("   ", for: .apiKey); #expect(try environment.secrets.secret(for: .apiKey) == nil && second !== store.translations)
    let third = store.translations; try await setup.signOutChatGPT(); #expect(third !== store.translations)
}

@MainActor @Test func plainTextCopyPreservesLineBreaksAndIdentifiesExplicitCopies() {
    let pasteboard = NSPasteboard.withUniqueName(); defer { pasteboard.releaseGlobally() }
    #expect(TextClipboard.write("hello\n复制 🌍", to: pasteboard))
    #expect(pasteboard.string(forType: .string) == "hello\n复制 🌍" && pasteboard.string(forType: .init("org.nspasteboard.source")) == AppIdentity.bundleID && pasteboard.data(forType: .rtf) == nil)
    #expect(!TextClipboard.write("", to: pasteboard) && pasteboard.string(forType: .string) == "hello\n复制 🌍")
}

@Test func tryEnglishOnlyAppearsForAnAutomaticLatinLookupThatFailed() {
    var model = PopoverModel()
    _ = model.send(.begin(.init(text: "bonjour", origin: .selection), target: nil, engine: .apple, recents: [])); #expect(!model.canTryEnglish)
    _ = model.send(.failed(.languagePackMissing(.init(source: "fr", target: "zh-Hans")), generation: model.generation)); #expect(model.canTryEnglish)
    _ = model.send(.pickSource("fr")); _ = model.send(.failed(.failed("missing"), generation: model.generation)); #expect(!model.canTryEnglish)
    _ = model.send(.begin(.init(text: "東京", origin: .selection), target: nil, engine: .apple, recents: [])); _ = model.send(.failed(.failed("missing"), generation: model.generation)); #expect(!model.canTryEnglish)
    _ = model.send(.begin(.init(text: "AI", origin: .selection), target: nil, engine: .apple, recents: [])); _ = model.send(.failed(.engineNotSetUp("Model"), generation: model.generation)); #expect(!model.canTryEnglish)
}

@MainActor @Test func typedTextRequiresSubmissionAndOptingOutClearsRecognition() async throws {
    let (store, defaults, cleanUp) = try temporaryStore(.apple); defer { cleanUp() }
    let controller = TranslationController(environment: .stubbed(), store: store)
    controller.enterText(at: .zero); controller.submitText("  \n "); #expect(controller.model.phase == .entering && controller.task == nil)
    controller.submitText(" hover "); await controller.task?.value
    #expect(controller.model.phase == .done && store.translations.analysis(for: "hover")?.source == TargetLanguageRule.english && store.translations.analysis(for: "Hover") == nil)
    store.reusesTranslations = false
    #expect(store.translations.analysis(for: "hover") == nil && controller.makeTranslator(.apple).cache == nil && !SettingsStore(defaults: defaults).reusesTranslations)
    controller.close(); controller.submitText("stale"); #expect(controller.task == nil)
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

@MainActor private func deferredLookup(_ kind: EngineKind, preferred: EngineKind = .apple, slowStatus: Bool = false) throws
    -> (TranslationController, AsyncThrowingStream<String, Error>.Continuation, () -> Void) {
    let (store, _, cleanUp) = try temporaryStore(preferred)
    let (stream, reply) = AsyncThrowingStream<String, Error>.makeStream()
    var environment = AppEnvironment.stubbed()
    environment.engines = PreviewProvider(remote: DeferredEngine(kind: kind, stream: stream), slowStatus: slowStatus)
    return (TranslationController(environment: environment, store: store, firstPieceTimeout: .seconds(60)), reply, cleanUp)
}

@MainActor @Test(arguments: [false, true])
func aLocalPreviewDoesNotCompleteOrChangeTheRequestedTranslation(slowStatus: Bool) async throws {
    let (controller, reply, cleanUp) = try deferredLookup(.googleCloud, preferred: .googleCloud, slowStatus: slowStatus)
    defer { cleanUp() }
    let source = SourceText(text: "hello", origin: .selection)
    if !slowStatus {
        controller.translate(source, at: .zero, engine: .apple)
        await controller.task?.value
    }
    controller.translate(source, at: .zero)
    if !slowStatus { #expect(controller.model.preview == "本机预览") }
    // WHY: Parallel AppKit fixtures can delay the main actor. The held response controls ordering.
    await waitUntil(polls: 800) { controller.model.preview != nil && controller.model.answeringEngine != nil }
    #expect(controller.model.phase == .loading)
    #expect(controller.model.preview == "本机预览")
    #expect(controller.model.translation.isEmpty)
    #expect(controller.speechRequest(.translation) == nil)
    #expect(controller.model.answeringEngine == .googleCloud)
    reply.yield("你好")
    reply.finish()
    await controller.task?.value
    #expect(controller.model.preview == nil)
    #expect(controller.model.translation == "你好")
    #expect(controller.speechRequest(.translation) == SpeechRequest("你好", language: "zh-CN"))
    #expect(controller.model.phase == .done)
    controller.close()
}

@MainActor @Test func quickLookupsSkipTheSpinnerAndCancelledReadsNeverReopenThePanel() async throws {
    let (store, _, cleanUp) = try temporaryStore(.apple)
    defer { cleanUp() }
    let controller = TranslationController(environment: .stubbed(), store: store)
    var shown: [CGPoint] = []
    controller.present = { shown.append($0) }
    let text = "This is a fast train."
    let first = SourceText(text: text, origin: .hover, focusRange: text.range(of: "train"))
    let point = CGPoint(x: 100, y: 50)
    controller.translate(first, at: point)
    #expect(controller.model.phase == .loading)
    #expect(controller.displayed.phase == .hidden)
    await controller.task?.value
    #expect(controller.displayed.phase == .done && controller.displayed.meaning == nil)
    #expect(shown == [point])
    let original = controller.model.translation

    controller.translate(.init(text: "other", origin: .selection), at: .zero)
    controller.translate(first, at: point)
    #expect(controller.task == nil)
    #expect(controller.displayed.phase == .done)
    #expect(controller.displayed.translation == original)
    #expect(shown == [point, point])
    controller.translate(first, at: .zero, engine: .chatGPT)
    let pending = controller.task
    controller.close()
    await pending?.value
    try await Task.sleep(for: .milliseconds(50))
    #expect(shown == [point, point])
    #expect(controller.displayed.phase == .hidden && controller.displayed.meaning == nil)
    #expect(controller.displayed.source == nil)

    controller.translate(.init(text: text, origin: .selection), at: point)
    #expect(controller.displayed.canAlign && controller.task == nil)
    controller.send(.focusWord(at: 10, generation: controller.model.generation))
    #expect(controller.displayed.source?.focusWord == "fast" && controller.task == nil)
}

@Test func swapRequiresAFinishedAnswerAndReversesBothTheTextAndLanguages() {
    var model = PopoverModel()
    _ = model.send(.begin(.init(text: "This is our little house.", origin: .selection), target: "zh-Hans", engine: .apple, recents: ["ja"], sourceLanguage: "en"))
    _ = model.send(.event(.piece("这是我们的小屋。"), generation: model.generation)); #expect(model.send(.swapLanguages).isEmpty)
    _ = model.send(.finished(generation: model.generation)); let effects = model.send(.swapLanguages)
    #expect(model.source?.text == "这是我们的小屋。" && model.pickedSource == "zh-Hans" && model.target == "en" && model.translation.isEmpty && model.phase == .loading && effects.contains(.saveRecents(["en", "ja"])))
}

@MainActor
@Test func editingCanBeCancelledOrSubmittedWithAnExplicitProvider() async throws {
    let (store, defaults, cleanUp) = try temporaryStore(.apple)
    defer { cleanUp() }
    let controller = TranslationController(environment: .stubbed(), store: store)
    defer { controller.close() }
    controller.translate(.init(text: "This is English.", origin: .selection), at: .zero)
    await controller.task?.value
    let completed = controller.displayed
    try #require(completed.phase == .done)
    controller.editOriginal()
    #expect(controller.isEditing)
    controller.textSize = .automatic.stepped(by: 10)
    let reopened = SettingsStore(defaults: defaults)
    #expect(reopened.popoverTextSize.percent == 110 && reopened.imageTextSize == .automatic)
    #expect(controller.displayed == completed && controller.draft?.text == completed.source?.text)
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

@MainActor @Test func disjointSelectionsSurviveLayoutProbesStreamingAndResizing() {
    let view = ResultTextView(frame: CGRect(x: 0, y: 0, width: 358, height: 24))
    view.display("Alpha beta gamma", generation: 6, original: false, highlight: nil)
    let ranges = [NSValue(range: NSRange(location: 0, length: 5)), NSValue(range: NSRange(location: 11, length: 5))]
    view.setSelectedRanges(ranges, affinity: .downstream, stillSelecting: false)
    _ = view.measuredHeight(for: 0.375, maximum: 140)
    #expect(view.frame.width == 358)
    view.display(view.string + " delta", generation: 6, original: false, highlight: nil)
    let scale = ReadingSize.automatic.popoverScale(width: 790, height: 382, source: "一句话", translation: view.string)
    view.display(view.string, generation: 6, original: false, highlight: nil, fontScale: scale)
    #expect((view.font?.pointSize ?? 0) > Theme.FontSize.lg)
    #expect(view.selectedRanges == ranges)
    #expect(view.selectedText == "Alpha\ngamma")
    view.display("Replacement", generation: 7, original: false, highlight: nil)
    #expect(view.selectedText == nil)
}

@Test func aSelectedOccurrenceUsesItsOwnMeaningAndSurvivesTheReturnTrip() throws {
    let text = "The duck will duck.", first = try #require(text.range(of: "duck")), second = try #require(text.range(of: "duck", options: .backwards))
    let sentence = SourceText(text: text, origin: .hover, focusRange: first), answer = "鸭子会躲开。"
    let firstRange = NSRange(first, in: text), secondRange = NSRange(second, in: text)
    var model = PopoverModel(); _ = model.send(.begin(sentence, target: "zh-Hans", engine: .apple, recents: []))
    let generation = model.generation; _ = model.send(.event(.piece(answer), generation: generation))
    _ = model.send(.event(.wordAlignment([firstRange: NSRange(location: 0, length: 2), secondRange: NSRange(location: 3, length: 2)]), generation: generation))
    _ = model.send(.finished(generation: generation))
    #expect(model.meaning == "鸭子" && model.translationFocus(for: secondRange) == answer.range(of: "躲开"))
    #expect(model.send(.focusWord(at: secondRange.location, generation: generation)).isEmpty)
    #expect(model.meaning == "躲开" && model.generation == generation && model.translation == answer)
    _ = model.send(.focusWord(at: firstRange.location, generation: generation - 1))
    #expect(model.meaning == "躲开")
    _ = model.send(.focusWord(at: firstRange.location, generation: generation))
    #expect(model.send(.lookupSelection("duck", range: secondRange)) == [.cancel] && model.translation == "躲开")
    #expect(model.send(.toggleWord) == [.cancel] && model.translation == answer && model.meaning == "鸭子" && model.translationFocus(for: secondRange) == answer.range(of: "躲开"))
    #expect(model.send(.lookupSelection("will", range: secondRange)) != [.cancel] && model.translation.isEmpty && model.phase == .loading)
}

@MainActor @Test func hoverAfterSlowCaptureStartsBeforeAnotherLoadingLayout() async throws {
    let (store, _, cleanUp) = try temporaryStore(.apple)
    defer { cleanUp() }
    let controller = TranslationController(environment: .stubbed(), store: store)
    controller.send(.capturing)
    #expect(controller.displayed.phase == .hidden)
    await controller.revealTask?.value
    try #require(controller.displayed.phase == .loading)
    let source = try await StubPointerTextReader().sourceText(at: .zero)
    #expect(source.focusWord == "book")
    controller.translate(source, at: .zero, source: "en", target: "zh-Hant")
    #expect(controller.model.source?.text == source.text)
    #expect(controller.displayed.source == nil)
    await controller.task?.value
    #expect(controller.displayed.source?.text == source.text)
    #expect(controller.displayed.phase == .done)
    #expect(!controller.displayed.translation.isEmpty)
    #expect(controller.speechRequest(.original) == SpeechRequest(source.text, language: "en"))
    #expect(controller.speechRequest(.translation)?.voiceLanguage == "zh-TW")
    controller.toggleSpeech(.original)
    #expect(controller.speech.phase(for: controller, side: .original) == .preparing)
    controller.send(.toggleWord)
    #expect(controller.speech.phase(for: controller, side: .original) == .idle)
    await controller.task?.value
    #expect(controller.speechRequest(.original)?.text == "book")
    controller.close()
}

@MainActor private final class FakeSpeechPlayer: SpeechAudioPlaying {
    var starts = 0, stops = 0, samples = 0, autoDrain = true, finished = false; private var drain: (@MainActor () -> Void)?
    func start(sampleRate: Int, onDrain: @escaping @MainActor () -> Void) throws { starts += 1; finished = false; drain = onDrain }
    func enqueue(_ data: [Float]) { samples += data.count }
    func finishScheduling() { finished = true; if autoDrain { let cb = drain; drain = nil; cb?() } }
    func stop() { stops += 1; drain = nil }
}

private final class CountingSpeechProvider: EngineProviding, @unchecked Sendable {
    let localCalls = Mutex(0), cloudCalls = Mutex(0), failCloud = Mutex(false), packs = StubSpeechPackManager(installed: [SpeechCatalog.defaultPackId])
    func engine(_ kind: EngineKind, settings: EngineSettings) -> any TranslationEngine { StubEngine(kind: kind) }
    func status(of kind: EngineKind, settings: EngineSettings) async -> EngineStatus { .ready }
    var speechPackManager: (any SpeechPackManaging)? { packs }
    func isCloudSpeechReady(provider: SpeechCloudProvider, settings: EngineSettings) -> Bool { true }
    func localSpeechEngine() -> (any SpeechSynthesizing)? { FakeTTS(backend: .localNeural, shouldFail: false) { [self] in self.localCalls.withLock { $0 += 1 } } }
    func cloudSpeechEngine(provider: SpeechCloudProvider, settings: EngineSettings) -> (any SpeechSynthesizing)? { FakeTTS(backend: .cloud, shouldFail: failCloud.withLock { $0 }) { [self] in self.cloudCalls.withLock { $0 += 1 } } }
    struct FakeTTS: SpeechSynthesizing {
        let backend: SpeechBackendKind, shouldFail: Bool, onCall: @Sendable () -> Void
        func synthesize(_ request: SpeechSynthesisRequest) -> AsyncThrowingStream<SpeechAudioChunk, Error> {
            AsyncThrowingStream { cont in
                onCall(); if shouldFail { cont.finish(throwing: SpeechEngineError.timeout); return }
                cont.yield(SpeechAudioChunk(samples: [Float](repeating: 0.1, count: 640), sampleRate: 16000)); cont.finish()
            }
        }
    }
}

@MainActor @Test func speechRoutingCacheSelectToReadSlowToggleAndRapidCancel() async throws {
    let (store, _, cleanUp) = try temporaryStore(.apple); defer { cleanUp() }
    let provider = CountingSpeechProvider(), player = FakeSpeechPlayer()
    var env = AppEnvironment.stubbed(); env.engines = provider; env.speech = SpeechPlayback(engines: provider, player: player)
    let controller = TranslationController(environment: env, store: store); defer { controller.close() }
    controller.translate(.init(text: "Can I book a window seat?", origin: .selection), at: .zero, source: "en", target: "zh-Hans"); await controller.task?.value
    controller.selectedOriginal = "window seat"; #expect(controller.speechRequest(.original) == SpeechRequest("window seat", language: "en", isSelection: true))
    controller.selectedOriginal = ""; player.autoDrain = false; controller.toggleSpeech(.original)
    await waitUntil(polls: 200) { env.speech.phase(for: controller, side: .original) == .speaking && player.finished }
    #expect(provider.localCalls.withLock { $0 } == 1 && provider.cloudCalls.withLock { $0 } == 0 && env.speech.activeBackend == .localNeural)
    env.speech.stop(for: controller); controller.toggleSpeech(.original)
    await waitUntil(polls: 200) { env.speech.phase(for: controller, side: .original) == .speaking && player.finished }
    #expect(provider.localCalls.withLock { $0 } == 1 && player.starts == 2)
    controller.toggleSpeechRate(); #expect(store.settings.speech.rate == .slow); env.speech.stop(for: controller); env.speech.retireCache()
    store.settings.speech.cloudEnabled = true; provider.failCloud.withLock { $0 = true }; controller.toggleSpeech(.original)
    await waitUntil(polls: 200) { env.speech.phase(for: controller, side: .original) == .speaking && env.speech.notice(for: controller) != nil }
    #expect(provider.cloudCalls.withLock { $0 } == 1 && env.speech.notice(for: controller) == UIStrings.Popover.speechFellBack)
    for i in 0..<100 { controller.toggleSpeech(i.isMultiple(of: 2) ? .original : .translation) }
    env.speech.stop(for: controller); #expect(env.speech.phase(for: controller, side: .original) == .idle && player.stops >= 100)
    #expect(CloudSpeechEngine.parseSampleRate(fromMime: "audio/L16;rate=24000") == 24000 && CloudSpeechEngine.pcm16LEToFloat(Data([0x00, 0x40])).count == 1)
}

@Test func automaticVoicePreservesAccentAndMissingChoicesFallBackWithinTheLanguage() {
    let system = SpeechVoice(id: "us", name: "US", language: "en-US", quality: .default), enhanced = SpeechVoice(id: "local", name: "Local", language: "en-US", quality: .enhanced), other = SpeechVoice(id: "gb", name: "UK", language: "en-GB", quality: .premium)
    let voices = SpeechVoices(language: "en", voices: [other, system, enhanced], systemID: system.id)
    #expect(voices.selected("missing")?.id == enhanced.id && voices.selected(other.id)?.id == other.id && SpeechVoices(language: "en-US", voices: [other], systemID: other.id).automatic == nil)
}

let aiEngines: [EngineKind] = [.chatGPT, .apiKey, .claudeCode, .gemini]

@MainActor @Test(arguments: aiEngines)
func failedAIStaysSelectedUntilTheUserChoosesApple(kind: EngineKind) async throws {
    let (controller, reply, cleanUp) = try deferredLookup(kind)
    defer { cleanUp() }
    defer { controller.close() }

    controller.translate(.init(text: "Glossa", origin: .selection), at: .zero, engine: kind)
    reply.yield("half")
    reply.finish(throwing: EngineError.incomplete)
    await controller.task?.value
    #expect(controller.model.activeEngine == kind)
    #expect(controller.model.phase == .problem(PopoverProblem(EngineError.incomplete)))
    #expect(controller.model.translation.isEmpty && controller.model.preview == nil)
    #expect(controller.model.fallbackNote == nil && controller.models != nil)
    // WHY: A model picked to compare answers must not become the saved one, or the next lookup is slow by surprise.
    if let saved = controller.models, let other = saved.presets.last {
        controller.pickModel(other.id)
        controller.send(.pickEngine(kind))
        #expect(controller.models?.current == other.id && controller.models?.saved == saved.saved && controller.model.phase == .loading)
        controller.pickModel(saved.saved)
        #expect(controller.models == saved)
    }
    controller.send(.pickEngine(.apple))
    await controller.task?.value
    #expect(controller.model.activeEngine == .apple && controller.models == nil)
    #expect(controller.model.phase == .done)
    #expect(controller.model.translation == "本机预览")
    #expect(controller.defaultEngine == .apple)
}

@Test(arguments: [
    ("Glossa", EngineKind.chatGPT), ("hover", .apiKey), ("AI", .claudeCode), ("e-mail", .gemini), ("don’t", .chatGPT),
])
func aiGlossOnlyAppliesToIsolatedTerms(text: String, kind: EngineKind) {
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
    for sentenceEngine in [kind, .apple] {
        let sentence = "Say \(text) again"
        _ = model.send(.begin(SourceText(text: sentence, origin: .hover), target: "zh-Hans", engine: sentenceEngine, recents: [], sourceLanguage: "en"))
        _ = model.send(.event(.started(sentenceEngine), generation: model.generation))
        _ = model.send(.event(.piece("译文"), generation: model.generation))
        _ = model.send(.finished(generation: model.generation))
        var effects = model.send(.lookupSelection(text, range: nil))
        if sentenceEngine == .apple { effects = model.send(.pickEngine(kind)) }
        guard case .translate(let word, _, _) = effects.last else { Issue.record("No word request"); return }
        #expect(word.isTermLookup && word.context == (sentenceEngine == kind ? sentence : nil))
    }
}

@Test(arguments: [
    ("AI VIDEO AGENT,", EngineKind.chatGPT), ("https://example.org", .apiKey), ("AX-941", .claudeCode),
    ("这是一个完整句子", .gemini), ("32", .chatGPT), ("user@example.com", .apiKey),
])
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
    let (controller, reply, cleanUp) = try deferredLookup(kind)
    defer { cleanUp() }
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
