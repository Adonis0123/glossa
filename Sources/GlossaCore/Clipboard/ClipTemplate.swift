import Foundation

// WHY: Text with `{{name}}` blanks. Filling them is plain substitution, so it works offline and never changes the saved item.
public struct ClipTemplate: Sendable, Equatable {
    public let text: String
    // WHY: Each name once, in reading order.
    public let variables: [String]

    public init(_ text: String) {
        self.text = text
        var names: [String] = []
        for blank in Self.blanks(in: text) where !names.contains(blank.name) { names.append(blank.name) }
        variables = names
    }

    // WHY: A name missing from `values` stays as written. An empty value is a choice and removes the blank.
    public func filled(with values: [String: String]) -> String {
        var result = ""
        var rest = text.startIndex
        for blank in Self.blanks(in: text) {
            guard let value = values[blank.name] else { continue }
            result += text[rest..<blank.range.lowerBound] + value
            rest = blank.range.upperBound
        }
        return result + text[rest...]
    }

    private static func blanks(in text: String) -> [(name: String, range: Range<String.Index>)] {
        text.matches(of: /\{\{([^{}]+)\}\}/).compactMap { match in
            let start = match.range.lowerBound
            // WHY: `${{ x }}` is a GitHub expression and `{{{x}}}` is raw output in a page template.
            if start > text.startIndex, "${".contains(text[text.index(before: start)]) { return nil }
            let name = match.output.1.trimmingCharacters(in: .whitespaces)
            guard let first = name.first, first.isLetter || first.isNumber || first == "_",
                  !name.contains(where: { $0.isNewline || code.contains($0) }) else { return nil }
            return (name, match.range)
        }
    }

    // WHY: These appear in code such as `{{ color: 'red' }}`, `{{ price | round }}` or `{{ t("key") }}`, not in a name.
    private static let code: Set<Character> = ["\"", "'", "`", ":", ";", "=", "|", "$", "<", ">", "(", ")", "[", "]", "\\"]
}
