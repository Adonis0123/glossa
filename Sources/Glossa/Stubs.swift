import AppKit
import CoreGraphics
import GlossaCore
import Synchronization

#if DEBUG
import GlossaEngines
import GlossaCapture

@MainActor
enum PreviewSandbox {
    static let name = "Glossa.LocalPreview." + UUID().uuidString
    static let board = NSPasteboard.withUniqueName()

    static func reset() {
        UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        board.clearContents()
    }

    static func cleanUp() {
        UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        board.releaseGlobally()
    }
}

extension AppEnvironment {
    static func stubbed() -> AppEnvironment {
        let permissions = StubPermissions()
        let scene = PreviewSnapshots.activeScene
        let account = StubChatGPTAccount(signedIn: scene == "chatGPT")
        let secrets = StubSecretStore()
        if scene?.hasPrefix("trial") == true {
            try? secrets.setSecret("preview-only", for: .geminiKey)
        }
        if scene == "apiKey" {
            try? secrets.setSecret("preview-only", for: .apiKey)
        }
        let engines = StubEngineProvider(account: account, secrets: secrets, scene: scene)
        return AppEnvironment(
            engines: engines,
            secrets: secrets,
            chatGPT: account,
            pointerText: StubPointerTextReader(),
            selection: StubSelectionReader(),
            imageText: StubImageTextReader(),
            trigger: StubTriggerMonitor(),
            snapshotScreens: { _ in try StubImages.screenSnapshots() },
            readScreen: { StubImages.screenText(width: CGFloat($0.width)) },
            permissions: .init(
                isGranted: { permissions.isGranted($0) },
                request: { permissions.grant($0) },
                openSettings: { permissions.openSettings($0) }
            ),
            speech: SpeechPlayback(engines: engines)
        )
    }
}

enum LookupSample {
    static let word = "book"
    static let sentence = "Can I book a window seat?"
    static let translation = "我可以预订靠窗的座位吗？"
    static let meaning = "预订"

    static let passage = """
    “\(sentence)” I asked. The woman at the ticket counter handed me a ticket for the 9:24 train to Jasper. “Seat 8A,” she said. “You'll want to look out the window just after the second tunnel.”

    I boarded at platform 12, found my seat and opened my book. By the time we came out of the second tunnel, I was still on the first page. A river ran right beside the tracks. Across the water, the mountains were white with snow.

    At the station in Jasper, I reached into my bag for something to read on the bus. “Oh no,” I said. “I left my book on the train.”

    I hurried back to the platform. The conductor was waiting by the door with a small blue book in his hand. My ticket was still tucked inside, right there on page one.
    """

    static let translatedPassage = """
    “\(translation)”我问售票员。她递给我一张去贾斯珀的车票，早上九点二十四分发车。“座位是 8A，”她说，“过了第二条隧道，记得往窗外看。”

    我从 12 号站台上了车，找到座位，翻开书。火车驶出第二条隧道时，我还停在第一页。一条河紧挨着铁轨，河对岸的山上白雪皑皑。

    到了贾斯珀，我想在公交车上看会儿书，伸手往包里一摸。“糟了！我把书忘在火车上了。”

    我赶紧跑回站台。列车员正站在车门口，手里拿着一本蓝色的小书。我的车票还夹在里面，就夹在第一页。
    """
}

struct StubEngine: WordAligningEngine, ImageTranslationEngine {
    let kind: EngineKind
    var displayName: String { UIStrings.Engines.name(kind) }
    var supportsImageInput: Bool { kind.isAI }

    func translateImageParagraphs(
        image: ImagePayload,
        paragraphs: [ImageParagraphInput]
    ) async throws -> [ImageParagraphTranslation] {
        try await Task.sleep(for: .milliseconds(120))
        return paragraphs.map { item in
            let req = TranslationRequest(text: item.ocrText, target: item.targetLanguage)
            let answer = Self.sample(req) ?? "[\(kind.rawValue) vision → \(item.targetLanguage.minimalIdentifier)] \(item.ocrText)"
            return ImageParagraphTranslation(index: item.index, correctedSourceText: nil, translatedText: answer)
        }
    }

