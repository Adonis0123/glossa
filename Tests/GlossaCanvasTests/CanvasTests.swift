import CoreGraphics
import Foundation
import GlossaCore
import Testing
@testable import GlossaCanvas

private struct SolidRectangles: AnnotationRendering {
    func draw(_ document: AnnotationDocument, over source: CGImage, frame: CGRect, in context: CGContext) {
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        for case .rectangle(let rect, _) in document.nodes.map(\.shape) { context.fill(rect) }
    }
    func node(at point: CGPoint, in document: AnnotationDocument, tolerance: CGFloat) -> AnnotationNode.ID? { nil }
}

@Test func flatteningCropsKeepsPixelsUprightAndPutsInkAtDesktopPoints() async throws {
    let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
    let context = try #require(CGContext.bitmap(width: 80, height: 40, space: space))
    context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 20, width: 80, height: 20))
    let source = try #require(context.makeImage())
    var document = AnnotationDocument(viewport: CGRect(x: 110, y: 200, width: 20, height: 20))
    document.nodes = [.init(shape: .rectangle(CGRect(x: 110, y: 200, width: 5, height: 5), cornerRadius: 0),
                            style: .init(color: .init(red: 1, green: 0, blue: 0), lineWidth: 1))]
    let result = try #require(await SolidRectangles().flatten(document, over: source, frame: CGRect(x: 100, y: 200, width: 40, height: 20)))
    #expect(result.width == 40 && result.height == 40 && result.colorSpace?.name == CGColorSpace.displayP3)
    #expect(PixelSample(result, x: 2, y: 2)?.sRGB.hexText == "#FF0000")
    #expect(PixelSample(result, x: 30, y: 2)?.sRGB.hexText == "#0000FF")
    #expect(PixelSample(result, x: 30, y: 38)?.sRGB.alpha == 0)
}

@Test func overlappingSpotlightsShareOneDimLayerBetweenMasksAndInk() async throws {
    let frame = CGRect(x: -10, y: 30, width: 120, height: 70)
    let bitmap = try #require(CGContext.bitmap(width: 240, height: 140, space: nil))
    bitmap.setFillColor(gray: 1, alpha: 1)
    bitmap.fill(CGRect(x: 0, y: 0, width: 240, height: 140))
    let source = try #require(bitmap.makeImage())
    var document = AnnotationDocument(viewport: frame)
    var style = AnnotationStyle(color: .init(hex: 0xFF0000), lineWidth: 4)
    style.filled = true
    let rect = CGRect(x: 10, y: 40, width: 50, height: 40), ellipse = rect.offsetBy(dx: 30, dy: 0)
    let left = AnnotationNode(shape: .spotlight(.rectangle(rect, cornerRadius: 6), dimAlpha: 0.25), style: style)
    let right = AnnotationNode(shape: .spotlight(.ellipse(ellipse), dimAlpha: 0.6), style: style)
    let mask = AnnotationNode(shape: .redact(.rect(CGRect(x: -8, y: 35, width: 12, height: 56)), .solidMask), style: style)
    let line = AnnotationNode(shape: .line(from: CGPoint(x: -5, y: 50), to: CGPoint(x: 12, y: 50), heads: .none), style: style)
    document.nodes = [line, left, right, mask]
    let rendered = try #require(await Canvas.renderer.flatten(document, over: source, frame: frame))
    func sample(_ x: Int, _ y: Int) -> String? { PixelSample(rendered, x: (x + 10) * 2, y: (y - 30) * 2)?.sRGB.hexText }
    #expect(sample(20, 60) == "#FFFFFF" && sample(50, 60) == "#FFFFFF" && sample(75, 60) == "#FFFFFF")
    #expect(sample(100, 60) == "#666666" && sample(0, 60) == "#660000" && sample(0, 50) == "#FF0000")
    func hit(_ x: CGFloat, _ y: CGFloat) -> UUID? { Canvas.renderer.node(at: CGPoint(x: x, y: y), in: document, tolerance: 0) }
    #expect(hit(10, 60) == left.id && hit(90, 60) == right.id && hit(50, 60) == nil && hit(60, 60) == nil)
    #expect(hit(0, 50) == line.id && hit(0, 60) == mask.id && hit(100, 60) == nil)
}
