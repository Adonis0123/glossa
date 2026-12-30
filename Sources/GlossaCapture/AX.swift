import AppKit
import ApplicationServices
import Foundation
import Synchronization

// WHY: Synchronous Accessibility calls can stall the main actor until the messaging timeout.
enum AX {
    static let messagingTimeout: Float = 0.25

    // WHY: AXUIElement is an immutable reference that can cross threads.
    nonisolated(unsafe) static let systemWide: AXUIElement = {
        let element = AXUIElementCreateSystemWide()
        // WHY: On the system-wide element this sets the global timeout for every element.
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

    // WHY: Chromium-based apps rename the framework, as in “Lark Framework”, so match its shape instead of a list of apps.
    static func hasWebEngine(pid: pid_t) -> Bool {
        guard let bundle = NSRunningApplication(processIdentifier: pid)?.bundleURL else { return false }
        let names = try? FileManager.default.contentsOfDirectory(atPath: bundle.appending(path: "Contents/Frameworks").path)
        return names?.contains { $0.hasSuffix(" Framework.framework") } == true
    }

    static func children(_ element: AXUIElement) -> [AXUIElement] { value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }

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

    // WHY: The system-wide query can fail with kAXErrorCannotComplete even for the frontmost app.
    static func focusedApplication() -> AXUIElement? {
        if let app = element(systemWide, kAXFocusedApplicationAttribute) { return app }
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        return app
    }

    static func focusedElement() -> AXUIElement? {
        guard let app = focusedApplication() else { return element(systemWide, kAXFocusedUIElementAttribute) }
        if let pid = pid(app) { AccessibilityEnabler.enable(pid: pid) }
        return element(app, kAXFocusedUIElementAttribute) ?? element(systemWide, kAXFocusedUIElementAttribute)
    }

    static func focusedElementReadOnly(forPID targetPID: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(targetPID)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        guard let focused = element(app, kAXFocusedUIElementAttribute),
              pid(focused) == targetPID else {
            return nil
        }
        return focused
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

// WHY: Chromium builds its tree on demand. AXManualAccessibility avoids the window changes caused by AXEnhancedUserInterface.
public enum AccessibilityEnabler {
    private static let enabled = Mutex<[pid_t: ContinuousClock.Instant]>([:])

    // WHY: Chromium waits up to two seconds after the first request before it builds the tree.
    static func treeWait(pid: pid_t) -> Duration {
        guard let since = enabled.withLock({ $0[pid] }), .now - since > .seconds(3) else { return .milliseconds(2500) }
        return .milliseconds(700)
    }

    /// Returns true only when the first enable attempt for this PID succeeds.
    @discardableResult
    public static func enable(pid: pid_t) -> Bool {
        let isNew = enabled.withLock { known in
            guard known[pid] == nil else { return false }
            known[pid] = .now
            return true
        }
        guard isNew else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, AX.messagingTimeout)
        return AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success
    }
}
