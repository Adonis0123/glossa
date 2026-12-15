import Foundation

public enum AppIdentity {
    /// Bundle identifier, also the service name of secrets older builds kept in the Keychain.
    public static let bundleID = "io.github.adonis0123.glossa"
}

/// Secrets the user enters or obtains by signing in. Stored only through `SecretStoring`, never in `Settings`.
public enum SecretKey: String, Sendable, CaseIterable {
    /// Key for the OpenAI-compatible API key engine.
    case apiKey
    /// Key for Google Cloud Translation.
    case googleCloudKey
    /// Explicitly configured for the Gemini Developer API. Never reuse a custom endpoint's key.
    case geminiKey
    /// OAuth tokens from Sign in with ChatGPT, JSON-encoded.
    case chatGPTTokens

    /// A pasted key can have a trailing newline, but must fit in a single HTTP header.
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

/// Whether an engine can translate right now, and if not, what the user should do.
public enum EngineStatus: Sendable, Equatable {
    case ready
    /// Shown to the user as-is, e.g. "Sign in with ChatGPT" or "Download the English and Chinese language packs".
    case needsSetup(String)
}

/// Builds engines from settings and secrets. Implemented in GlossaEngines, used by the app.
public protocol EngineProviding: Sendable {
    func engine(_ kind: EngineKind, settings: EngineSettings) -> any TranslationEngine
    func status(of kind: EngineKind, settings: EngineSettings) async -> EngineStatus
}

/// Sign in with ChatGPT. Implemented in GlossaEngines, driven from the settings UI.
public protocol ChatGPTAccount: Sendable {
    var isSignedIn: Bool { get async }
    /// Runs the official OAuth flow in the user's browser and stores the tokens through `SecretStoring`.
    func signIn() async throws
    func signOut() async throws
}
