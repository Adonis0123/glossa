import CoreGraphics

// WHY: The pointer and the moving corner can differ after a keyboard nudge or a move at a screen edge.
package struct RegionDrag: Sendable {
    private let display: CGRect
    private var anchor: CGPoint
    // WHY: Where the corner would be without Shift or Option. Letting go of the key brings the area back to it.
    private var free: CGPoint
    private var pointer: CGPoint
    private var adjustment: CGVector = .zero
    private var isSquare = false, isCentered = false

    package init(start: CGPoint, display: CGRect) {
        self.display = display
        anchor = RegionGeometry.clamp(start, to: display)
        free = anchor
        pointer = start
    }

    package var corner: CGPoint {
        Self.reach(from: anchor, to: free, ratio: isSquare ? CGSize(width: 1, height: 1) : nil, centered: isCentered, within: display)
    }

    package var rect: CGRect {
        let corner = corner
        let start = isCentered ? CGPoint(x: anchor.x * 2 - corner.x, y: anchor.y * 2 - corner.y) : anchor
        return RegionGeometry.selection(from: start, to: corner, within: display)
    }

    // WHY: How far the hand went. A square or centred area is larger than that, so its size cannot tell a click from a drag.
    package var travel: CGFloat { max(abs(free.x - anchor.x), abs(free.y - anchor.y)) }

    package mutating func update(to point: CGPoint, moving: Bool, aspectLocked: Bool = false, centered: Bool = false) {
        if moving {
            move(dx: point.x - pointer.x, dy: point.y - pointer.y)
            adjustment = CGVector(dx: free.x - point.x, dy: free.y - point.y)
        } else {
            (isSquare, isCentered) = (aspectLocked, centered)
            free = RegionGeometry.clamp(CGPoint(x: point.x + adjustment.dx, y: point.y + adjustment.dy), to: display)
        }
        pointer = point
    }

    package mutating func nudge(dx: CGFloat, dy: CGFloat, moving: Bool) {
        if moving {
            move(dx: dx, dy: dy)
        } else {
            free = RegionGeometry.clamp(CGPoint(x: free.x + dx, y: free.y + dy), to: display)
        }
        adjustment = CGVector(dx: free.x - pointer.x, dy: free.y - pointer.y)
    }

    private mutating func move(dx: CGFloat, dy: CGFloat) {
        if isSquare || isCentered { free = Self.rein(free, to: corner, from: anchor) }
        let bounds = rect
        let x = min(max(dx, display.minX - bounds.minX), display.maxX - bounds.maxX)
        let y = min(max(dy, display.minY - bounds.minY), display.maxY - bounds.maxY)
        anchor.x += x
        anchor.y += y
        free.x += x
        free.y += y
    }

    // WHY: The edge of the desktop can stop the area short of the hand. Moved away from there, it must not grow into the new room.
    package static func rein(_ point: CGPoint, to corner: CGPoint, from pivot: CGPoint) -> CGPoint {
        func rein(_ value: CGFloat, _ corner: CGFloat, _ pivot: CGFloat) -> CGFloat { abs(value - pivot) > abs(corner - pivot) ? corner : value }
        return CGPoint(x: rein(point.x, corner.x, pivot.x), y: rein(point.y, corner.y, pivot.y))
    }

    // WHY: Both axes shrink together at the edge of the desktop. Stopping each one alone would break the ratio or the centre.
    // WHY: `outward` is the side to grow towards while the point lies level with the pivot.
    package static func reach(from pivot: CGPoint, to point: CGPoint, ratio: CGSize?, centered: Bool, outward: CGVector = CGVector(dx: 1, dy: 1),
                              within bounds: CGRect) -> CGPoint {
        guard ratio != nil || centered else { return point }
        func room(_ isPositive: Bool, _ before: CGFloat, _ after: CGFloat) -> CGFloat { max(centered ? min(before, after) : isPositive ? after : before, 0) }
        let dx = point.x - pivot.x, dy = point.y - pivot.y
        let right = dx == 0 ? outward.dx >= 0 : dx > 0, down = dy == 0 ? outward.dy >= 0 : dy > 0
        let roomX = room(right, pivot.x - bounds.minX, bounds.maxX - pivot.x), roomY = room(down, pivot.y - bounds.minY, bounds.maxY - pivot.y)
        var width = min(abs(dx), roomX), height = min(abs(dy), roomY)
        if let ratio, ratio.width > 0, ratio.height > 0 {
            let size = min(max(abs(dx) / ratio.width, abs(dy) / ratio.height), roomX / ratio.width, roomY / ratio.height)
            (width, height) = (size * ratio.width, size * ratio.height)
        }
        return CGPoint(x: pivot.x + (right ? width : -width), y: pivot.y + (down ? height : -height))
    }
}
