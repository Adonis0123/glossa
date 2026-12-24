import Foundation
import Synchronization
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
func chatGPTVault(access: String = "access", refresh: String = "refresh",
                  expiresAt: Date = Date().addingTimeInterval(3600),
                  scopes: [String] = ["resource.invoke", "chatgpt.tokens.use.direct"],
                  clientID: String = "oaiapp_test") throws -> (MemorySecrets, String) {
    let secrets = MemorySecrets()
    let tokens = ChatGPTTokens(accessToken: access, refreshToken: refresh, idToken: "id", expiresAt: expiresAt, scopes: scopes)
    let encoded = String(decoding: try JSONEncoder().encode(ChatGPTVault(registrations: [.init(clientID: clientID, subject: "subject", tokens: tokens)], active: 0)), as: UTF8.self)
    try secrets.setSecret(encoded, for: .chatGPTTokens)
    return (secrets, encoded)
}
func parseSSE(_ line: String, format: SSEParser.Format = .completions) throws {
    var parser = SSEParser(format: format)
    _ = try parser.append(Data(line.utf8))
}
func collected(_ engine: any TranslationEngine, text: String = "Hello") async throws -> String {
    var result = ""
    for try await piece in engine.translate(.init(text: text, target: TargetLanguageRule.chinese)) { result += piece }
    return result
}
final class FakeLauncher: ClaudeProcessLaunching, @unchecked Sendable {
    let lock = NSLock()
    var children: [FakeProcess] = []
    var launchedArguments: [[String]] = []
    var failFirst = false
    func launch(path: String, arguments: [String]) throws -> any ClaudeProcess {
        lock.withLock {
            #expect(arguments.contains("--no-session-persistence"))
            #expect(arguments.contains("--strict-mcp-config"))
            launchedArguments.append(arguments)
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
        var source = TranslationRequest(text: lookup ? "Glossa" : "/clear\nPay \"{amount}\" at 9:30.",
                                        source: .init(identifier: "en"), target: .init(identifier: "zh-Hant"))
        source.isTermLookup = lookup
        source.context = "Open \"Glossa\" now."
        let request = source
        let instructions = translationInstructions(for: request)
        #expect(lookup || !instructions.contains(request.text))
        #expect(instructions.contains("zh-Hant"))
        #expect(instructions.contains("English"))
        #expect(ChatGPTEngine.instructions(for: request) == instructions)
        source.isWriting = true
        #expect(translationInstructions(for: source).contains("bracketed marker") != lookup)
        #expect(instructions.contains("proper name") == lookup)
        #expect(instructions.hasSuffix(#": "Open \"Glossa\" now.""#) == lookup)
        let session = StubProtocol.session { http in
            #expect(http.url?.path == "/v1/chat/completions")
            #expect(http.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
            let messages = requestBody(http)["messages"] as? [[String: String]]
            #expect(messages == [["role": "system", "content": instructions],
                                 ["role": "user", "content": request.text]])
            let stream = "data: {\"choices\":[{\"delta\":{\"content\":\"译文\"}}]}\n\ndata: [DONE]\n\n"
            return .init(chunks: stream.utf8.map { Data([$0]) })
        }
        defer { session.invalidateAndCancel() }
        var settings = EngineSettings()
        settings.apiKey.baseURL = "https://example.test/v1"
        settings.apiKey.model = "test"
        settings.claudeCodePath = "/usr/bin/true"
        let secrets = MemorySecrets()
        try secrets.setSecret("test-key", for: .apiKey)
        let api = OpenAICompatibleEngine(settings: settings.apiKey, secrets: secrets, session: session)
        var translated = ""
        for try await part in api.translate(request) { translated += part }
        #expect(translated == "译文")
        let launcher = FakeLauncher()
        let claude = ClaudeCodeEngine(settings: settings, launcher: launcher)
        for try await _ in claude.translate(request) {}
        let child = try #require(launcher.lock.withLock { launcher.children.first })
        let message = try #require(child.sent.first { $0 != "/clear" })
        let prefix = "\(instructions)\nTranslate this source text (JSON string): "
        #expect(child.sent.filter { $0 != "/clear" } == [message])
        #expect(!message.hasPrefix("/"))
        try #require(message.hasPrefix(prefix))
        let encoded = Data(message.dropFirst(prefix.count).utf8)
        #expect(try JSONDecoder().decode(String.self, from: encoded) == request.text)
        #expect(child.sent.last == "/clear")
    }

    @Test func anthropicOmitsUnsupportedSamplingParameter() async throws {
        let seen = Mutex<[(String, String?)]>([])
        let session = StubProtocol.session { request in
            if request.httpMethod == "GET" {
                let payload = #"{"data":[{"id":"gpt-6-luna"},{"id":"text-embedding-3-small"},{"id":"whisper-1"},{"id":"tts-1"},{"id":"qwen3:0.6b"}]}"#
                return .init(chunks: [Data(payload.utf8)])
            }
            let body = requestBody(request)
            let host = request.url?.host?.lowercased() ?? ""
            if host == "api.anthropic.com" { #expect(body["temperature"] == nil) }
            let model = body["model"] as? String ?? ""
            let effort = body["reasoning_effort"] as? String
            seen.withLock { $0.append((model, effort)) }
            return .init(chunks: [Data("data: [DONE]\n\n".utf8)])
        }
        defer { session.invalidateAndCancel() }
        let secrets = MemorySecrets(); try secrets.setSecret("test-key", for: .apiKey)
        for (base, model, expectedModel, expectedEffort) in [
            ("https://api.anthropic.com/v1", "claude-haiku-5-5", "claude-haiku-5-5", nil as String?),
            ("https://API.OPENAI.COM/v1", "  gpt-5.4-nano  ", "gpt-5.4-nano", "none"),
            ("https://api.openai.com/v1", "gpt-5", "gpt-5", "minimal"),
            ("https://api.openai.com/v1", "gpt-5-pro", "gpt-5-pro", nil),
            ("https://GENERATIVELANGUAGE.GOOGLEAPIS.COM/v1beta/openai", "gemini-helium", "gemini-helium", "minimal"),
            ("https://generativelanguage.googleapis.com/v1beta/openai", "gemini-4-carbon", "gemini-4-carbon", "low"),
            ("https://generativelanguage.googleapis.com/v1beta/openai", "gemini-2.5-flash-lite", "gemini-2.5-flash-lite", "none"),
        ] {
            var settings = EngineSettings.APIKeyEngine(); settings.baseURL = base; settings.model = model
            _ = try await collected(OpenAICompatibleEngine(settings: settings, secrets: secrets, session: session))
            let last = seen.withLock { $0.last }
            #expect(last?.0 == expectedModel && last?.1 == expectedEffort)
        }
        #expect(try await OpenAICompatibleEngine.fetchAvailableModels(baseURL: "https://api.openai.com/v1", secrets: secrets, session: session) == ["gpt-6-luna", "qwen3:0.6b"])
    }
    @Test func localEndpointDoesNotReceiveCloudKey() async throws {
        let session = StubProtocol.session { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            if request.httpMethod == "GET" { return .init(chunks: [Data(#"{"data":[{"id":"qwen3:0.6b"}]}"#.utf8)]) }
            return .init(chunks: [Data("data: [DONE]\n\n".utf8)])
        }
        defer { session.invalidateAndCancel() }
        let secrets = MemorySecrets(); try secrets.setSecret("cloud-key", for: .apiKey)
        var settings = EngineSettings.APIKeyEngine()
        settings.baseURL = "http://localhost:11434/v1"; settings.model = "test"
        _ = try await collected(OpenAICompatibleEngine(settings: settings, secrets: secrets, session: session))
        #expect(try await OpenAICompatibleEngine.fetchAvailableModels(baseURL: settings.baseURL, secrets: secrets, session: session) == ["qwen3:0.6b"])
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
        let truncated = StubProtocol.session { _ in .init(chunks: [Data("data: {\"choices\":[]}\n\n".utf8)]) }
        defer { truncated.invalidateAndCancel() }
        await #expect(throws: EngineError.incomplete) {
            try await collected(OpenAICompatibleEngine(settings: settings, secrets: MemorySecrets(), session: truncated))
        }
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

    @Test func googleRequestAndResponse() async throws {
        let received = Mutex<URLRequest?>(nil)
        let session = StubProtocol.session { request in
            received.withLock { $0 = request }
            return .init(chunks: [Data(#"{"data":{"translations":[{"translatedText":"A &amp; B"}]}}"#.utf8)])
        }
        defer { session.invalidateAndCancel() }
        let secrets = MemorySecrets()
        try secrets.setSecret("test-key\n", for: .googleCloudKey)
        #expect(try await collected(GoogleCloudEngine(secrets: secrets, session: session), text: "&lt;div&gt;") == "A & B")
        let request = try #require(received.withLock { $0 })
        let body = requestBody(request)
        #expect(request.url?.host == "translation.googleapis.com")
        #expect(request.url?.query == nil)
        #expect(request.value(forHTTPHeaderField: "X-Goog-Api-Key") == "test-key")
        #expect(body["format"] as? String == "html")
        #expect(body["q"] as? String == "&amp;lt;div&amp;gt;")
        #expect(GoogleCloudEngine.decodeEntities("&amp;lt; &#x1F600; &unknown;") == "&lt; 😀 &unknown;")
    }
    @Test func providerSetupAndClaudeCache() async throws {
        let secrets = MemorySecrets()
        try secrets.setSecret("  \n", for: .googleCloudKey)
        try secrets.setSecret(" ", for: .apiKey)
        let provider = EngineProvider(secrets: secrets)
        var settings = EngineSettings(); settings.claudeCodePath = "/not-a-binary"
        #expect(await provider.status(of: .claudeCode, settings: settings) == .needsSetup("Install Claude Code and sign in"))
        #expect(await provider.status(of: .googleCloud, settings: settings) == .needsSetup("Enter a Google Cloud Translation key"))
        settings.apiKey.baseURL = "https://example.test/v1"; settings.apiKey.model = "   "
        #expect(await provider.status(of: .apiKey, settings: settings) == .needsSetup("Choose an API endpoint and model"))
        settings.apiKey.model = "test"
        #expect(await provider.status(of: .apiKey, settings: settings) == .needsSetup("Enter an API key"))
        settings.apiKey.baseURL = "HTTP://LOCALHOST:11434/v1"
        #expect(await provider.status(of: .apiKey, settings: settings) == .ready)
        #expect(ModelCatalog.isValidAPIEndpoint("HTTP://LOCALHOST:11434/v1") && !ModelCatalog.isValidAPIEndpoint("http://example.test/v1"))
        #expect(!ModelCatalog.isValidAPIEndpoint("https://:443/v1") && !ModelCatalog.isValidAPIEndpoint("https://example.test:99999/v1"))
        #expect(ModelCatalog.matchApiProvider(baseURL: "https://API.OPENAI.COM/v1")?.id == "openai")
        #expect(ModelCatalog.matchApiProvider(baseURL: "http://localhost:11434/v1")?.id == "ollama")
        #expect(await provider.status(of: .chatGPT, settings: settings) == .needsSetup("Sign in with ChatGPT"))
        #expect(try ClaudeCodeEngine.validateModelName("  ") == "haiku")
        #expect(try ClaudeCodeEngine.validateModelName("claude-opus-4-6[1m]") == "claude-opus-4-6[1m]")
        for bad in ["--inject", "bad model", "claude[bad]"] {
            #expect(throws: EngineError.notConfigured("Enter a valid Claude Code model name.")) {
                _ = try ClaudeCodeEngine.validateModelName(bad)
            }
        }
        settings.claudeCodePath = "/usr/bin/true"; settings.claudeCodeModel = "--inject"
        #expect(await provider.status(of: .claudeCode, settings: settings) == .needsSetup("Enter a valid Claude Code model name."))
        let badLauncher = FakeLauncher()
        await #expect(throws: EngineError.notConfigured("Enter a valid Claude Code model name.")) {
            _ = try await collected(ClaudeCodeEngine(settings: settings, launcher: badLauncher))
        }
        #expect(badLauncher.launchCount == 0)
        settings.claudeCodeModel = "   "
        let defaultLauncher = FakeLauncher()
        _ = try await collected(ClaudeCodeEngine(settings: settings, launcher: defaultLauncher))
        let args = try #require(defaultLauncher.lock.withLock { defaultLauncher.launchedArguments.first })
        let modelFlag = try #require(args.firstIndex(of: "--model"))
        #expect(args[modelFlag + 1] == "haiku")
        settings.claudeCodePath = "/not-a-binary"; settings.claudeCodeModel = "haiku"
        let a = provider.engine(.claudeCode, settings: settings) as? ClaudeCodeEngine
        let b = provider.engine(.claudeCode, settings: settings) as? ClaudeCodeEngine
        #expect(a === b)
        settings.claudeCodeModel = "another"
        #expect(a !== provider.engine(.claudeCode, settings: settings) as? ClaudeCodeEngine)
    }
    @Test func claudeRecoversSerializesAndReleasesItsProcesses() async throws {
        let launcher = FakeLauncher()
        launcher.failFirst = true
        var settings = EngineSettings(); settings.claudeCodePath = "/usr/bin/true"
        do {
            let engine = ClaudeCodeEngine(settings: settings, launcher: launcher)
            await #expect(throws: EngineError.self) { try await collected(engine) }
            try await withThrowingTaskGroup(of: String.self) { group in
                for _ in 0..<21 { group.addTask { try await collected(engine) } }
                for try await value in group { #expect(value == "你好") }
            }
        }
        #expect(launcher.launchCount == 3)
        for _ in 0..<100 {
            if launcher.stoppedCount == 3 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(launcher.stoppedCount == 3)
    }
    @Test func chatGPTRequestsAccountModelAndStatelessStreamingResponse() async throws {
        let seenEfforts = Mutex<[String: String?]>([:])
        let session = StubProtocol.session { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer access")
            if request.url?.path == "/v1/models" {
                let catalog = #"{"models":[{"slug":"gpt-6-astra","visibility":"list"},{"slug":"gpt-6-luna","visibility":"list"},{"slug":"gpt-5.4-nano","visibility":"list"},{"slug":"gpt-5","visibility":"list"},{"slug":"gpt-5-pro","visibility":"list"},{"slug":"whisper-1","visibility":"list"}]}"#
                return .init(chunks: [Data(catalog.utf8)])
            }
            #expect(request.url?.path == "/v1/responses")
            let body = requestBody(request)
            #expect(body["stream"] as? Bool == true && body["store"] as? Bool == false)
            let model = body["model"] as? String ?? ""
            let effort = (body["reasoning"] as? [String: String])?["effort"]
            seenEfforts.withLock { $0[model] = effort }
            let input = body["input"] as? [[String: String]]
            #expect(input == [["role": "user", "content": "Hello"]])
            return .init(chunks: [Data("data: {\"type\":\"response.output_text.delta\",\"delta\":\"你好\"}\n\ndata: {\"type\":\"response.completed\"}\n\n".utf8)])
        }
        defer { session.invalidateAndCancel() }
        let (secrets, _) = try chatGPTVault()
        let account = ChatGPTAccountService(secrets: secrets, session: session)
        #expect(try await collected(ChatGPTEngine(account: account, session: session)) == "你好")
        for (preferred, expectedModel, expectedEffort) in [("  gpt-5.4-nano  ", "gpt-5.4-nano", "none" as String?), ("gpt-5", "gpt-5", "minimal"), ("gpt-5-pro", "gpt-5-pro", nil)] {
            #expect(try await collected(ChatGPTEngine(account: account, model: preferred, session: session)) == "你好")
            #expect(seenEfforts.withLock { $0[expectedModel] ?? "missing" } == expectedEffort)
        }
        #expect(seenEfforts.withLock { $0["gpt-6-luna"] ?? nil } == "none")
        #expect(try await ChatGPTEngine.fetchAvailableModels(account: account, session: session) == ["gpt-6-astra", "gpt-6-luna", "gpt-5.4-nano", "gpt-5", "gpt-5-pro"])
        await #expect(throws: EngineError.self) { try await collected(ChatGPTEngine(account: account, model: "unavailable", session: session)) }
    }
    @Test func transientRefreshErrorPreservesCredentials() async throws {
        let session = StubProtocol.session { _ in .init(status: 503) }
        defer { session.invalidateAndCancel() }
        let (secrets, encoded) = try chatGPTVault(access: "old", expiresAt: Date().addingTimeInterval(-1))
        let account = ChatGPTAccountService(secrets: secrets, session: session)
        await #expect(throws: EngineError.network("HTTP 503")) { try await account.accessToken() }
        #expect(try secrets.secret(for: .chatGPTTokens) == encoded)
    }
    @Test func unusableRefreshClearsTokensButPreservesRegistration() async throws {
        let session = StubProtocol.session { _ in .init(status: 400, chunks: [Data(#"{"error":"invalid_grant"}"#.utf8)]) }
        defer { session.invalidateAndCancel() }
        let (secrets, _) = try chatGPTVault(access: "old", refresh: "expired", expiresAt: Date().addingTimeInterval(-1))
        let account = ChatGPTAccountService(secrets: secrets, session: session)
        await #expect(throws: EngineError.unauthorized) { try await account.accessToken() }
        #expect(!(await account.isSignedIn))
        let saved = try JSONDecoder().decode(ChatGPTVault.self, from: Data(secrets.secret(for: .chatGPTTokens)!.utf8))
        #expect(saved.registrations[0].tokens == nil && saved.registrations[0].clientID == "oaiapp_test")
    }
    @Test func refreshRotatesAndPersistsTokens() async throws {
        let session = StubProtocol.session { request in
            #expect(request.url?.path == "/api/accounts/oauth/token")
            return .init(chunks: [Data(#"{"access_token":"new","refresh_token":"rotated","token_type":"Bearer","expires_in":3600,"scope":"resource.invoke chatgpt.tokens.use.direct"}"#.utf8)])
        }
        defer { session.invalidateAndCancel() }
        let (secrets, _) = try chatGPTVault(access: "old", expiresAt: Date().addingTimeInterval(30))
        let account = ChatGPTAccountService(secrets: secrets, session: session)
        async let a = account.accessToken()
        async let b = account.accessToken()
        #expect(try await [a, b] == ["new", "new"])
        let saved = try JSONDecoder().decode(ChatGPTVault.self, from: Data(secrets.secret(for: .chatGPTTokens)!.utf8))
        let refreshed = try #require(saved.registrations[0].tokens)
        #expect(refreshed.refreshToken == "rotated" && !ChatGPTTokens.needsRefresh(expiresAt: refreshed.expiresAt, now: Date()))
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
@Test func refusedOrTruncatedAIStreamsCannotPassAsTranslations() throws {
    #expect(throws: EngineError.incomplete) { try parseSSE("data: {\"type\":\"response.incomplete\"}\n\n", format: .responses) }
    #expect(throws: EngineError.contentBlocked) { try parseSSE("data: {\"type\":\"response.refusal.delta\",\"delta\":\"no\"}\n\n", format: .responses) }
    #expect(throws: EngineError.contentBlocked) { try parseSSE("data: {\"choices\":[{\"delta\":{\"refusal\":\"no\"}}]}\n\n") }
    #expect(throws: EngineError.incomplete) { try parseSSE("data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"length\"}]}\n\n") }
    #expect(throws: EngineError.self) { try parseSSE("data: nope\n\n") }
    #expect(throws: EngineError.incomplete) { try ClaudeEvent.parse(#"{"type":"result","is_error":false,"stop_reason":"max_tokens"}"#) }
    #expect(throws: EngineError.contentBlocked) { try ClaudeEvent.parse(#"{"type":"assistant","message":{"stop_reason":"refusal"}}"#) }
    #expect(throws: EngineError.incomplete) { try ClaudeEvent.parse(#"{"type":"assistant","aborted":true}"#) }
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

@Test func insecureRemoteEndpointsAreRejected() {
    for base in ["http://example.test/v1", "https://user:password@example.test/v1", "https://example.test/v1?key=value"] {
        #expect(throws: EngineError.self) { try HTTP.endpoint(base, path: "chat/completions") }
    }
}
