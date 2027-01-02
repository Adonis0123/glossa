import AppKit
import Testing
@testable import Glossa

// WHY: Tests run on a Mac somebody is using. Windows still open for AppKit and for the checks, but stay transparent, let clicks through and never take the keyboard.
// Call this from `init` of a suite that shows or clicks a window. Some production code makes and orders its window in one call, so the change sits below it.
@MainActor func keepWindowsOffScreen() { NSWindow.silenced }

extension NSWindow {
    fileprivate static let silenced: Void = {
        for (original, quiet) in [
            (#selector(orderFrontRegardless), #selector(quietOrderFrontRegardless)),
            (#selector(order(_:relativeTo:)), #selector(quietOrder(_:relativeTo:))),
            (#selector(setter: alphaValue), #selector(quietSetAlpha)),
            (#selector(NSWindow.makeKey), #selector(quietMakeKey)),
        ] {
            method_exchangeImplementations(class_getInstanceMethod(NSWindow.self, original)!, class_getInstanceMethod(NSWindow.self, quiet)!)
        }
    }()

    // WHY: After the exchange each name below reaches AppKit's own code.
    @objc private func quietOrderFrontRegardless() {
        hide()
        quietOrderFrontRegardless()
    }

    @objc private func quietOrder(_ place: OrderingMode, relativeTo other: Int) {
        if place != .out { hide() }
        quietOrder(place, relativeTo: other)
    }

    @objc private func quietSetAlpha(_ alpha: CGFloat) { quietSetAlpha(isVisible ? 0 : alpha) }

    @objc private func quietMakeKey() {}

    private func hide() {
        quietSetAlpha(0)
        // WHY: The tooltip promises this itself, and a test checks it.
        if !(self is HUDTooltipPanel) { ignoresMouseEvents = true }
    }

    static func offScreen(_ frame: CGRect) -> NSWindow {
        keepWindowsOffScreen()
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }
}

extension NSView {
    func snapshot() throws -> NSBitmapImageRep {
        layoutSubtreeIfNeeded()
        displayIfNeeded()
        let picture = try #require(bitmapImageRepForCachingDisplay(in: bounds))
        cacheDisplay(in: bounds, to: picture)
        return picture
    }
}
