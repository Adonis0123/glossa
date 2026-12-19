import Foundation
import GlossaCore

public struct OpenAICompatibleEngine: ImageTranslationEngine {
    public let kind = EngineKind.apiKey
    public let displayName = "API Key"
    public var supportsImageInput: Bool {
        ModelCatalog.supportsImageInput(for: .apiKey, model: settings.model, apiKeyBaseURL: settings.baseURL)
    }
    private let settings: EngineSettings.APIKeyEngine
    private let secrets: any SecretStoring
    private let session: URLSession
    public init(settings: EngineSettings.APIKeyEngine, secrets: any SecretStoring, session: URLSession = URLSession(configuration: .ephemeral)) {
        self.settings = settings; self.secrets = secrets; self.session = session
    }
    public func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
        translationStream { continuation in
            let url = try HTTP.endpoint(settings.baseURL, path: "chat/completions")
            let model = settings.model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !model.isEmpty else { throw EngineError.notConfigured("Choose a model") }
            let local = HTTP.isLocalHost(url)
            let key = local ? "" : (try secrets.secret(for: .apiKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard local || !key.isEmpty else { throw EngineError.notConfigured("Enter an API key") }
            var body: [String: Any] = ["model": model, "stream": true, "temperature": 0.1,
                "messages": [["role": "system", "content": translationInstructions(for: request)], ["role": "user", "content": request.text]]]
            Self.applyProviderTuning(host: url.host?.lowercased() ?? "", model: model, body: &body)
            try await HTTP.stream(HTTP.request(url: url, body: body, token: key), session: session, into: continuation)
        }
    }

    public func translateImageParagraphs(
        image: ImagePayload,
        paragraphs: [ImageParagraphInput]
    ) async throws -> [ImageParagraphTranslation] {
        guard !paragraphs.isEmpty else { return [] }
        let url = try HTTP.endpoint(settings.baseURL, path: "chat/completions")
        let model = settings.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { throw EngineError.notConfigured("Choose a model") }
        let local = HTTP.isLocalHost(url)
        let key = local ? "" : (try secrets.secret(for: .apiKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard local || !key.isEmpty else { throw EngineError.notConfigured("Enter an API key") }
        let prompt = try ImageVisionProtocol.userPrompt(
            paragraphs: paragraphs,
            imagePixelWidth: image.pixelWidth,
            imagePixelHeight: image.pixelHeight
        )
        var body: [String: Any] = [
            "model": model,
            "stream": true,
            "temperature": 0.1,
            "messages": [
                ["role": "system", "content": ImageVisionProtocol.systemPrompt()],
                ["role": "user", "content": [
                    ["type": "image_url", "image_url": ["url": image.dataURL]],
                    ["type": "text", "text": prompt],
                ]],
            ],
        ]
        Self.applyProviderTuning(host: url.host?.lowercased() ?? "", model: model, body: &body)
        let raw = try await HTTP.streamText(HTTP.request(url: url, body: body, token: key), session: session)
        return try ImageVisionProtocol.parseResponse(raw, expected: paragraphs)
    }

    private static func applyProviderTuning(host: String, model: String, body: inout [String: Any]) {
        let lowerModel = model.lowercased()
        let isProTier = lowerModel.contains("-pro")
        if host == "api.openai.com", !isProTier {
            if lowerModel.hasPrefix("gpt-6") || lowerModel.hasPrefix("gpt-5.") {
                body["reasoning_effort"] = "none"
            } else if lowerModel.hasPrefix("gpt-5") {
                body["reasoning_effort"] = "minimal"
            }
        } else if host == "generativelanguage.googleapis.com", !isProTier {
            switch ModelCatalog.resolveGeminiThinkingMode(for: model) {
            case .budgetZero: body["reasoning_effort"] = "none"
            case .levelMinimal: body["reasoning_effort"] = "minimal"
            case .levelLow: body["reasoning_effort"] = "low"
            case .omit: break
            }
        }
        // WHY: Current Claude models reject non-default sampling values.
        if host == "api.anthropic.com" { body.removeValue(forKey: "temperature") }
        if host == "api.deepseek.com" { body["thinking"] = ["type": "disabled"] }
    }

    static func fetchAvailableModels(baseURL: String, secrets: any SecretStoring, session: URLSession) async throws -> [String] {
        let url = try HTTP.endpoint(baseURL, path: "models")
        let local = HTTP.isLocalHost(url)
        let key = local ? "" : (try secrets.secret(for: .apiKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard local || !key.isEmpty else { throw EngineError.notConfigured("Enter an API key") }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await HTTP.boundedData(for: req, session: session, maxBytes: 2_097_152)
        try HTTP.validate(response)
        return try parseModelsResponse(data)
    }

    static func parseModelsResponse(_ data: Data) throws -> [String] {
        guard !data.isEmpty else { return [] }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw EngineError.invalidResponse("Could not parse model list.")
        }
        var rawIDs: [String] = []
        if let dataItems = json["data"] as? [[String: Any]] {
            rawIDs = dataItems.compactMap { $0["id"] as? String }
        } else if let modelItems = json["models"] as? [[String: Any]] {
            rawIDs = modelItems.compactMap { ($0["id"] as? String) ?? ($0["name"] as? String) }
        }
        var result: [String] = []
        var seen = Set<String>()
        for raw in rawIDs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let stripped = trimmed.lowercased().hasPrefix("models/") ? String(trimmed.dropFirst("models/".count)) : trimmed
            guard ModelCatalog.isSupportedTextModelId(stripped) else { continue }
            if seen.insert(stripped.lowercased()).inserted { result.append(stripped) }
        }
        return result
    }
    public struct Preset: Sendable {
        public let name: String
        public let baseURL: String
        public let model: String
        public let note: String
    }
    public static let presets: [Preset] = ModelCatalog.apiKeyProviderPresets.map { provider in
        let defaultModel = provider.models.first(where: \.isDefault)?.id ?? provider.models.first?.id ?? ""
        return Preset(name: provider.name, baseURL: provider.baseURL, model: defaultModel, note: provider.note)
    }
}
