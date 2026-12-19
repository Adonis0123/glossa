import Foundation
import Testing
import GlossaCore
@testable import GlossaEngines

@Suite struct HardeningTests {
    @Test func signedInNeedsBothPlanScopes() async throws {
        let (secrets, _) = try chatGPTVault(scopes: ["chatgpt.tokens.use.direct"])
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
