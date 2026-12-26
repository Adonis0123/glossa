import Foundation
import Testing
@testable import GlossaCore

@Test(arguments: [
    ("I leave tomorrow. Can I book a window seat? Thank you!", "book", "Can I book a window seat?"),
    ("第一句话。这是第二句话，里面有翻译。", "翻译", "这是第二句话，里面有翻译。"),
])
func hoverFindsTheWholeWordAndItsSentence(text: String, word: String, sentence: String) throws {
    let range = try #require(text.range(of: word))
    let source = try #require(SentenceLocator.sourceText(in: text, at: text.index(after: range.lowerBound)))
    #expect(source.text == sentence)
    #expect(source.focusWord.map(String.init) == word)
    #expect(source.origin == .hover)
    #expect(SentenceLocator.sourceText(in: text, at: text.endIndex) == nil)
}

struct FakeEngine: TranslationEngine {
    var kind: EngineKind
    var displayName: String { kind.rawValue }
    var pieces: [String] = []
    var delayBeforeFirst: Duration = .zero
    var delayBetweenPieces: Duration = .zero
    var failAfterPieces: (any Error)?

    func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    if delayBeforeFirst > .zero { try await Task.sleep(for: delayBeforeFirst) }
                    for (index, piece) in pieces.enumerated() {
                        if index > 0, delayBetweenPieces > .zero { try await Task.sleep(for: delayBetweenPieces) }
                        continuation.yield(piece)
                    }
                    continuation.finish(throwing: failAfterPieces)
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

@Suite struct TranslatorTests {
    let request = TranslationRequest(text: "hello", target: TargetLanguageRule.chinese)

    func events(_ translator: Translator) async -> (events: [TranslationEvent], error: Error?) {
        var events: [TranslationEvent] = []
        do {
            for try await event in translator.translate(request) { events.append(event) }
            return (events, nil)
        } catch {
            return (events, error)
        }
    }

    @Test func primaryErrorFallsBack() async {
        let translator = Translator(
            primary: FakeEngine(kind: .apiKey, pieces: ["半"], failAfterPieces: EngineError.network("offline")),
            fallback: FakeEngine(kind: .apple, pieces: ["你好"])
        )
        let result = await events(translator)
        #expect(result.error == nil)
        #expect(result.events.first == .started(.apiKey))
        #expect(result.events.contains { if case .fellBack(.apiKey, .apple, .network("offline")) = $0 { true } else { false } })
        #expect(result.events.suffix(2) == [.started(.apple), .piece("你好")])
    }

    @Test func slowFirstPieceFallsBack() async {
        var translator = Translator(
            primary: FakeEngine(kind: .claudeCode, pieces: ["慢"], delayBeforeFirst: .seconds(60)),
            fallback: FakeEngine(kind: .apple, pieces: ["你好"]),
            firstPieceTimeout: .seconds(5)
        )
        translator.sleep = { if $0 != .seconds(5) { try await Task.sleep(for: $0) } }
        let result = await events(translator)
        #expect(result.events.contains { if case .fellBack(.claudeCode, .apple, .timeout) = $0 { true } else { false } })
        #expect(result.events.last == .piece("你好"))
    }

    @Test func slowStreamAfterFirstPieceIsNotCutOff() async {
        let translator = Translator(
            primary: FakeEngine(kind: .chatGPT, pieces: ["一", "二"], delayBetweenPieces: .milliseconds(150)),
            fallback: FakeEngine(kind: .apple, pieces: ["x"]), firstPieceTimeout: .milliseconds(50)
        )
        let result = await events(translator)
        #expect(result.error == nil)
        #expect(result.events == [.started(.chatGPT), .piece("一"), .piece("二")])
    }

    @Test func fallbackErrorIsReported() async {
        let translator = Translator(
            primary: FakeEngine(kind: .apiKey, failAfterPieces: EngineError.unauthorized),
            fallback: FakeEngine(kind: .apple, failAfterPieces: EngineError.languagePackMissing(source: "en", target: "zh-Hans"))
        )
        let result = await events(translator)
        #expect(result.error as? EngineError == .languagePackMissing(source: "en", target: "zh-Hans"))
    }

