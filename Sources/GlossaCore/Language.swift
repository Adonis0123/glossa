import Foundation
import NaturalLanguage

public enum TargetLanguageRule {
    public static let chinese = Locale.Language(identifier: "zh-Hans")
    public static let english = Locale.Language(identifier: "en")

    package struct Analysis: Equatable, Sendable {
        package let candidates: [Locale.Language]
        package let isConfident: Bool
        /// A document hint only applies to this occurrence. It needs a
        /// distinct request key from an isolated, auto-detected word.
        package var contextualSource: Locale.Language?
        package var source: Locale.Language? { candidates.first }
        package var target: Locale.Language { source == chinese ? english : chinese }
    }

    public static func target(for text: String) -> Locale.Language { analyze(text).target }
    public static func detect(_ text: String) -> Locale.Language? { analyze(text).source }

    public static func candidates(_ text: String, maximum: Int = 3) -> [Locale.Language] {
        guard maximum > 0 else { return [] }
        return analyze(text, maximum: maximum).candidates
    }

    /// Keep recognition local to a single call. The panel and the engine can share the value
    /// across actors, never the mutable recognizer.
    package static func analyze(_ text: String, maximum: Int = 3) -> Analysis {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let guesses = recognizer.languageHypotheses(withMaximum: max(3, maximum))
            .filter { $0.key != .undetermined }
            .sorted { $0.value == $1.value ? $0.key.rawValue < $1.key.rawValue : $0.value > $1.value }

        var result = [Locale.Language]()
        if isChinese(text, dominant: recognizer.dominantLanguage) {
            result.append(chinese)
        } else if guesses.first?.key != .english, likelyEnglish(text, guesses: guesses) {
            result.append(english)
        }
        for (language, _) in guesses {
            let candidate = Locale.Language(identifier: language.rawValue)
            if !result.contains(where: { $0.languageCode == candidate.languageCode }) { result.append(candidate) }
        }
        return Analysis(candidates: Array(result.prefix(maximum)), isConfident: (guesses.first?.value ?? 0) >= 0.9)
    }

