import Foundation
import GlossaCore

/// A position marker, never a replacement token sent in the text. The system
/// can move a translated word, combine several, or give it no marker at all.
struct MarkedSentence {
    struct Position: CodableAttributedStringKey {
        typealias Value = Int
        static let name = "GlossaWordOffset"
    }

    let source: AttributedString
    let ranges: [NSRange]
    private let englishToChinese: Bool

    init?(_ text: String, englishToChinese: Bool = false) {
        self.englishToChinese = englishToChinese
        let words = SentenceLocator.wordRanges(in: text)
        guard words.count > 1 else { return nil }
        var input = AttributedString(text)
        for (index, span) in words.enumerated() {
            guard let range = Range(span, in: input) else { return nil }
            input[range][Position.self] = index
        }
        source = input
        ranges = words
    }

    func answer(text: String, attributed: AttributedString?) -> TranslationAnswer {
        let plain = TranslationAnswer(text, alignment: [:])
        guard let attributed, String(attributed.characters).utf8.elementsEqual(text.utf8) else { return plain }
        var locations: [Int: NSRange] = [:]
        var ambiguous: Set<Int> = []
        for run in attributed.runs {
            guard let id = run[Position.self], ranges.indices.contains(id) else { continue }
            let target = NSRange(run.range, in: attributed)
            if let prior = locations[id] {
                if NSMaxRange(prior) == target.location {
                    locations[id] = NSUnionRange(prior, target)
                } else {
                    ambiguous.insert(id)
                }
            } else {
                locations[id] = target
            }
        }
        var matches: [NSRange: NSRange] = [:]
        let whole = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        for (id, range) in locations where !ambiguous.contains(id) {
            guard let slice = Range(range, in: text) else { continue }
            let term = text[slice]
            guard let first = term.firstIndex(where: { $0.isLetter || $0.isNumber }),
                  let last = term.lastIndex(where: { $0.isLetter || $0.isNumber }) else { continue }
            var word = first..<term.index(after: last)
            if englishToChinese {
                guard let input = Range(ranges[id], in: source) else { continue }
                let token = String(source[input].characters).lowercased()
                // Formatting for English articles is often reassigned to an
                // unrelated Chinese particle when the article disappears.
                if token == "the" || token == "a" || token == "an" { continue }
                // A possessive particle can travel with the noun. Only detach it
                // when the tokenizer identifies it as a separate one-character word.
                if term[word].first == "的", term[word].count > 1,
                   SentenceLocator.wordRanges(in: String(term[word])).first == NSRange(location: 0, length: 1) {
                    word = term.index(after: first)..<word.upperBound
                }
            }
            guard term[word] != whole, term[word].count <= 48, !term[word].contains(where: \.isNewline) else { continue }
            matches[ranges[id]] = NSRange(word, in: text)
        }
        return TranslationAnswer(text, alignment: matches)
    }
}
