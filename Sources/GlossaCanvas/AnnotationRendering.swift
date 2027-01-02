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

    // WHY: The box a note is typed in must lie where the finished note will, or the words would jump.
    package static func notePlace(of node: AnnotationNode, in viewport: CGRect) -> NotePlace? {
        guard case .counter(let number, let center) = node.shape else { return nil }
        return NotePlace(number, center: center, lineWidth: node.style.lineWidth, viewport: viewport)
    }

    // WHY: Measured as the finished note is. A text view counts the space a line breaks at, which would shift a plate left of its number.
    package static func noteSize(_ note: String, at place: NotePlace) -> CGSize {
        TextBlock(note, fontSize: place.fontSize, width: place.width) { _ in .zero }.size
    }

    // WHY: Words that travel beside the picture may say only what the picture shows. Ink is drawn in order, so a later fill or eraser hides
    // a number or its note, while a mask lies beneath them and hides neither. A note that only runs past a narrow crop or under another note is kept:
    // nobody meant to hide it, and then the words are the one place it can still be read in full.
    // Notes printed below the picture lie under no ink, so there only the number itself counts.
    package static func legible(_ document: AnnotationDocument, notesBelow: Bool = false) -> AnnotationDocument {
        var result = document, hiders: [CGPath] = [], badges: [CGPath] = [], strokes: [Strike] = []
        result.nodes = document.nodes.reversed().compactMap { node in
            switch node.shape {
            case .erase(let area): hiders.append(area.path)
            case .rectangle(let rect, _), .ellipse(let rect):
                if let path = node.coverPath(using: .identity) {
                    hiders.append(path)
                } else {
                    var outline = CGPath(rect: rect.standardized, transform: nil)
                    if case .ellipse = node.shape { outline = CGPath(ellipseIn: rect.standardized, transform: nil) }
                    strokes.append(Strike(frame: outline, width: node.style.lineWidth))
                }
            case .pencil(let points): strokes.append(Strike(points, width: node.style.lineWidth))
            case .line(let from, let to, .none): strokes.append(Strike([from, to], width: node.style.lineWidth))
            case .line(let from, let to, let heads):
                let arrow = Arrow(from: from, to: to, isDouble: heads == .both, isDashed: node.style.dash != .solid, lineWidth: node.style.lineWidth)
                strokes.append(Strike(fill: arrow.path))
                if let shaft = arrow.shaft { strokes.append(Strike(fill: Strike([shaft.from, shaft.to], width: shaft.width).path)) }
            case .curve(let from, let control, let to, let heads):
                let curve = CurvedArrow(from: from, control: control, to: to, heads: heads, width: node.style.lineWidth)
                strokes += [Strike(frame: curve.path, width: curve.width)] + curve.heads.map { Strike(fill: $0.path) }
            case .text where node.style.filled: hiders.append(CGPath(rect: node.inkBounds, transform: nil))
            case .counter(let number, let center):
                // WHY: A number that is hidden itself still hides what lies beneath it.
                // Several things can hide it together though none does alone.
                let solid = hiders + badges, area = Canvas.bare(node).inkBounds, all = solid + strokes.map(\.path)
                let isCovered = solid.contains { $0.contains(center) } || strokes.fill(area)
                    || all.contains { $0.contains(center) } && all.share(of: area) > 0.5
                badges.append(Badge(number, center: center, lineWidth: node.style.lineWidth).pill(inset: 0))
                if isCovered { return nil }
                var kept = node
                if !notesBelow, let note = node.noteInk(in: document.viewport),
                   strokes.crossOut(note.frame) || hiders.contains(where: { $0.intersects(CGPath(rect: note.frame, transform: nil)) }) { kept.note = "" }
                return kept
            default: break
            }
            return node
        }.reversed()
        // WHY: A pen lies over the picture wherever it comes in the order, so it can hide the words of a control whose number was drawn later.
        for index in result.nodes.indices {
            if let subject = result.nodes[index].subject, strokes.crossOut(subject.frame) { result.nodes[index].subject = nil }
        }
        return result
    }

    // WHY: For a picture whose notes stand below it. The numbers stay where they point.
    package static func withoutNotes(_ document: AnnotationDocument) -> AnnotationDocument {
        var document = document
        document.nodes = document.nodes.map(bare)
        return document
    }

    private static func bare(_ node: AnnotationNode) -> AnnotationNode {
        var node = node
        node.note = ""
        return node
    }

    // WHY: The exact ink, for selection handles. Partial redraws add 4 points, because edges round to whole pixels. Null means it paints nothing.
    package static func bounds(of node: AnnotationNode) -> CGRect { node.inkBounds }
}

private struct Strike {
    let path: CGPath
    let width: CGFloat

    init(_ points: [CGPoint], width: CGFloat) {
        path = SmoothStroke(points).outline(width: width)
        self.width = width
    }

    // WHY: A frame is drawn around things to point at them, so a broad one may touch its control. It hides only what it fills.
    init(frame: CGPath, width: CGFloat) {
        self.init(fill: frame.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10))
    }

    // WHY: An arrow points at things in the same way, so it too hides only what it fills.
    init(fill: CGPath) {
        path = fill
        width = 0
    }
}

private extension [Strike] {
    // WHY: Nobody knows where the words on a control lie, so one broad stroke anywhere on it may have crossed them out.
    // A thin one underlines or circles, and hides words only when it goes back and forth.
    func crossOut(_ area: CGRect) -> Bool {
        contains { $0.width >= 6 && $0.path.intersects(CGPath(rect: area, transform: nil)) } || fill(area)
    }

    func fill(_ area: CGRect) -> Bool {
        map(\.path).share(of: area) > 1.0 / 3
    }
}

private extension [CGPath] {
    func share(of area: CGRect) -> Double {
        let near = filter { $0.boundingBoxOfPath.intersects(area) }
        guard !near.isEmpty else { return 0 }
        var hidden = 0
        for row in 0..<8 {
            for column in 0..<24 {
                let point = CGPoint(x: area.minX + area.width * (Double(column) + 0.5) / 24, y: area.minY + area.height * (Double(row) + 0.5) / 8)
                if near.contains(where: { $0.contains(point) }) { hidden += 1 }
            }
        }
        return Double(hidden) / (8 * 24)
    }
}
