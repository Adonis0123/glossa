import Foundation
import Testing
@testable import GlossaCore

@Test(arguments: [
    ("First sentence here. The quick brown fox jumps. Last one!", "brown", "The quick brown fox jumps."),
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
    var failAfterPieces: EngineError?

    func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await Task.sleep(for: delayBeforeFirst)
                    for piece in pieces { continuation.yield(piece) }
                    if let failAfterPieces { throw failAfterPieces }
                    continuation.finish()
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
            primary: FakeEngine(kind: .apiKey, pieces: ["半"], failAfterPieces: .network("offline")),
            fallback: FakeEngine(kind: .apple, pieces: ["你好"])
        )
        let result = await events(translator)
        #expect(result.error == nil)
        #expect(result.events.first == .started(.apiKey))
        #expect(result.events.contains { if case .fellBack(.apiKey, .apple, .network("offline")) = $0 { true } else { false } })
        #expect(result.events.suffix(2) == [.started(.apple), .piece("你好")])
    }

    @Test func slowFirstPieceFallsBack() async {
        let translator = Translator(
            primary: FakeEngine(kind: .claudeCode, pieces: ["慢"], delayBeforeFirst: .seconds(10)),
            fallback: FakeEngine(kind: .apple, pieces: ["你好"]),
            firstPieceTimeout: .milliseconds(50)
        )
        let clock = ContinuousClock()
        let start = clock.now
        let result = await events(translator)
        #expect(clock.now - start < .seconds(2))
        #expect(result.events.contains { if case .fellBack(.claudeCode, .apple, .timeout) = $0 { true } else { false } })
        #expect(result.events.last == .piece("你好"))
    }

    @Test func slowStreamAfterFirstPieceIsNotCutOff() async {
        struct Slow: TranslationEngine {
            var kind: EngineKind { .chatGPT }
            var displayName: String { "slow" }
            func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
                AsyncThrowingStream { continuation in
                    Task {
                        continuation.yield("一")
                        try? await Task.sleep(for: .milliseconds(150))
                        continuation.yield("二")
                        continuation.finish()
                    }
                }
            }
        }
        let translator = Translator(primary: Slow(), fallback: FakeEngine(kind: .apple, pieces: ["x"]), firstPieceTimeout: .milliseconds(50))
        let result = await events(translator)
        #expect(result.error == nil)
        #expect(result.events == [.started(.chatGPT), .piece("一"), .piece("二")])
    }

    @Test func fallbackErrorIsReported() async {
        let translator = Translator(
            primary: FakeEngine(kind: .apiKey, failAfterPieces: .unauthorized),
            fallback: FakeEngine(kind: .apple, failAfterPieces: .languagePackMissing(source: "en", target: "zh-Hans"))
        )
        let result = await events(translator)
        #expect(result.error as? EngineError == .languagePackMissing(source: "en", target: "zh-Hans"))
    }
}

@Suite struct FallbackReasonTests {
    struct Opaque: Error {}

    @Test func otherErrorsGetAFixedMessageNotDebugText() {
        let reason = Translator.reason(for: Opaque())
        #expect(reason == .invalidResponse("Couldn't complete the request."))
    }
}

@Suite struct CancellationAndTimerTests {
    struct InternalAbort: TranslationEngine {
        var kind: EngineKind { .chatGPT }
        var displayName: String { "abort" }
        func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
            AsyncThrowingStream { $0.finish(throwing: CancellationError()) }
        }
    }

    let request = TranslationRequest(text: "hello", target: TargetLanguageRule.chinese)

    @Test func internalCancellationFallsBack() async throws {
        let translator = Translator(primary: InternalAbort(), fallback: FakeEngine(kind: .apple, pieces: ["你好"]))
        var events: [TranslationEvent] = []
        for try await event in translator.translate(request) { events.append(event) }
        #expect(events.contains { if case .fellBack(.chatGPT, .apple, _) = $0 { true } else { false } })
        #expect(events.last == .piece("你好"))
    }

    @Test func consumerCancellationDoesNotFallBack() async {
        let translator = Translator(
            primary: FakeEngine(kind: .chatGPT, pieces: ["慢"], delayBeforeFirst: .seconds(10)),
            fallback: FakeEngine(kind: .apple, pieces: ["不该出现"]),
            firstPieceTimeout: .seconds(20)
        )
        let collector = Task {
            var events: [TranslationEvent] = []
            for try await event in translator.translate(request) { events.append(event) }
            return events
        }
        try? await Task.sleep(for: .milliseconds(50))
        collector.cancel()
        let events = (try? await collector.value) ?? []
        #expect(!events.contains { if case .fellBack = $0 { true } else { false } })
        #expect(!events.contains(.piece("不该出现")))
    }

    @Test func hungPrimaryWithoutFallbackTimesOut() async {
        let translator = Translator(
            primary: FakeEngine(kind: .apple, pieces: ["永远不来"], delayBeforeFirst: .seconds(60)),
            fallback: nil,
            firstPieceTimeout: .milliseconds(10),
            noFallbackTimeout: .milliseconds(100)
        )
        do {
            for try await _ in translator.translate(request) {}
            Issue.record("expected a timeout")
        } catch {
            #expect(error as? EngineError == .timeout)
        }
    }

    @Test func sameKindFallbackCountsAsNoFallback() async throws {
        let translator = Translator(
            primary: FakeEngine(kind: .apple, pieces: ["长文"], delayBeforeFirst: .milliseconds(200)),
            fallback: FakeEngine(kind: .apple, pieces: ["x"]),
            firstPieceTimeout: .milliseconds(50),
            noFallbackTimeout: .seconds(5)
        )
        var events: [TranslationEvent] = []
        for try await event in translator.translate(request) { events.append(event) }
        #expect(events == [.started(.apple), .piece("长文")])
    }
}

@Test func hungFallbackTimesOutToo() async {
    let translator = Translator(
        primary: FakeEngine(kind: .chatGPT, failAfterPieces: .unauthorized),
        fallback: FakeEngine(kind: .apple, pieces: ["永远不来"], delayBeforeFirst: .seconds(60)),
        noFallbackTimeout: .milliseconds(100)
    )
    do {
        for try await _ in translator.translate(TranslationRequest(text: "hi", target: TargetLanguageRule.chinese)) {}
        Issue.record("expected a timeout")
    } catch {
        #expect(error as? EngineError == .timeout)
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
