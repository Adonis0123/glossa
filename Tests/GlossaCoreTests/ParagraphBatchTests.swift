import Foundation
import Testing
@testable import GlossaCore

private struct TestBatch: ParagraphBatchEngine {
    let kind: EngineKind
    var pending = false
    var displayName: String { kind.rawValue }

    func translateBatch(_ requests: [TranslationRequest]) -> AsyncStream<ParagraphAnswer> {
        AsyncStream { stream in
            if pending { return }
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
        let translator = Translator(primary: TestBatch(kind: .apple, pending: true), fallback: nil, noFallbackTimeout: .milliseconds(25))
        let start = ContinuousClock.now
        for await _ in translator.batchedAnswers(for: requests) { Issue.record("No response was expected") }
        #expect(start.duration(to: .now) < .seconds(10))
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
