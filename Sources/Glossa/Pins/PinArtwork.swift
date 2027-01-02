import AppKit
import GlossaCanvas
import GlossaCore

// WHY: Every kind of pin is drawn from its source at the current size, so text and colours stay sharp at any zoom.
@MainActor
struct PinArtwork {
    static let cardRadius = Theme.Radius.lg
    private static let padding = CGSize(width: 14, height: 12)
    private static let widestText: CGFloat = 440
    private static let tallestText: CGFloat = 720
    private static let swatch = CGSize(width: 184, height: 112)

    let content: PinnedItem.Content
    let styled: NSAttributedString?

    init(_ content: PinnedItem.Content, styled: NSAttributedString? = nil) {
        self.content = content
        // WHY: A style that covers other words would pin something the user did not copy.
        if case .text(let plain) = content, let styled, styled.string == plain { self.styled = styled } else { self.styled = nil }
    }

    var isCard: Bool { if case .image = content { false } else { true } }

    func size() -> CGSize {
        switch content {
        case .image(let image): return CGSize(width: image.width, height: image.height)
        case .color: return Self.swatch
        case .text(let plain):
            let bounds = text(plain, on: Theme.nsCard).boundingRect(with: CGSize(width: Self.widestText, height: Self.tallestText),
                                                                    options: [.usesLineFragmentOrigin, .usesFontLeading])
            return CGSize(width: max(48, bounds.width.rounded(.up)) + Self.padding.width * 2,
                          height: min(Self.tallestText, bounds.height.rounded(.up)) + Self.padding.height * 2)
        }
    }

