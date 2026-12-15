import Foundation
import Translation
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

@Test func appleUnsupportedIsNotMissingPack() throws {
    #expect(throws: EngineError.unsupportedLanguage("Apple Translation does not support xx to en")) {
        try AppleTranslationEngine.validateAvailability(.unsupported, source: "xx", target: "en")
    }
    #expect(throws: EngineError.languagePackMissing(source: "en", target: "zh")) {
        try AppleTranslationEngine.validateAvailability(.supported, source: "en", target: "zh")
    }
    try AppleTranslationEngine.validateAvailability(.installed, source: "en", target: "zh")
    #expect(AppleTranslationEngine.failure(TranslationError.notInstalled, from: "en", to: "zh") == .languagePackMissing(source: "en", target: "zh"))
    guard case .invalidResponse = AppleTranslationEngine.failure(TranslationError.nothingToTranslate, from: "en", to: "zh") else {
        Issue.record("The user needs a language correction, not a network warning")
        return
    }
}

@Test func binaryLookupHasDeadline() {
    let start = Date()
    #expect(ClaudeCodeEngine.shellLookup(executable: "/bin/sleep", arguments: ["10"], timeout: 0.05) == nil)
    #expect(Date().timeIntervalSince(start) < 0.5)
    #expect(ClaudeCodeEngine.shellLookup(executable: "/usr/bin/printf", arguments: ["/usr/bin/true"], timeout: 1) == "/usr/bin/true")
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

private final class RequestCounts: @unchecked Sendable {
    let lock = NSLock()
    var models = 0
    var requestedModels = Set<String?>()
    var fail = false
    var throttled = false
    func reply(_ request: URLRequest) -> StubProtocol.Reply {
        lock.withLock {
            if request.url?.path == "/v1/models" {
                models += 1
                return .init(chunks: [Data(#"{"data":[{"id":"catalog-model"}]}"#.utf8)])
            }
            requestedModels.insert(requestBody(request)["model"] as? String)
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
    #expect(counts.lock.withLock { counts.requestedModels } == ["catalog-model"])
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

@Test func exitedProcessSurfacesSanitizedStderr() async throws {
    #expect(!FoundationClaudeProcess.safeDiagnostic(Data("secret-source".utf8)).contains("secret-source"))
    let child = try FoundationClaudeProcess(path: "/bin/sh", arguments: ["-c", "echo 'env: node: No such file or directory' >&2"])
    defer { child.terminate() }
    do { _ = try await child.nextLine(); Issue.record("Expected process failure") }
    catch let error as EngineError {
        guard case .network(let message) = error else { Issue.record("Wrong process error"); return }
        #expect(message == "Claude Code couldn't find Node.js. Install Node.js or choose the native Claude Code binary.")
    }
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
