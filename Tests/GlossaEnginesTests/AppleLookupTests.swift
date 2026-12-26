import Foundation
import GlossaCore
import Testing
@testable import GlossaEngines

@Suite struct AppleLookupTests {
    @Test func manualSourceAlwaysWinsAndChangedTextDropsHints() {
        var request = TranslationRequest(text: "hover", target: TargetLanguageRule.chinese)
        request.analysis = TargetLanguageRule.analyze(request.text)
        #expect(AppleTranslationEngine.sources(for: request) == [TargetLanguageRule.english])
        let french = Locale.Language(identifier: "fr")
        request.source = french
        #expect(AppleTranslationEngine.sources(for: request) == [french])
        request.source = nil
        request.text = "你好"
        #expect(AppleTranslationEngine.sources(for: request) == [TargetLanguageRule.chinese])
        let paragraph = TranslationRequest(text: "Bonjour tout le monde, comment allez-vous ?", target: TargetLanguageRule.chinese)
        #expect(AppleTranslationEngine.sources(for: paragraph).map(\.languageCode) == [.french])
    }

    @Test func shortEnglishAndChineseLookupsPreferLowLatency() {
        #expect(AppleTranslationEngine.isShortLookup("hover", source: TargetLanguageRule.english))
        #expect(!AppleTranslationEngine.isShortLookup("look it up", source: TargetLanguageRule.english))
        #expect(!AppleTranslationEngine.isShortLookup("你好", source: TargetLanguageRule.chinese))
        let english = TargetLanguageRule.english
        let chinese = TargetLanguageRule.chinese
        #expect(AppleTranslationEngine.isShortLookup("我把书落在火车上了。", source: chinese, target: english, aligned: true))
        #expect(!AppleTranslationEngine.isShortLookup("第一行\n第二行", source: chinese, target: english, aligned: true))
        #expect(!AppleTranslationEngine.isShortLookup("我把书落在火车上了。", source: chinese, target: english))
        #expect(AppleTranslationEngine.isShortLookup("Keep the shots consistent.", source: english, target: chinese))
        #expect(!AppleTranslationEngine.isShortLookup("Keep the shots consistent.", source: english, target: Locale.Language(identifier: "fr")))
        #expect(!AppleTranslationEngine.isShortLookup("First line\nNext line", source: english, target: chinese))
        #expect(!AppleTranslationEngine.isShortLookup(String(repeating: "long sentence ", count: 10), source: english, target: chinese))
        #expect(AppleTranslationEngine.isShortLookup(String(repeating: "a ", count: 64), source: english, target: chinese))
        #expect(!AppleTranslationEngine.isShortLookup(String(repeating: "a ", count: 64) + "b", source: english, target: chinese))
    }

    @Test func automaticSameLanguageReturnsTextWithoutAnotherPack() async throws {
        let engine = AppleTranslationEngine()
        var translated = ""
        for try await part in engine.translate(.init(text: "hover", target: TargetLanguageRule.english)) {
            translated += part
        }
        #expect(translated == "hover")
        #expect(try await collected(engine, text: "2026") == "2026")
    }
}

@Suite struct MarkedSentenceTests {
    @Test func offsetsSurviveReorderingRepeatedWordsAndEmoji() throws {
        let source = "🦆 The duck will duck."
        let marked = try #require(MarkedSentence(source, englishToChinese: true))
        #expect(String(marked.source.characters) == source)
        #expect(marked.ranges.map { (source as NSString).substring(with: $0) } == ["The", "duck", "will", "duck"])
        var answer = AttributedString("🦆  躲开，我的鸭子！")
        answer[try #require(answer.range(of: "  躲开，"))][MarkedSentence.Position.self] = 3
        answer[try #require(answer.range(of: "我"))][MarkedSentence.Position.self] = 0
        answer[try #require(answer.range(of: "的鸭子！"))][MarkedSentence.Position.self] = 1
        let text = String(answer.characters)
        let locations = try #require(marked.answer(text: text, attributed: answer).alignment)
        #expect(locations == [marked.ranges[1]: (text as NSString).range(of: "鸭子"),
                              marked.ranges[3]: (text as NSString).range(of: "躲开")])
    }

    @Test func unreliableMarkersNeverSubstituteForTheActualAnswer() throws {
        let marked = try #require(MarkedSentence("A real sentence"))
        let text = "一、二。三"
        var attributed = AttributedString(text)
        for word in ["一", "二"] {
            attributed[try #require(attributed.range(of: word))][MarkedSentence.Position.self] = 0
        }
        attributed[try #require(attributed.range(of: "。"))][MarkedSentence.Position.self] = 1
        attributed[try #require(attributed.range(of: "三"))][MarkedSentence.Position.self] = 999
        let plain = TranslationAnswer(text, alignment: [:])
        #expect(marked.answer(text: text, attributed: attributed) == plain)
        #expect(marked.answer(text: text, attributed: nil) == plain)
        attributed[MarkedSentence.Position.self] = 0
        #expect(marked.answer(text: text, attributed: attributed) == plain)
        var different = AttributedString("e\u{301}clair is here")
        different[try #require(different.range(of: "here"))][MarkedSentence.Position.self] = 1
        #expect(marked.answer(text: "éclair is here", attributed: different).alignment == [:])
    }
}
