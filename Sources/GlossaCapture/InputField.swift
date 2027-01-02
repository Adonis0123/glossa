import AppKit
import ApplicationServices
import Foundation
import GlossaCore

public enum WriteRoute: Sendable, Equatable {
    case ignore
    case compose(pastes: Bool)
    case replace(String, wholeField: Bool)
}

public struct Replacement: @unchecked Sendable {
    // WHY: AXUIElement is an immutable reference that can cross threads.
    let element: AXUIElement
    public let id = UUID()
    public let original: String
    let translation: String
    private let before: String?
    private let replaced: String
    let wholeField: Bool
    // WHY: Editors drop Markdown and change quotes in a paste. Only the text they made of it tells their changes from the user's.
    public var landing: Landing?

    public struct Landing: Sendable, Equatable {
        public let text: String
        let value: String
    }

    // WHY: Another engine's answer replaces the first translation, not the Chinese.
    public init(_ original: String, with translation: String, in field: InputField, wholeField: Bool, replacing replaced: String? = nil) {
        element = field.element
        self.original = original
        self.translation = translation
        before = field.facts.value
        self.replaced = replaced ?? original
        self.wholeField = wholeField
    }

    // WHY: Another device or dictation may change the field too. Only the words of the translation count as the paste.
    public func landing(in facts: InputField.Facts) -> Landing? {
        guard let now = facts.value, let before, now != before, let text = wholeField ? now : Self.changed(replaced, in: before, now: now),
              WritingText.words(text) == WritingText.words(translation) else { return nil }
        return Landing(text: text, value: now)
    }

    // WHY: With the same words in two places, or a change around them, nobody can tell which part was replaced.
    static func changed(_ original: String, in before: String, now: String) -> String? {
        let places = before.ranges(of: original)
        guard places.count == 1 else { return nil }
        let head = before[..<places[0].lowerBound], tail = before[places[0].upperBound...]
        guard now.count > head.count + tail.count, now.hasPrefix(head), now.hasSuffix(tail) else { return nil }
        return String(now.dropFirst(head.count).dropLast(tail.count))
    }
}

public struct InputField: @unchecked Sendable {
    // WHY: AXUIElement is an immutable reference that can cross threads.
    let element: AXUIElement
    public let pid: pid_t
    public let facts: Facts

    public struct Facts: Sendable, Equatable {
        var role: String?
        var subrole: String?
        var classes: [String] = []
        var bundleID: String?
        var hasEditableAncestor = false
        var value: String?
        var reported: String?
        var blocks = 0
        var drawsBullets = false
        var placeholder: String?
        var selectedText: String?
        var selection: NSRange?
        var hasAttachments = false
        public internal(set) var draft: WritingDraft?

        public var isWholeMessage: Bool {
            guard let text = selectedText, !text.isEmpty else { return hasNoSelection }
            guard hasAttachments, let draft else { return false }
            return !draft.pieces.contains { piece in
                guard case .text(let run) = piece else { return false }
                return run.contains(text)
            }
        }
        private var hasNoSelection: Bool { selectedText?.isEmpty == true && selection?.length == 0 }
        public var isSecure: Bool { subrole == "AXSecureTextField" }
        public var isTerminal: Bool {
            bundleID.map(SelectionReader.terminalBundleIDs.contains) == true || reportsCaret
        }
        // WHY: Web terminals keep a hidden text box under the caret. Native ones report one frame for the whole terminal.
        var reportsCaret: Bool { classes.contains { $0.hasPrefix("xterm") } }
        // WHY: Unlike FocusInspector.isEditable, an unreadable element does not count. Pasting there could reach a shell.
        public var acceptsText: Bool { role.map(FocusInspector.textRoles.contains) == true || hasEditableAncestor }
    }

    // WHY: Chromium answers with the whole page, or nothing, until its tree is ready.
    var isStillLoading: Bool {
        !facts.acceptsText && !facts.isTerminal && !facts.isSecure && [nil, "AXWebArea", "AXWindow"].contains(facts.role)
    }

