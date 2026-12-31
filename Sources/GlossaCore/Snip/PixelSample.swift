import CoreGraphics
import Foundation

package struct PixelSample: Sendable, Equatable {
    package var sRGB: InkColor
    package var displayP3: InkColor

    // WHY: One source pixel, converted once per space. Scaling or an 8-bit detour would change the value the user copies.
    package init?(_ image: CGImage, x: Int, y: Int) {
        guard x >= 0, y >= 0, x < image.width, y < image.height,
              let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
              let narrow = CGColorSpace(name: CGColorSpace.sRGB), let wide = CGColorSpace(name: CGColorSpace.displayP3) else { return nil }
        // WHY: Drawing into another space rounds enough to turn vivid colours into a neighbour. Converting the pixel's own numbers does not.
        if let own = pixel.colorSpace, own.model == .rgb, let values = Self.read(pixel, in: own),
           let sRGB = InkColor(values, from: own, to: narrow), let displayP3 = InkColor(values, from: own, to: wide) {
            (self.sRGB, self.displayP3) = (sRGB, displayP3)
        } else if let sRGB = Self.read(pixel, in: narrow), let displayP3 = Self.read(pixel, in: wide) {
            (self.sRGB, self.displayP3) = (InkColor(clamping: sRGB), InkColor(clamping: displayP3))
        } else {
            return nil
        }
    }

    // WHY: The pointer may sit on the far edge, one past the last pixel. It still points at that pixel.
    package static func nearest(in image: CGImage, x: Int, y: Int) -> PixelSample? {
        PixelSample(image, x: min(max(x, 0), image.width - 1), y: min(max(y, 0), image.height - 1))
    }

    private static func read(_ pixel: CGImage, in space: CGColorSpace) -> [CGFloat]? {
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGImageByteOrderInfo.order32Little.rawValue
        guard let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 32, bytesPerRow: 16, space: space, bitmapInfo: info),
              let data = context.data?.assumingMemoryBound(to: Float.self) else { return nil }
        context.setBlendMode(.copy)
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let alpha = CGFloat(data[3])
        guard alpha > 0 else { return [0, 0, 0, 0] }
        return (0..<3).map { CGFloat(data[$0]) / alpha } + [alpha]
    }
}

private extension InkColor {
    // WHY: Only the result is clamped. Extended spaces hold wide colours as numbers outside 0 to 1.
    init(clamping values: [CGFloat]) {
        let parts = values.map { Double(min(max($0, 0), 1)) }
        self.init(red: parts[0], green: parts[1], blue: parts[2], alpha: parts[3])
    }

    init?(_ values: [CGFloat], from source: CGColorSpace, to target: CGColorSpace) {
        guard let parts = CGColor(colorSpace: source, components: values)?.converted(to: target, intent: .relativeColorimetric, options: nil)?.components,
              parts.count == 4 else { return nil }
        self.init(clamping: parts)
    }
}

package enum ColorFormat: String, CaseIterable, Codable, Sendable {
    case rgb, hex, displayP3

    package static func available(displayP3: Bool) -> [Self] { displayP3 ? allCases : [.rgb, .hex] }

    package func next(displayP3: Bool) -> Self {
        let formats = Self.available(displayP3: displayP3)
        // WHY: The setting can turn off while Display P3 is the format in use.
        guard let index = formats.firstIndex(of: self) else { return .rgb }
        return formats[(index + 1) % formats.count]
    }

    // WHY: `ColorText.parse` must read every one of these back, or a copied colour cannot be pinned.
    package func text(_ sample: PixelSample) -> String {
        switch self {
        case .rgb: ColorText.channels(sample.sRGB)
        case .hex: sample.sRGB.hexText
        case .displayP3: "color(display-p3 \(Self.fractions(sample.displayP3)))"
        }
    }

    // WHY: The loupe is narrow. It shows a short form and copies the full one.
    package func label(_ sample: PixelSample) -> String {
        self == .displayP3 ? "P3 " + Self.fractions(sample.displayP3, digits: 2) : text(sample)
    }

    // WHY: With three decimals some vivid colours read back up to two steps off. Four return every one exactly.
    private static func fractions(_ color: InkColor, digits: Int = 4) -> String {
        String(format: "%.\(digits)f %.\(digits)f %.\(digits)f", locale: Locale(identifier: "en_US_POSIX"), color.red, color.green, color.blue)
    }
}

