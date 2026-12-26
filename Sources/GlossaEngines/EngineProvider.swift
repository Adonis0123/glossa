import Foundation
import GlossaCore

public final class EngineProvider: EngineProviding, @unchecked Sendable {
    private let secrets: any SecretStoring
    private let session: URLSession
    public let chatGPTAccount: ChatGPTAccountService
    public let packManager: SpeechPackManager
    private let localSpeech: SherpaOnnxSpeechEngine
    private let apple = AppleTranslationEngine()
    private let launcher: any ClaudeProcessLaunching
    private let lock = NSLock()
    private var cachedClaude: (path: String, model: String, engine: ClaudeCodeEngine)?
    public init(secrets: any SecretStoring = FileSecretStore(), session: URLSession = URLSession(configuration: .ephemeral),
                launcher: any ClaudeProcessLaunching = ClaudeProcessLauncher()) {
        self.secrets = secrets; self.session = session; self.launcher = launcher
        chatGPTAccount = ChatGPTAccountService(secrets: secrets, session: session)
        let manager = SpeechPackManager(session: session)
        packManager = manager
        localSpeech = SherpaOnnxSpeechEngine(packManager: manager)
    }
    public var speechPackManager: (any SpeechPackManaging)? { packManager }
    public func localSpeechEngine() -> (any SpeechSynthesizing)? { localSpeech }
    public func cloudSpeechEngine(provider: SpeechCloudProvider, settings: EngineSettings) -> (any SpeechSynthesizing)? {
        CloudSpeechEngine(provider: provider, engineSettings: settings, secrets: secrets, session: session)
    }
    public func isCloudSpeechReady(provider: SpeechCloudProvider, settings: EngineSettings) -> Bool {
        CloudSpeechEngine.isProviderReady(provider, settings: settings, secrets: secrets)
    }
    public func engine(_ kind: EngineKind, settings: EngineSettings) -> any TranslationEngine {
        switch kind {
        case .apple: return apple
        case .apiKey: return OpenAICompatibleEngine(settings: settings.apiKey, secrets: secrets, session: session)
        case .chatGPT: return ChatGPTEngine(account: chatGPTAccount, model: settings.chatGPTModel, session: session)
        case .googleCloud: return GoogleCloudEngine(secrets: secrets, session: session)
        case .gemini: return GeminiEngine(secrets: secrets, model: settings.geminiModel, session: session)
        case .claudeCode:
            return lock.withLock {
                let path = settings.claudeCodePath.trimmingCharacters(in: .whitespacesAndNewlines)
                let model = settings.claudeCodeModel.trimmingCharacters(in: .whitespacesAndNewlines)
                if let cachedClaude, cachedClaude.path == path, cachedClaude.model == model { return cachedClaude.engine }
                let engine = ClaudeCodeEngine(settings: settings, launcher: launcher)
                cachedClaude = (path, model, engine)
                return engine
            }
        }
    }
    public func status(of kind: EngineKind, settings: EngineSettings) async -> EngineStatus {
        switch kind {
        case .apple: return await AppleTranslationEngine.status()
        case .chatGPT: return await chatGPTAccount.isSignedIn ? .ready : .needsSetup("Sign in with ChatGPT")
        case .claudeCode:
            guard ModelCatalog.validateClaudeCodeModel(settings.claudeCodeModel) != nil else {
                return .needsSetup("Enter a valid Claude Code model name.")
            }
            if settings.preferred == .claudeCode { _ = engine(.claudeCode, settings: settings) }
            return ClaudeCodeEngine.locateBinary(settings: settings, allowShell: false) == nil
                ? .needsSetup("Install Claude Code and sign in") : .ready
        case .googleCloud: return hasSecret(.googleCloudKey) ? .ready : .needsSetup("Enter a Google Cloud Translation key")
        case .gemini:
            guard GeminiEngine.key(in: secrets) != nil else { return .needsSetup("Add a Gemini API key from Google AI Studio.") }
            return ModelCatalog.normalizeGeminiModelId(settings.geminiModel) == nil ? .needsSetup("Enter a valid Gemini model ID.") : .ready
        case .apiKey:
            let model = settings.apiKey.model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = try? HTTP.endpoint(settings.apiKey.baseURL, path: "chat/completions"), !model.isEmpty else {
                return .needsSetup("Choose an API endpoint and model")
            }
            if HTTP.isLocalHost(url) { return .ready }
            return hasSecret(.apiKey) ? .ready : .needsSetup("Enter an API key")
        }
    }
    public func availableModels(for kind: EngineKind, settings: EngineSettings) async throws -> [String] {
        switch kind {
        case .gemini:
            return try await GeminiEngine.fetchAvailableModels(secrets: secrets, session: session)
        case .chatGPT:
            return try await ChatGPTEngine.fetchAvailableModels(account: chatGPTAccount, session: session)
        case .apiKey:
            return try await OpenAICompatibleEngine.fetchAvailableModels(baseURL: settings.apiKey.baseURL, secrets: secrets, session: session)
        case .apple, .claudeCode, .googleCloud:
            return []
        }
    }
    private func hasSecret(_ key: SecretKey) -> Bool {
        (try? secrets.secret(for: key))?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }
}
