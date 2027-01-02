import Foundation
import GlossaCore

enum PopoverProblem: Equatable, Sendable {
    case permissionMissing(Permission)
    case languagePackMissing(LanguagePair)
    case engineNotSetUp(String)
    case accountIssue(String)
    case unsupportedLanguage(String)
    case failed(String)
    case imageUnavailable(ImageRequest)

    enum Remedy: Equatable, Sendable {
        case openPermissionSettings(Permission)
        case openLanguagePackOnboarding(LanguagePair)
        case openEngineSettings
        case retryImage(ImageRequest)
        case retry
    }

    var remedy: Remedy {
        switch self {
        case .permissionMissing(let permission): .openPermissionSettings(permission)
        case .languagePackMissing(let pair): .openLanguagePackOnboarding(pair)
        case .engineNotSetUp, .accountIssue: .openEngineSettings
        case .imageUnavailable(let request): .retryImage(request)
        case .failed, .unsupportedLanguage: .retry
        }
    }

    var message: String {
        switch self {
        case .permissionMissing(let permission): UIStrings.Errors.permissionMissing(permission)
        case .languagePackMissing(let pair): UIStrings.Errors.languagePackMissing(pair.title)
        case .engineNotSetUp(let detail): UIStrings.Errors.engineNotSetUp(detail)
        case .accountIssue(let detail): detail
        case .imageUnavailable(.screen), .imageUnavailable(.snip): UIStrings.Image.captureFailed
        case .imageUnavailable(.clipboard): UIStrings.Image.clipboardEmpty
        case .failed(let detail): detail
        case .unsupportedLanguage(let language): UIStrings.Errors.unsupported(language)
        }
    }

    var remedyTitle: String {
        switch remedy {
        case .openPermissionSettings(let permission): UIStrings.Errors.openPermission(permission)
        case .openLanguagePackOnboarding: UIStrings.Errors.downloadLanguagePacks
        case .openEngineSettings: UIStrings.Errors.openEngineSettings
        case .retryImage(let request): request.title
        case .retry: UIStrings.Popover.retry
        }
    }

    init(_ error: any Error) {
        switch error {
        case CaptureError.permissionDenied(let permission):
            self = .permissionMissing(permission)
        case let error as EngineError:
            switch error {
            case let .languagePackMissing(source, target): self = .languagePackMissing(LanguagePair(source: source, target: target))
            case .notConfigured(let detail): self = .engineNotSetUp(detail)
            case .unauthorized: self = .accountIssue(UIStrings.Errors.unauthorized)
            case .unsupportedLanguage(let language): self = .unsupportedLanguage(language)
            case .rateLimited: self = .failed(UIStrings.Errors.rateLimited)
            case .billingRequired:
                self = .accountIssue(UIStrings.text("Check your billing and credit balance with your provider.", "请到服务商的控制台检查余额和账单设置。"))
            case .accessDenied:
                self = .accountIssue(UIStrings.text("Check if your API key and region support this model.", "请确认你的 API 密钥和所在地区都能使用这个模型。"))
            case .contentBlocked:
                self = .failed(UIStrings.text("The service blocked this text. Try a different selection.", "服务商拦截了这段文字。请换一段再试。"))
            case .incomplete:
                self = .failed(UIStrings.text("The translation was cut short. Try a shorter passage.", "译文中途断了。请分成短段再试。"))
            case .network(let detail): self = .failed(UIStrings.Errors.network(detail))
            case .invalidResponse(let detail): self = .failed(UIStrings.Errors.generic(detail))
            case .timeout: self = .failed(UIStrings.Errors.timeout)
            }
        default:
            self = .failed(UIStrings.Errors.generic("Try again or switch engines."))
        }
    }
}

enum PopoverEffect: Equatable, Sendable {
    // WHY: Tag events with the generation so replies from cancelled translations are ignored.
    case translate(TranslationRequest, engine: EngineKind, generation: Int)
    case cancel
    case saveRecents([String])
}

enum PopoverAction: Equatable, Sendable {
    case capturing
    case enterText
    case noCapture
    case submitText(String)
    /// Source Text is ready. `target` is nil to apply the Target Language rule.
    case begin(SourceText, target: String?, engine: EngineKind, recents: [String],
               sourceLanguage: String? = nil, analysis: TargetLanguageRule.Analysis? = nil)
    case captureFailed(CaptureError)
    case preview(String, generation: Int)
    case event(TranslationEvent, generation: Int)
    case finished(generation: Int)
    case failed(PopoverProblem, generation: Int)
    case readyEngines([EngineKind])
    case pickTarget(String)
    case pickSource(String?)
    case pickEngine(EngineKind)
    /// The same engine with another model.
    case pickModel
    case retry
    case toggleWord
    case focusWord(at: Int, generation: Int)
    case lookupSelection(String, range: NSRange? = nil)
    case swapLanguages
    case close
}

