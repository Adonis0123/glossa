import CoreGraphics
import Foundation
import GlossaCore
import Testing
@testable import GlossaCanvas

private let red = InkColor(red: 1, green: 0, blue: 0)
private let page = CGRect(x: 100, y: 50, width: 100, height: 80)

private func ink(_ shape: AnnotationNode.Shape, _ color: InkColor = red, width: CGFloat = 4, filled: Bool = false,
                 dash: AnnotationStyle.Dash = .solid) -> AnnotationNode {
    var style = AnnotationStyle(color: color, lineWidth: width)
    (style.filled, style.dash) = (filled, dash)
    return AnnotationNode(shape: shape, style: style)
}

private func screenshot(_ frame: CGRect = page, scale: Int = 2, space: CFString = CGColorSpace.sRGB,
                        paint: (CGContext) -> Void = { _ in }) throws -> CGImage {
    let width = Int(frame.width) * scale, height = Int(frame.height) * scale
    let context = try #require(CGContext.bitmap(width: width, height: height, space: CGColorSpace(name: space)))
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: CGFloat(scale), y: CGFloat(-scale))
    context.translateBy(x: -frame.minX, y: -frame.minY)
    context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1))
    context.fill(frame)
    paint(context)
    return try #require(context.makeImage())
}

private func flatten(_ nodes: [AnnotationNode], over source: CGImage, frame: CGRect = page) async throws -> CGImage {
    var document = AnnotationDocument(viewport: frame)
    document.nodes = nodes
    return try #require(await Canvas.renderer.flatten(document, over: source, frame: frame))
}

private func color(_ image: CGImage, _ x: CGFloat, _ y: CGFloat, frame: CGRect = page) throws -> InkColor {
    try #require(PixelSample(image, x: Int((x - frame.minX) * 2), y: Int((y - frame.minY) * 2))).sRGB
}

private func hit(_ nodes: [AnnotationNode], _ x: CGFloat, _ y: CGFloat, tolerance: CGFloat = 0) -> UUID? {
    var document = AnnotationDocument(viewport: page)
    document.nodes = nodes
    return Canvas.renderer.node(at: CGPoint(x: x, y: y), in: document, tolerance: tolerance)
}

private func bytes(_ image: CGImage) -> Data? { image.dataProvider?.data as Data? }

struct Mark: Sendable, CustomTestStringConvertible {
    var testDescription: String
    var node: AnnotationNode
    var on, off: CGPoint
}

