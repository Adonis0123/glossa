import Foundation
import NaturalLanguage

/// Only a strong surrounding paragraph can lend its language to a short, damaged label.
/// An explicit hint becomes part of the request key and cannot pollute standalone lookups.
package struct ImageLanguage: Sendable {
    package let document: TargetLanguageRule.Analysis
    private let hasEnglishContext: Bool

    package init(paragraphs: [String]) {
        document = TargetLanguageRule.analyze(paragraphs.joined(separator: "\n"))
        let substantial = paragraphs.filter { $0.utf8.count >= 28 }
        let english = substantial.filter { NLLanguageRecognizer.dominantLanguage(for: $0) == .english }
        let size = english.reduce(0) { $0 + $1.utf8.count }
        hasEnglishContext = size >= 28 && (document.source == TargetLanguageRule.english ||
            size * 2 > substantial.reduce(0) { $0 + $1.utf8.count })
    }

    package func sourceHint(for text: String) -> Locale.Language? {
        guard hasEnglishContext, text.utf8.count <= 72,
              text.allSatisfy({ !$0.isLetter || $0.isASCII }) else { return nil }
        let words = text.split(whereSeparator: { !$0.isLetter })
        guard (1...5).contains(words.count) else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let guesses = recognizer.languageHypotheses(withMaximum: 3)
        guard let first = guesses.max(by: { $0.value < $1.value }), first.key != .english, first.value < 0.8 else {
            return nil
        }
        if words.count == 1, TargetLanguageRule.isEnglishName(text) {
            return TargetLanguageRule.english
        }
        let vocabulary = NLEmbedding.wordEmbedding(for: .english)
        let hasWord = words.contains { word in
            word.count >= 3 && (vocabulary?.contains(word.lowercased()) ?? (NLLanguageRecognizer.dominantLanguage(for: String(word)) == .english))
        }
        guard hasWord else { return nil }
        if let other = NLEmbedding.wordEmbedding(for: first.key),
           words.allSatisfy({ other.contains($0.lowercased()) }) { return nil }
        return TargetLanguageRule.english
    }

    package func selectionAnalysis(for text: String) -> TargetLanguageRule.Analysis? {
        guard let hint = sourceHint(for: text) else { return nil }
        return .init(candidates: [hint], isConfident: false, contextualSource: hint)
    }

    /// An explicit pair is authoritative. For automatic detection, preserve a
    /// paragraph only when it is unambiguously in the requested language.
    package static func alreadyTranslated(_ request: TranslationRequest) -> Bool {
        if let source = request.source {
            return source.maximalIdentifier == request.target.maximalIdentifier
        }
        guard let analysis = request.analysis, analysis.isConfident,
              let source = analysis.source, source.maximalIdentifier == request.target.maximalIdentifier else { return false }
        // A Latin label surrounded by Chinese, or the reverse, can still need translation.
        let containsHan = request.text.unicodeScalars.contains { $0.properties.isIdeographic }
        if source.languageCode == .english { return !containsHan }
        if source.languageCode == .chinese {
            guard !request.text.contains(where: { $0.isASCII && $0.isLetter }) else { return false }
            return NLLanguageRecognizer.dominantLanguage(for: request.text) == .simplifiedChinese
        }
        return false
    }

    /// Numeric labels, aspect ratios and timecodes with playback glyphs carry no translatable text.
    package static func isLiteral(_ text: String) -> Bool {
        let letters = text.filter(\.isLetter)
        if letters.isEmpty { return true }
        // Keep isolated identifiers (seats, references, model numbers) verbatim.
        if text.utf8.count <= 32, text.contains(where: \.isNumber),
           text.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber || $0 == "-" || $0 == "_") }) {
            return true
        }
        return text.contains(":") && text.filter(\.isNumber).count >= 6 &&
            letters.count <= 3 && letters.allSatisfy { "xXIil".contains($0) }
    }
}
