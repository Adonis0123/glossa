import Foundation
import NaturalLanguage

/// An AI answer holds the translation first and then which words became which. The translation never waits for the pairs.
struct WordPairReader {
    static let mark = "⟦words⟧"
    private var held = "", line = ""
    private(set) var pairs: [(source: String, target: String)] = []
    private(set) var hasTranslation = false

    // WHY: The mark can arrive in two pieces, and the blank line in front of it is not part of the translation.
    mutating func add(_ piece: String) -> String {
        guard !hasTranslation else { read(piece); return "" }
        held += piece
        if let mark = held.range(of: Self.mark) {
            let text = String(held[..<mark.lowerBound].reversed().drop { $0.isWhitespace }.reversed())
            hasTranslation = true
            read(String(held[mark.upperBound...]))
            held = ""
            return text
        }
        var end = held.endIndex
        if let open = held.lastIndex(of: "⟦"), Self.mark.hasPrefix(held[open...]) { end = open }
        while end > held.startIndex, held[held.index(before: end)].isWhitespace { end = held.index(before: end) }
        defer { held = String(held[end...]) }
        return String(held[..<end])
    }

    /// The rest of a translation without pairs. The last pair has no line break, and it counts unless the answer broke off.
    mutating func finish(isWhole: Bool = true) -> String {
        if hasTranslation, isWhole { read("\n") }
        defer { held = "" }
        return held
    }

    private mutating func read(_ piece: String) {
        line += piece
        while let end = line.firstIndex(where: \.isNewline) {
            let sides = line[..<end].split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: Self.edges) }
            line = String(line[line.index(after: end)...])
            if sides.count == 2, !sides[0].isEmpty, !sides[1].isEmpty { pairs.append((sides[0], sides[1])) }
        }
    }

    private static let edges = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
}

/// Places the pairs of an AI answer in the two texts. A pair whose words are not in both texts is dropped.
struct WordPairs {
    private struct Text {
        let text: String
        // WHY: The same word may stand in several sentences. Sentences keep their order, so they tell the occurrences apart.
        let sentences: [Range<String.Index>]

        init(_ text: String) {
            self.text = text
            let tokenizer = NLTokenizer(unit: .sentence)
            tokenizer.string = text
            sentences = tokenizer.tokens(for: text.startIndex..<text.endIndex).filter { text[$0].contains { $0.isLetter || $0.isNumber } }
        }
        func place(_ index: String.Index, in range: Range<String.Index>) -> Double {
            Double(text.distance(from: range.lowerBound, to: index)) / Double(max(1, text.distance(from: range.lowerBound, to: range.upperBound)))
        }
    }

    private let source: Text, words: [(key: NSRange, range: Range<String.Index>)]
    private var target: Text?, result: [NSRange: NSRange] = [:], taken: [Range<String.Index>] = [], next = 0

    init?(_ text: String) {
        // WHY: A text that holds the mark itself could not be told from its pairs.
        guard !text.contains(WordPairReader.mark) else { return nil }
        source = Text(text)
        words = SentenceLocator.wordRanges(in: text, limit: TranslationAnswer.pairLimit).compactMap { key in Range(key, in: text).map { (key, $0) } }
        guard words.count > 1 else { return nil }
    }

    /// Adds the next pairs of the same translation to the ones already placed.
    mutating func positions(of pairs: some Sequence<(source: String, target: String)>, in translation: String) -> [NSRange: NSRange] {
        let target = self.target ?? Text(translation), isParallel = source.sentences.count == target.sentences.count
        let whole = translation.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        self.target = target
        for pair in pairs where pair.target != whole && pair.target.count <= 48 {
            // WHY: “took … off” names two places for one meaning.
            let parts = pair.source.replacing("…", with: "...").split(separator: "...").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            var found: [Int] = [], start = next, end = next
            func isFree(_ index: Int) -> Bool { result[words[index].key] == nil }
            for part in parts {
                guard let span = span(of: part, from: start, where: isFree) ?? (found.isEmpty ? span(of: part, from: 0, where: isFree) : nil) ?? span(of: part, from: start) else { found = []; break }
                // WHY: The next pair can name a word that stands between the two.
                if found.isEmpty { end = span.upperBound }
                found += span
                start = span.upperBound
            }
            guard let first = found.first, found.count < words.count else { continue }
            let at = words[first].range.lowerBound, sentence = source.sentences.firstIndex { $0.contains(at) }
            let area = isParallel ? sentence.map { target.sentences[$0] } : nil, all = translation.startIndex..<translation.endIndex
            let goal = source.place(at, in: isParallel ? sentence.map { source.sentences[$0] } ?? source.text.startIndex..<source.text.endIndex : source.text.startIndex..<source.text.endIndex)
            let places = area.map { Self.places(of: pair.target, in: translation[$0]) }.flatMap { $0.isEmpty ? nil : $0 } ?? Self.places(of: pair.target, in: translation[...])
            let free = places.filter { place in !taken.contains { $0.overlaps(place) } }
            guard let best = (free.isEmpty ? places : free).min(by: {
                abs(target.place($0.lowerBound, in: area ?? all) - goal) < abs(target.place($1.lowerBound, in: area ?? all) - goal)
            }) else { continue }
            taken.append(best)
            for index in found where result[words[index].key] == nil { result[words[index].key] = NSRange(best, in: translation) }
            if first >= next { next = end }
        }
        return result
    }

    // WHY: “then” also stands inside “authentication”. Chinese, Thai and others write words without a space, so only alphabets
    // that do use one (Latin, Greek, Cyrillic) are checked.
    private static func places(of phrase: String, in area: Substring) -> [Range<String.Index>] {
        func spells(_ sign: Character?) -> Bool { sign.map { ($0.isLetter || $0.isNumber) && $0.unicodeScalars.first!.value < 0x530 } ?? false }
        return area.ranges(of: phrase).filter { place in
            !(spells(area[..<place.lowerBound].last) && spells(phrase.first)) && !(spells(area[place.upperBound...].first) && spells(phrase.last))
        }
    }

    // WHY: Whole words only, so “he” is never found inside “the”.
    private func span(of phrase: String, from start: Int, where isFree: (Int) -> Bool = { _ in true }) -> Range<Int>? {
        guard start < words.count else { return nil }
        var rest = source.text[words[start].range.lowerBound...]
        while let place = rest.range(of: phrase, options: .caseInsensitive) {
            let inside = words.indices.filter { place.contains(words[$0].range.lowerBound) }
            if let first = inside.first, let last = inside.last, words[first].range.lowerBound == place.lowerBound,
               words[last].range.upperBound <= place.upperBound, inside.allSatisfy(isFree) { return first..<last + 1 }
            rest = rest[rest.index(after: place.lowerBound)...]
        }
        return nil
    }
}
