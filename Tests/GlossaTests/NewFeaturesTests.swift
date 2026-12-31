import AppKit
import Darwin
import Foundation
import GlossaCapture
import GlossaCore
import Synchronization
import Testing
@testable import Glossa

private final class VisionMockState: @unchecked Sendable {
    let lock = NSLock()
    var visionCalls: [(engine: EngineKind, model: String)] = []
    var textCalls: [(engine: EngineKind, model: String, text: String)] = []
    var visionResult: Result<[ImageParagraphTranslation], Error> = .success([])
}

private struct VisionMockEngine: ImageTranslationEngine {
    let kind: EngineKind
    let model: String
    let state: VisionMockState
    var displayName: String { kind.rawValue }
    var supportsImageInput: Bool { true }

    func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
        let kind = kind, model = model, state = state
        return AsyncThrowingStream { continuation in
            state.lock.withLock { state.textCalls.append((kind, model, request.text)) }
            continuation.yield("text(\(model)): \(request.text)")
            continuation.finish()
        }
    }

    func translateImageParagraphs(
        image: ImagePayload,
        paragraphs: [ImageParagraphInput]
    ) async throws -> [ImageParagraphTranslation] {
        state.lock.withLock { state.visionCalls.append((kind, model)) }
        return try state.lock.withLock { state.visionResult }.get()
    }
}

private struct VisionMockProvider: EngineProviding {
    let state: VisionMockState

    func engine(_ kind: EngineKind, settings: EngineSettings) -> any TranslationEngine {
        VisionMockEngine(kind: kind, model: settings.model(for: kind), state: state)
    }

    func status(of kind: EngineKind, settings: EngineSettings) async -> EngineStatus {
        kind == .gemini || kind == .apple ? .ready : .needsSetup("setup")
    }
}

private func sendUnixIPC(_ command: BrowserIPCCommand, to socketPath: String) throws -> BrowserIPCResponse {
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    defer { Darwin.close(fd) }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(socketPath.utf8)
    withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        raw.copyBytes(from: bytes)
        raw[bytes.count] = 0
    }
    let len = socklen_t(MemoryLayout.offset(of: \sockaddr_un.sun_path)! + bytes.count + 1)
    let ok = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, len) }
    }
    guard ok == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ECONNREFUSED) }
    let framed = NativeMessageFraming.encode(try JSONEncoder().encode(command))
    _ = framed.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, framed.count) }
    let reply = try #require(try NativeMessageFraming.readMessage(maxBytes: BrowserNativeMessaging.maxIPCMessageBytes) { count in
        var buf = [UInt8](repeating: 0, count: count)
        let n = Darwin.read(fd, &buf, count)
        return n > 0 ? Data(buf.prefix(n)) : Data()
    })
    return try JSONDecoder().decode(BrowserIPCResponse.self, from: reply)
}

