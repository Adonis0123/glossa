import Foundation

public struct WritingDraft: Sendable, Equatable {
    public enum Piece: Sendable, Equatable {
        case text(String)
        case marker(String)

        package var text: String { switch self { case .text(let text), .marker(let text): text } }
    }

    public var pieces: [Piece]
    // WHY: The text drops blank lines at the end, but clearing the box has to go through them too.
    private var rows = 1
    // WHY: Claude Code connects an image to its name in the text. Codex connects it to one marker, which a paste cannot replace.
    public private(set) var keepsMarkersByName = false

    public init(pieces: [Piece]) { self.pieces = pieces }

    // WHY: One press clears a row and the next joins it to the row above.
    public var rowPresses: Int { rows * 2 + 2 }
    public func isSame(as other: WritingDraft) -> Bool { WritingText.plain(text) == WritingText.plain(other.text) }

    // WHY: Claude Code folds a paste of more than three lines or 800 characters into a marker, which hides the English.
    public var pasteParts: [String] {
        var parts = [""], breaks = 0
        for character in text {
            if breaks == 2 || (parts[parts.count - 1].count >= 600 && character.isWhitespace) || parts[parts.count - 1].count >= 780 {
                parts.append("")
                breaks = 0
            }
            parts[parts.count - 1].append(character)
            if character.isNewline { breaks += 1 }
        }
        return parts
    }

    public enum Outcome: Sendable { case landed, untouched, partial, mixed, missing }

