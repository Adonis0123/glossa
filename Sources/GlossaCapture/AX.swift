import AppKit
import ApplicationServices
import Foundation
import Synchronization

/// Thin typed wrappers over the Accessibility C API. Every call is synchronous and may block
/// up to the messaging timeout, so callers keep them off the main actor where they can.
enum AX {
    /// A hung app must not block a key press for long.
    static let messagingTimeout: Float = 0.25

    /// AXUIElement is an immutable reference; the Accessibility API is safe to call from any thread.
    nonisolated(unsafe) static let systemWide: AXUIElement = {
        let element = AXUIElementCreateSystemWide()
        // On the system-wide element this sets the global timeout for every element.
        AXUIElementSetMessagingTimeout(element, messagingTimeout)
        return element
    }()

    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = value(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    static func int(_ element: AXUIElement, _ attribute: String) -> Int? {
        (value(element, attribute) as? NSNumber)?.intValue
    }

    static func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success else { return nil }
        return settable.boolValue
    }

    static func parameterized(_ element: AXUIElement, _ attribute: String, _ parameter: CFTypeRef) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, attribute as CFString, parameter, &value) == .success else { return nil }
        return value
    }

    static func parameterizedNames(_ element: AXUIElement) -> Set<String> {
        var names: CFArray?
        guard AXUIElementCopyParameterizedAttributeNames(element, &names) == .success, let names = names as? [String] else { return [] }
        return Set(names)
    }

    static func element(at point: CGPoint) -> AXUIElement? {
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &element) == .success else { return nil }
        return element
    }

    /// The focused app's element. The system-wide query sometimes fails with kAXErrorCannotComplete,
    /// so fall back to the frontmost application.
    static func focusedApplication() -> AXUIElement? {
        if let app = element(systemWide, kAXFocusedApplicationAttribute) { return app }
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        return app
    }

    /// The focused UI element, enabling the focused app's tree first if it is Chromium or Electron.
    static func focusedElement() -> AXUIElement? {
        guard let app = focusedApplication() else { return element(systemWide, kAXFocusedUIElementAttribute) }
        if let pid = pid(app) { AccessibilityEnabler.enable(pid: pid) }
        return element(app, kAXFocusedUIElementAttribute) ?? element(systemWide, kAXFocusedUIElementAttribute)
    }

    static func pid(_ element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return nil }
        return pid
    }

    static func range(_ value: CFTypeRef?) -> CFRange? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cfRange, &range) else { return nil }
        return range
    }

    static func value(range: CFRange) -> AXValue? {
        var range = range
        return AXValueCreate(.cfRange, &range)
    }

    static func value(point: CGPoint) -> AXValue? {
        var point = point
        return AXValueCreate(.cgPoint, &point)
    }
}

/// Chromium and Electron build their accessibility tree only when asked. Setting
/// `AXManualAccessibility` asks for it without the window-manager side effects of
/// `AXEnhancedUserInterface`. Other apps reject the attribute, which is harmless.
public enum AccessibilityEnabler {
    private static let enabled = Mutex<Set<pid_t>>([])

    /// Enables the app's tree once per pid. Returns true the first time, when the tree may still be building.
    @discardableResult
    public static func enable(pid: pid_t) -> Bool {
        let isNew = enabled.withLock { $0.insert(pid).inserted }
        guard isNew else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, AX.messagingTimeout)
        return AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success
    }
}
