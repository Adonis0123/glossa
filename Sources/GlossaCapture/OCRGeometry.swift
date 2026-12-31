import CoreGraphics
import Foundation
import GlossaCore

typealias OCRLine = RecognizedLine

enum OCRGeometry {
    // WHY: Keep enough context for a sentence without processing the whole screen.
    static let regionSize = CGSize(width: 900, height: 160)

    static func display(containing point: CGPoint, in displays: [CGRect]) -> CGRect? {
        displays.first { $0.contains(point) }
            ?? displays.min { distance(point, $0) < distance(point, $1) }
    }

    /// Global points start at the top left of the main display.
    static func region(around point: CGPoint, size: CGSize = regionSize, display: CGRect) -> CGRect {
        let width = min(size.width, display.width)
        let height = min(size.height, display.height)
        let x = min(max((point.x - width / 2).rounded(), display.minX), display.maxX - width)
        let y = min(max((point.y - height / 2).rounded(), display.minY), display.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    // WHY: The capture region is in points, but OCR reports pixels even on Retina displays.
    static func imagePoint(_ point: CGPoint, region: CGRect, imageSize: CGSize) -> CGPoint {
        let scaleX = region.width > 0 ? imageSize.width / region.width : 1
        let scaleY = region.height > 0 ? imageSize.height / region.height : 1
        return CGPoint(x: (point.x - region.minX) * scaleX, y: (point.y - region.minY) * scaleY)
    }

    // WHY: A line can span the blank space occupied by another control. Rank actual
    // word boxes across lines, falling back to a line only when its text is unambiguous.
    static func hit(at point: CGPoint, in lines: [OCRLine]) -> (line: Int, offset: Int)? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        var best: (line: Int, offset: Int)?
        var closest = CGFloat.infinity
        for (index, line) in lines.enumerated() {
            let height = line.box.height
            guard !line.box.isEmpty, gap(point.x, line.box) <= height,
                  point.y >= line.box.minY - height / 2, point.y <= line.box.maxY + height / 2 else { continue }
            let length = line.text.count
            var hasBoxes = false
            func consider(_ box: CGRect, range: Range<Int>) {
                guard !box.isEmpty, !range.isEmpty, range.lowerBound >= 0, range.upperBound <= length else { return }
                hasBoxes = true
                let dx = gap(point.x, box)
                let dy = max(box.minY - point.y, 0, point.y - box.maxY)
                let distance = dx * dx + dy * dy
                guard dx <= height, dy <= height / 2, distance < closest else { return }
                let fraction = min(1, max(0, (point.x - box.minX) / box.width))
                best = (index, min(range.upperBound - 1, range.lowerBound + Int(fraction * CGFloat(range.count))))
                closest = distance
            }
            for segment in line.wordSegments { consider(segment.box, range: segment.range) }
            if !hasBoxes {
                if line.text.allSatisfy(isCJK), line.text.contains(where: \.isLetter) {
                    consider(line.box, range: 0..<length)
                } else if let word = SentenceLocator.onlyWord(in: line.text) {
                    let offset = line.text.distance(from: line.text.startIndex, to: word.lowerBound)
                    consider(line.box, range: offset..<(offset + 1))
                }
            }
        }
        return best
    }

    static func readingOrder(_ boxes: [CGRect]) -> [Int] {
        boxes.indices.sorted { a, b in
            let lhs = boxes[a], rhs = boxes[b]
            let overlap = min(lhs.maxY, rhs.maxY) - max(lhs.minY, rhs.minY)
            if overlap > 0.5 * min(lhs.height, rhs.height) { return lhs.minX < rhs.minX }
            return lhs.minY < rhs.minY
        }
    }

    // WHY: Another column can interleave with a wrapped paragraph in reading order. Use geometry to find neighbours.
    static func paragraph(around index: Int, in lines: [OCRLine]) -> (text: String, lineStart: Int) {
        var chain = [index]
        while chain.count < lines.count, let above = nearest(to: chain[0], in: lines, where: { continues(lines[$0], lines[chain[0]]) }, excluding: chain) {
            chain.insert(above, at: 0)
        }
        while chain.count < lines.count, let below = nearest(to: chain[chain.count - 1], in: lines, where: { continues(lines[chain[chain.count - 1]], lines[$0]) }, excluding: chain) {
            chain.append(below)
        }
        var text = ""
        var lineStart = 0
        for (position, i) in chain.enumerated() {
            if position > 0 {
                if splitsWord(text, before: lines[i].text) { text.removeLast() } else { text += separator(between: text, and: lines[i].text) }
            }
            if i == index { lineStart = text.count }
            text += lines[i].text
        }
        return (text, lineStart)
    }

    static func nearest(to anchor: Int, in lines: [OCRLine], where predicate: (Int) -> Bool, excluding chain: [Int]) -> Int? {
        let box = lines[anchor].box
        func distance(_ index: Int) -> CGFloat {
            let other = lines[index].box
            return max(box.minY - other.maxY, other.minY - box.maxY, 0) + abs(other.minX - box.minX) / 4
        }
        return lines.indices.filter { !chain.contains($0) && predicate($0) }.min { distance($0) < distance($1) }
    }

    static func continues(_ line: OCRLine, _ next: OCRLine) -> Bool {
        let height = max(line.box.height, next.box.height)
        let gap = next.box.minY - line.box.maxY
        let overlapsHorizontally = min(line.box.maxX, next.box.maxX) > max(line.box.minX, next.box.minX)
        let similarHeight = min(line.box.height, next.box.height) >= 0.7 * height
        // WHY: Wrapped lines share a left edge, give or take a first-line indent.
        let leftAligned = abs(line.box.minX - next.box.minX) <= 2.5 * height
        return gap >= -0.3 * height && gap < 0.8 * height && overlapsHorizontally && similarHeight && leftAligned
    }

    // WHY: A hyphen at a line break usually splits one word, so keeping it would translate two fragments.
    static func splitsWord(_ text: String, before next: String) -> Bool {
        guard text.last == "-", let first = next.first, first.isLowercase, let previous = text.dropLast().last else { return false }
        return previous.isLetter
    }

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