    // WHY: Only the box after the paste can tell whether the old message is gone.
    public func outcome(from old: WritingDraft, to new: WritingDraft) -> Outcome {
        // WHY: Agents fold a long paste into a marker.
        guard !hasMarkers else { return .landed }
        let box = WritingText.plain(text), before = WritingText.plain(old.text), after = WritingText.plain(new.text)
        if box == before { return .untouched }
        func isLeftover(_ text: String) -> Bool {
            text.count > 2 && (before.contains(text)
                || text.commonPrefix(with: before).count + String(text.reversed()).commonPrefix(with: String(before.reversed())).count >= text.count)
        }
        // WHY: Any other extra text is something the user typed meanwhile, and must stay.
        if let range = box.range(of: after) { return isLeftover(box.replacingCharacters(in: range, with: "")) ? .mixed : .landed }
        // WHY: A long text is pasted in parts, and a later part may not have arrived.
        if !box.isEmpty, after.hasPrefix(box) { return .partial }
        // WHY: A terminal may draw a few characters differently from the ones it was given.
        if abs(box.count - after.count) <= 2, box.hasPrefix(after.prefix(12)), box.hasSuffix(after.suffix(12)) { return .landed }
        return isLeftover(box) || box.contains(after.prefix(6)) ? .mixed : .missing
    }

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
        while let marker = rest.firstMatch(of: #/\[(?:(?:Image|Pasted text) #\d+[^\]\n]*|Pasted Content \d+ chars)\](?: #\d+)?/#) {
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
            // WHY: The upper rule can carry a label, as in “─── History 8/9 ───” or a long session name.
            // An arrow there means that part of the message has scrolled away.
            guard start > 0, lines[start - 1].hasPrefix("───") || lines[start - 1].hasSuffix(" ─"), !lines[start - 1].contains("↑"),
                  let rule = lines[(start + 1)...].firstIndex(where: isRule) else { return nil }
            (end, footer) = (rule, rule + 1)
        } else {
            // WHY: Codex numbers its menu choices behind the same arrow. Its message box always has a status line below.
            // Without a background colour the box sits between two rules instead of blank lines.
            func isMenu(_ text: String) -> Bool { text.contains("enter") && text.contains("esc") }
            let gap = lines[(start + 1)...].lastIndex(where: { $0.isEmpty || $0.hasPrefix("──────────") })
            let status = gap.map { lines[$0...].joined(separator: "\n").lowercased() } ?? ""
            // WHY: A last paragraph of the message can hold the same dot. An image there would be taken for the status line.
            if let gap, ["·", "tab to queue", "? for shortcuts", "context left"].contains(where: status.contains), !status.contains("[image #") {
                guard first.firstMatch(of: #/^\d+\.\s/#) == nil || !isMenu(status) else { return nil }
                (end, footer) = (gap, lines[gap].isEmpty ? gap : gap + 1)
            } else {
                // WHY: A tall message pushes the status line off the screen. Then nothing but its rows may follow, and a
                // list that explains its keys is a menu.
                end = lines.last?.hasPrefix("──────────") == true ? lines.count - 1 : lines.count
                guard end - start >= 8, Self.isBoxEdge(lines[..<start].last), lines[(start + 1)..<end].allSatisfy({ $0.isEmpty || $0.hasPrefix("  ") }),
                      first.firstMatch(of: #/^\d+\.\s/#) == nil, !isMenu(lines[start..<end].joined(separator: "\n").lowercased()) else { return nil }
                footer = lines.count
            }
        }
        // WHY: Agents indent the status lines below the box. A line at the edge is a shell prompt printed after the agent quit.
        guard lines[footer...].allSatisfy({ $0.isEmpty || $0.hasPrefix(" ") }) else { return nil }
        // WHY: A long message scrolls inside the box. Replacing the visible part would delete the rest.
        let isClaude = lines[start][prompt] == "❯"
        guard !lines[start..<end].contains(where: { $0.hasSuffix(" ↑") || $0.hasSuffix(" ↓") }) else { return nil }
        // WHY: Codex puts its arrow right behind a row that fills the box.
        guard isClaude || ![lines[start], lines[end - 1]].contains(where: { $0.hasSuffix("↑") || $0.hasSuffix("↓") }) else { return nil }
        let rows = [first] + lines[(start + 1)..<end].map { line in String(line.hasPrefix("  ") ? line.dropFirst(2) : line.drop { $0 == " " }) }
        // WHY: Without a status line or a rule only the padding of the rows shows how wide the box is.
        let padded = footer == lines.count ? screen.split(separator: "\n").map { Self.width(String($0)) }.max() ?? 0 : 0
        self.init(rows: rows, width: max(padded, lines.map(Self.width).max() ?? 0) - 4, isClaude: isClaude)
        // WHY: Words around an image are replaced piece by piece and checked on one screen. A box that already fills the
        // screen starts to scroll when the English is longer, and then nothing can be checked.
        if footer == lines.count, !isClaude, hasMarkers { return nil }
        // WHY: Blank rows at the end look like the space below such a box. Clearing takes a key for each, and spare keys do nothing.
        if footer == lines.count, !isClaude { self.rows += rows.count }
    }

    init(rows all: [String], width: Int, isClaude: Bool = true) {
        var rows = all
        while rows.count > 1, rows.last?.isEmpty == true { rows.removeLast() }
        var text = rows[0]
        for index in rows.indices.dropFirst() { text += (isClaude ? Self.joint : Self.codexJoint)(text, rows[index - 1], rows[index], width) + rows[index] }
        self.init(marking: text)
        self.rows = all.count
        self.keepsMarkersByName = isClaude
    }

    // WHY: The visible rows of a Claude Code message that is taller than its box. The rules say how many rows are hidden.
    struct Page: Equatable {
        var rows: [String], above = 0, below = 0, width = 0
        var total: Int { above + rows.count + below }
    }

    // WHY: Codex only marks the first and the last visible row with an arrow, so "above" and "below" say whether rows are
    // hidden, not how many. A scrolled box reaches the bottom of the screen and hides the status line.
    static func codexPage(ofTerminalScreen screen: String) -> Page? {
        var lines = screen.split(separator: "\n", omittingEmptySubsequences: false).map { String($0.reversed().drop { $0.isWhitespace }.reversed()) }
        while lines.last?.isEmpty == true { lines.removeLast() }
        let edge = lines.map(Self.width).max() ?? 0, width = edge - 4
        if let last = lines.last, last.count >= 10, last.allSatisfy({ $0 == "─" }) { lines.removeLast() }
        guard let start = lines.lastIndex(where: { $0.firstMatch(of: #/^›(\s|$)/#) != nil }), lines.count - start > 2, isBoxEdge(lines[..<start].last),
              lines[(start + 1)...].allSatisfy({ $0.isEmpty || $0.hasPrefix("  ") }) else { return nil }
        var rows = lines[start...].map { String($0.dropFirst(2)) }
        // WHY: The arrow stands in the last column. An arrow the user typed ends its row earlier.
        func takeArrow(_ arrow: Character, at index: Int) -> Int {
            guard rows[index].last == arrow, Self.width(rows[index]) + 2 == edge else { return 0 }
            rows[index] = String(rows[index].dropLast().reversed().drop { $0.isWhitespace }.reversed())
            return 1
        }
        let above = takeArrow("↑", at: 0), below = takeArrow("↓", at: rows.count - 1)
        return above + below > 0 ? Page(rows: rows, above: above, below: below, width: width) : nil
    }

    // WHY: Printed text that only looks like a message box has other text right above it.
    static func isBoxEdge(_ line: String?) -> Bool { line.map { $0.isEmpty || $0.count >= 10 && $0.allSatisfy { $0 == "─" } } ?? false }

    static func page(ofTerminalScreen screen: String) -> Page? {
        var lines = screen.split(separator: "\n", omittingEmptySubsequences: false).map { String($0.reversed().drop { $0.isWhitespace }.reversed()) }
        while lines.last?.isEmpty == true { lines.removeLast() }
        func hidden(_ line: String, _ arrow: String) -> Int? {
            if line.count >= 10, line.allSatisfy({ $0 == "─" }) { return 0 }
            return (try? Regex("^─── \(arrow) (\\d+) more ─+$").wholeMatch(in: line)).flatMap { Int($0.output[1].substring ?? "") }
        }
        guard let end = lines.lastIndex(where: { hidden($0, "↓") != nil }), let below = hidden(lines[end], "↓"),
              lines[(end + 1)...].allSatisfy({ $0.isEmpty || $0.hasPrefix(" ") }),
              let start = lines[..<end].lastIndex(where: { $0.hasPrefix("───") }), let above = hidden(lines[start], "↑"),
              above + below > 0, end - start > 1 else { return nil }
        var rows = Array(lines[(start + 1)..<end])
        guard rows[0].hasPrefix("❯") == (above == 0), rows.dropFirst().allSatisfy({ $0.isEmpty || $0.hasPrefix("  ") }) else { return nil }
        rows = rows.map { String($0.dropFirst(2)) }
        return Page(rows: rows, above: above, below: below, width: (lines.map(Self.width).max() ?? 0) - 4)
    }

    // WHY: The agent breaks long lines itself, so the copied screen cannot tell a wrap from a new line. It moves everything up to
    // the next space to a new row, and cuts only what is longer than a whole row, such as a URL or Chinese without spaces.
    private static func joint(_ text: String, _ line: String, _ next: String, _ width: Int) -> String {
        guard !line.isEmpty, let head = next.first, head != " " else { return "\n" }
        let row = Self.width(line), word = Self.width(String(next.prefix { $0 != " " }))
        let tail = Self.width(String(text.reversed().prefix { !$0.isWhitespace }))
        if row + (isWide(head) ? 2 : 1) > width, tail + word > width { return "" }
        return row + 1 + word > width ? " " : "\n"
    }

    // WHY: Codex also breaks between Chinese characters, where Chinese meets English, and after a slash.
    private static func codexJoint(_ text: String, _ line: String, _ next: String, _ width: Int) -> String {
        guard let last = line.last, let head = next.first, head != " " else { return "\n" }
        func isWord(_ character: Character) -> Bool { !character.isWhitespace && character != "/" && !isWide(character) }
        let row = Self.width(line), word = Self.width(String(next.prefix(while: isWord)))
        if !isWide(last), !isWide(head), row >= width, Self.width(String(text.reversed().prefix(while: isWord))) + word > width { return "" }
        let isTight = isWide(last) && isWide(head) || last == "/" || [last, head].contains { isWide($0) && !$0.isLetter }
        return row + (isTight ? 0 : 1) + max(word, isWide(head) ? 2 : 1) > width ? isTight ? "" : " " : "\n"
    }

    private static func width(_ text: String) -> Int { text.reduce(0) { $0 + (isWide($1) ? 2 : 1) } }

    private static func isWide(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        if character.unicodeScalars.contains(where: { $0.value == 0xFE0F || $0.properties.isEmojiPresentation }) { return true }
        return switch value {
        case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6,
             0x1F300...0x1FAFF, 0x20000...0x3FFFD: true
        default: false
        }
    }
}
