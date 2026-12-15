import Foundation
import Testing
import GlossaCore
@testable import GlossaEngines

@Suite struct HardeningTests {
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
            #expect(error as? EngineError == .invalidResponse("Request was interrupted. Try again."))
        }
    }
}
