import Foundation
import Testing
import GlossaCore
@testable import GlossaEngines

@Test func refreshWithoutRotationKeepsOldToken() async throws {
    let session = StubProtocol.session { _ in .init(chunks: [Data(#"{"access_token":"new","token_type":"Bearer","expires_in":3600}"#.utf8)]) }
    defer { session.invalidateAndCancel() }
    let old = ChatGPTTokens(accessToken: "old", refreshToken: "keep", idToken: "id", expiresAt: .distantPast, scopes: ["resource.invoke", "chatgpt.tokens.use.direct"])
    let result = try await ChatGPTAccountService.tokenRequest(["grant_type": "refresh_token"], session: session, previous: old)
    #expect(result.refreshToken == "keep")
    await #expect(throws: EngineError.self) { try await ChatGPTAccountService.tokenRequest(["grant_type": "authorization_code"], session: session) }
}

@Test func claudePrewarmsClearsAndSurvivesCancellation() async throws {
    let launcher = FakeLauncher()
    var settings = EngineSettings(); settings.claudeCodePath = "/usr/bin/true"
    let engine = ClaudeCodeEngine(settings: settings, launcher: launcher)
    for _ in 0..<200 {
        if launcher.launchCount == 1 { break }
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(launcher.launchCount == 1)
    guard let child = launcher.lock.withLock({ launcher.children.first }) else { return }
    child.lock.withLock { child.delay = .milliseconds(30) }
    let task = Task { try await collected(engine) }
    for _ in 0..<200 {
        if child.sent.contains(where: { $0.contains("Hello") }) { break }
        try await Task.sleep(for: .milliseconds(2))
    }
    task.cancel()
    _ = try? await task.value
    #expect(try await collected(engine, text: "Next") == "你好")
    #expect(!child.isStopped)
    #expect(launcher.launchCount == 1)
    let messages = child.sent
    let first = try #require(messages.firstIndex(where: { $0.contains("Hello") }))
    let second = try #require(messages.firstIndex(where: { $0.contains("Next") }))
    #expect(messages[(first + 1)..<second].contains("/clear"))
}

@Test func independentStubSessionsDoNotCrossTalk() async throws {
    let a = StubProtocol.session { _ in .init(chunks: [Data("one".utf8)]) }
    let b = StubProtocol.session { _ in .init(chunks: [Data("two".utf8)]) }
    defer { a.invalidateAndCancel(); b.invalidateAndCancel() }
    let url = URL(string: "https://example.test")!
    #expect(String(decoding: try await a.data(from: url).0, as: UTF8.self) == "one")
    #expect(String(decoding: try await b.data(from: url).0, as: UTF8.self) == "two")
}

@Test func htmlEntitiesRoundTripOnce() throws {
    let data = Data(#"{"data":{"translations":[{"translatedText":"Use &amp;lt;div&amp;gt; and &amp;amp;"}]}}"#.utf8)
    #expect(try GoogleCloudEngine.parse(data) == "Use &lt;div&gt; and &amp;")
    #expect(GoogleCloudEngine.escapeHTML("Use &lt;div&gt; and &") == "Use &amp;lt;div&amp;gt; and &amp;")
}

@Test func appleUnsupportedIsNotMissingPack() throws {
    #expect(throws: EngineError.unsupportedLanguage("Apple Translation does not support xx to en")) {
        try AppleTranslationEngine.validateAvailability(.unsupported, source: "xx", target: "en")
    }
    #expect(throws: EngineError.languagePackMissing(source: "en", target: "zh")) {
        try AppleTranslationEngine.validateAvailability(.supported, source: "en", target: "zh")
    }
    try AppleTranslationEngine.validateAvailability(.installed, source: "en", target: "zh")
}

@Test func appleSameLanguageReturnsSource() async throws {
    let engine = AppleTranslationEngine()
    var result = ""
    for try await piece in engine.translate(.init(text: "Hello", source: TargetLanguageRule.english, target: TargetLanguageRule.english)) { result += piece }
    #expect(result == "Hello")
}

@Test func binaryLookupHasDeadline() {
    let start = Date()
    #expect(ClaudeCodeEngine.shellLookup(executable: "/bin/sleep", arguments: ["10"], timeout: 0.05) == nil)
    #expect(Date().timeIntervalSince(start) < 0.5)
    #expect(ClaudeCodeEngine.shellLookup(executable: "/usr/bin/printf", arguments: ["/usr/bin/true"], timeout: 1) == "/usr/bin/true")
}

@Test func guiPathAndSafeStderr() {
    let path = FoundationClaudeProcess.launchPath(binary: "/custom/bin/claude", inherited: "/usr/bin:/bin")
    #expect(path.hasPrefix("/custom/bin:"))
    #expect(path.contains("/opt/homebrew/bin"))
    #expect(path.contains("/usr/local/bin"))
    let diagnostic = FoundationClaudeProcess.safeDiagnostic(Data("env: node: No such file or directory\nsecret-source".utf8))
    #expect(diagnostic == "Claude Code couldn't find Node.js. Install Node.js or choose the native Claude Code binary.")
    #expect(!diagnostic.contains("secret-source"))
    #expect(!FoundationClaudeProcess.safeDiagnostic(Data("secret-source".utf8)).contains("secret-source"))
}

@Test func terminationDoesNotWaitForExit() async throws {
    let child = try FoundationClaudeProcess(path: "/bin/sh", arguments: ["-c", "trap '' TERM; exec /bin/sleep 10"])
    try await Task.sleep(for: .milliseconds(30))
    let start = Date()
    child.terminate()
    #expect(Date().timeIntervalSince(start) < 0.2)
    for _ in 0..<1000 {
        if !child.process.isRunning { break }
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(!child.process.isRunning)
}

@Test func publicModelCatalogShape() throws {
    #expect(try ChatGPTEngine.selectModel(Data(#"{"data":[{"id":"gpt-6-luna"}]}"#.utf8), preferred: "") == "gpt-6-luna")
}

private final class RequestCounts: @unchecked Sendable {
    let lock = NSLock()
    var models = 0
    var fail = false
    var throttled = false
    func reply(_ request: URLRequest) -> StubProtocol.Reply {
        lock.withLock {
            if request.url?.path == "/v1/models" {
                models += 1
                return .init(chunks: [Data(#"{"data":[{"id":"gpt-6-luna"}]}"#.utf8)])
            }
            if throttled { throttled = false; return .init(status: 429) }
            if fail { fail = false; return .init(status: 404) }
            return .init(chunks: [Data("data: {\"type\":\"response.completed\"}\n\n".utf8)])
        }
    }
}
@Test func catalogCachedAcrossEnginesAndInvalidatedOnFailure() async throws {
    let counts = RequestCounts()
    let session = StubProtocol.session { counts.reply($0) }
    defer { session.invalidateAndCancel() }
    let secrets = MemorySecrets()
    let tokens = ChatGPTTokens(accessToken: "access", refreshToken: "refresh", idToken: "id", expiresAt: .distantFuture, scopes: ["resource.invoke", "chatgpt.tokens.use.direct"])
    let vault = ChatGPTVault(registrations: [.init(clientID: "client", subject: "subject", tokens: tokens)], active: 0)
    try secrets.setSecret(String(decoding: JSONEncoder().encode(vault), as: UTF8.self), for: .chatGPTTokens)
    let account = ChatGPTAccountService(secrets: secrets)
    for _ in 0..<3 { _ = try await collected(ChatGPTEngine(account: account, session: session)) }
    #expect(counts.lock.withLock { counts.models } == 1)
    counts.lock.withLock { counts.throttled = true }
    await #expect(throws: EngineError.rateLimited) { try await collected(ChatGPTEngine(account: account, session: session)) }
    _ = try await collected(ChatGPTEngine(account: account, session: session))
    #expect(counts.lock.withLock { counts.models } == 1)
    counts.lock.withLock { counts.fail = true }
    await #expect(throws: EngineError.self) { try await collected(ChatGPTEngine(account: account, session: session)) }
    _ = try await collected(ChatGPTEngine(account: account, session: session))
    #expect(counts.lock.withLock { counts.models } == 2)
}

@Test func cancellingQueuedClaudeDoesNotStopActiveProcess() async throws {
    let launcher = FakeLauncher()
    var settings = EngineSettings(); settings.claudeCodePath = "/usr/bin/true"
    let engine = ClaudeCodeEngine(settings: settings, launcher: launcher)
    _ = try await collected(engine)
    let child = try #require(launcher.lock.withLock { launcher.children.first })
    child.lock.withLock { child.delay = .milliseconds(20) }
    let active = Task { try await collected(engine, text: "active") }
    for _ in 0..<200 {
        if child.sent.contains(where: { $0.contains("active") }) { break }
        try await Task.sleep(for: .milliseconds(2))
    }
    let queued = Task { try await collected(engine, text: "cancel-me") }
    try await Task.sleep(for: .milliseconds(2))
    queued.cancel()
    _ = try? await queued.value
    _ = try await active.value
    #expect(!child.sent.contains(where: { $0.contains("cancel-me") }))
    #expect(!child.isStopped)
    #expect(try await collected(engine) == "你好")
}

@Test func selectedClaudePrewarmsDuringStatusRefresh() async throws {
    let launcher = FakeLauncher()
    let provider = EngineProvider(secrets: MemorySecrets(), launcher: launcher)
    var settings = EngineSettings(); settings.claudeCodePath = "/usr/bin/true"
    _ = await provider.status(of: .claudeCode, settings: settings)
    #expect(launcher.launchCount == 0)
    settings.preferred = .claudeCode
    _ = await provider.status(of: .claudeCode, settings: settings)
    for _ in 0..<200 {
        if launcher.launchCount == 1 { break }
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(launcher.launchCount == 1)
    _ = await provider.status(of: .claudeCode, settings: settings)
    #expect(launcher.launchCount == 1)
}

@Test func exitedProcessSurfacesSanitizedStderr() async throws {
    let child = try FoundationClaudeProcess(path: "/bin/sh", arguments: ["-c", "echo 'env: node: No such file or directory' >&2"])
    defer { child.terminate() }
    do { _ = try await child.nextLine(); Issue.record("Expected process failure") }
    catch let error as EngineError {
        guard case .network(let message) = error else { Issue.record("Wrong process error"); return }
        #expect(message == "Claude Code couldn't find Node.js. Install Node.js or choose the native Claude Code binary.")
    }
}

@Test func claudeSourceCannotBecomeASlashCommand() async throws {
    let launcher = FakeLauncher()
    var settings = EngineSettings(); settings.claudeCodePath = "/usr/bin/true"
    let engine = ClaudeCodeEngine(settings: settings, launcher: launcher)
    let source = "/clear\nTranslation quality depends on context. \"Quoted\""
    _ = try await collected(engine, text: source)
    let child = try #require(launcher.lock.withLock { launcher.children.first })
    let message = try #require(child.sent.first { $0 != "/clear" })
    let marker = "Translate this source text (JSON string): "
    let range = try #require(message.range(of: marker))
    let encoded = Data(message[range.upperBound...].utf8)
    #expect(try JSONDecoder().decode(String.self, from: encoded) == source)
    #expect(!message.hasPrefix("/"))
}

@Test func chatGPTGlossRequestPreservesScriptAndKeepsSourceOutOfInstructions() {
    var request = TranslationRequest(text: "Glossa", source: Locale.Language(identifier: "en"),
                                     target: Locale.Language(identifier: "zh-Hant"))
    let image = ChatGPTEngine.instructions(for: request)
    request.isTermLookup = true
    let word = ChatGPTEngine.instructions(for: request)
    #expect(word != image)
    #expect(word.contains("zh-Hant") && word.contains("from English"))
    #expect(word.contains("proper name"))
    #expect(!word.contains(request.text) && !image.contains(request.text))
}

@Test func chatGPTDeliversMultibyteTextAcrossTheReadBufferBoundary() async throws {
    let answer = String(repeating: "字🙂", count: 1300)
    let session = StubProtocol.session { request in
        if request.url?.path == "/v1/models" {
            return .init(chunks: [Data(#"{"data":[{"id":"gpt-6-luna"}]}"#.utf8)])
        }
        let stream = "data: {\"type\":\"response.output_text.delta\",\"delta\":\"\(answer)\"}\r\n\r\ndata: {\"type\":\"response.completed\"}\r\n\r\n"
        let data = Data(stream.utf8)
        return .init(chunks: [data.prefix(4095), data.dropFirst(4095)])
    }
    defer { session.invalidateAndCancel() }
    let secrets = MemorySecrets()
    let tokens = ChatGPTTokens(accessToken: "access", refreshToken: "refresh", idToken: "id", expiresAt: .distantFuture,
                               scopes: ["resource.invoke", "chatgpt.tokens.use.direct"])
    let vault = ChatGPTVault(registrations: [.init(clientID: "test", subject: "subject", tokens: tokens)], active: 0)
    try secrets.setSecret(String(decoding: JSONEncoder().encode(vault), as: UTF8.self), for: .chatGPTTokens)
    let engine = ChatGPTEngine(account: ChatGPTAccountService(secrets: secrets, session: session), session: session)
    #expect(try await collected(engine) == answer)
}
