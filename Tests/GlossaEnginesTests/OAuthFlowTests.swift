import Foundation
import Security
import Testing
import GlossaCore
@testable import GlossaEngines

private final class OAuthFixture: ChatGPTBrowserAuthorizing, @unchecked Sendable {
    let lock = NSLock()
    let privateKey: SecKey
    let jwks: Data
    var nonce = ""
    var authorizations: [[String: String]] = []
    var revoked = false
    var damageSignature = false
    var holdJWKS = false
    var reachedJWKS = false
    let releaseJWKS = DispatchSemaphore(value: 0)
    var modelRequests = 0
    init() throws {
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String: 2048]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error),
              let publicKey = SecKeyCopyPublicKey(key),
              let data = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            throw EngineError.invalidResponse("Cannot create test signing key")
        }
        privateKey = key
        var offset = 0
        _ = Self.length(data, offset: &offset) // sequence header
        let n = Self.integer(data, offset: &offset)
        let e = Self.integer(data, offset: &offset)
        jwks = try JSONSerialization.data(withJSONObject: ["keys": [["kty": "RSA", "kid": "test", "alg": "RS256", "use": "sig", "n": OAuthCrypto.base64URL(n), "e": OAuthCrypto.base64URL(e)]]])
    }
    private static func length(_ data: Data, offset: inout Int) -> Int {
        offset += 1 // tag
        let byte = data[offset]; offset += 1
        if byte < 128 { return Int(byte) }
        var size = 0
        for _ in 0..<Int(byte & 0x7f) { size = size * 256 + Int(data[offset]); offset += 1 }
        return size
    }
    private static func integer(_ data: Data, offset: inout Int) -> Data {
        let count = length(data, offset: &offset)
        var value = data.subdata(in: offset..<(offset + count)); offset += count
        if value.first == 0 { value.removeFirst() }
        return value
    }
    func authorize(parameters: [String: String]) async throws -> (callback: URL, redirectURI: String) {
        lock.withLock { nonce = parameters["nonce"]!; authorizations.append(parameters) }
        #expect(parameters["code_challenge_method"] == "S256")
        #expect(parameters["code_challenge"]?.count == 43)
        let redirect = "http://127.0.0.1:54321/auth/callback"
        return (URL(string: redirect + "?code=test-code&state=\(parameters["state"]!)&client_id=oaiapp_test")!, redirect)
    }
    func reply(_ request: URLRequest) -> StubProtocol.Reply {
        do {
            switch request.url!.path {
            case "/.well-known/jwks.json":
                let hold = lock.withLock { reachedJWKS = true; return holdJWKS }
                if hold { _ = releaseJWKS.wait(timeout: .now() + 5) }
                return .init(chunks: [jwks])
            case "/v1/models":
                lock.withLock { modelRequests += 1 }
                return .init(chunks: [Data(#"{"data":[{"id":"gpt-6-luna"}]}"#.utf8)])
            case "/.well-known/openid-configuration":
                return .init(chunks: [Data(#"{"revocation_endpoint":"https://auth.openai.com/api/accounts/oauth/revoke"}"#.utf8)])
            case "/api/accounts/oauth/revoke":
                lock.withLock { revoked = true }
                return .init()
            case "/api/accounts/oauth/token":
                let header = OAuthCrypto.base64URL(Data(#"{"alg":"RS256","kid":"test"}"#.utf8))
                let claims: [String: Any] = ["iss": "https://auth.openai.com", "aud": "oaiapp_test", "sub": "test-subject", "nonce": lock.withLock { nonce }, "exp": Date().timeIntervalSince1970 + 3600, "iat": Date().timeIntervalSince1970]
                let payload = OAuthCrypto.base64URL(try JSONSerialization.data(withJSONObject: claims))
                let message = Data("\(header).\(payload)".utf8)
                guard let signed = SecKeyCreateSignature(privateKey, .rsaSignatureMessagePKCS1v15SHA256, message as CFData, nil) as Data? else { return .init(status: 500) }
                var signature = signed
                if damageSignature { signature[0] ^= 1 }
                let token = "\(header).\(payload).\(OAuthCrypto.base64URL(signature))"
                let data = try JSONSerialization.data(withJSONObject: ["access_token": "test-access", "refresh_token": "test-refresh", "id_token": token, "token_type": "Bearer", "expires_in": 3600, "scope": "resource.invoke chatgpt.tokens.use.direct offline_access"])
                return .init(chunks: [data])
            default: return .init(status: 404)
            }
        } catch { Issue.record("OAuth test fixture failed"); return .init(status: 500) }
    }
}

extension EngineIntegrationTests {
    @Test func signInValidatesJWTAndRetainsRegistrationAfterSignOut() async throws {
        let fixture = try OAuthFixture()
        let session = StubProtocol.session { fixture.reply($0) }
        defer { session.invalidateAndCancel() }
        let secrets = MemorySecrets()
        let account = ChatGPTAccountService(secrets: secrets, session: session, browser: fixture)
        try await account.signIn()
        #expect(await account.isSignedIn)
        #expect(try await account.accessToken() == "test-access")
        try await account.signOut()
        #expect(!(await account.isSignedIn))
        #expect(fixture.lock.withLock { fixture.revoked })
        try await account.signIn()
        let attempts = fixture.lock.withLock { fixture.authorizations }
        #expect(attempts.count == 2)
        #expect(attempts[0]["client_id"] == "dynamic_agent_client")
        #expect(attempts[1]["client_id"] == "oaiapp_test")
        #expect(attempts[0]["ext_agent_host_id"] == attempts[1]["ext_agent_host_id"])
        #expect(attempts[1]["agent_name_hint"] == nil)
        #expect(attempts[1]["id_token_hint"] == nil)
    }
    @Test func invalidJWTSignatureNeverStoresTokens() async throws {
        let fixture = try OAuthFixture(); fixture.damageSignature = true
        let session = StubProtocol.session { fixture.reply($0) }
        defer { session.invalidateAndCancel() }
        let secrets = MemorySecrets()
        let account = ChatGPTAccountService(secrets: secrets, session: session, browser: fixture)
        await #expect(throws: EngineError.unauthorized) { try await account.signIn() }
        #expect(!(await account.isSignedIn))
        let saved = try JSONDecoder().decode(ChatGPTVault.self, from: Data(secrets.secret(for: .chatGPTTokens)!.utf8))
        #expect(saved.registrations.isEmpty)
    }
}

@Test(arguments: [false, true]) func interruptedSignInRevokesNewGrant(cancelTask: Bool) async throws {
    let fixture = try OAuthFixture(); fixture.holdJWKS = true
    let session = StubProtocol.session { fixture.reply($0) }
    defer { session.invalidateAndCancel(); fixture.releaseJWKS.signal() }
    let account = ChatGPTAccountService(secrets: MemorySecrets(), session: session, browser: fixture)
    let task = Task { try await account.signIn() }
    for _ in 0..<1000 {
        if fixture.lock.withLock({ fixture.reachedJWKS }) { break }
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(fixture.lock.withLock { fixture.reachedJWKS })
    if cancelTask { task.cancel() } else { try await account.signOut() }
    fixture.releaseJWKS.signal()
    do { try await task.value; Issue.record("Interrupted sign-in succeeded") } catch {}
    #expect(!(await account.isSignedIn))
    #expect(fixture.lock.withLock { fixture.revoked })
}

@Test func signingInRefreshesCachedCatalog() async throws {
    let fixture = try OAuthFixture()
    let session = StubProtocol.session { fixture.reply($0) }
    defer { session.invalidateAndCancel() }
    let account = ChatGPTAccountService(secrets: MemorySecrets(), session: session, browser: fixture)
    try await account.signIn()
    _ = try await account.catalog(token: account.accessToken(), session: session)
    _ = try await account.catalog(token: account.accessToken(), session: session)
    #expect(fixture.lock.withLock { fixture.modelRequests } == 1)
    try await account.signIn()
    _ = try await account.catalog(token: account.accessToken(), session: session)
    #expect(fixture.lock.withLock { fixture.modelRequests } == 2)
}
