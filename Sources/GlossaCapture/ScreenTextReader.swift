import CoreGraphics
import GlossaCore

/// Reads a whole frozen display while the user is still choosing what to capture.
public enum ScreenTextReader {
    // WHY: Vision shrinks large images, which costs accuracy. Bands stay accurate and finish sooner than one pass.
    private static let bandPixels: CGFloat = 4_500_000
    private static let overlap: CGFloat = 160

    public static func read(_ display: CGImage) async throws -> ScreenText {
        let size = CGSize(width: display.width, height: display.height)
        let bands = bands(of: size)
        guard bands.count > 1 else {
            return ScreenText(lines: try await VisionImageTextReader.recognize(display, detectLanguage: true))
        }
        let parts = try await withThrowingTaskGroup(of: (CGRect, [OCRLine]).self) { group in
            for band in bands {
                guard let image = display.cropping(to: band) else { throw CaptureError.noText }
                group.addTask { (band, try await VisionImageTextReader.recognize(image, detectLanguage: true)) }
            }
            var parts: [(CGRect, [OCRLine])] = []
            for try await part in group { parts.append(part) }
            return parts.sorted { $0.0.minY < $1.0.minY }
        }
        return join(parts, height: size.height)
    }

    static func bands(of size: CGSize) -> [CGRect] {
        let wanted = (size.width * size.height / bandPixels).rounded(.up)
        let count = Int(max(1, min(wanted, 4, size.height / (overlap * 2))))
        let step = size.height / CGFloat(count)
        return (0..<count).map { index in
            let top = index == 0 ? 0 : (CGFloat(index) * step - overlap / 2).rounded()
            let bottom = index == count - 1 ? size.height : (CGFloat(index + 1) * step + overlap / 2).rounded()
            return CGRect(x: 0, y: top, width: size.width, height: bottom - top)
        }
    }

    /// Each part holds its band and the lines found there, relative to the band.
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
