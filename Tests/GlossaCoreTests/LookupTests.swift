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
}