    /// A blanket language hint also forces words like "bonjour" into English. Limit the bias
    /// to short Latin lookups and use the on-device vocabulary for ambiguous dictionary words.
    private static func likelyEnglish(_ text: String, guesses: [(key: NLLanguage, value: Double)]) -> Bool {
        guard text.utf8.count <= 64, text.contains(where: { $0.isASCII && $0.isLetter }),
              text.allSatisfy({ $0.isASCII || $0.isPunctuation || $0.isWhitespace }) else { return false }
        let words = text.split(whereSeparator: \.isWhitespace)
        guard words.count <= 3 else { return false }
        let confidence = guesses.first?.value ?? 0
        let englishScore = guesses.prefix(3).first { $0.key == .english }?.value ?? 0
        // Related languages can split the vote. An optional vocabulary may be missing,
        // so preserve a majority across the top three when none of them is English.
        let nonEnglishMajority = englishScore == 0 && guesses.prefix(3).reduce(0) { $0 + $1.value } > 0.5
        if words.count > 1 {
            if confidence < 0.4 {
                guard englishScore < 0.05 else { return true }
                let vocabulary = NLEmbedding.wordEmbedding(for: .english)
                let labels = words.map { $0.trimmingCharacters(in: .punctuationCharacters) }
                guard labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isLetter) && !isIdentifier($0)
                    && vocabulary?.contains($0.lowercased()) != true }) else { return true }
                if nonEnglishMajority { return false }
                for (language, _) in guesses.prefix(3) where language != .english {
                    if let other = NLEmbedding.wordEmbedding(for: language),
                       labels.allSatisfy({ other.contains($0.lowercased()) }) { return false }
                }
                return true
            }
            guard confidence < 0.9 else { return false }
            return areEnglishLabels(words, englishScore: englishScore)
        }
        let word = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if word.count == 1 || isIdentifier(word) { return true }
        if confidence >= 0.9 { return false }
        let lower = word.lowercased()
        // A missing optional vocabulary is different from a word absent in a loaded one.
        let vocabulary = NLEmbedding.wordEmbedding(for: .english)
        let known = vocabulary?.contains(lower)
        if word.allSatisfy(\.isLetter), let candidate = guesses.first {
            if confidence < 0.4, word.count <= 4, known != true, nonEnglishMajority { return false }
            if englishScore < 0.05, (confidence >= 0.35 || known == false),
               let other = NLEmbedding.wordEmbedding(for: candidate.key) {
                if other.contains(lower) {
                    // Related languages can tie on a shared English UI term.
                    return known == true && lower.count >= 4 && confidence < 0.55 &&
                        (guesses.dropFirst().first?.value ?? 0) >= 0.25 && englishTag(lower, scheme: .lexicalClass) == .noun
                }
                if confidence >= 0.35, word.count <= 3 { return true }
            }
            if known == false, englishScore == 0, word.count <= 4 {
                if confidence >= 0.4 { return false }
                for (language, _) in guesses.dropFirst().prefix(2) where language != .english {
                    if NLEmbedding.wordEmbedding(for: language)?.contains(lower) == true { return false }
                }
            }
        }
        if word.count <= 2 { return true }
        if confidence >= 0.8 && englishScore < 0.05 { return false }
        // Related languages often share a word. Require additional evidence before overriding both.
        let competing = englishScore < 0.05 && (guesses.dropFirst().first?.value ?? 0) >= 0.25
        if !competing, confidence < 0.4 || word.count <= 3 { return true }
        if competing, confidence < 0.6, let vocabulary, word.allSatisfy(\.isLetter) {
            // Short labels can split the vote between languages with related words.
            // English greetings alone are weak evidence: many are loanwords.
            if known == true, lower.count >= 4,
               let tag = englishTag(lower, scheme: .lexicalClass),
               [.noun, .adverb, .adjective, .verb].contains(tag) { return true }
            if known == false, isCompound(lower, in: vocabulary) { return true }
        }
        if confidence < 0.6, hasEnglishForm(lower, ambiguous: competing) { return true }
        guard !competing else { return false }
        return known ?? (confidence < 0.6 || englishScore >= 0.1)
    }

    private static func isCompound(_ word: String, in vocabulary: NLEmbedding) -> Bool {
        // Bound both the word length and the minimum evidence on each side of a split.
        guard (8...24).contains(word.count) else { return false }
        for split in 4...(word.count - 4) {
            if vocabulary.contains(String(word.prefix(split))),
               vocabulary.contains(String(word.dropFirst(split))) { return true }
        }
        return false
    }

    private static func areEnglishLabels(_ words: [Substring], englishScore: Double) -> Bool {
        // A handful of English labels together can score as a different language.
        // Require evidence for every token before overriding a plausible phrase.
        let vocabulary = NLEmbedding.wordEmbedding(for: .english)
        for (index, token) in words.enumerated() {
            let word = token.trimmingCharacters(in: .punctuationCharacters)
            guard word.contains(where: \.isLetter) else { return false }
            if isIdentifier(word) { continue }
            let parts = word.split { $0 == "-" || $0 == "‑" }
            if let vocabulary {
                if parts.allSatisfy({ $0.count == 1 || vocabulary.contains($0.lowercased()) }) { continue }
            } else if NLLanguageRecognizer.dominantLanguage(for: word) == .english {
                continue
            }
            // An app or personal name can precede an English label.
            if index == 0, englishScore >= 0.1, word.first?.isUppercase == true,
               englishTag(word, scheme: .nameType) != nil { continue }
            return false
        }
        return true
    }

    private static func isIdentifier(_ word: String) -> Bool {
        if word.contains(where: \.isNumber) || (word.count <= 6 && word == word.uppercased()) { return true }
        return word.contains(where: \.isLowercase) && word.dropFirst().contains(where: \.isUppercase)
    }

    static func isEnglishName(_ word: String) -> Bool {
        guard word.first?.isUppercase == true, let tag = englishTag(word, scheme: .nameType) else { return false }
        return [.placeName, .personalName, .organizationName].contains(tag)
    }

    private static func englishTag(_ word: String, scheme: NLTagScheme) -> NLTag? {
        let tagger = NLTagger(tagSchemes: [scheme])
        tagger.string = word
        tagger.setLanguage(.english, range: word.startIndex..<word.endIndex)
        return tagger.tag(at: word.startIndex, unit: .word, scheme: scheme).0
    }

    private static func hasEnglishForm(_ word: String, ambiguous: Bool) -> Bool {
        guard word.count > 3, word.allSatisfy(\.isLetter) else { return false }
        if ambiguous, let tag = englishTag(word, scheme: .lexicalClass),
           [.preposition, .conjunction, .pronoun, .determiner, .particle].contains(tag),
           NLEmbedding.wordEmbedding(for: .english)?.contains(word) == true { return true }
        guard let stem = englishTag(word, scheme: .lemma)?.rawValue.lowercased(), stem.count >= 3 else { return false }
        return word != stem && word.hasPrefix(stem)
    }

    private static func isChinese(_ text: String, dominant: NLLanguage?) -> Bool {
        let scalars = text.unicodeScalars
        if scalars.contains(where: isKana) { return false }
        if dominant == .simplifiedChinese || dominant == .traditionalChinese { return true }
        // In mixed text one Han character carries about one word, so "I love 北京"
        // stays English while Chinese with a few technical terms reads as Chinese.
        let han = scalars.filter { $0.properties.isIdeographic }.count
        guard han > 0 else { return false }
        let latinWords = text.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.count
        return han > latinWords
    }

    private static func isKana(_ scalar: Unicode.Scalar) -> Bool {
        (0x3040...0x30FF).contains(scalar.value) || (0x31F0...0x31FF).contains(scalar.value)
    }
}
