import CSherpaOnnxABI
import Darwin
import Foundation
import GlossaCore

private final class SherpaDynamicLibrary: @unchecked Sendable {
    private let ortHandle: UnsafeMutableRawPointer?
    private let sherpaHandle: UnsafeMutableRawPointer
    let createTts: SherpaCreateOfflineTtsFn
    let destroyTts: SherpaDestroyOfflineTtsFn
    let sampleRate: SherpaOfflineTtsSampleRateFn
    let generateWithCallback: SherpaOfflineTtsGenerateWithCallbackWithArgFn
    let destroyAudio: SherpaDestroyGeneratedAudioFn

    init(cApiDylibURL: URL) throws {
        let libDir = cApiDylibURL.deletingLastPathComponent()
        let ortURL = libDir.appendingPathComponent("libonnxruntime.dylib")
        // WHY: Preload libonnxruntime from the verified runtime directory before loading sherpa-onnx.
        if FileManager.default.isReadableFile(atPath: ortURL.path) {
            ortHandle = dlopen(ortURL.path, RTLD_NOW | RTLD_GLOBAL)
        } else {
            ortHandle = nil
        }
        guard let handle = dlopen(cApiDylibURL.path, RTLD_NOW | RTLD_LOCAL) else {
            let reason = dlerror().map { String(cString: $0) } ?? "dlopen failed"
            throw SpeechEngineError.synthesisFailed("Failed to load sherpa-onnx runtime: \(reason)")
        }
        sherpaHandle = handle

        func load<T>(_ symbol: String, as type: T.Type) throws -> T {
            guard let raw = dlsym(handle, symbol) else {
                throw SpeechEngineError.synthesisFailed("Missing sherpa-onnx symbol \(symbol)")
            }
            return unsafeBitCast(raw, to: type)
        }

        createTts = try load("SherpaOnnxCreateOfflineTts", as: SherpaCreateOfflineTtsFn.self)
        destroyTts = try load("SherpaOnnxDestroyOfflineTts", as: SherpaDestroyOfflineTtsFn.self)
        sampleRate = try load("SherpaOnnxOfflineTtsSampleRate", as: SherpaOfflineTtsSampleRateFn.self)
        generateWithCallback = try load("SherpaOnnxOfflineTtsGenerateWithCallbackWithArg", as: SherpaOfflineTtsGenerateWithCallbackWithArgFn.self)
        destroyAudio = try load("SherpaOnnxDestroyOfflineTtsGeneratedAudio", as: SherpaDestroyGeneratedAudioFn.self)
    }

    deinit {
        dlclose(sherpaHandle)
        if let ortHandle { dlclose(ortHandle) }
    }
}

private final class CallbackBox: @unchecked Sendable {
    let sampleRate: Int
    let continuation: AsyncThrowingStream<SpeechAudioChunk, Error>.Continuation
    private let lock = NSLock()
    private var cancelled = false

    init(sampleRate: Int, continuation: AsyncThrowingStream<SpeechAudioChunk, Error>.Continuation) {
        self.sampleRate = sampleRate
        self.continuation = continuation
    }

    func cancel() {
        lock.withLock { cancelled = true }
    }

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    func emit(samples: UnsafePointer<Float>?, count: Int32) -> Int32 {
        if isCancelled { return 0 }
        guard let samples, count > 0 else { return 1 }
        let buffer = Array(UnsafeBufferPointer(start: samples, count: Int(count)))
        continuation.yield(SpeechAudioChunk(samples: buffer, sampleRate: sampleRate))
        return isCancelled ? 0 : 1
    }
}

private func sherpaChunkTrampoline(
    samples: UnsafePointer<Float>?,
    count: Int32,
    arg: UnsafeMutableRawPointer?
) -> Int32 {
    guard let arg else { return 0 }
    let box = Unmanaged<CallbackBox>.fromOpaque(arg).takeUnretainedValue()
    return box.emit(samples: samples, count: count)
}

// WHY: Keep one warm native sherpa-onnx session per active pack for sub-250 ms warm TTFA without Xcode.
public final class SherpaOnnxSpeechEngine: SpeechSynthesizing, @unchecked Sendable {
    public let backend = SpeechBackendKind.localNeural
    private let packManager: SpeechPackManager
    private let lock = NSLock()
    private var library: SherpaDynamicLibrary?
    private var activePackID: String?
    private var activeSession: UnsafeRawPointer?
    private var activeSampleRate: Int = 24000

