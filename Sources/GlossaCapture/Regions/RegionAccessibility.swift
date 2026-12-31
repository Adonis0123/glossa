import ApplicationServices
import Foundation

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
