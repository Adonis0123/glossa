import CoreGraphics
import Foundation
import GlossaCore
import Observation

/// Runs the Trigger Key flow and drives the Result Popover's model.
@MainActor
@Observable
final class TranslationController {
    /// Views observe only published changes. Actions always use the newest generation,
    /// including a read still within its short delay before showing the spinner.
    private(set) var displayed = PopoverModel()
    private(set) var draft: TranslationDraft?
    private(set) var focusRequest = 0
    @ObservationIgnored private(set) var draftTask: Task<Void, Never>?
    private var editingGeneration: Int?
    var isEditing: Bool { editingGeneration == displayed.generation && displayed.source != nil }
    var isPinned = false
    let resultFeedback = CopyFeedback()
    let selectionFeedback = CopyFeedback()
    var recentTargets: [String] { store.settings.recentTargets }

    func editOriginal() {
        guard let source = displayed.source else { return }
        editingGeneration = displayed.generation
        draft = TranslationDraft(text: source.text, source: displayed.pickedSource,
                                 target: displayed.targetWasPicked ? displayed.target : nil,
                                 detected: displayed.detectedSource, engine: displayed.requestedEngine)
        focusRequest &+= 1
    }

    func cancelEdit() {
        draftTask?.cancel()
        draftTask = nil
        draft = nil
        editingGeneration = nil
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
    @ObservationIgnored private var pending: PopoverModel?
    @ObservationIgnored private var pointToPresent: CGPoint?
    @ObservationIgnored private var revealTask: Task<Void, Never>?
    var model: PopoverModel { pending ?? displayed }

    @ObservationIgnored private let environment: AppEnvironment
    @ObservationIgnored private let store: SettingsStore
    /// The capture-and-translate work in flight. Replaced, and the old one cancelled, by every new trigger.
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    /// Shows the popover near a screen point (global, top-left origin). Set by the app.
    @ObservationIgnored var present: (CGPoint) -> Void = { _ in }
    @ObservationIgnored var dismiss: () -> Void = {}

    init(environment: AppEnvironment, store: SettingsStore) {
        self.environment = environment
        self.store = store
    }

    func startTyping() {
        focusRequest &+= 1
        pointToPresent = nil
        apply(.enterText)
        draft = TranslationDraft(engine: defaultEngine)
        refreshReadyEngines()
    }

    func enterText(at point: CGPoint) {
        if draft != nil, model.isVisible { focusRequest &+= 1 }
        else { startTyping() }
        show(at: point)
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

    /// The Trigger Key was pressed: Selection Translate if something is selected, else Hover Translate.
    func translate(at point: CGPoint, selectionOnly: Bool = false) {
        pointToPresent = nil
        apply(.capturing)
        show(at: point)
        refreshReadyEngines()
        let generation = model.generation
        task = Task { [environment] in
            do {
                let text: SourceText
                if let selected = try await environment.selection.selectedText() {
                    text = selected
                } else {
                    try Task.checkCancellation()
                    // The menu pointer sits over the status bar, never over the intended sentence.
                    guard !selectionOnly else { throw CaptureError.noText }
                    text = try await environment.pointerText.sourceText(at: point)
                }
                Diagnostics.log.notice("captured \(String(describing: text.origin), privacy: .public) text, \(text.text.count, privacy: .public) characters")
                guard !Task.isCancelled, generation == self.model.generation else { return }
                self.begin(text)
            } catch let error as CaptureError {
                Diagnostics.log.error("capture failed: \(String(describing: error), privacy: .public)")
                guard !Task.isCancelled, generation == self.model.generation else { return }
                self.apply(.captureFailed(error))
            } catch {
                Diagnostics.log.error("capture failed: \(String(describing: type(of: error)), privacy: .public)")
                guard !Task.isCancelled, generation == self.model.generation else { return }
                self.apply(.captureFailed(.noText))
            }
        }
    }

    /// Shows the popover for Source Text that is already known, e.g. a selection inside the image window.
    func translate(_ text: SourceText, at point: CGPoint, source: String? = nil, target: String? = nil,
                   engine: EngineKind? = nil, contextualAnalysis: TargetLanguageRule.Analysis? = nil) {
        cancelEdit()
        pointToPresent = nil
        begin(text, source: source, target: target, engine: engine, contextualAnalysis: contextualAnalysis)
        show(at: point)
        refreshReadyEngines()
    }

    /// The engine new translations start with.
    var defaultEngine: EngineKind { store.settings.engines.preferred }
    var triggers: TriggerKeys { store.settings.triggers }

    /// Makes `kind` the default for future translations, the same as choosing it in Settings.
    func makeDefault(_ kind: EngineKind) {
        store.chooseEngine(kind)
        Diagnostics.log.notice("default engine set to \(kind.rawValue, privacy: .public)")
    }

    func send(_ action: PopoverAction) {
        // Switching providers must not upload text that has only been translated on device.
        if case .pickEngine(let engine) = action, var draft,
           isEditing || model.source == nil || (engine != .apple && engine != draft.engine) {
            draft.engine = engine
            updateDraft(draft)
            return
        }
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
        draftTask?.cancel()
        draftTask = nil
        var value = value
        if value.text != previous.text { value.detected = nil }
        draft = value
        // Invalidate stale results synchronously, even when an earlier stream ignores cancellation.
        // A pencil edit keeps the original until submission so Escape can still restore it.
        if !isEditing, model.phase != .entering { apply(.enterText) }
        guard !composing, !value.isEmpty else { return }
        draftTask = Task { [weak self, value] in
            do {
                try await Task.sleep(for: .milliseconds(120))
                let detected = await detectDraftLanguage(String(value.text.prefix(1024)))
                try Task.checkCancellation()
                self?.draft?.detected = detected
                guard value.translatesLocally, self?.isEditing == false else { return }
                try await Task.sleep(for: .milliseconds(130))
                try Task.checkCancellation()
                self?.translateDraft()
            } catch { return }
        }
    }

    func translateDraft() {
        guard let draft, !draft.isEmpty else { return }
        if !isEditing, model.phase == .loading || model.phase == .streaming { return }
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

    // Fast reads and cache hits can finish in one frame. Only delay the first spinner,
    // never the answer. Slow capture shares the same deadline with translation.
    private func apply(_ action: PopoverAction) {
        switch action {
        case .capturing, .noCapture, .close: cancelEdit()
        default: break
        }
        let effects: [PopoverEffect]
        // If the capture spinner is already visible, give the engine the same head
        // start before laying out the source. Answers and errors still appear immediately.
        let reading = displayed.phase == .loading && displayed.source == nil
        if draft == nil && (displayed.phase == .done || displayed.phase == .hidden || reading) {
            var next = model
            effects = next.send(action)
            if next.phase == .loading, next.preview == nil, next.fallbackNote == nil {
                pending = next
                if revealTask == nil {
                    // Overlap the very first layout with engine startup. Subsequent lookups
                    // usually finish before the panel needs to show a spinner at all.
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
        for effect in effects { perform(effect) }
    }

    private func perform(_ effect: PopoverEffect) {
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
            let align = model.canAlign
            if store.reusesTranslations, let answer = store.translations.answer(for: request, engine: engine, aligned: align) {
                // Publish a cache hit within this event, before AppKit can lay out a loading state.
                task = nil
                apply(.event(.started(engine), generation: generation))
                apply(.event(.piece(answer.text), generation: generation))
                if align, let positions = answer.alignment {
                    apply(.event(.wordAlignment(positions), generation: generation))
                }
                apply(.finished(generation: generation))
                return
            }
            var translator = makeTranslator(engine)
            translator.alignsWords = align
            Diagnostics.log.notice("translate with \(engine.rawValue, privacy: .public) into \(request.target.minimalIdentifier, privacy: .public)")
            task = Task {
                let preview = localPreview(for: request, whileWaitingFor: translator, generation: generation)
                defer { preview?.cancel() }
                do {
                    for try await event in translator.translate(request) {
                        guard !Task.isCancelled else { return }
                        switch event {
                        case .piece, .fellBack: preview?.cancel()
                        case .started, .wordAlignment: break
                        }
                        if case let .fellBack(from, to, _) = event {
                            Diagnostics.log.error("fell back \(from.rawValue, privacy: .public) → \(to.rawValue, privacy: .public)")
                        }
                        self.apply(.event(event, generation: generation))
                    }
                    guard !Task.isCancelled else { return }
                    self.apply(.finished(generation: generation))
                } catch {
                    Diagnostics.log.error("translation failed: \(String(describing: type(of: error)), privacy: .public)")
                    guard !Task.isCancelled else { return }
                    self.apply(.failed(PopoverProblem(error), generation: generation))
                }
            }
        }
    }

    /// At most one local lookup for a short English ↔ Chinese result, only if the requested
    /// engine is still silent. The image translation queue never starts speculative work.
    private func localPreview(for request: TranslationRequest, whileWaitingFor translator: Translator,
                              generation: Int) -> Task<Void, Never>? {
        guard let local = translator.fallback, local.kind == .apple, request.text.utf8.count <= 256,
              let source = request.source ?? request.analysis?.source,
              (source == TargetLanguageRule.english && request.target == TargetLanguageRule.chinese) ||
              (source == TargetLanguageRule.chinese && request.target == TargetLanguageRule.english) else { return nil }
        return Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(80))
                // The full engine list can still be loading. Apple checks the requested
                // pair on device and never downloads a pack, so skip only a known miss.
                guard let self, self.model.generation == generation, self.model.phase == .loading,
                      self.store.recentlyReady?.contains(.apple) != false, self.model.fallbackNote == nil else { return }
                var preview = Translator(primary: local, fallback: nil)
                preview.cache = translator.cache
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

    func makeTranslator(_ engine: EngineKind) -> Translator {
        let settings = store.settings.engines
        let provider = environment.engines
        // A slow model catalogue must not replace a ChatGPT request or mix
        // providers across paragraphs. The user can switch explicitly instead.
        let usesLocalFallback = engine != .apple && engine != .chatGPT
        var translator = Translator(
            primary: provider.engine(engine, settings: settings),
            fallback: usesLocalFallback ? provider.engine(.apple, settings: settings) : nil
        )
        if store.reusesTranslations { translator.cache = store.translations }
        return translator
    }

    private func refreshReadyEngines() {
        statusTask?.cancel()
        if let engines = store.recentlyReady {
            if engines != model.readyEngines { apply(.readyEngines(engines)) }
            return
        }
        let setup = EngineSetup(environment: environment, store: store)
        statusTask = Task {
            await setup.refresh()
            // Changing settings while the check runs retires its snapshot.
            guard !Task.isCancelled, let engines = store.recentlyReady else { return }
            self.apply(.readyEngines(engines))
        }
    }
}
