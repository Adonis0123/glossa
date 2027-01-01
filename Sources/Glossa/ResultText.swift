import AppKit
import SwiftUI

// WHY: After wrapping changes, the same scroll offset can show a different paragraph.
@MainActor
struct ReadingPosition {
    private let character: Int
    private let offset: CGFloat

    init?(_ view: NSTextView, focus: NSRange? = nil) {
        guard let scroll = view.enclosingScrollView, let manager = view.layoutManager,
              let container = view.textContainer, !view.string.isEmpty else { return nil }
        let bounds = scroll.documentVisibleRect
        let glyphs = manager.glyphRange(forBoundingRect: bounds, in: container)
        guard glyphs.length > 0 else { return nil }
        let visible = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let selection = view.selectedRange()
        let preferred = selection.length > 0 || view.isEditable ? selection : focus
        if view.isEditable, selection.location == view.string.utf16.count, selection.location == NSMaxRange(visible) {
            character = selection.location
            offset = 0
            return
        }
        if let preferred, NSLocationInRange(preferred.location, visible) {
            character = preferred.location
        } else {
            guard bounds.minY > 0 else { return nil }
            character = visible.location
        }
        let glyph = manager.glyphIndexForCharacter(at: character)
        offset = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY - bounds.minY
    }

    func restore(in view: NSTextView) {
        if character == view.string.utf16.count {
            view.scrollRangeToVisible(NSRange(location: character, length: 0))
            return
        }
        guard let manager = view.layoutManager, character < view.string.utf16.count else { return }
        let glyph = manager.glyphIndexForCharacter(at: character)
        let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let inset = min(max(0, offset), max(0, view.visibleRect.height - line.height))
        view.scroll(NSPoint(x: 0, y: line.minY - inset))
    }
}

// WHY: A stale selection on the other side would leave its Translate Selection action active.
@MainActor
final class ResultSelectionGroup {
    private weak var active: NSTextView?
    func focus(_ view: NSTextView) {
        guard active !== view else { return }
        let previous = active
        active = view
        if let previous, previous.selectedRanges.contains(where: { $0.rangeValue.length > 0 }) {
            previous.setSelectedRange(NSRange(location: 0, length: 0))
        }
    }
}

// WHY: Keep selection during streaming, but never transfer it to another result with the same prefix.
final class ResultTextView: ReadOnlyTextView {
    override var needsPanelToBecomeKey: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    weak var group: ResultSelectionGroup?
    weak var transcript: TranscriptSelection?
    var cell: TranscriptSelection.Cell?
    override var selectedText: String? {
        transcript?.combinedText(in: self) ?? super.selectedText
    }

    override func selectAll(_ sender: Any?) {
        if let transcript, let cell { transcript.selectAll(cell.side, from: self) }
        else { super.selectAll(sender) }
    }

    var selectionChanged: ((String, NSRange?) -> Void)?
    var focusWord: ((Int) -> Void)?
    private var pendingSelection = 0
    private var displaying = false

    override func mouseDown(with event: NSEvent) {
        if let transcript, let cell, event.clickCount == 1, !event.modifierFlags.contains(.command) {
            transcript.track(event, startingIn: self, at: cell)
            return
        }
        group?.focus(self)
        let started = generation
        let focus = focusWord
        super.mouseDown(with: event)
        // WHY: AppKit completes drag and disjoint selections inside mouseDown.
        // A background click can carry Command even when no selection was made.
        guard let focus, started == generation, event.clickCount == 1,
              event.modifierFlags.intersection([.option, .control, .shift]).isEmpty,
              selectedRanges.count == 1, selectedRange().length == 0,
              let manager = layoutManager, let container = textContainer else { return }
        let point = convert(event.locationInWindow, from: nil)
        let local = CGPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = manager.glyphIndex(for: local, in: container)
        guard glyph < manager.numberOfGlyphs,
              manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(local) else { return }
        focus(manager.characterIndexForGlyph(at: glyph))
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        guard !displaying, !stillSelecting else { return }
        if let transcript, let cell {
            transcript.nativeSelection(in: self, at: cell)
            return
        }
        if ranges.contains(where: { $0.rangeValue.length > 0 }) { group?.focus(self) }
        reportSelection()
    }

