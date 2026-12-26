import Foundation
import GlossaCore

// WHY: Only invoked when the user explicitly opts into cloud speech; reuses existing Glossa secrets.
public struct CloudSpeechEngine: SpeechSynthesizing {
    public let backend = SpeechBackendKind.cloud
    private let provider: SpeechCloudProvider
    private let engineSettings: EngineSettings
    private let secrets: any SecretStoring
    private let session: URLSession
    private let firstAudioTimeout: Duration

    public init(
        provider: SpeechCloudProvider,
        engineSettings: EngineSettings,
        secrets: any SecretStoring,
        session: URLSession = URLSession(configuration: .ephemeral),
        firstAudioTimeout: Duration = .seconds(SpeechCatalog.cloudFirstAudioTimeoutSeconds)
    ) {
        self.provider = provider
        self.engineSettings = engineSettings
        self.secrets = secrets
        self.session = session
        self.firstAudioTimeout = firstAudioTimeout
    }

    public static func isProviderReady(
        _ provider: SpeechCloudProvider,
        settings: EngineSettings,
        secrets: any SecretStoring
    ) -> Bool {
        switch provider {
        case .gemini:
            return GeminiEngine.key(in: secrets) != nil
        case .googleCloud:
            return (try? secrets.secret(for: .googleCloudKey))?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        case .openAICompatible:
            guard let url = try? HTTP.endpoint(settings.apiKey.baseURL, path: "audio/speech") else { return false }
            if HTTP.isLocalHost(url) { return true }
            return (try? secrets.secret(for: .apiKey))?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }
    }

