import AppKit
import SwiftUI

/// One active text selection within a popover. Moving between source and result must
/// not leave a second shaded range or a stale "Translate Selection" button.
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

/// A native selection survives streaming updates. It belongs to one result only, even if
/// the next request happens to begin with exactly the same text.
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
    private var pendingSelection = 0
    private var displaying = false

    override func mouseDown(with event: NSEvent) {
        if let transcript, let cell, event.clickCount == 1, !event.modifierFlags.contains(.command) {
            transcript.track(event, startingIn: self, at: cell)
            return
        }
        group?.focus(self)
        super.mouseDown(with: event)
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
    private var generation: Int?
    private var highlight: NSRange?
    private var flashedOverflow = false
    private var revealedFocus: NSRange?

    override func viewWillDraw() {
        super.viewWillDraw()
        // A queued callback can run before SwiftUI attaches the final scroll view.
        // Selecting temporarily hides the focus. Restoring it must not undo user scrolling.
        guard let highlight, highlight != revealedFocus, let scroll = enclosingScrollView,
              scroll.contentSize.height > 0, frame.height > scroll.contentSize.height else { return }
        revealedFocus = highlight
        guard selectedRanges.allSatisfy({ $0.rangeValue.length == 0 }) else { return }
        scrollRangeToVisible(highlight)
    }

    func revealOverflow() {
        guard !flashedOverflow, let scroll = enclosingScrollView else { return }
        flashedOverflow = true
        DispatchQueue.main.async { [weak scroll] in scroll?.flashScrollers() }
    }

    func display(_ text: String, generation: Int, original: Bool, highlight: NSRange?,
                 theme: ColorTheme = Theme.current) {
        // AppKit ranges count UTF-16 code units. Swift's canonical equality can give two
        // equal strings different offsets (e.g. a composed vs. decomposed accent).
        let old = string
        let recolor = displayedTheme != theme
        guard recolor || self.generation != generation || self.highlight != highlight ||
                !old.utf16.elementsEqual(text.utf16) else { return }
        displayedTheme = theme
        if recolor { applySelectionTheme(theme) }
        let colors = theme.colors
        let keepSelection = self.generation == generation && text.utf16.starts(with: old.utf16)
        let selected = selectedRanges
        let wasSelected = selected.contains { $0.rangeValue.length > 0 }
        displaying = true
        defer { displaying = false }
        let origin = enclosingScrollView?.contentView.bounds.origin ?? .zero
        let font = NSFont.systemFont(ofSize: original ? Theme.FontSize.base : Theme.FontSize.lg)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = original ? 3 : 4
        let style: [NSAttributedString.Key: Any] = [
            .paragraphStyle: paragraph,
            .foregroundColor: NSColor(original ? colors.mutedForeground : colors.foreground),
            .font: font,
        ]
        if !recolor, keepSelection, self.highlight == highlight, !original {
            let suffix = (text as NSString).substring(from: old.utf16.count)
            textStorage?.append(NSAttributedString(string: suffix, attributes: style))
        } else {
            let attributed = NSMutableAttributedString(string: text, attributes: style)
            if let highlight, NSMaxRange(highlight) <= attributed.length {
                attributed.addAttributes([
                    .backgroundColor: NSColor(colors.selected),
                    .foregroundColor: NSColor(colors.foreground),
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
    var group: ResultSelectionGroup?
    var transcript: TranscriptSelection?
    var copied: ((Bool) -> Void)?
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
        view.setAccessibilityHelp(UIStrings.Popover.selectionHint)
        view.toolTip = UIStrings.Popover.selectionHint
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? ResultTextView else { return }
        view.group = group
        view.copied = copied
        view.selectionChanged = selectionChanged
        view.display(text, generation: generation, original: original,
                     highlight: focus.map { NSRange($0, in: text) }, theme: theme)
        transcript?.attach(view, at: .init(side: original ? .original : .translated, index: generation))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0,
              let view = scroll.documentView as? ResultTextView, let container = view.textContainer,
              let manager = view.layoutManager else { return nil }
        if view.frame.width != width { view.setFrameSize(NSSize(width: width, height: view.frame.height)) }
        manager.ensureLayout(for: container)
        let height = max(ceil(manager.usedRect(for: container).height), Theme.FontSize.lg)
        if view.frame.height != height { view.setFrameSize(NSSize(width: width, height: height)) }
        if height > maximumHeight { view.revealOverflow() }
        var limit = maximumHeight
        if !fixedHeight, height > maximumHeight, manager.numberOfGlyphs > 0 {
            let lineHeight = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).height
            if lineHeight > 0, lineHeight <= limit { limit = floor(limit / lineHeight) * lineHeight }
        }
        return CGSize(width: width, height: fixedHeight ? maximumHeight : min(height, limit))
    }
}