struct PopoverModel: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case hidden
        case entering
        case loading
        case streaming
        case done
        case noText
        case noCapture
        case problem(PopoverProblem)
    }

    var phase: Phase = .hidden
    var source: SourceText?
    private(set) var analysis: TargetLanguageRule.Analysis?
    private(set) var sentence: SourceText?
    private(set) var targetWasPicked = false

    private struct PreviousAnswer: Equatable, Sendable {
        let analysis: TargetLanguageRule.Analysis?
        let target: String
        let sourceLanguage: String?
        let engine: EngineKind
        let answer: String
        let fallback: String?
        let answeringEngine: EngineKind?
        let positions: [NSRange: NSRange]
    }
    private var previousAnswer: PreviousAnswer?
    private var positions: [NSRange: NSRange] = [:]

    var canAlign: Bool {
        guard requestedEngine == .apple || requestedEngine.isAI, !isLookingUpWord, let source else { return false }
        if source.origin == .selection, requestedEngine.isAI { return source.text.utf8.count <= 2048 && !isSingleTerm }
        if source.origin == .selection {
            return source.text.utf8.count <= 128 && !isSingleTerm && !source.text.contains(where: \.isNewline)
        }
        guard let sentence, let word = sentence.focusWord else { return false }
        return sentence.text.utf8.count <= 2048 && word.utf8.count <= 96 && word.contains(where: \.isLetter)
    }

    var canFocusWord: Bool {
        guard phase == .done, !isLookingUpWord, let source, source.origin != .image else { return false }
        return source.text.utf8.count <= 2048 && (sentence != nil || !isSingleTerm)
    }

    // WHY: The same word may have different meanings. Match occurrences by UTF-16 ranges in the exact displayed buffers.
    func translationFocus(for selection: NSRange) -> Range<String.Index>? {
        guard phase == .done, let range = positions[selection],
              range.location >= 0, range.location < translation.utf16.count,
              range.length > 0, range.length <= translation.utf16.count - range.location else { return nil }
        return Range(range, in: translation)
    }

    var translationFocus: Range<String.Index>? {
        guard let source, let focus = source.focusRange else { return nil }
        return translationFocus(for: NSRange(focus, in: source.text))
    }

    var meaning: String? { translationFocus.map { String(translation[$0]) } }

    var isSingleTerm: Bool {
        guard let text = source?.text, text.utf8.count <= 64,
              text.first?.isLetter == true, text.last?.isLetter == true else { return false }
        // WHY: A line without spaces may be a complete sentence in Chinese or Japanese.
        if text.count > 4, text.unicodeScalars.contains(where: { (0x3040...0x9FFF).contains($0.value) }) { return false }
        return text.allSatisfy { $0.isLetter || $0 == "-" || $0 == "‑" || $0 == "'" || $0 == "’" }
    }

    var unchangedTerm: Bool {
        guard phase == .done, isSingleTerm, let text = source?.text,
              (pickedSource ?? detectedSource) != target else { return false }
        return translation.trimmingCharacters(in: .whitespacesAndNewlines) == text
    }

    // WHY: An isolated command can have a different sense in prose. Keep the engine's text intact.
    var commandMeaning: String? {
        guard phase == .done, activeEngine == .apple, target == "zh-Hans",
              (pickedSource ?? detectedSource) == "en", isSingleTerm, let term = source?.text,
              let meaning = Self.commandMeanings[term.lowercased()],
              !translation.contains(meaning) else { return nil }
        return meaning
    }

    private static let commandMeanings = [
        "open": "打开", "close": "关闭", "save": "保存", "copy": "复制", "paste": "粘贴",
        "cut": "剪切", "undo": "撤销", "redo": "重做", "back": "返回", "forward": "前进",
        "home": "主页", "refresh": "刷新", "new": "新建", "clear": "清除", "quit": "退出",
        "share": "分享", "print": "打印", "select": "选择", "apply": "应用", "cancel": "取消",
        "run": "运行", "build": "构建", "commit": "提交", "retry": "重试", "skip": "跳过"
    ]

    var isLookingUpWord: Bool { sentence != nil && source != sentence }
    var detectedSource: String? { analysis?.source.map(LanguageCatalog.id(for:)) }
    /// The source language the user picked; nil means Auto-detect.
    var pickedSource: String?
    var target: String = "zh-Hans"
    var requestedEngine: EngineKind = .apple
    var answeringEngine: EngineKind?
    var readyEngines: [EngineKind] = []
    var activeEngine: EngineKind { answeringEngine ?? requestedEngine }

    // WHY: After a fallback, the active engine can differ from both the requested engine and the default.
    var engineChoices: [EngineKind] {
        var engines = readyEngines
        if !engines.contains(requestedEngine) { engines.insert(requestedEngine, at: 0) }
        if !engines.contains(activeEngine) { engines.append(activeEngine) }
        return engines
    }
    var translation: String = ""
    // WHY: A local preview is never appended to, or counted as, the requested engine's answer.
    private(set) var preview: String?
    var fallbackNote: String?
    var recentTargets: [String] = []
    // WHY: A failed or superseded request can still deliver events.
    private(set) var generation = 0

    var isVisible: Bool { phase != .hidden }

    var canTryEnglish: Bool {
        switch phase {
        case .problem(.unsupportedLanguage), .problem(.languagePackMissing): break
        default: return false
        }
        guard pickedSource == nil, detectedSource != "en", target != "en",
              let text = source?.text, text.utf8.count <= 64 else { return false }
        return text.contains { $0.isLetter } && text.allSatisfy { $0.isASCII || $0.isPunctuation }
    }

    var hasProblem: Bool {
        if case .problem = phase { true } else { false }
    }

    mutating func send(_ action: PopoverAction) -> [PopoverEffect] {
        switch action {
        case .noCapture:
            let effects = send(.capturing)
            phase = .noCapture
            return effects
        case .capturing, .enterText:
            generation += 1
            if case .enterText = action { phase = .entering } else { phase = .loading }
            source = nil
            sentence = nil
            positions = [:]
            previousAnswer = nil
            analysis = nil
            answeringEngine = nil
            translation = ""
            fallbackNote = nil
            preview = nil
            pickedSource = nil
            targetWasPicked = false
            return [.cancel]

        case .submitText(let input):
            let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isVisible, !trimmed.isEmpty else { return [] }
            sentence = nil
            positions = [:]
            previousAnswer = nil
            setSource(SourceText(text: trimmed, origin: .selection))
            return startTranslation()

        case let .begin(text, target, engine, recents, sourceLanguage, analysis):
            previousAnswer = nil
            if let word = text.focusWord, !word.isEmpty, word != text.text, text.origin == .hover {
                sentence = text
            } else {
                sentence = nil
            }
            pickedSource = sourceLanguage
            targetWasPicked = target != nil
            if let target { self.target = target }
            setSource(text, analysis: analysis)
            requestedEngine = engine
            recentTargets = recents
            return startTranslation()

        case .captureFailed(let error):
            generation += 1
            switch error {
            case .noText: phase = .noText
            case .permissionDenied(let permission): phase = .problem(.permissionMissing(permission))
            }
            return [.cancel]

        case let .preview(text, previewGeneration):
            guard generation == previewGeneration, phase == .loading, fallbackNote == nil,
                  requestedEngine != .apple, !text.isEmpty else { return [] }
            preview = text
            return []

        case let .event(event, eventGeneration):
            guard eventGeneration == generation, !hasProblem else { return [] }
            switch event {
            case .started(let kind):
                answeringEngine = kind
            case .wordAlignment(let positions):
                guard canAlign, positions.count <= TranslationAnswer.pairLimit else { return [] }
                self.positions = positions
            case .translated:
                // WHY: Copying, speech and clicking a word need the whole translation, not the word matches behind it.
                phase = .done
            case .piece(let piece):
                positions = [:]
                preview = nil
                translation += piece
                phase = .streaming
            case let .fellBack(_, to, reason):
                positions = [:]
                preview = nil
                translation = ""
                answeringEngine = to
                fallbackNote = UIStrings.Popover.fellBack(
                    to: UIStrings.Engines.name(to),
                    reason: PopoverProblem(reason).message
                )
                phase = .loading
            }
            return []

        case .finished(let eventGeneration):
            guard eventGeneration == generation, !hasProblem else { return [] }
            preview = nil
            phase = translation.isEmpty ? .problem(.failed(UIStrings.Errors.generic("empty translation"))) : .done
            return []

        case let .failed(problem, eventGeneration):
            guard eventGeneration == generation else { return [] }
            preview = nil
            positions = [:]
            translation = ""
            phase = .problem(problem)
            return [.cancel]

        case .readyEngines(let engines):
            readyEngines = engines
            return []

        case .pickTarget(let id):
            targetWasPicked = true
            guard id != target || hasProblem else { return [] }
            target = id
            recentTargets = LanguageCatalog.recents(recentTargets, using: id)
            return [.saveRecents(recentTargets)] + startTranslation()

        case .pickSource(let id):
            guard id != pickedSource || hasProblem else { return [] }
            pickedSource = id
            updateTarget()
            return startTranslation()

        case .pickEngine(let engine):
            guard engine != requestedEngine || hasProblem || fallbackNote != nil else { return [] }
            requestedEngine = engine
            return startTranslation()

        case .pickModel:
            guard requestedEngine.isAI, source != nil else { return [] }
            // WHY: The kept answer of the sentence came from the other model.
            previousAnswer = nil
            return startTranslation()

        case let .focusWord(offset, eventGeneration):
            guard generation == eventGeneration, canFocusWord, var source,
                  offset >= 0, offset < source.text.utf16.count else { return [] }
            let index = String.Index(utf16Offset: offset, in: source.text)
            guard index.samePosition(in: source.text) != nil,
                  let range = SentenceLocator.wordRange(in: source.text, at: index),
                  range != source.text.startIndex..<source.text.endIndex,
                  source.text[range].contains(where: \.isLetter) else { return [] }
            source.focusRange = range
            self.source = source
            sentence = source
            return []

        case .toggleWord:
            guard let sentence else { return [] }
            if !isLookingUpWord {
                guard let range = sentence.focusRange else { return [] }
                return send(.lookupSelection(String(sentence.text[range]), range: NSRange(range, in: sentence.text)))
            }
            setSource(sentence, analysis: previousAnswer?.analysis)
            defer { previousAnswer = nil }
            if let previousAnswer, previousAnswer.target == target, previousAnswer.sourceLanguage == pickedSource,
               previousAnswer.engine == requestedEngine {
                generation += 1
                translation = previousAnswer.answer
                positions = previousAnswer.positions
                answeringEngine = previousAnswer.answeringEngine
                fallbackNote = previousAnswer.fallback
                preview = nil
                phase = .done
                return [.cancel]
            }
            return startTranslation()

        case .lookupSelection(let selected, let range):
            let value = selected.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let source, !value.isEmpty, value != source.text, source.text.contains(value) else { return [] }
            if !isLookingUpWord {
                sentence = source
                if phase == .done {
                    previousAnswer = PreviousAnswer(analysis: analysis, target: target, sourceLanguage: pickedSource, engine: requestedEngine,
                                                    answer: translation, fallback: fallbackNote, answeringEngine: answeringEngine, positions: positions)
                }
            }
            // WHY: Apple has nothing to add to its own match. An AI engine can still explain the word.
            let existing: String? = requestedEngine.isAI ? nil : range.flatMap { span in
                guard let translated = translationFocus(for: span), let original = Range(span, in: source.text),
                      source.text[original].utf16.elementsEqual(value.utf16) else { return nil }
                return String(translation[translated])
            }
            setSource(SourceText(text: value, origin: .hover), analysis: existing == nil ? nil : analysis)
            if let existing {
                generation += 1
                positions = [:]
                translation = existing
                answeringEngine = .apple
                preview = nil
                fallbackNote = nil
                phase = .done
                return [.cancel]
            }
            return startTranslation()

        case .swapLanguages:
            guard phase == .done, let oldSource = pickedSource ?? detectedSource, oldSource != target,
                  !translation.isEmpty else { return [] }
            let reversed = SourceText(text: translation, origin: .selection)
            let recents = LanguageCatalog.recents(recentTargets, using: oldSource)
            return [.saveRecents(recents)] + send(.begin(reversed, target: oldSource, engine: requestedEngine,
                                                         recents: recents, sourceLanguage: target))

        case .retry:
            return startTranslation()

        case .close:
            generation += 1
            phase = .hidden
            preview = nil
            source = nil
            sentence = nil
            positions = [:]
            previousAnswer = nil
            analysis = nil
            translation = ""
            fallbackNote = nil
            return [.cancel]
        }
    }

    private mutating func setSource(_ text: SourceText, analysis: TargetLanguageRule.Analysis? = nil) {
        source = text
        self.analysis = analysis ?? TargetLanguageRule.analyze(text.text)
        updateTarget()
    }

    private mutating func updateTarget() {
        guard !targetWasPicked, let analysis else { return }
        if let pickedSource {
            target = pickedSource.hasPrefix("zh") ? "en" : "zh-Hans"
        } else {
            target = LanguageCatalog.id(for: analysis.target)
        }
    }

    private mutating func startTranslation() -> [PopoverEffect] {
        guard let source else { return [] }
        generation += 1
        positions = [:]
        translation = ""
        preview = nil
        fallbackNote = nil
        answeringEngine = nil
        phase = .loading
        var request = TranslationRequest(
            text: source.text,
            source: pickedSource.map { Locale.Language(identifier: $0) } ?? analysis?.contextualSource,
            target: Locale.Language(identifier: target)
        )
        request.isTermLookup = requestedEngine.isAI && isSingleTerm
        // WHY: Looking up a word must not send its sentence to an engine that has not already translated it.
        if request.isTermLookup, isLookingUpWord, let sentence, sentence.text.count <= 400,
           previousAnswer?.answeringEngine == requestedEngine {
            request.context = sentence.text
        }
        return [.translate(request, engine: requestedEngine, generation: generation)]
    }
}