private let box = CGRect(x: 120, y: 70, width: 40, height: 30)
private let marks = [
    Mark(testDescription: "hollow rectangle", node: ink(.rectangle(box, cornerRadius: 0)), on: CGPoint(x: 120.5, y: 85), off: CGPoint(x: 140, y: 85)),
    Mark(testDescription: "rounded corner", node: ink(.rectangle(box, cornerRadius: 15), filled: true), on: CGPoint(x: 140, y: 85), off: CGPoint(x: 121, y: 71)),
    Mark(testDescription: "hollow ellipse", node: ink(.ellipse(box)), on: CGPoint(x: 140.5, y: 70.5), off: CGPoint(x: 140, y: 85)),
    Mark(testDescription: "ellipse corner", node: ink(.ellipse(box), filled: true), on: CGPoint(x: 140, y: 85), off: CGPoint(x: 122, y: 72)),
    Mark(testDescription: "spotlight rim", node: ink(.spotlight(.rectangle(box, cornerRadius: 8), dimAlpha: 0.52), filled: true),
         on: CGPoint(x: 120, y: 85), off: CGPoint(x: 140, y: 85)),
    Mark(testDescription: "curve peak", node: ink(.curve(from: CGPoint(x: 110, y: 104), control: CGPoint(x: 150, y: 56), to: CGPoint(x: 190, y: 104), heads: .both)),
         on: CGPoint(x: 150, y: 80), off: CGPoint(x: 150, y: 104)),
    Mark(testDescription: "tangent barb", node: ink(.curve(from: CGPoint(x: 110, y: 100), control: CGPoint(x: 180, y: 50), to: CGPoint(x: 180, y: 100), heads: .end)),
         on: CGPoint(x: 185, y: 84), off: CGPoint(x: 164, y: 105)),
    Mark(testDescription: "ruler tick", node: ink(.dimension(from: CGPoint(x: 110, y: 90), to: CGPoint(x: 190, y: 90), pixelScale: 2)),
         on: CGPoint(x: 110, y: 93), off: CGPoint(x: 110, y: 97)),
    Mark(testDescription: "line", node: ink(.line(from: CGPoint(x: 120, y: 70), to: CGPoint(x: 160, y: 110), heads: .none)),
         on: CGPoint(x: 140.5, y: 90.5), off: CGPoint(x: 140, y: 96)),
    Mark(testDescription: "arrow barb", node: ink(.line(from: CGPoint(x: 120, y: 90), to: CGPoint(x: 180, y: 90), heads: .end)),
         on: CGPoint(x: 164, y: 95), off: CGPoint(x: 140, y: 95)),
    Mark(testDescription: "dashed double arrow", node: ink(.line(from: CGPoint(x: 120, y: 90), to: CGPoint(x: 180, y: 90), heads: .both), dash: .dashed),
         on: CGPoint(x: 135, y: 95), off: CGPoint(x: 150, y: 95)),
    Mark(testDescription: "smoothed pen corner", node: ink(.pencil([CGPoint(x: 120, y: 70), CGPoint(x: 150, y: 110), CGPoint(x: 180, y: 70)])),
         on: CGPoint(x: 150, y: 100), off: CGPoint(x: 150, y: 109)),
    Mark(testDescription: "pen dot", node: ink(.pencil([CGPoint(x: 150, y: 90)]), width: 8), on: CGPoint(x: 152, y: 91), off: CGPoint(x: 156, y: 90)),
    Mark(testDescription: "highlighter", node: ink(.highlighter([CGPoint(x: 120, y: 90), CGPoint(x: 180, y: 90)]), width: 14),
         on: CGPoint(x: 150, y: 95), off: CGPoint(x: 150, y: 99)),
    Mark(testDescription: "second text row", node: ink(.text("\n中文", origin: CGPoint(x: 120, y: 60), fontSize: 20), filled: true),
         on: CGPoint(x: 117, y: 95), off: CGPoint(x: 185, y: 95)),
    Mark(testDescription: "badge pill", node: ink(.counter(100, center: CGPoint(x: 150, y: 90))), on: CGPoint(x: 134, y: 90), off: CGPoint(x: 150, y: 106)),
]

@Test(arguments: marks) func aClickSelectsExactlyWhatIsPainted(_ mark: Mark) async throws {
    let source = try screenshot(), result = try await flatten([mark.node], over: source)
    let plain = try color(source, mark.on.x, mark.on.y)
    let painted = try color(result, mark.on.x, mark.on.y), untouched = try color(result, mark.off.x, mark.off.y)
    #expect(painted != plain && untouched == plain)
    #expect(hit([mark.node], mark.on.x, mark.on.y) == mark.node.id && hit([mark.node], mark.off.x, mark.off.y) == nil)
    #expect(Canvas.bounds(of: mark.node).contains(mark.on))
}

