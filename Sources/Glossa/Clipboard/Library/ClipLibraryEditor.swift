import AppKit
import GlossaCore
import SwiftUI

// WHY: The plain background covers the line spacing too, so blanks on neighbouring lines would melt into one block.
final class ClipLibraryLayoutManager: SelectionLayoutManager {
    var blankFill: NSColor?

    override func fillBackgroundRectArray(_ rects: UnsafePointer<NSRect>, count: Int, forCharacterRange range: NSRange, color: NSColor) {
        guard color == blankFill else { return super.fillBackgroundRectArray(rects, count: count, forCharacterRange: range, color: color) }
        for rect in UnsafeBufferPointer(start: rects, count: count) {
            let height = min(rect.height, Theme.FontSize.md + 5)
            NSBezierPath(roundedRect: NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: height),
                         xRadius: Theme.Radius.sm, yRadius: Theme.Radius.sm).fill()
        }
    }
}

final class ClipLibraryTextView: NSTextView, @preconcurrency NSTextStorageDelegate {
    var changed: ((String, Bool) -> Void)?
    // WHY: Set for private items. AppKit's own copy would put the text into the history as an ordinary clip.
    var copyPrivately: ((String) -> Void)?
    var focusRequest = 0
    private let edits = UndoManager()

    // WHY: Its own undo stack. The window's one brings back deleted items.
    override var undoManager: UndoManager? { edits }

    func textStorage(_ storage: NSTextStorage, willProcessEditing mask: NSTextStorageEditActions, range: NSRange, changeInLength delta: Int) {
        if mask.contains(.editedCharacters) { ClipProse.writing.apply(to: storage, in: range) }
    }

    override func didChangeText() {
        super.didChangeText()
        changed?(string, hasMarkedText())
        markBlanks()
    }

    override func unmarkText() {
        let wasComposing = hasMarkedText()
        super.unmarkText()
        if wasComposing { changed?(string, false) }
    }

    // WHY: Copied text arrives with fonts and colours that a plain item cannot keep.
    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }

    // WHY: False means the item is not private and AppKit may copy. Tests call this one, because AppKit's copy always writes the real clipboard.
    func copySelectionPrivately() -> Bool {
        guard let copyPrivately else { return false }
        if let text = ReadOnlyTextView.plainText(string, ranges: selectedRanges.map(\.rangeValue)), !text.isEmpty { copyPrivately(text) }
        return true
    }

    override func copy(_ sender: Any?) { if !copySelectionPrivately() { super.copy(sender) } }
    override func cut(_ sender: Any?) { if copySelectionPrivately() { delete(sender) } else { super.cut(sender) } }

    func markBlanks() {
        guard let layoutManager, !hasMarkedText() else { return }
        let length = string.utf16.count
        layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: length))
        layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: length))
        // WHY: The search runs on every key press. Nobody writes blanks into a pasted log.
        guard length < 50_000 else { return }
        let fill = NSColor(Theme.selected)
        (layoutManager as? ClipLibraryLayoutManager)?.blankFill = fill
        for range in ClipLibraryText.blanks(in: string) {
            layoutManager.addTemporaryAttributes([.backgroundColor: fill, .foregroundColor: NSColor(Theme.accentForeground)],
                                                 forCharacterRange: range)
        }
    }
}

struct ClipLibraryEditor: NSViewRepresentable {
    let theme = Theme.current
    let text: String
    let focusRequest: Int
    var copyPrivately: ((String) -> Void)?
    let changed: (String, Bool) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let editor = ClipLibraryTextView(frame: .zero)
        editor.textContainer?.replaceLayoutManager(ClipLibraryLayoutManager())
        editor.layoutManager?.allowsNonContiguousLayout = true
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
        editor.textContainerInset = NSSize(width: 0, height: 2)
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = true
        editor.font = ClipProse.writing.font
        editor.defaultParagraphStyle = ClipProse.writing.style()
        editor.typingAttributes[.paragraphStyle] = ClipProse.writing.style()
        editor.textStorage?.delegate = editor
        editor.setAccessibilityLabel(UIStrings.text("Text", "正文"))
        editor.focusRequest = focusRequest
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? ClipLibraryTextView else { return }
        editor.changed = changed
        editor.copyPrivately = copyPrivately
        editor.applySelectionTheme(theme)
        editor.insertionPointColor = NSColor(theme.colors.ring)
        let foreground = NSColor(theme.colors.foreground)
        if editor.textColor != foreground { editor.textColor = foreground }
        if !editor.hasMarkedText(), !editor.string.utf16.elementsEqual(text.utf16) {
            editor.string = text
            editor.undoManager?.removeAllActions()
            editor.setSelectedRange(NSRange(location: 0, length: 0))
        }
        editor.markBlanks()
        guard editor.focusRequest != focusRequest else { return }
        editor.focusRequest = focusRequest
        DispatchQueue.main.async { [weak editor] in if let editor { editor.window?.makeFirstResponder(editor) } }
    }
}
