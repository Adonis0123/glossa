import CoreGraphics
import Foundation
import GlossaCore

enum OverlayHandle: CaseIterable, Sendable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    // WHY: -1 moves the minimum edge, 1 the maximum edge and 0 leaves that axis alone.
    var x: Int {
        switch self {
        case .topLeft, .left, .bottomLeft: -1
        case .topRight, .right, .bottomRight: 1
        case .top, .bottom: 0
        }
    }

    var y: Int {
        switch self {
        case .topLeft, .top, .topRight: -1
        case .bottomLeft, .bottom, .bottomRight: 1
        case .left, .right: 0
        }
    }

    func point(on rect: CGRect) -> CGPoint {
        CGPoint(x: x < 0 ? rect.minX : x > 0 ? rect.maxX : rect.midX, y: y < 0 ? rect.minY : y > 0 ? rect.maxY : rect.midY)
    }
}

// WHY: Global points start at the top left of the main display, and y grows downward, as in every snapshot.
enum OverlayGeometry {
    static let handleSize: CGFloat = 8
    static let handleReach: CGFloat = 9
    static let borderReach: CGFloat = 5
    // WHY: Narrow single-line selections (< 44pt) hide midpoint grips so four clean corner handles frame the crop while edges still resize via borderReach.
    static let middleHandleRoom: CGFloat = 44

    static func isHandleVisible(_ handle: OverlayHandle, for rect: CGRect) -> Bool {
        (handle.x != 0 && handle.y != 0) || min(rect.width, rect.height) >= middleHandleRoom
    }

    static func display(at point: CGPoint, in displays: [OverlayDisplay]) -> OverlayDisplay {
        func distance(_ display: OverlayDisplay) -> CGFloat {
            let nearest = RegionGeometry.clamp(point, to: display.frame)
            return hypot(point.x - nearest.x, point.y - nearest.y)
        }
        // WHY: A point on the far edge of the desktop lies inside no frame, so the nearest display answers.
        return displays.first { $0.frame.contains(point) } ?? displays.min { distance($0) < distance($1) }
            ?? OverlayDisplay(id: 0, frame: .zero, scale: 1)
    }

    // WHY: A selection edge between two device pixels would blur the marquee and add a pixel to the crop.
    static func snap(_ point: CGPoint, on displays: [OverlayDisplay]) -> CGPoint {
        let display = display(at: point, in: displays)
        func snap(_ value: CGFloat, _ origin: CGFloat) -> CGFloat { origin + ((value - origin) * display.scale).rounded() / display.scale }
        return CGPoint(x: snap(point.x, display.frame.minX), y: snap(point.y, display.frame.minY))
    }

    static func align(_ rect: CGRect, on displays: [OverlayDisplay]) -> CGRect {
        let a = snap(rect.origin, on: displays), b = snap(CGPoint(x: rect.maxX, y: rect.maxY), on: displays)
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }

    // WHY: Each step belongs to the display the edge is entering, preserving subpixel offsets from a finer display without 0px stall or 3px overshoot.
    static func step(_ edge: CGFloat, by count: Int, isX: Bool, across middle: CGFloat, on displays: [OverlayDisplay]) -> CGFloat {
        let side: CGFloat = count < 0 ? -1 : 1, fine = displays.map(\.scale).max() ?? 1
        return (0..<abs(count)).reduce(edge) { edge, _ in
            let near = edge + side * 1e-4
            let display = display(at: isX ? CGPoint(x: near, y: middle) : CGPoint(x: middle, y: near), in: displays)
            let origin = isX ? display.frame.minX : display.frame.minY, raw = edge + side / display.scale
            let local = origin + ((raw - origin) * display.scale).rounded() / display.scale
            if abs(raw - local) < 1e-6 { return local }
            let shared = origin + ((raw - origin) * fine).rounded() / fine
            return abs(raw - shared) < 1e-6 ? shared : raw
        }
    }

    static func along(_ offset: CGVector) -> CGVector {
        abs(offset.dx) >= abs(offset.dy) ? CGVector(dx: offset.dx, dy: 0) : CGVector(dx: 0, dy: offset.dy)
    }

