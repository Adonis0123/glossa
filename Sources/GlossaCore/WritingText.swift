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
        let han = text.unicodeScalars.count { $0.properties.isIdeographic }
        // WHY: Japanese writes kana right next to kanji. Kana standing alone is quoted, or part of a face such as ¯\_(ツ)_/¯.
        return han > 0 && han >= text.unicodeScalars.count { (0x3041...0x30FA).contains($0.value) }
            && !text.contains(#/\p{Ideographic}[\u3041-\u30FA]|[\u3041-\u30FA]\p{Ideographic}/#)
    }

    // WHY: Editors report paragraph breaks and trailing lines differently from the text that was pasted.
    public static func plain(_ text: String) -> String { text.filter { !$0.isWhitespace && $0 != "\u{200B}" && $0 != "\u{FEFF}" } }

    public static func isComplete(_ translation: String, of original: String) -> Bool {
        guard translation.contains(where: { !$0.isWhitespace }), !translation.contains("⟦"), !translation.contains("⟧") else {
            return false
        }
        let literals = WritingText(original).literals
        return Set(literals).allSatisfy { literal in
            translation.components(separatedBy: literal).count == original.components(separatedBy: literal).count
                && glued(literal, in: translation) <= glued(literal, in: original)
        }
    }

    // WHY: A message can hold Chinese only in file names. There is nothing to translate then.
    public static func hasProse(_ text: String) -> Bool { hasChinese(Self(text).masked) }

    // WHY: “/clearThen start again” holds /clear and /fix-all holds /fix, but neither names the same command.
    private static func glued(_ literal: String, in text: String) -> Int {
        func isWord(_ character: Character?) -> Bool { character.map { $0.isASCII && ($0.isLetter || $0.isNumber) } ?? false }
        return text.ranges(of: literal).count { range in
            let previous = text[..<range.lowerBound].last
            let goesOn = isWord(text[range.upperBound...].drop { "-_:/.$@".contains($0) }.first)
            return (isWord(literal.last) || "/_-:".contains(literal.suffix(1))) && goesOn
                || (isWord(literal.first) || "/$@".contains(literal.prefix(1))) && (isWord(previous) || previous.map { "-_/.$@~".contains($0) } == true)
        }
    }

    // WHY: Editors change quotes, dashes and Markdown in a paste, but never the words.
    public static func words(_ text: String) -> String { text.filter { $0.isLetter || $0.isNumber } }

    static func marker(_ index: Int) -> String { "⟦\(index)⟧" }

    // WHY: A bare path needs a file extension because Chinese prose uses a slash for “or”, as in 每天/每周.
    // WHY: Chinese is often written right up to code, as in 改一下src/a.ts. The Chinese there is prose and must be translated.
    private static let edge = #"(?<![^\s，。；：、（(“”「」《》【】"'\p{Han}])"#
    private static let stop = #"\s/，。；：、（）()“”「」《》【】`"#
    private static let pattern = try! NSRegularExpression(pattern: [
        #"```[\s\S]*?```"#,
        #"`[^`\n]+`"#,
        #"https?://[A-Za-z0-9.\-]+\.[A-Za-z]{2,}(?::\d+)?(?=[^\x00-\x7F])"#,
        #"https?://[^\s，。；：、！？）】」]+"#,
        #"\[(?:(?:Image|Pasted text) #\d+[^\]\n]*|Pasted Content \d+ chars)\](?: #\d+)?"#,
        #"(?<![^\s，。；：、（(\p{Han}])@(?:[A-Za-z0-9_\-]+(?=\p{Han}[^/.]*(?:[\s，。；、！？]|$))|[A-Za-z0-9_.\-]+(?:/[A-Za-z0-9_.\-]+)*\.[A-Za-z]{1,8}(?=\p{Han}[^/.]*(?:[\s，。；、！？]|$)))"#,
        #"(?<![^\s，。；：、（(\p{Han}])@(?!\p{Han}{5}[^\s/.]*(?:[，。；、！？\n]|$))[^\s，。；、！？）】」@]+"#,
        // WHY: A path from the root or the home folder is one even when its name ends in a number, as in /tmp/备份.001.
        #"(?<![^\s，。；：、（(])(?:~|\.{1,2})?/(?:[^\s/，。；：、（）()`]+/)+[^\s/，。；：、（）()`]*\.[A-Za-z0-9]{1,8}(?:\.\d{1,8})*(?![A-Za-z0-9])"#,
        edge + #"(?!\p{Han}+(?!(?:[A-Z]|[vV]?\d+)/)[@A-Za-z0-9_.~\-]+/)(?!\p{Han}+~?/(?:Users|home|tmp|var|etc|opt|usr|private|Volumes)/)(?:~|\.{1,2})?/?(?:(?:[^"# + stop + #"]+/)+[^"# + stop + #"]*\.(?=\d*[A-Za-z])[A-Za-z0-9]{1,8}(?:\.\d{1,8})*|(?:[^"# + stop + #"\p{Han}]+/)+[^"# + stop + #"\p{Han}]*\.[A-Za-z0-9]{1,8})(?![A-Za-z0-9])"#,
        edge + #"(?:~|\.{1,2})?(?:/[A-Za-z0-9_.\-]+){2,}/?(?![A-Za-z0-9])"#,
        edge + #"[/$][A-Za-z][A-Za-z0-9_:\-]*+(?![/.][^\s，。])"#,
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
                        var part = request, line = line
                        if !kind.isAI {
                            // WHY: Sentence engines drop an indent and glue a marker to the word next to it.
                            let indent = line.prefix { $0.isWhitespace }
                            send(String(indent))
                            line = String(line.dropFirst(indent.count))
                                .replacingOccurrences(of: #"(?<=\p{L})(?=⟦)|(?<=⟧)(?=\p{Han})"#, with: " ", options: .regularExpression)
                        }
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