    public func synthesize(_ request: SpeechSynthesisRequest) -> AsyncThrowingStream<SpeechAudioChunk, Error> {
        AsyncThrowingStream { continuation in
            let work = Task {
                do {
                    let normalized = SpeechTextFrontEnd.normalize(request.text, language: request.language)
                    switch provider {
                    case .gemini:
                        try await synthesizeGemini(text: normalized, request: request, into: continuation)
                    case .googleCloud:
                        try await synthesizeGoogleCloud(text: normalized, request: request, into: continuation)
                    case .openAICompatible:
                        try await synthesizeOpenAICompatible(text: normalized, request: request, into: continuation)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch let error as SpeechEngineError {
                    continuation.finish(throwing: error)
                } catch {
                    continuation.finish(throwing: SpeechEngineError.network(error.localizedDescription))
                }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    private func synthesizeGemini(
        text: String,
        request: SpeechSynthesisRequest,
        into continuation: AsyncThrowingStream<SpeechAudioChunk, Error>.Continuation
    ) async throws {
        guard let key = GeminiEngine.key(in: secrets) else {
            throw SpeechEngineError.notConfigured("Add a Gemini API key in Engine Settings.")
        }
        guard let url = URL(string: "\(ModelCatalog.geminiModelsBaseURL)/\(SpeechCatalog.geminiTtsModel):streamGenerateContent?alt=sse") else {
            throw SpeechEngineError.invalidResponse("Invalid Gemini TTS endpoint.")
        }
        let voiceName = (request.voiceID?.isEmpty == false ? request.voiceID! : SpeechCatalog.geminiTtsVoice)
        let prompt = request.speed < 0.9
            ? "Read the following text aloud slowly and clearly for language shadowing. Speak only the text:\n\(text)"
            : "Read the following text aloud naturally. Speak only the text:\n\(text)"
        let body: [String: Any] = [
            "contents": [["role": "user", "parts": [["text": prompt]]]],
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "speechConfig": [
                    "voiceConfig": [
                        "prebuiltVoiceConfig": ["voiceName": voiceName],
                    ],
                ],
            ],
        ]
        var http = try HTTP.request(url: url, body: body)
        http.timeoutInterval = Double(SpeechCatalog.cloudFirstAudioTimeoutSeconds * 3)
        http.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        http.setValue("text/event-stream", forHTTPHeaderField: "Accept")

        let (bytes, response) = try await fetchWithTimeout(http)
        try validateHTTP(response)

        var sawAudio = false
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let jsonText = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard !jsonText.isEmpty, jsonText != "[DONE]",
                  let data = jsonText.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let candidates = obj["candidates"] as? [[String: Any]] else { continue }
            for candidate in candidates {
                guard let content = candidate["content"] as? [String: Any],
                      let parts = content["parts"] as? [[String: Any]] else { continue }
                for part in parts {
                    guard let inline = part["inlineData"] as? [String: Any],
                          let b64 = inline["data"] as? String,
                          let pcm = Data(base64Encoded: b64) else { continue }
                    let mime = (inline["mimeType"] as? String) ?? "audio/L16;rate=24000"
                    let rate = Self.parseSampleRate(fromMime: mime) ?? 24000
                    let floats = Self.pcm16LEToFloat(pcm)
                    if !floats.isEmpty {
                        sawAudio = true
                        continuation.yield(SpeechAudioChunk(samples: floats, sampleRate: rate))
                    }
                }
            }
        }
        if !sawAudio { throw SpeechEngineError.invalidResponse("Gemini TTS returned no audio.") }
    }

    private func synthesizeGoogleCloud(
        text: String,
        request: SpeechSynthesisRequest,
        into continuation: AsyncThrowingStream<SpeechAudioChunk, Error>.Continuation
    ) async throws {
        guard let key = try secrets.secret(for: .googleCloudKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else {
            throw SpeechEngineError.notConfigured("Add a Google Cloud API key in Engine Settings.")
        }
        guard let url = URL(string: SpeechCatalog.googleCloudTtsEndpoint) else {
            throw SpeechEngineError.invalidResponse("Invalid Google Cloud TTS URL.")
        }
        let langCode = Self.googleLanguageCode(request.language)
        var voice: [String: Any] = ["languageCode": langCode]
        if let voiceID = request.voiceID, !voiceID.isEmpty {
            voice["name"] = voiceID
        } else {
            voice["name"] = "\(langCode)-Chirp3-HD-Kore"
        }
        let body: [String: Any] = [
            "input": ["text": text],
            "voice": voice,
            "audioConfig": [
                "audioEncoding": "LINEAR16",
                "sampleRateHertz": 24000,
                "speakingRate": max(0.25, min(2.0, request.speed)),
            ],
        ]
        var http = try HTTP.request(url: url, body: body)
        http.timeoutInterval = Double(SpeechCatalog.cloudFirstAudioTimeoutSeconds * 2)
        http.setValue(key, forHTTPHeaderField: "X-Goog-Api-Key")

        let (data, response) = try await fetchDataWithTimeout(http)
        try validateHTTP(response)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let b64 = obj["audioContent"] as? String,
              let raw = Data(base64Encoded: b64) else {
            throw SpeechEngineError.invalidResponse("Google Cloud TTS returned no audioContent.")
        }
        let pcm = Self.stripWavHeaderIfPresent(raw)
        let floats = Self.pcm16LEToFloat(pcm)
        guard !floats.isEmpty else { throw SpeechEngineError.invalidResponse("Empty PCM payload.") }
        continuation.yield(SpeechAudioChunk(samples: floats, sampleRate: 24000))
    }

    private func synthesizeOpenAICompatible(
        text: String,
        request: SpeechSynthesisRequest,
        into continuation: AsyncThrowingStream<SpeechAudioChunk, Error>.Continuation
    ) async throws {
        let url: URL
        do {
            url = try HTTP.endpoint(engineSettings.apiKey.baseURL, path: "audio/speech")
        } catch {
            throw SpeechEngineError.notConfigured("Configure an OpenAI-compatible API endpoint first.")
        }
        let local = HTTP.isLocalHost(url)
        let key = local ? "" : (try secrets.secret(for: .apiKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard local || !key.isEmpty else {
            throw SpeechEngineError.notConfigured("Add an API key in Engine Settings.")
        }
        let voice = (request.voiceID?.isEmpty == false ? request.voiceID! : "alloy")
        let body: [String: Any] = [
            "model": "tts-1",
            "input": text,
            "voice": voice,
            "response_format": "pcm",
            "speed": max(0.25, min(2.0, request.speed)),
        ]
        var http = try HTTP.request(url: url, body: body, token: key.isEmpty ? nil : key)
        http.timeoutInterval = Double(SpeechCatalog.cloudFirstAudioTimeoutSeconds * 3)
        let (bytes, response) = try await fetchWithTimeout(http)
        try validateHTTP(response)

        var pending = Data()
        pending.reserveCapacity(16_384)
        var sawAudio = false
        for try await byte in bytes {
            try Task.checkCancellation()
            pending.append(byte)
            if pending.count >= 9600 {
                let evenCount = pending.count - (pending.count % 2)
                let slice = pending.prefix(evenCount)
                let floats = Self.pcm16LEToFloat(Data(slice))
                pending.removeFirst(evenCount)
                if !floats.isEmpty {
                    sawAudio = true
                    continuation.yield(SpeechAudioChunk(samples: floats, sampleRate: 24000))
                }
            }
        }
        if pending.count >= 2 {
            let evenCount = pending.count - (pending.count % 2)
            let floats = Self.pcm16LEToFloat(Data(pending.prefix(evenCount)))
            if !floats.isEmpty {
                sawAudio = true
                continuation.yield(SpeechAudioChunk(samples: floats, sampleRate: 24000))
            }
        }
        if !sawAudio { throw SpeechEngineError.invalidResponse("Speech endpoint returned no audio.") }
    }

    private func fetchWithTimeout(_ request: URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse) {
        try await withThrowingTaskGroup(of: (URLSession.AsyncBytes, URLResponse).self) { group in
            group.addTask { try await self.session.bytes(for: request, delegate: NoRedirect.shared) }
            group.addTask {
                try await Task.sleep(for: self.firstAudioTimeout)
                throw SpeechEngineError.timeout
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }

    private func fetchDataWithTimeout(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await withThrowingTaskGroup(of: (Data, URLResponse).self) { group in
            group.addTask { try await HTTP.data(for: request, session: self.session) }
            group.addTask {
                try await Task.sleep(for: self.firstAudioTimeout)
                throw SpeechEngineError.timeout
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }

    private func validateHTTP(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw SpeechEngineError.invalidResponse("Missing HTTP response.")
        }
        switch http.statusCode {
        case 200..<300: return
        case 401, 403: throw SpeechEngineError.unauthorized
        case 408, 504: throw SpeechEngineError.timeout
        case 429: throw SpeechEngineError.rateLimited
        default: throw SpeechEngineError.network("HTTP \(http.statusCode)")
        }
    }

    public static func pcm16LEToFloat(_ data: Data) -> [Float] {
        let sampleCount = data.count / 2
        guard sampleCount > 0 else { return [] }
        var out = [Float](repeating: 0, count: sampleCount)
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in 0..<sampleCount {
                let lo = UInt16(bytes[i * 2])
                let hi = UInt16(bytes[i * 2 + 1]) << 8
                let signed = Int16(bitPattern: lo | hi)
                out[i] = Float(signed) / 32768.0
            }
        }
        return out
    }

    public static func stripWavHeaderIfPresent(_ data: Data) -> Data {
        guard data.count > 44,
              String(decoding: data.prefix(4), as: UTF8.self) == "RIFF" else { return data }
        return data.dropFirst(44)
    }

    public static func parseSampleRate(fromMime mime: String) -> Int? {
        for part in mime.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces).lowercased()
            if trimmed.hasPrefix("rate="), let val = Int(trimmed.dropFirst(5)) {
                return val
            }
        }
        return nil
    }

    private static func googleLanguageCode(_ tag: String) -> String {
        switch SpeechTextFrontEnd.normalizedLanguagePrefix(tag) {
        case "zh-Hans": "cmn-CN"
        case "zh-Hant": "cmn-TW"
        case "en": tag.lowercased() == "en-gb" ? "en-GB" : "en-US"
        case "ja": "ja-JP"
        case "ko": "ko-KR"
        case "fr": "fr-FR"
        case "de": "de-DE"
        case "es": "es-ES"
        default: "en-US"
        }
    }
}
