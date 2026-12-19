import Foundation
import GlossaCore

// ADR-0002: Use the dedicated Gemini API key without an agent session.
struct GeminiEngine: ImageTranslationEngine {
    let kind = EngineKind.gemini
    let displayName = "Gemini"
    var supportsImageInput: Bool { ModelCatalog.supportsImageInput(for: .gemini, model: model) }
    let secrets: any SecretStoring
    let model: String
    let session: URLSession

    init(secrets: any SecretStoring, model: String = "", session: URLSession = URLSession(configuration: .ephemeral)) {
        self.secrets = secrets
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = session
    }

    static func key(in secrets: any SecretStoring) -> String? {
        guard let raw = try? secrets.secret(for: .geminiKey), SecretKey.validGeminiKey(raw) else { return nil }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func streamEndpoint(for model: String) throws -> URL {
        guard let resolved = ModelCatalog.normalizeGeminiModelId(model),
              let encoded = resolved.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "\(ModelCatalog.geminiModelsBaseURL)/\(encoded):streamGenerateContent?alt=sse") else {
            throw EngineError.notConfigured("Enter a valid Gemini model ID.")
        }
        return url
    }

    static func requestBody(for request: TranslationRequest, model: String) -> [String: Any] {
        var genConfig: [String: Any] = [:]
        switch ModelCatalog.resolveGeminiThinkingMode(for: model) {
        case .budgetZero:
            genConfig["thinkingConfig"] = ["thinkingBudget": 0]
        case .levelMinimal:
            genConfig["thinkingConfig"] = ["thinkingLevel": "MINIMAL"]
        case .levelLow:
            genConfig["thinkingConfig"] = ["thinkingLevel": "LOW"]
        case .omit:
            break
        }
        return [
            "systemInstruction": ["parts": [["text": translationInstructions(for: request)]]],
            "contents": [["role": "user", "parts": [["text": request.text]]]],
            "generationConfig": genConfig,
        ]
    }

    static func imageRequestBody(image: ImagePayload, paragraphs: [ImageParagraphInput], model: String) throws -> [String: Any] {
        var genConfig: [String: Any] = [:]
        switch ModelCatalog.resolveGeminiThinkingMode(for: model) {
        case .budgetZero: genConfig["thinkingConfig"] = ["thinkingBudget": 0]
        case .levelMinimal: genConfig["thinkingConfig"] = ["thinkingLevel": "MINIMAL"]
        case .levelLow: genConfig["thinkingConfig"] = ["thinkingLevel": "LOW"]
        case .omit: break
        }
        let prompt = try ImageVisionProtocol.userPrompt(
            paragraphs: paragraphs,
            imagePixelWidth: image.pixelWidth,
            imagePixelHeight: image.pixelHeight
        )
        return [
            "systemInstruction": ["parts": [["text": ImageVisionProtocol.systemPrompt()]]],
            "contents": [[
                "role": "user",
                "parts": [
                    ["inlineData": ["mimeType": image.mimeType, "data": image.data.base64EncodedString()]],
                    ["text": prompt],
                ],
            ]],
            "generationConfig": genConfig,
        ]
    }

    func translateImageParagraphs(
        image: ImagePayload,
        paragraphs: [ImageParagraphInput]
    ) async throws -> [ImageParagraphTranslation] {
        guard !paragraphs.isEmpty else { return [] }
        try Task.checkCancellation()
        guard let key = Self.key(in: secrets) else {
            throw EngineError.notConfigured("Add a Gemini API key from Google AI Studio.")
        }
        let url = try Self.streamEndpoint(for: model)
        let body = try Self.imageRequestBody(image: image, paragraphs: paragraphs, model: model)
        var http = try HTTP.request(url: url, body: body)
        http.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        http.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        try Task.checkCancellation()
        let raw = try await HTTP.streamText(http, session: session, format: .gemini)
        return try ImageVisionProtocol.parseResponse(raw, expected: paragraphs)
    }