    private static func sample(_ request: TranslationRequest) -> String? {
        if request.target.minimalIdentifier == "en", request.text == "苹果" { return "Apple" }
        guard request.target.minimalIdentifier.hasPrefix("zh") else { return nil }
        let text = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch text {
        case LookupSample.sentence: return LookupSample.translation
        case LookupSample.passage: return LookupSample.translatedPassage
        case LookupSample.word: return "书，预订"
        case "Open": return "户外"
        case "The meeting starts at 9:30.": return "会议在 9:30 开始。"
        case "Welcome to Keyling": return "欢迎使用 Keyling"
        case "Point at any sentence on screen and press the Trigger Key. Keyling translates it and shows the result right next to the pointer.":
            return "将鼠标指向屏幕上的一句话，按下快捷键，译文就会出现在鼠标旁。"
        case "To translate an image, press the image shortcut and drag to capture an area of the screen.":
            return "按下截图快捷键，拖动鼠标框选屏幕区域，即可翻译图片。"
        case "Keyling": return "Keyling"
        default: return nil
        }
    }

    func translateWithAlignment(_ request: TranslationRequest) async throws -> TranslationAnswer {
        var text = ""
        for try await piece in translate(request) { text += piece }
        var mapping: [NSRange: NSRange] = [:]
        if request.text == LookupSample.sentence {
            for (word, meaning) in [(LookupSample.word, LookupSample.meaning), ("window", "靠窗"), ("seat", "座位")] {
                if let source = request.text.range(of: word), let target = text.range(of: meaning) {
                    mapping[NSRange(source, in: request.text)] = NSRange(target, in: text)
                }
            }
        }
        return TranslationAnswer(text, alignment: mapping)
    }

