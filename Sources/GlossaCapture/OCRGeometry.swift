import CoreGraphics
import Foundation
import GlossaCore

typealias OCRLine = RecognizedLine

/// Pure geometry for OCR Hover Translate: pointer → capture region → line → character.
enum OCRGeometry {
    /// Wide enough for a sentence, short enough to stay fast.
    static let regionSize = CGSize(width: 900, height: 160)

    /// The display whose bounds contain `point`, falling back to the nearest one.
    static func display(containing point: CGPoint, in displays: [CGRect]) -> CGRect? {
        displays.first { $0.contains(point) }
            ?? displays.min { distance(point, $0) < distance(point, $1) }
    }

    /// A `size` rect centred on `point`, shifted (and if needed shrunk) to stay inside `display`.
    /// All values are global points with the origin at the top-left of the main display.
    static func region(around point: CGPoint, size: CGSize = regionSize, display: CGRect) -> CGRect {
        let width = min(size.width, display.width)
        let height = min(size.height, display.height)
        let x = min(max((point.x - width / 2).rounded(), display.minX), display.maxX - width)
        let y = min(max((point.y - height / 2).rounded(), display.minY), display.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Maps a global point into pixels of an image captured from `region`; the image may be Retina-scaled.
    static func imagePoint(_ point: CGPoint, region: CGRect, imageSize: CGSize) -> CGPoint {
        let scaleX = region.width > 0 ? imageSize.width / region.width : 1
        let scaleY = region.height > 0 ? imageSize.height / region.height : 1
        return CGPoint(x: (point.x - region.minX) * scaleX, y: (point.y - region.minY) * scaleY)
    }

    /// The line under `point`. A point in the gap between lines goes to the nearer line; a point
    /// more than half a line height above/below, or a line height past either end, hits nothing.
    static func lineIndex(at point: CGPoint, boxes: [CGRect]) -> Int? {
        var best: (index: Int, distance: CGFloat)?
        for (index, box) in boxes.enumerated() {
            let reach = box.height
            guard !box.isEmpty, point.x >= box.minX - reach, point.x <= box.maxX + reach else { continue }
            let vertical = point.y < box.minY ? box.minY - point.y : max(0, point.y - box.maxY)
            guard vertical <= box.height / 2 else { continue }
            // Adjacent toolbar labels often share a baseline and overlap each other's tolerance.
            let horizontal = gap(point.x, box)
            let distance = horizontal * horizontal + vertical * vertical
            if best == nil || distance < best!.distance { best = (index, distance) }
        }
        return best?.index
    }

    /// The character offset under `x` within a line, interpolating inside a segment's box.
    /// Past either end by up to `reach`, it snaps to the first or last character; further out, nil.
    static func characterOffset(atX x: CGFloat, segments: [OCRLine.Segment], reach: CGFloat) -> Int? {
        let sorted = segments.filter { !$0.range.isEmpty && !$0.box.isEmpty }.sorted { $0.box.minX < $1.box.minX }
        guard let first = sorted.first, let last = sorted.last else { return nil }
        if x < first.box.minX { return x >= first.box.minX - reach ? first.range.lowerBound : nil }
        if x > last.box.maxX { return x <= last.box.maxX + reach ? last.range.upperBound - 1 : nil }
        guard let segment = sorted.first(where: { x >= $0.box.minX && x <= $0.box.maxX }) else {
            // In a gap between words: the nearer edge of the nearer word.
            let nearest = sorted.min { gap(x, $0.box) < gap(x, $1.box) }!
            guard gap(x, nearest.box) <= reach else { return nil }
            return x < nearest.box.minX ? nearest.range.lowerBound : nearest.range.upperBound - 1
        }
        guard segment.box.width > 0 else { return segment.range.lowerBound }
        let fraction = (x - segment.box.minX) / segment.box.width
        let offset = Int((fraction * CGFloat(segment.range.count)).rounded(.down))
        return segment.range.lowerBound + min(max(0, offset), segment.range.count - 1)
    }

    /// Sorts boxes top to bottom, and left to right among boxes sharing most of a row.
    static func readingOrder(_ boxes: [CGRect]) -> [Int] {
        boxes.indices.sorted { a, b in
            let lhs = boxes[a], rhs = boxes[b]
            let overlap = min(lhs.maxY, rhs.maxY) - max(lhs.minY, rhs.minY)
            if overlap > 0.5 * min(lhs.height, rhs.height) { return lhs.minX < rhs.minX }
            return lhs.minY < rhs.minY
        }
    }

    /// Joins the line at `index` with the lines above and below it in the same paragraph, so a sentence
    /// wrapped over several lines is read whole. Neighbours are found by geometry, not list order, because
    /// a column beside the paragraph interleaves with it in reading order.
    /// Returns the text and where the line at `index` starts in it.
    static func paragraph(around index: Int, in lines: [OCRLine]) -> (text: String, lineStart: Int) {
        var chain = [index]
        while chain.count < lines.count, let above = nearest(lines, where: { continues(lines[$0], lines[chain[0]]) }, excluding: chain) {
            chain.insert(above, at: 0)
        }
        while chain.count < lines.count, let below = nearest(lines, where: { continues(lines[chain[chain.count - 1]], lines[$0]) }, excluding: chain) {
            chain.append(below)
        }
        var text = ""
        var lineStart = 0
        for (position, i) in chain.enumerated() {
            if position > 0 { text += separator(between: text, and: lines[i].text) }
            if i == index { lineStart = text.count }
            text += lines[i].text
        }
        return (text, lineStart)
    }

    /// The first line, in reading order, matching `predicate` that is not already in the chain.
    static func nearest(_ lines: [OCRLine], where predicate: (Int) -> Bool, excluding chain: [Int]) -> Int? {
        lines.indices.first { !chain.contains($0) && predicate($0) }
    }

    /// Whether `next` is the following line of the same paragraph as `line`.
    static func continues(_ line: OCRLine, _ next: OCRLine) -> Bool {
        let height = max(line.box.height, next.box.height)
        let gap = next.box.minY - line.box.maxY
        let overlapsHorizontally = min(line.box.maxX, next.box.maxX) > max(line.box.minX, next.box.minX)
        let similarHeight = min(line.box.height, next.box.height) >= 0.7 * height
        // Wrapped lines share a left edge, give or take a first-line indent.
        let leftAligned = abs(line.box.minX - next.box.minX) <= 2.5 * height
        return gap >= -0.3 * height && gap < 0.8 * height && overlapsHorizontally && similarHeight && leftAligned
    }

    /// No space between two lines of Chinese or Japanese, a space otherwise.
    static func separator(between previous: String, and next: String) -> String {
        guard let last = previous.last, let first = next.first else { return " " }
        return isCJK(last) && isCJK(first) ? "" : " "
    }

    static func isCJK(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3000...0x303F, 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF: true
            default: false
            }
        }
    }

    static func gap(_ x: CGFloat, _ box: CGRect) -> CGFloat { max(box.minX - x, 0, x - box.maxX) }

    static func distance(_ point: CGPoint, _ rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }
}
