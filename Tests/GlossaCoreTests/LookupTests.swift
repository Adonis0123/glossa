import Foundation
import GlossaCore
import Testing

@Suite struct LookupTests {
    @Test(arguments: ["Fast", "film", "worktree", "Cursor"])
    func ambiguousUIWordsAndCompoundsUseEnglish(_ word: String) {
        #expect(TargetLanguageRule.detect(word) == TargetLanguageRule.english)
    }

    @Test(arguments: ["hover", "over", "LLaMA", "frags", "a", "I", "hi", "mac", "do", "AI", "F5", "API", "USB", "e-mail", "I'd", "read-only", "x86_64", "  copy! ", "iOS", "cache", "queue", "six", "table", "cat", "prod jenkin ec2"])
    func ambiguousEnglishIsUsable(_ word: String) {
        #expect(TargetLanguageRule.detect(word) == TargetLanguageRule.english)
        #expect(TargetLanguageRule.candidates(word, maximum: 1) == [TargetLanguageRule.english])
        #expect(TargetLanguageRule.target(for: word) == TargetLanguageRule.chinese)
    }

    @Test(arguments: ["hover AI", "hover\nAI\ne-mail", "hover over", "Claude Code", "AI VIDEO AGENT,", "VIDEO"])
    func aFewEnglishLabelsAreStillEnglishTogether(_ text: String) {
        #expect(TargetLanguageRule.detect(text) == TargetLanguageRule.english)
        #expect(TargetLanguageRule.target(for: text) == TargetLanguageRule.chinese)
    }

    @Test(arguments: ["Bonjour", "oui", "non", "uno", "Welt", "amigo", "Guten Morgen", "Bonjour le monde", "Guten Tag", "Gracias", "Danke", "café", "Привет", "これは日本語です", "电脑", "안녕하세요", "你好 world", "123", "🙂", "", "!!!", "hola mundo", "la casa", "Gute Nacht", "merci beaucoup", "der", "casa", "au", "ver"])
    func doesNotForceOtherScriptsOrClearForeignTextToEnglish(_ text: String) {
        #expect(TargetLanguageRule.detect(text) != TargetLanguageRule.english)
    }

    @Test(arguments: ["casa bonita", "Casa bonita!"])
    func competingLatinLanguagesDoNotImplyEnglish(_ text: String) {
        #expect(TargetLanguageRule.detect(text) != TargetLanguageRule.english)
    }

    @Test func emptyResponseSwitchesToFallback() async throws {
        let translator = Translator(primary: FakeEngine(kind: .chatGPT, pieces: ["", " "]),
                                    fallback: FakeEngine(kind: .apple, pieces: ["译文"]))
        var output = ""
        for try await event in translator.translate(.init(text: "text", target: TargetLanguageRule.chinese)) {
            if case .fellBack = event { output = "" }
            if case .piece(let part) = event { output += part }
        }
        #expect(output == "译文")
    }
}

private actor CountedEngine: TranslationEngine {
    nonisolated let kind: EngineKind
    nonisolated var displayName: String { kind.rawValue }
    private(set) var calls = 0
    let failFirst: Bool

    init(kind: EngineKind = .apple, failFirst: Bool = false) {
        self.kind = kind
        self.failFirst = failFirst
    }

    nonisolated func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { output in
            Task { await respond(output) }
        }
    }

    func respond(_ output: AsyncThrowingStream<String, Error>.Continuation) {
        calls += 1
        output.yield("part")
        if failFirst && calls == 1 { output.finish(throwing: EngineError.timeout); return }
        output.yield(" \(calls)")
        output.finish()
    }
}

@Suite struct CacheTests {
    let request = TranslationRequest(text: "hover", target: TargetLanguageRule.chinese)

    func answer(_ translator: Translator, _ request: TranslationRequest) async throws -> String {
        var result = ""
        for try await event in translator.translate(request) {
            switch event {
            case .fellBack: result = ""
            case .piece(let part): result += part
            case .started, .wordAlignment: break
            }
        }
        return result
    }

    @Test func aTermGlossIsNeverPaintedOnAScreenshot() async throws {
        let engine = CountedEngine(kind: .chatGPT)
        var translator = Translator(primary: engine, fallback: nil)
        translator.cache = TranslationCache()
        var lookup = request
        lookup.isTermLookup = true
        #expect(try await answer(translator, lookup) == "part 1")
        #expect(try await answer(translator, request) == "part 2")
        #expect(try await answer(translator, lookup) == "part 1")
        lookup.text = "A different sentence"
        #expect(!lookup.isTermLookup)
    }

