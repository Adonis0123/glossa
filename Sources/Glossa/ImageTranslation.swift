import AppKit
import GlossaCore
import GlossaCapture
import Observation

// WHY: Capture Text must allow local selection without starting a translation request.
@MainActor
@Observable
final class ImageTranslation: SpeechSource {
    enum Phase: Equatable {
        case reading
        case selectable
        case translating
        case done
        case noText
        case paused
        case problem(PopoverProblem)
    }

    enum ImageSide: Equatable { case original, translated }
    struct Draft: Equatable {
        let index: Int
        let side: ImageSide
        var text: String
    }

    // WHY: Switching views recreates the editor. Keep unsubmitted edits with this capture and out of translation requests.
    var draft: Draft? {
        didSet {
            if draft != nil {
                if oldValue == nil { speech.stop(for: self) }
                clearSelection()
            }
        }
    }
    enum CopyState: Equatable {
        case writing(ImageSide)
        case copied(ImageSide)
        case newerCopy
        case failed(ImageSide)
    }

    private(set) var copyState: CopyState?
    private(set) var pasteUnavailable = false

    func noImageToPaste() {
        feedbackTask?.cancel()
        pasteUnavailable = true
        switch copyState {
        case .writing: break
        default: copyState = nil
        }
        feedbackTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2.5)) } catch { return }
            self?.pasteUnavailable = false
        }
    }
    @ObservationIgnored private let clipboard: ImageClipboard
    @ObservationIgnored private var copyID = 0
    @ObservationIgnored private var feedbackTask: Task<Void, Never>?
    @ObservationIgnored private(set) var copyTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var automaticCopy: (board: NSPasteboard, change: Int, clicked: Bool)?
    @ObservationIgnored var selectAllOnCanvas: () -> Void = {}
    @ObservationIgnored var clearCanvasSelection: () -> Void = {}
    @ObservationIgnored var purposeChanged: () -> Void = {}
    private(set) var purpose: ImagePurpose
    var selectingText: Bool { purpose == .selectText }
    var availableViews: [ImageViewMode] { selectingText ? [.compare, .text] : ImageViewMode.allCases }
    var textToCopy: String { selection?.text ?? (selectingText ? originalText : translatedText) }

    // WHY: Only the first uninterrupted read of a new crop may claim the clipboard.
    func prepareAutomaticTextCopy(to board: NSPasteboard, clicked: Bool) {
        guard !started, selectingText, clicked || store.copiesCapturedText else { return }
        automaticCopy = (board, board.changeCount, clicked)
    }

    // WHY: Text the user has seen selected, dragged across or opened as a transcript must not change under them.
    @ObservationIgnored private var touched = false
    func userPressed() { touched = true }

    private func proofread(_ closer: Task<[RecognizedLine], any Error>, request id: Int) async {
        let lines = await withTaskCancellationHandler { try? await closer.value } onCancel: { closer.cancel() }
        guard let lines else { return }
        let better = await Self.paragraphs(in: lines, outside: cover)
        guard !Task.isCancelled, isCurrent(id), phase == .selectable, !touched, draft == nil, !canvasIsTracking(),
              !better.isEmpty, better != blocks else { return }
        blocks = better
    }

    @ObservationIgnored var canvasIsTracking: () -> Bool = { false }

    private func copyWhenRequested(_ text: String) {
        guard let copy = automaticCopy, copy.clicked || store.copiesCapturedText else { return }
        guard copy.board.changeCount == copy.change else { copyState = .newerCopy; return }
        selectionFeedback.record(TextClipboard.write(text, to: copy.board, localOnly: !copy.clicked))
    }

    // WHY: Only the canvas can map a clicked point to text, and it appears after recognition.
    @ObservationIgnored private(set) var pickedWord: CGPoint?

    func selectPickedWord(_ select: (CGPoint) -> Bool) {
        guard let word = pickedWord, !isClosed, phase == .selectable else { return }
        pickedWord = nil
        // WHY: A newer click or drag in the window wins over the word that opened it.
        if !touched, !canvasIsTracking(), select(word), let selection { copyWhenRequested(selection.text) }
        automaticCopy = nil
    }

    func selectAllOriginal() {
        guard !isClosed, selectingText, phase == .selectable else { return }
        if viewMode == .text { transcriptSelection.selectAllOriginal() }
        else { selectAllOnCanvas() }
    }

    func dismissSelection() {
        if controller.displayed.isVisible { controller.close() }
        else {
            clearSelection()
            if viewMode != .text { clearCanvasSelection() }
        }
    }

    enum Zoom { case larger, smaller, fit }
    @ObservationIgnored var zoom: (Zoom) -> Void = { _ in }
    @ObservationIgnored var zoomChanged: (Int) -> Void = { _ in }

    // WHY: Bound parallel requests so a long image cannot flood the engine.
    static let maxConcurrentBlocks = 3

    let image: CGImage
    // WHY: A retry reads the picture again, so what the user covered must be known for as long as the document lives.
    @ObservationIgnored private let cover: TextCover
    let controller: TranslationController
    struct Selection: Equatable {
        let side: ImageSide
        let paragraph: Int?
        let text: String
        // WHY: Only Capture Text has stable original ranges across both views.
        let originalRanges: [NSRange]
    }

    let selectionFeedback = CopyFeedback()
    private(set) var selection: Selection? {
        didSet {
            guard oldValue != selection else { return }
            if selection != nil { touched = true }
            if selection != nil, copyState == .newerCopy { copyState = nil }
            selectionFeedback.clear()
            if selectingText, controller.model.isVisible { controller.close() }
        }
    }
    var hasSelection: Bool { selection?.side == .original }
    private(set) var editedTranslations: Set<Int> = []
    @ObservationIgnored private var refreshing = false

    @ObservationIgnored lazy var transcriptSelection = TranscriptSelection(document: self)

    func transcriptText(_ side: ImageSide, at index: Int) -> String? {
        guard blocks.indices.contains(index) else { return nil }
        if side == .original { return selectingText ? blocks[index].originalText : blocks[index].text }
        if states.indices.contains(index), case .translated(let text) = states[index] { return text }
        return nil
    }

    func selectTranscript(_ text: String, at index: Int, side: ImageSide) {
        guard !isClosed, viewMode == .text, blocks.indices.contains(index) else { return }
        setSelection(text, side: side, paragraph: index,
                     ranges: selectingText ? transcriptSelection.originalRanges : [])
    }

    func selectCanvas(_ text: String, side: ImageSide, ranges: [NSRange] = []) {
        guard !isClosed, viewMode != .text, side == .translated || viewMode == .compare else { return }
        setSelection(text, side: side, paragraph: nil, ranges: selectingText ? ranges : [])
    }

    private func setSelection(_ text: String, side: ImageSide, paragraph: Int?, ranges: [NSRange]) {
        if text.isEmpty {
            guard selection?.side == side, selection?.paragraph == paragraph else { return }
            clearSelection()
        } else {
            let next = Selection(side: side, paragraph: paragraph, text: text, originalRanges: ranges)
            if selection != next { selection = next }
        }
    }

    func clearSelection() {
        selection = nil
        if viewMode == .text { transcriptSelection.reset() }
    }

    var showsOriginal = false
    private(set) var viewMode: ImageViewMode
    private(set) var textSize: ReadingSize

    var canResizeText: Bool {
        guard !isClosed, !selectingText else { return false }
        if viewMode == .text { return !translatedText.isEmpty }
        return placedTexts.contains { $0.preservedLines.isEmpty }
    }

    func setTextSize(_ size: ReadingSize) {
        guard canResizeText, size != textSize else { return }
        textSize = size
        store.imageTextSize = size
        showsOriginal = false
        render()
    }

    func setViewMode(_ mode: ImageViewMode) {
        guard viewMode != mode, availableViews.contains(mode) else { return }
        touched = true
        showsOriginal = false
        if selectingText, let pick = selection, !pick.originalRanges.isEmpty {
            let row = mode == .text ? transcriptSelection.restoreOriginal(pick.originalRanges) : nil
            if mode == .compare { transcriptSelection.reset() }
            if mode == .text && row == nil { clearSelection() }
            else { setSelection(pick.text, side: .original, paragraph: row, ranges: pick.originalRanges) }
        } else {
            clearSelection()
        }
        viewMode = mode
        if !selectingText { store.imageViewMode = mode }
    }

    private(set) var phase: Phase = .reading
    private(set) var blocks: [ImageTextBlock] = []
    private(set) var states: [TranslatedImageRenderer.BlockState] = []
    private(set) var rendered: CGImage?
    private(set) var placedTexts: [TranslatedImageRenderer.PlacedText] = []
    private(set) var fallbackNote: String?
    private(set) var visionFallbackNote: String?
    private(set) var isRunningVision = false
    private(set) var detectedSource: String?
    private(set) var pickedSource: String?
    private(set) var target: String = LanguagePair.englishChinese.target
    private(set) var requestedEngine: EngineKind
    private(set) var activeModelOverride: String?
    private(set) var readyEngines: [EngineKind] = []
    private(set) var recentTargets: [String]

    var effectiveSettings: EngineSettings {
        guard let activeModelOverride else { return store.settings.engines }
        return store.settings.engines.settingModel(activeModelOverride, for: requestedEngine)
    }

    var effectiveModelId: String {
        ModelCatalog.effectiveModelId(for: requestedEngine, configuredModel: effectiveSettings.model(for: requestedEngine))
    }

    var savedModelIdForRequestedEngine: String {
        ModelCatalog.effectiveModelId(for: requestedEngine, configuredModel: store.settings.engines.model(for: requestedEngine))
    }

    var quickModelPresets: [ModelPreset] {
        ModelCatalog.quickModelPresets(for: requestedEngine, apiKeyBaseURL: store.settings.engines.apiKey.baseURL)
    }

    var models: EngineModels { EngineModels(presets: quickModelPresets, current: effectiveModelId, saved: savedModelIdForRequestedEngine) }

    var showModelSwitcher: Bool { requestedEngine.isAI }

    var activeModelLabel: String {
        ModelCatalog.formatQuickModelLabel(
            for: requestedEngine,
            configuredModel: effectiveModelId,
            apiKeyBaseURL: store.settings.engines.apiKey.baseURL,
            chinese: UIStrings.chinese
        )
    }

    var supportsVisionForActiveEngine: Bool {
        ModelCatalog.supportsImageInput(
            for: requestedEngine,
            model: effectiveModelId,
            apiKeyBaseURL: store.settings.engines.apiKey.baseURL
        )
    }

    var useVisionForAiEngines: Bool { store.settings.useVisionForAiEngines }

    var canMakeActiveDefault: Bool {
        guard readyEngines.contains(requestedEngine) else { return false }
        if requestedEngine != store.settings.engines.preferred { return true }
        guard activeModelOverride != nil else { return false }
        return effectiveModelId.caseInsensitiveCompare(savedModelIdForRequestedEngine) != .orderedSame
    }

    @ObservationIgnored private let environment: AppEnvironment
    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    @ObservationIgnored private var language: ImageLanguage?
    @ObservationIgnored private var userPickedTarget = false
    // WHY: An old request can still deliver a result or error after cancellation.
    @ObservationIgnored private var request = 0
    @ObservationIgnored private(set) var isClosed = false
    private(set) var painting = false
    private(set) var isSaving = false
    @ObservationIgnored private var paintQueued = false
    @ObservationIgnored private var needsImageStyle = true
    // WHY: A paint can outlive the request that produced it.
    @ObservationIgnored private var paintEpoch = 0
    @ObservationIgnored var selectedText: () -> String = { "" }
    @ObservationIgnored var selectionFrame: () -> CGRect? = { nil }

    // WHY: Text from outside the crop must not outlive the first read.
    @ObservationIgnored private var head: CaptureHead?

    init(image: CGImage, cover: TextCover = .none, environment: AppEnvironment, store: SettingsStore, clipboard: ImageClipboard,
         purpose: ImagePurpose = .translate, head: CaptureHead? = nil) {
        self.head = head
        self.clipboard = clipboard
        self.purpose = purpose
        self.viewMode = purpose == .selectText ? .compare : store.imageViewMode
        self.textSize = store.imageTextSize
        self.image = image
        self.cover = cover
        self.environment = environment
        self.store = store
        requestedEngine = store.settings.engines.preferred
        recentTargets = store.settings.recentTargets
        controller = TranslationController(environment: environment, store: store)
    }

    var originalText: String {
        blocks.map(\.originalText).joined(separator: "\n\n")
    }

    var translatedText: String {
        zip(blocks, states).compactMap { _, state in
            if case .translated(let text) = state { text } else { nil }
        }
        .joined(separator: "\n\n")
    }

    var failedCount: Int { states.filter { $0 == .failed }.count }
    var pendingCount: Int { states.filter { $0 == .pending }.count }

    var speech: SpeechPlayback { environment.speech }
    var speechVoices: [String: String] { store.speechVoices }
    var speechPreferences: SpeechPreferences { store.settings.speech }
    var engineSettings: EngineSettings { store.settings.engines }

    func toggleSpeechRate() {
        store.settings.speech.rate = store.settings.speech.rate.toggled
    }

    func speechRequest(_ side: SpeechSide) -> SpeechRequest? {
        guard !isClosed, !blocks.isEmpty, draft == nil else { return nil }
        switch side {
        case .original:
            if let pick = selection, pick.side == .original, !pick.text.allSatisfy(\.isWhitespace) {
                return SpeechRequest(pick.text, language: pickedSource ?? detectedSource, isSelection: true)
            }
            // WHY: OCR line breaks may split a word. Use the rejoined paragraphs from the transcript.
            let text = blocks.map(\.text).joined(separator: "\n\n")
            return SpeechRequest(text, language: pickedSource ?? detectedSource)
        case .translation:
            if let pick = selection, pick.side == .translated, !pick.text.allSatisfy(\.isWhitespace) {
                return SpeechRequest(pick.text, language: target, isSelection: true)
            }
            guard phase == .done else { return nil }
            return SpeechRequest(translatedText, language: target)
        }
    }

    @discardableResult
    func handleSpeechShortcut(translationSide: Bool) -> Bool {
        if translationSide {
            guard speechRequest(.translation) != nil else { return false }
            toggleSpeech(.translation)
            return true
        }
        if let pick = selection, pick.side == .translated, !pick.text.allSatisfy(\.isWhitespace) {
            toggleSpeech(.translation)
            return true
        }
        guard speechRequest(.original) != nil else { return false }
        toggleSpeech(.original)
        return true
    }

    // MARK: Actions

    func startIfNeeded() {
        guard !started, !isClosed else { return }
        readImage()
    }

    func reopen() {
        guard isClosed else { return }
        isClosed = false
        if started, phase == .reading || phase == .translating { phase = .paused }
        recentTargets = store.settings.recentTargets
        guard !selectingText else { return }
        refreshReadyEngines()
        if !blocks.isEmpty, rendered == nil { render() }
    }

    func resume() {
        guard !isClosed, phase == .paused else { return }
        guard !blocks.isEmpty else { readImage(); return }
        if language == nil {
            analyzeForTranslation()
        } else {
            translateBlocks(request: startRequest(), scope: .pending)
        }
    }

    func copyImage(_ side: ImageSide, automatic: Bool = false) {
        guard !isClosed else { return }
        let pixels: CGImage
        switch side {
        case .original: pixels = image
        case .translated:
            guard canSave, let rendered else { return }
            pixels = rendered
        }
        feedbackTask?.cancel()
        pasteUnavailable = false
        copyID += 1
        let id = copyID
        copyState = .writing(side)
        copyTask = clipboard.copy(pixels) { [weak self] result in
            guard let self, id == copyID else { return }
            pasteUnavailable = false
            copyState = switch result {
            case .copied: .copied(side)
            case .failed: .failed(side)
            case .superseded: .newerCopy
            }
            guard !isClosed, result != .failed else { return }
            feedbackTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(automatic ? 2.5 : 1.5)) } catch { return }
                if self?.copyID == id { self?.copyState = nil }
            }
        }
    }

    // WHY: Switching from Capture Text must not run recognition again.
    func translateAll() {
        guard !isClosed else { return }
        guard selectingText else { readImage(); return }
        guard phase == .selectable, !blocks.isEmpty, draft == nil else { return }
        clearSelection()
        clearCanvasSelection()
        controller.close()
        purpose = .translate
        viewMode = store.imageViewMode
        textSize = store.imageTextSize
        purposeChanged()
        analyzeForTranslation()
    }

    private func analyzeForTranslation() {
        refreshReadyEngines()
        let id = startRequest()
        phase = .translating
        states = Array(repeating: .pending, count: blocks.count)
        let recognized = blocks
        task = Task {
            let analysis = await Self.analyze(recognized)
            guard !Task.isCancelled, isCurrent(id) else { return }
            beginTranslation(analysis, request: id)
        }
    }

    private func readImage() {
        guard !isClosed else { return }
        started = true
        let id = startRequest()
        phase = .reading
        draft = nil
        detectedSource = nil
        language = nil
        clearSelection()
        editedTranslations = []
        blocks = []
        needsImageStyle = true
        states = []
        rendered = nil
        placedTexts = []
        paintEpoch += 1
        fallbackNote = nil
        if !selectingText { refreshReadyEngines() }
        let image = image
        let reader = head?.reader, word = head?.word
        head = nil
        pickedWord = nil
        touched = false
        let proofreads = selectingText && word == nil
        task = Task {
            guard !Task.isCancelled, isCurrent(id) else { reader?.cancel(); return }
            defer { if isCurrent(id), pickedWord == nil { automaticCopy = nil } }
            let outcome: Result<[RecognizedLine], any Error>
            var closer: Task<[RecognizedLine], any Error>?
            defer { closer?.cancel() }
            do {
                if let reading = try await reader?.read(image, proofreads: proofreads) {
                    closer = reading.closer
                    outcome = .success(reading.lines)
                } else {
                    outcome = .success(try await environment.imageText.lines(in: image))
                }
            } catch {
                outcome = .failure(error)
            }
            guard !Task.isCancelled, isCurrent(id) else { return }
            switch outcome {
            case .success(let lines):
                let recognized = await Self.paragraphs(in: lines, outside: cover)
                guard !Task.isCancelled, isCurrent(id) else { return }
                guard !recognized.isEmpty else { phase = .noText; return }
                if selectingText {
                    pickedWord = word
                    blocks = recognized
                    phase = .selectable
                    guard word == nil else { return }
                    if let closer { await proofread(closer, request: id) }
                    guard !Task.isCancelled, isCurrent(id) else { return }
                    copyWhenRequested(originalText)
                    return
                }
                let analysis = await Self.analyze(recognized)
                guard !Task.isCancelled, isCurrent(id) else { return }
                blocks = recognized
                beginTranslation(analysis, request: id)
            case .failure(let error as CaptureError):
                phase = error == .noText ? .noText : .problem(PopoverProblem(error))
            case .failure:
                phase = .problem(.failed(UIStrings.Image.readFailed))
            }
        }
    }

    func pickTarget(_ id: String) {
        userPickedTarget = true
        guard target != id else { return }
        target = id
        recentTargets = LanguageCatalog.recents(recentTargets, using: id)
        store.settings.recentTargets = recentTargets
        translateWithNewSettings()
    }

    func pickSource(_ id: String?) {
        guard pickedSource != id else { return }
        pickedSource = id
        if !userPickedTarget {
            target = (id ?? detectedSource)?.hasPrefix("zh") == true ? "en" : "zh-Hans"
        }
        translateWithNewSettings()
    }

    var canSwitchTranslationSettings: Bool {
        !selectingText && !isClosed && draft == nil && controller.draft == nil && !controller.isEditing
    }

    func pickEngine(_ engine: EngineKind, replacingEdits: Bool = true) {
        guard canSwitchTranslationSettings else { return }
        guard requestedEngine != engine || fallbackNote != nil || visionFallbackNote != nil else { return }
        requestedEngine = engine
        activeModelOverride = nil
        visionFallbackNote = nil
        translateWithNewSettings(replacingEdits: replacingEdits)
    }

    func pickModel(_ modelId: String, replacingEdits: Bool = true) {
        guard canSwitchTranslationSettings else { return }
        let normalized = ModelCatalog.effectiveModelId(for: requestedEngine, configuredModel: modelId)
        guard normalized.caseInsensitiveCompare(effectiveModelId) != .orderedSame || visionFallbackNote != nil else { return }
        if normalized.caseInsensitiveCompare(savedModelIdForRequestedEngine) == .orderedSame {
            activeModelOverride = nil
        } else {
            activeModelOverride = modelId
        }
        visionFallbackNote = nil
        translateWithNewSettings(replacingEdits: replacingEdits)
    }

    func makeActiveDefault() {
        controller.makeDefault(requestedEngine, modelOverride: activeModelOverride)
        activeModelOverride = nil
    }

    func toggleVisionAssist(replacingEdits: Bool = true) {
        guard canSwitchTranslationSettings else { return }
        store.settings.useVisionForAiEngines.toggle()
        visionFallbackNote = nil
        if !selectingText, supportsVisionForActiveEngine {
            translateWithNewSettings(replacingEdits: replacingEdits)
        }
    }

    func retry() {
        guard !isClosed else { return }
        guard !blocks.isEmpty else { readImage(); return }
        guard failedCount > 0, pendingCount == 0 else { return }
        refreshReadyEngines()
        translateBlocks(request: startRequest(keepingOriginal: true), scope: .retry)
    }

    var canRetranslate: Bool {
        !selectingText && canCorrect && draft == nil && language != nil && !isSaving &&
            controller.draft == nil && !controller.isEditing
    }

    // WHY: Work from the corrected transcript. Reading the image again would discard the user's edits.
    func retranslate(paragraph: Int?, replacingEdits: Bool = false) {
        guard canRetranslate else { return }
        let indices = blocks.indices.filter { index in
            (paragraph == nil || index == paragraph) && (replacingEdits || !editedTranslations.contains(index))
        }
        guard !indices.isEmpty else { return }
        if selection?.side == .translated { clearSelection() }
        if paragraph == nil {
            fallbackNote = nil
            visionFallbackNote = nil
        }
        for index in indices {
            editedTranslations.remove(index)
            states[index] = .pending
        }
        refreshing = true
        translateBlocks(request: startRequest(keepingOriginal: true), scope: .pending)
    }

    @discardableResult
    func translateSelection() -> Bool {
        guard !isClosed, draft == nil else { return false }
        guard viewMode != .translated else { return false }
        guard selection?.side != .translated else { return false }
        let source = viewMode == .text || selectingText ? selection?.text ?? "" : selectedText()
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        var hint: TargetLanguageRule.Analysis?
        if pickedSource == nil, text.utf8.count <= 72, text.contains(where: { $0.isASCII && $0.isLetter }) {
            // WHY: Looking up a selection must not analyze hundreds of neighbouring paragraphs.
            let index = selection?.paragraph ?? blocks.firstIndex { $0.text.contains(text) } ?? 0
            let nearby = language ?? ImageLanguage(paragraphs: blocks.dropFirst(max(0, index - 5)).prefix(12).map {
                String($0.text.prefix(180))
            })
            hint = nearby.selectionAnalysis(for: text)
        }
        controller.translate(SourceText(text: text, origin: .selection), at: .zero,
                             source: pickedSource, target: userPickedTarget ? target : nil, engine: requestedEngine,
                             modelOverride: activeModelOverride, contextualAnalysis: hint)
        return true
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        head?.reader.cancel()
        head = nil
        if painting { rendered = nil; placedTexts = [] }
        paintEpoch += 1
        paintQueued = false
        copyID += 1
        feedbackTask?.cancel()
        copyState = nil
        pasteUnavailable = false
        clearSelection()
        clearCanvasSelection()
        automaticCopy = nil
        selectAllOnCanvas = {}
        clearCanvasSelection = {}
        purposeChanged = {}
        selectedText = { "" }
        selectionFrame = { nil }
        zoom = { _ in }
        zoomChanged = { _ in }
        startRequest()
        statusTask?.cancel()
        controller.close()
    }

    // WHY: A paint for the last paragraph can still be queued after the text is ready.
    var canSave: Bool { !isClosed && !isSaving && !painting && pendingCount == 0 && rendered != nil && !translatedText.isEmpty }

    func save(to url: URL) async throws {
        guard canSave, let rendered else { throw CocoaError(.fileWriteUnknown) }
        isSaving = true
        defer { isSaving = false }
        try await Self.writePNG(rendered, to: url)
    }

    // WHY: Encoding a large screenshot must not block selection.
    @concurrent
    nonisolated private static func writePNG(_ image: CGImage, to url: URL) async throws {
        try await ImageClipboard.png(image).write(to: url, options: .atomic)
    }

    // MARK: Work

    @concurrent
    nonisolated private static func paragraphs(in lines: [RecognizedLine], outside cover: TextCover) async -> [ImageTextBlock] {
        ImageTextBlocks.blocks(from: cover.visible(lines))
    }

    @concurrent
    nonisolated private static func analyze(_ blocks: [ImageTextBlock]) async -> ImageLanguage {
        ImageLanguage(paragraphs: blocks.map(\.text))
    }

    @concurrent
    nonisolated private static func styled(_ blocks: [ImageTextBlock], in image: CGImage) async -> [ImageTextBlock] {
        guard let bitmap = PixelBitmap(image) else { return blocks }
        return markBold(blocks, in: bitmap)
    }

    private func beginTranslation(_ language: ImageLanguage, request id: Int) {
        self.language = language
        let analysis = language.document
        detectedSource = analysis.source.map(LanguageCatalog.id(for:))
        if !userPickedTarget {
            target = pickedSource.map { $0.hasPrefix("zh") ? "en" : "zh-Hans" } ?? LanguageCatalog.id(for: analysis.target)
        }
        translateBlocks(request: id)
    }

    nonisolated static func markBold(_ blocks: [ImageTextBlock], in bitmap: PixelBitmap) -> [ImageTextBlock] {
        let heights = blocks.map(\.lineHeight).sorted()
        let typical = heights.isEmpty ? 0 : heights[heights.count / 2]
        return blocks.map { block in
            var block = block
            let background = ImageColors.background(ring: bitmap.ring(around: block.box))
            let ratio = TextWeight.strokeRatio(in: bitmap, box: block.box, background: background, lineHeight: block.lineHeight)
            let bounds = CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height)
            if let box = TranslatedImageRenderer.padded(block.box, in: bounds) {
                block.ink = ImageInk(bitmap: bitmap, text: block.box, box: box)
            }
            block.isBold = TextWeight.isBold(strokeRatio: ratio, lineHeight: block.lineHeight, typicalLineHeight: typical)
            return block
        }
    }

    private func translateWithNewSettings(replacingEdits: Bool = true) {
        guard !isClosed, !selectingText, !blocks.isEmpty else { return }
        if language == nil { speech.stop(for: self); return }
        if selection?.side == .translated { clearSelection() }
        if !replacingEdits, !editedTranslations.isEmpty {
            fallbackNote = nil
            visionFallbackNote = nil
            if !useVisionForAiEngines {
                for index in blocks.indices where !editedTranslations.contains(index) {
                    blocks[index].visionText = nil
                }
            }
            var hasPending = false
            for index in states.indices where !editedTranslations.contains(index) {
                states[index] = .pending
                hasPending = true
            }
            guard hasPending else { return }
            translateBlocks(request: startRequest(), scope: .pending)
            return
        }
        translateBlocks(request: startRequest())
    }

    var canCorrect: Bool {
        if selectingText { return !isClosed && phase == .selectable && viewMode == .text && !blocks.isEmpty }
        guard !isClosed, !blocks.isEmpty, states.count == blocks.count else { return false }
        switch phase {
        case .done, .problem: return !states.contains(.pending)
        default: return false
        }
    }

    // WHY: Translation edits are local. Only a source correction authorizes a new request for that paragraph.
    @discardableResult
    func correct(_ side: ImageSide, at index: Int, text: String) -> Bool {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canCorrect, blocks.indices.contains(index), !value.isEmpty else { return false }
        if selectingText {
            guard side == .original, value != blocks[index].originalText else { return false }
            touched = true
            clearSelection()
            selectionFeedback.clear()
            speech.stop(for: self)
            blocks[index].correction = value == blocks[index].recognizedText ? nil : value
            return true
        }
        clearSelection()
        controller.close()
        switch side {
        case .original:
            guard value != blocks[index].text else { return false }
            blocks[index].correction = value
            editedTranslations.remove(index)
            states[index] = .pending
            translateBlocks(request: startRequest(), scope: .pending)
        case .translated:
            if case .translated(let old) = states[index], value == old { return false }
            speech.stop(for: self)
            states[index] = .translated(value)
            editedTranslations.insert(index)
            if failedCount == 0 { phase = .done }
            paintEpoch += 1
            render()
        }
        return true
    }

    private enum Work { case all, retry, pending }

    private func translateBlocks(request id: Int, scope: Work = .all) {
        paintEpoch += 1
        controller.close()
        switch scope {
        case .pending:
            if case .problem(let problem) = phase, failedCount > 0 { firstProblem = problem }
        case .retry:
            refreshing = true
            visionFallbackNote = nil
            for index in states.indices where states[index] == .failed { states[index] = .pending }
        case .all:
            refreshing = false
            draft = nil
            editedTranslations = []
            states = Array(repeating: .pending, count: blocks.count)
            rendered = nil
            placedTexts = []
            fallbackNote = nil
            visionFallbackNote = nil
            if !useVisionForAiEngines {
                for index in blocks.indices { blocks[index].visionText = nil }
            }
        }
        for index in states.indices where states[index] == .pending && ImageLanguage.isLiteral(blocks[index].text) {
            states[index] = .translated(blocks[index].text)
        }
        phase = .translating
        render()
        guard pendingCount > 0 else { finishAll(); return }
        let modelOverride = activeModelOverride
        let translator = controller.makeTranslator(requestedEngine, refreshing: refreshing, modelOverride: modelOverride)
        let visionEngine = environment.engines.engine(requestedEngine, settings: effectiveSettings) as? any ImageTranslationEngine
        // WHY: An engine that sees the picture could guess a half-covered word just as Vision does. It gets the filtered text only.
        let shouldTryVision = useVisionForAiEngines && supportsVisionForActiveEngine && visionEngine?.supportsImageInput == true && cover.isEmpty
        let activeEngineName = UIStrings.Engines.name(requestedEngine)
        if useVisionForAiEngines, requestedEngine.isAI, !supportsVisionForActiveEngine {
            visionFallbackNote = UIStrings.Image.visionFallbackNote(activeEngineName)
        } else if useVisionForAiEngines, supportsVisionForActiveEngine, !cover.isEmpty {
            visionFallbackNote = UIStrings.Image.coveredNote
        }
        let source = pickedSource.map { Locale.Language(identifier: $0) }
        let target = Locale.Language(identifier: target)
        let grouped = Dictionary(grouping: states.indices.filter { states[$0] == .pending }) { blocks[$0].text }
        let language = language
        let imageSnapshot = image
        Diagnostics.log.notice("image: translate \(grouped.count, privacy: .public) blocks with \(self.requestedEngine.rawValue, privacy: .public)")
        task = Task {
            let plan = await Self.plan(grouped, language: language, source: source, target: target)
            guard !Task.isCancelled, isCurrent(id) else { return }
            for index in plan.unchanged { states[index] = .translated(blocks[index].text) }
            if !plan.unchanged.isEmpty { render() }
            let planned = plan.requests
            guard !planned.isEmpty else { finishAll(); return }

            if shouldTryVision, let visionEngine {
                let visionInputs: [ImageParagraphInput] = planned.flatMap { item in
                    item.indices.map { idx in
                        ImageParagraphInput(
                            index: idx,
                            ocrText: blocks[idx].text,
                            bounds: blocks[idx].box,
                            sourceLanguage: source,
                            targetLanguage: item.request.target,
                            isSourceCorrected: blocks[idx].isUserCorrected
                        )
                    }
                }
                isRunningVision = true
                let payload = await Self.encodeVisionImage(imageSnapshot)
                guard !Task.isCancelled, isCurrent(id) else { return }
                if let payload {
                    do {
                        let results = try await visionEngine.translateImageParagraphs(image: payload, paragraphs: visionInputs)
                        guard !Task.isCancelled, isCurrent(id) else { return }
                        isRunningVision = false
                        var applied = false
                        for item in results where blocks.indices.contains(item.index) && states[item.index] == .pending {
                            if !blocks[item.index].isUserCorrected, let corrected = item.correctedSourceText {
                                blocks[item.index].visionText = corrected
                            }
                            states[item.index] = .translated(item.translatedText)
                            applied = true
                        }
                        if applied { render() }
                    } catch {
                        guard !Task.isCancelled, isCurrent(id) else { return }
                        isRunningVision = false
                        if ImageVisionProtocol.isLikelyVisionUnsupported(error) {
                            visionFallbackNote = UIStrings.Image.visionFallbackNote(activeEngineName)
                        } else {
                            let problem = PopoverProblem(error)
                            if firstProblem == nil { firstProblem = problem }
                            for input in visionInputs where states[input.index] == .pending {
                                states[input.index] = .failed
                            }
                            render()
                            finishAll()
                            return
                        }
                    }
                } else {
                    isRunningVision = false
                    visionFallbackNote = UIStrings.Image.visionFallbackNote(activeEngineName)
                }
            }

            let remaining = planned.compactMap { item -> (indices: [Int], request: TranslationRequest)? in
                let open = item.indices.filter { states[$0] == .pending }
                return open.isEmpty ? nil : (open, item.request)
            }
            guard !remaining.isEmpty else { finishAll(); return }

            for await answer in translator.batchedAnswers(for: remaining.map(\.request)) {
                guard !Task.isCancelled, isCurrent(id) else { return }
                finish(indices: remaining[answer.index].indices, BlockOutcome(text: answer.text))
            }
            guard !Task.isCancelled, isCurrent(id) else { return }
            let jobs = remaining.filter { states[$0.indices[0]] == .pending }
            await withTaskGroup(of: (Int, BlockOutcome).self) { group in
                var next = 0
                func addNext() {
                    let index = next
                    next += 1
                    group.addTask { (index, await Self.translate(jobs[index].request, with: translator)) }
                }
                while next < min(Self.maxConcurrentBlocks, jobs.count) { addNext() }
                for await (index, outcome) in group {
                    guard !Task.isCancelled, isCurrent(id) else { return }
                    finish(indices: jobs[index].indices, outcome)
                    if next < jobs.count { addNext() }
                }
            }
            guard !Task.isCancelled, isCurrent(id) else { return }
            finishAll()
        }
    }

    private struct ParagraphPlan: Sendable {
        var unchanged = [Int]()
        var requests: [(indices: [Int], request: TranslationRequest)] = []
    }

    @concurrent
    nonisolated private static func plan(
        _ grouped: [String: [Int]], language: ImageLanguage?, source: Locale.Language?, target: Locale.Language
    ) async -> ParagraphPlan {
        var result = ParagraphPlan()
        for (text, indices) in grouped.sorted(by: { $0.value[0] < $1.value[0] }) {
            if Task.isCancelled { break }
            let hint = source ?? language?.sourceHint(for: text)
            var request = TranslationRequest(text: text, source: hint, target: target)
            if hint == nil { request.analysis = TargetLanguageRule.analyze(text) }
            if ImageLanguage.alreadyTranslated(request) {
                result.unchanged.append(contentsOf: indices)
            } else {
                result.requests.append((indices: indices, request: request))
            }
        }
        return result
    }

    struct BlockOutcome: Sendable {
        var text: String?
        var problem: PopoverProblem?
        var fellBack: (to: EngineKind, reason: EngineError)?
    }

    nonisolated private static func translate(_ request: TranslationRequest, with translator: Translator) async -> BlockOutcome {
        var outcome = BlockOutcome()
        var text = ""
        do {
            for try await event in translator.translate(request) {
                switch event {
                case .started, .wordAlignment, .translated: break
                case .piece(let piece): text += piece
                case let .fellBack(_, to, reason):
                    text = ""
                    outcome.fellBack = (to, reason)
                }
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                outcome.problem = PopoverProblem(EngineError.invalidResponse("empty translation"))
            } else {
                outcome.text = trimmed
            }
        } catch {
            outcome.problem = PopoverProblem(error)
        }
        return outcome
    }

    @ObservationIgnored private var firstProblem: PopoverProblem?

    private func finish(indices: [Int], _ outcome: BlockOutcome) {
        if let (to, reason) = outcome.fellBack, fallbackNote == nil {
            fallbackNote = UIStrings.Popover.fellBack(to: UIStrings.Engines.name(to), reason: PopoverProblem(reason).message)
        }
        if let text = outcome.text {
            for index in indices { states[index] = .translated(text) }
        } else {
            for index in indices { states[index] = .failed }
            if firstProblem == nil { firstProblem = outcome.problem }
        }
        render()
    }

    private func finishAll() {
        refreshing = false
        if failedCount == 0 {
            phase = .done
        } else {
            phase = .problem(firstProblem ?? PopoverProblem(EngineError.invalidResponse("empty translation")))
        }
        firstProblem = nil
    }

    // WHY: Painting every reply on the main thread would freeze selection. Coalesce updates during each paint.
    private func render() {
        guard !painting else {
            paintQueued = true
            return
        }
        painting = true
        paintQueued = false
        let epoch = paintEpoch
        let image = image
        Task {
            defer {
                painting = false
                if paintQueued, !isClosed { render() }
            }
            guard epoch == paintEpoch, !isClosed else { return }
            if needsImageStyle {
                let styled = await Self.styled(blocks, in: image)
                guard epoch == paintEpoch, !isClosed else { return }
                // WHY: Vision or user edits can update text while background styling runs; apply only sampled ink and weight.
                if blocks.count == styled.count {
                    for index in blocks.indices {
                        blocks[index].ink = styled[index].ink
                        blocks[index].isBold = styled[index].isBold
                    }
                }
                needsImageStyle = false
            }
            // WHY: Include replies that arrived while sampling in this very first frame.
            paintQueued = false
            let entries = zip(blocks, states).map { (block: $0.0, state: $0.1) }
            let size = textSize
            let rendering = await Self.paint(image, blocks: entries, textSize: size)
            if epoch == paintEpoch, size == textSize, !isClosed {
                rendered = rendering?.image
                placedTexts = rendering?.texts ?? []
            }
        }
    }

    @concurrent
    nonisolated private static func encodeVisionImage(_ image: CGImage) async -> ImagePayload? {
        TranslatedImageRenderer.encodeForVision(image)
    }

    @concurrent
    nonisolated private static func paint(
        _ image: CGImage, blocks: [(block: ImageTextBlock, state: TranslatedImageRenderer.BlockState)], textSize: ReadingSize
    ) async -> TranslatedImageRenderer.Rendering? {
        TranslatedImageRenderer.render(image, bitmap: nil, blocks: blocks, textSize: textSize)
    }

    func refreshReadyEngines(force: Bool = false) {
        statusTask?.cancel()
        if !force, let engines = store.recentlyReady {
            readyEngines = engines
            return
        }
        let setup = EngineSetup(environment: environment, store: store)
        statusTask = Task {
            await setup.refresh()
            guard !Task.isCancelled, !isClosed, let engines = store.recentlyReady else { return }
            readyEngines = engines
        }
    }

    @discardableResult
    private func startRequest(keepingOriginal: Bool = false) -> Int {
        speech.stop(for: self, keepingOriginal: keepingOriginal)
        task?.cancel()
        task = nil
        isRunningVision = false
        firstProblem = nil
        request += 1
        return request
    }

    private func isCurrent(_ id: Int) -> Bool {
        id == request && !isClosed
    }
}
