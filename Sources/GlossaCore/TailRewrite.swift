import Foundation

// WHY: Everything up to the first changed line stays as it is. The new text goes in front of the old one, and the old text is
// cleared only after both were seen together. So the box never loses a word, and an image never leaves it: Claude Code finds
// an image by its name in the text and drops it for good once the name is gone.
@MainActor
public enum TailRewrite {
    public enum Result: Sendable { case written, untouched, failed }

    private struct View: Equatable { var text: String, isStart: Bool, isEnd: Bool }
    private enum Landing { case shown, folded, missing }

    public static func run(_ old: WritingDraft, as new: WritingDraft, in terminal: any DraftTerminal) async -> Result {
        let before = old.text.components(separatedBy: "\n"), after = new.text.components(separatedBy: "\n")
        // WHY: At least one line changes on both sides, so the caret never steps below the message and into the history.
        let kept = min(zip(before, after).prefix { $0 == $1 }.count, before.count - 1, after.count - 1)
        let front = words(before[..<kept]), rest = words(before[kept...]), goal = words(after[kept...])
        guard old != new, !goal.isEmpty, !rest.isEmpty else { return .untouched }
        // WHY: The line break keeps the caret at the start of a row. Clearing stops for good where a full row wraps behind the caret.
        let tail = WritingDraft(marking: after[kept...].joined(separator: "\n") + "\n"), keptRows = old.rowCount(ofFirst: kept)
        // WHY: More presses than needed do nothing at the start.
        guard await terminal.press(.rowUp, old.rowPresses), await terminal.press(.down, keptRows) else { return .untouched }

        var landing = Landing.folded, pasted = ""
        // WHY: Claude Code folds a long paste and shows it in full when the same text comes again. Older versions only fold, so
        // they get it in parts. Codex folds by length alone.
        for parts in old.keepsMarkersByName ? [[tail.text], tail.pasteParts()] : [tail.pasteParts(maxBreaks: .max)] where landing == .folded {
            (landing, pasted) = (.shown, "")
            // WHY: A clipboard manager can take a part before the terminal does. So each one is seen before the next one follows.
            for part in parts where landing == .shown {
                guard await terminal.paste([part]) else { return await takeBack(from: old, front: before[..<kept].joined(), in: terminal) }
                pasted += words([part])
                landing = await land(on: front + pasted, before: rest, tail: part, in: terminal)
            }
            if landing != .shown {
                let result = await takeBack(from: old, front: before[..<kept].joined(), in: terminal)
                guard result == .untouched, landing == .folded else { return result }
            }
        }
        guard landing == .shown else { return .untouched }
        guard await terminal.press(.clearAfter, old.rowPresses - keptRows * 2), await terminal.press(.deleteBefore, 1) else { return .failed }
        let isDone = await settled(in: terminal) { view, _ in
            view.isEnd && (view.isStart ? view.text == front + goal : (front + goal).hasSuffix(view.text)) ? true : nil
        }
        return isDone == true ? .written : .failed
    }

    private static func land(on text: String, before rest: String, tail: String, in terminal: any DraftTerminal) async -> Landing {
        var isExpanded = false
        while true {
            let landing = await settled(in: terminal) { view, screen -> Landing? in
                if meets(view, text, rest) { return .shown }
                let offersMore = screen.split(separator: "\n").suffix(6).contains { $0.contains("paste again to expand") }
                return offersMore && !isExpanded ? .folded : nil
            }
            guard landing == .folded, await terminal.paste([tail]) else {
                guard landing == nil, let screen = await terminal.screen(), !isExpanded else { return landing ?? .missing }
                return screen.contains("[Pasted text #") ? .folded : .missing
            }
            isExpanded = true
        }
    }

    // WHY: The screen can be copied while it is half drawn, so a view that is not the expected one counts only when it stays.
    private static func settled<Value>(in terminal: any DraftTerminal, _ find: (View, String) -> Value?) async -> Value? {
        var last: View?, same = 0
        // WHY: Two views that take turns never stay, and the user is waiting for the keyboard.
        for _ in 0..<60 where same < 12 {
            let screen = await terminal.screen(), view = screen.flatMap(view(of:))
            if let screen, let view, let value = find(view, screen) { return value }
            same = view == last ? same + 1 : 0
            last = view
            await terminal.pause()
        }
        return nil
    }

    // WHY: The caret is right behind whatever was pasted. Hidden spaces need another round, and every sign that is counted is
    // really there, so this can never reach the text in front.
    private static func takeBack(from old: WritingDraft, front: String, in terminal: any DraftTerminal) async -> Result {
        // WHY: An image or a folded paste is one step for the caret, however long its name is.
        func cells(_ text: String) -> [String] {
            WritingDraft(marking: text).pieces.flatMap { if case .marker(let name) = $0 { [name] } else { WritingText.plain($0.text).map(String.init) } }
        }
        let head = cells(front), message = cells(old.text), rest = Array(message.dropFirst(head.count))
        var deletedFrom: [String]?
        for _ in 0..<8 {
            // WHY: An agent may still show the box from before the last keys. Counting there again would delete too much, so the box
            // must have changed since and then stay.
            var box: [String]?, same = 0
            for _ in 0..<60 where same < 3 {
                let now = await terminal.screen().flatMap(WritingDraft.init(terminalScreen:)).map { cells($0.text) }
                same = now != nil && now != deletedFrom && now == box ? same + 1 : 0
                box = now
                await terminal.pause()
            }
            guard same >= 3, let box else { return .failed }
            if box == message { return .untouched }
            guard box.count > message.count, box.starts(with: head), box.suffix(rest.count) == rest[...] else { return .failed }
            guard await terminal.press(.deleteBefore, box.count - message.count) else { return .failed }
            deletedFrom = box
        }
        return .failed
    }

    private static func view(of screen: String) -> View? {
        if let box = WritingDraft(terminalScreen: screen) { return View(text: words([box.text]), isStart: true, isEnd: true) }
        return (WritingDraft.page(ofTerminalScreen: screen) ?? WritingDraft.codexPage(ofTerminalScreen: screen)).map {
            View(text: words($0.rows), isStart: $0.above == 0, isEnd: $0.below == 0)
        }
    }

    // WHY: A message taller than its box shows only the rows around the caret, which is where the two texts meet.
    private static func meets(_ view: View, _ text: String, _ rest: String) -> Bool {
        view.text.ranges(of: rest.prefix(3)).contains { place in
            let above = view.text[..<place.lowerBound], below = view.text[place.lowerBound...]
            return !above.isEmpty && (view.isStart ? text == above : text.hasSuffix(above)) && (view.isEnd ? rest == below : rest.hasPrefix(below))
        }
    }

    /// Whether the screen still shows the message, or the part of it that fits its box.
    public static func shows(_ draft: WritingDraft, _ screen: String) -> Bool {
        guard let view = view(of: screen), !view.text.isEmpty else { return false }
        let text = words([draft.text])
        return view.isStart && view.isEnd ? view.text == text : text.contains(view.text)
    }
    public static func isMessageBox(_ screen: String) -> Bool { view(of: screen) != nil }

    // WHY: A terminal wraps rows and may draw a sign differently from the one it was given, but never a letter. The signs of an
    // image marker count as well: without them it is only text, and the image is gone.
    private static func words(_ lines: some Sequence<String>) -> String {
        lines.map { $0.filter { $0.isLetter || $0.isNumber || "[]#".contains($0) } }.joined()
    }
}
