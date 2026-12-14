import Foundation
import GlossaCore

/// The Chinese-first fallback can collapse spaces in a Latin heading.
/// Use the entire corroborated line so its word boxes share its character indices.
enum LatinWordBoundaries {
    static func needsReview(_ text: String) -> Bool {
        guard text.utf8.allSatisfy({ $0 < 128 }), !text.contains(where: \.isNumber),
              !text.contains(where: { "/@_:=\\#".contains($0) }) else { return false }
        let words = text.split(whereSeparator: { !$0.isLetter })
        if words.count > 1, !text.contains(where: \.isLowercase),
           words.contains(where: { $0.count >= 6 }) { return true }
        return words.contains(where: isMixedRepeat)
    }

    static func reconcile(_ lines: [OCRLine], with alternatives: [OCRLine]) -> [OCRLine] {
        lines.map { line in
            guard needsReview(line.text), !line.box.isEmpty else { return line }
            return alternatives.first { other in
                guard !other.segments.isEmpty, !other.box.isEmpty else { return false }
                let overlap = line.box.intersection(other.box)
                guard !overlap.isNull,
                      overlap.width >= 0.8 * max(line.box.width, other.box.width),
                      overlap.height >= 0.8 * max(line.box.height, other.box.height) else { return false }
                return confirms(line.text, other.text)
            } ?? line
        }
    }

    private static func isMixedRepeat(_ word: Substring) -> Bool {
        word.count >= 3 && word.contains(where: \.isLowercase) && word.contains(where: \.isUppercase)
            && Set(word.uppercased()).count == 1
    }

    private static func confirms(_ original: String, _ candidate: String) -> Bool {
        guard original != candidate else { return false }
        if original.contains(where: \.isLowercase) {
            let words = original.split(separator: " ", omittingEmptySubsequences: false)
            return candidate == words.map { isMixedRepeat($0) ? $0.uppercased() : String($0) }.joined(separator: " ")
        }
        // Only insert spaces. Never remove a break, change punctuation, or respell a word.
        guard candidate.count > original.count, candidate.first != " ", candidate.last != " ",
              !candidate.contains("  ") else { return false }
        var remaining = original[...]
        for character in candidate {
            if remaining.first == character { remaining.removeFirst() }
            else if character != " " { return false }
        }
        return remaining.isEmpty
    }
}
