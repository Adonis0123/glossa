import CoreGraphics
import CoreText
import Foundation
import GlossaCore

extension InkColor {
    var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }

    var opaque: InkColor { InkColor(red: red, green: green, blue: blue) }

    // WHY: Ink lands on any screenshot. The opposite tone around it keeps it readable on a background of its own colour.
    package var contrast: InkColor {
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

    static func of(_ text: String, fontSize: CGFloat, tabular: Bool, width: CGFloat? = nil) -> TextLayout {
        let key = "\(tabular) \(fontSize) \(width ?? 0) \(text)" as NSString
        if let known = cache.layouts.object(forKey: key) { return known }
        let layout = TextLayout(text, font: tabular ? tabularFont(size: fontSize) : TextBlock.font(size: fontSize), width: width)
        cache.layouts.setObject(layout, forKey: key)
        return layout
    }

    // WHY: Tabular digits share one width, so badges 1 to 9 line up and never look shifted.
    private static func tabularFont(size: CGFloat) -> CTFont {
        let feature = [kCTFontFeatureTypeIdentifierKey: kNumberSpacingType, kCTFontFeatureSelectorIdentifierKey: kMonospacedNumbersSelector]
        let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontFeatureSettingsAttribute: [feature]] as CFDictionary)
        return CTFontCreateCopyWithAttributes(TextBlock.font(size: size), 0, nil, descriptor)
    }

    private init(_ text: String, font: CTFont, width limit: CGFloat?) {
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorFromContextAttributeName: kCFBooleanTrue as Any] as CFDictionary
        var rows: [(line: CTLine, baseline: CGFloat)] = [], size = CGSize.zero
        for part in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            guard let string = CFAttributedStringCreate(nil, String(part) as CFString, attributes) else { continue }
            for line in Self.lines(of: string, width: limit) {
                var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
                // WHY: The space a line breaks at would make the plate wider than the words on it.
                let width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading) - (limit == nil ? 0 : CTLineGetTrailingWhitespaceWidth(line))
                // WHY: An empty row reports no height, and Chinese glyphs come from a taller fallback font.
                ascent = max(ascent, CTFontGetAscent(font))
                descent = max(descent, CTFontGetDescent(font))
                rows.append((line, size.height + ascent))
                size = CGSize(width: max(size.width, width), height: size.height + ascent + descent + max(leading, CTFontGetLeading(font)))
            }
        }
        (self.rows, self.size, self.font) = (rows, size, font)
    }

    private static func lines(of string: CFAttributedString, width: CGFloat?) -> [CTLine] {
        let length = CFAttributedStringGetLength(string)
        guard let width, length > 0 else { return [CTLineCreateWithAttributedString(string)] }
        let setter = CTTypesetterCreateWithAttributedString(string)
        var lines: [CTLine] = [], start = 0
        while start < length {
            let count = max(1, CTTypesetterSuggestLineBreak(setter, start, width))
            lines.append(CTTypesetterCreateLine(setter, CFRange(location: start, length: count)))
            start += count
        }
        return lines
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

    init(_ text: String, fontSize: CGFloat, width: CGFloat, place: (CGSize) -> CGPoint) {
        self.fontSize = fontSize
        layout = .of(text, fontSize: fontSize, tabular: false, width: width)
        origin = place(layout.size)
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

    func draw(_ color: InkColor, in context: CGContext) {
        let contrast = color.contrast.cgColor
        for (inset, fill) in [(0, contrast), (ring, color.opaque.cgColor)] {
            context.setFillColor(fill)
            context.addPath(pill(inset: inset))
            context.fillPath()
        }
        context.setFillColor(contrast)
        digits.draw(in: context, mode: .fill)
    }

    func pill(inset: CGFloat) -> CGPath {
        let rect = frame.insetBy(dx: inset, dy: inset)
        return CGPath(roundedRect: rect, cornerWidth: rect.height / 2, cornerHeight: rect.height / 2, transform: nil)
    }
}

// WHY: The side and the width depend only on the badge and the crop. If they followed the words, the plate would jump across the badge while the user types.
package struct NotePlace: Equatable {
    package let fontSize: CGFloat
    package let width: CGFloat
    private let badge: CGRect
    private let viewport: CGRect?
    private let isLeading: Bool

    private static let widest: CGFloat = 260, narrowest: CGFloat = 60, gap: CGFloat = 4
    private var margin: CGVector { CGVector(dx: fontSize * 0.55, dy: fontSize * 0.3) }

    init(badge: CGRect, fontSize: CGFloat, viewport: CGRect?) {
        self.badge = badge
        self.fontSize = fontSize
        self.viewport = viewport.flatMap { $0.isEmpty || $0.isInfinite ? nil : $0 }
        let taken = Self.gap * 2 + fontSize * 1.1
        let right = (self.viewport?.maxX ?? .greatestFiniteMagnitude) - badge.maxX - taken
        let left = self.viewport.map { badge.minX - $0.minX - taken } ?? 0
        isLeading = right < Self.widest && left > right
        let whole = (self.viewport?.width ?? .greatestFiniteMagnitude) - fontSize * 1.1
        width = min(Self.widest, max(Self.narrowest, isLeading ? left : right), max(fontSize * 2, whole))
    }

    // WHY: The first line sits level with the number. Near an edge the plate moves back instead of leaving the picture,
    // and in a very narrow one it may cover the badge, because words nobody can see are worse.
    package func origin(for size: CGSize) -> CGPoint {
        let line = CTFontGetAscent(TextBlock.font(size: fontSize)) + CTFontGetDescent(TextBlock.font(size: fontSize))
        var x = isLeading ? badge.minX - Self.gap - margin.dx - size.width : badge.maxX + Self.gap + margin.dx
        var y = badge.midY - line / 2
        if let viewport {
            x = max(min(x, viewport.maxX - margin.dx - size.width), viewport.minX + margin.dx)
            y = max(min(y, viewport.maxY - margin.dy - size.height), viewport.minY + margin.dy)
        }
        return CGPoint(x: x, y: y)
    }

    package func plate(around words: CGRect) -> CGRect { words.insetBy(dx: -margin.dx, dy: -margin.dy) }
    package var cornerRadius: CGFloat { fontSize * 0.45 }
}

struct Note {
    let text: TextBlock
    let frame: CGRect
    let radius: CGFloat

    init?(_ note: String, number: Int, center: CGPoint, lineWidth: CGFloat, viewport: CGRect?) {
        guard !note.isEmpty else { return nil }
        let place = NotePlace(number, center: center, lineWidth: lineWidth, viewport: viewport)
        text = TextBlock(note, fontSize: place.fontSize, width: place.width, place: place.origin)
        frame = place.plate(around: CGRect(origin: text.origin, size: text.size))
        radius = min(place.cornerRadius, frame.height / 2)
    }

    func plate(inset: CGFloat) -> CGPath {
        let rect = frame.insetBy(dx: inset, dy: inset), radius = max(0, min(radius - inset, rect.height / 2, rect.width / 2))
        return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }
}

extension NotePlace {
    init(_ number: Int, center: CGPoint, lineWidth: CGFloat, viewport: CGRect?) {
        let badge = Badge(number, center: center, lineWidth: lineWidth)
        self.init(badge: badge.frame, fontSize: max(13, badge.digits.fontSize), viewport: viewport)
    }
}
