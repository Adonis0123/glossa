import CoreGraphics
import GlossaCore

/// Words the user can click on a frozen display, in its pixels.
struct ScreenWords {
    struct Hit: Equatable {
        let box: CGRect
        fileprivate let paragraph: Int

        // WHY: Vision can report one box for joined words such as “call(value”. Only the pointer tells them apart.
        func nearest(to point: CGPoint) -> CGPoint {
            CGPoint(x: min(max(point.x, box.minX + 1), box.maxX - 1), y: box.midY)
        }
    }

    private let paragraphs: [ImageTextBlock]
    private let hits: [Hit]

    init(_ text: ScreenText) {
        paragraphs = ImageTextBlocks.blocks(from: text.lines)
        hits = paragraphs.enumerated().flatMap { index, block in
            block.lines.flatMap { line in TextPiece.words(in: line).map { Hit(box: $0.box, paragraph: index) } }
        }
    }

    // WHY: Vision boxes can miss the edge of a letter. Accept a near miss, but never a click on empty space.
    func hit(at point: CGPoint) -> Hit? {
        func distance(_ box: CGRect) -> CGFloat {
            hypot(max(box.minX - point.x, 0, point.x - box.maxX), max(box.minY - point.y, 0, point.y - box.maxY))
        }
        return hits.lazy.map { ($0, distance($0.box)) }
            .filter { $0.1 <= $0.0.box.height * 0.3 }
            .min { $0.1 < $1.1 }?.0
    }

    /// The clicked word's paragraph with a little context, so the next word is still within reach.
    func paragraph(around hit: Hit) -> CGRect {
        let block = paragraphs[hit.paragraph]
        return block.box.insetBy(dx: -block.lineHeight, dy: -block.lineHeight * 0.75)
    }
}
