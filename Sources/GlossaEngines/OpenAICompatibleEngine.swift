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
                "messages": [["role": "system", "content": translatorPrompt(request.target, source: request.source)], ["role": "user", "content": request.text]]]
            if url.host == "api.openai.com", settings.model.hasPrefix("gpt-6") { body["reasoning_effort"] = "none" }
            // Current Claude models reject non-default sampling values.
            if url.host == "api.anthropic.com" { body.removeValue(forKey: "temperature") }
            if url.host == "api.deepseek.com" { body["thinking"] = ["type": "disabled"] }
            try await HTTP.stream(HTTP.request(url: url, body: body, token: key), session: session, into: continuation)
        }
    }
    public struct Preset: Sendable {
        public let name: String
        public let baseURL: String
        public let model: String
        public let note: String
    }
    /// Official documentation checked 2026-10-22. Local performance depends on hardware.
    public static let presets: [Preset] = [
        .init(name: "OpenAI", baseURL: "https://api.openai.com/v1", model: "gpt-6-luna", note: "Efficient high-volume model"),
        .init(name: "Anthropic", baseURL: "https://api.anthropic.com/v1", model: "claude-haiku-5-5", note: "Use a workspace-scoped API key"),
        .init(name: "Gemini", baseURL: "https://generativelanguage.googleapis.com/v1beta/openai", model: "gemini-3.5-flash-lite", note: "Free-tier data may be used to improve Google products"),
        .init(name: "xAI", baseURL: "https://api.x.ai/v1", model: "grok-build-0.1", note: "Lowest listed text token price; latency is not guaranteed"),
        .init(name: "DeepSeek", baseURL: "https://api.deepseek.com", model: "deepseek-flash", note: "Flash model, thinking disabled"),
        .init(name: "Ollama", baseURL: "http://localhost:11434/v1", model: "qwen3:0.6b", note: "Install this small local model first; speed depends on hardware")
    ]
}
