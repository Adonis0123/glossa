import Foundation
import Testing
@testable import GlossaCore

@Suite struct TargetLanguageRuleTests {
    @Test(arguments: [
        "今天天气很好，我们去公园散步吧。",
        "翻译",
        "中文 mixed 一点 English 但主要是中文内容",
    ])
    func chineseGoesToEnglish(text: String) {
        #expect(TargetLanguageRule.target(for: text) == TargetLanguageRule.english)
    }

    @Test(arguments: [
        "The quick brown fox jumps over the lazy dog.",
        "Bonjour tout le monde, comment allez-vous ?",
        "こんにちは、元気ですか",
        "ok",
        "",
    ])
    func everythingElseGoesToChinese(text: String) {
        #expect(TargetLanguageRule.target(for: text) == TargetLanguageRule.chinese)
    }
}

@Suite struct SentenceLocatorTests {
    let paragraph = "First sentence here. The quick brown fox jumps. Last one!"

    @Test func picksSentenceAndWordUnderIndex() throws {
        let index = paragraph.range(of: "brown")!.lowerBound
        let source = try #require(SentenceLocator.sourceText(in: paragraph, at: index))
        #expect(source.text == "The quick brown fox jumps.")
        #expect(source.focusWord == "brown")
        #expect(source.origin == .hover)
    }

    @Test func indexInsideWordStillFindsWholeWord() throws {
        let index = paragraph.index(after: paragraph.range(of: "quick")!.lowerBound)
        let source = try #require(SentenceLocator.sourceText(in: paragraph, at: index))
        #expect(source.focusWord == "quick")
    }

    @Test func firstAndLastSentences() throws {
        let first = try #require(SentenceLocator.sourceText(in: paragraph, at: paragraph.startIndex))
        #expect(first.text == "First sentence here.")
        #expect(first.focusWord == "First")
        let last = try #require(SentenceLocator.sourceText(in: paragraph, at: paragraph.range(of: "one")!.lowerBound))
        #expect(last.text == "Last one!")
    }

    @Test func chineseText() throws {
        let text = "第一句话。这是第二句话，里面有翻译。"
        let source = try #require(SentenceLocator.sourceText(in: text, at: text.range(of: "翻译")!.lowerBound))
        #expect(source.text == "这是第二句话，里面有翻译。")
        #expect(source.focusWord == "翻译")
    }

    @Test func whitespaceOrOutOfRangeGivesNil() {
        let space = paragraph.firstIndex(of: " ")!
        #expect(SentenceLocator.sourceText(in: paragraph, at: space) == nil)
        #expect(SentenceLocator.sourceText(in: paragraph, at: paragraph.endIndex) == nil)
        #expect(SentenceLocator.sourceText(in: "", at: "".startIndex) == nil)
    }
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

    @Test func primarySucceeds() async {
        let translator = Translator(
            primary: FakeEngine(kind: .chatGPT, pieces: ["你", "好"]),
            fallback: FakeEngine(kind: .apple, pieces: ["不该出现"])
        )
        let result = await events(translator)
        #expect(result.error == nil)
        #expect(result.events == [.started(.chatGPT), .piece("你"), .piece("好")])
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

    @Test func noFallbackRethrows() async {
        let translator = Translator(primary: FakeEngine(kind: .apple, failAfterPieces: .languagePackMissing(source: "en", target: "zh-Hans")), fallback: nil)
        let result = await events(translator)
        #expect(result.error as? EngineError == .languagePackMissing(source: "en", target: "zh-Hans"))
    }

    @Test func fallbackSameKindAsPrimaryIsSkipped() async {
        let translator = Translator(
            primary: FakeEngine(kind: .apple, failAfterPieces: .timeout),
            fallback: FakeEngine(kind: .apple, pieces: ["x"])
        )
        let result = await events(translator)
        #expect(result.error as? EngineError == .timeout)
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

    @Test func engineErrorsPassThroughTyped() {
        #expect(Translator.reason(for: EngineError.rateLimited) == .rateLimited)
    }

    @Test func otherErrorsGetAFixedMessageNotDebugText() {
        let reason = Translator.reason(for: Opaque())
        #expect(reason == .invalidResponse("The request could not be completed."))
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

    /// Behavioural guard: cancelling the consumer must never start the fallback engine.
    /// (`internalCancellationFallsBack` is the test that tells old and new behaviour apart.)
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

    @Test func slowPrimaryWithoutFallbackGetsTheLongerLimit() async throws {
        let translator = Translator(
            primary: FakeEngine(kind: .apple, pieces: ["长文"], delayBeforeFirst: .milliseconds(200)),
            fallback: nil,
            firstPieceTimeout: .milliseconds(50),
            noFallbackTimeout: .seconds(5)
        )
        var events: [TranslationEvent] = []
        for try await event in translator.translate(request) { events.append(event) }
        #expect(events == [.started(.apple), .piece("长文")])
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

@Suite struct MixedTextLanguageTests {
    @Test(arguments: ["prod jenkin ec2在重启吗?", "这个 PR 的 CI 挂了吗", "帮我看一下 deploy 日志"])
    func chineseWithTechTermsGoesToEnglish(text: String) {
        #expect(TargetLanguageRule.target(for: text) == TargetLanguageRule.english)
        #expect(TargetLanguageRule.candidates(text).first == TargetLanguageRule.chinese)
    }

    @Test(arguments: ["I love 北京", "Deploy the 测试 build to staging now please"])
    func englishWithAFewHanCharactersGoesToChinese(text: String) {
        #expect(TargetLanguageRule.target(for: text) == TargetLanguageRule.chinese)
    }

    @Test func candidatesAreDistinctAndBounded() {
        let candidates = TargetLanguageRule.candidates("prod jenkins restart", maximum: 3)
        #expect(candidates.count <= 3)
        #expect(Set(candidates.compactMap { $0.languageCode?.identifier }).count == candidates.count)
    }
}

@Test(arguments: ["e-mail", "well-known", "end-to-end", "don’t", "AI-powered", "state‑of‑the‑art"])
func hoveringAnyPartOfACompoundKeepsTheWordTogether(word: String) {
    let sample = "Open the \(word) setting."
    let span = sample.range(of: word)!
    let results = sample[span].indices.map { SentenceLocator.sourceText(in: sample, at: $0)?.focusWord.map(String.init) }
    #expect(results.allSatisfy { $0 == word })
}

@Test func repeatedPunctuationDoesNotJoinUnrelatedWords() {
    let sentence = "Click here--then continue."
    for index in sentence.indices where sentence[index] == "-" {
        #expect(SentenceLocator.sourceText(in: sentence, at: index) == nil)
    }
    let ranges = SentenceLocator.wordRanges(in: sentence)
    #expect(ranges.map { (sentence as NSString).substring(with: $0) } == ["Click", "here", "then", "continue"])
}
