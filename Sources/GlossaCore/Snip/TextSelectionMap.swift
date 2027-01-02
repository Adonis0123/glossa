import CoreGraphics
import Foundation

// WHY: One answer to "which letters are here" for the frozen screen and every pin. It has no view, so all of it can be tested.
// WHY: Keeping boxes upright lets rotated pins reuse the original recognition result.
package struct TextSelectionMap: Sendable, Equatable {
    // WHY: Only the proportions of the widths matter, so any unit will do. This target may not import CoreText, so the caller measures.
    package typealias Advances = @Sendable (_ text: String) -> [CGFloat]

    // WHY: Offsets count whole characters, so no selection can split an emoji or an accented letter.
    package struct Position: Sendable, Hashable, Comparable {
        package var line: Int
        package var offset: Int
        package init(line: Int, offset: Int) { (self.line, self.offset) = (line, offset) }
        package static func < (a: Self, b: Self) -> Bool { (a.line, a.offset) < (b.line, b.offset) }
    }

    package struct Selection: Sendable, Hashable {
        package var anchor: Position
        package var head: Position
        package init(anchor: Position, head: Position) { (self.anchor, self.head) = (anchor, head) }
        package var start: Position { min(anchor, head) }
        package var end: Position { max(anchor, head) }
        package var isEmpty: Bool { anchor == head }
    }

    // WHY: The same order as a pin. Mirroring comes before turning, and turns are clockwise.
    package struct Orientation: Sendable, Equatable {
        package var quarterTurns = 0, flippedHorizontally = false, flippedVertically = false
        package init(quarterTurns: Int = 0, flippedHorizontally: Bool = false, flippedVertically: Bool = false) {
            self.quarterTurns = ((quarterTurns % 4) + 4) % 4
            self.flippedHorizontally = flippedHorizontally
            self.flippedVertically = flippedVertically
        }

        fileprivate var isSideways: Bool { quarterTurns % 2 != 0 }
        fileprivate var transform: CGAffineTransform {
            let turn = switch quarterTurns {
            case 1: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)
            case 2: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 0, ty: 0)
            case 3: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)
            default: CGAffineTransform.identity
            }
            return CGAffineTransform(scaleX: flippedHorizontally ? -1 : 1, y: flippedVertically ? -1 : 1).concatenating(turn)
        }
    }

    fileprivate enum Link { case newline, wrap, space }

    fileprivate struct Line: Sendable, Equatable {
        var characters: [Character]
        var box: CGRect
        // WHY: One more than the characters. Always ascending, so right-to-left lines store negative places.
        var stops: [CGFloat]
        var direction: CGFloat = 1
        var words: [Range<Int>]
        // WHY: Characters that share one recognized box. Nobody knows exactly where one of them ends.
        var units: [Range<Int>]
        var link = Link.newline

        func rect(_ range: Range<Int>) -> CGRect {
            let a = stops[range.lowerBound] * direction, b = stops[range.upperBound] * direction
            return CGRect(x: min(a, b), y: box.minY, width: abs(b - a), height: box.height)
        }

        func caret(at x: CGFloat) -> Int {
            let place = x * direction
            return stops.indices.min { abs(stops[$0] - place) < abs(stops[$1] - place) } ?? 0
        }

        // WHY: Two columns can arrive as one line. The blank between them is not text.
        func character(at x: CGFloat, reach: CGFloat) -> Int? {
            let place = x * direction
            guard let first = stops.first, let last = stops.last, place >= first - reach, place <= last + reach else { return nil }
            let index = characters.indices.last { stops[$0] <= place } ?? 0
            guard characters[index].isWhitespace else { return index }
            var blank = index..<(index + 1)
            while blank.lowerBound > 0, characters[blank.lowerBound - 1].isWhitespace { blank = (blank.lowerBound - 1)..<blank.upperBound }
            while blank.upperBound < characters.count, characters[blank.upperBound].isWhitespace { blank = blank.lowerBound..<(blank.upperBound + 1) }
            return stops[blank.upperBound] - stops[blank.lowerBound] > box.height ? nil : index
        }
    }

    package let size: CGSize
    package private(set) var orientation = Orientation()
    fileprivate private(set) var lines: [Line]

    // WHY: Expects reading order, as every text reader returns it. Sorting again could tear columns apart.
    package init(_ recognized: [RecognizedLine], size: CGSize, advances: Advances) {
        self.size = size
        lines = recognized.compactMap { Line($0, advances: advances) }
        for index in lines.indices.dropFirst() where Self.wraps(lines[index - 1], into: lines[index]) { lines[index].link = .wrap }
    }

    package var isEmpty: Bool { lines.isEmpty }
    package var lineCount: Int { lines.count }

    package func oriented(_ orientation: Orientation) -> Self {
        var copy = self
        copy.orientation = orientation
        return copy
    }

    package var shownSize: CGSize { orientation.isSideways ? CGSize(width: size.height, height: size.width) : size }

    private var toShown: CGAffineTransform {
        CGAffineTransform(translationX: -size.width / 2, y: -size.height / 2).concatenating(orientation.transform)
            .concatenating(CGAffineTransform(translationX: shownSize.width / 2, y: shownSize.height / 2))
    }

    // WHY: `frame` is where a view shows the whole turned picture, counted from the top left. Zoom and display scale both end here.
    package func pixel(_ point: CGPoint, shownIn frame: CGRect) -> CGPoint {
        guard frame.width > 0, frame.height > 0 else { return .zero }
        return CGPoint(x: (point.x - frame.minX) * shownSize.width / frame.width, y: (point.y - frame.minY) * shownSize.height / frame.height)
    }

    package func rect(_ pixels: CGRect, shownIn frame: CGRect) -> CGRect {
        guard shownSize.width > 0, shownSize.height > 0 else { return .zero }
        let x = frame.width / shownSize.width, y = frame.height / shownSize.height
        return CGRect(x: frame.minX + pixels.minX * x, y: frame.minY + pixels.minY * y, width: pixels.width * x, height: pixels.height * y)
    }

    // WHY: Nil over empty space, where a drag must move the area or the pin. `reach` accepts a near miss, in pixels.
    package func character(at point: CGPoint, reach: CGFloat = 0) -> Position? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        let spot = point.applying(toShown.inverted())
        return lines.indices.filter { lines[$0].box.minY - reach <= spot.y && spot.y <= lines[$0].box.maxY + reach }
            .sorted { abs(lines[$0].box.midY - spot.y) < abs(lines[$1].box.midY - spot.y) }
            .lazy.compactMap { index in lines[index].character(at: spot.x, reach: reach).map { Position(line: index, offset: $0) } }.first
    }

    // WHY: A drag may leave the text, so this always answers unless there is none.
    package func caret(at point: CGPoint) -> Position? {
        guard point.x.isFinite, point.y.isFinite, let last = lines.indices.last else { return nil }
        let spot = point.applying(toShown.inverted())
        let extent = lines.reduce(CGRect.null) { $0.union($1.box) }
        if spot.y < extent.minY { return Position(line: 0, offset: 0) }
        if spot.y > extent.maxY { return Position(line: last, offset: lines[last].characters.count) }
        // WHY: A line beside the point takes precedence over a closer line above it.
        func distance(_ box: CGRect) -> (CGFloat, CGFloat) {
            (max(box.minY - spot.y, 0, spot.y - box.maxY), max(box.minX - spot.x, 0, spot.x - box.maxX))
        }
        let index = lines.indices.min { distance(lines[$0].box) < distance(lines[$1].box) } ?? last
        return Position(line: index, offset: lines[index].caret(at: spot.x))
    }

    package func word(at point: CGPoint, reach: CGFloat = 0) -> Selection? {
        guard let hit = character(at: point, reach: reach) else { return nil }
        let line = lines[hit.line]
        guard !line.characters[hit.offset].isWhitespace else { return nil }
        let range = line.words.first { $0.contains(hit.offset) } ?? hit.offset..<(hit.offset + 1)
        return Selection(anchor: Position(line: hit.line, offset: range.lowerBound), head: Position(line: hit.line, offset: range.upperBound))
    }

    package func selection(from start: CGPoint, to end: CGPoint) -> Selection? {
        guard let anchor = caret(at: start), let head = caret(at: end) else { return nil }
        return Selection(anchor: anchor, head: head)
    }

    package var all: Selection? {
        lines.indices.last.map { Selection(anchor: Position(line: 0, offset: 0), head: Position(line: $0, offset: lines[$0].characters.count)) }
    }

    package func contains(_ point: CGPoint, in selection: Selection) -> Bool {
        guard let hit = character(at: point) else { return false }
        return hit >= selection.start && hit < selection.end
    }

    // WHY: A selection can outlive the map it was made on, for example when a mask removes a line. It then selects less, and never traps.
    private func parts(of selection: Selection) -> [(line: Int, range: Range<Int>)] {
        let start = selection.start, end = selection.end
        return lines.indices.filter { $0 >= start.line && $0 <= end.line }.compactMap { index in
            let count = lines[index].characters.count
            let from = index == start.line ? min(max(start.offset, 0), count) : 0, to = index == end.line ? min(max(end.offset, 0), count) : count
            return from < to ? (index, from..<to) : nil
        }
    }

    package func rects(of selection: Selection) -> [CGRect] {
        let transform = toShown
        return parts(of: selection).map { lines[$0.line].rect($0.range).applying(transform) }
    }

    // WHY: A sentence should paste as one sentence. Only lines that wrap inside a paragraph are joined.
    package func text(of selection: Selection) -> String {
        var result = "", previous: Int?
        for part in parts(of: selection) {
            let piece = String(lines[part.line].characters[part.range])
            if let previous {
                // WHY: A skipped line would otherwise glue its two neighbours together.
                switch part.line == previous + 1 ? lines[part.line].link : .newline {
                case .newline: result += "\n"
                case .space: result += " "
                case .wrap: Self.join(&result, piece)
                }
            }
            result += piece
            previous = part.line
        }
        return result
    }

    // WHY: Chinese has no spaces between lines, and a hyphen at a line end usually splits one word.
    private static func join(_ text: inout String, _ next: String) {
        guard let last = text.last, let first = next.first else { return }
        if last == "-", first.isLowercase, text.dropLast().last?.isLetter == true {
            text.removeLast()
        } else if !isCJK(last), !isCJK(first), !last.isWhitespace, !first.isWhitespace {
            text += " "
        }
    }

    private static func isCJK(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3000...0x303F, 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x3FFFF: true
            default: false
            }
        }
    }

    // WHY: Menus, tables and code also stack aligned lines. Only a long line that fills the paragraph's width was broken by wrapping.
    private static func wraps(_ line: Line, into next: Line) -> Bool {
        let a = line.box, b = next.box, height = max(a.height, b.height), gap = b.minY - a.maxY
        return min(a.height, b.height) >= height * 0.7 && gap >= -height * 0.5 && gap < height * 0.8
            && abs(a.minX - b.minX) < height * 2.5 && a.width >= height * 12 && a.maxX >= b.maxX - height * 2
    }

    // WHY: Call it on the unhidden map after each edit. Hiding an already hidden map again could never bring words back after an undo.
    package func hiding(_ document: AnnotationDocument) -> Self {
        let frame = document.viewport
        var copy = self
        let shapes = document.nodes.compactMap(\.cover)
        guard !shapes.isEmpty, !lines.isEmpty else { return copy }
        // WHY: A mask that cannot be placed might cover anything.
        guard frame.width > 0, frame.height > 0, !frame.isInfinite, frame.origin.x.isFinite, frame.origin.y.isFinite else { copy.lines = []; return copy }
        let scale = CGAffineTransform(scaleX: size.width / frame.width, y: size.height / frame.height)
        let transform = scale.translatedBy(x: -frame.minX, y: -frame.minY)
        var masks: [CGPath] = []
        for shape in shapes {
            guard let path = shape.path(using: transform), !path.isEmpty else { copy.lines = []; return copy }
            masks.append(path)
        }
        // WHY: Recognized boxes are approximate, so a word that ends this close to a mask counts as touched.
        let reach = CGSize(width: 2 * scale.a, height: 2 * scale.d)
        func hides(_ rect: CGRect) -> Bool {
            let area = rect.insetBy(dx: -reach.width, dy: -reach.height)
            return masks.contains { $0.boundingBoxOfPath.intersects(area) && $0.intersects(CGPath(rect: area, transform: nil)) }
        }
        copy.lines = []
        var isWhole = true
        for line in lines {
            guard hides(line.box) || hides(line.rect(line.characters.indices)) else {
                var kept = line
                if !isWhole { kept.link = .newline }
                copy.lines.append(kept)
                isWhole = true
                continue
            }
            let pieces = line.visible { hides($0) }
            for (index, piece) in pieces.enumerated() {
                var piece = piece
                piece.link = index == 0 ? .newline : .space
                copy.lines.append(piece)
            }
            isWhole = false
        }
        return copy
    }
}

