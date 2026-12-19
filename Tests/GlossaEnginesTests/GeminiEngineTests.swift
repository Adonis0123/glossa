import Foundation
import GlossaCore
@testable import GlossaEngines
import Testing

@Test func geminiIsIndependentOfTheCustomAndCloudKeys() async throws {
    let kind = try #require(EngineKind(rawValue: "gemini"))
    let store = MemorySecrets()
    try store.setSecret("custom", for: .apiKey)
    try store.setSecret("cloud", for: .googleCloudKey)
    let provider = EngineProvider(secrets: store)
    #expect(kind.isAI)
    #expect(EngineSettings().preferred == .apple)
    #expect(await provider.status(of: kind, settings: .init()) != .ready)
    let key = try #require(SecretKey(rawValue: "geminiKey"))
    try store.setSecret("dedicated", for: key)
    #expect(await provider.status(of: kind, settings: .init()) == .ready)
    var badModel = EngineSettings(); badModel.geminiModel = "../other"
    #expect(await provider.status(of: kind, settings: badModel) != .ready)
    let legacy = try JSONDecoder().decode(EngineSettings.self, from: Data(#"{"preferred":"gemini","chatGPTModel":"","claudeCodeModel":"haiku"}"#.utf8))
    #expect(legacy.geminiModel.isEmpty && ModelCatalog.normalizeGeminiModelId(legacy.geminiModel) == "gemini-3.5-flash-lite")
    #expect(ModelCatalog.normalizeGeminiModelId("  models/gemini-helium  ") == "gemini-helium")
    #expect(ModelCatalog.resolveGeminiThinkingMode(for: "models/gemini-helium") == .levelMinimal)
    #expect(ModelCatalog.resolveGeminiThinkingMode(for: "gemini-4-neon") == .levelLow)
    #expect(ModelCatalog.resolveGeminiThinkingMode(for: "gemini-2.5-flash-lite") == .budgetZero)
    #expect(ModelCatalog.resolveGeminiThinkingMode(for: "custom-future-model") == .omit)
    try store.setSecret(nil, for: key)
    #expect(await provider.status(of: kind, settings: .init()) != .ready)
    #expect(try store.secret(for: .apiKey) == "custom")
    #expect(try store.secret(for: .googleCloudKey) == "cloud")
}

private func event(_ payload: String) -> Data {
    Data("data: \(payload)\r\n\r\n".utf8)
}

@Test func geminiStreamsOnlyTranslatedPartsAndNeverSendsAKeyInTheURL() async throws {
    let store = MemorySecrets()
    try store.setSecret("  dedicated\n", for: .geminiKey)
    let session = StubProtocol.session { request in
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:streamGenerateContent?alt=sse")
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "dedicated")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        let body = requestBody(request)
        let system = body["systemInstruction"] as? [String: Any]
        let instruction = (system?["parts"] as? [[String: String]])?.first?["text"] ?? ""
        #expect(instruction.contains("zh-Hans"))
        #expect(!instruction.contains("Open 42"))
        let content = (body["contents"] as? [[String: Any]])?.first
        #expect((content?["parts"] as? [[String: String]])?.first?["text"] == "Open 42")
        let config = body["generationConfig"] as? [String: Any]
        #expect((config?["thinkingConfig"] as? [String: String])?["thinkingLevel"] == "MINIMAL")
        #expect(config?["temperature"] == nil)
        let wire = event(#"{"usageMetadata":{"promptTokenCount":20}}"#)
            + event(#"{"candidates":[{"index":0,"content":{"parts":[{"text":"internal","thought":true},{"text":"打"},{"text":"开"}]}}]}"#)
            + event(#"{"candidates":[{"content":{"parts":[{"text":" 42"}]},"finishReason":"STOP"}]}"#)
        return .init(chunks: wire.map { Data([$0]) })
    }
    defer { session.invalidateAndCancel() }
    let provider = EngineProvider(secrets: store, session: session)
    let engine = provider.engine(.gemini, settings: .init())
    var pieces: [String] = []
    for try await text in engine.translate(.init(text: "Open 42", target: TargetLanguageRule.chinese)) {
        pieces.append(text)
    }
    #expect(pieces == ["打开", " 42"])
    #expect(try GeminiEngine.streamEndpoint(for: "gemini-helium").absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-helium:streamGenerateContent?alt=sse")
    let req = TranslationRequest(text: "Hello", target: TargetLanguageRule.chinese)
    #expect(((GeminiEngine.requestBody(for: req, model: "gemini-4-neon")["generationConfig"] as? [String: Any])?["thinkingConfig"] as? [String: String])?["thinkingLevel"] == "LOW")
    #expect(((GeminiEngine.requestBody(for: req, model: "gemini-2.5-flash-lite")["generationConfig"] as? [String: Any])?["thinkingConfig"] as? [String: Int])?["thinkingBudget"] == 0)
    #expect((GeminiEngine.requestBody(for: req, model: "custom-future-model")["generationConfig"] as? [String: Any])?["thinkingConfig"] == nil)
    let modelsSession = StubProtocol.session { request in
        #expect(request.httpMethod == "GET" && request.value(forHTTPHeaderField: "x-goog-api-key") == "dedicated")
        #expect(!(request.url?.absoluteString.contains("dedicated") ?? true))
        let payload = #"{"models":[{"name":"models/gemini-3.5-flash-lite","supportedGenerationMethods":["generateContent"]},{"name":"models/gemini-helium","supportedGenerationMethods":["generateContent","countTokens"]},{"name":"models/text-embedding-004","supportedGenerationMethods":["embedContent"]},{"name":"models/gemini-2.5-flash-native-audio","supportedGenerationMethods":["generateContent"]},{"name":"models/imagen-3.0-generate","supportedGenerationMethods":["generateContent"]}]}"#
        return .init(chunks: [Data(payload.utf8)])
    }
    defer { modelsSession.invalidateAndCancel() }
    #expect(try await GeminiEngine.fetchAvailableModels(secrets: store, session: modelsSession) == ["gemini-3.5-flash-lite", "gemini-helium"])
    let hugeSession = StubProtocol.session { _ in .init(chunks: [Data(repeating: 65, count: 1_048_577)]) }
    defer { hugeSession.invalidateAndCancel() }
    await #expect(throws: EngineError.invalidResponse("Model list response was too large.")) {
        _ = try await GeminiEngine.fetchAvailableModels(secrets: store, session: hugeSession)
    }
}

@Test func geminiIgnoresThoughtsAndNeedsAValidEndEvent() throws {
    var parser = SSEParser(format: .gemini)
    #expect(try parser.append(event(#"{"candidates":[{"content":{"parts":[{"thought":true,"text":"hidden"}]}}]}"#)).isEmpty)
    #expect(!parser.completed)
    #expect(try parser.append(event(#"{"candidates":[{"content":{"parts":[{"text":"早"}]}}]}"#)) == ["早"])
    #expect(!parser.completed)
    #expect(try parser.append(event(#"{"candidates":[{"finishReason":"STOP"}]}"#)).isEmpty)
    #expect(parser.completed)
    for wire in [
        #"{"candidates":[{"finishReason":"STOP"}]}"#,
        #"{"candidates":[{"content":{"parts":[{"text":"partial"}]},"finishReason":"MAX_TOKENS"}]}"#,
        #"{"candidates":[{"content":{"parts":[{"functionCall":{}}]},"finishReason":"STOP"}]}"#,
        #"{"candidates":[{"index":1,"content":{"parts":[{"text":"unrequested"}]},"finishReason":"STOP"}]}"#,
        #"{"candidates":[{"content":{"parts":[{"text":"   "}]},"finishReason":"STOP"}]}"#,
        #"{"candidates":[{"content":{"parts":[{"text":"secret","thought":true}]},"finishReason":"STOP"}]}"#,
        "[DONE]", "{}"
    ] {
        var bad = SSEParser(format: .gemini)
        #expect(throws: EngineError.incomplete) { try bad.append(event(wire)) }
    }
}

@Test func geminiReportsBlockedAndTransportFailuresWithoutEchoingTheProviderBody() async throws {
    for wire in [#"{"promptFeedback":{"blockReason":"SAFETY"}}"#, #"{"candidates":[{"finishReason":"RECITATION"}]}"#] {
        var parser = SSEParser(format: .gemini)
        #expect(throws: EngineError.contentBlocked) { try parser.append(event(wire)) }
    }
    let store = MemorySecrets()
    try store.setSecret("test", for: .geminiKey)
    let body = Data(#"{"error":{"message":"private","details":[{"reason":"API_KEY_INVALID"}]}}"#.utf8)
    for (status, error) in [(400, EngineError.unauthorized), (401, .unauthorized), (402, .billingRequired), (403, .accessDenied),
                            (408, .timeout), (429, .rateLimited), (503, .network("HTTP 503")), (504, .timeout)] {
        let session = StubProtocol.session { _ in .init(status: status, chunks: [body]) }
        defer { session.invalidateAndCancel() }
        let engine = GeminiEngine(secrets: store, session: session)
        await #expect(throws: error) { try await collected(engine) }
    }
    let session = StubProtocol.session { _ in
        .init(chunks: [event(#"{"candidates":[{"content":{"parts":[{"text":"half"}]}}]}"#)])
    }
    defer { session.invalidateAndCancel() }
    let engine = GeminiEngine(secrets: store, session: session)
    await #expect(throws: EngineError.incomplete) { try await collected(engine) }
}

@Test func malformedGeminiKeysNeverReachTheNetwork() async throws {
    let store = MemorySecrets()
    let session = StubProtocol.session { _ in
        Issue.record("A malformed key must be rejected before contacting Google.")
        return .init(status: 400)
    }
    defer { session.invalidateAndCancel() }
    let engine = GeminiEngine(secrets: store, session: session)
    for key in ["", " ", "key\r\nother", "two keys", String(repeating: "a", count: 513)] {
        try store.setSecret(key, for: .geminiKey)
        #expect(!SecretKey.validGeminiKey(key))
        await #expect(throws: EngineError.notConfigured("Add a Gemini API key from Google AI Studio.")) { _ = try await collected(engine) }
    }
    try store.setSecret("dedicated", for: .geminiKey)
    for bad in ["../other", "foo:generateContent", "bad model"] {
        #expect(ModelCatalog.normalizeGeminiModelId(bad) == nil)
        await #expect(throws: EngineError.notConfigured("Enter a valid Gemini model ID.")) { _ = try await collected(GeminiEngine(secrets: store, model: bad, session: session)) }
    }
}
