import Foundation
@testable import GlossaCore
import Synchronization
import Testing

@Suite struct LookupTests {
    @Test(arguments: [
        "hover", "Claude Code", "worktree", "frags", "AI", "F5", "iOS", "  copy! ", "hover\nAI\ne-mail", "prod jenkin ec2",
    ])
    func ambiguousEnglishIsUsable(_ text: String) {
        #expect(TargetLanguageRule.detect(text) == TargetLanguageRule.english)
        #expect(TargetLanguageRule.candidates(text, maximum: 1) == [TargetLanguageRule.english])
        #expect(TargetLanguageRule.target(for: text) == TargetLanguageRule.chinese)
    }

    @Test(arguments: [
        ("翻译", "en"), ("prod jenkin ec2在重启吗?", "en"), ("I love 北京", "zh-Hans"),
        ("Bonjour", "zh-Hans"), ("Casa bonita!", "zh-Hans"), ("これは日本語です", "zh-Hans"), ("", "zh-Hans"),
    ])
    func automaticTargetFollowsTheSource(_ text: String, _ target: String) {
        #expect(TargetLanguageRule.target(for: text) == Locale.Language(identifier: target))
        if text.allSatisfy(\.isASCII) {
            #expect(TargetLanguageRule.detect(text) != TargetLanguageRule.english)
        }
    }
}

private final class CountedEngine: WordAligningEngine {
    let kind: EngineKind
    var displayName: String { kind.rawValue }
    private let counter = Mutex(0)
    private let failFirst: Bool
    var calls: Int { counter.withLock { $0 } }

    init(kind: EngineKind = .apple, failFirst: Bool = false) {
        self.kind = kind
        self.failFirst = failFirst
    }

    func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
        let call = counter.withLock { $0 += 1; return $0 }
        let fail = failFirst && call == 1
        return FakeEngine(kind: kind, pieces: fail ? ["part"] : ["part", " \(call)"],
                          failAfterPieces: fail ? EngineError.timeout : nil).translate(request)
    }

    func translateWithAlignment(_ request: TranslationRequest) async throws -> TranslationAnswer {
        counter.withLock { $0 += 1 }
        return TranslationAnswer("鸭子会躲开", alignment: [NSRange(location: 0, length: 4): NSRange(location: 0, length: 2),
                                                       NSRange(location: 10, length: 4): NSRange(location: 3, length: 2)])
    }
}

@Suite struct CacheTests {
    let request = TranslationRequest(text: "hover", target: TargetLanguageRule.chinese)

    private func cached(_ engine: any TranslationEngine = CountedEngine(), fallback: (any TranslationEngine)? = nil,
                        cache: TranslationCache = TranslationCache()) -> Translator {
        var translator = Translator(primary: engine, fallback: fallback)
        translator.cache = cache
        return translator
    }

    func answer(_ translator: Translator, _ request: TranslationRequest) async throws -> String {
        var result = ""
        for try await event in translator.translate(request) {
            if case .fellBack = event { result = "" }
            if case .piece(let part) = event { result += part }
        }
        return result
    }

    @Test func emptyResponseSwitchesToFallback() async throws {
        let translator = Translator(primary: FakeEngine(kind: .chatGPT, pieces: ["", " "]),
                                    fallback: FakeEngine(kind: .apple, pieces: ["译文"]))
        #expect(try await answer(translator, request) == "译文")
    }

    @Test func aTermGlossIsNeverPaintedOnAScreenshot() async throws {
        let translator = cached(CountedEngine(kind: .chatGPT))
        var lookup = request
        lookup.isTermLookup = true
        #expect(try await answer(translator, lookup) == "part 1")
        #expect(try await answer(translator, request) == "part 2")
        #expect(try await answer(translator, lookup) == "part 1")
        lookup.context = "Another sentence"
        #expect(try await answer(translator, lookup) == "part 3")
        lookup.text = "A different sentence"
        #expect(!lookup.isTermLookup && lookup.context == nil)
    }

