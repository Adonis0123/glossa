import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import GlossaCore

/// Reads the selection via Accessibility, falling back to a simulated ⌘C that restores the clipboard.
public struct SelectionReader: SelectionReading {
    public init() {}

    public func selectedText() async throws -> SourceText? {
        try Task.checkCancellation()
        guard AXIsProcessTrusted() else { throw CaptureError.permissionDenied(.accessibility) }
        switch Self.accessibilitySelection() {
        case .text(let text):
            return Self.sourceText(text)
        case .empty(let pid) where !Self.isElectron(pid: pid):
            return nil
        case .empty, .unavailable:
            try Task.checkCancellation()
            return await Self.simulatedCopy().flatMap(Self.sourceText)
        }
    }

    enum AccessibilitySelection: Equatable {
        case text(String)
        /// The focused element reports its selection and it is empty. Electron editors such as
        /// VS Code's draw their own selection and always report empty, so this carries the app.
        case empty(pid: pid_t?)
        /// No focused element, or it does not report a selection.
        case unavailable
    }

    static func accessibilitySelection() -> AccessibilitySelection {
        guard let element = AX.focusedElement() else { return .unavailable }
        // Never simulate Copy in a password field, including a custom Electron control.
        guard AX.string(element, kAXSubroleAttribute) != "AXSecureTextField" else { return .empty(pid: nil) }
        let selected = AX.string(element, kAXSelectedTextAttribute)
        if let selected, !selected.isEmpty { return .text(selected) }
        guard !Task.isCancelled else { return .unavailable }
        let range = AX.range(AX.value(element, kAXSelectedTextRangeAttribute))
        let pid = AX.pid(element)
        let direct = resolveEmptySelection(reportsText: selected != nil, range: range, pid: pid) { span in
            guard let value = AX.value(range: span) else { return nil }
            return AX.parameterized(element, kAXStringForRangeParameterizedAttribute, value) as? String
        }
        guard !Task.isCancelled else { return .unavailable }
        return resolveWebSelection(direct, range: range, pid: pid) {
            guard let marker = AX.value(element, "AXSelectedTextMarkerRange"),
                  CFGetTypeID(marker) == AXTextMarkerRangeGetTypeID() else { return nil }
            return AX.parameterized(element, "AXStringForTextMarkerRange", marker) as? String
        }
    }

    /// Web content can return only a text-marker range. Read it from the
    /// focused element alone. A missing marker is not evidence of a caret.
    static func resolveWebSelection(_ direct: AccessibilitySelection, range: CFRange?, pid: pid_t?,
                                    markerText: () -> String?) -> AccessibilitySelection {
        if case .text = direct { return direct }
        if case .empty = direct, range?.length == 0 { return direct }
        guard let text = markerText() else { return direct }
        if !text.isEmpty { return .text(text) }
        return range == nil ? .empty(pid: pid) : direct
    }

    /// Some editors expose a nonempty range without AXSelectedText. Read just that
    /// span before considering a clipboard transaction. A zero length is a caret.
    static func resolveEmptySelection(reportsText: Bool, range: CFRange?, pid: pid_t?,
                                      read: (CFRange) -> String?) -> AccessibilitySelection {
        guard let range, range.location >= 0, range.location != NSNotFound,
              range.length >= 0, range.length <= Int.max - range.location else {
            return reportsText ? .empty(pid: pid) : .unavailable
        }
        guard range.length != 0 else { return .empty(pid: pid) }
        guard let text = read(range), !text.isEmpty else { return .unavailable }
        return .text(text)
    }

    /// Whether the app bundles Electron, whose editors may not expose their selection.
    static func isElectron(pid: pid_t?) -> Bool {
        guard let pid, let bundle = NSRunningApplication(processIdentifier: pid)?.bundleURL else { return false }
        let framework = bundle.appending(path: "Contents/Frameworks/Electron Framework.framework")
        return FileManager.default.fileExists(atPath: framework.path)
    }

    @MainActor
    static func simulatedCopy() async -> String? {
        await SimulatedCopy.copiedString(from: SystemPasteboard(), target: .frontmost(), postCopy: postCommandC)
    }

    static func sourceText(_ text: String) -> SourceText? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : SourceText(text: trimmed, origin: .selection)
    }

    /// kVK_ANSI_C
    static let keyCodeC: CGKeyCode = 0x08

    static func postCommandC() {
        let source = CGEventSource(stateID: .combinedSessionState)
        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCodeC, keyDown: isDown) else { continue }
            // Explicit flags so a held ⌥ from the Trigger Key does not turn this into ⌥⌘C.
            event.flags = .maskCommand
            event.post(tap: .cghidEventTap)
        }
    }
}
