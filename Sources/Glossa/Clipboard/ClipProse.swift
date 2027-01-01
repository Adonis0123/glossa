import AppKit
import GlossaCore
import SwiftUI

// WHY: One look for saved text in the panel and in the library. It changes paragraph styles only, never a character, so what is read is what gets pasted.
@MainActor
struct ClipProse: Equatable {
    // WHY: While reading, an empty line is only a gap, and a low one leaves room for more of the text. While writing, the cursor stands in it.
    static let reading = ClipProse(size: Theme.FontSize.base, spacing: 4, gap: 10)
    static let writing = ClipProse(size: Theme.FontSize.md, spacing: 5)

    let size: CGFloat
    let spacing: CGFloat
    var gap: CGFloat?

    var font: NSFont { .systemFont(ofSize: size) }

    // WHY: A line that wraps under its own number or dash shows the structure. Back at the edge, a nested list reads as one flat block.
    private static let markers = try! NSRegularExpression(
        pattern: #"^[ \t\x{3000}]*(?:[-*+•·](?=\s)|\d{1,3}[.)](?!\d)|\d{1,3}[、．]|[A-Za-z][.)](?=\s)|[（(][\dA-Za-z一二三四五六七八九十]{1,3}[)）]|[一二三四五六七八九十]{1,3}、|>)?[ \t\x{3000}]*"#,
        options: .anchorsMatchLines)
    // WHY: Code can be indented deeper than a narrow pane is wide.
    private static let deepest: CGFloat = 120
    // WHY: A pasted log of several megabytes has no list to show, and every one of its lines would be measured.
    private static let longest = 200_000

    func style(indent: CGFloat = 0) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = spacing
        style.headIndent = min(indent, Self.deepest)
        return style
    }

    static func marker(of line: String) -> String {
        let found = markers.firstMatch(in: line, range: NSRange(location: 0, length: line.utf16.count))
        return found.map { (line as NSString).substring(with: $0.range) } ?? ""
    }

    func apply(to storage: NSTextStorage, in edited: NSRange) {
        guard edited.length < Self.longest else { return }
        let text = storage.string as NSString, font = font
        var widths: [String: CGFloat] = [:]
        let empty = NSMutableParagraphStyle()
        empty.setParagraphStyle(style())
        if let gap { (empty.minimumLineHeight, empty.maximumLineHeight, empty.lineSpacing) = (gap, gap, 0) }
        text.enumerateSubstrings(in: text.paragraphRange(for: edited), options: .byParagraphs) { line, _, whole, _ in
            let marker = line.map(Self.marker) ?? ""
            let width = widths[marker] ?? (marker.isEmpty ? 0 : (marker as NSString).size(withAttributes: [.font: font]).width)
            widths[marker] = width
            storage.addAttribute(.paragraphStyle, value: line?.isEmpty == true ? empty : style(indent: width), range: whole)
        }
    }
}

struct ClipTextEdges: Equatable {
    var hasMoreAbove = false
    var hasMoreBelow = false
    var scrolls: Bool { hasMoreAbove || hasMoreBelow }
}

struct ClipTextScroll: Equatable {
    var turn = 0
    var pages = 0
}

final class ClipReadingTextView: ReadOnlyTextView {
    var copySelection: ((String) -> Void)?

    override var mouseDownCanMoveWindow: Bool { false }

    // WHY: AppKit's own copy would enter the history as an ordinary clip, and a passport number with it.
    override func copy(_ sender: Any?) { if let selectedText { copySelection?(selectedText) } }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if selectedRange().length == 0 { (window as? ClipPanelWindow)?.returnToField() }
    }

    // WHY: ⌘C copies what is marked in the text that has the keyboard. A mark left behind elsewhere would promise something else.
    override func resignFirstResponder() -> Bool {
        setSelectedRange(NSRange(location: 0, length: 0))
        return super.resignFirstResponder()
    }
}

// WHY: Not a SwiftUI text. Its own copy would enter the history as an ordinary clip.
struct ClipReadingTitle: NSViewRepresentable {
    let theme = Theme.current
    let text: String
    let isSelectable: Bool
    let copy: (String) -> Void
    private static let font = NSFont.systemFont(ofSize: Theme.FontSize.md, weight: .semibold)