    @Test func onlyExactMatchesReuseTheWholeAnswer() async throws {
        let cache = TranslationCache()
        let engine = CountedEngine()
        var translator = Translator(primary: engine, fallback: nil)
        translator.cache = cache
        #expect(try await answer(translator, request) == "part 1")
        #expect(try await answer(translator, request) == "part 1")
        var changed = request
        changed.text = "Hover"
        #expect(try await answer(translator, changed) == "part 2")
        changed = request
        changed.source = TargetLanguageRule.english
        #expect(try await answer(translator, changed) == "part 3")
        changed = request
        changed.target = Locale.Language(identifier: "zh-Hant")
        #expect(try await answer(translator, changed) == "part 4")
        let other = CountedEngine(kind: .apiKey)
        var alternate = Translator(primary: other, fallback: nil)
        alternate.cache = cache
        #expect(try await answer(alternate, request) == "part 1")
        #expect(await other.calls == 1)
    }

    @Test func partialAndFallbackAnswersNeverReplaceThePrimary() async throws {
        let engine = CountedEngine(kind: .chatGPT, failFirst: true)
        var translator = Translator(primary: engine, fallback: FakeEngine(kind: .apple, pieces: ["fallback"]))
        translator.cache = TranslationCache()
        #expect(try await answer(translator, request) == "fallback")
        #expect(try await answer(translator, request) == "part 2")
        #expect(try await answer(translator, request) == "part 2")
    }

    @Test func fallbackCanReuseAnApplePreviewWithoutCachingItForTheRemoteEngine() async throws {
        let local = CountedEngine()
        let remote = CountedEngine(kind: .chatGPT, failFirst: true)
        var preview = Translator(primary: local, fallback: nil)
        preview.cache = TranslationCache()
        var translator = Translator(primary: remote, fallback: local)
        translator.cache = preview.cache
        #expect(try await answer(preview, request) == "part 1")
        #expect(try await answer(translator, request) == "part 1")
        #expect(await local.calls == 1)
        #expect(try await answer(translator, request) == "part 2")
        #expect(await remote.calls == 2)
    }

    @Test func capacityEvictsOnlyTheOldestLookup() async throws {
        let cache = TranslationCache(capacity: 2)
        var translator = Translator(primary: CountedEngine(), fallback: nil)
        translator.cache = cache
        var second = request
        second.text = "read"
        var third = request
        third.text = "write"
        #expect(try await answer(translator, request) == "part 1")
        #expect(try await answer(translator, second) == "part 2")
        #expect(try await answer(translator, third) == "part 3")
        #expect(try await answer(translator, second) == "part 2")
        #expect(try await answer(translator, request) == "part 4")
    }

    @Test func expiryAndLargeInputsBypassTheCache() async throws {
        var translator = Translator(primary: CountedEngine(), fallback: nil)
        translator.cache = TranslationCache(lifetime: .zero)
        #expect(try await answer(translator, request) == "part 1")
        #expect(try await answer(translator, request) == "part 2")
        translator.cache = TranslationCache()
        var long = request
        long.text = String(repeating: "译", count: 1024)
        #expect(try await answer(translator, long) == "part 3")
        #expect(try await answer(translator, long) == "part 4")
    }

    @Test func aTranslatorKeptAcrossOptOutCannotRefillTheOldCache() async throws {
        let cache = TranslationCache()
        var translator = Translator(primary: CountedEngine(), fallback: nil)
        translator.cache = cache
        #expect(try await answer(translator, request) == "part 1")
        await cache.retire()
        #expect(try await answer(translator, request) == "part 2")
        #expect(try await answer(translator, request) == "part 3")
    }

    @Test func exactReusePreservesDifferentUnicodeRepresentations() async throws {
        var translator = Translator(primary: CountedEngine(), fallback: nil)
        translator.cache = TranslationCache()
        var input = request
        input.text = "café"
        #expect(try await answer(translator, input) == "part 1")
        input.text = "cafe\u{301}"
        #expect(try await answer(translator, input) == "part 2")
    }
}

private actor AlignedEngine: WordAligningEngine {
    nonisolated let kind = EngineKind.apple
    nonisolated let displayName = "Aligned"
    private(set) var calls = 0

    nonisolated func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { output in
            output.yield("plain")
            output.finish()
        }
    }

    func translateWithAlignment(_ request: TranslationRequest) async throws -> TranslationAnswer {
        calls += 1
        return TranslationAnswer("鸭子会躲开", alignment: [NSRange(location: 0, length: 4): NSRange(location: 0, length: 2),
                                                       NSRange(location: 10, length: 4): NSRange(location: 3, length: 2)])
    }
}

extension CacheTests {
    @Test func anAlignedLookupEnrichesAPlainHitOnceThenReusesAllOccurrences() async throws {
        let engine = AlignedEngine()
        var translator = Translator(primary: engine, fallback: nil)
        translator.cache = TranslationCache()
        let request = TranslationRequest(text: "Duck will duck.", target: TargetLanguageRule.chinese)
        #expect(try await answer(translator, request) == "plain")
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
        #expect(await engine.calls == 1)
    }
}
