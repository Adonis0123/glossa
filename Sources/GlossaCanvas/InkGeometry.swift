import CoreGraphics
import Foundation
import GlossaCore

extension CGPoint {
    static func + (a: CGPoint, b: CGVector) -> CGPoint { CGPoint(x: a.x + b.dx, y: a.y + b.dy) }
    static func - (a: CGPoint, b: CGPoint) -> CGVector { CGVector(dx: a.x - b.x, dy: a.y - b.y) }
    var isDrawable: Bool { abs(x) < 1e7 && abs(y) < 1e7 }
    func middle(_ other: CGPoint) -> CGPoint { CGPoint(x: (x + other.x) / 2, y: (y + other.y) / 2) }

    func distance(toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let d = b - a, p = self - a, length = d.dx * d.dx + d.dy * d.dy
        let t = length > 0 ? min(max((p.dx * d.dx + p.dy * d.dy) / length, 0), 1) : 0
        return hypot(p.dx - t * d.dx, p.dy - t * d.dy)
    }
}

extension CGVector {
    static func * (v: CGVector, k: CGFloat) -> CGVector { CGVector(dx: v.dx * k, dy: v.dy * k) }
    static func + (a: CGVector, b: CGVector) -> CGVector { CGVector(dx: a.dx + b.dx, dy: a.dy + b.dy) }
}