    @Test func onlyExactMatchesReuseTheWholeAnswer() async throws {
        let cache = TranslationCache()
        let translator = cached(cache: cache)
        func lookup(_ text: String, source: String? = nil, target: String = "zh-Hans") async throws -> String {
            try await answer(translator, .init(text: text, source: source.map(Locale.Language.init(identifier:)),
                                               target: Locale.Language(identifier: target)))
        }
        #expect(try await lookup("hover") == "part 1")
        #expect(try await lookup("hover") == "part 1")
        #expect(try await lookup("Hover") == "part 2")
        #expect(try await lookup("hover", source: "en") == "part 3")
        #expect(try await lookup("hover", target: "zh-Hant") == "part 4")
        let other = CountedEngine(kind: .apiKey)
        #expect(try await answer(cached(other, cache: cache), request) == "part 1")
        #expect(other.calls == 1)
        #expect(try await lookup("café") == "part 5")
        #expect(try await lookup("cafe\u{301}") == "part 6")
    }

    @Test func fallbackCanReuseAnApplePreviewWithoutCachingItForTheRemoteEngine() async throws {
        let local = CountedEngine()
        let remote = CountedEngine(kind: .chatGPT, failFirst: true)
        let cache = TranslationCache()
        let preview = cached(FakeEngine(kind: .googleCloud, failAfterPieces: EngineError.network("offline")), fallback: local, cache: cache)
        let translator = cached(remote, fallback: local, cache: cache)
        #expect(try await answer(preview, request) == "part 1")
        #expect(try await answer(translator, request) == "part 1")
        #expect(local.calls == 1)
        #expect(try await answer(translator, request) == "part 2")
        #expect(remote.calls == 2)
    }

    @Test func capacityEvictsOnlyTheOldestLookup() async throws {
        let translator = cached(cache: TranslationCache(capacity: 2))
        let second = TranslationRequest(text: "read", target: request.target)
        let third = TranslationRequest(text: "write", target: request.target)
        #expect(try await answer(translator, request) == "part 1")
        #expect(try await answer(translator, second) == "part 2")
        #expect(try await answer(translator, third) == "part 3")
        #expect(try await answer(translator, second) == "part 2")
        #expect(try await answer(translator, request) == "part 4")
    }

    @Test func expiryAndLargeInputsBypassTheCache() async throws {
        var translator = cached(cache: TranslationCache(lifetime: .zero))
        #expect(try await answer(translator, request) == "part 1")
        #expect(try await answer(translator, request) == "part 2")
        translator.cache = TranslationCache()
        var long = request
        long.text = String(repeating: "译", count: 1024)
        #expect(try await answer(translator, long) == "part 3")
        #expect(try await answer(translator, long) == "part 4")
    }

    @Test func aTranslatorKeptAcrossOptOutCannotRefillTheOldCache() async throws {
        let translator = cached()
        #expect(try await answer(translator, request) == "part 1")
        await translator.cache?.retire()
        #expect(try await answer(translator, request) == "part 2")
        #expect(try await answer(translator, request) == "part 3")
    }

    @Test func anAlignedLookupEnrichesAPlainHitOnceThenReusesAllOccurrences() async throws {
        let engine = CountedEngine()
        var translator = cached(engine)
        let request = TranslationRequest(text: "Duck will duck.", target: TargetLanguageRule.chinese)
        #expect(try await answer(translator, request) == "part 1")
        translator.alignsWords = true
        for (start, expected) in [(0, "鸭子"), (10, "躲开"), (0, "鸭子")] {
            var sentence = ""
            var word: String?
            for try await event in translator.translate(request) {
                if case .piece(let text) = event { sentence += text }
                if case .wordAlignment(let positions) = event, let range = positions[NSRange(location: start, length: 4)] {
                    word = (sentence as NSString).substring(with: range)
                }
            }
            #expect(sentence == "鸭子会躲开")
            #expect(word == expected)
        }
        translator.alignsWords = false
        #expect(try await answer(translator, request) == "鸭子会躲开")
        #expect(engine.calls == 2)
        let key = try #require(TranslationCache.Key(request, engine: .apple))
        await translator.cache?.store("鸭子会躲开", for: key, analysis: nil)
        #expect(await translator.cache?.answer(for: key, aligned: true)?.alignment?.count == 2)
        await translator.cache?.store("鸭子会闪避", for: key, analysis: nil)
        #expect(await translator.cache?.answer(for: key, aligned: true) == nil)
    }