    func makeNSView(context: Context) -> ClipReadingTextView {
        let view = ClipReadingTextView(frame: .zero)
        view.isEditable = false
        view.isRichText = false
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.maximumNumberOfLines = 1
        view.textContainer?.lineBreakMode = .byTruncatingTail
        view.font = Self.font
        return view
    }

    func updateNSView(_ view: ClipReadingTextView, context: Context) {
        view.copySelection = copy
        view.applySelectionTheme(theme)
        view.textColor = NSColor(theme.colors.foreground)
        guard view.string != text || view.isSelectable != isSelectable else { return }
        if view.window?.firstResponder === view { (view.window as? ClipPanelWindow)?.returnToField() }
        view.string = text
        view.isSelectable = isSelectable
        view.toolTip = text
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: ClipReadingTextView, context: Context) -> CGSize? {
        let size = (text as NSString).size(withAttributes: [.font: Self.font])
        return CGSize(width: min(proposal.width ?? .infinity, size.width.rounded(.up) + 1), height: size.height.rounded(.up))
    }
}

final class ClipReadingScroll: NSScrollView, @preconcurrency NSTextStorageDelegate {
    let editor = ClipReadingTextView(frame: .zero)
    private let prose: ClipProse
    var edgesChanged: ((ClipTextEdges) -> Void)?
    private var edges = ClipTextEdges()
    private var match: NSRange?
    private var shown: AnyHashable?
    private var turn = 0
    // WHY: The first character in view and the width it was seen at. Dragging the divider rewraps every line, and the eye must not lose its place.
    private var place = (character: 0, width: CGFloat(0))

    init(_ prose: ClipProse) {
        self.prose = prose
        super.init(frame: .zero)
        drawsBackground = false
        borderType = .noBorder
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        editor.textContainer?.replaceLayoutManager(ClipLibraryLayoutManager())
        editor.isEditable = false
        editor.isRichText = false
        editor.drawsBackground = false
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.autoresizingMask = .width
        editor.textContainerInset = NSSize(width: ClipPanelStyle.inset, height: 6)
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = true
        editor.font = prose.font
        editor.defaultParagraphStyle = prose.style()
        editor.textStorage?.delegate = self
        editor.setAccessibilityLabel(UIStrings.text("Full text", "全文"))
        documentView = editor
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: contentView)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func textStorage(_ storage: NSTextStorage, willProcessEditing mask: NSTextStorageEditActions, range: NSRange, changeInLength delta: Int) {
        if mask.contains(.editedCharacters) { prose.apply(to: storage, in: range) }
    }

