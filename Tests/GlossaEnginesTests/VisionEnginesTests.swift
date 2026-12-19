import CoreGraphics
import Foundation
import GlossaCore
@testable import GlossaEngines
import Testing

private final class VisionClaudeLauncher: ClaudeProcessLaunching, @unchecked Sendable {
    let lock = NSLock()
    var rawPayloads: [[String: Any]] = []

    func launch(path: String, arguments: [String]) throws -> any ClaudeProcess {
        VisionClaudeProcess(parent: self)
    }
}

private final class VisionClaudeProcess: ClaudeProcess, @unchecked Sendable {
    let parent: VisionClaudeLauncher
    let lock = NSLock()
    var lines: [String] = []

    init(parent: VisionClaudeLauncher) { self.parent = parent }

    func send(_ data: Data) throws {
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        parent.lock.withLock { parent.rawPayloads.append(json) }
        let message = json["message"] as? [String: Any]
        if let text = message?["content"] as? String, text == "/clear" {
            lock.withLock { lines = [#"{"type":"result","session_id":"s2","is_error":false}"#] }
            return
        }
        let reply = #"{"paragraphs":[{"index":0,"source":"Corrected","translation":"已纠正"}]}"#
        let escaped = String(decoding: try JSONEncoder().encode(reply), as: UTF8.self)
        lock.withLock {
            lines = [
                #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"# + escaped + #"}}}"#,
                #"{"type":"result","session_id":"s1","is_error":false}"#,
            ]
        }
    }

    func nextLine() async throws -> String? {
        lock.withLock { lines.isEmpty ? nil : lines.removeFirst() }
    }

    func terminate() {}
}

@Test func httpVisionEnginesSendExpectedMultimodalPayloads() async throws {
    let payload = ImagePayload(data: Data([1, 2, 3, 4]), mimeType: "image/png", pixelWidth: 200, pixelHeight: 100)
    let paragraphs = [ImageParagraphInput(index: 0, ocrText: "He1lo", bounds: CGRect(x: 10, y: 20, width: 100, height: 30), targetLanguage: TargetLanguageRule.chinese)]
    let responseJSON = #"{"paragraphs":[{"index":0,"source":"Hello","translation":"你好"}]}"#
    let escapedReply = String(decoding: try JSONEncoder().encode(responseJSON), as: UTF8.self)

    let geminiSecrets = MemorySecrets()
    try geminiSecrets.setSecret("gemini-secret", for: .geminiKey)
    let geminiSession = StubProtocol.session { request in
        let body = requestBody(request)
        let parts = ((body["contents"] as? [[String: Any]])?.first?["parts"] as? [[String: Any]]) ?? []
        let inline = parts.first?["inlineData"] as? [String: String]
        #expect(inline?["mimeType"] == "image/png")
        #expect(inline?["data"] == payload.data.base64EncodedString())
        #expect((parts.last?["text"] as? String)?.contains("He1lo") == true)
        let wire = "data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\(escapedReply)}]},\"finishReason\":\"STOP\"}]}\r\n\r\n"
        return .init(chunks: [Data(wire.utf8)])
    }
    defer { geminiSession.invalidateAndCancel() }
    let gemini = GeminiEngine(secrets: geminiSecrets, session: geminiSession)
    let geminiOut = try await gemini.translateImageParagraphs(image: payload, paragraphs: paragraphs)
    #expect(geminiOut == [ImageParagraphTranslation(index: 0, correctedSourceText: "Hello", translatedText: "你好")])

    let (chatSecrets, _) = try chatGPTVault()
    let chatSession = StubProtocol.session { request in
        if request.httpMethod == "GET" {
            let models = #"{"models":[{"slug":"gpt-5.4-mini","visibility":"list","supported_in_api":true,"default_reasoning_level":"low","supported_reasoning_levels":[{"effort":"low"}]}]}"#
            return .init(chunks: [Data(models.utf8)])
        }
        let body = requestBody(request)
        let content = ((body["input"] as? [[String: Any]])?.first?["content"] as? [[String: Any]]) ?? []
        #expect(content.first?["type"] as? String == "input_image")
        #expect((content.first?["image_url"] as? String)?.hasPrefix("data:image/png;base64,") == true)
        #expect(content.last?["type"] as? String == "input_text")
        let wire = "data: {\"type\":\"response.output_text.delta\",\"delta\":\(escapedReply)}\n\ndata: {\"type\":\"response.completed\"}\n\n"
        return .init(chunks: [Data(wire.utf8)])
    }
    defer { chatSession.invalidateAndCancel() }
    let chat = ChatGPTEngine(account: ChatGPTAccountService(secrets: chatSecrets, session: chatSession), model: "gpt-5.4-mini", session: chatSession)
    let chatOut = try await chat.translateImageParagraphs(image: payload, paragraphs: paragraphs)
    #expect(chatOut.first?.translatedText == "你好")

    let apiSecrets = MemorySecrets()
    try apiSecrets.setSecret("api-secret", for: .apiKey)
    let apiSession = StubProtocol.session { request in
        let body = requestBody(request)
        let messages = body["messages"] as? [[String: Any]] ?? []
        let userContent = messages.last?["content"] as? [[String: Any]] ?? []
        #expect(userContent.first?["type"] as? String == "image_url")
        #expect(((userContent.first?["image_url"] as? [String: String])?["url"])?.hasPrefix("data:image/png;base64,") == true)
        #expect(userContent.last?["type"] as? String == "text")
        let wire = "data: {\"choices\":[{\"delta\":{\"content\":\(escapedReply)}}]}\n\ndata: [DONE]\n\n"
        return .init(chunks: [Data(wire.utf8)])
    }
    defer { apiSession.invalidateAndCancel() }
    var apiSettings = EngineSettings.APIKeyEngine()
    apiSettings.baseURL = "https://api.openai.com/v1"
    apiSettings.model = "gpt-5.4-nano"
    let api = OpenAICompatibleEngine(settings: apiSettings, secrets: apiSecrets, session: apiSession)
    let apiOut = try await api.translateImageParagraphs(image: payload, paragraphs: paragraphs)
    #expect(apiOut.first?.correctedSourceText == "Hello")

    let timeoutSession = StubProtocol.session { _ in .init(error: URLError(.timedOut)) }
    defer { timeoutSession.invalidateAndCancel() }
    let timeoutApi = OpenAICompatibleEngine(settings: apiSettings, secrets: apiSecrets, session: timeoutSession)
    await #expect(throws: EngineError.timeout) {
        _ = try await timeoutApi.translateImageParagraphs(image: payload, paragraphs: paragraphs)
    }
    let badImageSession = StubProtocol.session { _ in .init(status: 400, chunks: [Data(#"{"error":{"message":"This model does not support image input"}}"#.utf8)]) }
    defer { badImageSession.invalidateAndCancel() }
    let badImageApi = OpenAICompatibleEngine(settings: apiSettings, secrets: apiSecrets, session: badImageSession)
    await #expect(throws: EngineError.invalidResponse(ImageVisionProtocol.visionUnsupportedMessage)) {
        _ = try await badImageApi.translateImageParagraphs(image: payload, paragraphs: paragraphs)
    }
}

@Test func claudeCodeVisionSendsStreamJsonImageBlockAndClearsSession() async throws {
    let launcher = VisionClaudeLauncher()
    var settings = EngineSettings()
    settings.claudeCodePath = "/usr/bin/true"
    let engine = ClaudeCodeEngine(settings: settings, launcher: launcher)
    let payload = ImagePayload(data: Data([9, 8, 7]), mimeType: "image/jpeg", pixelWidth: 100, pixelHeight: 100)
    let paragraphs = [ImageParagraphInput(index: 0, ocrText: "Raw", bounds: CGRect(x: 0, y: 0, width: 50, height: 20), targetLanguage: TargetLanguageRule.chinese)]
    let out = try await engine.translateImageParagraphs(image: payload, paragraphs: paragraphs)
    #expect(out == [ImageParagraphTranslation(index: 0, correctedSourceText: "Corrected", translatedText: "已纠正")])
    let sent = launcher.lock.withLock { launcher.rawPayloads }
    let imagePayload = try #require(sent.first { (($0["message"] as? [String: Any])?["content"] as? [[String: Any]]) != nil })
    let blocks = try #require((imagePayload["message"] as? [String: Any])?["content"] as? [[String: Any]])
    #expect(blocks.first?["type"] as? String == "image")
    let source = try #require(blocks.first?["source"] as? [String: String])
    #expect(source["media_type"] == "image/jpeg" && source["data"] == payload.data.base64EncodedString())
    #expect((sent.last?["message"] as? [String: Any])?["content"] as? String == "/clear")
}