    public init(packManager: SpeechPackManager = SpeechPackManager()) {
        self.packManager = packManager
    }

    deinit {
        unloadSession()
    }

    public func unloadSession() {
        lock.withLock {
            if let session = activeSession, let lib = library {
                lib.destroyTts(session)
            }
            activeSession = nil
            activePackID = nil
        }
    }

    public func synthesize(_ request: SpeechSynthesisRequest) -> AsyncThrowingStream<SpeechAudioChunk, Error> {
        AsyncThrowingStream { continuation in
            let work = Task.detached(priority: .userInitiated) { [weak self] in
                guard let self else {
                    continuation.finish(throwing: SpeechEngineError.cancelled)
                    return
                }
                do {
                    let packID = request.packID
                        ?? SpeechRoutingPolicy.resolveNeuralPack(
                            installedPackIDs: self.packManager.installedPackIDs(),
                            preferredPackID: nil,
                            language: request.language
                        )
                    guard let packID, let pack = SpeechCatalog.pack(id: packID) else {
                        throw SpeechEngineError.notInstalled
                    }
                    let (lib, session, sr) = try self.acquireSession(for: pack)
                    let normalized = SpeechTextFrontEnd.normalize(request.text, language: request.language)
                    let chunks = SpeechTextFrontEnd.chunkForStreaming(normalized, language: request.language)
                    let sid: Int32 = pack.kind == .kokoro
                        ? Int32(SpeechCatalog.defaultKokoroSpeakerId(for: request.language, preferredVoiceID: request.voiceID))
                        : 0
                    let speed = Float(max(0.5, min(2.0, request.speed)))

                    let box = CallbackBox(sampleRate: sr, continuation: continuation)
                    continuation.onTermination = { _ in box.cancel() }
                    let unmanaged = Unmanaged.passUnretained(box)

                    for (index, chunkText) in chunks.enumerated() {
                        if Task.isCancelled || box.isCancelled { break }
                        let generated: UnsafePointer<SherpaOnnxGeneratedAudio>? = chunkText.withCString { cText in
                            lib.generateWithCallback(session, cText, sid, speed, sherpaChunkTrampoline, unmanaged.toOpaque())
                        }
                        if let generated {
                            lib.destroyAudio(generated)
                        } else if !box.isCancelled {
                            throw SpeechEngineError.synthesisFailed("sherpa-onnx returned null audio")
                        }
                        if index + 1 < chunks.count && !box.isCancelled {
                            let pauseCount = max(1, Int(Double(sr) * 0.06))
                            continuation.yield(SpeechAudioChunk(samples: [Float](repeating: 0, count: pauseCount), sampleRate: sr))
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch let error as SpeechEngineError {
                    continuation.finish(throwing: error)
                } catch {
                    continuation.finish(throwing: SpeechEngineError.synthesisFailed(error.localizedDescription))
                }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    private func acquireSession(for pack: SpeechPackDescriptor) throws -> (SherpaDynamicLibrary, UnsafeRawPointer, Int) {
        try lock.withLock {
            if let lib = library, let session = activeSession, activePackID == pack.id,
               packManager.isPackInstalled(pack.id) {
                return (lib, session, activeSampleRate)
            }
            let lib: SherpaDynamicLibrary
            if let existing = library {
                lib = existing
            } else {
                guard let dylibURL = packManager.runtimeLibraryURL() else {
                    throw SpeechEngineError.notInstalled
                }
                lib = try SherpaDynamicLibrary(cApiDylibURL: dylibURL)
                library = lib
            }
            if let old = activeSession {
                lib.destroyTts(old)
                activeSession = nil
                activePackID = nil
            }
            let session = try createSession(for: pack, with: lib)
            let sr = Int(lib.sampleRate(session))
            activeSession = session
            activePackID = pack.id
            activeSampleRate = sr > 0 ? sr : 24000
            return (lib, session, activeSampleRate)
        }
    }

    private func createSession(for pack: SpeechPackDescriptor, with lib: SherpaDynamicLibrary) throws -> UnsafeRawPointer {
        let dir = packManager.packDirectory(for: pack.id)
        var cStrings: [UnsafeMutablePointer<CChar>] = []
        defer { cStrings.forEach { free($0) } }

        func dup(_ value: String) -> UnsafePointer<CChar> {
            let ptr = strdup(value)!
            cStrings.append(ptr)
            return UnsafePointer(ptr)
        }

        var config = SherpaOnnxOfflineTtsConfig()
        config.model.provider = dup("cpu")
        config.model.debug = 0
        // WHY: 8 CPU threads on Apple Silicon fp32 runs Kokoro 3.3x faster than int8 and keeps Matcha under 25 ms.
        config.model.num_threads = Int32(min(8, max(2, ProcessInfo.processInfo.activeProcessorCount)))
        // WHY: Keep rule_fsts empty so Chinese number FSTs never hijack English numerals; GlossaCore normalizes per language.
        config.rule_fsts = dup("")
        config.rule_fars = dup("")
        config.max_num_sentences = 1
        config.silence_scale = 0.2

        switch pack.kind {
        case .matcha:
            guard let am = packManager.findFile(named: "model-steps-3.onnx", under: dir),
                  let voc = packManager.findFile(named: "vocos-16khz-univ.onnx", under: dir),
                  let tokens = packManager.findFile(named: "tokens.txt", under: dir),
                  let lexicon = packManager.findFile(named: "lexicon.txt", under: dir) else {
                throw SpeechEngineError.notInstalled
            }
            let dataDir = am.deletingLastPathComponent().appendingPathComponent("espeak-ng-data")
            config.model.matcha.acoustic_model = dup(am.path)
            config.model.matcha.vocoder = dup(voc.path)
            config.model.matcha.tokens = dup(tokens.path)
            config.model.matcha.lexicon = dup(lexicon.path)
            config.model.matcha.data_dir = dup(FileManager.default.fileExists(atPath: dataDir.path) ? dataDir.path : "")
            config.model.matcha.noise_scale = 0.667
            config.model.matcha.length_scale = 1.0
        case .kokoro:
            guard let model = packManager.findFile(named: "model.onnx", under: dir)
                    ?? packManager.findFile(named: "model.int8.onnx", under: dir),
                  let voices = packManager.findFile(named: "voices.bin", under: dir),
                  let tokens = packManager.findFile(named: "tokens.txt", under: dir) else {
                throw SpeechEngineError.notInstalled
            }
            let modelDir = model.deletingLastPathComponent()
            let dataDir = modelDir.appendingPathComponent("espeak-ng-data")
            let usLex = modelDir.appendingPathComponent("lexicon-us-en.txt")
            let zhLex = modelDir.appendingPathComponent("lexicon-zh.txt")
            let lexicons = [usLex, zhLex].filter { FileManager.default.fileExists(atPath: $0.path) }.map(\.path)
            config.model.kokoro.model = dup(model.path)
            config.model.kokoro.voices = dup(voices.path)
            config.model.kokoro.tokens = dup(tokens.path)
            config.model.kokoro.data_dir = dup(FileManager.default.fileExists(atPath: dataDir.path) ? dataDir.path : "")
            config.model.kokoro.lexicon = dup(lexicons.joined(separator: ","))
            config.model.kokoro.length_scale = 1.0
        case .vits:
            guard let model = packManager.findFirstFile(withSuffix: ".onnx", under: dir),
                  let tokens = packManager.findFile(named: "tokens.txt", under: dir) else {
                throw SpeechEngineError.notInstalled
            }
            let modelDir = model.deletingLastPathComponent()
            let dataDir = modelDir.appendingPathComponent("espeak-ng-data")
            let lexicon = modelDir.appendingPathComponent("lexicon.txt")
            config.model.vits.model = dup(model.path)
            config.model.vits.tokens = dup(tokens.path)
            config.model.vits.data_dir = dup(FileManager.default.fileExists(atPath: dataDir.path) ? dataDir.path : "")
            config.model.vits.lexicon = dup(FileManager.default.fileExists(atPath: lexicon.path) ? lexicon.path : "")
            config.model.vits.noise_scale = 0.667
            config.model.vits.noise_scale_w = 0.8
            config.model.vits.length_scale = 1.0
        }

        guard let session = lib.createTts(&config) else {
            throw SpeechEngineError.synthesisFailed("Failed to initialize sherpa-onnx pack \(pack.id)")
        }
        return session
    }
}
