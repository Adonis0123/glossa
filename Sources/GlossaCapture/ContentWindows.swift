import AppKit

// WHY: A snip shows what the user reads on screen and leaves out the tools used to take it. This is the only place that decides which is which.
// A titled window is always content, so a new one needs nothing here. A borderless panel is a tool until it adopts this.
@MainActor
package protocol ContentPanel: NSPanel {}

extension NSWindow {
    package var isContent: Bool { self is any ContentPanel || styleMask.contains(.titled) || isMenu }

    // WHY: AppKit draws an open menu in two windows of its own, the items and a glass window behind them. A picture needs both.
    // Glossa's own tools at this level are all panels.
    var isMenu: Bool { level == .popUpMenu && !((parent ?? self) is NSPanel) }

    var isOnScreen: Bool { isVisible && isOnActiveSpace && windowNumber > 0 }
}

@MainActor
package enum ContentWindows {
    // WHY: Pins are missing here. Their board knows which ones are hidden, and other captures show pins but not this content.
    package static var ids: Set<CGWindowID> {
        Set((NSApp?.windows ?? []).filter { $0.isContent && $0.isOnScreen }.map { CGWindowID($0.windowNumber) })
    }

    package static var menuIDs: Set<CGWindowID> {
        Set((NSApp?.windows ?? []).filter { $0.isMenu && $0.isOnScreen }.map { CGWindowID($0.windowNumber) })
    }

    // WHY: The glass window is much larger than the menu because it also holds the shadow. Snapping must use the menu's own edges.
    static var menuFrames: [CGWindowID: CGRect] {
        let height = NSScreen.screens.first?.frame.maxY ?? 0
        return (NSApp?.windows ?? []).filter { $0.isMenu && $0.isOnScreen }.reduce(into: [:]) { frames, window in
            // WHY: A submenu is also a child of the menu that opened it. Only the glass window surrounds its parent.
            let menu = window.parent.map(\.frame).flatMap { window.frame.contains($0) ? $0 : nil } ?? window.frame
            frames[CGWindowID(window.windowNumber)] = CGRect(x: menu.minX, y: height - menu.maxY, width: menu.width, height: menu.height)
        }
    }
}

// WHY: An open menu takes every click and key, even from a window above it. A frozen screen must close it before the user can choose an area.
@MainActor
package final class OpenMenus: NSObject {
    private static let shared = OpenMenus()
    private weak var latest: NSMenu?

    package static func watch() {
        NotificationCenter.default.removeObserver(shared)
        NotificationCenter.default.addObserver(shared, selector: #selector(began), name: NSMenu.didBeginTrackingNotification, object: nil)
    }

    // WHY: Call this once the frozen picture covers the screen. Any earlier, the menu would vanish and come back.
    package static func close() { shared.latest?.cancelTrackingWithoutAnimation() }

    @objc private func began(_ note: Notification) { latest = note.object as? NSMenu }
}