@Test func arrowsEndAtThePointerAndShrinkInProportion() {
    for width in [2.0, 12] {
        for heads in [false, true] {
            let sizes = [4.0, 16].map { length in
                Arrow(from: .zero, to: CGPoint(x: length, y: 0), isDouble: heads, isDashed: false, lineWidth: width).bounds
            }
            for (length, bounds) in zip([4.0, 16], sizes) { #expect(abs(bounds.minX) < 0.01 && abs(bounds.maxX - length) < 0.01) }
            if width == 12 { #expect(abs(sizes[0].height / 4 - sizes[1].height / 16) < 0.01) }
        }
    }
    let start = CGPoint(x: 110, y: 90), end = CGPoint(x: 190, y: 90)
    for control in [start, start.middle(end), end] {
        let curve = ink(.curve(from: start, control: control, to: end, heads: .both))
        #expect(hit([curve], 110, 90, tolerance: 0.01) == curve.id && hit([curve], 190, 90, tolerance: 0.01) == curve.id)
        #expect(hit([curve], 150, 90) == curve.id && hit([curve], 150, 95) == nil)
    }
}

@Test func rulerKeepsSourcePixelsAtAnyZoomAndItsLabelInsideTheCrop() async throws {
    let a = CGPoint(x: 105, y: 53), b = CGPoint(x: 117, y: 69)
    let ruler = PixelRuler(from: a, to: b, pixelScale: 2.125, viewport: page)
    #expect(ruler.span == 43 && page.contains(ruler.pill))
    let node = ink(.dimension(from: a, to: b, pixelScale: 2.125))
    #expect(hit([node], ruler.pill.midX, ruler.pill.midY) == node.id)
    for zoom in [1, 2, 4] {
        let result = try await flatten([node], over: screenshot(scale: zoom))
        let x = Int((ruler.pill.minX + 4 - page.minX) * CGFloat(zoom)), y = Int((ruler.pill.midY - page.minY) * CGFloat(zoom))
        let label = try #require(PixelSample(result, x: x, y: y)).sRGB
        #expect(label.red < 0.15 && label.blue < 0.2)
    }
}

@Test func badgeDigitsSitInTheMiddle() async throws {
    let result = try await flatten([ink(.counter(8, center: CGPoint(x: 150, y: 90)), width: 12)], over: screenshot())
    var white = CGRect.null
    for x in 0..<40 {
        for y in 0..<40 where hypot(Double(x) - 19.5, Double(y) - 19.5) < 20 {
            let point = CGPoint(x: 140 + Double(x) / 2, y: 80 + Double(y) / 2)
            if try color(result, point.x, point.y).green > 0.5 { white = white.union(CGRect(x: point.x, y: point.y, width: 0.5, height: 0.5)) }
        }
    }
    #expect(abs(white.midX - 150) <= 0.75 && abs(white.midY - 90) <= 0.75)
}

@Test(arguments: [4.0, 3.5]) func mosaicBlocksAverageTheirPixelsAndNeverMove(block: CGFloat) async throws {
    // WHY: One-pixel stripes. A block that copies a single pixel comes out black or white instead of grey.
    let source = try screenshot { context in
        for column in 0..<200 {
            context.setFillColor(CGColor(gray: column.isMultiple(of: 2) ? 0 : 1, alpha: 1))
            context.fill(CGRect(x: 100 + Double(column) / 2, y: 50, width: 0.5, height: 40))
        }
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 137, y: 50, width: 63, height: 80))
    }
    func mosaic(_ rect: CGRect) -> AnnotationNode { ink(.redact(.rect(rect), .mosaic(block: block))) }
    let area = CGRect(x: 110, y: 60, width: 60, height: 50), first = try await flatten([mosaic(area)], over: source)
    let grey = try color(first, 121, 70)
    #expect(grey.red > 0.55 && grey.red < 0.85)
    let moved = try await flatten([mosaic(area.offsetBy(dx: 1, dy: 1.5))], over: source)
    let crop = CGRect(x: 104, y: 53, width: 80, height: 70)
    let pinned = try await flatten([mosaic(area)], over: #require(source.cropping(to: CGRect(x: 8, y: 6, width: 160, height: 140))), frame: crop)
    for x in stride(from: 112.0, to: 168, by: 1.5) {
        let expected = try color(first, x, 88), afterMove = try color(moved, x, 88), afterPin = try color(pinned, x, 88, frame: crop)
        #expect(expected == afterMove && expected == afterPin)
    }
}

@Test(arguments: [Redactor.Filter.blur(radius: 6), .mosaic(block: 6)])
func redactionsKeepWideGamutAndHaveNoDarkRim(_ filter: Redactor.Filter) async throws {
    let source = try screenshot(space: CGColorSpace.displayP3) { context in
        context.setFillColor(CGColor(colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!, components: [1, 0.2, 0, 1])!)
        context.fill(page)
    }
    // WHY: Over the screenshot a faded rim would show the original below it, so this looks at the filtered patch alone.
    let grid = try #require(SourceGrid(source, frame: page))
    let result = try #require(Redactor.patch(filter, covering: page.insetBy(dx: -20, dy: -20), source: source, grid: grid, masks: [])).image
    #expect(result.colorSpace?.name == CGColorSpace.displayP3 && result.width == 202 && result.height == 162)
    let redaction: AnnotationNode.Redaction = switch filter { case .blur(let radius): .blur(radius: radius); case .mosaic(let block): .mosaic(block: block) }
    let exported = try await flatten([ink(.redact(.rect(box), redaction))], over: source)
    let centre = try #require(PixelSample(exported, x: 80, y: 70)).displayP3
    #expect(exported.colorSpace?.name == CGColorSpace.displayP3 && abs(centre.red - 1) < 0.01 && abs(centre.green - 0.2) < 0.01 && centre.blue < 0.01)
    for (x, y) in [(0, 0), (201, 0), (0, 161), (201, 161), (100, 80), (0, 80)] {
        let pixel = try #require(PixelSample(result, x: x, y: y)).displayP3
        #expect(abs(pixel.red - 1) < 0.01 && abs(pixel.green - 0.2) < 0.01 && pixel.blue < 0.01 && pixel.alpha == 1)
    }
}

@Test(arguments: [AnnotationNode.Area.rect(CGRect(x: 120.3, y: 70.2, width: 30.4, height: 20.7)),
                  .brush(points: [CGPoint(x: 120.3, y: 70.2), CGPoint(x: 150, y: 88), CGPoint(x: 170.7, y: 72)], width: 9.3)])
func opaqueMasksLeaveNoTraceOfTheSecret(_ area: AnnotationNode.Area) async throws {
    func capture(_ secret: InkColor?) throws -> CGImage {
        try screenshot { context in
            guard let secret else { return }
            context.setShouldAntialias(false)
            context.setFillColor(secret.cgColor)
            context.addPath(area.path)
            context.fillPath()
        }
    }
    let wide = CGRect(x: 105, y: 55, width: 90, height: 70)
    for kind in [AnnotationNode.Redaction.solidMask, .smartFill] {
        let mask = ink(.redact(area, kind), InkColor(red: 0, green: 0, blue: 0, alpha: 0.2))
        // WHY: The blurs, the mosaic and the eraser each reach past the mask, so any of them could carry the secret out.
        let nodes = [ink(.redact(.rect(wide), .blur(radius: 5))), mask, ink(.redact(.rect(wide), .mosaic(block: 3))), mask,
                     ink(.redact(.rect(wide), .blur(radius: 2))), ink(.erase(.rect(wide)))]
        for stack in [[mask], Array(nodes.prefix(2)), nodes] {
            let plain = try await flatten(stack, over: capture(nil))
            let secret = try await flatten(stack, over: capture(InkColor(red: 1, green: 1, blue: 1)))
            #expect(bytes(plain) != nil && bytes(plain) == bytes(secret))
        }
        let masked = try await flatten([mask], over: capture(InkColor(red: 1, green: 1, blue: 1)))
        #expect(try color(masked, 135, 79).hexText == (kind == .solidMask ? "#000000" : "#336699"))
    }
}

@Test func smartFillUsesOnlyTheTwoExteriorRowsAfterMasking() async throws {
    let mask = ink(.redact(.rect(box), .smartFill))
    let ring = box.insetBy(dx: -1.5, dy: -1.5)
    let source = try screenshot { context in
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(ring)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(box.insetBy(dx: -0.5, dy: -0.5))
    }
    #expect(try await color(flatten([mask], over: source), 140, 85).hexText == "#FFFFFF")
    let surrounding = ink(.redact(.rect(ring), .solidMask))
    #expect(try await color(flatten([surrounding, mask], over: source), 140, 85) == red)
    let full = ink(.redact(.rect(page), .smartFill))
    #expect(try await color(flatten([full], over: source), 140, 85).hexText == "#808080")
    let second = ink(.redact(.rect(ring), .smartFill))
    for stack in [[mask, second], [second, mask]] {
        #expect(try await bytes(flatten(stack, over: source)) == bytes(flatten(stack, over: screenshot())))
    }
    let split = try screenshot { context in
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(page)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: page.minX, y: page.minY, width: box.midX - page.minX, height: page.height))
    }
    #expect(try await color(flatten([mask], over: split), 140, 85).hexText == "#808080")
    let wide = try screenshot(space: CGColorSpace.displayP3) { context in
        context.setFillColor(CGColor(colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!, components: [1, 0.2, 0, 1])!)
        context.fill(page)
    }
    let filled = try await flatten([mask], over: wide)
    #expect(PixelSample(filled, x: 80, y: 70)?.displayP3 == PixelSample(wide, x: 80, y: 70)?.displayP3)
    let gradient = try screenshot { context in
        for x in 0..<100 {
            let value = CGFloat(155 + x / 2) / 255
            context.setFillColor(CGColor(srgbRed: value, green: value, blue: value, alpha: 1))
            context.fill(CGRect(x: CGFloat(x) + page.minX, y: page.minY, width: 1, height: page.height))
        }
    }
    let blended = try await flatten([mask], over: gradient)
    for x in [120.0, 140, 159] {
        #expect(try abs(color(blended, x, 85).red - color(gradient, x, 85).red) < 0.01)
    }
}