    func show(_ text: String, of id: AnyHashable, marking words: [String], blanks: Bool, theme: ColorTheme) {
        let color = NSColor(theme.colors.foreground), isNew = shown != id
        editor.applySelectionTheme(theme)
        if isNew || !editor.string.utf16.elementsEqual(text.utf16) {
            let attributes: [NSAttributedString.Key: Any] = [.font: prose.font, .foregroundColor: color]
            // WHY: The rest of a long text arrives a moment after its beginning. Adding it leaves the lines already being read where they are.
            if !isNew, !editor.string.isEmpty, text.hasPrefix(editor.string) {
                editor.textStorage?.append(NSAttributedString(string: String(text.dropFirst(editor.string.count)), attributes: attributes))
            } else {
                editor.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: attributes))
            }
        }
        if editor.textColor != color { editor.textColor = color }
        if isNew {
            shown = id
            (match, needsMatch) = (nil, false)
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            place.character = 0
            contentView.scroll(to: .zero)
            reflectScrolledClipView(contentView)
            if window?.firstResponder === editor { (window as? ClipPanelWindow)?.returnToField() }
        }
        mark(words, blanks: blanks, theme)
        needsLayout = true
    }

    private func mark(_ words: [String], blanks: Bool, _ theme: ColorTheme) {
        guard let manager = editor.layoutManager else { return }
        let text = editor.string as NSString, all = NSRange(location: 0, length: text.length), ink = NSColor(theme.colors.accentForeground)
        for key in [NSAttributedString.Key.backgroundColor, .foregroundColor, .underlineStyle] { manager.removeTemporaryAttribute(key, forCharacterRange: all) }
        if blanks {
            let fill = NSColor(theme.colors.selected)
            (manager as? ClipLibraryLayoutManager)?.blankFill = fill
            for range in ClipLibraryText.blanks(in: editor.string) { manager.addTemporaryAttributes([.backgroundColor: fill, .foregroundColor: ink], forCharacterRange: range) }
        }
        var first: NSRange?
        for word in words where !word.isEmpty {
            var rest = all
            while case let found = text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], range: rest), found.length > 0 {
                manager.addTemporaryAttributes([.foregroundColor: ink, .underlineStyle: NSUnderlineStyle.single.rawValue], forCharacterRange: found)
                if found.location < first?.location ?? .max { first = found }
                rest = NSRange(location: NSMaxRange(found), length: all.length - NSMaxRange(found))
            }
        }
        if first != match {
            match = first
            needsMatch = first != nil
        }
    }

    private var needsMatch = false

    override func layout() {
        super.layout()
        if contentView.bounds.width != place.width { keepPlace() }
        if needsMatch, contentView.bounds.height > 0 {
            needsMatch = false
            showMatch()
        }
        moved()
    }

    private func keepPlace() {
        place.width = contentView.bounds.width
        guard let manager = editor.layoutManager, let container = editor.textContainer else { return }
        manager.ensureLayout(for: container)
        let glyph = manager.glyphIndexForCharacter(at: place.character)
        scroll(to: place.character == 0 || glyph >= manager.numberOfGlyphs ? 0 : manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + editor.textContainerInset.height, animated: false)
    }

    // WHY: A search can match far below the first screen. The pane then opens where the word stands, or the reason for the match stays hidden.
    private func showMatch() {
        guard let match, let manager = editor.layoutManager, let container = editor.textContainer else { return }
        let rect = manager.boundingRect(forGlyphRange: manager.glyphRange(forCharacterRange: match, actualCharacterRange: nil), in: container)
        let height = contentView.bounds.height
        guard rect.maxY + editor.textContainerInset.height > height else { return }
        scroll(to: rect.minY - height / 3, animated: false)
    }

    func turn(to scroll: ClipTextScroll) {
        guard scroll.turn != turn else { return }
        turn = scroll.turn
        // WHY: Two lines stay, so the eye finds its place again.
        let step = max(40, contentView.bounds.height - 2 * (prose.size + 3 + prose.spacing))
        self.scroll(to: contentView.bounds.minY + CGFloat(scroll.pages) * step, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private func scroll(to y: CGFloat, animated: Bool) {
        let target = NSPoint(x: 0, y: min(max(0, y), max(0, editor.frame.height - contentView.bounds.height)))
        guard animated else {
            contentView.scroll(to: target)
            return reflectScrolledClipView(contentView)
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            contentView.animator().setBoundsOrigin(target)
        } completionHandler: { [weak self] in MainActor.assumeIsolated { if let self { self.reflectScrolledClipView(self.contentView) } } }
    }

    @objc private func moved() {
        let seen = contentView.bounds
        if seen.width == place.width, let manager = editor.layoutManager, let container = editor.textContainer {
            let point = NSPoint(x: 0, y: seen.minY - editor.textContainerInset.height + 1)
            place.character = seen.minY <= 1 ? 0 : manager.characterIndexForGlyph(at: manager.glyphIndex(for: point, in: container))
        }
        let now = ClipTextEdges(hasMoreAbove: seen.minY > 1, hasMoreBelow: editor.frame.height - seen.maxY > 1)
        guard now != edges else { return }
        edges = now
        DispatchQueue.main.async { [weak self] in if let self { edgesChanged?(edges) } }
    }
}

struct ClipReadingText: NSViewRepresentable {
    let theme = Theme.current
    let id: AnyHashable
    let text: String
    var words: [String] = []
    var marksBlanks = false
    let scroll: ClipTextScroll
    let copy: (String) -> Void
    let edges: (ClipTextEdges) -> Void

    func makeNSView(context: Context) -> ClipReadingScroll { ClipReadingScroll(.reading) }

    func updateNSView(_ view: ClipReadingScroll, context: Context) {
        view.editor.copySelection = copy
        view.edgesChanged = edges
        view.show(text, of: id, marking: words, blanks: marksBlanks, theme: theme)
        view.turn(to: scroll)
    }
}
