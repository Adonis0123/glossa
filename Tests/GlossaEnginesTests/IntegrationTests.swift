import Foundation
import Testing
import GlossaCore
@testable import GlossaEngines

final class MemorySecrets: SecretStoring, @unchecked Sendable {
    let lock = NSLock()
    var values: [SecretKey: String] = [:]
    func secret(for key: SecretKey) throws -> String? { lock.withLock { values[key] } }
    func setSecret(_ value: String?, for key: SecretKey) throws { lock.withLock { values[key] = value } }
}
final class StubProtocol: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable { var status = 200; var chunks: [Data] = []; var error: URLError? }
    final class State: @unchecked Sendable {
        let lock = NSLock()
        var handlers: [String: @Sendable (URLRequest) -> Reply] = [:]
    }
    static let state = State()
    static func session(_ handler: @escaping @Sendable (URLRequest) -> Reply) -> URLSession {
        let id = UUID().uuidString
        state.lock.withLock { state.handlers[id] = handler }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        config.httpAdditionalHeaders = ["X-Glossa-Test-Session": id]
        return URLSession(configuration: config)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let id = request.value(forHTTPHeaderField: "X-Glossa-Test-Session") ?? ""
        let handler = Self.state.lock.withLock { Self.state.handlers[id] }
        let reply = handler?(request) ?? Reply(status: 500)
        if let error = reply.error { client?.urlProtocol(self, didFailWithError: error); return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!, cacheStoragePolicy: .notAllowed)
        for chunk in reply.chunks { client?.urlProtocol(self, didLoad: chunk) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
func collected(_ engine: any TranslationEngine, text: String = "Hello") async throws -> String {
    var result = ""
    for try await piece in engine.translate(.init(text: text, target: TargetLanguageRule.chinese)) { result += piece }
    return result
}
final class FakeLauncher: ClaudeProcessLaunching, @unchecked Sendable {
    let lock = NSLock()
    var children: [FakeProcess] = []
    var failFirst = false
    func launch(path: String, arguments: [String]) throws -> any ClaudeProcess {
        lock.withLock {
            #expect(arguments.contains("--no-session-persistence"))
            #expect(arguments.contains("--strict-mcp-config"))
            let child = FakeProcess(failing: failFirst && children.isEmpty)
            children.append(child)
            return child
        }
    }
    var launchCount: Int { lock.withLock { children.count } }
    var stoppedCount: Int { lock.withLock { children.filter { $0.isStopped }.count } }
}
final class FakeProcess: ClaudeProcess, @unchecked Sendable {
    let lock = NSLock()
    var lines: [String] = []
    var stopped = false
    var failing: Bool
    var messages: [String] = []
    var sessionID = UUID().uuidString
    var delay: Duration = .milliseconds(1)
    var sent: [String] { lock.withLock { messages } }
    init(failing: Bool) { self.failing = failing }
    var isStopped: Bool { lock.withLock { stopped } }
    func send(_ data: Data) throws {
        try lock.withLock {
            // A second send before result is consumed proves serialization broke.
            guard lines.isEmpty else { throw EngineError.invalidResponse("Overlapping requests") }
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            #expect(json?["type"] as? String == "user")
            let message = (json?["message"] as? [String: Any])?["content"] as? String ?? ""
            messages.append(message)
            if message == "/clear" {
                sessionID = UUID().uuidString
                lines = ["{\"type\":\"result\",\"session_id\":\"\(sessionID)\",\"is_error\":false}"]
                return
            }
            lines = failing ? [#"{"type":"result","is_error":true}"#] : [
                #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"你好"}}}"#,
                #"{"type":"result","is_error":false}"#]
        }
    }
    func nextLine() async throws -> String? {
        try await Task.sleep(for: lock.withLock { delay })
        return lock.withLock { lines.isEmpty ? nil : lines.removeFirst() }
    }
    func terminate() { lock.withLock { stopped = true } }
}

@Suite(.serialized) struct EngineIntegrationTests {
    @Test(arguments: [false, true])
    func customAPIAndClaudeUseTheSameInstructionsAsChatGPTAndGemini(lookup: Bool) async throws {
        var source = TranslationRequest(text: lookup ? "Glossa" : "/clear\nPay {amount} at 9:30.",
                                        source: .init(identifier: "en"), target: .init(identifier: "zh-Hant"))
        source.isTermLookup = lookup
        let request = source
        let instructions = translationInstructions(for: request)
        #expect(!instructions.contains(request.text))
        #expect(instructions.contains("proper name") == lookup)
        let session = StubProtocol.session { http in
            let messages = requestBody(http)["messages"] as? [[String: String]]
            #expect(messages == [["role": "system", "content": instructions],
                                 ["role": "user", "content": request.text]])
            return .init(chunks: [Data("data: {\"choices\":[{\"delta\":{\"content\":\"译文\"}}]}\n\ndata: [DONE]\n\n".utf8)])
        }
        defer { session.invalidateAndCancel() }
        var settings = EngineSettings()
        settings.apiKey.baseURL = "https://example.test/v1"
        settings.apiKey.model = "test"
        settings.claudeCodePath = "/usr/bin/true"
        let secrets = MemorySecrets()
        try secrets.setSecret("test-key", for: .apiKey)
        let api = OpenAICompatibleEngine(settings: settings.apiKey, secrets: secrets, session: session)
        for try await _ in api.translate(request) {}
        let launcher = FakeLauncher()
        let claude = ClaudeCodeEngine(settings: settings, launcher: launcher)
        for try await _ in claude.translate(request) {}
        let child = try #require(launcher.lock.withLock { launcher.children.first })
        let value = String(decoding: try JSONEncoder().encode(request.text), as: UTF8.self)
        #expect(child.sent.filter { $0 != "/clear" } == ["\(instructions)\nTranslate this source text (JSON string): \(value)"])
        #expect(child.sent.last == "/clear")
    }

    @Test func streamsUTF8AcrossChunks() async throws {
        let wire = Data("data: {\"choices\":[{\"delta\":{\"content\":\"你好\"}}]}\n\ndata: [DONE]\n\n".utf8)
        let session = StubProtocol.session { request in
            #expect(request.url?.path == "/v1/chat/completions")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
            return .init(chunks: wire.map { Data([$0]) })
        }
        defer { session.invalidateAndCancel() }
        let secrets = MemorySecrets(); try secrets.setSecret("test-key", for: .apiKey)
        var settings = EngineSettings.APIKeyEngine(); settings.baseURL = "https://example.test/v1"; settings.model = "test"
        #expect(try await collected(OpenAICompatibleEngine(settings: settings, secrets: secrets, session: session)) == "你好")
    }
    @Test func anthropicOmitsUnsupportedSamplingParameter() async throws {
        let session = StubProtocol.session { request in
            let body = requestBody(request)
            #expect(body["temperature"] == nil)
            #expect(body["model"] as? String == "claude-haiku-5-5")
            return .init(chunks: [Data("data: [DONE]\n\n".utf8)])
        }
        defer { session.invalidateAndCancel() }
        let secrets = MemorySecrets(); try secrets.setSecret("test-key", for: .apiKey)
        var settings = EngineSettings.APIKeyEngine()
        settings.baseURL = "https://api.anthropic.com/v1"; settings.model = "claude-haiku-5-5"
        _ = try await collected(OpenAICompatibleEngine(settings: settings, secrets: secrets, session: session))
    }
    @Test func localEndpointDoesNotReceiveCloudKey() async throws {
        let session = StubProtocol.session { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            return .init(chunks: [Data("data: [DONE]\n\n".utf8)])
        }
        defer { session.invalidateAndCancel() }
        let secrets = MemorySecrets(); try secrets.setSecret("cloud-key", for: .apiKey)
        var settings = EngineSettings.APIKeyEngine()
        settings.baseURL = "http://localhost:11434/v1"; settings.model = "test"
        _ = try await collected(OpenAICompatibleEngine(settings: settings, secrets: secrets, session: session))
    }
    @Test func networkAndStatusErrors() async throws {
        var settings = EngineSettings.APIKeyEngine(); settings.baseURL = "http://localhost:11434/v1"; settings.model = "test"
        for (status, expected) in [(401, EngineError.unauthorized), (403, .unauthorized), (429, .rateLimited)] {
            let session = StubProtocol.session { _ in .init(status: status) }
            defer { session.invalidateAndCancel() }
            await #expect(throws: expected) { try await collected(OpenAICompatibleEngine(settings: settings, secrets: MemorySecrets(), session: session)) }
        }
        let session = StubProtocol.session { _ in .init(error: URLError(.notConnectedToInternet)) }
        defer { session.invalidateAndCancel() }
        do { _ = try await collected(OpenAICompatibleEngine(settings: settings, secrets: MemorySecrets(), session: session)); Issue.record("Expected network error") }
        catch let error as EngineError { if case .network = error {} else { Issue.record("Wrong transport error mapping") } }
    }
    @Test func customEndpointErrorsCannotEchoKeysOrSourceInTheTrial() async throws {
        let store = MemorySecrets()
        try store.setSecret("fake-credential", for: .apiKey)
        var settings = EngineSettings.APIKeyEngine()
        settings.baseURL = "https://example.test/v1"
        settings.model = "test"
        let body = Data(#"{"error":{"message":"fake-credential and private example"}}"#.utf8)
        for (status, expected) in [(402, EngineError.billingRequired), (408, .timeout), (504, .timeout),
                                   (503, .network("HTTP 503"))] {
            let session = StubProtocol.session { _ in .init(status: status, chunks: [body]) }
            defer { session.invalidateAndCancel() }
            await #expect(throws: expected) {
                try await collected(OpenAICompatibleEngine(settings: settings, secrets: store, session: session),
                                    text: "private example")
            }
        }
    }

    @Test func truncatedStreamsFail() async throws {
        let session = StubProtocol.session { _ in .init(chunks: [Data("data: {\"choices\":[]}\n\n".utf8)]) }
        defer { session.invalidateAndCancel() }
        var settings = EngineSettings.APIKeyEngine(); settings.baseURL = "http://localhost:11434/v1"; settings.model = "test"
        await #expect(throws: EngineError.self) { try await collected(OpenAICompatibleEngine(settings: settings, secrets: MemorySecrets(), session: session)) }
    }
    @Test func googleRequestAndResponse() async throws {
        let session = StubProtocol.session { request in
            #expect(request.url?.host == "translation.googleapis.com")
            #expect(requestBody(request)["format"] as? String == "html")
            #expect(requestBody(request)["q"] as? String == "&amp;lt;div&amp;gt;")
            #expect(request.url?.query == nil)
            #expect(request.value(forHTTPHeaderField: "X-Goog-Api-Key") == "test-key")
            return .init(chunks: [Data(#"{"data":{"translations":[{"translatedText":"A &amp; B"}]}}"#.utf8)])
        }
        defer { session.invalidateAndCancel() }
        let secrets = MemorySecrets(); try secrets.setSecret("test-key", for: .googleCloudKey)
        #expect(try await collected(GoogleCloudEngine(secrets: secrets, session: session), text: "&lt;div&gt;") == "A & B")
    }
    @Test func providerSetupAndClaudeCache() async throws {
        let provider = EngineProvider(secrets: MemorySecrets())
        var settings = EngineSettings(); settings.claudeCodePath = "/not-a-binary"
        #expect(await provider.status(of: .claudeCode, settings: settings) == .needsSetup("Install Claude Code and sign in"))
        #expect(await provider.status(of: .googleCloud, settings: settings) == .needsSetup("Enter a Google Cloud Translation key"))
        settings.apiKey.baseURL = "https://example.test/v1"; settings.apiKey.model = "test"
        #expect(await provider.status(of: .apiKey, settings: settings) == .needsSetup("Enter an API key"))
        #expect(await provider.status(of: .chatGPT, settings: settings) == .needsSetup("Sign in with ChatGPT"))
        let a = provider.engine(.claudeCode, settings: settings) as? ClaudeCodeEngine
        let b = provider.engine(.claudeCode, settings: settings) as? ClaudeCodeEngine
        #expect(a === b)
        settings.claudeCodeModel = "another"
        #expect(a !== provider.engine(.claudeCode, settings: settings) as? ClaudeCodeEngine)
    }
    @Test func claudeRestartsAtTwentyAndSerializes() async throws {
        let launcher = FakeLauncher()
        var settings = EngineSettings(); settings.claudeCodePath = "/usr/bin/true"
        let engine = ClaudeCodeEngine(settings: settings, launcher: launcher)
        try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<21 { group.addTask { try await collected(engine) } }
            for try await value in group { #expect(value == "你好") }
        }
        #expect(launcher.launchCount == 2)
        #expect(launcher.stoppedCount == 1)
    }
    @Test func claudeRestartsAfterError() async throws {
        let launcher = FakeLauncher(); launcher.failFirst = true
        var settings = EngineSettings(); settings.claudeCodePath = "/usr/bin/true"
        let engine = ClaudeCodeEngine(settings: settings, launcher: launcher)
        await #expect(throws: EngineError.self) { try await collected(engine) }
        #expect(try await collected(engine) == "你好")
        #expect(launcher.launchCount == 2)
        #expect(launcher.stoppedCount == 1)
    }
    @Test func engineReleaseTerminatesWarmProcess() async throws {
        let launcher = FakeLauncher()
        var settings = EngineSettings(); settings.claudeCodePath = "/usr/bin/true"
        var engine: ClaudeCodeEngine? = ClaudeCodeEngine(settings: settings, launcher: launcher)
        _ = try await collected(engine!)
        engine = nil
        for _ in 0..<100 {
            if launcher.stoppedCount == 1 { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(launcher.stoppedCount == 1)
    }
    @Test func chatGPTRequestsAccountModelAndStatelessStreamingResponse() async throws {
        let session = StubProtocol.session { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer access")
            if request.url?.path == "/v1/models" {
                return .init(chunks: [Data(#"{"models":[{"slug":"gpt-6-luna","visibility":"list"}]}"#.utf8)])
            }
            #expect(request.url?.path == "/v1/responses")
            let body = requestBody(request)
            #expect(body["stream"] as? Bool == true)
            #expect(body["store"] as? Bool == false)
            #expect(body["model"] as? String == "gpt-6-luna")
            let input = body["input"] as? [[String: String]]
            #expect(input == [["role": "user", "content": "Hello"]])
            return .init(chunks: [Data("data: {\"type\":\"response.output_text.delta\",\"delta\":\"你好\"}\n\ndata: {\"type\":\"response.completed\"}\n\n".utf8)])
        }
        defer { session.invalidateAndCancel() }
        let secrets = MemorySecrets()
        let tokens = ChatGPTTokens(accessToken: "access", refreshToken: "refresh", idToken: "id", expiresAt: Date().addingTimeInterval(3600), scopes: ["resource.invoke", "chatgpt.tokens.use.direct"])
        let vault = ChatGPTVault(registrations: [.init(clientID: "oaiapp_test", subject: "subject", tokens: tokens)], active: 0)
        try secrets.setSecret(String(decoding: JSONEncoder().encode(vault), as: UTF8.self), for: .chatGPTTokens)
        let account = ChatGPTAccountService(secrets: secrets, session: session)
        #expect(try await collected(ChatGPTEngine(account: account, session: session)) == "你好")
    }
    @Test func transientRefreshErrorPreservesCredentials() async throws {
        let session = StubProtocol.session { _ in .init(status: 503) }
        defer { session.invalidateAndCancel() }
        let secrets = MemorySecrets()
        let tokens = ChatGPTTokens(accessToken: "old", refreshToken: "refresh", idToken: "id", expiresAt: Date().addingTimeInterval(-1), scopes: ["resource.invoke", "chatgpt.tokens.use.direct"])
        let vault = ChatGPTVault(registrations: [.init(clientID: "oaiapp_test", subject: "subject", tokens: tokens)], active: 0)
        let encoded = String(decoding: try JSONEncoder().encode(vault), as: UTF8.self)
        try secrets.setSecret(encoded, for: .chatGPTTokens)
        let account = ChatGPTAccountService(secrets: secrets, session: session)
        await #expect(throws: EngineError.network("HTTP 503")) { try await account.accessToken() }
        #expect(try secrets.secret(for: .chatGPTTokens) == encoded)
    }
    @Test func unusableRefreshClearsTokensButPreservesRegistration() async throws {
        let session = StubProtocol.session { _ in
            .init(status: 400, chunks: [Data(#"{"error":"invalid_grant"}"#.utf8)])
        }
        defer { session.invalidateAndCancel() }
        let secrets = MemorySecrets()
        let tokens = ChatGPTTokens(accessToken: "old", refreshToken: "expired", idToken: "id", expiresAt: Date().addingTimeInterval(-1), scopes: ["resource.invoke", "chatgpt.tokens.use.direct"])
        let vault = ChatGPTVault(registrations: [.init(clientID: "oaiapp_test", subject: "subject", tokens: tokens)], active: 0)
        try secrets.setSecret(String(decoding: JSONEncoder().encode(vault), as: UTF8.self), for: .chatGPTTokens)
        let account = ChatGPTAccountService(secrets: secrets, session: session)
        await #expect(throws: EngineError.unauthorized) { try await account.accessToken() }
        #expect(!(await account.isSignedIn))
        let saved = try JSONDecoder().decode(ChatGPTVault.self, from: Data(secrets.secret(for: .chatGPTTokens)!.utf8))
        #expect(saved.registrations[0].tokens == nil)
        #expect(saved.registrations[0].clientID == "oaiapp_test")
    }
    @Test func refreshRotatesAndPersistsTokens() async throws {
        let session = StubProtocol.session { request in
            #expect(request.url?.path == "/api/accounts/oauth/token")
            return .init(chunks: [Data(#"{"access_token":"new","refresh_token":"rotated","token_type":"Bearer","expires_in":3600,"scope":"resource.invoke chatgpt.tokens.use.direct"}"#.utf8)])
        }
        defer { session.invalidateAndCancel() }
        let secrets = MemorySecrets()
        let tokens = ChatGPTTokens(accessToken: "old", refreshToken: "refresh", idToken: "id", expiresAt: Date().addingTimeInterval(-1), scopes: ["resource.invoke", "chatgpt.tokens.use.direct"])
        let vault = ChatGPTVault(registrations: [.init(clientID: "oaiapp_test", subject: "subject", tokens: tokens)], active: 0)
        try secrets.setSecret(String(decoding: JSONEncoder().encode(vault), as: UTF8.self), for: .chatGPTTokens)
        let account = ChatGPTAccountService(secrets: secrets, session: session)
        async let a = account.accessToken()
        async let b = account.accessToken()
        #expect(try await a == "new")
        #expect(try await b == "new")
        let saved = try JSONDecoder().decode(ChatGPTVault.self, from: Data(secrets.secret(for: .chatGPTTokens)!.utf8))
        #expect(saved.registrations[0].tokens?.refreshToken == "rotated")
    }
}

@Test func oauthRejectsStateAndClientSwaps() throws {
    let callback = URL(string: "http://127.0.0.1:123/auth/callback?code=c&state=s&client_id=oaiapp_test")!
    #expect(try ChatGPTAccountService.validateCallback(callback, state: "s", existingClientID: nil).clientID == "oaiapp_test")
    #expect(throws: EngineError.unauthorized) { try ChatGPTAccountService.validateCallback(callback, state: "wrong", existingClientID: nil) }
    #expect(throws: EngineError.unauthorized) { try ChatGPTAccountService.validateCallback(callback, state: "s", existingClientID: "another") }
}
@Test func pkceRFCVector() throws {
    #expect(try OAuthCrypto.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
}
@Test func oidcClaimsAreValidated() throws {
    let claims: [String: Any] = ["iss": "https://auth.openai.com", "aud": "client", "sub": "subject", "exp": 2000.0, "iat": 900.0, "nonce": "nonce"]
    let now = Date(timeIntervalSince1970: 1000)
    #expect(try OAuthCrypto.validateClaims(claims, clientID: "client", nonce: "nonce", now: now) == "subject")
    for key in ["iss", "aud", "sub", "exp", "iat", "nonce"] {
        var broken = claims; broken.removeValue(forKey: key)
        #expect(throws: EngineError.unauthorized) { try OAuthCrypto.validateClaims(broken, clientID: "client", nonce: "nonce", now: now) }
    }
}
@Test func responsesRequireCompleted() throws {
    var parser = SSEParser(format: .responses)
    #expect(try parser.append(Data("data: {\"type\":\"response.output_text.delta\",\"delta\":\"你好\"}\n\n".utf8)) == ["你好"])
    #expect(!parser.completed)
    _ = try parser.append(Data("data: {\"type\":\"response.completed\"}\n\n".utf8))
    #expect(parser.completed)
    for event in ["response.failed", "response.incomplete", "error"] {
        var failed = SSEParser(format: .responses)
        #expect(throws: EngineError.self) { try failed.append(Data("data: {\"type\":\"\(event)\"}\n\n".utf8)) }
    }
}

@Test func refusedOrTruncatedAIStreamsCannotPassAsTranslations() throws {
    var responses = SSEParser(format: .responses)
    #expect(throws: EngineError.incomplete) {
        try responses.append(Data("data: {\"type\":\"response.incomplete\"}\n\n".utf8))
    }
    var refusal = SSEParser(format: .responses)
    #expect(throws: EngineError.contentBlocked) {
        try refusal.append(Data("data: {\"type\":\"response.refusal.delta\",\"delta\":\"no\"}\n\n".utf8))
    }
    var compatible = SSEParser()
    #expect(throws: EngineError.contentBlocked) {
        try compatible.append(Data("data: {\"choices\":[{\"delta\":{\"refusal\":\"no\"}}]}\n\n".utf8))
    }
    #expect(throws: EngineError.incomplete) {
        try ClaudeEvent.parse(#"{"type":"result","is_error":false,"stop_reason":"max_tokens"}"#)
    }
    #expect(throws: EngineError.contentBlocked) {
        try ClaudeEvent.parse(#"{"type":"assistant","message":{"stop_reason":"refusal"}}"#)
    }
    #expect(throws: EngineError.incomplete) {
        try ClaudeEvent.parse(#"{"type":"assistant","aborted":true}"#)
    }
}
@Test func planModelSelection() throws {
    let data = Data(#"{"models":[{"slug":"gpt-6-astra","visibility":"list"},{"slug":"gpt-6-luna","visibility":"list"}]}"#.utf8)
    #expect(try ChatGPTEngine.selectModel(data, preferred: "") == "gpt-6-luna")
    #expect(throws: EngineError.self) { try ChatGPTEngine.selectModel(data, preferred: "unavailable") }
}

func requestBody(_ request: URLRequest) -> [String: Any] {
    var data = request.httpBody ?? Data()
    if data.isEmpty, let stream = request.httpBodyStream {
        stream.open(); defer { stream.close() }
        var bytes = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&bytes, maxLength: bytes.count)
            guard count > 0 else { break }
            data.append(contentsOf: bytes.prefix(count))
        }
    }
    return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
}

@Test func emptyDeltasAndCommentsDoNotProduceText() throws {
    var parser = SSEParser()
    #expect(try parser.append(Data(": ping\n\nevent: message\ndata: {\"choices\":[{\"delta\":{}}]}\n\ndata: {\"choices\":[]}\n\n".utf8)).isEmpty)
    #expect(!parser.completed)
}
@Test func googleRejectsMalformedAndDoesNotDoubleDecode() throws {
    #expect(throws: EngineError.self) { try GoogleCloudEngine.parse(Data("{}".utf8)) }
    #expect(GoogleCloudEngine.decodeEntities("&amp;lt; &unknown; &#x110000;") == "&lt; &unknown; &#x110000;")
}
@Test func insecureRemoteEndpointsAreRejected() {
    for base in ["http://example.test/v1", "https://user:password@example.test/v1", "https://example.test/v1?key=value"] {
        #expect(throws: EngineError.self) { try HTTP.endpoint(base, path: "chat/completions") }
    }
}

@Test func planFallbackPrefersEfficientKnownModel() throws {
    let data = Data(#"{"models":[{"slug":"gpt-6-astra","visibility":"list"},{"slug":"gpt-6.1-sol","visibility":"list"}]}"#.utf8)
    #expect(try ChatGPTEngine.selectModel(data, preferred: "") == "gpt-6.1-sol")
}