@Test func erasingClearsInkButNeitherTheScreenshotNorARedaction() async throws {
    let fill = ink(.rectangle(box, cornerRadius: 0), filled: true), eraser = ink(.erase(.rect(CGRect(x: 120, y: 70, width: 20, height: 30))))
    let mask = ink(.redact(.rect(CGRect(x: 120, y: 70, width: 40, height: 10)), .solidMask), InkColor(red: 0, green: 0, blue: 0))
    let source = try screenshot(), nodes = [mask, fill, eraser], result = try await flatten(nodes, over: source)
    let erased = try color(result, 130, 90), kept = try color(result, 150, 90), hidden = try color(result, 130, 75), plain = try color(source, 130, 90)
    #expect(erased == plain && kept == red && hidden == InkColor(red: 0, green: 0, blue: 0))
    #expect(hit(nodes, 130, 90) == nil && hit(nodes, 150, 90) == fill.id && hit(nodes, 130, 75) == mask.id)
}

@Test func theFrontMarkWinsAndHollowShapesLetClicksThrough() {
    let badge = ink(.counter(1, center: CGPoint(x: 140, y: 85))), frame = ink(.rectangle(box.insetBy(dx: -10, dy: -10), cornerRadius: 0))
    let line = ink(.line(from: CGPoint(x: 100, y: 85), to: CGPoint(x: 200, y: 85), heads: .none), width: 2)
    let nodes = [badge, line, frame]
    #expect(hit(nodes, 140, 85) == line.id && hit(nodes, 140, 92) == badge.id)
    #expect(hit(nodes, 110, 85) == frame.id && hit(nodes, 125, 75) == nil)
    #expect(hit(nodes, 180, 89) == nil && hit(nodes, 180, 89, tolerance: 3) == line.id && hit(nodes, 180, 89, tolerance: 2.9) == nil)
}