    static func moved(_ rect: CGRect, by offset: CGVector, within desktop: CGRect) -> CGRect {
        let dx = min(max(offset.dx, desktop.minX - rect.minX), desktop.maxX - rect.maxX)
        let dy = min(max(offset.dy, desktop.minY - rect.minY), desktop.maxY - rect.maxY)
        return rect.offsetBy(dx: dx, dy: dy)
    }

    // WHY: The edges the handle does not own stay put, so dragging past them flips the area instead of collapsing it.
    static func resized(_ rect: CGRect, _ handle: OverlayHandle, to point: CGPoint, aspectLocked: Bool = false, centered: Bool = false,
                        within desktop: CGRect = .infinite) -> CGRect {
        let end = pulled(rect, handle, to: point, aspectLocked: aspectLocked, centered: centered, within: desktop)
        func span(_ side: Int, _ low: CGFloat, _ high: CGFloat, _ end: CGFloat) -> (CGFloat, CGFloat) {
            guard side != 0 else { return (low, high) }
            let start = centered ? low + high - end : side < 0 ? high : low
            return (min(start, end), max(start, end))
        }
        let (x0, x1) = span(handle.x, rect.minX, rect.maxX, end.x), (y0, y1) = span(handle.y, rect.minY, rect.maxY, end.y)
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    static func pivot(of rect: CGRect, _ handle: OverlayHandle, centered: Bool) -> CGPoint {
        CGPoint(x: centered || handle.x == 0 ? rect.midX : handle.x < 0 ? rect.maxX : rect.minX,
                y: centered || handle.y == 0 ? rect.midY : handle.y < 0 ? rect.maxY : rect.minY)
    }

    // WHY: Where the dragged handle really ends up. With Shift or Option that is not where the hand is, and the loupe needs it too.
    static func pulled(_ rect: CGRect, _ handle: OverlayHandle, to point: CGPoint, aspectLocked: Bool, centered: Bool, within desktop: CGRect) -> CGPoint {
        let isCorner = handle.x != 0 && handle.y != 0
        let end = RegionDrag.reach(from: pivot(of: rect, handle, centered: centered), to: point, ratio: aspectLocked && isCorner ? rect.size : nil, centered: centered,
                                   outward: CGVector(dx: handle.x, dy: handle.y), within: desktop)
        return CGPoint(x: handle.x == 0 ? point.x : end.x, y: handle.y == 0 ? point.y : end.y)
    }

    static func handle(at point: CGPoint, of rect: CGRect) -> OverlayHandle? {
        // WHY: Cap each axis independently at handleReach so wide-and-short or tall-and-thin crops preserve an interior drag-to-move core.
        let insetX = min(handleReach, rect.width / 4)
        let insetY = min(handleReach, rect.height / 4)
        guard !rect.insetBy(dx: insetX, dy: insetY).contains(point) else { return nil }
        return OverlayHandle.allCases
            .filter { isHandleVisible($0, for: rect) }
            .map { ($0, hypot($0.point(on: rect).x - point.x, $0.point(on: rect).y - point.y)) }
            .filter { $0.1 <= handleReach }
            .min { $0.1 < $1.1 }?.0
    }

    // WHY: Any part of the border resizes, not only the handles. On a small area the strip gets thinner, so its middle still moves it.
    static func border(at point: CGPoint, of rect: CGRect) -> OverlayHandle? {
        let outer = rect.insetBy(dx: -borderReach, dy: -borderReach)
        guard outer.contains(point) else { return nil }
        let x = min(borderReach, rect.width / 4), y = min(borderReach, rect.height / 4)
        let across = point.x < rect.minX + x ? -1 : point.x > rect.maxX - x ? 1 : 0
        let down = point.y < rect.minY + y ? -1 : point.y > rect.maxY - y ? 1 : 0
        return across == 0 && down == 0 ? nil : OverlayHandle.allCases.first { $0.x == across && $0.y == down }
    }

    // WHY: The line covers whole device pixels just outside the selection, so it never tints a captured pixel.
    static func stroke(around rect: CGRect, scale: CGFloat) -> (rect: CGRect, width: CGFloat) {
        let width = (scale >= 2 ? 2 : 1) / max(scale, 1)
        return (rect.insetBy(dx: -width / 2, dy: -width / 2), width)
    }

    // WHY: Attached below the area, as in the finished picture. Without room there it goes above, and a full screen leaves only the lower edge inside.
    static func strip(_ size: CGSize, below area: CGRect, in display: CGRect) -> CGRect {
        let held = min(max(area.minX, display.minX), max(display.maxX - size.width, display.minX))
        let y = area.maxY + size.height <= display.maxY ? area.maxY
            : area.minY - size.height >= display.minY ? area.minY - size.height : min(area.maxY, display.maxY) - size.height
        return CGRect(origin: CGPoint(x: size.width > area.width ? held : area.minX, y: y), size: size)
    }

    static func snap(_ rect: CGRect, scale: CGFloat) -> CGRect {
        func snap(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        let x = snap(rect.minX), y = snap(rect.minY)
        return CGRect(x: x, y: y, width: snap(rect.maxX) - x, height: snap(rect.maxY) - y)
    }
}

// WHY: Beside the area first, then on its other side, then inside it. A label must never leave the display.
// WHY: On each side it tries both ends of the area, then the nearest free room to the right and to the left of whatever is in the way.
// It remembers its side, because near an edge a movement of one pixel would otherwise throw it back and forth.
struct OverlaySide {
    static let slack: CGFloat = 16
    static let clearance: CGFloat = 8
    private(set) var slot: Int?

    mutating func frame(_ size: CGSize, beside anchor: CGRect, in bounds: CGRect, scale: CGFloat, gap: CGFloat = 8, above: Bool = false,
                        trailing: Bool = false, avoiding taken: [CGRect] = []) -> CGRect {
        func held(_ x: CGFloat) -> CGFloat { min(max(x, bounds.minX), max(bounds.maxX - size.width, bounds.minX)) }
        let ends = [held(anchor.minX), held(anchor.maxX - size.width)], x = trailing ? ends[1] : ends[0]
        let over = anchor.minY - gap - size.height, under = anchor.maxY + gap
        let insideTop = anchor.minY + gap, insideBottom = anchor.maxY - gap - size.height
        func place(_ x: CGFloat, _ y: CGFloat) -> CGRect { CGRect(origin: CGPoint(x: x, y: y), size: size) }
        func clear(_ y: CGFloat, toRight: Bool) -> CGRect {
            var place = place(x, y)
            while let block = taken.first(where: { $0.intersects(place) }) {
                place.origin.x = toRight ? block.maxX + Self.clearance : block.minX - Self.clearance - size.width
            }
            return place
        }
        let outside = (above ? [over, under] : [under, over]).flatMap { y in
            [place(x, y), place(trailing ? ends[0] : ends[1], y), clear(y, toRight: true), clear(y, toRight: false)]
        }
        let places = outside + (above ? [insideTop, insideBottom] : [insideBottom, insideTop]).map { place(x, $0) }
        func fits(_ index: Int, slack: CGFloat = 0) -> Bool {
            let place = places[index]
            return place.minY >= bounds.minY + slack && place.maxY <= bounds.maxY - slack
                && (place.minX == x || place.width > bounds.width || (place.minX >= bounds.minX && place.maxX <= bounds.maxX))
        }
        func isFree(_ index: Int) -> Bool { !taken.contains { $0.intersects(places[index]) } }
        let keeps = slot.map { slot in fits(slot) && isFree(slot) && !(0..<slot).contains { fits($0, slack: Self.slack) && isFree($0) } } ?? false
        if !keeps { slot = places.indices.first { fits($0) && isFree($0) } ?? places.indices.first { fits($0) } }
        let chosen = slot.map { places[$0] } ?? place(x, min(max(places[outside.count].minY, bounds.minY), max(bounds.maxY - size.height, bounds.minY)))
        return OverlayGeometry.snap(chosen, scale: scale)
    }
}
