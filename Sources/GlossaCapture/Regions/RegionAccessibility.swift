import ApplicationServices
import Foundation
import GlossaCore

enum RegionAccessibility {
    static func frames(_ pid: pid_t, at point: CGPoint, until deadline: ContinuousClock.Instant) -> [CGRect] {
        guard Permissions.isGranted(.accessibility) else { return [] }
        // WHY: System-wide hit testing would return the capture overlay instead of the app in the frozen window list.
        let app = AXUIElementCreateApplication(pid)
        var current: AXUIElement?
        guard setTimeout(on: app, until: deadline),
              AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &current) == .success else { return [] }

        let attributes = [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXParentAttribute] as CFArray
        var seen = Set<AXUIElement>(), frames: [CGRect] = []
        // WHY: One round trip per ancestor, with a depth limit for apps that expose a cyclic or unbounded accessibility tree.
        while let element = current, seen.count < 32, seen.insert(element).inserted, AX.pid(element) == pid {
            var values: CFArray?
            guard setTimeout(on: element, until: deadline),
                  AXUIElementCopyMultipleAttributeValues(element, attributes, [], &values) == .success,
                  let items = values as? [AnyObject], items.count == 4 else { break }
            let role = items[0] as? String
            if role == kAXWindowRole || role == kAXApplicationRole { break }
            if let frame = frame(position: items[1], size: items[2]) { frames.append(frame) }
            guard CFGetTypeID(items[3]) == AXUIElementGetTypeID() else { break }
            current = unsafeDowncast(items[3], to: AXUIElement.self)
        }
        return frames
    }

    // WHY: Only controls a person would name. Plain text has its words in its value, which is never read, and a group can span the whole page.
    private static let named: Set<String> = [
        kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole, kAXTextFieldRole, kAXTextAreaRole,
        kAXComboBoxRole, kAXSliderRole, kAXIncrementorRole, kAXDisclosureTriangleRole, kAXColorWellRole, kAXMenuItemRole, kAXMenuBarItemRole,
        kAXProgressIndicatorRole, kAXImageRole, "AXLink", "AXHeading", "AXSwitch", "AXTab",
    ]

    static func subject(_ pid: pid_t, at point: CGPoint, in window: CGRect, until deadline: ContinuousClock.Instant) -> NamedElement? {
        let app = AXUIElementCreateApplication(pid)
        var current: AXUIElement?
        guard setTimeout(on: app, until: deadline),
              AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &current) == .success,
              // WHY: A panel can close after the screen froze. The app would then name what lay behind it, which the picture never showed.
              let hit = current, self.window(of: hit, until: deadline)?.isClose(to: window) == true else { return nil }
        let attributes = [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXParentAttribute,
                          kAXTitleAttribute, kAXDescriptionAttribute, kAXRoleDescriptionAttribute] as CFArray
        // WHY: The words and the picture inside a button answer first. The button itself is a few steps out.
        for _ in 0..<8 {
            var values: CFArray?
            guard let element = current, AX.pid(element) == pid, setTimeout(on: element, until: deadline),
                  AXUIElementCopyMultipleAttributeValues(element, attributes, [], &values) == .success,
                  let items = values as? [AnyObject], items.count == 7, let role = items[0] as? String,
                  role != kAXWindowRole, role != kAXApplicationRole else { return nil }
            let name = [items[4], items[5]].lazy.compactMap { $0 as? String }.first { !$0.allSatisfy(\.isWhitespace) } ?? ""
            // WHY: An icon without a name says less than the button around it.
            if named.contains(role), !name.isEmpty || role != kAXImageRole, let frame = frame(position: items[1], size: items[2]) {
                return NamedElement(role: items[6] as? String ?? "", name: name, frame: frame, point: point)
            }
            guard CFGetTypeID(items[3]) == AXUIElementGetTypeID() else { return nil }
            current = unsafeDowncast(items[3], to: AXUIElement.self)
        }
        return nil
    }

    private static func window(of element: AXUIElement, until deadline: ContinuousClock.Instant) -> CGRect? {
        var value: CFTypeRef?
        guard setTimeout(on: element, until: deadline),
              AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let window = unsafeDowncast(value, to: AXUIElement.self)
        var values: CFArray?
        guard setTimeout(on: window, until: deadline),
              AXUIElementCopyMultipleAttributeValues(window, [kAXPositionAttribute, kAXSizeAttribute] as CFArray, [], &values) == .success,
              let items = values as? [AnyObject], items.count == 2 else { return nil }
        return frame(position: items[0], size: items[1])
    }

    private static func setTimeout(on element: AXUIElement, until deadline: ContinuousClock.Instant) -> Bool {
        // WHY: AX timeouts apply to one instance only. Zero would restore the global default instead of stopping.
        let remaining = Float((deadline - .now) / .seconds(1))
        return remaining > 0 && AXUIElementSetMessagingTimeout(element, min(remaining, AX.messagingTimeout)) == .success
    }

    private static func frame(position: AnyObject, size: AnyObject) -> CGRect? {
        guard CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(position, to: AXValue.self), .cgPoint, &origin),
              AXValueGetValue(unsafeDowncast(size, to: AXValue.self), .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }
}

extension CGRect {
    func isClose(to other: CGRect) -> Bool {
        max(abs(minX - other.minX), abs(minY - other.minY), abs(maxX - other.maxX), abs(maxY - other.maxY)) <= 2
    }
}