    @Test func otherErrorsGetAFixedMessageNotDebugText() {
        let reason = Translator.reason(for: URLError(.resourceUnavailable))
        #expect(reason == .invalidResponse("Couldn't complete the request."))
    }

    @Test func internalCancellationFallsBack() async {
        let primary = FakeEngine(kind: .chatGPT, failAfterPieces: CancellationError())
        let translator = Translator(primary: primary, fallback: FakeEngine(kind: .apple, pieces: ["你好"]))
        let result = await events(translator)
        #expect(result.error == nil)
        #expect(result.events.contains { if case .fellBack(.chatGPT, .apple, _) = $0 { true } else { false } })
        #expect(result.events.last == .piece("你好"))
    }

    @Test func consumerCancellationDoesNotFallBack() async throws {
        let translator = Translator(
            primary: FakeEngine(kind: .chatGPT, pieces: ["慢"], delayBeforeFirst: .seconds(10)),
            fallback: FakeEngine(kind: .apple, pieces: ["不该出现"]),
            firstPieceTimeout: .seconds(20)
        )
        let (started, signal) = AsyncStream<Void>.makeStream()
        let collector = Task {
            var replies: [TranslationEvent] = []
            defer { signal.finish() }
            for try await event in translator.translate(request) {
                replies.append(event)
                if case .started(.chatGPT) = event { signal.yield() }
            }
            return replies
        }
        for await _ in started { break }
        collector.cancel()
        #expect(try await collector.value == [.started(.chatGPT)])
    }

    @Test func hungPrimaryWithoutFallbackTimesOut() async {
        var translator = Translator(
            primary: FakeEngine(kind: .apple, pieces: ["永远不来"], delayBeforeFirst: .seconds(60)),
            fallback: nil, firstPieceTimeout: .milliseconds(10), noFallbackTimeout: .milliseconds(100)
        )
        translator.sleep = { #expect($0 == .milliseconds(100)) }
        #expect(await events(translator).error as? EngineError == .timeout)
    }

    @Test func sameKindFallbackCountsAsNoFallback() async {
        var translator = Translator(
            primary: FakeEngine(kind: .apple, pieces: ["长文"]),
            fallback: FakeEngine(kind: .apple, pieces: ["x"]),
            firstPieceTimeout: .milliseconds(50), noFallbackTimeout: .seconds(5)
        )
        translator.sleep = { duration in
            #expect(duration == .seconds(5))
            try await Task.sleep(for: duration)
        }
        let result = await events(translator)
        #expect(result.error == nil)
        #expect(result.events == [.started(.apple), .piece("长文")])
    }

    @Test func hungFallbackTimesOutToo() async {
        var translator = Translator(
            primary: FakeEngine(kind: .chatGPT, failAfterPieces: EngineError.unauthorized),
            fallback: FakeEngine(kind: .apple, pieces: ["永远不来"], delayBeforeFirst: .seconds(60)),
            noFallbackTimeout: .milliseconds(100)
        )
        translator.sleep = { if $0 != .milliseconds(100) { try await Task.sleep(for: $0) } }
        let result = await events(translator)
        #expect(result.events.last == .started(.apple))
        #expect(result.error as? EngineError == .timeout)
    }
}

@Test(arguments: ["e-mail", "don’t", "state‑of‑the‑art"])
func hoveringAnyPartOfACompoundKeepsTheWordTogether(word: String) {
    let sample = "Open the \(word) setting."
    let span = sample.range(of: word)!
    #expect(SentenceLocator.sourceText(in: sample, at: sample.index(before: span.lowerBound)) == nil)
    let results = sample[span].indices.map { SentenceLocator.sourceText(in: sample, at: $0)?.focusWord.map(String.init) }
    #expect(results.allSatisfy { $0 == word })
}
