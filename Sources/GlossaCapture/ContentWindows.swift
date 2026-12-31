import AppKit

// WHY: A snip shows what the user reads on screen and leaves out the tools used to take it. This is the only place that decides which is which.
// A titled window is always content, so a new one needs nothing here. A borderless panel is a tool until it adopts this.
@MainActor
package protocol ContentPanel: NSPanel {}

extension NSWindow {
    package var isContent: Bool { self is any ContentPanel || styleMask.contains(.titled) }

    var isOnScreen: Bool { isVisible && isOnActiveSpace && windowNumber > 0 }
}

@MainActor
package enum ContentWindows {
    // WHY: Pins are missing here. Their board knows which ones are hidden, and other captures show pins but not this content.
    package static var ids: Set<CGWindowID> {
        Set((NSApp?.windows ?? []).filter { $0.isContent && $0.isOnScreen }.map { CGWindowID($0.windowNumber) })
    }
}
