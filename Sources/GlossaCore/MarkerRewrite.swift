import Foundation

public enum DraftKey: Sendable {
    case left, right, up, clearAfter, deleteBefore, deleteAfter
    // WHY: To the end of the line and one step further, which does nothing at the end of the message.
    case pastLineEnd
}

// WHY: The keys and the screen of a terminal, so tests and probes run the same steps as the app.
@MainActor
public protocol DraftTerminal {
    // WHY: False when the keys were not sent, because the user switched windows or started to type.
    func press(_ key: DraftKey, _ times: Int) async -> Bool
    // WHY: False when the terminal did not take every part of the text.
    func paste(_ draft: WritingDraft) async -> Bool
    func screen() async -> String?
    func pause() async
}

// WHY: An attached image is lost for good once its marker is deleted, and a terminal hides spaces and reports its caret late.
// So every paste ends with a mark that was not on the screen before. Keys arrive in order, so once the mark shows up, all
// earlier keys are done and the caret is right behind it. Only text that is seen behind the mark is ever deleted.
@MainActor
public final class MarkerRewrite {
    private let terminal: any DraftTerminal
    private var marks: [Character]

    private init(_ terminal: any DraftTerminal, marks: [Character]) { (self.terminal, self.marks) = (terminal, marks) }

    public static func run(_ old: WritingDraft, as new: WritingDraft, in terminal: any DraftTerminal) async -> Bool {
        // WHY: The user may have typed since the message was read. A message taller than its box takes several screens.
        guard old.pieces.count == new.pieces.count, old != new, let before = await terminal.screen() else { return false }
        let now = if let draft = WritingDraft(terminalScreen: before) { draft } else { await PagedDraft.read(before, in: terminal) }
        guard now == old else { return false }
        let marks = "§¤¶‡†¬±µ".filter { !before.contains($0) && !new.text.contains($0) }
        guard marks.count > 2 else { return false }
        let rewrite = MarkerRewrite(terminal, marks: Array(marks))
        // WHY: More presses than needed do nothing at the start.
        guard await rewrite.press(.left, old.text.count + old.rowPresses + 20) else { return false }
        return old.keepsMarkersByName ? await rewrite.replaceAll(old, as: new) : await rewrite.replaceBetweenMarkers(old, as: new)
    }

    // WHY: A busy agent may still show the last mark. Taking turns keeps an old screen from proving anything.
    private func nextMark() -> Character {
        marks.append(marks.removeFirst())
        return marks[marks.count - 1]
    }

    // WHY: An agent reads about a thousand bytes at a time. A longer burst cuts one arrow key in two and types a stray letter.
    private func press(_ key: DraftKey, _ times: Int) async -> Bool {
        for start in stride(from: 0, to: times, by: 100) {
            if start > 0 { await terminal.pause() }
            guard await terminal.press(key, min(100, times - start)) else { return false }
        }
        return true
    }

    // WHY: The screen can be copied while it is half drawn. A value that is not the expected one counts only when it stays.
    private func read<Value: Equatable>(tries: Int = 40, expecting isExpected: (Value) -> Bool = { _ in true }, _ find: (String) -> Value?) async -> Value? {
        var last: Value?, same = 0
        for _ in 0..<tries {
            let value = await terminal.screen().flatMap(find)
            if let value, isExpected(value) { return value }
            same = value == last ? same + 1 : 1
            if let value, same >= 6 { return value }
            last = value
            await terminal.pause()
        }
        return nil
    }

    // WHY: The text without spaces on both sides of the caret.
    private struct Sides: Equatable { var before: String, after: String, isAtRowEnd = false }

    private func pasteWithMark(_ words: String, expecting isExpected: (Sides) -> Bool) async -> Sides? {
        let mark = nextMark()
        _ = await terminal.paste(WritingDraft(pieces: [.text(words + String(mark))]))
        return await read(expecting: isExpected) { screen in
            guard let sides = WritingDraft(terminalScreen: screen)?.text.split(separator: mark, omittingEmptySubsequences: false), sides.count == 2 else { return nil }
            return Sides(before: WritingText.plain(String(sides[0])), after: WritingText.plain(String(sides[1])), isAtRowEnd: sides[1].first == "\n")
        }
    }