private extension TextSelectionMap.Line {
    init?(_ line: RecognizedLine, advances: TextSelectionMap.Advances) {
        let characters = Array(line.text), box = line.box
        guard characters.contains(where: { !$0.isWhitespace }), box.isUsable else { return nil }
        var spans: [(range: Range<Int>, low: CGFloat, high: CGFloat)] = []
        // WHY: Vision reports a space as an empty box at the origin. Using it would stretch the line to the picture's corner.
        let segments = line.segments.filter { $0.box.isUsable && !$0.range.isEmpty && $0.range.lowerBound >= 0 && $0.range.upperBound <= characters.count }
            .sorted { $0.range.lowerBound < $1.range.lowerBound }
        let isReversed = segments.count > 1 && segments[0].box.midX > segments[segments.count - 1].box.midX
        let direction: CGFloat = isReversed ? -1 : 1
        for segment in segments {
            let edges = [segment.box.minX * direction, segment.box.maxX * direction].sorted()
            guard let last = spans.last else { spans.append((segment.range, edges[0], edges[1])); continue }
            let shared = min(last.high, edges[1]) - max(last.low, edges[0])
            // WHY: Vision gives every letter of a Latin word the whole word's box. Those letters share it out between them.
            if segment.range.lowerBound < last.range.upperBound || shared > min(last.high - last.low, edges[1] - edges[0]) / 2 {
                spans[spans.count - 1] = (last.range.lowerBound..<max(last.range.upperBound, segment.range.upperBound), min(last.low, edges[0]), max(last.high, edges[1]))
            } else {
                spans.append((segment.range, edges[0], edges[1]))
            }
        }
        let edges = [box.minX * direction, box.maxX * direction].sorted()
        let units = spans.isEmpty ? [characters.indices] : spans.map(\.range)
        if spans.isEmpty { spans = [(characters.indices, edges[0], edges[1])] }
        for index in spans.indices.dropFirst() where spans[index].range.lowerBound == spans[index - 1].range.upperBound {
            let middle = (spans[index - 1].high + spans[index].low) / 2
            (spans[index - 1].high, spans[index].low) = (middle, middle)
        }

        var stops = [CGFloat](repeating: 0, count: characters.count + 1)
        func fill(_ range: Range<Int>, _ low: CGFloat, _ high: CGFloat) {
            stops[range.lowerBound] = low
            guard !range.isEmpty else { return }
            var widths = advances(String(characters[range]))
            if widths.count != range.count || !widths.allSatisfy({ $0.isFinite && $0 >= 0 }) || widths.reduce(0, +) <= 0 {
                widths = Array(repeating: 1, count: range.count)
            }
            let total = widths.reduce(0, +)
            var sum: CGFloat = 0
            for (index, width) in zip(range, widths) {
                sum += width
                stops[index + 1] = low + (high - low) * sum / total
            }
        }
        var end = 0, place = min(edges[0], spans[0].low)
        for span in spans {
            fill(end..<span.range.lowerBound, place, span.low)
            fill(span.range, span.low, span.high)
            (end, place) = (span.range.upperBound, span.high)
        }
        if end < characters.count { fill(end..<characters.count, place, max(edges[1], place)) }
        // WHY: Neighbouring boxes can overlap by a pixel or two. A caret must never step back.
        for index in stops.indices.dropFirst() { stops[index] = max(stops[index], stops[index - 1]) }

        var words: [Range<Int>] = [], cursor = line.text.startIndex, offset = 0
        line.text.enumerateSubstrings(in: line.text.startIndex..., options: [.byWords, .substringNotRequired]) { _, range, _, _ in
            let lower = offset + line.text.distance(from: cursor, to: range.lowerBound)
            offset = lower + line.text.distance(from: range.lowerBound, to: range.upperBound)
            cursor = range.upperBound
            words.append(lower..<offset)
        }
        self.init(characters: characters, box: box, stops: stops, direction: direction, words: words, units: units)
    }

