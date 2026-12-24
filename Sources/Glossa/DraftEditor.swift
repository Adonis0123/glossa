import AppKit
import SwiftUI

// WHY: Keep marked text, undo and the insertion point in AppKit while the translation streams.
final class DraftTextView: NSTextView {
    weak var group: ResultSelectionGroup?
    var selectionChanged: ((String) -> Void)?
    var changed: ((String, Bool) -> Void)?
    var submit: (() -> Void)?
    var focusRequest: Int?
    var wantsFocus = false
    private let edits = UndoManager()
    private var readingPosition: ReadingPosition?
    var readingSize: CGFloat = Theme.FontSize.lg {
        didSet { applyReadingSize() }
    }

    private func applyReadingSize() {
        guard !hasMarkedText(), font?.pointSize != readingSize else { return }
        readingPosition = readingPosition ?? ReadingPosition(self)
        font = NSFont.systemFont(ofSize: readingSize)
    }

    override func viewWillDraw() {
        super.viewWillDraw()
        if let position = readingPosition {
            readingPosition = nil
            position.restore(in: self)
        }
    }

    override var undoManager: UndoManager? { edits }
    override var needsPanelToBecomeKey: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        group?.focus(self)
        super.mouseDown(with: event)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        guard selectionChanged != nil, !stillSelecting else { return }
        if ranges.contains(where: { $0.rangeValue.length > 0 }) { group?.focus(self) }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.selectionChanged?(ReadOnlyTextView.plainText(self.string, ranges: self.selectedRanges.map(\.rangeValue)) ?? "")
        }
    }

    override func didChangeText() {
        super.didChangeText()
        applyReadingSize()
        changed?(string, hasMarkedText())
    }

    override func unmarkText() {
        let hadMarkedText = hasMarkedText()
        super.unmarkText()
        if hadMarkedText {
            applyReadingSize()
            changed?(string, false)
        }
    }

    override func insertNewline(_ sender: Any?) {
        if hasMarkedText() || NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
            super.insertNewline(sender)
        } else if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat {
            // WHY: A held Return must not submit again after a paste gave up waiting for the key.
            return
        } else {
            submit?()
        }
    }

    // WHY: The hosting panel does not always own the front app's Edit menu.
    func handleTextCommand(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        if flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "z" {
            edits.redo()
            return true
        }
        guard flags == .command else { return false }
        if event.keyCode == 36 || event.keyCode == 76 {
            if !hasMarkedText(), !event.isARepeat { submit?() }
            return true
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "a": selectAll(nil)
        case "c": copy(nil)
        case "x": cut(nil)
        case "v": pasteAsPlainText(nil)
        case "z": edits.undo()
        default: return false
        }
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if wantsFocus { requestFocus() }
    }

    func requestFocus() {
        wantsFocus = true
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, wantsFocus, let window, window.isVisible else { return }
            wantsFocus = false
            window.makeFirstResponder(self)
        }
    }
}

struct DraftEditor: NSViewRepresentable {
    let theme = Theme.current
    let text: String
    let fontScale: CGFloat
    let focusRequest: Int
    let group: ResultSelectionGroup
    let selectionChanged: (String) -> Void
    let changed: (String, Bool) -> Void
    let submit: () -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let editor = DraftTextView(frame: .zero)
        editor.textContainer?.replaceLayoutManager(SelectionLayoutManager())
        editor.isRichText = false
        editor.importsGraphics = false
        editor.drawsBackground = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.autoresizingMask = .width
        editor.textContainerInset = .zero
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = true
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        editor.defaultParagraphStyle = paragraph
        editor.setAccessibilityLabel(UIStrings.Popover.original)
        editor.setAccessibilityHelp(UIStrings.text("Press Return to translate, or Shift-Return for a new line.",
                                                    "按回车翻译，按 Shift + 回车换行。"))
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? DraftTextView else { return }
        editor.readingSize = Theme.FontSize.lg * fontScale
        editor.group = group
        editor.selectionChanged = selectionChanged
        editor.changed = changed
        editor.submit = submit
        let colors = theme.colors
        editor.applySelectionTheme(theme)
        editor.insertionPointColor = NSColor(colors.ring)
        let foreground = NSColor(colors.foreground)
        if editor.textColor != foreground { editor.textColor = foreground }
        if !editor.string.utf16.elementsEqual(text.utf16), !editor.hasMarkedText() {
            editor.string = text
            editor.undoManager?.removeAllActions()
            editor.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
            editor.scrollRangeToVisible(editor.selectedRange())
        }
        if editor.focusRequest != focusRequest {
            editor.focusRequest = focusRequest
            editor.requestFocus()
        }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: ()) {
        guard let editor = scroll.documentView as? DraftTextView else { return }
        editor.wantsFocus = false
        editor.selectionChanged = nil
        editor.changed = nil
        editor.submit = nil
        editor.undoManager?.removeAllActions()
    }
}
