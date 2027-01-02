import CoreGraphics
import Foundation
import GlossaCore

struct InkRenderer: AnnotationRendering {
    func draw(_ document: AnnotationDocument, over source: CGImage, frame: CGRect, in context: CGContext) {
        let nodes = document.nodes.filter(\.shape.isDrawable)
        let grid = SourceGrid(source, frame: frame)
        let masks = Redactor.masks(for: nodes, source: source, grid: grid)
        let scene = Scene(source: source, grid: grid, masks: masks, viewport: document.viewport, context: context)
        context.saveGState()
        defer { context.restoreGState() }
        for mask in masks { mask.paint(in: context, grid: grid) }
        var ink: [AnnotationNode] = [], spots = Spotlights()
        for node in nodes {
            switch node.shape {
            case .redact(_, .solidMask), .redact(_, .smartFill): break
            case .redact: scene.draw(node)
            case .spotlight(let cutout, let alpha): spots.add(cutout, alpha: alpha)
            default: ink.append(node)
            }
        }
        spots.draw(in: context, viewport: document.viewport)
        guard ink.contains(where: \.shape.isEraser) else { return ink.forEach(scene.draw) }
        // WHY: An eraser clears the ink layer without exposing a redacted pixel or cutting a hole in the dimmer.
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        ink.forEach(scene.draw)
        context.endTransparencyLayer()
    }

    func node(at point: CGPoint, in document: AnnotationDocument, tolerance: CGFloat) -> AnnotationNode.ID? {
        let tolerance = max(tolerance, 0)
        var isErased = false, spots = Spotlights()
        var rim: AnnotationNode.ID?, solid: AnnotationNode.ID?, fill: AnnotationNode.ID?, filter: AnnotationNode.ID?
        for node in document.nodes.reversed() where node.shape.isDrawable {
            switch node.shape {
            case .erase: isErased = isErased || node.distance(to: point) <= 0
            case .spotlight(let cutout, let alpha):
                spots.add(cutout, alpha: alpha)
                if rim == nil, node.isHit(at: point, tolerance: tolerance) { rim = node.id }
            case .redact(_, .solidMask):
                if solid == nil, node.isHit(at: point, tolerance: tolerance) { solid = node.id }
            case .redact(_, .smartFill):
                if fill == nil, node.isHit(at: point, tolerance: tolerance) { fill = node.id }
            case .redact:
                if filter == nil, node.isHit(at: point, tolerance: tolerance) { filter = node.id }
            default:
                if !isErased, node.isHit(at: point, tolerance: tolerance, viewport: document.viewport) { return node.id }
            }
        }
        if let rim, document.viewport.contains(point), spots.hits(point, tolerance: tolerance) { return rim }
        return filter ?? fill ?? solid
    }
}

private struct Spotlights {
    private var cutouts: CGPath?
    private var dim: CGFloat = 0

    mutating func add(_ cutout: SpotlightShape, alpha: Double) {
        let path = cutout.path
        cutouts = cutouts?.union(path, using: .winding) ?? path
        dim = max(dim, min(alpha, 1))
    }

    func draw(in context: CGContext, viewport: CGRect) {
        guard let cutouts, viewport.isFinite, !viewport.isEmpty else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: viewport)
        context.setFillColor(gray: 0, alpha: dim)
        context.addRect(viewport)
        context.addPath(cutouts)
        context.fillPath(using: .evenOdd)
        context.setLineDash(phase: 0, lengths: [])
        context.setLineWidth(1)
        context.setStrokeColor(gray: 1, alpha: 0.28)
        context.addPath(cutouts)
        context.strokePath()
    }

    func hits(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        cutouts?.copy(strokingWithWidth: 1 + 2 * tolerance, lineCap: .round, lineJoin: .round, miterLimit: 1).contains(point) == true
    }
}

private struct Scene {
    let source: CGImage
    let grid: SourceGrid?
    let masks: [SolidMask]
    let viewport: CGRect
    let context: CGContext