// WHY: Copying a colour and pinning it again must agree, so the loupe and the clipboard share one grammar.
package enum ColorText {
    package static func channels(_ color: InkColor) -> String { "\(color.bytes.red), \(color.bytes.green), \(color.bytes.blue)" }

    // WHY: The whole text must be a colour. A sentence that mentions one is still a sentence.
    package static func parse(_ text: String) -> InkColor? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard text.utf8.count <= 64 else { return nil }
        if text.hasPrefix("#") { return hex(text.dropFirst(), lengths: [3, 4, 6, 8]) }
        for name in ["rgba(", "rgb("] where text.hasPrefix(name) && text.hasSuffix(")") {
            return channels(in: text.dropFirst(name.count).dropLast(), of: 255)
        }
        let wide = "color(display-p3 "
        if text.hasPrefix(wide), text.hasSuffix(")") { return channels(in: text.dropFirst(wide.count).dropLast(), of: 1).flatMap(fromDisplayP3) }
        // WHY: Without a leading #, three or four letters are far more often a word than a colour.
        return triple(text) ?? hex(text[...], lengths: [6])
    }

    private static func hex(_ digits: Substring, lengths: Set<Int>) -> InkColor? {
        guard digits.allSatisfy({ $0.isASCII && $0.isHexDigit }), lengths.contains(digits.count) else { return nil }
        let full = digits.count < 6 ? digits.map { "\($0)\($0)" }.joined() : String(digits)
        guard let value = UInt32(full, radix: 16) else { return nil }
        guard full.count == 8 else { return InkColor(hex: value) }
        var color = InkColor(hex: value >> 8)
        color.alpha = Double(value & 0xFF) / 255
        return color
    }

    private static func channels(in list: Substring, of whole: Double) -> InkColor? {
        let parts = list.split { $0 == "," || $0 == "/" || $0.isWhitespace }
        guard parts.count == 3 || parts.count == 4 else { return nil }
        func value(_ part: Substring, of whole: Double) -> Double? {
            let isPercent = part.hasSuffix("%")
            guard let number = Double(isPercent ? part.dropLast() : part) else { return nil }
            let share = number / (isPercent ? 100 : whole)
            return (0...1).contains(share) ? share : nil
        }
        let channels = parts.prefix(3).compactMap { value($0, of: whole) }
        guard channels.count == 3, let alpha = parts.count == 4 ? value(parts[3], of: 1) : 1 else { return nil }
        return InkColor(red: channels[0], green: channels[1], blue: channels[2], alpha: alpha)
    }

    // WHY: Commas are required, because three bare numbers are usually just numbers. A decimal point means fractions of one.
    private static func triple(_ text: String) -> InkColor? {
        let parts = text.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isNumber || $0 == ".") } }) else { return nil }
        let whole: Double = parts.contains { $0.contains(".") } ? 1 : 255
        let values = parts.compactMap(Double.init).map { $0 / whole }
        guard values.count == 3, values.allSatisfy({ (0...1).contains($0) }) else { return nil }
        return InkColor(red: values[0], green: values[1], blue: values[2])
    }

    private static func fromDisplayP3(_ color: InkColor) -> InkColor? {
        guard let wide = CGColorSpace(name: CGColorSpace.displayP3), let narrow = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return InkColor([color.red, color.green, color.blue, color.alpha].map { CGFloat($0) }, from: wide, to: narrow)
    }
}