    // WHY: Claude Code finds an image by the name in the text, as long as that name never leaves the box.
    private func replaceAll(_ old: WritingDraft, as new: WritingDraft) async -> Bool {
        let english = WritingText.plain(new.text), chinese = WritingText.plain(old.text), mark = String(nextMark())
        let isTaken = await terminal.paste(WritingDraft(pieces: new.pieces + [.text(mark)]))
        let isInFront = await read(expecting: { $0 }) { screen -> Bool? in
            let all = WritingText.plain(screen)
            guard all.contains(mark) else { return nil }
            // WHY: Both texts together can be taller than the box. The place where they meet stays visible, because the caret is there.
            // The start is out of sight then, so the terminal must have taken every part.
            guard let box = WritingDraft(terminalScreen: screen) else { return isTaken && all.contains(english.suffix(12) + mark + chinese.prefix(4)) }
            return isWritten(new, in: box, before: mark + chinese)
        }
        guard isInFront == true else {
            if isInFront != nil { _ = await press(.deleteBefore, 1) }
            return false
        }
        // WHY: The rule of the box right behind the mark proves that nothing is left, even when the start has scrolled away.
        func isAlone(_ screen: String) -> Bool? {
            let all = WritingText.plain(screen)
            return all.contains(mark + "───") && !all.contains(mark + "───↓") ? true : nil
        }
        guard await press(.clearAfter, old.rowPresses) else { return false }
        if await read(tries: 4, isAlone) == nil {
            // WHY: Clearing stops where a row wraps right behind the caret. Only old text is left there, so extra presses are safe.
            guard await press(.deleteAfter, old.text.count + 20), await read(isAlone) != nil else { return false }
        }
        guard await press(.deleteBefore, 1) else { return false }
        return await read(expecting: { $0 }) { screen -> Bool? in
            guard !screen.contains(mark) else { return nil }
            return WritingDraft(terminalScreen: screen).map { isWritten(new, in: $0, before: "") } ?? isTaken
        } == true
    }

    // WHY: A terminal may draw a few characters differently from the ones it was given, but never the name of an image.
    private func isWritten(_ new: WritingDraft, in box: WritingDraft, before rest: String) -> Bool {
        let all = WritingText.plain(box.text), text = WritingText.plain(new.text)
        func markers(_ text: String) -> [String] { text.matches(of: #/\[(?:Image|Pasted)[^\]]*\]/#).map { String($0.output) } }
        guard all.hasSuffix(rest) else { return false }
        let front = String(all.dropLast(rest.count))
        return abs(front.count - text.count) <= 2 && front.hasPrefix(text.prefix(12)) && front.hasSuffix(text.suffix(12)) && markers(front) == markers(text)
    }

    // WHY: Codex keeps the image in the marker itself, and a pasted name is only text. Change the words around it.
    private func replaceBetweenMarkers(_ old: WritingDraft, as new: WritingDraft) async -> Bool {
        guard let last = old.pieces.indices.last(where: { old.pieces[$0] != new.pieces[$0] }) else { return false }
        for index in old.pieces.indices.prefix(through: last) {
            guard case .text(let before) = old.pieces[index], case .text(let after) = new.pieces[index] else {
                guard await press(.right, 1) else { return false }
                continue
            }
            guard before != after else {
                guard await press(.right, before.count) else { return false }
                continue
            }
            let core = before.trimmingCharacters(in: .whitespacesAndNewlines), words = after.trimmingCharacters(in: .whitespacesAndNewlines)
            let start = before.prefix { $0.isWhitespace }.count
            let front = WritingText.plain(new.pieces[..<index].map(\.text).joined())
            let rest = WritingText.plain(old.pieces[(index + 1)...].map(\.text).joined())
            guard await press(.right, start),
                  await insert(words, front: front, back: WritingText.plain(core) + rest, startsRow: before.prefix(start).contains("\n")),
                  await delete(core, front: front + WritingText.plain(words), rest: rest),
                  await press(.right, before.count - start - core.count) else { return false }
        }
        return true
    }

    // WHY: A terminal hides the spaces at the end of a row, so the caret can stop too early. The mark shows where it is.
    private func insert(_ words: String, front: String, back: String, startsRow: Bool) async -> Bool {
        let english = WritingText.plain(words)
        func isGoal(_ box: Sides) -> Bool { box.before == front + english && box.after == back && !(startsRow && box.isAtRowEnd) }
        for _ in 0..<10 {
            guard let box = await pasteWithMark(words, expecting: isGoal) else { return false }
            if isGoal(box) { return await press(.deleteBefore, 1) }
            guard box.before.hasSuffix(english), await press(.deleteBefore, words.count + 1) else { return false }
            let passed = box.before.dropLast(english.count), gap = front.dropFirst(passed.count)
            guard front.hasPrefix(passed), gap + back == box.after, await press(.right, max(1, gap.prefix { $0 != "[" }.count)) else { return false }
        }
        return false
    }

    // WHY: Every visible character is really there, so deleting that many can never reach the image behind the text.
    // Hidden spaces then need another round.
    private func delete(_ core: String, front: String, rest: String) async -> Bool {
        var left = WritingText.plain(core)
        for _ in 0..<20 {
            func isKnown(_ box: Sides) -> Bool { box.before == front && box.after.hasSuffix(rest) && left.hasSuffix(box.after.dropLast(rest.count)) }
            guard await press(.deleteAfter, left.count), let box = await pasteWithMark("", expecting: isKnown), await press(.deleteBefore, 1),
                  isKnown(box) else { return false }
            left = String(box.after.dropLast(rest.count))
            if left.isEmpty { return true }
        }
        return false
    }
}
