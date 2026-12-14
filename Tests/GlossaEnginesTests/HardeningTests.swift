import Foundation
import Testing
import GlossaCore
@testable import GlossaEngines

@Suite struct HardeningTests {
    @Test func whitespaceOnlyKeysAreNotReady() async throws {
        let secrets = MemorySecrets()
        try secrets.setSecret("  \n\t", for: .googleCloudKey)
        try secrets.setSecret(" \n", for: .apiKey)
        let provider = EngineProvider(secrets: secrets)
        var settings = EngineSettings()
        settings.apiKey.baseURL = "https://example.test/v1"
        settings.apiKey.model = "test"
        #expect(await provider.status(of: .googleCloud, settings: settings) == .needsSetup("Enter a Google Cloud Translation key"))
        #expect(await provider.status(of: .apiKey, settings: settings) == .needsSetup("Enter an API key"))
    }

    @Test func googleKeyIsTrimmedBeforeSending() async throws {
        let seen = MemorySecrets()
        let session = StubProtocol.session { request in
            try? seen.setSecret(request.value(forHTTPHeaderField: "X-Goog-Api-Key"), for: .apiKey)
            return .init(chunks: [Data(#"{"data":{"translations":[{"translatedText":"ok"}]}}"#.utf8)])
        }
        defer { session.invalidateAndCancel() }
        let secrets = MemorySecrets()
        try secrets.setSecret("real-key\n", for: .googleCloudKey)
        let engine = GoogleCloudEngine(secrets: secrets, session: session)
        for try await _ in engine.translate(TranslationRequest(text: "hi", target: TargetLanguageRule.chinese)) {}
        #expect(try seen.secret(for: .apiKey) == "real-key")
    }

    @Test(arguments: [("zh-Hans", "Chinese"), ("en", "English"), ("ja", "Japanese")])
    func promptNamesTheTargetLanguage(id: String, name: String) {
        let prompt = translatorPrompt(Locale.Language(identifier: id))
        #expect(prompt.contains(name))
        #expect(prompt.contains("(\(id))"))
        #expect(!prompt.contains("into zh."))
    }

    @Test func promptDoesNotAddRegionsTheUserDidNotChoose() {
        let english = translatorPrompt(Locale.Language(identifier: "en"))
        #expect(!english.contains("United States"))
        #expect(!english.contains("en-Latn-US"))
        let chinese = translatorPrompt(Locale.Language(identifier: "zh-Hans"))
        #expect(chinese.contains("zh-Hans"))
        #expect(!chinese.contains("-CN"))
        #expect(translatorPrompt(Locale.Language(identifier: "pt-PT")).contains("pt-PT"))
        let traditional = translatorPrompt(Locale.Language(identifier: "zh-Hant"))
        #expect(traditional.contains("(zh-Hant)"))
        #expect(!traditional.contains("TW"))
        #expect(!traditional.contains("Taiwan"))
        // Regions the user named are kept, even when they are the language's default.
        #expect(translatorPrompt(Locale.Language(identifier: "zh-TW")).contains("(zh-Hant-TW)"))
        #expect(translatorPrompt(Locale.Language(identifier: "zh-Hant-HK")).contains("(zh-Hant-HK)"))
        #expect(translatorPrompt(Locale.Language(identifier: "pt-BR")).contains("(pt-BR)"))
        #expect(translatorPrompt(Locale.Language(identifier: "pt-BR")).contains("Brazil"))
        #expect(translatorPrompt(Locale.Language(identifier: "en-US")).contains("(en-US)"))
        #expect(translatorPrompt(Locale.Language(identifier: "pt")).contains("Portuguese (pt)"))
    }

    @Test func signedInNeedsBothPlanScopes() async throws {
        let secrets = MemorySecrets()
        let tokens = ChatGPTTokens(accessToken: "access", refreshToken: "refresh", idToken: "id",
                                   expiresAt: Date().addingTimeInterval(3600), scopes: ["chatgpt.tokens.use.direct"])
        let vault = ChatGPTVault(registrations: [.init(clientID: "oaiapp_test", subject: "subject", tokens: tokens)], active: 0)
        try secrets.setSecret(String(decoding: JSONEncoder().encode(vault), as: UTF8.self), for: .chatGPTTokens)
        #expect(await ChatGPTAccountService(secrets: secrets).isSignedIn == false)
    }
}

@Suite struct StreamCancellationTests {
    @Test func internalCancellationBecomesAnEngineError() async {
        let stream = translationStream { _ in throw CancellationError() }
        do {
            for try await _ in stream {}
            Issue.record("expected an error")
        } catch {
            #expect(error as? EngineError == .invalidResponse("The request was interrupted. Try again."))
        }
    }
}

@Test func httpErrorsCarryTheProvidersMessage() {
    let body = Data(#"{"error":{"message":"Invalid type for 'input': expected an array.","type":"invalid_request_error"}}"#.utf8)
    #expect(HTTP.errorDescription(status: 400, body: body) == "HTTP 400: Invalid type for 'input': expected an array.")
    #expect(HTTP.errorDescription(status: 500, body: Data("<html>".utf8)) == "HTTP 500")
}