    func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
        let kind = kind
        return AsyncThrowingStream { continuation in
            let task = Task {
                let scene = PreviewSnapshots.activeScene
                if kind == .gemini && scene == "trialError" {
                    continuation.finish(throwing: EngineError.rateLimited)
                    return
                }
                if kind == .gemini && scene == "trialSlow" {
                    try? await Task.sleep(for: .seconds(3))
                }
                if scene == "chatGPTSlow" || scene == "inputSlow", kind == .chatGPT {
                    try await Task.sleep(for: .milliseconds(5300))
                }
                if scene == "chatGPTError" || scene == "inputError", kind == .chatGPT {
                    continuation.finish(throwing: EngineError.timeout)
                    return
                }
                if scene == "fallback", kind == .googleCloud {
                    continuation.finish(throwing: EngineError.timeout)
                    return
                }
                if scene == "slow", kind == .googleCloud {
                    try await Task.sleep(for: .seconds(2))
                }
                let fixture = scene == nil ? nil : Self.sample(request)
                var text = fixture ?? "[\(kind.rawValue) → \(request.target.minimalIdentifier)] \(request.text)"
                if request.wantsWordPairs, request.text == LookupSample.sentence {
                    text += "\n⟦words⟧\n\(LookupSample.word)|\(LookupSample.meaning)\nwindow|靠窗\nseat|座位"
                }
                let pieces: [Substring]
                if kind.isAI, fixture != nil {
                    pieces = stride(from: 0, to: text.count, by: 5).map { text.dropFirst($0).prefix(5) }
                } else {
                    pieces = kind.isAI ? text.split(separator: " ", omittingEmptySubsequences: false).map { $0 + " " } : [Substring(text)]
                }
                for piece in pieces {
                    try await Task.sleep(for: .milliseconds(kind.isAI ? 60 : 150))
                    continuation.yield(String(piece))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

final class StubSpeechPackManager: SpeechPackManaging {
    private let installed: Mutex<Set<String>>

    init(installed: Set<String> = []) {
        self.installed = Mutex(installed)
    }

    func installedPackIDs() -> [String] {
        let current = installed.withLock { $0 }
        return SpeechCatalog.offlinePacks.map(\.id).filter { current.contains($0) }
    }

    func statuses() -> [SpeechPackStatus] {
        let current = installed.withLock { $0 }
        return SpeechCatalog.offlinePacks.map { pack in
            let isOn = current.contains(pack.id)
            return SpeechPackStatus(
                pack: pack,
                isInstalled: isOn,
                installedBytes: isOn ? Int64(pack.downloadMb) * 1_000_000 : 0,
                directory: FileManager.default.temporaryDirectory.appendingPathComponent(pack.id, isDirectory: true)
            )
        }
    }

    func installPack(_ packID: String, progress: (@Sendable (Double) -> Void)?) async throws -> SpeechPackStatus {
        guard let pack = SpeechCatalog.pack(id: packID) else { throw SpeechPackError.unknownPack(packID) }
        for step in 1...4 {
            try await Task.sleep(for: .milliseconds(90))
            progress?(Double(step) / 4.0)
        }
        installed.withLock { _ = $0.insert(packID) }
        return SpeechPackStatus(
            pack: pack,
            isInstalled: true,
            installedBytes: Int64(pack.downloadMb) * 1_000_000,
            directory: FileManager.default.temporaryDirectory.appendingPathComponent(pack.id, isDirectory: true)
        )
    }

    func removePack(_ packID: String) async throws {
        installed.withLock { _ = $0.remove(packID) }
    }
}

struct StubSpeechEngine: SpeechSynthesizing {
    let backend: SpeechBackendKind

    func synthesize(_ request: SpeechSynthesisRequest) -> AsyncThrowingStream<SpeechAudioChunk, Error> {
        AsyncThrowingStream { continuation in
            let sampleRate = 24000
            let frames = 2400
            let samples = (0..<frames).map { i -> Float in
                sinf(Float(i) * 2.0 * .pi * 440.0 / Float(sampleRate)) * 0.08
            }
            continuation.yield(SpeechAudioChunk(samples: samples, sampleRate: sampleRate))
            continuation.finish()
        }
    }
}

struct StubEngineProvider: EngineProviding {
    let account: StubChatGPTAccount
    let secrets: StubSecretStore
    let packManager: StubSpeechPackManager

    init(account: StubChatGPTAccount, secrets: StubSecretStore, scene: String? = nil) {
        self.account = account
        self.secrets = secrets
        let preset: Set<String> = scene == "speechInstalled" ? [SpeechCatalog.defaultPackId, SpeechCatalog.highFidelityPackId] : []
        self.packManager = StubSpeechPackManager(installed: preset)
    }

    var speechPackManager: (any SpeechPackManaging)? { packManager }
    func localSpeechEngine() -> (any SpeechSynthesizing)? { StubSpeechEngine(backend: .localNeural) }
    func cloudSpeechEngine(provider: SpeechCloudProvider, settings: EngineSettings) -> (any SpeechSynthesizing)? {
        StubSpeechEngine(backend: .cloud)
    }
    func isCloudSpeechReady(provider: SpeechCloudProvider, settings: EngineSettings) -> Bool {
        switch provider {
        case .gemini: return (try? secrets.secret(for: .geminiKey)) != nil
        case .googleCloud: return (try? secrets.secret(for: .googleCloudKey)) != nil
        case .openAICompatible: return (try? secrets.secret(for: .apiKey)) != nil
        }
    }
    // WHY: Exercise only the on-device engine without enabling real accounts or global shortcuts.
    private static let sharedLocal = AppleTranslationEngine()
    private var local: AppleTranslationEngine? {
        PreviewSnapshots.activeRealTranslation ? Self.sharedLocal : nil
    }

    func engine(_ kind: EngineKind, settings: EngineSettings) -> any TranslationEngine {
        if kind == .apple, let local { return local }
        return StubEngine(kind: kind)
    }

    func status(of kind: EngineKind, settings: EngineSettings) async -> EngineStatus {
        switch kind {
        case .apple:
            return local == nil ? .ready : await AppleTranslationEngine.status()
        case .claudeCode:
            guard local == nil else { return .needsSetup("Using on-device translation") }
            return ModelCatalog.validateClaudeCodeModel(settings.claudeCodeModel) == nil
                ? .needsSetup("Enter a valid Claude Code model name.") : .ready
        case .chatGPT:
            return await account.isSignedIn ? .ready : .needsSetup("Sign in with ChatGPT")
        case .apiKey:
            guard let url = ModelCatalog.validatedAPIEndpointURL(settings.apiKey.baseURL),
                  !settings.apiKey.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .needsSetup("Choose an API endpoint and model")
            }
            if ["localhost", "127.0.0.1", "::1"].contains(url.host?.lowercased() ?? "") { return .ready }
            return (try? secrets.secret(for: .apiKey)) == nil ? .needsSetup("Enter an API key") : .ready
        case .googleCloud:
            return (try? secrets.secret(for: .googleCloudKey)) == nil ? .needsSetup("Add a Google Cloud key") : .ready
        case .gemini:
            guard (try? secrets.secret(for: .geminiKey)) != nil else { return .needsSetup("Add a Gemini API key from Google AI Studio.") }
            return ModelCatalog.normalizeGeminiModelId(settings.geminiModel) == nil ? .needsSetup("Enter a valid Gemini model ID.") : .ready
        }
    }

    func availableModels(for kind: EngineKind, settings: EngineSettings) async throws -> [String] {
        switch kind {
        case .gemini:
            return ModelCatalog.geminiPresets.map(\.id) + ["gemini-2.5-flash"]
        case .chatGPT:
            return ["gpt-6-luna", "gpt-6.2-sol", "gpt-6.3-astra", "gpt-5.4-nano"]
        case .apiKey:
            return ModelCatalog.matchApiProvider(baseURL: settings.apiKey.baseURL)?.models.map(\.id) ?? ["gpt-6-luna", "gpt-6.2-sol"]
        case .apple, .claudeCode, .googleCloud:
            return []
        }
    }
}

final class StubSecretStore: SecretStoring {
    private let values = Mutex<[SecretKey: String]>([:])

    func secret(for key: SecretKey) throws -> String? {
        values.withLock { $0[key] }
    }

    func setSecret(_ value: String?, for key: SecretKey) throws {
        values.withLock { $0[key] = value }
    }
}

actor StubChatGPTAccount: ChatGPTAccount {
    private var signedIn: Bool
    init(signedIn: Bool = false) { self.signedIn = signedIn }
    var isSignedIn: Bool { signedIn }
    func signIn() async throws { signedIn = true }
    func signOut() async throws { signedIn = false }
}

struct StubPointerTextReader: PointerTextReading {
    func sourceText(at point: CGPoint) async throws -> SourceText {
        let text = LookupSample.sentence
        let focus = text.range(of: LookupSample.word)
        return SourceText(text: text, origin: .hover, focusRange: focus)
    }
}

struct StubSelectionReader: SelectionReading {
    func selectedText() async throws -> SourceText? { nil }
}

struct StubImageTextReader: ImageTextReading {
    func lines(in image: CGImage) async throws -> [RecognizedLine] {
        switch PreviewSnapshots.activeScene {
        case "imageEmpty", "pickEmpty": return []
        case "imageError", "pickError": throw CocoaError(.fileReadCorruptFile)
        case "pickSlow":
            try await Task.sleep(for: .seconds(3))
            return try await VisionImageTextReader().lines(in: image)
        case "pick", "pickSelected", "pickText", "pickEdit", "pickCopied", "ticket":
            return try await VisionImageTextReader().lines(in: image)
        case "imageSlow": try await Task.sleep(for: .seconds(2))
        default: break
        }
        let scale = CGFloat(image.width) / StubImages.size.width
        return StubImages.layout.map { item in
            RecognizedLine(text: item.text, box: item.box.applying(CGAffineTransform(scaleX: scale, y: scale)))
        }
    }
}

@MainActor
final class StubTriggerMonitor: TriggerMonitoring {
    private(set) var handler: (@MainActor (HotkeyEvent) -> Void)?
    func start(keys: HotkeyMap, handler: @escaping @MainActor (HotkeyEvent) -> Void) throws { self.handler = handler }
    func stop() { handler = nil }
}

@MainActor
final class StubPermissions {
    private var granted: Set<Permission> = {
        switch PreviewSnapshots.activeScene {
        case "onboarding", "onboardingDisk", "onboardingRelocated": []
        case "onboardingReady": [.accessibility, .screenRecording]
        default: [.accessibility]
        }
    }()
    func isGranted(_ permission: Permission) -> Bool { granted.contains(permission) }
    func grant(_ permission: Permission) { granted.insert(permission) }
    func openSettings(_ permission: Permission) { granted.insert(permission) }
}

enum StubImages {
    static let size = CGSize(width: 720, height: 340)

    struct Line {
        var text: String
        var origin: CGPoint
        var fontSize: CGFloat
        var light: Bool

        var font: NSFont { NSFont.systemFont(ofSize: fontSize, weight: light ? .semibold : .regular) }

        var box: CGRect {
            let measured = (text as NSString).size(withAttributes: [.font: font])
            return CGRect(origin: origin, size: CGSize(width: measured.width.rounded(.up), height: measured.height.rounded(.up)))
        }
    }

    static let layout: [Line] = [
        Line(text: "Welcome to Keyling", origin: CGPoint(x: 32, y: 20), fontSize: 30, light: true),
        Line(text: "Point at any sentence on screen and press the", origin: CGPoint(x: 32, y: 104), fontSize: 22, light: false),
        Line(text: "Trigger Key. Keyling translates it and shows the", origin: CGPoint(x: 32, y: 134), fontSize: 22, light: false),
        Line(text: "result right next to the pointer.", origin: CGPoint(x: 32, y: 164), fontSize: 22, light: false),
        Line(text: "To translate an image, press the image shortcut", origin: CGPoint(x: 32, y: 236), fontSize: 22, light: false),
        Line(text: "and drag to capture an area of the screen.", origin: CGPoint(x: 32, y: 266), fontSize: 22, light: false),
    ]

    static var lines: [String] { layout.map(\.text) }

    static func screenText(width: CGFloat) -> ScreenText {
        let scale = width / size.width
        return ScreenText(lines: layout.map { item in
            var segments: [RecognizedLine.Segment] = []
            func advance(_ end: String.Index) -> CGFloat {
                (String(item.text[..<end]) as NSString).size(withAttributes: [.font: item.font]).width
            }
            item.text.enumerateSubstrings(in: item.text.startIndex..., options: .byWords) { _, range, _, _ in
                let start = advance(range.lowerBound)
                let box = CGRect(x: item.box.minX + start, y: item.box.minY, width: advance(range.upperBound) - start, height: item.box.height)
                let lower = item.text.distance(from: item.text.startIndex, to: range.lowerBound)
                let upper = item.text.distance(from: item.text.startIndex, to: range.upperBound)
                segments.append(.init(range: lower..<upper, box: box.applying(.init(scaleX: scale, y: scale))))
            }
            return RecognizedLine(text: item.text, box: item.box.applying(.init(scaleX: scale, y: scale)), segments: segments)
        })
    }

    static func screenSnapshots() throws -> [ScreenSnapshot] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return try ids.prefix(Int(count)).map { id in
            let frame = CGDisplayBounds(id)
            let scale = CGFloat(CGDisplayCopyDisplayMode(id)?.pixelWidth ?? Int(frame.width)) / max(frame.width, 1)
            let size = CGSize(width: frame.width * scale, height: frame.height * scale)
            return ScreenSnapshot(displayID: id, frame: frame, image: try sample(size: size))
        }
    }

    struct RenderError: Error {}

    static func sample(size: CGSize = size) throws -> CGImage {
        let width = max(Int(size.width), Int(Self.size.width))
        let height = max(Int(size.height), Int(Self.size.height))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw RenderError() }
        let paper = Theme.nsDynamic(light: 0xFFFCF3, dark: 0xFFFCF3)
        let ink = Theme.nsDynamic(light: 0x1C1512, dark: 0x1C1512)
        let banner = Theme.nsDynamic(light: 0xFFC61A, dark: 0xFFC61A)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        paper.setFill()
        CGRect(x: 0, y: 0, width: width, height: height).fill()
        banner.setFill()
        CGRect(x: 0, y: 0, width: width, height: 80).fill()
        for x in [604.0, 652] {
            for (color, oval) in [(ink, CGRect(x: x, y: 16, width: 48, height: 48)), (paper, CGRect(x: x + 2.5, y: 18.5, width: 43, height: 43)),
                                  (ink, CGRect(x: x + 19, y: 34, width: 24, height: 24))] {
                color.setFill()
                NSBezierPath(ovalIn: oval).fill()
            }
        }
        for line in layout {
            (line.text as NSString).draw(at: line.origin, withAttributes: [.font: line.font, .foregroundColor: ink])
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage() else { throw RenderError() }
        return image
    }
}
#endif