    public enum Obstacle: Sendable, Equatable { case unreadable, noChinese, needsSelection }

    // WHY: An empty window does not help when the field already has text. Only a field Glossa cannot read needs one.
    public static func obstacle(_ facts: Facts) -> Obstacle {
        guard facts.acceptsText, !facts.isTerminal else { return .unreadable }
        // WHY: Asking to select what is already selected leads nowhere.
        if let text = facts.selectedText, !text.isEmpty { return WritingText.hasChinese(text) ? .unreadable : .noChinese }
        guard let value = facts.value, value != facts.placeholder, WritingText.hasChinese(value) else { return .noChinese }
        return .needsSelection
    }

    // WHY: An edit by the user, even one space, must survive the shortcut. Only the exact text may be turned back.
    static func holds(_ translation: String, landing: Replacement.Landing? = nil, _ facts: Facts) -> (wholeField: Bool, isExact: Bool)? {
        guard !FieldWriter.plain(translation).isEmpty, !facts.isTerminal, !facts.isSecure, let value = facts.value else { return nil }
        let landed = landing?.text ?? translation
        func isSimilar(_ text: String) -> Bool { FieldWriter.matches(text, expected: translation) || FieldWriter.matches(text, expected: landed) }
        if let selected = facts.selectedText, !selected.isEmpty {
            let isAll = FieldWriter.plain(selected) == FieldWriter.plain(value), text = isAll ? value : spelled(selected, in: value)
            // WHY: The same words may stand elsewhere in the message. There they are the user's own.
            let isPlace = isAll || landing.map { $0.value == value && value.ranges(of: $0.text).count == 1 } == true
            return text == landed || isSimilar(text) ? (false, isPlace && text == landed && (landing == nil || landing?.value == value)) : nil
        }
        guard facts.selection?.length == 0, !facts.hasAttachments, value == landed || isSimilar(value) else { return nil }
        return (true, value == landed)
    }

    // WHY: Replacing a whole document by accident is worse than asking for a selection.
    static let wholeFieldLimit = 6000

    public static func route(_ facts: Facts?) -> WriteRoute {
        guard let facts else { return .compose(pastes: false) }
        if facts.isSecure { return .ignore }
        if facts.isTerminal { return .compose(pastes: true) }
        guard facts.acceptsText else { return .compose(pastes: false) }
        if let text = facts.selectedText, !text.isEmpty {
            // WHY: A selection that spans an image would take the image with it.
            if facts.hasAttachments, facts.draft == nil || facts.isWholeMessage { return .compose(pastes: false) }
            guard WritingText.hasChinese(text), !text.contains("\u{FFFC}") else { return .compose(pastes: false) }
            let spelled = spelled(text, in: facts.value ?? "")
            return WritingText.hasChinese(spelled) ? .replace(spelled, wholeField: false) : .compose(pastes: false)
        }
        // WHY: Without knowing whether something is selected, a paste could delete it.
        guard facts.selectedText != nil || facts.selection != nil, (facts.selection?.length ?? 0) == 0 else {
            return .compose(pastes: false)
        }
        guard let value = facts.value, WritingText.hasChinese(value), value != facts.placeholder,
              !facts.hasAttachments, !value.contains("\u{FFFC}"), value.count <= wholeFieldLimit else { return .compose(pastes: true) }
        return .replace(value, wholeField: true)
    }

    public var route: WriteRoute { Self.route(facts) }
    // WHY: Pasting over a selection Glossa cannot read, or one in another language, would delete text nobody asked to replace.
    public var acceptsPaste: Bool {
        switch route {
        case .ignore: false
        case .compose(let pastes): pastes
        case .replace: true
        }
    }
    public var appName: String { NSRunningApplication(processIdentifier: pid)?.localizedName ?? "" }

