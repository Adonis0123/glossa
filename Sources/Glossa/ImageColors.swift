import CoreGraphics

/// An sRGB colour taken from image pixels, 0–255 per channel.
struct PixelColor: Equatable, Sendable {
    var red: UInt8
    var green: UInt8
    var blue: UInt8

    static let black = PixelColor(red: 0, green: 0, blue: 0)
    static let white = PixelColor(red: 255, green: 255, blue: 255)

    private static let linear: [Double] = (0...255).map { channel in
        let c = Double(channel) / 255
        return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    /// WCAG relative luminance, 0 (black) to 1 (white).
    var luminance: Double {
        0.2126 * Self.linear[Int(red)] + 0.7152 * Self.linear[Int(green)] + 0.0722 * Self.linear[Int(blue)]
    }

    /// WCAG contrast ratio, 1 to 21.
    func contrast(with other: PixelColor) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    var cgColor: CGColor {
        CGColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    }
}

/// An image's pixels as 8-bit RGBA, top row first, for sampling colours around text.
struct PixelBitmap: Sendable {
    let width: Int
    let height: Int
    /// RGBA, 4 bytes per pixel, rows top to bottom.
    let bytes: [UInt8]

    init(width: Int, height: Int, bytes: [UInt8]) {
        precondition(bytes.count == width * height * 4)
        self.width = width
        self.height = height
        self.bytes = bytes
    }

    init?(_ image: CGImage) {
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.init(width: width, height: height, bytes: bytes)
    }

    func color(x: Int, y: Int) -> PixelColor {
        let i = (y * width + x) * 4
        return PixelColor(red: bytes[i], green: bytes[i + 1], blue: bytes[i + 2])
    }

    /// Pixels in a ring `thickness` pixels wide just outside `box` (image pixels, origin top-left), clipped to the image.
    func ring(around box: CGRect, thickness: Int = 2) -> [PixelColor] {
        let inner = box.integral
        let x0 = max(Int(inner.minX) - thickness, 0), x1 = min(Int(inner.maxX) + thickness, width)
        let y0 = max(Int(inner.minY) - thickness, 0), y1 = min(Int(inner.maxY) + thickness, height)
        guard x0 < x1, y0 < y1 else { return [] }
        let left = min(x1, max(x0, Int(inner.minX))), right = max(x0, min(x1, Int(inner.maxX)))
        let top = Int(inner.minY), bottom = Int(inner.maxY)
        var samples: [PixelColor] = []
        for y in y0..<y1 {
            if y < top || y >= bottom {
                for x in x0..<x1 { samples.append(color(x: x, y: y)) }
            } else {
                for x in x0..<left { samples.append(color(x: x, y: y)) }
                for x in right..<x1 { samples.append(color(x: x, y: y)) }
            }
        }
        return samples
    }

    /// Up to about `limit` evenly spaced pixels inside `box`.
    func samples(inside box: CGRect, limit: Int = 2_000) -> [PixelColor] {
        let clipped = box.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else { return [] }
        let area = Double(clipped.width * clipped.height)
        let step = max(1, Int((area / Double(limit)).squareRoot()))
        var samples: [PixelColor] = []
        for y in stride(from: Int(clipped.minY), to: Int(clipped.maxY), by: step) {
            for x in stride(from: Int(clipped.minX), to: Int(clipped.maxX), by: step) {
                samples.append(color(x: x, y: y))
            }
        }
        return samples
    }
}

/// Picks the colours used to paint a translated block: the background behind the original text,
/// and a text colour that reads well on it.
enum ImageColors {
    /// Text colours below this contrast against the background are replaced by black or white.
    static let minimumContrast = 3.0

    /// Per-channel median of the pixels around the text.
    static func background(ring: [PixelColor]) -> PixelColor {
        guard !ring.isEmpty else { return .white }
        var counts = [(red: Int, green: Int, blue: Int)](repeating: (0, 0, 0), count: 256)
        for color in ring {
            counts[Int(color.red)].red += 1
            counts[Int(color.green)].green += 1
            counts[Int(color.blue)].blue += 1
        }
        let mid = ring.count / 2
        var r = 0, g = 0, b = 0
        var result = PixelColor.black
        for (index, count) in counts.enumerated() {
            if r <= mid { r += count.red; result.red = UInt8(index) }
            if g <= mid { g += count.green; result.green = UInt8(index) }
            if b <= mid { b += count.blue; result.blue = UInt8(index) }
        }
        return result
    }

