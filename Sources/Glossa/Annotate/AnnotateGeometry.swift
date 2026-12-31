import AppKit
import GlossaCore

enum AnnotateHandle: Hashable {
    case start, end
    // WHY: Lies on the curve itself at its middle, not on the Bézier control point, which floats beside the ink.
    case control
    // WHY: -1, 0 and 1 name the near edge, the middle and the far edge on each axis.
    case box(x: Int, y: Int)
}

enum AnnotateGeometry {
    static func square(from start: CGPoint, to end: CGPoint) -> CGPoint {
        let side = max(abs(end.x - start.x), abs(end.y - start.y))
        return CGPoint(x: start.x + (end.x < start.x ? -side : side), y: start.y + (end.y < start.y ? -side : side))
    }

    // WHY: Projects the pointer on the nearest 45° ray, so the end stays beside the pointer instead of running ahead of it.
    static func angle(from start: CGPoint, to end: CGPoint) -> CGPoint {
        let dx = end.x - start.x, dy = end.y - start.y, boundary = tan(CGFloat.pi / 8)
        if abs(dy) <= abs(dx) * boundary { return CGPoint(x: end.x, y: start.y) }
        if abs(dx) <= abs(dy) * boundary { return CGPoint(x: start.x, y: end.y) }
        let reach = (abs(dx) + abs(dy)) / 2
        return CGPoint(x: start.x + (dx < 0 ? -reach : reach), y: start.y + (dy < 0 ? -reach : reach))
    }

    // WHY: A measurement is almost always meant to be level or upright, so a hand that is a few degrees off gets the exact axis.
    static func ruler(from start: CGPoint, to end: CGPoint, constrained: Bool) -> CGPoint {
        if constrained { return angle(from: start, to: end) }
        let dx = abs(end.x - start.x), dy = abs(end.y - start.y), boundary = tan(6 * CGFloat.pi / 180)
        if dy <= dx * boundary { return CGPoint(x: end.x, y: start.y) }
        if dx <= dy * boundary { return CGPoint(x: start.x, y: end.y) }
        return end
    }

    static func peak(from start: CGPoint, control: CGPoint, to end: CGPoint) -> CGPoint {
        CGPoint(x: 0.25 * start.x + 0.5 * control.x + 0.25 * end.x, y: 0.25 * start.y + 0.5 * control.y + 0.25 * end.y)
    }

    static func control(from start: CGPoint, peak: CGPoint, to end: CGPoint) -> CGPoint {
        CGPoint(x: 2 * peak.x - 0.5 * (start.x + end.x), y: 2 * peak.y - 0.5 * (start.y + end.y))
    }

    // WHY: A new curve must already look curved. Turning always the same way keeps the bend from flipping while the end is dragged around.
    static func bend(from start: CGPoint, to end: CGPoint) -> CGPoint {
        CGPoint(x: (start.x + end.x) / 2 + 0.4 * (end.y - start.y), y: (start.y + end.y) / 2 - 0.4 * (end.x - start.x))
    }

    static func curveBox(from start: CGPoint, control: CGPoint, to end: CGPoint) -> CGRect {
        let path = CGMutablePath()
        path.move(to: start)
        path.addQuadCurve(to: end, control: control)
        return path.boundingBoxOfPath
    }

    static func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    // WHY: The renderer draws notes in this font. Typing in another one would make the words jump when the box closes.
    static func font(size: CGFloat) -> NSFont {
        (CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) as NSFont?) ?? .boldSystemFont(ofSize: size)
    }

    static func textSize(_ text: String, fontSize: CGFloat) -> CGSize {
        // WHY: Measuring ignores a trailing line break, but the caret already sits on the new line.
        let text = text.isEmpty || text.hasSuffix("\n") ? text + " " : text
        let box = NSAttributedString(string: text, attributes: [.font: font(size: fontSize)])
            .boundingRect(with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                          options: [.usesLineFragmentOrigin, .usesFontLeading])
        return CGSize(width: ceil(box.width), height: ceil(box.height))
    }

    static func bounds(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .null }
        return points.dropFirst().reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
    }
}