extension CGRect {
    init(around points: [CGPoint]) {
        guard let first = points.first else { self = .null; return }
        // WHY: Every hit test runs this over every pen sample. Plain comparisons are many times faster than joining rectangles.
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for point in points {
            if point.x < minX { minX = point.x } else if point.x > maxX { maxX = point.x }
            if point.y < minY { minY = point.y } else if point.y > maxY { maxY = point.y }
        }
        self.init(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    // WHY: Signed, negative inside. One formula answers for outlines, filled boxes and pills.
    func distance(to point: CGPoint, cornerRadius: CGFloat) -> CGFloat {
        let radius = clampedRadius(cornerRadius)
        let x = abs(point.x - midX) - width / 2 + radius, y = abs(point.y - midY) - height / 2 + radius
        return hypot(max(x, 0), max(y, 0)) + min(max(x, y), 0) - radius
    }

    func clampedRadius(_ radius: CGFloat) -> CGFloat { min(max(radius, 0), width / 2, height / 2) }

    // WHY: No closed form exists. Following the local curvature three times lands within a hundredth of a point.
    func ellipseDistance(to point: CGPoint) -> CGFloat {
        let a = width / 2, b = height / 2, p = CGPoint(x: abs(point.x - midX), y: abs(point.y - midY))
        if p == .zero { return -min(a, b) }
        guard min(a, b) > 0.01 else { return p.distance(toSegment: .zero, CGPoint(x: a, y: b)) }
        var tx = CGFloat(0.5).squareRoot(), ty = tx
        for _ in 0..<3 {
            let ex = (a * a - b * b) * tx * tx * tx / a, ey = (b * b - a * a) * ty * ty * ty / b
            let r = hypot(a * tx - ex, b * ty - ey), q = max(hypot(p.x - ex, p.y - ey), 1e-9)
            tx = min(max(((p.x - ex) * r / q + ex) / a, 0), 1)
            ty = min(max(((p.y - ey) * r / q + ey) / b, 0), 1)
            let length = max(hypot(tx, ty), 1e-9)
            (tx, ty) = (tx / length, ty / length)
        }
        let gap = hypot(p.x - a * tx, p.y - b * ty)
        return (p.x / a) * (p.x / a) + (p.y / b) * (p.y / b) < 1 ? -gap : gap
    }
}

extension SpotlightShape {
    var rect: CGRect {
        switch self {
        case .rectangle(let rect, _), .ellipse(let rect): rect.standardized
        }
    }

    var isDrawable: Bool {
        if case .rectangle(_, let radius) = self, !radius.isFinite { return false }
        return rect.isFinite && !rect.isEmpty
    }

    var path: CGPath {
        switch self {
        case .rectangle(_, let radius):
            let radius = rect.clampedRadius(radius)
            return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        case .ellipse: return CGPath(ellipseIn: rect, transform: nil)
        }
    }

    func distance(to point: CGPoint) -> CGFloat {
        switch self {
        case .rectangle(_, let radius): abs(rect.distance(to: point, cornerRadius: radius)) - 0.5
        case .ellipse: abs(rect.ellipseDistance(to: point)) - 0.5
        }
    }
}

extension SmoothStroke {
    func distance(to point: CGPoint) -> CGFloat {
        guard var from = points.first, let last = points.last else { return .infinity }
        var nearest = CGFloat.infinity
        for (control, end) in curves {
            let steps = min(max((hypot(end.x - from.x, end.y - from.y) / 4).rounded(.up), 2), 16)
            nearest = min(nearest, Quadratic(from: from, control: control, to: end).distance(to: point, steps: Int(steps)))
            from = end
        }
        return min(nearest, point.distance(toSegment: from, last))
    }
}

private struct Quadratic {
    let from, control, to: CGPoint

    func point(_ t: CGFloat) -> CGPoint {
        let s = 1 - t
        return CGPoint(x: s * s * from.x + 2 * s * t * control.x + t * t * to.x,
                       y: s * s * from.y + 2 * s * t * control.y + t * t * to.y)
    }

    func distance(to target: CGPoint, steps: Int) -> CGFloat {
        var nearest = CGFloat.infinity, previous = from
        for step in 1...steps {
            let next = point(CGFloat(step) / CGFloat(steps))
            nearest = min(nearest, target.distance(toSegment: previous, next))
            previous = next
        }
        return nearest
    }
}

struct CurvedArrow {
    private let curve: Quadratic
    let heads: [Arrow]
    let width: CGFloat

    init(from: CGPoint, control: CGPoint, to: CGPoint, heads: AnnotationNode.ArrowHeads, width: CGFloat) {
        let original = Quadratic(from: from, control: control, to: to)
        let length = hypot(to.x - from.x, to.y - from.y)
        var arrows: [Arrow] = []
        func head(at tip: CGPoint, opposite: CGPoint) -> CGFloat {
            let base = tip == control ? opposite : control
            let tangent = hypot(tip.x - base.x, tip.y - base.y)
            // WHY: A control point near the tip changes the direction, but should not shrink the arrowhead to a dot.
            let tail = tip + (base - tip) * (length / tangent)
            arrows.append(Arrow(headFrom: tail, to: tip, width: width))
            return min(0.15, width / (2 * tangent))
        }
        // WHY: Trimming the Bézier itself keeps the shaft inside the pointed tips without moving its peak.
        let start = heads == .both ? head(at: from, opposite: to) : 0
        let end = heads == .none ? 1 : 1 - head(at: to, opposite: from)
        let tangent = (control - from) * (1 - start) + (to - control) * start
        let first = original.point(start)
        curve = Quadratic(from: first, control: first + tangent * (end - start), to: original.point(end))
        self.heads = arrows
        self.width = width
    }

    var path: CGPath {
        let path = CGMutablePath()
        path.move(to: curve.from)
        path.addQuadCurve(to: curve.to, control: curve.control)
        return path
    }

    var bounds: CGRect {
        heads.reduce(path.boundingBoxOfPath.insetBy(dx: -width / 2, dy: -width / 2)) { $0.union($1.bounds) }
    }

    func distance(to point: CGPoint) -> CGFloat {
        heads.reduce(curve.distance(to: point, steps: 16) - width / 2) { min($0, $1.distance(to: point)) }
    }
}

struct PixelRuler {
    static let width: CGFloat = 1.5
    let span: Int
    let pill: CGRect
    let digits, unit: TextBlock
    let segments: [(CGPoint, CGPoint)]

    init(from: CGPoint, to: CGPoint, pixelScale: CGFloat, viewport: CGRect? = nil) {
        let delta = to - from, length = hypot(delta.dx, delta.dy)
        span = Int((length * pixelScale).rounded())
        let normal = CGVector(dx: -delta.dy / length, dy: delta.dx / length)
        let tick = normal * 4
        segments = [(from, to), (from + tick, from + tick * -1), (to + tick, to + tick * -1)]
        let fontSize: CGFloat = 12
        let suffix = TextBlock(" px", origin: .zero, fontSize: fontSize)
        let number = TextBlock(number: span, center: .zero, fontSize: fontSize)
        let width = number.size.width + suffix.size.width + 16, height: CGFloat = 21
        let middle = from.middle(to)
        var center = middle
        // WHY: A smaller crop must not pull the label of an offscreen measurement back into the picture.
        let crop = viewport.flatMap { $0.contains(middle) ? $0 : nil }
        let available = crop?.insetBy(dx: width / 2 + 1, dy: height / 2 + 1)
        // WHY: On short measurements the label would cover both end ticks.
        if length < abs(normal.dy) * width + abs(normal.dx) * height + 12 || available?.contains(middle) == false {
            let side: CGFloat = normal.dy > 0 || (normal.dy == 0 && normal.dx < 0) ? -1 : 1
            let offset = normal * (side * (abs(normal.dx) * width / 2 + abs(normal.dy) * height / 2 + 7))
            center = middle + offset
            if let available, !available.isEmpty {
                let other = middle + offset * -1
                if !available.contains(center), available.distance(to: other, cornerRadius: 0) < available.distance(to: center, cornerRadius: 0) {
                    center = other
                }
                center.x = min(max(center.x, available.minX), available.maxX)
                center.y = min(max(center.y, available.minY), available.maxY)
            } else if let crop {
                center = CGPoint(x: crop.midX, y: crop.midY)
            }
        }
        pill = CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        digits = TextBlock(number: span, center: CGPoint(x: center.x - suffix.size.width / 2, y: center.y - 0.5), fontSize: fontSize)
        unit = TextBlock(" px", origin: CGPoint(x: digits.origin.x + digits.size.width, y: digits.origin.y), fontSize: fontSize)
    }

    var bounds: CGRect {
        let edge = Self.width / 2 + 1
        return CGRect(around: segments.flatMap { [$0.0, $0.1] }).insetBy(dx: -edge, dy: -edge).union(pill)
    }

    func distance(to point: CGPoint) -> CGFloat {
        segments.reduce(pill.distance(to: point, cornerRadius: .infinity)) {
            min($0, point.distance(toSegment: $1.0, $1.1) - Self.width / 2)
        }
    }
}

struct Arrow {
    private(set) var polygons: [[CGPoint]] = []
    private(set) var shaft: (from: CGPoint, to: CGPoint, width: CGFloat)?
    // WHY: Outlining the polygons at this radius rounds every corner. The outline still ends exactly at the drawn endpoint.
    let rounding: CGFloat

    init(headFrom base: CGPoint, to tip: CGPoint, width: CGFloat) {
        self.init(from: base, to: tip, isDouble: false, isDashed: true, lineWidth: width)
        shaft = nil
    }

    init(from: CGPoint, to: CGPoint, isDouble: Bool, isDashed: Bool, lineWidth: CGFloat) {
        let length = hypot(to.x - from.x, to.y - from.y)
        // WHY: The head grows slower than the stroke, so 2 points stay visible and 12 points stay elegant.
        let fullHead = 7 + 2.9 * lineWidth
        // WHY: A short arrow is a smaller copy of the same arrow. Clamping only the head would squash it.
        let scale = min(1, length / (fullHead * (isDouble ? 2.5 : 1.6)))
        let head = fullHead * scale, width = lineWidth * scale
        rounding = 0.12 * width
        guard length > 0 else { return }
        let along = (to - from) * (1 / length), across = CGVector(dx: -along.dy, dy: along.dx)
        let barb = 0.46 * head - rounding, neck = 0.5 * width - rounding, tail = 0.3 * width - rounding
        func half(_ tip: CGPoint, _ u: CGVector) -> (tip: CGPoint, back: CGPoint, notch: CGPoint) {
            (tip + u * -rounding, tip + u * -(head - rounding), tip + u * (-0.82 * head))
        }
        let end = half(to, along)
        guard isDouble || isDashed else {
            let start = from + along * rounding
            polygons = [[end.tip, end.back + across * barb, end.notch + across * neck, start + across * tail,
                         start + across * -tail, end.notch + across * -neck, end.back + across * -barb]]
            return
        }
        func headPolygon(_ part: (tip: CGPoint, back: CGPoint, notch: CGPoint)) -> [CGPoint] {
            [part.tip, part.back + across * barb, part.notch, part.back + across * -barb]
        }
        polygons = [headPolygon(end)]
        var start = from
        if isDouble {
            let other = half(from, along * -1)
            polygons.append(headPolygon(other))
            start = other.notch + along * (-0.1 * head)
        }
        shaft = (start, end.notch + along * (0.1 * head), width)
    }

    var path: CGPath {
        let path = CGMutablePath()
        for polygon in polygons {
            path.addLines(between: polygon)
            path.closeSubpath()
        }
        return path
    }

    var bounds: CGRect {
        let heads = CGRect(around: polygons.flatMap { $0 }).insetBy(dx: -rounding, dy: -rounding)
        guard let shaft else { return heads }
        return heads.union(CGRect(around: [shaft.from, shaft.to]).insetBy(dx: -shaft.width / 2, dy: -shaft.width / 2))
    }

    func distance(to point: CGPoint) -> CGFloat {
        if path.contains(point) { return 0 }
        let edges = polygons.flatMap { zip($0, $0.dropFirst() + $0.prefix(1)) }.map { point.distance(toSegment: $0, $1) - rounding }
        let body = shaft.map { point.distance(toSegment: $0.from, $0.to) - $0.width / 2 }
        return min(edges.min() ?? .infinity, body ?? .infinity)
    }
}