@MainActor
@Test func imageWorkspaceVisionFallbackModelOverrideAndDefaultPromotion() async throws {
    let (store, _, cleanUp) = try temporaryStore(.gemini)
    defer { cleanUp() }
    store.settings.engines.geminiModel = "gemini-3.5-flash-lite"

    let state = VisionMockState()
    state.visionResult = .success([
        ImageParagraphTranslation(index: 0, correctedSourceText: "Vision Fixed", translatedText: "视觉译文一"),
        ImageParagraphTranslation(index: 1, correctedSourceText: "Vision Second", translatedText: "视觉译文二"),
    ])

    let lines = [
        RecognizedLine(text: "Raw One", box: CGRect(x: 20, y: 20, width: 160, height: 24)),
        RecognizedLine(text: "Raw Two", box: CGRect(x: 20, y: 90, width: 160, height: 24)),
    ]
    var env = AppEnvironment.stubbed()
    env.engines = VisionMockProvider(state: state)
    env.imageText = CountedImageReader(lines)

    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let doc = ImageTranslation(
        image: try StubImages.sample(),
        environment: env,
        store: store,
        clipboard: ImageClipboard(board)
    )
    defer { doc.close() }
    doc.startIfNeeded()
    await waitUntil(polls: 500) { doc.phase == .done }
    #expect(doc.phase == .done && doc.blocks[0].visionText == "Vision Fixed" && !doc.blocks[0].isUserCorrected)
    #expect(doc.translatedText == "视觉译文一\n\n视觉译文二")
    #expect(state.lock.withLock { state.visionCalls.count == 1 && state.textCalls.isEmpty })

    // WHY: An engine that sees the picture could guess a half-covered word, so a covered picture is translated from its visible text only.
    let sample = try StubImages.sample(), style = AnnotationStyle(color: InkColor(hex: 0), lineWidth: 1)
    var annotations = AnnotationDocument(viewport: CGRect(x: 0, y: 0, width: sample.width, height: sample.height))
    annotations.nodes = [AnnotationNode(shape: .redact(.rect(CGRect(x: 0, y: 105, width: 200, height: 40)), .solidMask), style: style)]
    let crop = try await SnipTextCrop.sealed(sample, annotations: annotations)
    let covered = ImageTranslation(image: crop.image, cover: crop.cover, environment: env, store: store, clipboard: ImageClipboard(board))
    defer { covered.close() }
    covered.startIfNeeded()
    await waitUntil(polls: 500) { covered.phase == .done }
    #expect(covered.phase == .done && covered.visionFallbackNote != nil)
    #expect(state.lock.withLock { state.visionCalls.count == 1 && state.textCalls.map(\.text) == ["Raw One"] })

    state.lock.withLock {
        state.visionCalls.removeAll()
        state.textCalls.removeAll()
        state.visionResult = .failure(EngineError.invalidResponse("image_url is not supported by this model"))
    }
    doc.pickModel("gemini-helium")
    await waitUntil(polls: 500) { doc.phase == .done }
    #expect(doc.phase == .done && doc.visionFallbackNote != nil && doc.activeModelOverride == "gemini-helium" && doc.canMakeActiveDefault)
    #expect(state.lock.withLock { state.visionCalls.last?.model == "gemini-helium" })
    #expect(state.lock.withLock { state.textCalls.count == 2 && state.textCalls.allSatisfy { $0.model == "gemini-helium" } })

    #expect(doc.correct(.translated, at: 0, text: "手动译文"))
    state.lock.withLock { state.textCalls.removeAll(); state.visionCalls.removeAll() }
    doc.pickModel("gemini-4-neon", replacingEdits: false)
    await waitUntil(polls: 500) { doc.phase == .done }
    #expect(doc.transcriptText(.translated, at: 0) == "手动译文")
    #expect(state.lock.withLock { state.textCalls.count == 1 && state.textCalls[0].model == "gemini-4-neon" })

    doc.setViewMode(.text)
    doc.selectTranscript("Raw One", at: 0, side: .original)
    state.lock.withLock { state.textCalls.removeAll() }
    #expect(doc.translateSelection())
    await waitUntil(polls: 500) { doc.controller.displayed.phase == .done }
    #expect(state.lock.withLock { state.textCalls.last?.model == "gemini-4-neon" })

    doc.makeActiveDefault()
    #expect(store.settings.engines.geminiModel == "gemini-4-neon" && !doc.canMakeActiveDefault)

    state.lock.withLock {
        state.visionCalls.removeAll()
        state.textCalls.removeAll()
        state.visionResult = .failure(EngineError.rateLimited)
    }
    doc.retranslate(paragraph: nil)
    await waitUntil(polls: 500) { if case .problem = doc.phase { true } else { false } }
    #expect(doc.phase == .problem(PopoverProblem(EngineError.rateLimited)))
    #expect(state.lock.withLock { state.textCalls.isEmpty })

    doc.toggleVisionAssist()
    await waitUntil(polls: 500) { doc.phase == .done }
    #expect(!store.settings.useVisionForAiEngines && doc.phase == .done)
    #expect(state.lock.withLock { state.textCalls.count == 2 })
}

@Test func browserIPCServerHandlesPingTextAndSafeImageRoundtrip() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glossa-ipc-\(UUID().uuidString.prefix(8))", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let socketURL = dir.appendingPathComponent("ipc.sock")
    let tempRoot = dir.appendingPathComponent("browser-tmp", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    let safeImage = tempRoot.appendingPathComponent("chrome-ok.png")
    try Data([1, 2, 3]).write(to: safeImage)

    let received = Mutex<[String]>([])
    let handler = BrowserExtensionHost.makeCommandHandler(
        appVersion: "0.7.0",
        tempRoot: tempRoot,
        onTranslateText: { text in received.withLock { $0.append("text:\(text)") }; return .ok },
        onTranslateImage: { url, del in received.withLock { $0.append("img:\(url.lastPathComponent):\(del)") }; return .ok }
    )
    let server = BrowserIPCServer(socketURL: socketURL, handler: handler)
    #expect(server.start())
    defer { server.stop() }

    let attrs = try FileManager.default.attributesOfItem(atPath: socketURL.path)
    #expect((attrs[.posixPermissions] as? Int) == 0o600)
    #expect(BrowserExtensionHost.isTransientBundlePath(URL(fileURLWithPath: "/tmp/build/app.noindex/Glossa.app")))
    #expect(!BrowserExtensionHost.isTransientBundlePath(URL(fileURLWithPath: "/Applications/Glossa.app")))

    #expect(try sendUnixIPC(.ping, to: socketURL.path) == .pong(running: true, version: "0.7.0"))
    #expect(try sendUnixIPC(.translateText(text: "Hello Chrome"), to: socketURL.path) == .ok)
    #expect(try sendUnixIPC(.translateImage(imagePath: safeImage.path, deleteAfterLoad: true), to: socketURL.path) == .ok)
    #expect(!(try sendUnixIPC(.translateImage(imagePath: "/etc/passwd", deleteAfterLoad: true), to: socketURL.path)).ok)
    #expect(received.withLock { $0 } == ["text:Hello Chrome", "img:chrome-ok.png:true"])
}
