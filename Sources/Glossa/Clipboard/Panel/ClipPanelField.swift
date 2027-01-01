import AppKit
import SwiftUI

final class ClipPanelTextField: NSTextField {
    var gainedFocus: (() -> Void)?
    var wantsFocus = false
    var selectsAll = false

    override var needsPanelToBecomeKey: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        (currentEditor() as? NSTextView)?.insertionPointColor = NSColor(Theme.ring)
        gainedFocus?()
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if wantsFocus { takeFocus() }
    }

    func takeFocus() {
        wantsFocus = true
        guard let window else { return }
        wantsFocus = false
        if currentEditor() == nil { window.makeFirstResponder(self) }
        let end = stringValue.utf16.count
        currentEditor()?.selectedRange = selectsAll ? NSRange(location: 0, length: end) : NSRange(location: end, length: 0)
    }
}

struct ClipPanelField: NSViewRepresentable {
    let theme = Theme.current
    let label: String
    let placeholder: String
    @Binding var text: String
    var size = Theme.FontSize.base
    var weight = NSFont.Weight.regular
    // WHY: A new number, or a number after nil, gives this field the keyboard.
    var focus: Int?
    var selectsAll = false
    var gainedFocus: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> ClipPanelTextField {
        let field = ClipPanelTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.isAutomaticTextCompletionEnabled = false
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: ClipPanelTextField, context: Context) {
        context.coordinator.parent = self
        let colors = theme.colors, font = NSFont.systemFont(ofSize: size, weight: weight)
        if field.font != font { field.font = font }
        field.textColor = NSColor(colors.foreground)
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .foregroundColor: NSColor(colors.mutedForeground), .font: NSFont.systemFont(ofSize: size),
        ])
        field.setAccessibilityLabel(label)
        field.gainedFocus = gainedFocus
        field.selectsAll = selectsAll
        // WHY: Writing into a field that is composing would throw the unfinished word away.
        if field.stringValue != text, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            field.stringValue = text
            field.currentEditor()?.selectedRange = NSRange(location: text.utf16.count, length: 0)
        }
        if context.coordinator.focus != focus {
            context.coordinator.focus = focus
            if focus != nil { field.takeFocus() }
        }
    }

    static func dismantleNSView(_ field: ClipPanelTextField, coordinator: Coordinator) {
        field.delegate = nil
        field.gainedFocus = nil
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: ClipPanelField
        var focus: Int?

        init(_ parent: ClipPanelField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField,
                  // WHY: Half-typed pinyin would search for letters that nobody meant.
                  (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            parent.text = field.stringValue
        }
    }
}
