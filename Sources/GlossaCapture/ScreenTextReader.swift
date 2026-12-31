import CoreGraphics
import Foundation
import GlossaCore

public enum ScreenTextReader {
    // WHY: Vision shrinks large images, which costs accuracy. Bands stay accurate and finish sooner than one pass.
    private static let bandPixels: CGFloat = 1_500_000
    private static let overlap: CGFloat = 160

    public static func read(_ display: CGImage) async throws -> ScreenText {
        let size = CGSize(width: display.width, height: display.height)
        let bands = bands(of: size)
        guard bands.count > 1 else {
            return ScreenText(lines: try await lines(in: display, recognize: accurate))
        }
        return join(try await read(display, in: bands) { try await lines(in: $0, recognize: accurate) }, height: size.height)
    }

    private static func accurate(_ image: CGImage) async throws -> [OCRLine] {
        try await VisionImageTextReader.recognize(image, detectLanguage: true)
    }

    // WHY: Vision can report no text at all on a wide page full of it, depending on the exact width. Two narrower parts read correctly.
    static func lines(in image: CGImage, recognize: @escaping @Sendable (CGImage) async throws -> [OCRLine]) async throws -> [OCRLine] {
        let found = try await recognize(image)
        let width = CGFloat(image.width), height = CGFloat(image.height)
        guard found.isEmpty, width > 1800 else { return found }
        let part = (width * 2 / 3).rounded(.up)
        let sides = [CGRect(x: 0, y: 0, width: part, height: height), CGRect(x: width - part, y: 0, width: part, height: height)]
        let halves = try await read(image, in: sides, recognize: recognize)
        guard halves.count == 2 else { return found }
        return merge(left: halves[0].1, right: halves[1].1.map { $0.shifted(by: width - part) }, width: width)
    }

    // WHY: Both parts see the middle in full. Prefer a side that holds the whole line, and splice between words only when neither does.
    static func merge(left: [OCRLine], right: [OCRLine], width: CGFloat) -> [OCRLine] {
        let middle = width / 2, rightStart = width / 3, leftEnd = width - rightStart
        var rest = right, result: [OCRLine] = []
        for line in left {
            guard line.box.maxX > rightStart else { result.append(line); continue }
            let twins = rest.filter { other in
                let shared = line.box.intersection(other.box)
                return !shared.isNull && shared.height > min(line.box.height, other.box.height) / 2
            }
            let reach = line.box.height / 2
            // WHY: The right part can join this line to the next column, so drop only what this line already covers.
            rest.removeAll { twins.contains($0) && $0.box.maxX <= line.box.maxX + reach }
            guard let twin = twins.max(by: { $0.box.maxX < $1.box.maxX }), twin.box.maxX > line.box.maxX + reach else {
                result.append(line)
                continue
            }
            rest.removeAll { $0 == twin }
            result.append(line.spliced(with: twin, at: line.box.maxX > leftEnd - reach ? middle : line.box.maxX + reach))
        }
        result += rest
        return OCRGeometry.readingOrder(result.map(\.box)).map { result[$0] }
    }

    private static func read(_ image: CGImage, in bands: [CGRect],
                             recognize: @escaping @Sendable (CGImage) async throws -> [OCRLine]) async throws -> [(CGRect, [OCRLine])] {
        try await withThrowingTaskGroup(of: (CGRect, [OCRLine]).self) { group in
            for band in bands {
                guard let part = image.cropping(to: band) else { throw CaptureError.noText }
                group.addTask { (band, try await recognize(part)) }
            }
            var parts: [(CGRect, [OCRLine])] = []
            for try await part in group { parts.append(part) }
            return parts.sorted { ($0.0.minY, $0.0.minX) < ($1.0.minY, $1.0.minX) }
        }
    }

    static func bands(of size: CGSize) -> [CGRect] {
        let wanted = (size.width * size.height / bandPixels).rounded(.up)
        return split(size, into: Int(max(1, min(wanted, 4, size.height / (overlap * 2)))))
    }

    private static func split(_ size: CGSize, into count: Int) -> [CGRect] {
        let step = size.height / CGFloat(count)
        return (0..<count).map { index in
            let top = index == 0 ? 0 : (CGFloat(index) * step - overlap / 2).rounded()
            let bottom = index == count - 1 ? size.height : (CGFloat(index + 1) * step + overlap / 2).rounded()
            return CGRect(x: 0, y: top, width: size.width, height: bottom - top)
        }
    }

    static func join(_ parts: [(CGRect, [OCRLine])], height: CGFloat) -> ScreenText {
        func same(_ a: CGRect, _ b: CGRect) -> Bool {
            let shared = a.intersection(b)
            return !shared.isNull && shared.height > min(a.height, b.height) / 2 && shared.width > min(a.width, b.width) / 2
        }
        var lines: [OCRLine] = []
        var cut: [CGRect] = []
        for (band, found) in parts {
            let earlier = lines
            for var line in found {
                line.box = line.box.offsetBy(dx: band.minX, dy: band.minY)
                line.segments = line.segments.map { .init(range: $0.range, box: $0.box.offsetBy(dx: band.minX, dy: band.minY)) }
                if (band.minY > 0 && line.box.minY < band.minY + 4) || (band.maxY < height && line.box.maxY > band.maxY - 4) {
                    cut.append(line.box)
                    continue
                }
                // WHY: One band can see only part of a line the other reads in full. Keep the fuller reading.
                let rivals = earlier.filter { same($0.box, line.box) }
                guard rivals.isEmpty || line.box.width > rivals.reduce(0, { $0 + $1.box.width }) + line.box.height * 0.3 else { continue }
                lines.removeAll { rivals.contains($0) }
                lines.append(line)
            }
        }
        let ordered = OCRGeometry.readingOrder(lines.map(\.box)).map { lines[$0] }
        return ScreenText(lines: ordered, unreadable: cut.filter { box in !lines.contains { same($0.box, box) } })
    }
}

private extension OCRLine {
    func shifted(by x: CGFloat) -> OCRLine {
        OCRLine(text: text, box: box.offsetBy(dx: x, dy: 0), segments: segments.map { .init(range: $0.range, box: $0.box.offsetBy(dx: x, dy: 0)) })
    }

    func spliced(with next: OCRLine, at x: CGFloat) -> OCRLine {
        let head = segments.filter { !$0.box.isEmpty && $0.box.midX < x }, tail = next.segments.filter { !$0.box.isEmpty && $0.box.midX >= x }
        guard let last = head.last, let first = tail.first else { return box.width >= next.box.width ? self : next }
        let following = segments.first { $0.range.lowerBound >= last.range.upperBound }?.range.lowerBound ?? text.count
        let kept = text.prefix(following).trimmingCharacters(in: .whitespaces)
        // WHY: Per-character boxes can put the seam inside one word. Neither reading saw a space at that boundary.
        let contiguous = following == last.range.upperBound && next.segments.contains { $0.range.upperBound == first.range.lowerBound }
        let start = contiguous ? kept : kept + OCRGeometry.separator(between: kept, and: String(next.text.dropFirst(first.range.lowerBound)))
        let offset = start.count - first.range.lowerBound
        let moved = tail.map { Segment(range: ($0.range.lowerBound + offset)..<($0.range.upperBound + offset), box: $0.box) }
        return OCRLine(text: start + next.text.dropFirst(first.range.lowerBound), box: box.union(next.box), segments: head + moved)
    }
}