    // WHY: Half a hidden word can still give the word away, so touching any letter hides the word and everything in the same box.
    func visible(hides: (CGRect) -> Bool) -> [Self] {
        var hidden = characters.indices.map { hides(rect($0..<($0 + 1))) }
        for group in units + words where hidden[group].contains(true) { for index in group { hidden[index] = true } }
        var runs: [Range<Int>] = []
        for index in characters.indices where !hidden[index] {
            if let last = runs.last, last.upperBound == index { runs[runs.count - 1] = last.lowerBound..<(index + 1) } else { runs.append(index..<(index + 1)) }
        }
        return runs.compactMap { run in
            guard let first = run.first(where: { !characters[$0].isWhitespace }), let last = run.last(where: { !characters[$0].isWhitespace }) else { return nil }
            let kept = first..<(last + 1)
            func moved(_ ranges: [Range<Int>]) -> [Range<Int>] {
                ranges.map { $0.clamped(to: kept) }.filter { !$0.isEmpty }.map { ($0.lowerBound - first)..<($0.upperBound - first) }
            }
            return Self(characters: Array(characters[kept]), box: rect(kept), stops: Array(stops[first...(last + 1)]), direction: direction,
                        words: moved(words), units: moved(units))
        }
    }
}

// WHY: The canvas, clipboard and OCR must follow the same curve, including the last subpixel movement.
package struct SmoothStroke {
    package let points: [CGPoint]

    package init(_ samples: [CGPoint]) {
        var kept: [CGPoint] = []
        for point in samples where kept.last.map({ hypot($0.x - point.x, $0.y - point.y) > 0.25 }) ?? true { kept.append(point) }
        if kept.count > 1, let last = samples.last { kept[kept.count - 1] = last }
        points = kept
    }

    package var curves: some Sequence<(control: CGPoint, end: CGPoint)> {
        zip(points, points.dropFirst()).lazy.map { (control: $0, end: CGPoint(x: ($0.x + $1.x) / 2, y: ($0.y + $1.y) / 2)) }
    }

    package var path: CGPath {
        let path = CGMutablePath()
        guard let first = points.first, let last = points.last else { return path }
        path.move(to: first)
        for (control, end) in curves { path.addQuadCurve(to: end, control: control) }
        path.addLine(to: last)
        return path
    }

    package func outline(width: CGFloat) -> CGPath {
        if points.count == 1, let start = points.first {
            return CGPath(ellipseIn: CGRect(origin: start, size: .zero).insetBy(dx: -width / 2, dy: -width / 2), transform: nil)
        }
        return path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)
    }

    package func mask(width: CGFloat, pixelSize: CGFloat) -> CGPath {
        let margin = 3 * pixelSize
        return outline(width: width + 2 * margin)
    }
}

