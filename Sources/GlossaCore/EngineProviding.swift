import Foundation

public enum AppIdentity {
    /// Bundle identifier, also the service name of secrets older builds kept in the Keychain.
    public static let bundleID = "io.github.adonis0123.glossa"
}

// WHY: Keep all secret values out of Settings.
public enum SecretKey: String, Sendable, CaseIterable {
    /// Key for the OpenAI-compatible API key engine.
    case apiKey
    case googleCloudKey
    /// Explicitly configured for the Gemini Developer API. Never reuse a custom endpoint's key.
    case geminiKey
    /// OAuth tokens from Sign in with ChatGPT, JSON-encoded.
    case chatGPTTokens

    // WHY: A pasted key can have a trailing newline, but must fit in a single HTTP header.
    package static func validGeminiKey(_ input: String) -> Bool {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        return !key.isEmpty && key.utf8.count <= 512 && key.utf8.allSatisfy { (33...126).contains($0) }
    }
}

public protocol SecretStoring: Sendable {
    func secret(for key: SecretKey) throws -> String?
    /// Passing nil deletes the secret.
    func setSecret(_ value: String?, for key: SecretKey) throws
}

public enum EngineStatus: Sendable, Equatable {
    case ready
    /// The user sees this message verbatim.
    case needsSetup(String)
}

public protocol EngineProviding: Sendable {
    func engine(_ kind: EngineKind, settings: EngineSettings) -> any TranslationEngine
    func status(of kind: EngineKind, settings: EngineSettings) async -> EngineStatus
    func availableModels(for kind: EngineKind, settings: EngineSettings) async throws -> [String]
    var speechPackManager: (any SpeechPackManaging)? { get }
    func localSpeechEngine() -> (any SpeechSynthesizing)?
    func cloudSpeechEngine(provider: SpeechCloudProvider, settings: EngineSettings) -> (any SpeechSynthesizing)?
    func isCloudSpeechReady(provider: SpeechCloudProvider, settings: EngineSettings) -> Bool
}

public extension EngineProviding {
    func availableModels(for kind: EngineKind, settings: EngineSettings) async throws -> [String] { [] }
    var speechPackManager: (any SpeechPackManaging)? { nil }
    func localSpeechEngine() -> (any SpeechSynthesizing)? { nil }
    func cloudSpeechEngine(provider: SpeechCloudProvider, settings: EngineSettings) -> (any SpeechSynthesizing)? { nil }
    func isCloudSpeechReady(provider: SpeechCloudProvider, settings: EngineSettings) -> Bool { false }
}

public protocol ChatGPTAccount: Sendable {
    var isSignedIn: Bool { get async }
    /// Runs the official OAuth flow in the user's browser and stores the tokens through `SecretStoring`.
    func signIn() async throws
    func signOut() async throws
}
