import Foundation
import NaturalLanguage

public enum SentenceLocator {
    // WHY: A label without character boxes is usable only if every possible hit
    // names the same word. Punctuation can surround a command such as “Retry…”.
    package static func onlyWord(in text: String) -> Range<String.Index>? {
        guard let start = text.firstIndex(where: { $0.isLetter || $0.isNumber }),
              text[..<start].allSatisfy(\.isPunctuation),
              let word = wordRange(in: text, at: start),
              text[word.upperBound...].allSatisfy(\.isPunctuation) else { return nil }
        return word
    }

    package static func wordRange(in text: String, at index: String.Index) -> Range<String.Index>? {
        guard index >= text.startIndex, index < text.endIndex else { return nil }
        return latinWord(in: text, at: index) ?? range(of: .word, in: text, containing: index)
    }

    /// The sentence containing `index`, with the word at `index` as its focus range.
    /// Returns nil when `index` sits on whitespace or punctuation with no word.
    public static func sourceText(in text: String, at index: String.Index) -> SourceText? {
        guard let word = wordRange(in: text, at: index) else { return nil }
        let sentence = range(of: .sentence, in: text, containing: index) ?? text.startIndex..<text.endIndex
        let trimmed = trim(sentence, in: text)
        guard trimmed.lowerBound <= word.lowerBound, word.upperBound <= trimmed.upperBound else { return nil }
        let sentenceText = String(text[trimmed])
        let lower = sentenceText.index(sentenceText.startIndex, offsetBy: text.distance(from: trimmed.lowerBound, to: word.lowerBound))
        let upper = sentenceText.index(lower, offsetBy: text.distance(from: word.lowerBound, to: word.upperBound))
        return SourceText(text: sentenceText, origin: .hover, focusRange: lower..<upper)
    }

    // WHY: NLTokenizer splits hyphenated terms and misses the hyphen itself. Mixed scripts still need it.
    private static func latinWord(in text: String, at index: String.Index) -> Range<String.Index>? {
        func letter(_ c: Character) -> Bool { c.isASCII && c.isLetter }
        func connector(_ c: Character) -> Bool {
            c == "-" || c == "‐" || c == "‑" || c == "'" || c == "’"
        }
        if !letter(text[index]) {
            guard connector(text[index]), index > text.startIndex, text.index(after: index) < text.endIndex,
                  letter(text[text.index(before: index)]), letter(text[text.index(after: index)]) else { return nil }
        }
        var lower = index
        var upper = text.index(after: index)
        while lower > text.startIndex {
            let previous = text.index(before: lower)
            let c = text[previous]
            if letter(c) { lower = previous }
            else if connector(c), previous > text.startIndex, letter(text[text.index(before: previous)]) {
                lower = text.index(before: previous)
            } else {
                if c.isLetter || c.isNumber || c == "_" { return nil }
                break
            }
        }
        while upper < text.endIndex {
            let c = text[upper]
            if letter(c) { upper = text.index(after: upper) }
            else if connector(c), text.index(after: upper) < text.endIndex, letter(text[text.index(after: upper)]) {
                upper = text.index(upper, offsetBy: 2)
            } else {
                if c.isLetter || c.isNumber || c == "_" { return nil }
                break
            }
        }
        guard letter(text[lower]), letter(text[text.index(before: upper)]) else { return nil }
        return lower..<upper
    }

    // WHY: Repeated words need separate ranges matching the pointer hit test.
    package static func wordRanges(in text: String) -> [NSRange] {
        guard !text.isEmpty, text.utf8.count <= 2048 else { return [] }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var ranges: [NSRange] = []
        var end = text.startIndex
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { token, _ in
            guard token.lowerBound >= end, !token.isEmpty else { return true }
            let range = latinWord(in: text, at: token.lowerBound) ?? token
            if range.lowerBound >= end, text[range].contains(where: \.isLetter) {
                ranges.append(NSRange(range, in: text))
                end = range.upperBound
            }
            return ranges.count <= TranslationAnswer.wordLimit
        }
        return ranges.count <= TranslationAnswer.wordLimit ? ranges : []
    }

    static func range(of unit: NLTokenUnit, in text: String, containing index: String.Index) -> Range<String.Index>? {
        let tokenizer = NLTokenizer(unit: unit)
        tokenizer.string = text
        let token = tokenizer.tokenRange(at: index)
        guard !token.isEmpty, token.contains(index) else { return nil }
        return token
    }

    static func trim(_ range: Range<String.Index>, in text: String) -> Range<String.Index> {
        var lower = range.lowerBound
        var upper = range.upperBound
        while lower < upper, text[lower].isWhitespace { lower = text.index(after: lower) }
        while upper > lower, text[text.index(before: upper)].isWhitespace { upper = text.index(before: upper) }
        return lower..<upper
    }
}