    // WHY: Word matches existed only for Apple's engine, so an AI answer never showed which word became which.
    @Test func anAIAnswerShowsTheTranslationFirstAndThenItsWordMatches() async throws {
        let source = "I saw her duck when the duck flew. Remove work that no one needs. Move work out."
        let answer = "鸭子飞过时，我看见她低下了头。移除没人需要的工作。移出工作。"
        let pairs = "I|我\nsaw|看见\nher|她\nduck|低下了头\nwhen|时\nduck|鸭子\nflew|飞过\nRemove|移除\nwork|工作\nno one … needs|没人需要\nMove|移出\nwork|工作\nout|不在译文里\n"
        func events(_ pieces: [String], fails: Bool = false) async throws -> [TranslationEvent] {
            var translator = Translator(primary: PairEngine(pieces: pieces, fails: fails), fallback: nil), events: [TranslationEvent] = []
            translator.alignsWords = true
            for try await event in translator.translate(.init(text: source, target: TargetLanguageRule.chinese)) { events.append(event) }
            return events
        }
        for fails in [false, true] {
            let events = try await events([String(answer.prefix(9)), answer.dropFirst(9) + "\n\n⟦wo", "rds⟧\nI|我\n", String(pairs.dropFirst(4))], fails: fails)
            let text = events.reduce("") { if case .piece(let piece) = $1 { $0 + piece } else { $0 } }
            #expect(text == answer)
            let done = try #require(events.firstIndex(of: .translated))
            #expect(events[..<done].allSatisfy { if case .wordAlignment = $0 { false } else { true } })
            guard case .wordAlignment(let positions) = events.last else { Issue.record("no matches"); continue }
            func match(_ word: String, _ nth: Int) -> (String, Int)? {
                let range = source.ranges(of: word)[nth]
                return positions[NSRange(range, in: source)].map { ((answer as NSString).substring(with: $0), $0.location) }
            }
            #expect(match("duck", 0)?.0 == "低下了头" && match("duck", 1)?.0 == "鸭子" && match("needs", 0)?.0 == "没人需要" && match("out", 0) == nil)
            let first = try #require(match("work", 0)), second = try #require(match("work", 1))
            #expect(first.0 == "工作" && second.0 == "工作" && first.1 < second.1)
        }
        // WHY: The short word also stands inside the longer one.
        let login = "This interface requires authentication, then a query."
        var words = try #require(WordPairs("这个接口要先鉴权再查库"))
        #expect(words.positions(of: [(source: "再", target: "then")], in: login).values.map { (login as NSString).substring(to: $0.location) } == ["This interface requires authentication, "])
        // WHY: The coat stands inside “took … off”. Half of such a phrase is no match.
        let coats = "He took his coat off and grabbed another coat. Off he went.", chinese = "他脱下外套，又拿了一件大衣。离开了。"
        var phrase = try #require(WordPairs(coats))
        let placed = phrase.positions(of: [(source: "took … off", target: "脱下"), ("coat", "外套"), ("coat", "大衣"), ("grabbed … up", "拿"), ("off", "离开")], in: chinese)
        #expect(coats.ranges(of: "coat").map { placed[NSRange($0, in: coats)].map { (chinese as NSString).substring(with: $0) } } == ["外套", "大衣"] && placed[NSRange(coats.range(of: "Off")!, in: coats)] != nil && !placed.keys.contains(NSRange(coats.range(of: "grabbed")!, in: coats)))
        let plain = try await events([answer])
        #expect(!plain.contains(.translated) && plain.contains(.piece(answer)))
        await #expect(throws: EngineError.self) { _ = try await events(["鸭子"], fails: true) }
    }
}

private struct PairEngine: TranslationEngine {
    let pieces: [String], fails: Bool, kind = EngineKind.gemini, displayName = "AI"
    func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { output in
            for piece in pieces { output.yield(piece) }
            output.finish(throwing: fails ? EngineError.network("lost") : nil)
        }
    }
}