    // WHY: The first press in a browser engine often meets an unfinished tree. Only a replacement can afford to wait for it,
    // and only in the app where the key was pressed.
    @concurrent public static func focused(waitingFor pid: pid_t? = nil) async -> InputField? {
        let started = ContinuousClock.now
        while true {
            let field = await atFocus()
            if let pid, NSWorkspace.shared.frontmostApplication?.processIdentifier != pid { return nil }
            if let field, !field.isStillLoading { return field }
            guard let pid, pid != ProcessInfo.processInfo.processIdentifier, AX.hasWebEngine(pid: pid),
                  .now - started < AccessibilityEnabler.treeWait(pid: pid) else { return field }
            do { try await Task.sleep(for: .milliseconds(30)) } catch { return nil }
        }
    }

    // WHY: Accessibility calls block until the other app answers, so they stay off the main actor.
    @concurrent private static func atFocus() async -> InputField? {
        guard AXIsProcessTrusted(), let element = AX.focusedElement(), let pid = AX.pid(element),
              pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        return InputField(element: element, pid: pid, facts: read(element, pid: pid))
    }

    @concurrent func current() async -> InputField? {
        guard AXIsProcessTrusted(), let focused = AX.focusedElement(), AX.pid(focused) == pid,
              CFEqual(focused, element) || isSuggestion(focused) else { return nil }
        let now = InputField(element: element, pid: pid, facts: Self.read(element, pid: pid))
        return now.facts.isSecure ? nil : now
    }

    // WHY: Selecting text right behind a chip can reopen the skill menu of a chat box. Chromium then reports the marked
    // menu row as focused, although the keyboard stays in the field. The field names such a menu as its own.
    private func isSuggestion(_ focused: AXUIElement) -> Bool {
        guard AX.string(focused, kAXRoleAttribute).map(FocusInspector.textRoles.contains) == false else { return false }
        let menus = ["AXOwns", kAXLinkedUIElementsAttribute].flatMap { AX.value(element, $0) as? [AXUIElement] ?? [] }
        guard !menus.isEmpty else { return false }
        var row = focused
        for _ in 0..<6 {
            guard let parent = AX.element(row, kAXParentAttribute) else { return false }
            if menus.contains(where: { CFEqual($0, parent) }) { return true }
            row = parent
        }
        return false
    }

    @concurrent public func locate(_ last: Replacement) async -> (field: InputField, wholeField: Bool, isExact: Bool)? {
        guard CFEqual(element, last.element) else { return nil }
        if let found = Self.holds(last.translation, landing: last.landing, facts) {
            // WHY: A part that was never read back could be the user's own words.
            return (self, found.wholeField, found.isExact && (last.wholeField || last.landing?.value == facts.value))
        }
        // WHY: After part of a message is replaced, the caret sits right behind the new text.
        guard !last.wholeField, let landing = last.landing, facts.value == landing.value, landing.value.ranges(of: landing.text).count == 1,
              let caret = facts.selection, caret.length == 0, caret.location >= (landing.text as NSString).length else { return nil }
        let length = (landing.text as NSString).length
        await select(NSRange(location: caret.location - length, length: length))
        await FieldWriter.pause(.milliseconds(40))
        if let now = await current(), let found = Self.holds(last.translation, landing: last.landing, now.facts), !found.wholeField, found.isExact {
            return (now, false, true)
        }
        await select(caret)
        return nil
    }

    // WHY: A busy app applies a selection late, and its tree reports the old one until then. Giving up early looks like
    // the user changed the field. Once the selection has moved, a wrong one must not stay selected for long.
    @concurrent private func chosen(from start: Facts, where isChosen: (Facts) -> Bool) async -> InputField? {
        let deadline = ContinuousClock.now + .seconds(2)
        var moved = 0
        while moved < 8, ContinuousClock.now < deadline {
            await FieldWriter.pause(.milliseconds(25))
            guard let now = await current() else { moved += 1; continue }
            if isChosen(now.facts) { return now }
            if now.facts != start { moved += 1 }
        }
        return nil
    }

    public func isSameElement(as other: InputField) -> Bool { CFEqual(element, other.element) }

