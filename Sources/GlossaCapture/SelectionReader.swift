import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import GlossaCore

// WHY: Use simulated Copy only when Accessibility cannot resolve the selection.
public struct SelectionReader: SelectionReading {
    public init() {}

    public func selectedText() async throws -> SourceText? { try await selectedText {} }

    public func selectedText(onMiss: @escaping @Sendable () -> Void) async throws -> SourceText? {
        try Task.checkCancellation()
        guard AXIsProcessTrusted() else { throw CaptureError.permissionDenied(.accessibility) }
        switch Self.accessibilitySelection() {
        case .text(let text):
            return Self.sourceText(text)
        case .empty(let pid) where !Self.isElectron(pid: pid):
            return nil
        case .empty, .unavailable:
            try Task.checkCancellation()
            onMiss()
            return await Self.simulatedCopy().flatMap(Self.sourceText)
        }
    }

    public enum PassiveSelection: Equatable, Sendable {
        case text(String)
        case empty
        case unavailable
        case protected
    }

    static let terminalBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "com.mitchellh.ghostty",
        "org.alacritty",
        "net.kovidgoyal.kitty",
        "com.github.wez.wezterm",
    ]

    private static let chromiumBundleIDs: Set<String> = [
        "com.google.Chrome",
        "com.google.Chrome.beta",
        "com.google.Chrome.canary",
        "com.microsoft.edgemac",
        "com.microsoft.edgemac.Beta",
        "org.chromium.Chromium",
        "com.brave.Browser",
        "com.vivaldi.Vivaldi",
        "company.thebrowser.Browser",
    ]

    // WHY: Passive floating triggers must stay strictly read-only and never synthesize Cmd+C or touch the pasteboard.
    public static func readAccessibilitySelectionOnly() async -> PassiveSelection {
        guard AXIsProcessTrusted() else { return .unavailable }
        guard let front = NSWorkspace.shared.frontmostApplication else { return .unavailable }
        let pid = front.processIdentifier
        guard pid != ProcessInfo.processInfo.processIdentifier else { return .empty }
        if let bundleID = front.bundleIdentifier, terminalBundleIDs.contains(bundleID) { return .empty }

        let first = readPassiveAX(expectedPID: pid)
        switch first {
        case .text, .protected:
            return first
        case .empty, .unavailable:
            let needsChromiumEnable = isElectron(pid: pid)
                || front.bundleIdentifier.map(chromiumBundleIDs.contains) == true
            guard needsChromiumEnable else { return first }
            _ = AccessibilityEnabler.enable(pid: pid)
            do { try await Task.sleep(for: .milliseconds(65)) } catch { return .empty }
            guard !Task.isCancelled,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return .empty }
            return readPassiveAX(expectedPID: pid)
        }
    }

    private static func readPassiveAX(expectedPID: pid_t) -> PassiveSelection {
        guard let element = AX.focusedElementReadOnly(forPID: expectedPID) else { return .unavailable }
        guard AX.string(element, kAXSubroleAttribute) != "AXSecureTextField" else { return .protected }
        switch accessibilitySelection(for: element) {
        case .text(let value): return .text(value)
        case .empty: return .empty
        case .unavailable: return .unavailable
        }
    }

    enum AccessibilitySelection: Equatable {
        case text(String)
        // WHY: Electron editors can draw their own selection while reporting an empty one.
        case empty(pid: pid_t?)
        case unavailable
    }

    static func accessibilitySelection() -> AccessibilitySelection {
        guard let element = AX.focusedElement() else { return .unavailable }
        // WHY: Never simulate Copy in a password field, including a custom Electron control.
        guard AX.string(element, kAXSubroleAttribute) != "AXSecureTextField" else { return .empty(pid: nil) }
        return accessibilitySelection(for: element)
    }

    private static func accessibilitySelection(for element: AXUIElement) -> AccessibilitySelection {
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

    // WHY: Web content may expose only a text marker. A missing marker does not prove the selection is empty.
    static func resolveWebSelection(_ direct: AccessibilitySelection, range: CFRange?, pid: pid_t?,
                                    markerText: () -> String?) -> AccessibilitySelection {
        if case .text = direct { return direct }
        if case .empty = direct, range?.length == 0 { return direct }
        guard let text = markerText() else { return direct }
        if !text.isEmpty { return .text(text) }
        return range == nil ? .empty(pid: pid) : direct
    }

    // WHY: Some editors report a selection range without AXSelectedText.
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

    static let keyCodeC: CGKeyCode = 0x08

    static func postCommandC() {
        let source = CGEventSource(stateID: .combinedSessionState)
        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCodeC, keyDown: isDown) else { continue }
            // WHY: Explicit flags so a held ⌥ from the Trigger Key does not turn this into ⌥⌘C.
            event.flags = .maskCommand
            event.post(tap: .cghidEventTap)
        }
    }
}
