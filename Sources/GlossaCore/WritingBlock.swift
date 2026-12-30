import Foundation

extension WritingText {
    /// Splits off the lines before the first and after the last line with Chinese, so an AI engine never rewrites or follows them.
    /// nil means the text has no such lines, or cannot be split safely, and goes out whole.
    public static func chineseBlock(of text: String) -> (before: String, block: String, after: String)? {
        // WHY: Typed brackets look like markers, and zero-width characters count as whitespace only in places.
        guard !text.unicodeScalars.contains(where: { "⟦⟧\u{200B}\u{FEFF}".unicodeScalars.contains($0) }),
              // WHY: Only LF and CRLF separate the lines below. Images are matched across the whole message.
              !text.contains(where: { $0.isNewline && $0 != "\n" && $0 != "\r\n" }), !WritingDraft(marking: text).hasMarkers, keepsEdgesWhenPasted(text) else { return nil }
        // WHY: Masked text keeps a code block on one line, so it is never cut in two.
        let writing = WritingText(text), lines = writing.masked.components(separatedBy: "\n")
        guard let first = lines.firstIndex(where: hasChinese), let last = lines.lastIndex(where: hasChinese) else { return nil }
        var restorer = Restorer(writing.literals)
        let head = restorer.add(lines[..<first].map { $0 + "\n" }.joined())
        let middle = restorer.add(lines[first...last].joined(separator: "\n"))
        let tail = restorer.add(lines[(last + 1)...].map { "\n" + $0 }.joined()) + restorer.finish()
        let block = middle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = middle.range(of: block, options: .literal) else { return nil }
        let before = head + middle[..<range.lowerBound], after = String(middle[range.upperBound...]) + tail, around = filledLines(before) + filledLines(after)
        // WHY: An accent behind a marker hides its bracket. Strings that only look equal would pass `==`.
        guard (before + block + after).unicodeScalars.elementsEqual(text.unicodeScalars),
              // WHY: A line that stands on both sides could not be told from a copied one.
              !around.isEmpty, !filledLines(block).contains(where: around.contains) else { return nil }
        return (before, block, after)
    }

    // WHY: The lines around the block must not make an empty, echoed or padded answer look complete.
    public static func accepts(_ answer: String, forBlock block: String, before: String, after: String) -> Bool {
        let lines = filledLines(answer), around = filledLines(before) + filledLines(after)
        // WHY: A bracket in a local line and one in the answer can form an image label together.
        guard answer.contains(where: { $0.isLetter || $0.isNumber }), !WritingDraft(marking: before + answer + after).hasMarkers,
              isComplete(answer, of: block), lines.count <= filledLines(block).count, !lines.contains(where: around.contains) else { return false }
        // WHY: A file name may hold Chinese. Any other Chinese was left untranslated. The longest goes first, since `@src` is part of `@src/用户.ts`.
        let prose = WritingText(block).literals.sorted { $0.count > $1.count }.reduce(answer) { $0.replacing($1, with: " ") }
        // WHY: A label the user quoted, as in 把按钮改成“提交”, may stay Chinese in an English sentence.
        let quoted = block.matches(of: #/[“"「『'‘]([^“”"「」『』'‘’\n]+)[”"」』'’]/#).map { String($0.output.1) }
        let rest = quoted.reduce(prose) { $0.replacing($1, with: " ") }
        return !plain(answer).contains(plain(block)) && !hasChinese(rest) && (rest == prose || rest.contains { $0.isASCII && $0.isLetter })
    }

    /// Without whitespace, so a copied line counts as copied when only its spacing differs.
    private static func filledLines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { plain(String($0)) }.filter { !$0.isEmpty }
    }

    // WHY: `WritingDraft.replacingChinese` trims by one definition of whitespace and restores by the other.
    private static func keepsEdgesWhenPasted(_ text: String) -> Bool {
        let core = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let pasted = text.prefix { $0.isWhitespace } + core + String(text.reversed().prefix { $0.isWhitespace }.reversed())
        return pasted.unicodeScalars.elementsEqual(text.unicodeScalars)
    }
}