    func draw(_ node: AnnotationNode) {
        let bounds = node.inkBounds(in: viewport)
        // WHY: Four spare points cover pixel snapping, which can push an edge just past the exact bounds.
        guard !bounds.isNull, context.boundingBoxOfClipPath.intersects(bounds.insetBy(dx: -4, dy: -4)) else { return }
        context.saveGState()
        defer { context.restoreGState() }
        switch node.shape {
        case .redact(let area, let redaction): redact(area, redaction)
        case .erase(let area):
            context.setBlendMode(.clear)
            context.addPath(area.path)
            context.fillPath()
        default:
            var opacity = node.style.color.alpha
            // WHY: Plain translucency reads on dark screenshots too, where multiplying would vanish, and looks the same over a separate image view.
            if case .highlighter = node.shape { opacity *= 0.45 }
            guard opacity < 1 else { return ink(node) }
            // WHY: Overlapping parts of one mark, such as a shaft and its head, must fade as one.
            context.setAlpha(opacity)
            context.beginTransparencyLayer(in: bounds.insetBy(dx: -4, dy: -4), auxiliaryInfo: nil)
            ink(node)
            context.endTransparencyLayer()
        }
    }

    private func ink(_ node: AnnotationNode) {
        let style = node.style, color = style.color.opaque.cgColor, contrast = style.color.contrast.cgColor
        context.setFillColor(color)
        context.setStrokeColor(color)
        context.setLineWidth(style.lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        setDash(style)
        switch node.shape {
        case .rectangle(let rect, let cornerRadius):
            let rect = context.snapped(rect.standardized, lineWidth: style.filled ? nil : style.lineWidth)
            let radius = rect.clampedRadius(cornerRadius)
            if radius == 0 { context.setLineJoin(.miter) }
            finish(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil), filled: style.filled)
        case .ellipse(let rect):
            finish(CGPath(ellipseIn: rect.standardized, transform: nil), filled: style.filled)
        case .line(let from, let to, .none):
            let ends = context.snapped(from, to, lineWidth: style.lineWidth)
            context.move(to: ends.0)
            context.addLine(to: ends.1)
            context.strokePath()
        case .line(let from, let to, let heads):
            let arrow = Arrow(from: from, to: to, isDouble: heads == .both, isDashed: style.dash != .solid, lineWidth: style.lineWidth)
            if let shaft = arrow.shaft {
                if style.dash != .dotted { context.setLineCap(.butt) }
                context.setLineWidth(shaft.width)
                context.move(to: shaft.from)
                context.addLine(to: shaft.to)
                context.strokePath()
            }
            drawHeads(arrow)
        case .curve(let from, let control, let to, let heads):
            let curve = CurvedArrow(from: from, control: control, to: to, heads: heads, width: style.lineWidth)
            finish(curve.path, filled: false)
            curve.heads.forEach(drawHeads)
        case .dimension(let from, let to, let scale):
            drawRuler(PixelRuler(from: from, to: to, pixelScale: scale, viewport: viewport), color: color, contrast: contrast)
        case .pencil(let points), .highlighter(let points):
            finish(SmoothStroke(points).path, filled: false)
        case .text(let string, let origin, let fontSize):
            let text = TextBlock(string, origin: origin, fontSize: fontSize), plate = text.plate(filled: style.filled)
            context.setLineDash(phase: 0, lengths: [])
            if style.filled {
                let radius = plate.clampedRadius(fontSize * 0.3)
                finish(CGPath(roundedRect: plate, cornerWidth: radius, cornerHeight: radius, transform: nil), filled: true)
                context.setFillColor(contrast)
            } else {
                context.setStrokeColor(contrast)
                context.setLineWidth(2 * text.haloWidth)
                text.draw(in: context, mode: .stroke)
            }
            text.draw(in: context, mode: .fill)
        case .counter(let number, let center):
            let badge = Badge(number, center: center, lineWidth: style.lineWidth)
            context.setLineDash(phase: 0, lengths: [])
            if let note = node.noteInk(in: viewport) {
                context.setFillColor(contrast)
                finish(note.plate(inset: -badge.ring), filled: true)
                context.setFillColor(color)
                finish(note.plate(inset: 0), filled: true)
                context.setFillColor(contrast)
                note.text.draw(in: context, mode: .fill)
            }
            context.setFillColor(contrast)
            finish(badge.pill(inset: 0), filled: true)
            context.setFillColor(color)
            finish(badge.pill(inset: badge.ring), filled: true)
            context.setFillColor(contrast)
            badge.digits.draw(in: context, mode: .fill)
        case .spotlight, .redact, .erase: break
        }
    }