extension AnnotationNode {
    var annotateBox: CGRect {
        switch shape {
        case .rectangle(let rect, _), .ellipse(let rect), .spotlight(.rectangle(let rect, _), _), .spotlight(.ellipse(let rect), _), .redact(.rect(let rect), _), .erase(.rect(let rect)): rect
        case .line(let from, let to, _), .dimension(let from, let to, _): AnnotateGeometry.rect(from, to)
        case .curve(let from, let control, let to, _): AnnotateGeometry.curveBox(from: from, control: control, to: to)
        case .pencil(let points), .highlighter(let points), .redact(.brush(let points, _), _), .erase(.brush(let points, _)):
            AnnotateGeometry.bounds(points)
        case .text(let text, let origin, let size): CGRect(origin: origin, size: AnnotateGeometry.textSize(text, fontSize: size))
        case .counter(let number, let center): badgeBox(number, center)
        }
    }

    // WHY: Follows the badge the renderer draws, which widens into a pill from step 10 on.
    private func badgeBox(_ number: Int, _ center: CGPoint) -> CGRect {
        let radius = max(10, 8 + 1.5 * style.lineWidth)
        let half = max(radius, AnnotateGeometry.textSize(String(number), fontSize: radius * 1.15).width / 2 + radius * 0.55)
        return CGRect(origin: center, size: .zero).insetBy(dx: -half, dy: -radius)
    }

    func annotateHandles(minimumSide: CGFloat) -> [(handle: AnnotateHandle, point: CGPoint)] {
        switch shape {
        case .line(let from, let to, _), .dimension(let from, let to, _): return [(.start, from), (.end, to)]
        case .curve(let from, let control, let to, _):
            let ends: [(handle: AnnotateHandle, point: CGPoint)] = [(.start, from), (.end, to)]
            // WHY: On a short curve the middle handle would leave nothing to drag.
            guard AnnotateGeometry.distance(from, to) >= minimumSide else { return ends }
            return ends + [(.control, AnnotateGeometry.peak(from: from, control: control, to: to))]
        case .counter: return []
        default: break
        }
        let box = annotateBox
        var corners = false
        if case .text = shape { corners = true }
        return [-1, 0, 1].flatMap { y in [-1, 0, 1].compactMap { x in
            // WHY: On a small shape the middle handles would cover the whole shape and leave nothing to drag.
            if x == 0, y == 0 || corners || box.width < minimumSide { return nil }
            if y == 0, corners || box.height < minimumSide { return nil }
            return (.box(x: x, y: y), CGPoint(x: box.midX + CGFloat(x) * box.width / 2, y: box.midY + CGFloat(y) * box.height / 2))
        } }
    }

    func annotateMoved(by offset: CGVector) -> AnnotationNode {
        annotateMapped { CGPoint(x: $0.x + offset.dx, y: $0.y + offset.dy) }
    }

    private func annotateMapped(_ move: (CGPoint) -> CGPoint) -> AnnotationNode {
        func rect(_ rect: CGRect) -> CGRect {
            AnnotateGeometry.rect(move(rect.origin), move(CGPoint(x: rect.maxX, y: rect.maxY)))
        }
        func area(_ area: Area) -> Area {
            switch area {
            case .rect(let box): .rect(rect(box))
            case .brush(let points, let width): .brush(points: points.map(move), width: width)
            }
        }
        var node = self
        switch shape {
        case .rectangle(let box, let radius): node.shape = .rectangle(rect(box), cornerRadius: radius)
        case .ellipse(let box): node.shape = .ellipse(rect(box))
        case .spotlight(.rectangle(let box, let radius), let dim): node.shape = .spotlight(.rectangle(rect(box), cornerRadius: radius), dimAlpha: dim)
        case .spotlight(.ellipse(let box), let dim): node.shape = .spotlight(.ellipse(rect(box)), dimAlpha: dim)
        case .line(let from, let to, let heads): node.shape = .line(from: move(from), to: move(to), heads: heads)
        case .curve(let from, let control, let to, let heads): node.shape = .curve(from: move(from), control: move(control), to: move(to), heads: heads)
        case .dimension(let from, let to, let scale): node.shape = .dimension(from: move(from), to: move(to), pixelScale: scale)
        case .pencil(let points): node.shape = .pencil(points.map(move))
        case .highlighter(let points): node.shape = .highlighter(points.map(move))
        case .text(let text, let origin, let size): node.shape = .text(text, origin: move(origin), fontSize: size)
        case .counter(let number, let center): node.shape = .counter(number, center: move(center))
        case .redact(let old, let kind): node.shape = .redact(area(old), kind)
        case .erase(let old): node.shape = .erase(area(old))
        }
        return node
    }

