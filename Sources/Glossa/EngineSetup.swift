import GlossaCore

/// Engine setup actions shared by the settings window, the popover and app launch.
@MainActor
struct EngineSetup {
    let environment: AppEnvironment
    let store: SettingsStore

    @discardableResult
    func refresh() async -> [EngineKind: EngineStatus] {
        let settings = store.settings.engines
        var statuses: [EngineKind: EngineStatus] = [:]
        let cache = store.translations
        for kind in EngineKind.allCases {
            guard !Task.isCancelled else { return [:] }
            statuses[kind] = await environment.engines.status(of: kind, settings: settings)
        }
        guard !Task.isCancelled, cache === store.translations else { return [:] }
        store.noteEngineStatuses(statuses)
        return statuses
    }

    @discardableResult
    func signInChatGPT() async throws -> [EngineKind: EngineStatus] {
        try await environment.chatGPT.signIn()
        store.invalidateTranslations()
        return await refresh()
    }

    @discardableResult
    func signOutChatGPT() async throws -> [EngineKind: EngineStatus] {
        try await environment.chatGPT.signOut()
        store.invalidateTranslations()
        return await refresh()
    }

    /// Passing nil deletes the secret.
    /// Keys are trimmed: a pasted key often carries a trailing newline. Blank means delete.
    @discardableResult
    func saveSecret(_ value: String?, for key: SecretKey) async throws -> [EngineKind: EngineStatus] {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        if key == .geminiKey, let trimmed, !trimmed.isEmpty, !SecretKey.validGeminiKey(trimmed) {
            throw EngineError.notConfigured("Paste just the Gemini API key, without spaces or extra lines.")
        }
        try environment.secrets.setSecret(trimmed?.isEmpty == false ? trimmed : nil, for: key)
        store.invalidateTranslations()
        return await refresh()
    }
}