    func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
        translationStream { continuation in
            try Task.checkCancellation()
            guard let key = Self.key(in: secrets) else {
                throw EngineError.notConfigured("Add a Gemini API key from Google AI Studio.")
            }
            let url = try Self.streamEndpoint(for: model)
            let body = Self.requestBody(for: request, model: model)
            var http = try HTTP.request(url: url, body: body)
            http.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            http.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            try Task.checkCancellation()
            try await HTTP.stream(http, session: session, format: .gemini, into: continuation)
        }
    }

    static func fetchAvailableModels(secrets: any SecretStoring, session: URLSession) async throws -> [String] {
        guard let key = Self.key(in: secrets) else {
            throw EngineError.notConfigured("Add a Gemini API key from Google AI Studio.")
        }
        guard let url = URL(string: "\(ModelCatalog.geminiModelsBaseURL)?pageSize=200") else {
            throw EngineError.invalidResponse("Invalid Gemini models URL.")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 15
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await HTTP.boundedData(for: req, session: session, maxBytes: 1_048_576)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw failure(status: http.statusCode, body: data)
        }
        return try parseModelsResponse(data)
    }

    static func parseModelsResponse(_ data: Data) throws -> [String] {
        guard !data.isEmpty else { return [] }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw EngineError.invalidResponse("Could not parse Gemini model list.")
        }
        guard let models = json["models"] as? [[String: Any]] else { return [] }
        var result: [String] = []
        var seen = Set<String>()
        for item in models {
            guard let methods = item["supportedGenerationMethods"] as? [String],
                  methods.contains(where: { $0.caseInsensitiveCompare("generateContent") == .orderedSame }),
                  let rawName = item["name"] as? String,
                  !rawName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let normalized = ModelCatalog.normalizeGeminiModelId(rawName),
                  ModelCatalog.isSupportedTextModelId(normalized) else { continue }
            let lower = normalized.lowercased()
            if seen.insert(lower).inserted { result.append(normalized) }
        }
        return result
    }

    static func failure(status: Int, body: Data) -> EngineError {
        switch status {
        case 400:
            let response = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            let error = response?["error"] as? [String: Any]
            let details = error?["details"] as? [[String: Any]]
            if details?.contains(where: { $0["reason"] as? String == "API_KEY_INVALID" }) == true { return .unauthorized }
            return .invalidResponse("Gemini rejected this request. Check your model access or try shorter text.")
        case 401: return .unauthorized
        case 402: return .billingRequired
        case 403: return .accessDenied
        case 408, 504: return .timeout
        case 429: return .rateLimited
        default: return .network("HTTP \(status)")
        }
    }

    static func event(_ json: [String: Any]) throws -> (text: String, finished: Bool) {
        if let error = json["error"] as? [String: Any] {
            guard let code = error["code"] as? Int else { throw EngineError.incomplete }
            throw failure(status: code, body: Data())
        }
        if let feedback = json["promptFeedback"] as? [String: Any],
           let reason = feedback["blockReason"] as? String, reason != "BLOCK_REASON_UNSPECIFIED" {
            throw EngineError.contentBlocked
        }
        guard let candidates = json["candidates"] as? [[String: Any]], let candidate = candidates.first else {
            // WHY: Separate usage metadata is allowed, but cannot finish a translation.
            if json["usageMetadata"] != nil, json["candidates"] == nil { return ("", false) }
            throw EngineError.incomplete
        }
        guard candidates.count == 1, (candidate["index"] as? Int ?? 0) == 0 else { throw EngineError.incomplete }
        let reason = candidate["finishReason"] as? String
        switch reason {
        case "SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII", "IMAGE_SAFETY": throw EngineError.contentBlocked
        case nil, "STOP", "FINISH_REASON_UNSPECIFIED": break
        default: throw EngineError.incomplete
        }

        var text = ""
        if let content = candidate["content"] as? [String: Any], let parts = content["parts"] as? [[String: Any]] {
            for part in parts {
                if part["thought"] as? Bool == true { continue }
                guard let piece = part["text"] as? String else { throw EngineError.incomplete }
                text += piece
            }
        } else if candidate["content"] != nil || reason != "STOP" {
            throw EngineError.incomplete
        }
        return (text, reason == "STOP")
    }
}
