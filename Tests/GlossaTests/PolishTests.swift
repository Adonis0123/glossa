import Foundation
import GlossaCore
import Testing
@testable import Glossa

// MARK: - Onboarding AI Engine row uses the engine statuses

@Test func onboardingListsReadyAIEnginesOnly() {
    let statuses: [EngineKind: EngineStatus] = [
        .apple: .ready,
        .googleCloud: .ready,
        .claudeCode: .ready,
        .chatGPT: .needsSetup("Sign in with ChatGPT"),
    ]
    #expect(AIEngineReadiness.ready(in: statuses) == [.claudeCode])
    #expect(AIEngineReadiness.ready(in: [.apple: .ready]).isEmpty)
    #expect(AIEngineReadiness.ready(in: [:]).isEmpty)
}

@Test func onboardingNamesTheReadyAIEngines() {
    #expect(AIEngineReadiness.title([.claudeCode]) == "Claude Code is configured")
    #expect(AIEngineReadiness.title([.chatGPT, .claudeCode]) == "ChatGPT and Claude Code are configured")
    #expect(AIEngineReadiness.title([.chatGPT, .apiKey, .claudeCode]) == "ChatGPT, API Key and Claude Code are configured")
}

@MainActor
@Test func onboardingSeesClaudeCodeReadyLikeSettingsDoes() async throws {
    // Same path as Settings > Engines: EngineSetup.refresh over the engine provider.
    let suite = "glossa-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let setup = EngineSetup(environment: AppEnvironment.stubbed(), store: SettingsStore(defaults: defaults))
    // The stub provider reports Apple Translation and Claude Code as ready.
    #expect(AIEngineReadiness.ready(in: await setup.refresh()) == [.claudeCode])
}

// MARK: - Gemini free-tier note

@Test func geminiNoteShowsOnlyForGooglesGeminiEndpoint() {
    #expect(GeminiNotice.applies(toBaseURL: "https://generativelanguage.googleapis.com/v1beta/openai/"))
    #expect(GeminiNotice.applies(toBaseURL: "generativelanguage.googleapis.com/v1beta/openai"))
    #expect(GeminiNotice.applies(toBaseURL: "  HTTPS://GenerativeLanguage.GoogleAPIs.com/v1beta  "))
    #expect(!GeminiNotice.applies(toBaseURL: ""))
    #expect(!GeminiNotice.applies(toBaseURL: "https://api.openai.com/v1"))
    #expect(!GeminiNotice.applies(toBaseURL: "http://localhost:11434/v1"))
    #expect(!GeminiNotice.applies(toBaseURL: "https://generativelanguage.googleapis.com.evil.example/v1"))
    #expect(!GeminiNotice.applies(toBaseURL: "https://example.com/generativelanguage.googleapis.com"))
}
