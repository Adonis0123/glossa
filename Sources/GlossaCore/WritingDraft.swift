import Foundation

public struct WritingDraft: Sendable, Equatable {
    public enum Piece: Sendable, Equatable {
        case text(String)
        case marker(String)

        var text: String { switch self { case .text(let text), .marker(let text): text } }
    }

    public var pieces: [Piece]

    public init(pieces: [Piece]) { self.pieces = pieces }

    public var text: String {
        pieces.map(\.text).joined()
    }
    public var hasMarkers: Bool { pieces.contains { if case .marker = $0 { true } else { false } } }
    public var chinese: [String] {
        pieces.compactMap { if case .text(let text) = $0, WritingText.hasChinese(text) { text } else { nil } }
    }

    public func replacingChinese(with translations: [String]) -> WritingDraft {
        var next = translations.makeIterator()
        return WritingDraft(pieces: pieces.map { piece in
            guard case .text(let text) = piece, WritingText.hasChinese(text), let translation = next.next() else { return piece }
            // WHY: The space next to an image belongs to the message, and engines trim it.
            let start = text.prefix { $0.isWhitespace }, end = text.reversed().prefix { $0.isWhitespace }.reversed()
            return .text(start + translation.trimmingCharacters(in: .whitespacesAndNewlines) + String(end))
        })
    }

    // WHY: One text for an engine that needs the whole message as context. Markers become numbered tokens it must keep.
    public var marked: String {
        var number = 0
        return pieces.map { piece in
            guard case .marker = piece else { return piece.text }
            number += 1
            return "[Image #\(number)]"
        }.joined()
    }

    // WHY: An engine may move or drop a marker. Nil then asks for each piece on its own.
    public func chinese(in translation: String) -> [String]? {
        let translated = WritingDraft(marking: translation)
        guard translated.pieces.count == pieces.count else { return nil }
        var result: [String] = [], number = 0
        for (piece, new) in zip(pieces, translated.pieces) {
            switch (piece, new) {
            case (.marker, .marker(let token)):
                number += 1
                guard token == "[Image #\(number)]" else { return nil }
            case (.text(let text), .text(let english)):
                guard english.contains(where: { !$0.isWhitespace }) || !WritingText.hasChinese(text) else { return nil }
                if WritingText.hasChinese(text) { result.append(english) }
            default: return nil
            }
        }
        return result
    }

    public init(marking text: String) {
        pieces = []
        var rest = text[...]
        while let marker = rest.firstMatch(of: #/\[(?:Image|Pasted text) #\d+[^\]\n]*\]/#) {
            if marker.range.lowerBound > rest.startIndex { pieces.append(.text(String(rest[..<marker.range.lowerBound]))) }
            pieces.append(.marker(String(marker.output)))
            rest = rest[marker.range.upperBound...]
        }
        if !rest.isEmpty { pieces.append(.text(String(rest))) }
    }

    public init?(terminalScreen screen: String) {
        var lines = screen.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            String(line.reversed().drop { $0.isWhitespace }.reversed())
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        guard let start = lines.lastIndex(where: { $0.firstMatch(of: #/^[❯›](\s|$)/#) != nil }),
              let prompt = lines[start].firstIndex(where: { $0 == "❯" || $0 == "›" }) else { return nil }
        let first = String(lines[start][lines[start].index(after: prompt)...].dropFirst())
        let end: Int, footer: Int
        if lines[start][prompt] == "❯" {
            // WHY: Claude Code draws its message box between two rules. A permission menu uses the same arrow without them.
            func isRule(_ line: String) -> Bool { line.hasPrefix("──────────") }
            guard start > 0, isRule(lines[start - 1]), let rule = lines[(start + 1)...].firstIndex(where: isRule) else { return nil }
            (end, footer) = (rule, rule + 1)
        } else {
            // WHY: Codex numbers its menu choices behind the same arrow. Its message box always has a status line below.
            guard first.firstMatch(of: #/^\d+\.\s/#) == nil,
                  let gap = lines[(start + 1)...].lastIndex(where: \.isEmpty),
                  lines[gap...].contains(where: { $0.contains(" · ") }) else { return nil }
            (end, footer) = (gap, gap)
        }
        // WHY: Agents indent the status lines below the box. A line at the edge is a shell prompt printed after the agent quit.
        guard lines[footer...].allSatisfy({ $0.isEmpty || $0.hasPrefix(" ") }) else { return nil }
        // WHY: A long message scrolls inside the box. Replacing the visible part would delete the rest.
        guard !lines[start..<end].contains(where: { $0.hasSuffix(" ↑") || $0.hasSuffix(" ↓") }) else { return nil }
        var rows = [first] + lines[(start + 1)..<end].map { line in String(line.drop { $0 == " " }) }
        while rows.count > 1, rows.last?.isEmpty == true { rows.removeLast() }
        let width = lines.map(Self.width).max() ?? 0
        var text = rows[0]
        for index in rows.indices.dropFirst() {
            text += Self.wraps(rows[index - 1], before: rows[index], width: width) ? Self.joint(rows[index - 1]) : "\n"
            text += rows[index]
        }
        self.init(marking: text)
    }

    // WHY: The agent breaks long lines itself, so the copied screen cannot tell a wrap from a new line.
    private static func wraps(_ line: String, before next: String, width: Int) -> Bool {
        guard !line.isEmpty, let head = next.first else { return false }
        let word = isWide(head) ? String(head) : String(next.prefix { !$0.isWhitespace && !isWide($0) })
        return Self.width(line) + Self.width(word) + 6 > width
    }

    private static func joint(_ line: String) -> String {
        // WHY: Only a word longer than the whole line is cut in the middle.
        guard let last = line.last, !isWide(last) || last.isLetter, line.contains(" ") else { return "" }
        return " "
    }

    private static func width(_ text: String) -> Int { text.reduce(0) { $0 + (isWide($1) ? 2 : 1) } }

    private static func isWide(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        return switch value {
        case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6,
             0x1F300...0x1FAFF: true
        default: false
        }
    }
}