    private func drawHeads(_ arrow: Arrow) {
        context.setLineDash(phase: 0, lengths: [])
        context.setLineWidth(2 * arrow.rounding)
        context.addPath(arrow.path)
        context.drawPath(using: .fillStroke)
    }

    private func drawRuler(_ ruler: PixelRuler, color: CGColor, contrast: CGColor) {
        context.setLineDash(phase: 0, lengths: [])
        context.setLineCap(.butt)
        let path = CGMutablePath()
        for (start, end) in ruler.segments {
            path.move(to: start)
            path.addLine(to: end)
        }
        let radius = ruler.pill.height / 2
        let pill = CGPath(roundedRect: ruler.pill, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.saveGState()
        context.addRect(ruler.bounds.insetBy(dx: -2, dy: -2))
        context.addPath(pill)
        context.clip(using: .evenOdd)
        context.setLineWidth(PixelRuler.width + 2 / context.deviceScale)
        context.setStrokeColor(contrast)
        finish(path, filled: false)
        context.setLineWidth(PixelRuler.width)
        context.setStrokeColor(color)
        finish(path, filled: false)
        context.restoreGState()
        var graphite = InkColor(hex: 0x141518)
        graphite.alpha = 0.92
        context.setFillColor(graphite.cgColor)
        finish(pill, filled: true)
        context.setFillColor(gray: 1, alpha: 1)
        ruler.digits.draw(in: context, mode: .fill)
        ruler.unit.draw(in: context, mode: .fill)
    }

    private func finish(_ path: CGPath, filled: Bool) {
        context.addPath(path)
        context.drawPath(using: filled ? .fill : .stroke)
    }

    private func setDash(_ style: AnnotationStyle) {
        let width = style.lineWidth
        switch style.dash {
        case .solid: break
        case .dashed:
            context.setLineCap(.butt)
            context.setLineDash(phase: 0, lengths: [width * 3, width * 2])
        case .dotted: context.setLineDash(phase: 0, lengths: [0, width * 2])
        }
    }

    private func redact(_ area: AnnotationNode.Area, _ redaction: AnnotationNode.Redaction) {
        let filter: Redactor.Filter
        switch redaction {
        case .solidMask, .smartFill: return
        case .mosaic(let block): filter = .mosaic(block: block)
        case .blur(let radius): filter = .blur(radius: radius)
        }
        guard let grid, area.bounds.intersects(grid.frame) else { return }
        switch area {
        case .rect(let rect): context.clip(to: grid.points(grid.pixels(covering: rect.standardized).intersection(grid.pixels)))
        case .brush:
            context.addPath(area.path)
            context.clip()
            context.clip(to: grid.frame)
        }
        if let patch = Redactor.patch(filter, covering: area.bounds, source: source, grid: grid, masks: masks) {
            var quality = CGInterpolationQuality.high
            if case .mosaic = filter { quality = .none }
            context.drawUpright(patch.image, in: patch.frame, quality: quality)
        } else {
            // WHY: If the GPU fails, hide the area instead of showing what the user asked to hide.
            context.setFillColor(CGColor(gray: 0.5, alpha: 1))
            context.fill(area.bounds)
        }
    }
}

extension AnnotationNode {
    func noteInk(in viewport: CGRect?) -> Note? {
        guard case .counter(let number, let center) = shape else { return nil }
        // WHY: A note is pushed back into the picture at its edges. Without this, one whose number was cropped away would come back alone.
        if let viewport, !viewport.isEmpty, !viewport.contains(center) { return nil }
        return Note(note, number: number, center: center, lineWidth: style.lineWidth, viewport: viewport)
    }

    var inkBounds: CGRect { inkBounds(in: nil) }