@Test func unfinishedOrBrokenMarksPaintNothingUnexpected() async throws {
    let point = CGPoint(x: 150, y: 90), broken = CGPoint(x: CGFloat.nan, y: .infinity), far = CGRect(x: 900, y: 900, width: 5, height: 5)
    let shapes: [AnnotationNode.Shape] = [
        .spotlight(.ellipse(.zero), dimAlpha: 0.5), .spotlight(.rectangle(box, cornerRadius: 5), dimAlpha: .nan),
        .curve(from: point, control: broken, to: point, heads: .end), .dimension(from: point, to: point, pixelScale: 2),
        .dimension(from: point, to: box.origin, pixelScale: .greatestFiniteMagnitude),
        .dimension(from: far.origin, to: CGPoint(x: far.maxX, y: far.maxY), pixelScale: 2),
        .line(from: point, to: point, heads: .end), .line(from: point, to: broken, heads: .none), .pencil([]), .highlighter([broken]),
        .text("", origin: point, fontSize: 12), .text("a", origin: point, fontSize: 0), .counter(1, center: broken), .ellipse(.null),
        .rectangle(.infinite, cornerRadius: 3), .redact(.rect(CGRect(origin: point, size: .zero)), .solidMask), .redact(.rect(far), .blur(radius: 4)),
        .redact(.brush(points: [], width: 5), .mosaic(block: 5)), .erase(.brush(points: [point], width: 0)),
    ]
    let source = try screenshot(), nodes = shapes.map { ink($0) }
    #expect(try await bytes(flatten(nodes, over: source)) == bytes(flatten([], over: source)))
    #expect(hit(nodes, 150, 90, tolerance: 5) == nil)
    let backwards = ink(.rectangle(CGRect(x: 160, y: 100, width: -40, height: -30), cornerRadius: 90))
    #expect(hit([backwards], 120, 85) == backwards.id && Canvas.bounds(of: backwards) == box.insetBy(dx: -2, dy: -2))
    _ = try await flatten([backwards, ink(.redact(.rect(page), .blur(radius: 0))), ink(.redact(.rect(page), .mosaic(block: 1e6)))], over: source)
}