    private func reportSelection() {
        guard selectionChanged != nil else { return }
        pendingSelection &+= 1
        let ticket = pendingSelection
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pendingSelection == ticket else { return }
            let ranges = self.selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
            self.selectionChanged?(self.selectedText ?? "", ranges.count == 1 ? ranges[0] : nil)
        }
    }

    private var displayedTheme: ColorTheme?
    private var displayedSize: CGFloat?
    private var generation: Int?
    private var highlight: NSRange?
    private var flashedOverflow = false
    private var revealedFocus: NSRange?
    private var readingPosition: ReadingPosition?

    func measuredHeight(for width: CGFloat, maximum: CGFloat) -> CGFloat {
        // WHY: SwiftUI can probe a subpixel width last, even while AppKit is tracking a double-click.
        let layout = TextLayout.Typeset(attributedString(), width: width)
        let height = max(ceil(layout.usedSize.height), Theme.FontSize.lg)
        guard height > maximum, layout.manager.numberOfGlyphs > 0 else { return min(height, maximum) }
        let lineHeight = layout.manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).height
        guard lineHeight > 0, lineHeight <= maximum else { return maximum }
        return floor(maximum / lineHeight) * lineHeight
    }

    override func viewWillDraw() {
        super.viewWillDraw()
        if let position = readingPosition {
            readingPosition = nil
            position.restore(in: self)
            revealedFocus = highlight
        }
        // WHY: The scroll view may attach after the queued callback. Restoring focus must preserve user scrolling.
        guard let scroll = enclosingScrollView, scroll.contentSize.height > 0,
              frame.height > scroll.contentSize.height else { return }
        if !flashedOverflow {
            flashedOverflow = true
            DispatchQueue.main.async { [weak scroll] in scroll?.flashScrollers() }
        }
        guard let highlight, highlight != revealedFocus else { return }
        revealedFocus = highlight
        guard selectedRanges.allSatisfy({ $0.rangeValue.length == 0 }) else { return }
        scrollRangeToVisible(highlight)
    }

    func display(_ text: String, generation: Int, original: Bool, highlight: NSRange?,
                 theme: ColorTheme = Theme.current, fontScale: CGFloat = 1) {
        // WHY: Canonically equal Swift strings can have different UTF-16 offsets in AppKit.
        let old = string
        let size = (original ? Theme.FontSize.base : Theme.FontSize.lg) * fontScale
        let restyle = displayedTheme != theme || displayedSize != size
        guard restyle || self.generation != generation || self.highlight != highlight ||
                !old.utf16.elementsEqual(text.utf16) else { return }
        if displayedTheme != theme { applySelectionTheme(theme) }
        displayedTheme = theme
        let colors = theme.colors
        let keepSelection = self.generation == generation && text.utf16.starts(with: old.utf16)
        if !keepSelection { readingPosition = nil }
        else if displayedSize != size, transcript == nil {
            readingPosition = readingPosition ?? ReadingPosition(self, focus: highlight)
        }
        displayedSize = size
        let selected = selectedRanges
        let wasSelected = selected.contains { $0.rangeValue.length > 0 }
        displaying = true
        defer { displaying = false }
        let origin = enclosingScrollView?.contentView.bounds.origin ?? .zero
        let font = NSFont.systemFont(ofSize: size)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = original ? 3 : 4
        let style: [NSAttributedString.Key: Any] = [
            .paragraphStyle: paragraph,
            .foregroundColor: original ? Theme.PopoverChrome.nsSecondaryInk : Theme.PopoverChrome.nsPrimaryInk,
            .font: font,
        ]
        (layoutManager as? SelectionLayoutManager)?.lookupHighlightRange = highlight
        if !restyle, keepSelection, self.highlight == highlight, !original {
            let suffix = (text as NSString).substring(from: old.utf16.count)
            textStorage?.append(NSAttributedString(string: suffix, attributes: style))
        } else {
            let attributed = NSMutableAttributedString(string: text, attributes: style)
            if let highlight, NSMaxRange(highlight) <= attributed.length {
                attributed.addAttributes([
                    .foregroundColor: NSColor(colors.accentForeground),
                    .font: NSFont.systemFont(ofSize: font.pointSize, weight: .semibold),
                ], range: highlight)
            }
            textStorage?.setAttributedString(attributed)
        }
        if self.generation != generation {
            flashedOverflow = false
            revealedFocus = nil
        }
        self.generation = generation
        self.highlight = highlight
        if keepSelection && !selected.isEmpty {
            let extended = selected.map { value -> NSValue in
                let range = value.rangeValue
                guard range.length > 0, NSMaxRange(range) <= old.utf16.count else { return value }
                return NSValue(range: (text as NSString).rangeOfComposedCharacterSequences(for: range))
            }
            if selectedRanges != extended {
                setSelectedRanges(extended, affinity: .downstream, stillSelecting: false)
            }
            if extended != selected { reportSelection() }
        } else {
            setSelectedRange(NSRange(location: 0, length: 0))
            if wasSelected { reportSelection() }
        }
        scroll(keepSelection ? origin : .zero)
    }
}

struct ResultText: NSViewRepresentable {
    let theme = Theme.current
    let text: String
    let generation: Int
    var original = false
    var focus: Range<String.Index>?
    let maximumHeight: CGFloat
    var fixedHeight = false
    var fontScale: CGFloat = 1
    var group: ResultSelectionGroup?
    var transcript: TranscriptSelection?
    var copied: ((Bool) -> Void)?
    var focusWord: ((Int) -> Void)?
    var selectionChanged: ((String, NSRange?) -> Void)?

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = transcript == nil
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let view = ResultTextView(frame: .zero)
        view.textContainer?.replaceLayoutManager(SelectionLayoutManager())
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.allowsUndo = false
        view.usesFontPanel = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.autoresizingMask = .width
        view.textContainer?.widthTracksTextView = true
        view.setAccessibilityLabel(original ? UIStrings.Popover.original : UIStrings.Popover.translation)
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? ResultTextView else { return }
        view.group = group
        view.copied = copied
        view.focusWord = focusWord
        let hint = focusWord == nil ? UIStrings.Popover.selectionHint
            : UIStrings.text("Click a word to focus it. Drag to select and press ⌘C to copy.", "单击切换查词，拖选后按 ⌘C 复制。")
        view.setAccessibilityHelp(hint)
        view.toolTip = hint
        view.selectionChanged = selectionChanged
        view.display(text, generation: generation, original: original,
                     highlight: focus.map { NSRange($0, in: text) }, theme: theme, fontScale: fontScale)
        transcript?.attach(view, at: .init(side: original ? .original : .translated, index: generation))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0,
              let view = scroll.documentView as? ResultTextView else { return nil }
        let height = fixedHeight ? maximumHeight : view.measuredHeight(for: width, maximum: maximumHeight)
        return CGSize(width: width, height: height)
    }
}