    @concurrent func isStillFocused() async -> Bool { await current() != nil }

    // WHY: Reading every fact of a terminal copies its whole text. Between two steps only the place of the keyboard matters.
    @concurrent func hasKeyboard() async -> Bool { AX.focusedElement().map { AX.pid($0) == pid && CFEqual($0, element) } ?? false }

    // WHY: The user may go back and select other text while the window is open. A paste would delete it.
    @concurrent func isReadyForPaste() async -> Bool {
        guard let now = await current()?.facts else { return false }
        return now.isTerminal || (now.selectedText ?? "").isEmpty || now.selectedText == facts.selectedText
    }

    // WHY: A caret that only moved does not matter to the whole message. A changed text always does.
    @concurrent func refreshed(wholeField: Bool = false) async -> InputField? {
        guard let now = await current(), FieldWriter.isSameText(now.facts, facts), now.facts.hasAttachments == facts.hasAttachments else { return nil }
        if now.facts.selection == facts.selection, now.facts.selectedText == facts.selectedText { return now }
        return wholeField && now.facts.selection?.length == 0 && (now.facts.selectedText ?? "").isEmpty ? now : nil
    }

    @concurrent func select(_ range: NSRange) async {
        guard let value = AX.value(range: CFRange(location: range.location, length: range.length)) else { return }
        AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value)
    }

    // WHY: Character offsets shift around images. A marker range names the piece of text itself.
    @concurrent func selectRun(_ run: String, at index: Int, tries: Int = 1) async -> InputField? {
        for _ in 0..<tries { if let chosen = await selectRunOnce(run, at: index) { return chosen } }
        return nil
    }

    @concurrent private func selectRunOnce(_ run: String, at index: Int) async -> InputField? {
        guard let now = await current() else { return nil }
        guard let pieces = Self.leaves(of: now.element).map(Self.withoutDrawnBullets), pieces.indices.contains(index), pieces[index].piece == .text(run),
              let range = AX.parameterized(element, "AXTextMarkerRangeForUIElement", pieces[index].element) else { return nil }
        AXUIElementSetAttributeValue(element, "AXSelectedTextMarkerRange" as CFString, range)
        if let chosen = await chosen(from: now.facts, where: { $0.selectedText == run }) { return chosen }
        if let caret = facts.selection { await select(caret) }
        return nil
    }

    @concurrent func terminalArea() async -> CGRect? {
        var element = element
        for _ in 0..<8 {
            if (AX.value(element, "AXDOMClassList") as? [String])?.contains("xterm-screen") == true { return Self.frame(of: element) }
            guard let parent = AX.value(element, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            element = unsafeDowncast(parent, to: AXUIElement.self)
        }
        return facts.classes.isEmpty ? Self.frame(of: self.element) : nil
    }

    @concurrent public func frame() async -> CGRect? { Self.frame(of: element) }

    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let position = AX.value(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let extent = AX.value(element, kAXSizeAttribute), CFGetTypeID(extent) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(position, to: AXValue.self), .cgPoint, &origin),
              AXValueGetValue(unsafeDowncast(extent, to: AXValue.self), .cgSize, &size), size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private static func read(_ element: AXUIElement, pid: pid_t) -> Facts {
        var facts = Facts(role: AX.string(element, kAXRoleAttribute), subrole: AX.string(element, kAXSubroleAttribute))
        guard !facts.isSecure else { return facts }
        facts.classes = AX.value(element, "AXDOMClassList") as? [String] ?? []
        facts.bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        // WHY: A terminal's value is its whole screen. Glossa has no use for it.
        guard !facts.isTerminal else { return facts }
        facts.hasEditableAncestor = AX.value(element, "AXEditableAncestor") != nil
        facts.value = AX.string(element, kAXValueAttribute)
        facts.placeholder = AX.string(element, kAXPlaceholderValueAttribute)
        facts.selectedText = AX.string(element, kAXSelectedTextAttribute)
        facts.selection = AX.range(AX.value(element, kAXSelectedTextRangeAttribute)).flatMap {
            $0.location >= 0 && $0.length >= 0 ? NSRange(location: $0.location, length: $0.length) : nil
        }
        // WHY: WebKit counts the characters of a selection in another text and cuts it short. Its markers name the exact ends.
        if facts.selection?.length != 0, let range = AX.value(element, "AXSelectedTextMarkerRange"),
           let text = AX.parameterized(element, "AXStringForTextMarkerRange", range) as? String, !text.isEmpty, !text.contains("\u{FFFC}"),
           FieldWriter.plain(text) != FieldWriter.plain(facts.selectedText ?? "") { facts.selectedText = text }
        // WHY: Some editors report their hint as the text of an empty field.
        if facts.value != nil, facts.value == AX.string(element, kAXDescriptionAttribute) { facts.placeholder = facts.value }
        let leaves = leaves(of: element)
        facts.reported = facts.value
        facts.blocks = AX.children(element).count
        (facts.hasAttachments, facts.draft) = contents(leaves)
        if !facts.hasAttachments, let leaves, let value = facts.value, value != facts.placeholder {
            let bulleted = bulletedLines(leaves.map { ($0.line, $0.piece) })
            if let lines = paragraphs(of: element, in: element, bulleted: bulleted), let typed = typed(value, lines: lines) {
                facts.value = typed
                facts.drawsBullets = !bulleted.isEmpty
            }
        }
        return facts
    }

    private static let proseRoles: Set<String> = ["AXGroup", "AXStaticText", "AXList", "AXListMarker", "AXHeading"]

    // WHY: Editors draw chips as styled groups. Count anything beyond plain paragraphs, because losing one is not undoable by eye.
    static func isAttachment(role: String?, classes: [String]) -> Bool {
        guard let role, proseRoles.contains(role) else { return true }
        return role == "AXGroup" && classes.contains { name in
            name.hasPrefix("node-") || !name.contains("-token-") && ["mention", "chip", "pill", "token", "skill", "attachment", "emoji"].contains { name.lowercased().contains($0) }
        }
    }

    private typealias Leaf = (line: Int, piece: WritingDraft.Piece, element: AXUIElement)

    private static func contents(_ leaves: [Leaf]?) -> (hasAttachments: Bool, draft: WritingDraft?) {
        guard let leaves = leaves.map(withoutDrawnBullets) else { return (true, nil) }
        let draft = WritingDraft(pieces: leaves.map(\.piece))
        return (draft.hasMarkers, draft.hasMarkers ? draft : nil)
    }

    // WHY: Markdown editors such as Orca hide the typed “-” and draw a bullet with CSS until the selection touches it.
    private static func isDrawnBullet(_ leaves: [(line: Int, piece: WritingDraft.Piece)], _ index: Int) -> Bool {
        index > 0 && leaves[index].piece == .text("•") && leaves[index - 1].line == leaves[index].line
            && [.text("-"), .text("*"), .text("+")].contains(leaves[index - 1].piece)
    }

    private static func withoutDrawnBullets(_ leaves: [Leaf]) -> [Leaf] {
        let lines = leaves.map { ($0.line, $0.piece) }
        return leaves.indices.filter { !isDrawnBullet(lines, $0) }.map { leaves[$0] }
    }

    static func bulletedLines(_ leaves: [(line: Int, piece: WritingDraft.Piece)]) -> [Int: String] {
        let bulleted = Set(leaves.indices.filter { isDrawnBullet(leaves, $0) }.map { leaves[$0].line })
        return leaves.indices.reduce(into: [:]) { lines, index in
            let leaf = leaves[index]
            if bulleted.contains(leaf.line), !isDrawnBullet(leaves, index) { lines[leaf.line, default: ""] += leaf.piece.text }
        }
    }

    // WHY: The reported value drops, doubles or glues line breaks. Each paragraph on its own is exact, including an empty one.
    private static func paragraphs(of element: AXUIElement, in field: AXUIElement, bulleted: [Int: String] = [:]) -> [String]? {
        let children = AX.children(element)
        var lines: [String] = [], marker = ""
        for (index, child) in children.enumerated() {
            let role = AX.string(child, kAXRoleAttribute)
            if role == "AXListMarker" { marker = AX.string(child, kAXValueAttribute) ?? ""; continue }
            // WHY: Bare text next to other children has no paragraph of its own.
            guard role != "AXStaticText" || children.count == 1 else { return nil }
            let inner = AX.children(child).map { AX.string($0, kAXRoleAttribute) }
            var block = [String]()
            if let line = bulleted[index] {
                block = [line]
            } else if !inner.isEmpty, !inner.contains("AXStaticText"), role == "AXList" || inner.contains("AXListMarker") || inner.count > 1 {
                guard let nested = paragraphs(of: child, in: field) else { return nil }
                block = nested
            } else {
                guard let range = AX.parameterized(field, "AXTextMarkerRangeForUIElement", child),
                      var text = AX.parameterized(field, "AXStringForTextMarkerRange", range) as? String else { return nil }
                text = text.replacing("\u{FEFF}", with: "")
                if text.hasSuffix("\n") { text.removeLast() }
                block = [text]
            }
            lines += [marker + (block.first ?? "")] + block.dropFirst()
            marker = ""
        }
        return lines.isEmpty ? nil : lines
    }

    // WHY: Only paragraphs that hold the reported lines can be trusted.
    static func typed(_ value: String, lines: [String]) -> String? {
        func filled(_ text: String) -> [String] {
            text.replacing("\u{FEFF}", with: "").components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        let typed = lines.joined(separator: "\n")
        return filled(value.replacing(#/([-*+])\n•\n/#) { $0.output.1 }) == filled(typed) ? typed : nil
    }

    // WHY: A selection is reported without the breaks between its paragraphs. The same characters in the message have them.
    static func spelled(_ selected: String, in value: String) -> String {
        func isInk(_ character: Character) -> Bool { !FieldWriter.plain(String(character)).isEmpty }
        let ink = value.indices.filter { isInk(value[$0]) }, text = ink.map { value[$0] }, part = selected.filter(isInk).map { $0 }
        guard !part.isEmpty, part.count <= text.count else { return selected }
        let starts = (0...(text.count - part.count)).filter { text[$0..<($0 + part.count)].elementsEqual(part) }
        guard starts.count == 1 else { return selected }
        // WHY: The paste replaces the spaces at both ends of the selection too.
        let start = selected.prefix { !isInk($0) }, end = String(selected.reversed().prefix { !isInk($0) }.reversed())
        return start + value[ink[starts[0]]...ink[starts[0] + part.count - 1]] + end
    }

    private static func leaves(of element: AXUIElement) -> [Leaf]? {
        var leaves: [Leaf] = []
        return collect(from: element, into: &leaves) ? leaves : nil
    }

    private static func collect(from element: AXUIElement, line: Int? = nil, into leaves: inout [Leaf]) -> Bool {
        for (index, child) in (AX.value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []).enumerated() {
            // WHY: A field this large is not a message. Let the user pick the part to replace.
            guard leaves.count < 1000 else { return false }
            let role = AX.string(child, kAXRoleAttribute), line = line ?? index
            if isAttachment(role: role, classes: AX.value(child, "AXDOMClassList") as? [String] ?? []) {
                leaves.append((line, .marker(label(of: child)), child))
            } else if role == "AXStaticText" {
                leaves.append((line, .text(AX.string(child, kAXValueAttribute) ?? ""), child))
            } else if !collect(from: child, line: line, into: &leaves) {
                return false
            }
        }
        return true
    }

    private static func label(of chip: AXUIElement) -> String {
        if let value = AX.string(chip, kAXValueAttribute), !value.isEmpty { return value }
        return (AX.value(chip, kAXChildrenAttribute) as? [AXUIElement] ?? []).map(label).joined()
    }
}
