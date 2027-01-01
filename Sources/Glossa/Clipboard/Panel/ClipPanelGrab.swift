import AppKit
import SwiftUI

// WHY: AppKit's own resize border drifts on a borderless panel and shows no cursor while another app is active, and dragging by the background
// stops wherever a text view lies. Whatever is meant to be grabbed is therefore a view of its own that takes the mouse itself.
class ClipGrabView: NSView {
    var zones: [(rect: NSRect, cursor: NSCursor)] { [] }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { for zone in zones { addCursorRect(zone.rect, cursor: zone.cursor) } }

    // WHY: Cursor rects only count in the active app, and opening the panel never makes Glossa active.
    // AppKit asks for tracking areas late or not at all in such a panel, so they follow every change of size. A tooltip has one of its own, which stays.
    private var watched: [NSTrackingArea] = []

    private func watch() {
        watched.forEach(removeTrackingArea)
        watched = window == nil ? [] : zones.filter { !$0.rect.isEmpty }.map {
            NSTrackingArea(rect: $0.rect, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways], owner: self)
        }
        watched.forEach(addTrackingArea)
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        watch()
        window?.invalidateCursorRects(for: self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watch()
    }

    private func point(_ event: NSEvent) {
        let place = convert(event.locationInWindow, from: nil)
        zones.first { $0.rect.contains(place) }?.cursor.set()
    }

    override func cursorUpdate(with event: NSEvent) { point(event) }
    override func mouseMoved(with event: NSEvent) { point(event) }
    override func mouseEntered(with event: NSEvent) { point(event) }
    override func mouseExited(with event: NSEvent) { NSCursor.arrow.set() }
}

final class ClipGripView: ClipGrabView {
    override var zones: [(rect: NSRect, cursor: NSCursor)] { [(bounds, .openHand)] }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
}

// WHY: Lies behind a strip, so it gets every point that no button or field of the strip wants. Plain words would still take the mouse, so those let it through.
// Only behind the strips at the top and bottom. The list and the text are there to be worked in, and a drag inside them must not move the panel.
struct ClipGrip: NSViewRepresentable {
    func makeNSView(context: Context) -> ClipGripView { ClipGripView() }
    func updateNSView(_ view: ClipGripView, context: Context) {}
}

final class ClipPanelEdges: ClipGrabView {
    static let side: CGFloat = 6
    // WHY: Larger than the rounding, which cuts the outermost points off the corner.
    static let corner: CGFloat = 14

    struct Pull: Equatable {
        // WHY: -1 is left or bottom, 1 is right or top, 0 stays.
        var x = 0
        var y = 0

        func applied(to start: NSRect, by way: CGSize, smallest: CGSize, within space: NSRect) -> NSRect {
            var (left, right, bottom, top) = (start.minX, start.maxX, start.minY, start.maxY)
            if x < 0 { left = min(max(left + way.width, min(space.minX, left)), right - smallest.width) }
            if x > 0 { right = max(min(right + way.width, max(space.maxX, right)), left + smallest.width) }
            if y < 0 { bottom = min(max(bottom + way.height, min(space.minY, bottom)), top - smallest.height) }
            if y > 0 { top = max(min(top + way.height, max(space.maxY, top)), bottom + smallest.height) }
            return NSRect(x: left, y: bottom, width: right - left, height: top - bottom)
        }
    }

    var resized: (_ old: CGSize, _ new: CGSize) -> Void = { _, _ in }
    // WHY: Not the place inside the event. That one is relative to a window whose corner moves during the drag.
    var pointer: () -> NSPoint = { NSEvent.mouseLocation }
    private var drag: (pull: Pull, frame: NSRect, from: NSPoint)?

    private var pulls: [(rect: NSRect, pull: Pull)] {
        let (w, h, c, s) = (bounds.width, bounds.height, Self.corner, Self.side)
        return [
            (NSRect(x: 0, y: 0, width: c, height: c), Pull(x: -1, y: -1)), (NSRect(x: w - c, y: 0, width: c, height: c), Pull(x: 1, y: -1)),
            (NSRect(x: 0, y: h - c, width: c, height: c), Pull(x: -1, y: 1)), (NSRect(x: w - c, y: h - c, width: c, height: c), Pull(x: 1, y: 1)),
            (NSRect(x: 0, y: c, width: s, height: h - 2 * c), Pull(x: -1)), (NSRect(x: w - s, y: c, width: s, height: h - 2 * c), Pull(x: 1)),
            (NSRect(x: c, y: 0, width: w - 2 * c, height: s), Pull(y: -1)), (NSRect(x: c, y: h - s, width: w - 2 * c, height: s), Pull(y: 1)),
        ]
    }

    override var zones: [(rect: NSRect, cursor: NSCursor)] { pulls.map { ($0.rect, Self.cursor($0.pull)) } }

    private static func cursor(_ pull: Pull) -> NSCursor {
        let position: NSCursor.FrameResizePosition = switch (pull.x, pull.y) {
        case (-1, -1): .bottomLeft
        case (1, -1): .bottomRight
        case (-1, 1): .topLeft
        case (1, 1): .topRight
        case (-1, _): .left
        case (1, _): .right
        case (_, -1): .bottom
        default: .top
        }
        return .frameResize(position: position, directions: .all)
    }

    func pull(at point: NSPoint) -> Pull? { pulls.first { $0.rect.contains(point) }?.pull }

    override func hitTest(_ point: NSPoint) -> NSView? { pull(at: convert(point, from: superview)) == nil ? nil : self }

    override func mouseDown(with event: NSEvent) {
        guard let window, let pull = pull(at: convert(event.locationInWindow, from: nil)) else { return }
        drag = (pull, window.frame, pointer())
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let drag else { return }
        let now = pointer(), space = window.screen?.visibleFrame ?? .infinite
        window.setFrame(drag.pull.applied(to: drag.frame, by: CGSize(width: now.x - drag.from.x, height: now.y - drag.from.y),
                                          smallest: ClipLayout.smallestPanel, within: space), display: true)
    }

    override func mouseUp(with event: NSEvent) {
        if let window, let drag { resized(drag.frame.size, window.frame.size) }
        drag = nil
    }
}
