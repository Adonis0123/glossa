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
        // WHY: A late simulated Copy must not undo an explicit copy.
        guard item.setString(text, forType: .string),
              item.setString(AppIdentity.bundleID, forType: .init("org.nspasteboard.source")) else { return false }
        if localOnly { pasteboard.prepareForNewContents(with: .currentHostOnly) }
        else { pasteboard.clearContents() }
        return pasteboard.writeObjects([item])
    }
}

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

// WHY: Full-text actions are deliberately separate from the responder chain's Copy Selection.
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
            } else if shortTitle != nil {
                actionButton
                    .buttonStyle(CopyActionStyle(prominent: prominent, feedback: feedback.success))
                    .help(title)
            } else {
                actionButton
                    .buttonStyle(CopyActionStyle(prominent: prominent, feedback: feedback.success))
            }
        }
        .accessibilityLabel(feedback.success.map { $0 ? UIStrings.Popover.copied : UIStrings.Popover.copyFailed } ?? title)
        .disabled(text.isEmpty)
        .animation(iconOnly && !reducedMotion ? Theme.Motion.feedback : nil, value: feedback.success)
        .onChange(of: text) { feedback.clear() }
    }

    private var symbol: String {
        guard let success = feedback.success else { return "doc.on.doc" }
        return success ? "checkmark" : "exclamationmark.triangle"
    }

    private func buttonContent(_ labelText: String, symbolName: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbolName)
                .font(.system(size: 13.5, weight: .medium))
            Text(labelText)
                .font(.system(size: Theme.FontSize.base, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }

    private var actionButton: some View {
        let idleTitle = shortTitle ?? title
        let hasFeedback = feedback.success != nil
        let doneTitle = feedback.success == false ? UIStrings.Popover.copyFailed : UIStrings.Popover.copied
        let doneSymbol = feedback.success == false ? "exclamationmark.triangle" : "checkmark"
        return Button(action: copy) {
            ZStack {
                buttonContent(idleTitle, symbolName: "doc.on.doc")
                buttonContent(UIStrings.Popover.copied, symbolName: "checkmark")
                buttonContent(UIStrings.Popover.copyFailed, symbolName: "exclamationmark.triangle")
            }
            .hidden()
            .overlay {
                ZStack {
                    buttonContent(idleTitle, symbolName: "doc.on.doc")
                        .opacity(hasFeedback ? 0 : 1)
                        .scaleEffect(!reducedMotion && hasFeedback ? 0.92 : 1)

                    buttonContent(doneTitle, symbolName: doneSymbol)
                        .opacity(hasFeedback ? 1 : 0)
                        .scaleEffect(!reducedMotion && !hasFeedback ? 0.92 : 1)
                }
                .animation(reducedMotion ? nil : Theme.Motion.feedback, value: feedback.success)
            }
        }
    }

    private func copy() { feedback.record(TextClipboard.write(text)) }

}

// WHY: AppKit ignores selectedTextAttributes in inactive windows. White translated glyphs still need a dark fill.
class SelectionLayoutManager: NSLayoutManager {
    var inactiveFill: NSColor?
    var lookupHighlightRange: NSRange?

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let highlight = lookupHighlightRange, highlight.length > 0,
              let storage = textStorage, NSMaxRange(highlight) <= storage.length,
              let container = textContainers.first else { return }
        let fullGlyphs = glyphRange(forCharacterRange: highlight, actualCharacterRange: nil)
        let visibleGlyphs = NSIntersectionRange(fullGlyphs, glyphsToShow)
        guard visibleGlyphs.length > 0 else { return }
        let unselected = NSRange(location: NSNotFound, length: 0)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        enumerateEnclosingRects(forGlyphRange: visibleGlyphs, withinSelectedGlyphRange: unselected, in: container) { raw, _ in
            let rect = raw.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -2.5, dy: -0.5)
            guard rect.width > 1, rect.height > 1 else { return }
            MainActor.assumeIsolated {
                Theme.PopoverChrome.nsLookupWash.setFill()
                NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
                let underline = CGRect(x: rect.minX + 1.5, y: rect.maxY - 1.5, width: max(0, rect.width - 3), height: 1.5)
                Theme.PopoverChrome.nsLookupUnderline.setFill()
                NSBezierPath(roundedRect: underline, xRadius: 0.75, yRadius: 0.75).fill()
            }
        }
    }

    override func fillBackgroundRectArray(_ rects: UnsafePointer<NSRect>, count: Int,
                                          forCharacterRange range: NSRange, color: NSColor) {
        let inactive = color == .unemphasizedSelectedContentBackgroundColor || color == .unemphasizedSelectedTextBackgroundColor
        guard inactive, let inactiveFill else {
            super.fillBackgroundRectArray(rects, count: count, forCharacterRange: range, color: color)
            return
        }
        // WHY: TextKit has already set the fill, and the colour argument is informational.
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
            .foregroundColor: NSColor(theme.colors.primaryForeground),
        ]
        needsDisplay = true
    }
}

// WHY: Rich text would carry invisible glyphs and pixel-sized fonts from image panes.
class ReadOnlyTextView: NSTextView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // WHY: Joining disjoint selections can invent words. Validate UTF-16 ranges against complete characters.
    static func plainText(_ text: String, ranges: [NSRange],
                          extract: (NSString, NSRange) -> String = { $0.substring(with: $1) }) -> String? {
        let value = text as NSString
        var parts: [String] = []
        for range in ranges.sorted(by: { $0.location < $1.location }) {
            guard range.length > 0, range.location != NSNotFound, range.location >= 0,
                  range.location <= value.length, range.length <= value.length - range.location else { continue }
            let complete = value.rangeOfComposedCharacterSequences(for: range)
            parts.append(extract(value, complete))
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

    // WHY: A non-activating panel may not own the front application's Edit menu.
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
        // WHY: macOS Accessibility can ask about a nil selector when probing optional attributes.
        guard let selector else { return false }
        // WHY: Let the image window handle Paste even when read-only text has focus.
        if Self.pasteSelectors.contains(selector) { return false }
        return super.responds(to: selector)
    }

    private nonisolated static let pasteSelectors: Set<Selector> = [
        #selector(NSText.paste(_:)), #selector(NSTextView.pasteAsPlainText(_:)), #selector(NSTextView.pasteAsRichText(_:)),
    ]
}
