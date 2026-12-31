import CoreGraphics
import CoreText
import GlossaCore

// WHY: The overlay, a pin and the exported image all call `draw`, so what is saved cannot differ from what was shown.
package protocol AnnotationRendering: Sendable {
    // WHY: `context` uses document points from the top left. `source` covers `frame` and feeds the redactions.
    func draw(_ document: AnnotationDocument, over source: CGImage, frame: CGRect, in context: CGContext)
    func node(at point: CGPoint, in document: AnnotationDocument, tolerance: CGFloat) -> AnnotationNode.ID?
}

extension AnnotationRendering {
    @concurrent
    package func flatten(_ document: AnnotationDocument, over source: CGImage, frame: CGRect) async -> CGImage? {
        let area = document.viewport
        guard frame.width > 0, frame.height > 0, !area.isEmpty else { return nil }
        let x = CGFloat(source.width) / frame.width, y = CGFloat(source.height) / frame.height
        let width = Int((area.width * x).rounded()), height = Int((area.height * y).rounded())
        guard width > 0, height > 0, let context = CGContext.bitmap(width: width, height: height, space: source.colorSpace) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: x, y: -y)
        context.translateBy(x: -area.minX, y: -area.minY)
        // WHY: The capture already has the right pixels. Smoothing would only blur them.
        context.drawUpright(source, in: frame, quality: .none)
        guard !Task.isCancelled else { return nil }
        draw(document, over: source, frame: frame, in: context)
        return context.makeImage()
    }
}

package enum Canvas {
    package static let renderer: any AnnotationRendering = InkRenderer()

    // WHY: An inline text editor must use this font and these bounds, or the words jump when typing ends.
    package static func textFont(size: CGFloat) -> CTFont { TextBlock.font(size: size) }

    // WHY: The exact ink, for selection handles. Partial redraws add 4 points, because edges round to whole pixels. Null means it paints nothing.
    package static func bounds(of node: AnnotationNode) -> CGRect { node.inkBounds }
}
