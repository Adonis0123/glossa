import Foundation
import Testing
import GlossaCore
@testable import GlossaEngines

@Test func splitSSEAndTerminal() throws {
    var parser = SSEParser()
    #expect(try parser.append(Data("da".utf8)).isEmpty)
    #expect(try parser.append(Data("ta: {\"choices\":[{\"delta\":{\"content\":\"你好\"}}]}\r\n\r\ndata: {\"choices\":[{\"delta\":{\"content\":\"\"}}]}\n\ndata: [DONE]\n\n".utf8)) == ["你好"])
    #expect(parser.completed)
}
@Test func malformedSSEFails() {
    var parser = SSEParser()
    #expect(throws: EngineError.self) { try parser.append(Data("data: nope\n\n".utf8)) }
}
@Test func httpStatusMapping() {
    for (status, expected) in [(401, EngineError.unauthorized), (403, .unauthorized), (429, .rateLimited)] {
        #expect(throws: expected) { try HTTP.validate(HTTPURLResponse(url: URL(string: "https://example.test")!, statusCode: status, httpVersion: nil, headerFields: nil)!) }
    }
}
@Test func googleEntities() throws {
    let data = Data(#"{"data":{"translations":[{"translatedText":"Tom &amp; Jerry &lt;3 &#39;hi&#39; &#x1F600; &quot;yes&quot;"}]}}"#.utf8)
    #expect(try GoogleCloudEngine.parse(data) == "Tom & Jerry <3 'hi' 😀 \"yes\"")
}
@Test func refreshDecision() {
    let now = Date(timeIntervalSince1970: 1000)
    #expect(ChatGPTTokens.needsRefresh(expiresAt: now.addingTimeInterval(-1), now: now))
    #expect(ChatGPTTokens.needsRefresh(expiresAt: now.addingTimeInterval(30), now: now))
    #expect(!ChatGPTTokens.needsRefresh(expiresAt: now.addingTimeInterval(600), now: now))
}
@Test func claudeEvents() throws {
    #expect(try ClaudeEvent.parse(#"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"你好"}}}"#) == .text("你好"))
    #expect(try ClaudeEvent.parse(#"{"type":"result","is_error":false}"#) == .done)
    #expect(throws: EngineError.self) { try ClaudeEvent.parse("broken") }
}
