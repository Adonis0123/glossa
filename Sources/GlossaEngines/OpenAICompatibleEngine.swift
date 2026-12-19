import Foundation
import GlossaCore

public struct OpenAICompatibleEngine: TranslationEngine {
    public let kind = EngineKind.apiKey
    public let displayName = "API Key"
    private let settings: EngineSettings.APIKeyEngine
    private let secrets: any SecretStoring
    private let session: URLSession
    public init(settings: EngineSettings.APIKeyEngine, secrets: any SecretStoring, session: URLSession = URLSession(configuration: .ephemeral)) {
        self.settings = settings; self.secrets = secrets; self.session = session
    }
    public func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
        translationStream { continuation in
            let url = try HTTP.endpoint(settings.baseURL, path: "chat/completions")
            guard !settings.model.isEmpty else { throw EngineError.notConfigured("Choose a model") }
            let local = ["localhost", "127.0.0.1", "::1"].contains(url.host ?? "")
            let key = local ? "" : (try secrets.secret(for: .apiKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard local || !key.isEmpty else { throw EngineError.notConfigured("Enter an API key") }
            var body: [String: Any] = ["model": settings.model, "stream": true, "temperature": 0.1,
                "messages": [["role": "system", "content": translationInstructions(for: request)], ["role": "user", "content": request.text]]]
            let isProTier = settings.model.lowercased().contains("-pro")
            if url.host == "api.openai.com", !isProTier {
                if settings.model.lowercased().hasPrefix("gpt-6") || settings.model.lowercased().hasPrefix("gpt-5.") {
                    body["reasoning_effort"] = "none"
                } else if settings.model.lowercased().hasPrefix("gpt-5") {
                    body["reasoning_effort"] = "minimal"
                }
            } else if url.host == "generativelanguage.googleapis.com", !isProTier {
                switch ModelCatalog.resolveGeminiThinkingMode(for: settings.model) {
                case .budgetZero: body["reasoning_effort"] = "none"
                case .levelMinimal: body["reasoning_effort"] = "minimal"
                case .levelLow: body["reasoning_effort"] = "low"
                case .omit: break
                }
            }
            // WHY: Current Claude models reject non-default sampling values.
            if url.host == "api.anthropic.com" { body.removeValue(forKey: "temperature") }
            if url.host == "api.deepseek.com" { body["thinking"] = ["type": "disabled"] }
            try await HTTP.stream(HTTP.request(url: url, body: body, token: key), session: session, into: continuation)
        }
    }

    static func fetchAvailableModels(baseURL: String, secrets: any SecretStoring, session: URLSession) async throws -> [String] {
        let url = try HTTP.endpoint(baseURL, path: "models")
        let local = ["localhost", "127.0.0.1", "::1"].contains(url.host ?? "")
        let key = local ? "" : (try secrets.secret(for: .apiKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard local || !key.isEmpty else { throw EngineError.notConfigured("Enter an API key") }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await HTTP.data(for: req, session: session)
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
    public static let presets: [Preset] = [
        .init(name: "OpenAI", baseURL: "https://api.openai.com/v1", model: "gpt-6-luna", note: "Efficient high-volume model"),
        .init(name: "Anthropic", baseURL: "https://api.anthropic.com/v1", model: "claude-haiku-5-5", note: "Use a workspace-scoped API key"),
        .init(name: "Gemini", baseURL: "https://generativelanguage.googleapis.com/v1beta/openai", model: "gemini-3.5-flash-lite", note: "Free-tier data may be used to improve Google products"),
        .init(name: "xAI", baseURL: "https://api.x.ai/v1", model: "grok-build-0.1", note: "Lowest listed text token price; latency is not guaranteed"),
        .init(name: "DeepSeek", baseURL: "https://api.deepseek.com", model: "deepseek-flash", note: "Flash model, thinking disabled"),
        .init(name: "Ollama", baseURL: "http://localhost:11434/v1", model: "qwen3:0.6b", note: "Install this small local model first. Speed depends on your hardware.")
    ]
}