extension AnnotationNode.Area {
    package func sealedPath(using transform: CGAffineTransform) -> CGPath? {
        let scale = min(transform.a, transform.d)
        guard scale > 0, transform.a.isFinite, transform.d.isFinite, transform.tx.isFinite, transform.ty.isFinite else { return nil }
        switch self {
        case .rect(let rect):
            guard rect.standardized.isUsable else { return nil }
            let pixels = rect.standardized.applying(transform)
            guard pixels.isUsable else { return nil }
            return CGPath(rect: pixels, transform: nil)
        case .brush(let points, let width):
            guard !points.isEmpty, points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }), width.isFinite, width > 0 else { return nil }
            var matrix = transform
            return SmoothStroke(points).mask(width: width, pixelSize: 1 / scale).copy(using: &matrix)
        }
    }
}

private enum Cover {
    case area(AnnotationNode.Area)
    case ellipse(CGRect)

    func path(using transform: CGAffineTransform) -> CGPath? {
        switch self {
        case .area(let area): area.sealedPath(using: transform)
        case .ellipse(let rect): rect.isUsable ? CGPath(ellipseIn: rect.applying(transform), transform: nil) : nil
        }
    }
}

extension AnnotationNode {
    // WHY: Every way to copy words asks this one rule, so none of them can hand out what another one hides.
    package var coversWords: Bool { cover != nil }

    package func coverPath(using transform: CGAffineTransform) -> CGPath? { cover?.path(using: transform) }

    func covers(_ rect: CGRect) -> Bool {
        coverPath(using: .identity)?.intersects(CGPath(rect: rect, transform: nil)) == true
    }

    // WHY: The words come from the bare screen, so anything the user drew to cover them counts, not only the solid mask.
    fileprivate var cover: Cover? {
        switch shape {
        case .redact(let area, _): .area(area)
        case .spotlight: nil
        case .rectangle(let rect, _) where style.filled: .area(.rect(rect))
        case .ellipse(let rect) where style.filled: .ellipse(rect)
        default: nil
        }
    }
}

private extension CGRect {
    var isUsable: Bool { !isEmpty && !isInfinite && minX.isFinite && minY.isFinite && maxX.isFinite && maxY.isFinite }
}
