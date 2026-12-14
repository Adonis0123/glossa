import AppKit
import GlossaCore
import SwiftUI

@MainActor
enum TextClipboard {
    private static var destination: NSPasteboard {
        #if DEBUG
        if Bundle.main.bundleIdentifier == LaunchContext.previewID { return PreviewSandbox.board }
        #endif
        return .general
    }

    @discardableResult
    static func write(_ text: String, to pasteboard: NSPasteboard? = nil, localOnly: Bool = false) -> Bool {
        guard !text.isEmpty else { return false }
        let pasteboard = pasteboard ?? destination
        let item = NSPasteboardItem()
        // A late simulated Copy must not undo an explicit copy from the nonactivating panel.
        guard item.setString(text, forType: .string),
              item.setString(AppIdentity.bundleID, forType: .init("org.nspasteboard.source")) else { return false }
        if localOnly { pasteboard.prepareForNewContents(with: .currentHostOnly) }
        else { pasteboard.clearContents() }
        return pasteboard.writeObjects([item])
    }
}

/// The button, the keyboard and the text view's Copy menu report the same operation.
@MainActor
@Observable
final class CopyFeedback {
    private(set) var success: Bool?
    @ObservationIgnored private var expiry: Task<Void, Never>?

    func record(_ succeeded: Bool) {
        expiry?.cancel()
        success = succeeded
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1.2)) } catch { return }
            self?.success = nil
        }
    }

    func clear() {
        expiry?.cancel()
        success = nil
    }
}

/// Full-text actions are deliberately separate from the responder chain's Copy Selection.
struct CopyButton: View {
    let title: String
    let text: String
    var shortTitle: String?
    var iconOnly = false
    var prominent = false
    var confirmation: CopyFeedback?
    @ViewState private var local = CopyFeedback()
    private var feedback: CopyFeedback { confirmation ?? local }
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        Group {
            if iconOnly {
                IconAction(title, symbol, feedback: feedback.success, action: copy)
                    .contentTransition(reducedMotion ? .identity : .symbolEffect(.replace))
            } else {
                actionButton.buttonStyle(CopyActionStyle(prominent: prominent, feedback: feedback.success))
            }
        }
        .accessibilityLabel(feedback.success.map { $0 ? UIStrings.Popover.copied : UIStrings.Popover.copyFailed } ?? title)
        .help(title)
        .disabled(text.isEmpty)
        .animation(iconOnly && !reducedMotion ? Theme.Motion.feedback : nil, value: feedback.success)
        .onChange(of: text) { feedback.clear() }
    }

    private var symbol: String {
        guard let success = feedback.success else { return "doc.on.doc" }
        return success ? "checkmark" : "exclamationmark.triangle"
    }

    private var actionButton: some View {
        Button(action: copy) {
            // Reserve both widths, but draw just one label throughout the change.
            ZStack {
                Label(shortTitle ?? title, systemImage: "doc.on.doc")
                Label(UIStrings.Popover.copied, systemImage: "checkmark")
            }
            .hidden()
            .overlay {
                Label {
                    Text(feedback.success.map { $0 ? UIStrings.Popover.copied : UIStrings.Popover.copyFailed }
                         ?? shortTitle ?? title)
                        .lineLimit(1).minimumScaleFactor(0.75)
                } icon: {
                    Image(systemName: symbol)
                        .contentTransition(.identity)
                        .animation(reducedMotion ? nil : Theme.Motion.feedback) { icon in
                            icon.scaleEffect(!reducedMotion && feedback.success == true ? 1.12 : 1)
                        }
                }
            }
        }
    }

    private func copy() { feedback.record(TextClipboard.write(text)) }

}

/// AppKit ignores selectedTextAttributes in an inactive window. On image panes
/// the translated glyphs still use white ink, which needs the same dark fill.
class SelectionLayoutManager: NSLayoutManager {
    var inactiveFill: NSColor?

    override func fillBackgroundRectArray(_ rects: UnsafePointer<NSRect>, count: Int,
                                          forCharacterRange range: NSRange, color: NSColor) {
        let inactive = color == .unemphasizedSelectedContentBackgroundColor || color == .unemphasizedSelectedTextBackgroundColor
        guard inactive, let inactiveFill else {
            super.fillBackgroundRectArray(rects, count: count, forCharacterRange: range, color: color)
            return
        }
        // TextKit has already set the fill, and the colour argument is informational.
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        inactiveFill.setFill()
        super.fillBackgroundRectArray(rects, count: count, forCharacterRange: range, color: inactiveFill)
    }
}

extension NSTextView {
    func applySelectionTheme(_ theme: ColorTheme, image: Bool = false) {
        let fill = NSColor(theme.colors.primary)
        let manager = layoutManager as? SelectionLayoutManager
        manager?.inactiveFill = image ? fill : NSColor(theme.colors.ring).withAlphaComponent(0.16)
        guard selectedTextAttributes[.backgroundColor] as? NSColor != fill else { return }
        selectedTextAttributes = [
            .backgroundColor: fill,
            .foregroundColor: NSColor(Theme.primaryForeground),
        ]
        needsDisplay = true
    }
}

/// Shared by the popover and both image panes. Only plain text should reach the pasteboard:
/// image text uses invisible glyphs and pixel-sized fonts.
class ReadOnlyTextView: NSTextView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Distinct selections must not paste as a single invented word. NSTextView uses
    /// UTF-16, so range validation must include the entire composed character.
    static func plainText(_ text: String, ranges: [NSRange]) -> String? {
        let value = text as NSString
        var parts: [String] = []
        for range in ranges.sorted(by: { $0.location < $1.location }) {
            guard range.length > 0, range.location != NSNotFound, range.location >= 0,
                  range.location <= value.length, range.length <= value.length - range.location else { continue }
            let complete = value.rangeOfComposedCharacterSequences(for: range)
            parts.append(value.substring(with: complete))
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    var selectedText: String? {
        Self.plainText(string, ranges: selectedRanges.map(\.rangeValue))
    }

    var copied: ((Bool) -> Void)?
    var copyDestination: NSPasteboard?
    override func copy(_ sender: Any?) {
        guard let selectedText else { return }
        let success = TextClipboard.write(selectedText, to: copyDestination)
        copied?(success)
        if !success { NSSound.beep() }
    }

    /// A non-activating panel may not own the front application's Edit menu.
    func handleTextCommand(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "c" where selectedText != nil: copy(nil)
        case "a": selectAll(nil)
        default: return false
        }
        return true
    }

    override func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let selectedText, types.contains(.string) || types.contains(.init("NSStringPboardType")) else { return false }
        return pasteboard.setString(selectedText, forType: .string)
    }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        super.writablePasteboardTypes.filter { $0 == .string || $0.rawValue == "NSStringPboardType" }
    }

    override func responds(to selector: Selector!) -> Bool {
        // macOS Accessibility can ask about a nil selector when probing optional attributes.
        guard let selector else { return false }
        // Let the image window handle Paste even when read-only text has focus.
        if Self.pasteSelectors.contains(selector) { return false }
        return super.responds(to: selector)
    }

    private nonisolated static let pasteSelectors: Set<Selector> = [
        #selector(NSText.paste(_:)), #selector(NSTextView.pasteAsPlainText(_:)), #selector(NSTextView.pasteAsRichText(_:)),
    ]
}
