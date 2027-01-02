import CoreGraphics
import Foundation
import GlossaCore
import Observation

@MainActor
@Observable
final class TranslationController: SpeechSource {
    // WHY: Actions need the newest generation even while the first spinner is delayed.
    private(set) var displayed = PopoverModel()
    private(set) var draft: TranslationDraft? {
        didSet {
            if draft?.text != oldValue?.text || draft?.source != oldValue?.source ||
                draft?.target != oldValue?.target || draft?.engine != oldValue?.engine {
                speech.stop(for: self)
            }
        }
    }
    private(set) var focusRequest = 0
    @ObservationIgnored private(set) var draftTask: Task<Void, Never>?
    private(set) var draftLookup: Task<Void, Never>?
    private(set) var captureNotice: CaptureError?
    private(set) var pasteTarget: PasteTarget?
    private(set) var pasteFailed = false
    // WHY: The target is fixed when the user presses Return. A later shortcut may point the window at another field.
    private var pendingPaste: PasteTarget?
    var pasteWaits: Bool { pendingPaste != nil }
    @ObservationIgnored private(set) var pasteTask: Task<Void, Never>?
    @ObservationIgnored private var setupGeneration: Int?
    private var editingGeneration: Int?
    var isEditing: Bool { editingGeneration == displayed.generation && displayed.source != nil }
    var isPinned = false
    // WHY: A pause in typing can start an on-device translation without the user finishing the draft.
    var keepsPopoverOpen: Bool { isPinned || isEditing || draft?.isEmpty == false }
    let resultFeedback = CopyFeedback()
    let selectionFeedback = CopyFeedback()
    var textSize: ReadingSize {
        get { store.popoverTextSize }
        set { store.popoverTextSize = newValue }
    }
    var recentTargets: [String] { store.settings.recentTargets }
    var speech: SpeechPlayback { environment.speech }
    var speechVoices: [String: String] { store.speechVoices }
    var speechPreferences: SpeechPreferences { store.settings.speech }
    var engineSettings: EngineSettings { store.settings.engines }
    var selectedOriginal = ""
    var selectedTranslation = ""

    func toggleSpeechRate() {
        store.settings.speech.rate = store.settings.speech.rate.toggled
    }

    func speechRequest(_ side: SpeechSide) -> SpeechRequest? {
        guard model.generation == displayed.generation else { return nil }
        switch side {
        case .original:
            if !selectedOriginal.allSatisfy(\.isWhitespace) {
                let lang = draft != nil
                    ? (draft?.source ?? (isEditing || displayed.source == nil ? draft?.detected : displayed.detectedSource))
                    : (displayed.pickedSource ?? displayed.detectedSource)
                return SpeechRequest(selectedOriginal, language: lang, isSelection: true)
            }
            if let draft {
                let detected = isEditing || displayed.source == nil ? draft.detected : displayed.detectedSource
                return SpeechRequest(draft.text, language: draft.source ?? detected)
            }
            guard let source = displayed.source else { return nil }
            return SpeechRequest(source.text, language: displayed.pickedSource ?? displayed.detectedSource)
        case .translation:
            if !selectedTranslation.allSatisfy(\.isWhitespace) {
                return SpeechRequest(selectedTranslation, language: displayed.target, isSelection: true)
            }
            guard displayed.phase == .done, !isEditing else { return nil }
            return SpeechRequest(displayed.translation, language: displayed.target)
        }
    }

    @discardableResult
    func handleSpeechShortcut(translationSide: Bool) -> Bool {
        if translationSide {
            guard speechRequest(.translation) != nil else { return false }
            toggleSpeech(.translation)
            return true
        }
        if !selectedTranslation.allSatisfy(\.isWhitespace), selectedOriginal.allSatisfy(\.isWhitespace) {
            toggleSpeech(.translation)
            return true
        }
        guard speechRequest(.original) != nil else { return false }
        toggleSpeech(.original)
        return true
    }

    func editOriginal() {
        guard let source = displayed.source else { return }
        cancelDraftLookup()
        editingGeneration = displayed.generation
        draft = TranslationDraft(text: source.text, source: displayed.pickedSource,
                                 target: displayed.targetWasPicked ? displayed.target : nil,
                                 detected: displayed.detectedSource, engine: displayed.requestedEngine)
        focusRequest &+= 1
    }