    // WHY: `rect` starts at the top left with y pointing down, in a context AppKit knows is flipped.
    func draw(in rect: CGRect, context: CGContext, quality: CGInterpolationQuality) {
        switch content {
        case .image(let image): Self.draw(image, in: rect, context: context, quality: quality)
        case .color(let color): draw(color, in: rect, context: context)
        case .text(let plain):
            Theme.nsCard.setFill()
            rect.fill()
            text(plain, on: Theme.nsCard).draw(with: rect.insetBy(dx: Self.padding.width, dy: Self.padding.height),
                                               options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
        }
    }

    static func draw(_ image: CGImage, in rect: CGRect, context: CGContext, quality: CGInterpolationQuality) {
        context.saveGState()
        context.interpolationQuality = quality
        context.translateBy(x: 0, y: rect.minY + rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: rect)
        context.restoreGState()
    }

    func drawSwatch(in rect: CGRect, context: CGContext) {
        guard case .color(let color) = content else { return }
        if color.alpha < 1 {
            // WHY: Squares behind a see-through colour show how much shows through.
            Theme.nsCard.setFill()
            rect.fill()
            Theme.nsBorder.setFill()
            let side: CGFloat = 8
            for row in 0..<Int((rect.height / side).rounded(.up)) {
                for column in 0..<Int((rect.width / side).rounded(.up)) where (row + column).isMultiple(of: 2) {
                    CGRect(x: rect.minX + CGFloat(column) * side, y: rect.minY + CGFloat(row) * side, width: side, height: side)
                        .intersection(rect).fill()
                }
            }
        }
        context.setFillColor(color.pinColor)
        context.fill([rect])
    }

    struct Caption {
        let ink: NSColor
        // WHY: Set when neither black nor white can be read on the colour itself.
        let plate: NSColor?
        let contrast: Double
    }

    static let readableContrast = 7.0

    // WHY: Between about 0.1 and 0.3 luminance neither ink reaches 7:1, and pure red, mid grey and many blues sit there. Their values stand on a plate of card.
    static func caption(on color: InkColor) -> Caption {
        let papers = color.alpha < 1 ? [Theme.nsCard, Theme.nsBorder] : [Theme.nsCard]
        let backs = papers.map { PixelColor(color, over: PixelColor($0)) }
        func worst(_ ink: PixelColor) -> Double { backs.map { ink.contrast(with: $0) }.min() ?? 1 }
        let black = worst(.black), white = worst(.white)
        if max(black, white) >= readableContrast { return Caption(ink: black >= white ? .black : .white, plate: nil, contrast: max(black, white)) }
        let ink = NSColor(Theme.foreground)
        return Caption(ink: ink, plate: Theme.nsCard, contrast: PixelColor(ink).contrast(with: PixelColor(Theme.nsCard)))
    }

    // WHY: Under load this card crashed the way text with a nil font does, although NSFont.monospacedSystemFont is declared never to return nil.
    // These calls admit that they can fail, and then the values are drawn in the proportional font.
    private static func mono(_ size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let plain = NSFont.systemFont(ofSize: size, weight: weight)
        return plain.fontDescriptor.withDesign(.monospaced).flatMap { NSFont(descriptor: $0, size: size) } ?? plain
    }

    private func draw(_ color: InkColor, in rect: CGRect, context: CGContext) {
        drawSwatch(in: rect, context: context)
        let caption = Self.caption(on: color)
        // WHY: A colour that is only almost solid must not claim to be 100%.
        let share = color.alpha < 1 ? " · \(min(Int((color.alpha * 100).rounded()), 99))%" : ""
        let small = Self.mono(Theme.FontSize.xs, weight: .medium)
        let rows = [("HEX", color.hexText + share, Self.mono(Theme.FontSize.lg, weight: .semibold)),
                    ("RGB", ColorText.channels(color), Self.mono(Theme.FontSize.sm, weight: .medium))]
        let last = rect.maxY - Self.padding.height - 2, first = last - 20
        if let plate = caption.plate {
            // WHY: The colour stays visible on every side, so the card still reads as a swatch and its rim stays true.
            let gap: CGFloat = 6, top = first - 20, radius = Self.cardRadius - gap
            plate.setFill()
            NSBezierPath(roundedRect: CGRect(x: rect.minX + gap, y: top, width: rect.width - gap * 2, height: rect.maxY - gap - top),
                         xRadius: radius, yRadius: radius).fill()
        }
        // WHY: Both values start in one column and each label shares its value's baseline, so two sizes still read as one table.
        let column = rect.minX + Self.padding.width + ("HEX" as NSString).size(withAttributes: [.font: small]).width + 8
        for ((label, value, font), baseline) in zip(rows, [first, last]) {
            for (text, font, x) in [(label, small, rect.minX + Self.padding.width), (value, font, column)] {
                NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: caption.ink])
                    .draw(with: CGRect(x: x, y: baseline, width: 0, height: 0), options: [])
            }
        }
    }

    private func text(_ plain: String, on paper: NSColor) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.lineBreakMode = .byWordWrapping
        let base: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: Theme.FontSize.md), .foregroundColor: NSColor(Theme.foreground), .paragraphStyle: paragraph,
        ]
        // WHY: The card shows at most a screenful. Laying out a whole copied log on every zoom step would stall.
        let shown = String(plain.prefix(20_000))
        let result = NSMutableAttributedString(string: shown, attributes: base)
        guard let styled else { return result }
        let whole = NSRange(location: 0, length: result.length), back = PixelColor(paper)
        styled.enumerateAttributes(in: whole) { attributes, range, _ in
            // WHY: Only looks are kept. Links, attachments and paragraph rules could act or break the card.
            for key in [NSAttributedString.Key.underlineStyle, .strikethroughStyle] {
                if let value = attributes[key] { result.addAttribute(key, value: value, range: range) }
            }
            if let font = attributes[.font] as? NSFont, let sized = NSFont(descriptor: font.fontDescriptor, size: min(max(font.pointSize, 11), 32)) {
                result.addAttribute(.font, value: sized, range: range)
            }
            // WHY: Text copied from a dark editor is often white. A colour that cannot be read here is dropped.
            if let color = attributes[.foregroundColor] as? NSColor, PixelColor(color, over: back).contrast(with: back) >= 4.5 {
                result.addAttribute(.foregroundColor, value: color, range: range)
            }
        }
        return result
    }

    static let cardScale: CGFloat = 2

    func pixels(size: CGSize) -> CGImage? {
        if case .image(let image) = content { return image }
        let width = Int((size.width * Self.cardScale).rounded(.up)), height = Int((size.height * Self.cardScale).rounded(.up))
        guard let context = CGContext.bitmap(width: width, height: height, space: CGColorSpace(name: CGColorSpace.sRGB)) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: Self.cardScale, y: -Self.cardScale)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        NSApplication.shared.effectiveAppearance.performAsCurrentDrawingAppearance {
            draw(in: CGRect(origin: .zero, size: size), context: context, quality: .high)
        }
        return context.makeImage()
    }

    // WHY: Copies and files must look like the pin, including its turns and mirroring, at the picture's own resolution.
    @concurrent
    nonisolated static func oriented(_ image: CGImage, by orientation: CGAffineTransform) async -> CGImage? {
        guard !orientation.isIdentity else { return image }
        let size = CGSize(width: image.width, height: image.height), isSideways = orientation.a == 0
        let width = isSideways ? image.height : image.width, height = isSideways ? image.width : image.height
        guard let context = CGContext.bitmap(width: width, height: height, space: image.colorSpace) else { return nil }
        context.interpolationQuality = .none
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        context.concatenate(orientation)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
        return context.makeImage()
    }
}

extension PixelColor {
    // WHY: What the eye gets from a see-through colour is its mix with the paper, so contrast is measured on that.
    fileprivate init(_ color: InkColor, over paper: PixelColor) {
        func mix(_ part: Double, _ under: UInt8) -> UInt8 {
            UInt8(clamping: Int((part * 255 * color.alpha + Double(under) * (1 - color.alpha)).rounded()))
        }
        self.init(red: mix(color.red, paper.red), green: mix(color.green, paper.green), blue: mix(color.blue, paper.blue))
    }

    fileprivate init(_ color: NSColor, over paper: PixelColor) {
        let value = color.usingColorSpace(.sRGB) ?? .black
        self.init(InkColor(red: value.redComponent, green: value.greenComponent, blue: value.blueComponent, alpha: value.alphaComponent), over: paper)
    }

    fileprivate init(_ color: NSColor) {
        let value = color.usingColorSpace(.sRGB) ?? .black
        func byte(_ part: CGFloat) -> UInt8 { UInt8(clamping: Int((part * 255).rounded())) }
        self.init(red: byte(value.redComponent), green: byte(value.greenComponent), blue: byte(value.blueComponent))
    }
}

private extension InkColor {
    var pinColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
}
