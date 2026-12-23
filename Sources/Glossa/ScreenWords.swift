import Foundation
import GlossaCore

struct ScreenWords {
    struct Hit: Equatable {
        let box: CGRect
        let text: String
    }

    private let hits: [Hit]

    init(_ text: ScreenText) {
        hits = text.lines.flatMap { line in
            let visible = line.text.trimmingCharacters(in: .whitespaces) as NSString
            // WHY: Vision can report nearly the same box for joined words such as “foo(bar”. Copy everything the highlight covers.
            var words: [TextPiece.Word] = []
            for word in TextPiece.words(in: line) {
                if let last = words.last, last.box.intersection(word.box).width > min(last.box.width, word.box.width) / 2 {
                    words[words.count - 1] = .init(range: NSUnionRange(last.range, word.range), box: last.box.union(word.box))
                }
                else { words.append(word) }
            }
            return words.map { Hit(box: $0.box, text: visible.substring(with: $0.range)) }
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
}
