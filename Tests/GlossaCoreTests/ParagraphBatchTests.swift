import Foundation
import Testing
@testable import GlossaCore

private struct TestBatch: ParagraphBatchEngine {
    let kind: EngineKind
    var onPending: (@Sendable (AsyncStream<ParagraphAnswer>.Continuation) -> Void)?
    var displayName: String { kind.rawValue }

    func translateBatch(_ requests: [TranslationRequest]) -> AsyncStream<ParagraphAnswer> {
        AsyncStream { stream in
            if let onPending { onPending(stream); return }
            stream.yield(.init(index: -1, text: "invalid"))
            stream.yield(.init(index: requests.count, text: "invalid"))
            stream.yield(.init(index: 0, text: " \n "))
            stream.yield(.init(index: 1, text: requests[1].text))
            stream.yield(.init(index: 1, text: "second result"))
            stream.finish()
        }
    }

    func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish(throwing: EngineError.timeout) }
    }
}

@MainActor
@Suite struct ParagraphBatchTests {
    let requests = ["a", "b", "c", "d"].map { TranslationRequest(text: $0, target: TargetLanguageRule.chinese) }

    @Test func hitsAndOutOfOrderPartialResponsesKeepOriginalIndices() async throws {
        let cache = TranslationCache()
        cache.store("cached", for: try #require(TranslationCache.Key(requests[1], engine: .apple)), analysis: nil)
        var translator = Translator(primary: TestBatch(kind: .apple), fallback: nil)
        translator.cache = cache
        var answers: [ParagraphAnswer] = []
        for await answer in translator.batchedAnswers(for: requests) { answers.append(answer) }
        #expect(answers == [.init(index: 1, text: "cached"), .init(index: 2, text: "c")])
        #expect(cache.result(for: requests[0], engine: .apple) == nil)
        #expect(cache.result(for: requests[2], engine: .apple) == "c")
        #expect(cache.result(for: requests[3], engine: .apple) == nil)
        translator.bypassCacheReads = true
        answers.removeAll()
        for await answer in translator.batchedAnswers(for: requests) { answers.append(answer) }
        #expect(answers == [.init(index: 1, text: "b")])
        #expect(cache.result(for: requests[1], engine: .apple) == "b")
    }

    @Test func remoteEnginesAreNeverRetriedAsAutomaticBatches() async {
        let translator = Translator(primary: TestBatch(kind: .apiKey), fallback: nil)
        var answers: [ParagraphAnswer] = []
        for await answer in translator.batchedAnswers(for: requests) { answers.append(answer) }
        #expect(answers.isEmpty)
    }

    @Test func unansweredBatchLeavesJobsForIndividualRetry() async {
        let (started, markStarted) = AsyncStream<Void>.makeStream(), (ended, markEnded) = AsyncStream<Void>.makeStream()
        var translator = Translator(primary: TestBatch(kind: .apple) {
            $0.onTermination = { _ in markEnded.yield(); markEnded.finish() }; markStarted.yield(); markStarted.finish()
        }, fallback: nil, noFallbackTimeout: .seconds(30))
        translator.sleep = { for await _ in started {}; #expect($0 == .seconds(30)) }
        for await _ in translator.batchedAnswers(for: requests) { Issue.record("No response was expected") }
        var endedIterator = ended.makeAsyncIterator(); #expect(await endedIterator.next() != nil)
    }

    @Test func contextCannotOverrideStandaloneForeignWordsOrScripts() {
        let context = ImageLanguage(paragraphs: ["Your changes are saved automatically in this project."])
        for text in ["Guten Morgen", "Bonjour", "Merci beaucoup", "¡Hola!", "こんにちは", "Привет", "选择文件", "¿Cómo estás?"] {
            #expect(context.sourceHint(for: text) == nil)
        }
        #expect(!ImageLanguage.isLiteral("Choose 1 of 6"))
        #expect(ImageLanguage.isLiteral("AX-941"))
        #expect(ImageLanguage.isLiteral("8A"))
        #expect(!ImageLanguage.isLiteral("8A to 10B"))
    }
}