    /// The original text colour when it can be told apart from the background (the darkest or lightest
    /// pixel inside the box, whichever stands out more), else black or white, whichever contrasts more.
    static func foreground(on background: PixelColor, inside: [PixelColor]) -> PixelColor {
        let backdrop = background.luminance + 0.05
        var best: PixelColor?, bestContrast = 0.0
        for pixel in inside {
            let brightness = pixel.luminance + 0.05
            let contrast = max(brightness, backdrop) / min(brightness, backdrop)
            if contrast > bestContrast { bestContrast = contrast; best = pixel }
        }
        if let best, bestContrast >= minimumContrast { return best }
        return PixelColor.black.contrast(with: background) >= PixelColor.white.contrast(with: background) ? .black : .white
    }
}

/// How heavy the text in a box looks, from its pixels.
enum TextWeight {
    /// A pixel is ink when it contrasts at least this much with the background.
    static let inkContrast = 1.8
    /// Stroke ratios above this read as bold or semibold; regular text measures about 0.12–0.145.
    static let boldStrokeRatio = 0.155
    /// Lines this much taller than the image's typical line are titles, drawn bold too.
    static let titleHeightRatio: CGFloat = 1.3

    static func isBold(strokeRatio: Double, lineHeight: CGFloat, typicalLineHeight: CGFloat) -> Bool {
        strokeRatio > boldStrokeRatio || (typicalLineHeight > 0 && lineHeight >= titleHeightRatio * typicalLineHeight)
    }

    /// Average horizontal run of ink pixels divided by the line height: about the stroke width
    /// relative to the text size. Bold text has thicker strokes than regular text of the same size.
    static func strokeRatio(in bitmap: PixelBitmap, box: CGRect, background: PixelColor, lineHeight: CGFloat) -> Double {
        let clipped = box.integral.intersection(CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height))
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1, lineHeight > 0 else { return 0 }
        let backdrop = background.luminance + 0.05
        let lower = backdrop / inkContrast, upper = backdrop * inkContrast
        var inkPixels = 0, runs = 0
        for y in Int(clipped.minY)..<Int(clipped.maxY) {
            var inRun = false
            for x in Int(clipped.minX)..<Int(clipped.maxX) {
                let value = bitmap.color(x: x, y: y).luminance + 0.05
                let ink = value <= lower || value >= upper
                if ink {
                    inkPixels += 1
                    if !inRun { runs += 1 }
                }
                inRun = ink
            }
        }
        guard runs > 0 else { return 0 }
        return Double(inkPixels) / Double(runs) / Double(lineHeight)
    }
}

/// Reused for every progressive paint. The large sampling bitmap can be released after OCR.
struct ImageInk: Equatable, Sendable {
    let background: PixelColor
    let foreground: PixelColor
    let ramp: [PixelColor]

    init(bitmap: PixelBitmap?, text: CGRect, box: CGRect) {
        let fill = ImageColors.background(ring: bitmap?.ring(around: box) ?? [])
        let ink = ImageColors.foreground(on: fill, inside: bitmap?.samples(inside: text) ?? [])
        background = fill
        foreground = ink
        ramp = Self.gradient(bitmap: bitmap, box: box, foreground: ink)
    }

    /// Two rows of edge samples. Combining them loses vertical shading on banners.
    /// Keep the solid fill on sharp boundaries or when any stop would obscure the text.
    private static func gradient(bitmap: PixelBitmap?, box: CGRect, foreground: PixelColor) -> [PixelColor] {
        guard let bitmap, box.width >= 80, box.width > box.height * 2,
              bitmap.width > 0, bitmap.height > 0 else { return [] }
        let top = max(0, Int(box.minY.rounded(.down)) - 1)
        let bottom = min(bitmap.height - 1, Int(box.maxY.rounded(.up)))
        guard top < bottom else { return [] }
        let steps = 6
        var stops: [PixelColor] = []
        for y in [top, bottom] {
            for index in 0...steps {
                let x = Int(box.minX + box.width * CGFloat(index) / CGFloat(steps))
                let first = max(0, x - 3), last = min(bitmap.width - 1, x + 3)
                guard first <= last else { return [] }
                let color = ImageColors.background(ring: (first...last).map { bitmap.color(x: $0, y: y) })
                guard color.contrast(with: foreground) >= ImageColors.minimumContrast else { return [] }
                if index > 0, let previous = stops.last, color.distance(to: previous) > 72 { return [] }
                if y == bottom, color.distance(to: stops[index]) > 72 { return [] }
                stops.append(color)
            }
        }
        guard let first = stops.first, stops.contains(where: { $0.distance(to: first) > 12 }) else { return [] }
        return stops
    }
}

private extension PixelColor {
    func distance(to other: PixelColor) -> Int {
        max(abs(Int(red) - Int(other.red)), abs(Int(green) - Int(other.green)), abs(Int(blue) - Int(other.blue)))
    }
}