    func inkBounds(in viewport: CGRect?) -> CGRect {
        let half = style.lineWidth / 2
        guard shape.isDrawable else { return .null }
        switch shape {
        case .rectangle(let rect, _), .ellipse(let rect):
            return style.filled ? rect.standardized : rect.standardized.insetBy(dx: -half, dy: -half)
        case .line(let from, let to, .none): return CGRect(around: [from, to]).insetBy(dx: -half, dy: -half)
        case .line(let from, let to, let heads): return arrow(from, to, heads).bounds
        case .pencil(let points), .highlighter(let points): return CGRect(around: points).insetBy(dx: -half, dy: -half)
        case .text(let string, let origin, let fontSize):
            return TextBlock(string, origin: origin, fontSize: fontSize).plate(filled: style.filled)
        case .counter(let number, let center):
            let badge = Badge(number, center: center, lineWidth: style.lineWidth)
            return noteInk(in: viewport).map { badge.frame.union($0.frame.insetBy(dx: -badge.ring, dy: -badge.ring)) } ?? badge.frame
        case .redact(let area, _), .erase(let area): return area.bounds
        case .spotlight(let cutout, _): return cutout.rect.insetBy(dx: -0.5, dy: -0.5)
        case .curve(let from, let control, let to, let heads):
            return CurvedArrow(from: from, control: control, to: to, heads: heads, width: style.lineWidth).bounds
        case .dimension(let from, let to, let scale): return PixelRuler(from: from, to: to, pixelScale: scale, viewport: viewport).bounds
        }
    }

    func isHit(at point: CGPoint, tolerance: CGFloat, viewport: CGRect? = nil) -> Bool {
        let bounds = inkBounds(in: viewport)
        return !bounds.isNull && bounds.insetBy(dx: -tolerance - 0.01, dy: -tolerance - 0.01).contains(point) && distance(to: point, viewport: viewport) <= tolerance
    }

    // WHY: Zero or less is on the ink. Only outlines are clickable on hollow shapes, so what lies inside stays reachable.
    func distance(to point: CGPoint, viewport: CGRect? = nil) -> CGFloat {
        let half = style.lineWidth / 2
        switch shape {
        case .rectangle(let rect, let radius):
            let gap = rect.standardized.distance(to: point, cornerRadius: radius)
            return style.filled ? gap : abs(gap) - half
        case .ellipse(let rect):
            let gap = rect.standardized.ellipseDistance(to: point)
            return style.filled ? gap : abs(gap) - half
        case .line(let from, let to, .none): return point.distance(toSegment: from, to) - half
        case .line(let from, let to, let heads): return arrow(from, to, heads).distance(to: point)
        case .pencil(let points), .highlighter(let points): return SmoothStroke(points).distance(to: point) - half
        case .text: return inkBounds.distance(to: point, cornerRadius: 0)
        case .counter(let number, let center):
            let badge = Badge(number, center: center, lineWidth: style.lineWidth).frame.distance(to: point, cornerRadius: .infinity)
            return noteInk(in: viewport).map { min(badge, $0.frame.distance(to: point, cornerRadius: $0.radius)) } ?? badge
        case .redact(let area, _), .erase(let area):
            switch area {
            case .rect(let rect): return rect.standardized.distance(to: point, cornerRadius: 0)
            case .brush(let points, let width): return SmoothStroke(points).distance(to: point) - width / 2
            }
        case .spotlight(let cutout, _): return cutout.distance(to: point)
        case .curve(let from, let control, let to, let heads):
            return CurvedArrow(from: from, control: control, to: to, heads: heads, width: style.lineWidth).distance(to: point)
        case .dimension(let from, let to, let scale): return PixelRuler(from: from, to: to, pixelScale: scale, viewport: viewport).distance(to: point)
        }
    }

    private func arrow(_ from: CGPoint, _ to: CGPoint, _ heads: ArrowHeads) -> Arrow {
        Arrow(from: from, to: to, isDouble: heads == .both, isDashed: style.dash != .solid, lineWidth: style.lineWidth)
    }
}

extension AnnotationNode.Shape {
    var isEraser: Bool { if case .erase = self { true } else { false } }

