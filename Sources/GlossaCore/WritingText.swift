import Foundation

public struct WritingText: Sendable, Equatable {
    public let masked: String
    package let literals: [String]

    public init(_ text: String) {
        let source = text as NSString
        var masked = "", literals = [String](), end = 0
        // WHY: A source that already holds a marker would be restored as somebody else's literal.
        let matches = text.contains("⟦") ? [] : Self.pattern.matches(in: text, range: NSRange(location: 0, length: source.length))
        for match in matches {
            masked += source.substring(with: NSRange(location: end, length: match.range.location - end)) + Self.marker(literals.count)
            literals.append(source.substring(with: match.range))
            end = NSMaxRange(match.range)
        }
        self.masked = masked + source.substring(from: end)
        self.literals = literals
    }

    public static func hasChinese(_ text: String) -> Bool {
        !text.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) }
            && text.unicodeScalars.contains { $0.properties.isIdeographic }
    }

    // WHY: Editors report paragraph breaks and trailing lines differently from the text that was pasted.
    public static func plain(_ text: String) -> String { text.filter { !$0.isWhitespace && $0 != "\u{200B}" } }

    public static func isComplete(_ translation: String, of original: String) -> Bool {
        guard translation.contains(where: { !$0.isWhitespace }), !translation.contains("⟦"), !translation.contains("⟧") else {
            return false
        }
        let literals = WritingText(original).literals
        return Set(literals).allSatisfy { literal in
            translation.components(separatedBy: literal).count == original.components(separatedBy: literal).count
        }
    }

    static func marker(_ index: Int) -> String { "⟦\(index)⟧" }

    // WHY: A bare path needs a file extension because Chinese prose uses a slash for “or”, as in 每天/每周.
    private static let pattern = try! NSRegularExpression(pattern: [
        #"```[\s\S]*?```"#,
        #"`[^`\n]+`"#,
        #"https?://[^\s，。；、！？）】」]+"#,
        #"\[(?:(?:Image|Pasted text) #\d+[^\]\n]*|Pasted Content \d+ chars)\](?: #\d+)?"#,
        #"(?<![^\s，。；：、（(])@[^\s，。；、！？）】」@]+"#,
        #"(?<![^\s，。；：、（(])(?:~|\.{1,2})?/?(?:[^\s/，。；：、（）()]+/)+[^\s/，。；：、（）()]*\.[A-Za-z0-9]{1,8}(?![A-Za-z0-9])"#,
        #"(?<![^\s，。；：、（(])[/$][A-Za-z][A-Za-z0-9_:\-]*+(?![/.]\S)"#,
    ].joined(separator: "|"))

    struct Restorer {
        let literals: [String]
        private var held = ""
        private var used = Set<Int>()

        init(_ literals: [String]) { self.literals = literals }

        mutating func add(_ piece: String) -> String {
            held += piece
            var ready = ""
            while let open = held.firstIndex(of: "⟦") {
                guard let close = held[open...].firstIndex(of: "⟧") else {
                    ready += held[..<open]
                    held = String(held[open...])
                    return ready
                }
                let number = Int(held[held.index(after: open)..<close].trimmingCharacters(in: .whitespaces))
                ready += held[..<open]
                // WHY: A repeated marker stays visible, so the finished text fails the completeness check.
                if let number, literals.indices.contains(number), used.insert(number).inserted { ready += literals[number] }
                else { ready += held[open...close] }
                held = String(held[held.index(after: close)...])
            }
            defer { held = "" }
            return ready + held
        }

        mutating func finish() -> String {
            defer { held = "" }
            return held
        }
    }
}

package struct WritingEngine: TranslationEngine {
    let base: any TranslationEngine
    package var kind: EngineKind { base.kind }
    package var displayName: String { base.displayName }

    package init(_ base: any TranslationEngine) { self.base = base }

    package func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
        let text = WritingText(request.text)
        // WHY: Sentence engines rewrite line breaks. An AI engine keeps them and needs the whole text as context.
        let lines = kind.isAI ? [text.masked] : text.masked.components(separatedBy: "\n")
        return AsyncThrowingStream { output in
            let task = Task {
                do {
                    var restorer = WritingText.Restorer(text.literals)
                    // WHY: Translator drops blank pieces before the first word. Leading line breaks travel with it.
                    var opening: String? = ""
                    func send(_ piece: String) {
                        guard let start = opening else { output.yield(piece); return }
                        opening = start + piece
                        guard piece.contains(where: { !$0.isWhitespace }) else { return }
                        output.yield(start + piece)
                        opening = nil
                    }
                    for (index, line) in lines.enumerated() {
                        if index > 0 { send("\n") }
                        guard line.contains(where: { !$0.isWhitespace }), WritingText.hasChinese(line) else {
                            send(restorer.add(line))
                            continue
                        }
                        var part = request
                        if part.text != line { part.text = line }
                        part.source = part.source ?? TargetLanguageRule.chinese
                        part.isWriting = true
                        for try await piece in base.translate(part) {
                            let ready = restorer.add(piece)
                            if !ready.isEmpty { send(ready) }
                        }
                        try Task.checkCancellation()
                    }
                    let rest = restorer.finish()
                    if !rest.isEmpty { send(rest) }
                    output.finish()
                } catch { output.finish(throwing: error) }
            }
            output.onTermination = { _ in task.cancel() }
        }
    }
}
