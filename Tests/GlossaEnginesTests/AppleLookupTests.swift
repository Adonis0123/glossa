import Foundation
import GlossaCore
import Testing
import Translation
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
    }

    @Test func singleEnglishTokensAndShortEnglishChineseSentencesPreferLowLatency() {
        #expect(AppleTranslationEngine.isShortLookup("hover", source: TargetLanguageRule.english))
        #expect(!AppleTranslationEngine.isShortLookup("look it up", source: TargetLanguageRule.english))
        #expect(!AppleTranslationEngine.isShortLookup("你好", source: TargetLanguageRule.chinese))
        let english = TargetLanguageRule.english
        let chinese = TargetLanguageRule.chinese
        #expect(AppleTranslationEngine.isShortLookup("Keep the shots consistent.", source: english, target: chinese))
        #expect(!AppleTranslationEngine.isShortLookup("Keep the shots consistent.", source: english, target: Locale.Language(identifier: "fr")))
        #expect(!AppleTranslationEngine.isShortLookup("First line\nNext line", source: english, target: chinese))
        #expect(!AppleTranslationEngine.isShortLookup(String(repeating: "long sentence ", count: 10), source: english, target: chinese))
        #expect(AppleTranslationEngine.isShortLookup(String(repeating: "a ", count: 64), source: english, target: chinese))
        #expect(!AppleTranslationEngine.isShortLookup(String(repeating: "a ", count: 64) + "b", source: english, target: chinese))
    }

    @Test func aConfidentFrenchParagraphNeverUsesAnUnrelatedPack() {
        let request = TranslationRequest(text: "Bonjour tout le monde, comment allez-vous ?", target: TargetLanguageRule.chinese)
        #expect(AppleTranslationEngine.sources(for: request).map(\.languageCode) == [.french])
    }

    @Test func appleErrorsDoNotBecomeNetworkErrors() {
        #expect(AppleTranslationEngine.failure(TranslationError.notInstalled, from: "en", to: "zh") == .languagePackMissing(source: "en", target: "zh"))
        guard case .invalidResponse = AppleTranslationEngine.failure(TranslationError.nothingToTranslate, from: "en", to: "zh") else {
            Issue.record("The user needs a language correction, not a network warning")
            return
        }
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

@Test func manualSourceIsIncludedInTheTranslationInstructions() {
    let zh = Locale.Language(identifier: "zh-Hans")
    let en = Locale.Language(identifier: "en")
    #expect(translatorPrompt(zh, source: en).contains("from English (en) into"))
    #expect(!translatorPrompt(zh).contains("from English"))
}

@Suite struct MarkedSentenceTests {
    @Test func offsetsSurviveReorderingRepeatedWordsAndEmoji() throws {
        let source = "🦆 Duck will duck."
        let marked = try #require(MarkedSentence(source))
        #expect(String(marked.source.characters) == source)
        #expect(marked.ranges.map { (source as NSString).substring(with: $0) } == ["Duck", "will", "duck"])
        var answer = AttributedString("🦆  躲开，鸭子！")
        answer[try #require(answer.range(of: "  躲开，"))][MarkedSentence.Position.self] = 2
        answer[try #require(answer.range(of: "鸭子！"))][MarkedSentence.Position.self] = 0
        let text = String(answer.characters)
        let locations = try #require(marked.answer(text: text, attributed: answer).alignment)
        #expect(locations == [marked.ranges[0]: (text as NSString).range(of: "鸭子"),
                              marked.ranges[2]: (text as NSString).range(of: "躲开")])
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

    @Test func loneWordsAndOversizedSentencesSkipMarking() throws {
        #expect(MarkedSentence("AI-powered") == nil)
        #expect(MarkedSentence(String(repeating: "word ", count: TranslationAnswer.wordLimit + 1)) == nil)
        #expect(MarkedSentence(String(repeating: "abc", count: 690) + " detail") == nil)
    }
}

extension MarkedSentenceTests {
    @Test func anOmittedEnglishArticleDoesNotGetAChineseMeaning() throws {
        let marked = try #require(MarkedSentence("The multitrack timeline", englishToChinese: true))
        let answer = "在真实的多轨道时间线上"
        var attributed = AttributedString(answer)
        for (index, term) in ["在", "的多轨道", "时间线上"].enumerated() {
            attributed[try #require(attributed.range(of: term))][MarkedSentence.Position.self] = index
        }
        let positions = try #require(marked.answer(text: answer, attributed: attributed).alignment)
        #expect(positions[marked.ranges[0]] == nil)
        #expect(positions[marked.ranges[1]] == (answer as NSString).range(of: "多轨道"))
    }
}