    func annotateResized(_ handle: AnnotateHandle, to point: CGPoint, constrained: Bool) -> AnnotationNode {
        var node = self
        switch shape {
        case .line(let from, let to, let heads):
            let fixed = handle == .start ? to : from
            let moved = constrained ? AnnotateGeometry.angle(from: fixed, to: point) : point
            node.shape = handle == .start ? .line(from: moved, to: to, heads: heads) : .line(from: from, to: moved, heads: heads)
            return node
        case .dimension(let from, let to, let scale):
            let moved = AnnotateGeometry.ruler(from: handle == .start ? to : from, to: point, constrained: constrained)
            node.shape = handle == .start ? .dimension(from: moved, to: to, pixelScale: scale) : .dimension(from: from, to: moved, pixelScale: scale)
            return node
        case .curve(let from, let control, let to, let heads):
            if handle == .control {
                node.shape = .curve(from: from, control: AnnotateGeometry.control(from: from, peak: point, to: to), to: to, heads: heads)
                return node
            }
            let old = handle == .start ? from : to, moved = constrained ? AnnotateGeometry.angle(from: handle == .start ? to : from, to: point) : point
            // WHY: Following the end by half keeps the bend the user shaped at the same distance from the middle.
            let follow = CGPoint(x: control.x + (moved.x - old.x) / 2, y: control.y + (moved.y - old.y) / 2)
            node.shape = handle == .start ? .curve(from: moved, control: follow, to: to, heads: heads) : .curve(from: from, control: follow, to: moved, heads: heads)
            return node
        default: break
        }
        guard case .box(let x, let y) = handle else { return self }
        let box = annotateBox
        // WHY: The opposite edge stays put. Dragging past it flips the shape instead of stopping.
        let anchor = CGPoint(x: x < 0 ? box.maxX : box.minX, y: y < 0 ? box.maxY : box.minY)
        var scaleX = x == 0 || box.width == 0 ? 1 : (point.x - anchor.x) / (x < 0 ? -box.width : box.width)
        var scaleY = y == 0 || box.height == 0 ? 1 : (point.y - anchor.y) / (y < 0 ? -box.height : box.height)
        if case .text(let text, _, let size) = shape {
            let range = AnnotateFamily.text.range
            let next = min(max((size * max(scaleX, scaleY)).rounded(), range.lowerBound), range.upperBound)
            let area = AnnotateGeometry.textSize(text, fontSize: next)
            node.shape = .text(text, origin: CGPoint(x: x < 0 ? anchor.x - area.width : anchor.x,
                                                     y: y < 0 ? anchor.y - area.height : anchor.y), fontSize: next)
            return node
        }
        if constrained, x != 0, y != 0 {
            let scale = max(abs(scaleX), abs(scaleY))
            (scaleX, scaleY) = (scaleX < 0 ? -scale : scale, scaleY < 0 ? -scale : scale)
        }
        // WHY: A shape squeezed to nothing could no longer be seen or grabbed.
        func visible(_ scale: CGFloat, _ side: CGFloat) -> CGFloat {
            guard side > 0, abs(scale) * side < 1 else { return scale }
            return (scale < 0 ? -1 : 1) / side
        }
        if x != 0 { scaleX = visible(scaleX, box.width) }
        if y != 0 { scaleY = visible(scaleY, box.height) }
        return annotateMapped { CGPoint(x: anchor.x + ($0.x - anchor.x) * scaleX, y: anchor.y + ($0.y - anchor.y) * scaleY) }
    }
}

extension InkColor {
    // WHY: The same weights and limit as the renderer's halo, so the box and the finished words agree on which ink counts as light.
    var needsDarkBackdrop: Bool { 0.299 * red + 0.587 * green + 0.114 * blue > 0.65 }
    var annotateCGColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
}
