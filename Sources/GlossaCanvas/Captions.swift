import CoreGraphics
import CoreText
import GlossaCore

// WHY: Notes printed below a picture that leaves, because a plate beside its number covers the very thing it points at.
// The overlay shows the same strip while the user works, so nothing in the result comes as a surprise.
package struct Captions: Sendable {
    private struct Row {
        let badge: Badge
        let words: TextBlock
        let color: InkColor
    }

    package let size: CGSize
    package let words: String
    private let rows: [Row]

    // WHY: Words below a picture as narrow as a button would break after every syllable, so the page grows instead.
    private static let narrowest: CGFloat = 240
    private static let fontSize: CGFloat = 13, padding: CGFloat = 12, gap: CGFloat = 8
    // WHY: Fixed colours, because this is part of the picture and must not follow the theme or appearance of whoever made it.
    private static let paper = InkColor(hex: 0xF6F5F2), ink = InkColor(hex: 0x1C1512), edge = InkColor(hex: 0xDAD8D2)

    // WHY: Nil means no number in the picture has words, and then the picture keeps its size. Pass a document from `Canvas.legible`.
    package init?(_ document: AnnotationDocument, width: CGFloat? = nil) {
        let notes = document.nodes.compactMap { node -> (number: Int, node: AnnotationNode)? in
            guard case .counter(let number, let center) = node.shape, !node.note.isEmpty, document.viewport.contains(center) else { return nil }
            return (number, node)
        }.sorted { $0.number < $1.number }
        guard !notes.isEmpty else { return nil }
        let wide = max(width ?? document.viewport.width, Self.narrowest), font = TextBlock.font(size: Self.fontSize)
        let column = notes.map { Badge($0.number, center: .zero, lineWidth: 1).frame.width }.max() ?? 0
        let left = Self.padding + column + Self.gap, line = CTFontGetAscent(font) + CTFontGetDescent(font)
        var top = Self.padding
        rows = notes.map { number, node in
            let height = Badge(number, center: .zero, lineWidth: 1).frame.height, middle = top + height / 2
            let words = TextBlock(node.note, fontSize: Self.fontSize, width: wide - left - Self.padding) { _ in CGPoint(x: left, y: middle - line / 2) }
            top = max(top + height, words.origin.y + words.size.height) + Self.gap
            return Row(badge: Badge(number, center: CGPoint(x: Self.padding + column / 2, y: middle), lineWidth: 1), words: words, color: node.style.color)
        }
        size = CGSize(width: wide, height: (top - Self.gap + Self.padding).rounded(.up))
        words = notes.map { "\($0.number). \($0.node.note)" }.joined(separator: "\n")
    }

    // WHY: The context uses points from the top left, as the ink does.
    package func draw(in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setFillColor(Self.paper.cgColor)
        context.fill(CGRect(origin: .zero, size: size))
        // WHY: A white page above white paper would run into the notes.
        context.setFillColor(Self.edge.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: size.width, height: 1))
        for row in rows {
            row.badge.draw(row.color, in: context)
            context.setFillColor(Self.ink.cgColor)
            row.words.draw(in: context, mode: .fill)
        }
    }

    // WHY: What a receiver sees as the whole picture, for positions that are given as a share of it.
    package func page(below picture: CGRect) -> CGRect {
        CGRect(x: picture.minX, y: picture.minY, width: max(picture.width, size.width), height: picture.height + size.height)
    }

    // WHY: The picture is copied pixel for pixel, and only the page around it is new. `scale` is pixels per point.
    @concurrent
    package func printed(below picture: CGImage, scale: CGFloat) async -> CGImage? {
        let width = max(picture.width, Int((size.width * scale).rounded())), strip = Int((size.height * scale).rounded())
        guard strip > 0, let context = CGContext.bitmap(width: width, height: picture.height + strip, space: picture.colorSpace) else { return nil }
        context.setFillColor(Self.paper.cgColor)
        context.fill([CGRect(x: 0, y: 0, width: width, height: strip), CGRect(x: picture.width, y: strip, width: width - picture.width, height: picture.height)])
        context.interpolationQuality = .none
        context.draw(picture, in: CGRect(x: 0, y: strip, width: picture.width, height: picture.height))
        context.translateBy(x: 0, y: CGFloat(strip))
        context.scaleBy(x: scale, y: -scale)
        draw(in: context)
        return context.makeImage()
    }
}
