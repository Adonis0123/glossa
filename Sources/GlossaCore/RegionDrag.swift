import CoreGraphics

// WHY: The pointer and the moving corner can differ after a keyboard nudge or a move at a screen edge.
package struct RegionDrag: Sendable {
    private let display: CGRect
    private var anchor: CGPoint
    package private(set) var corner: CGPoint
    private var pointer: CGPoint
    private var adjustment: CGVector = .zero

    package init(start: CGPoint, display: CGRect) {
        self.display = display
        anchor = RegionGeometry.clamp(start, to: display)
        corner = anchor
        pointer = start
    }

    package var rect: CGRect { RegionGeometry.selection(from: anchor, to: corner, within: display) }

    package mutating func update(to point: CGPoint, moving: Bool) {
        if moving {
            move(dx: point.x - pointer.x, dy: point.y - pointer.y)
            adjustment = CGVector(dx: corner.x - point.x, dy: corner.y - point.y)
        } else {
            corner = RegionGeometry.clamp(CGPoint(x: point.x + adjustment.dx, y: point.y + adjustment.dy), to: display)
        }
        pointer = point
    }

    package mutating func nudge(dx: CGFloat, dy: CGFloat, moving: Bool) {
        if moving {
            move(dx: dx, dy: dy)
        } else {
            corner = RegionGeometry.clamp(CGPoint(x: corner.x + dx, y: corner.y + dy), to: display)
        }
        adjustment = CGVector(dx: corner.x - pointer.x, dy: corner.y - pointer.y)
    }

    private mutating func move(dx: CGFloat, dy: CGFloat) {
        let bounds = rect
        let x = min(max(dx, display.minX - bounds.minX), display.maxX - bounds.maxX)
        let y = min(max(dy, display.minY - bounds.minY), display.maxY - bounds.maxY)
        anchor.x += x
        anchor.y += y
        corner.x += x
        corner.y += y
    }
}