    // WHY: The first frame of a drag has no size yet, and Core Graphics aborts on some of these values.
    var isDrawable: Bool {
        switch self {
        case .rectangle(let rect, _), .ellipse(let rect): rect.isFinite
        case .line(let from, let to, let heads): from.isDrawable && to.isDrawable && (heads == .none || from != to)
        case .pencil(let points), .highlighter(let points): points.areDrawable
        case .text(let string, let origin, let fontSize): !string.isEmpty && fontSize > 0 && fontSize < 1e4 && origin.isDrawable
        case .counter(_, let center): center.isDrawable
        case .redact(let area, _), .erase(let area): area.isDrawable
        case .spotlight(let cutout, let alpha): cutout.isDrawable && alpha.isFinite
        case .curve(let from, let control, let to, _): from.isDrawable && control.isDrawable && to.isDrawable && from != to
        case .dimension(let from, let to, let scale):
            from.isDrawable && to.isDrawable && from != to && scale > 0 && Int(exactly: (hypot(to.x - from.x, to.y - from.y) * scale).rounded()) != nil
        }
    }
}

extension AnnotationNode.Area {
    var isDrawable: Bool {
        switch self {
        case .rect(let rect): rect.isFinite && rect.width != 0 && rect.height != 0
        case .brush(let points, let width): points.areDrawable && width > 0 && width.isFinite
        }
    }

    var bounds: CGRect {
        switch self {
        case .rect(let rect): rect.standardized
        case .brush(let points, let width): CGRect(around: points).insetBy(dx: -width / 2, dy: -width / 2)
        }
    }

    var path: CGPath {
        switch self {
        case .rect(let rect): CGPath(rect: rect.standardized, transform: nil)
        case .brush(let points, let width): SmoothStroke(points).outline(width: width)
        }
    }
}

extension [CGPoint] {
    fileprivate var areDrawable: Bool { !isEmpty && allSatisfy(\.isDrawable) }
}

extension CGContext {
    // WHY: Images are stored top row first, but this context points down, so a plain draw would come out upside down.
    func drawUpright(_ image: CGImage, in rect: CGRect, quality: CGInterpolationQuality) {
        saveGState()
        interpolationQuality = quality
        translateBy(x: 0, y: rect.minY + rect.maxY)
        scaleBy(x: 1, y: -1)
        draw(image, in: rect)
        restoreGState()
    }

    var deviceScale: CGFloat {
        let matrix = userSpaceToDeviceSpaceTransform
        return max(abs(matrix.a * matrix.d - matrix.b * matrix.c).squareRoot(), 0.001)
    }

    // WHY: An edge between two pixels smears over both. Moving it by less than a pixel keeps thin outlines sharp. `nil` means a filled shape.
    func snapped(_ rect: CGRect, lineWidth: CGFloat?) -> CGRect {
        guard isUpright else { return rect }
        let device = convertToDeviceSpace(rect), offset = pixelOffset(lineWidth)
        func snap(_ value: CGFloat) -> CGFloat { (value - offset).rounded() + offset }
        return convertToUserSpace(CGRect(x: snap(device.minX), y: snap(device.minY), width: snap(device.maxX) - snap(device.minX),
                                         height: snap(device.maxY) - snap(device.minY)))
    }

    func snapped(_ from: CGPoint, _ to: CGPoint, lineWidth: CGFloat) -> (CGPoint, CGPoint) {
        guard isUpright, from.x == to.x || from.y == to.y else { return (from, to) }
        let rect = snapped(CGRect(around: [from, to]), lineWidth: lineWidth)
        return from.x + from.y <= to.x + to.y ? (rect.origin, CGPoint(x: rect.maxX, y: rect.maxY)) : (CGPoint(x: rect.maxX, y: rect.maxY), rect.origin)
    }

    private var isUpright: Bool {
        let matrix = userSpaceToDeviceSpaceTransform
        return (abs(matrix.b) < 1e-6 && abs(matrix.c) < 1e-6) || (abs(matrix.a) < 1e-6 && abs(matrix.d) < 1e-6)
    }

    private func pixelOffset(_ lineWidth: CGFloat?) -> CGFloat {
        guard let lineWidth else { return 0 }
        return Int(min(lineWidth * deviceScale, 1e6).rounded()).isMultiple(of: 2) ? 0 : 0.5
    }
}
