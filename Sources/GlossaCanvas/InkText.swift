import CoreGraphics
import CoreText
import Foundation
import GlossaCore

extension InkColor {
    var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }

    var opaque: InkColor { InkColor(red: red, green: green, blue: blue) }

    // WHY: Ink lands on any screenshot. The opposite tone around it keeps it readable on a background of its own colour.
    var contrast: InkColor {
        0.299 * red + 0.587 * green + 0.114 * blue > 0.65 ? InkColor(red: 0.1, green: 0.1, blue: 0.12) : InkColor(red: 1, green: 1, blue: 1)
    }
}

// WHY: Laying out text costs far more than a hit test may take, so finished layouts are kept. Measurements never change, so any thread may read them.
private final class TextLayout: @unchecked Sendable {
    private let rows: [(line: CTLine, baseline: CGFloat)]
    // WHY: Core Text lets only one thread at a time use a line, and an export can run while the overlay draws the same words.
    private let drawing = NSLock()
    let size: CGSize
    let font: CTFont

    private static let cache = {
        let cache = NSCache<NSString, TextLayout>()
        cache.countLimit = 256
        return LayoutCache(layouts: cache)
    }()

    // WHY: NSCache locks internally but does not say so to the compiler.
    private struct LayoutCache: @unchecked Sendable { let layouts: NSCache<NSString, TextLayout> }

    static func of(_ text: String, fontSize: CGFloat, tabular: Bool) -> TextLayout {
        let key = "\(tabular) \(fontSize) \(text)" as NSString
        if let known = cache.layouts.object(forKey: key) { return known }
        let layout = TextLayout(text, font: tabular ? tabularFont(size: fontSize) : TextBlock.font(size: fontSize))
        cache.layouts.setObject(layout, forKey: key)
        return layout
    }

    // WHY: Tabular digits share one width, so badges 1 to 9 line up and never look shifted.
    private static func tabularFont(size: CGFloat) -> CTFont {
        let feature = [kCTFontFeatureTypeIdentifierKey: kNumberSpacingType, kCTFontFeatureSelectorIdentifierKey: kMonospacedNumbersSelector]
        let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontFeatureSettingsAttribute: [feature]] as CFDictionary)
        return CTFontCreateCopyWithAttributes(TextBlock.font(size: size), 0, nil, descriptor)
    }

    private init(_ text: String, font: CTFont) {
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorFromContextAttributeName: kCFBooleanTrue as Any] as CFDictionary
        var rows: [(line: CTLine, baseline: CGFloat)] = [], size = CGSize.zero
        for part in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            guard let string = CFAttributedStringCreate(nil, String(part) as CFString, attributes) else { continue }
            let line = CTLineCreateWithAttributedString(string)
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            let width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            // WHY: An empty row reports no height, and Chinese glyphs come from a taller fallback font.
            ascent = max(ascent, CTFontGetAscent(font))
            descent = max(descent, CTFontGetDescent(font))
            rows.append((line, size.height + ascent))
            size = CGSize(width: max(size.width, width), height: size.height + ascent + descent + max(leading, CTFontGetLeading(font)))
        }
        (self.rows, self.size, self.font) = (rows, size, font)
    }

    func draw(at origin: CGPoint, in context: CGContext) {
        drawing.withLock {
            for row in rows {
                context.textMatrix = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: origin.x, ty: origin.y + row.baseline)
                CTLineDraw(row.line, context)
            }
        }
    }
}

// WHY: Drawing and hit testing read the same layout, so a click lands on the words that are visible.
struct TextBlock {
    private let layout: TextLayout
    let fontSize: CGFloat
    let origin: CGPoint
    var size: CGSize { layout.size }
    var haloWidth: CGFloat { max(1, fontSize * 0.08) }

    static func font(size: CGFloat) -> CTFont {
        CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
    }

    init(_ text: String, origin: CGPoint, fontSize: CGFloat) {
        self.origin = origin
        self.fontSize = fontSize
        layout = .of(text, fontSize: fontSize, tabular: false)
    }

    // WHY: Digits have no descenders. Centring on their height, not on the line, puts them in the optical middle.
    init(number: Int, center: CGPoint, fontSize: CGFloat) {
        self.fontSize = fontSize
        layout = .of(String(number), fontSize: fontSize, tabular: true)
        origin = CGPoint(x: center.x - layout.size.width / 2, y: center.y + CTFontGetCapHeight(layout.font) / 2 - CTFontGetAscent(layout.font))
    }

    func plate(filled: Bool) -> CGRect {
        let margin = filled ? CGVector(dx: fontSize * 0.4, dy: fontSize * 0.2) : CGVector(dx: haloWidth, dy: haloWidth)
        return CGRect(origin: origin, size: size).insetBy(dx: -margin.dx, dy: -margin.dy)
    }

    func draw(in context: CGContext, mode: CGTextDrawingMode) {
        // WHY: CGContext does not restore the text matrix with the rest of its state.
        let matrix = context.textMatrix
        defer { context.textMatrix = matrix }
        context.setShouldSmoothFonts(false)
        context.setTextDrawingMode(mode)
        layout.draw(at: origin, in: context)
    }
}

struct Badge {
    let frame: CGRect
    let digits: TextBlock
    let ring: CGFloat

    init(_ number: Int, center: CGPoint, lineWidth: CGFloat) {
        let radius = max(10, 8 + 1.5 * lineWidth)
        digits = TextBlock(number: number, center: center, fontSize: radius * 1.15)
        ring = max(1.5, radius * 0.12)
        let half = max(radius, digits.size.width / 2 + radius * 0.55)
        frame = CGRect(x: center.x - half, y: center.y - radius, width: 2 * half, height: 2 * radius)
    }

    func pill(inset: CGFloat) -> CGPath {
        let rect = frame.insetBy(dx: inset, dy: inset)
        return CGPath(roundedRect: rect, cornerWidth: rect.height / 2, cornerHeight: rect.height / 2, transform: nil)
    }
}