    func cancelEdit() {
        cancelDraftLookup()
        draftTask?.cancel()
        draftTask = nil
        draft = nil
        editingGeneration = nil
        pasteTarget = nil
        pasteFailed = false
        cancelPaste()
    }

    private func cancelPaste() {
        pendingPaste = nil
        pasteTask?.cancel()
        pasteTask = nil
    }
    func escape() {
        if isEditing { cancelEdit() } else { close() }
    }

    func submitDraft(_ text: String, source: String?, target: String?, engine: EngineKind) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard model.isVisible, !value.isEmpty else { return }
        draftTask?.cancel()
        draftTask = nil
        editingGeneration = nil
        draft = TranslationDraft(text: text, source: source, target: target, engine: engine)
        if let target, recentTargets.first != target { store.settings.recentTargets = LanguageCatalog.recents(recentTargets, using: target) }
        begin(SourceText(text: value, origin: .selection), source: source, target: target, engine: engine)
    }

    func keepSourceForSetup() {
        guard let source = model.source, case .problem = model.phase, !isEditing else { return }
        if draft == nil {
            draft = TranslationDraft(text: source.text, source: model.pickedSource,
                                     target: model.targetWasPicked ? model.target : nil,
                                     detected: model.detectedSource, engine: model.requestedEngine)
        }
        if case .problem(.languagePackMissing) = model.phase, model.requestedEngine == .apple {
            setupGeneration = model.generation
        }
    }

    func resumeAfterInstalling(_ pair: LanguagePair) {
        guard setupGeneration == model.generation, model.phase == .problem(.languagePackMissing(pair)),
              model.requestedEngine == .apple, let draft, draft.engine == .apple, !isEditing,
              draft.text.trimmingCharacters(in: .whitespacesAndNewlines) == model.source?.text else { return }
        setupGeneration = nil
        apply(.retry)
    }

    @ObservationIgnored private var pending: PopoverModel?
    @ObservationIgnored private var pointToPresent: CGPoint?
    @ObservationIgnored private(set) var revealTask: Task<Void, Never>?
    var model: PopoverModel { pending ?? displayed }

    @ObservationIgnored private let environment: AppEnvironment
    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private let firstPieceTimeout: Duration
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    private var activeModelOverride: String?
    // WHY: Accessibility answers well within this, so only a simulated Copy overlaps with reading the pointer.
    @ObservationIgnored var pointerHeadStart: Duration = .milliseconds(40)
    /// Global points start at the top left of the main display.
    @ObservationIgnored var present: (CGPoint) -> Void = { _ in }
    @ObservationIgnored var dismiss: () -> Void = {}

    init(environment: AppEnvironment, store: SettingsStore, firstPieceTimeout: Duration = .seconds(5)) {
        self.environment = environment
        self.store = store
        self.firstPieceTimeout = firstPieceTimeout
    }

    func startTyping() {
        activeModelOverride = nil
        focusRequest &+= 1
        pointToPresent = nil
        apply(.enterText)
        draft = TranslationDraft(engine: defaultEngine)
        refreshReadyEngines()
    }

    func enterText(at point: CGPoint, pastingInto target: PasteTarget? = nil) {
        if draft != nil, model.isVisible { focusRequest &+= 1 }
        else { startTyping() }
        cancelPaste()
        pasteTarget = target
        show(at: point)
    }

    // WHY: Glossa also reads foreign text typed here. Only what the user wrote in Chinese belongs in their message.
    var pastesBack: Bool {
        guard pasteTarget != nil, !isEditing, let draft, WritingText.hasChinese(draft.text) else { return false }
        let language = draft.source ?? draft.detected ?? TargetLanguageRule.detect(draft.text)?.minimalIdentifier
        return language?.hasPrefix("zh") == true && !draft.destination(detected: language).hasPrefix("zh")
    }

    private func submitForPaste(_ draft: TranslationDraft) {
        guard pasteTask == nil else { return }
        pasteFailed = false
        if model.phase == .loading || model.phase == .streaming {
            pendingPaste = pasteTarget
            return
        }
        if model.phase != .done || model.source?.text != draft.text.trimmingCharacters(in: .whitespacesAndNewlines) {
            submitDraft(draft.text, source: draft.source, target: draft.target, engine: draft.engine)
        }
        pendingPaste = pasteTarget
        pasteWhenReady()
    }

    private func pasteWhenReady() {
        if case .problem = model.phase { pendingPaste = nil }
        guard let target = pendingPaste, pasteTask == nil, model.phase == .done, let source = model.source,
              draft?.text.trimmingCharacters(in: .whitespacesAndNewlines) == source.text else { return }
        pendingPaste = nil
        let translation = model.translation
        guard WritingText.isComplete(translation, of: source.text) else {
            pasteFailed = true
            return
        }
        pasteTask = Task { [weak self] in
            let result = await target.paste(translation)
            guard let self, !Task.isCancelled else { return }
            pasteTask = nil
            Diagnostics.log.notice("paste back: \(String(describing: result), privacy: .public), \(translation.count, privacy: .public) characters")
            if result == .written || result == .sent { close() } else { pasteFailed = true }
        }
    }

    func submitText(_ input: String) {
        if let draft {
            submitDraft(input, source: draft.source, target: draft.target, engine: draft.engine)
        } else if model.source == nil {
            let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard model.isVisible, !text.isEmpty else { return }
            begin(SourceText(text: text, origin: .selection))
        } else {
            apply(.submitText(input))
        }
    }

    func translate(at point: CGPoint, selectionOnly: Bool = false) {
        // WHY: A failed lookup must not cancel a draft's stream, clear the editor or move the panel.
        cancelDraftLookup()
        activeModelOverride = nil
        let editing = draft != nil
        if !editing {
            pointToPresent = nil
            apply(.capturing)
            show(at: point)
            refreshReadyEngines()
        }
        let generation = model.generation
        let lookup = Task { [weak self, environment, pointerHeadStart] in
            do {
                try Task.checkCancellation()
                // WHY: Some callers have no pointer over the intended sentence.
                let text = try await Self.capture(environment.selection, pointer: selectionOnly ? nil : environment.pointerText,
                                                  at: point, headStart: pointerHeadStart)
                guard !text.text.allSatisfy(\.isWhitespace) else { throw CaptureError.noText }
                Diagnostics.log.notice("captured \(String(describing: text.origin), privacy: .public) text, \(text.text.count, privacy: .public) characters")
                guard let self, !Task.isCancelled, generation == self.model.generation else { return }
                if editing {
                    self.draftLookup = nil
                    self.translate(text, at: point)
                } else {
                    self.begin(text)
                }
            } catch {
                guard let self, !Task.isCancelled, generation == self.model.generation else { return }
                Diagnostics.log.error("capture failed: \(String(describing: type(of: error)), privacy: .public)")
                let failure = error as? CaptureError ?? .noText
                self.draftLookup = nil
                if self.isEditing || self.draft?.isEmpty == false {
                    self.captureNotice = failure
                } else {
                    self.cancelEdit()
                    self.apply(.captureFailed(failure))
                }
            }
        }
        if editing { draftLookup = lookup } else { task = lookup }
    }

    // WHY: Without a selection, simulated Copy waits out its whole timeout. Read the pointer meanwhile, but let a selection win.
    static func capture(_ selection: any SelectionReading, pointer: (any PointerTextReading)?, at point: CGPoint,
                        headStart: Duration) async throws -> SourceText {
        guard let pointer else {
            guard let selected = try await selection.selectedText(), !selected.text.allSatisfy(\.isWhitespace) else {
                throw CaptureError.noText
            }
            return selected
        }
        let delay = Task { _ = try? await Task.sleep(for: headStart) }
        let hover = Task {
            await delay.value
            try Task.checkCancellation()
            return try await pointer.sourceText(at: point)
        }
        return try await withTaskCancellationHandler {
            defer {
                hover.cancel()
                delay.cancel()
            }
            if let selected = try await selection.selectedText(onMiss: { delay.cancel() }), !selected.text.allSatisfy(\.isWhitespace) { return selected }
            try Task.checkCancellation()
            delay.cancel()
            return try await hover.value
        } onCancel: {
            hover.cancel()
            delay.cancel()
        }
    }

    func cancelDraftLookup() {
        draftLookup?.cancel()
        draftLookup = nil
        captureNotice = nil
    }

    func translate(_ text: SourceText, at point: CGPoint, source: String? = nil, target: String? = nil,
                   engine: EngineKind? = nil, modelOverride: String? = nil,
                   contextualAnalysis: TargetLanguageRule.Analysis? = nil) {
        cancelEdit()
        activeModelOverride = modelOverride
        pointToPresent = nil
        begin(text, source: source, target: target, engine: engine, contextualAnalysis: contextualAnalysis)
        show(at: point)
        refreshReadyEngines()
    }

    var defaultEngine: EngineKind { store.settings.engines.preferred }
    var writingEngine: EngineKind { store.settings.engines.writing ?? defaultEngine }
    var triggers: HotkeyMap { store.settings.triggers }

    func chooseWritingEngine(_ kind: EngineKind) { store.settings.engines.writing = kind == defaultEngine ? nil : kind }

    func makeDefault(_ kind: EngineKind) {
        store.chooseEngine(kind)
        Diagnostics.log.notice("default engine set to \(kind.rawValue, privacy: .public)")
    }

    func send(_ action: PopoverAction) {
        if case .focusWord = action {
            if draft == nil, pasteTarget == nil { apply(action) }
            return
        }
        cancelPaste()
        if action == .retry {
            // WHY: The old result can still be onscreen during the loading indicator delay.
            guard !isEditing, model.phase == .done || model.hasProblem else { return }
        }
        // WHY: A model belongs to its engine. Another engine would take the name for one of its own.
        if case .pickEngine(let engine) = action, engine != model.requestedEngine { activeModelOverride = nil }
        // WHY: Switching providers must not upload text that has only been translated on device.
        if case .pickEngine(let engine) = action, var draft,
           isEditing || model.source == nil || (engine != .apple && engine != draft.engine) {
            draft.engine = engine
            updateDraft(draft)
            return
        }
        if case .enterText = action { activeModelOverride = nil }
        if case .close = action { activeModelOverride = nil }
        apply(action)
        guard draft != nil else { return }
        switch action {
        case .pickEngine, .pickSource, .pickTarget, .swapLanguages:
            guard let text = model.source?.text else { return }
            if case .swapLanguages = action { draft?.text = text }
            draft?.source = model.pickedSource
            draft?.target = model.targetWasPicked ? model.target : nil
            draft?.engine = model.requestedEngine
        default: break
        }
    }

    func updateDraft(_ value: TranslationDraft, composing: Bool = false) {
        guard let previous = draft, model.isVisible else { return }
        cancelDraftLookup()
        draftTask?.cancel()
        draftTask = nil
        var value = value
        if value.text != previous.text { value.detected = nil }
        cancelPaste()
        pasteFailed = false
        draft = value
        // WHY: A cancelled stream may still return. Retain the original until submission so Escape can restore it.
        if !isEditing, model.phase != .entering { apply(.enterText) }
        guard !composing, !value.isEmpty else { return }
        draftTask = Task { [weak self, value] in
            do {
                try await Task.sleep(for: .milliseconds(120))
                let detected = await LanguageCatalog.detect(in: value.text)
                try Task.checkCancellation()
                self?.draft?.detected = detected
                guard value.translatesLocally, self?.isEditing == false else { return }
                try await Task.sleep(for: .milliseconds(130))
                try Task.checkCancellation()
                // WHY: A pause in typing may translate, but only the user's Return may paste into another app.
                self?.translateWithoutPasting()
            } catch { return }
        }
    }

    func translateDraft() {
        guard let draft, !draft.isEmpty else { return }
        if pastesBack {
            submitForPaste(draft)
            return
        }
        translateWithoutPasting()
    }

    private func translateWithoutPasting() {
        guard let draft, !draft.isEmpty else { return }
        if !isEditing, model.phase == .loading || model.phase == .streaming { return }
        if !isEditing, model.phase == .done {
            send(.retry)
            return
        }
        submitDraft(draft.text, source: draft.source, target: draft.target, engine: draft.engine)
    }

    func clearDraft() {
        guard var value = draft else { return }
        value.text = ""
        updateDraft(value)
        focusRequest &+= 1
    }

    func close() {
        isPinned = false
        activeModelOverride = nil
        statusTask?.cancel()
        apply(.close)
        dismiss()
    }

    private func begin(_ text: SourceText, source: String? = nil, target: String? = nil,
                       engine: EngineKind? = nil, contextualAnalysis: TargetLanguageRule.Analysis? = nil) {
        let settings = store.settings
        let analysis = contextualAnalysis ?? (store.reusesTranslations ? store.translations.analysis(for: text.text) : nil)
        apply(.begin(text, target: target, engine: engine ?? settings.engines.preferred,
                     recents: settings.recentTargets, sourceLanguage: source, analysis: analysis))
    }

    private func show(at point: CGPoint) {
        if pending == nil { present(point) } else { pointToPresent = point }
    }

    private func reveal(_ result: PopoverModel) {
        revealTask?.cancel()
        revealTask = nil
        pending = nil
        displayed = result
        if let point = pointToPresent {
            pointToPresent = nil
            if result.isVisible { present(point) }
        }
    }

    // WHY: Fast reads and cache hits can finish in one frame. Delay only the spinner, never the answer.
    private func apply(_ action: PopoverAction) {
        let generation = model.generation
        switch action {
        case .capturing, .noCapture, .close: cancelEdit()
        default: break
        }
        let effects: [PopoverEffect]
        // WHY: A visible capture spinner can cover engine startup without forcing an intermediate source layout.
        let reading = displayed.phase == .loading && displayed.source == nil
        if draft == nil && (displayed.phase == .done || displayed.phase == .hidden || reading) {
            var next = model
            effects = next.send(action)
            if next.phase == .loading, next.preview == nil, next.fallbackNote == nil {
                pending = next
                if revealTask == nil {
                    // WHY: Starting the engine during initial layout avoids delaying the first lookup.
                    let delay: Duration = displayed.generation == 0 ? .milliseconds(10) : .milliseconds(30)
                    revealTask = Task { [weak self] in
                        do { try await Task.sleep(for: delay) } catch { return }
                        guard let self, let pending else { return }
                        self.revealTask = nil
                        self.reveal(pending)
                    }
                }
            } else {
                reveal(next)
            }
        } else {
            effects = displayed.send(action)
        }
        if model.generation != generation {
            cancelDraftLookup()
            setupGeneration = nil
            // WHY: Auto-translation may start just after the user asks to hear the unchanged draft.
            if case .begin = action, draft != nil {
                speech.stop(for: self, keepingOriginal: true)
            } else {
                speech.stop(for: self)
            }
        }
        for effect in effects { perform(effect, refreshing: action == .retry) }
    }

    private func perform(_ effect: PopoverEffect, refreshing: Bool) {
        switch effect {
        case .cancel:
            task?.cancel()
            task = nil
        case .saveRecents(let recents):
            store.settings.recentTargets = recents
        case let .translate(request, engine, generation):
            task?.cancel()
            var request = request
            if request.source == nil { request.analysis = model.analysis }
            let writing = pasteTarget != nil && request.target.languageCode != TargetLanguageRule.chinese.languageCode
                && WritingText.hasChinese(request.text)
                && (request.source ?? TargetLanguageRule.detect(request.text))?.languageCode == TargetLanguageRule.chinese.languageCode
            if writing { request.isTermLookup = false }
            let align = model.canAlign && draft == nil && pasteTarget == nil
            if !refreshing, !writing, activeModelOverride == nil, store.reusesTranslations,
               let answer = store.translations.answer(for: request, engine: engine, aligned: align) {
                // WHY: Publish a cache hit within this event, before AppKit can lay out a loading state.
                task = nil
                apply(.event(.started(engine), generation: generation))
                apply(.event(.piece(answer.text), generation: generation))
                if align, let positions = answer.alignment {
                    apply(.event(.wordAlignment(positions), generation: generation))
                }
                apply(.finished(generation: generation))
                return
            }
            var translator = makeTranslator(engine, refreshing: refreshing, modelOverride: activeModelOverride, writing: writing)
            translator.alignsWords = align
            Diagnostics.log.notice("translate with \(engine.rawValue, privacy: .public) into \(request.target.minimalIdentifier, privacy: .public)")
            let preview = localPreview(for: request, whileWaitingFor: translator, generation: generation)
            task = Task {
                defer { preview?.cancel() }
                do {
                    for try await event in translator.translate(request) {
                        guard !Task.isCancelled else { return }
                        switch event {
                        case .piece, .fellBack: preview?.cancel()
                        case .started, .wordAlignment, .translated: break
                        }
                        if case let .fellBack(from, to, _) = event {
                            Diagnostics.log.error("fell back \(from.rawValue, privacy: .public) → \(to.rawValue, privacy: .public)")
                        }
                        self.apply(.event(event, generation: generation))
                    }
                    guard !Task.isCancelled else { return }
                    self.apply(.finished(generation: generation))
                    self.pasteWhenReady()
                } catch {
                    Diagnostics.log.error("translation failed: \(String(describing: type(of: error)), privacy: .public)")
                    guard !Task.isCancelled else { return }
                    self.apply(.failed(PopoverProblem(error), generation: generation))
                    self.pasteWhenReady()
                }
            }
        }
    }

    private func localPreview(for request: TranslationRequest, whileWaitingFor translator: Translator,
                              generation: Int) -> Task<Void, Never>? {
        guard let local = translator.fallback, local.kind == .apple, request.text.utf8.count <= 256,
              let source = request.source ?? request.analysis?.source,
              (source == TargetLanguageRule.english && request.target == TargetLanguageRule.chinese) ||
              (source == TargetLanguageRule.chinese && request.target == TargetLanguageRule.english) else { return nil }
        if !translator.bypassCacheReads, store.recentlyReady?.contains(.apple) != false,
           let cached = translator.cache?.result(for: request, engine: .apple) {
            apply(.preview(cached, generation: generation))
            return nil
        }
        return Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(80))
                // WHY: Engine discovery may still be running. Apple checks the pair locally, so skip only a known miss.
                guard let self, self.model.generation == generation, self.model.phase == .loading,
                      self.store.recentlyReady?.contains(.apple) != false, self.model.fallbackNote == nil else { return }
                var preview = Translator(primary: local, fallback: nil)
                preview.cache = translator.cache
                preview.bypassCacheReads = translator.bypassCacheReads
                var text = ""
                for try await event in preview.translate(request) {
                    if case .piece(let piece) = event { text += piece }
                }
                try Task.checkCancellation()
                self.apply(.preview(text, generation: generation))
            } catch {
                // The selected engine continues regardless of local availability or cancellation.
            }
        }
    }

    /// The models of the engine that answers in this window. A picked one counts for this window until it becomes the default.
    var models: EngineModels? {
        let engine = model.requestedEngine, engines = store.settings.engines
        guard engine.isAI, model.source != nil, !isEditing else { return nil }
        let saved = ModelCatalog.effectiveModelId(for: engine, configuredModel: engines.model(for: engine))
        let current = activeModelOverride.map { ModelCatalog.effectiveModelId(for: engine, configuredModel: $0) } ?? saved
        return EngineModels(presets: ModelCatalog.quickModelPresets(for: engine, apiKeyBaseURL: engines.apiKey.baseURL), current: current, saved: saved)
    }

    func pickModel(_ id: String) {
        guard let models, !models.isCurrent(id) else { return }
        activeModelOverride = models.isSaved(id) ? nil : id
        send(.pickModel)
    }

    /// The engine in use, with the model picked for this window.
    func makeDefaultHere(_ engine: EngineKind) {
        // WHY: After a fallback another engine than the requested one answers, and the picked model is not its own.
        guard engine == model.requestedEngine, let picked = activeModelOverride else { return makeDefault(engine) }
        makeDefault(engine, modelOverride: picked)
        activeModelOverride = nil
    }

    func makeDefault(_ engine: EngineKind, modelOverride: String?) {
        if let modelOverride {
            store.settings.engines = store.settings.engines.settingModel(modelOverride, for: engine)
        }
        store.chooseEngine(engine)
    }

    func makeTranslator(_ engine: EngineKind, refreshing: Bool = false, modelOverride: String? = nil,
                        writing: Bool = false) -> Translator {
        let baseSettings = store.settings.engines
        let settings = modelOverride.map { baseSettings.settingModel($0, for: engine) } ?? baseSettings
        let provider = environment.engines
        let make: (EngineKind) -> any TranslationEngine = {
            let engine = provider.engine($0, settings: settings)
            return writing ? WritingEngine(engine) : engine
        }
        var translator = Translator(primary: make(engine), fallback: engine == .googleCloud ? make(.apple) : nil,
                                    firstPieceTimeout: firstPieceTimeout)
        // WHY: Temporary per-window model overrides must not read or overwrite the default-model cache.
        // WHY: A lookup's answer may have translated the code and skill names that writing protects.
        if store.reusesTranslations, modelOverride == nil, !writing { translator.cache = store.translations }
        translator.bypassCacheReads = refreshing || modelOverride != nil
        return translator
    }

    func refreshReadyEngines() {
        statusTask?.cancel()
        if let engines = store.recentlyReady {
            if engines != model.readyEngines { apply(.readyEngines(engines)) }
            return
        }
        let setup = EngineSetup(environment: environment, store: store)
        statusTask = Task {
            await setup.refresh()
            // WHY: Changing settings while the check runs retires its snapshot.
            guard !Task.isCancelled, let engines = store.recentlyReady else { return }
            self.apply(.readyEngines(engines))
        }
    }
}
