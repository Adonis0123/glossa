import AppKit

/// Where and how big each translation is drawn.
///
/// Order for one block: keep the original font size inside the original box; if it does not fit,
/// grow into free space to the right, then below (up to the next block or the image edge); then
/// shrink, but never below `minimumSize(lineHeight:)`; still too long, extend downward over whatever
/// is below. Blocks with about the same original line height share one font size: the median of their own
/// fits, so one cramped button does not shrink a whole page of paragraphs; members that do not fit at it extend downward.
enum TextLayout {
    /// Smallest font size in image pixels, whatever the original size.
    static let minimumSize: CGFloat = 11
    /// Never shrink below this share of the original line height.
    static let minimumLineHeightRatio: CGFloat = 0.7
    /// A line box is taller than the font size that produced it (ascenders, descenders, line gap).
    static let fontPerLineHeight: CGFloat = 0.8
    /// Blocks of the same weight with line heights within ±10% count as the same visual group.
    static let groupTolerance: CGFloat = 0.1
    /// Space kept free in front of a neighbouring block or the image edge when growing.
    static let margin: CGFloat = 4

    /// Size the text needs when wrapped to `width` at `size`: the widest line and the total height.
    typealias Measure = (_ text: String, _ size: CGFloat, _ bold: Bool, _ width: CGFloat) -> CGSize

    struct Item: Equatable {
        /// The original block's box (with padding), image pixels, origin top-left.
        var box: CGRect
        var lineHeight: CGFloat
        var text: String
        var bold: Bool
        /// Paragraphs of several lines grow downward first to keep their column; single lines grow to the right first.
        var lineCount: Int = 1
    }

    struct Placement: Equatable {
        /// Where the text is drawn; the background is painted over this and the original box.
        var rect: CGRect
        var fontSize: CGFloat
        var bold: Bool
        /// True when the text runs past the free space and covers what is below.
        var overflows: Bool
    }

    static func originalSize(lineHeight: CGFloat) -> CGFloat { lineHeight * fontPerLineHeight }

    static func minimumSize(lineHeight: CGFloat) -> CGFloat { max(minimumSize, lineHeight * minimumLineHeightRatio) }

    /// Plans every item. `obstacles` are all blocks' boxes, including ones not drawn yet, so text never grows over them.
    static func plan(_ items: [Item], obstacles: [CGRect], bounds: CGRect, measure: Measure = textKitSize) -> [Placement] {
        let free = items.map { freeSpace(for: $0.box, obstacles: obstacles, bounds: bounds) }
        let alone = items.indices.map { fit(items[$0], free: free[$0], measure: measure) }
        let group = groups(items.map(\.lineHeight), bold: items.map(\.bold))
        return items.indices.map { index in
            let sizes = items.indices.filter { group[$0] == group[index] }.map { alone[$0].fontSize }.sorted()
            // Never below this block's own minimum, even when its group's typical size is smaller.
            let size = max(sizes[sizes.count / 2], minimumSize(lineHeight: items[index].lineHeight))
            guard size != alone[index].fontSize else { return alone[index] }
            return place(items[index], at: size, free: free[index], measure: measure)
        }
    }

    /// One block on its own: original size, then growth, then shrinking to the minimum, then overflow.
    static func fit(_ item: Item, free: CGRect, measure: Measure = textKitSize) -> Placement {
        let minimum = minimumSize(lineHeight: item.lineHeight)
        var size = max(originalSize(lineHeight: item.lineHeight), minimum)
        while true {
            let placement = place(item, at: size, free: free, measure: measure)
            if !placement.overflows || size <= minimum { return placement }
            size = max(minimum, (size * 0.92).rounded(.down))
        }
    }

    /// The block at a fixed size: in its box if it fits, else grown right, then down, else overflowing downward.
    static func place(_ item: Item, at size: CGFloat, free: CGRect, measure: Measure = textKitSize) -> Placement {
        let box = item.box
        let inBox = measure(item.text, size, item.bold, box.width)
        if inBox.height <= box.height {
            return Placement(rect: box, fontSize: size, bold: item.bold, overflows: false)
        }
        let widths = item.lineCount > 1 ? [box.width, free.width] : [free.width]
        var needed = CGSize.zero
        for width in widths {
            needed = measure(item.text, size, item.bold, width)
            if needed.height <= free.height { break }
        }
        let rect = CGRect(x: box.minX, y: box.minY, width: max(box.width, needed.width), height: max(box.height, needed.height))
        return Placement(rect: rect, fontSize: size, bold: item.bold, overflows: needed.height > free.height)
    }

    /// The box grown right up to the nearest block beside it (or the image edge), then down up to the nearest block below.
    static func freeSpace(for box: CGRect, obstacles: [CGRect], bounds: CGRect) -> CGRect {
        let others = obstacles.filter { $0 != box }
        let beside = others.filter { $0.minY < box.maxY && $0.maxY > box.minY && $0.minX >= box.maxX - 1 }
        let right = max(box.maxX, min(beside.map { $0.minX - margin }.min() ?? bounds.maxX - margin, bounds.maxX))
        let below = others.filter { $0.minX < right && $0.maxX > box.minX && $0.minY >= box.maxY - 1 }
        let bottom = max(box.maxY, min(below.map { $0.minY - margin }.min() ?? bounds.maxY - margin, bounds.maxY))
        return CGRect(x: box.minX, y: box.minY, width: right - box.minX, height: bottom - box.minY)
    }

    /// A group number per block: bold and regular blocks never share a group, and within each,
    /// heights within `groupTolerance` of a group's smallest height join it.
    static func groups(_ lineHeights: [CGFloat], bold: [Bool]? = nil) -> [Int] {
        let bold = bold ?? Array(repeating: false, count: lineHeights.count)
        var result = Array(repeating: 0, count: lineHeights.count)
        var group = -1
        for weight in [false, true] {
            var base: CGFloat = -1
            let members = lineHeights.indices.filter { bold[$0] == weight }.sorted { lineHeights[$0] < lineHeights[$1] }
            for index in members {
                let height = lineHeights[index]
                if base < 0 || height > base * (1 + groupTolerance) {
                    group += 1
                    base = height
                }
                result[index] = group
            }
        }
        return result
    }

    static func font(size: CGFloat, bold: Bool) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
    }

    /// The font and paragraph settings a translation is drawn with.
    static func attributes(size: CGFloat, bold: Bool, color: NSColor) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        return [.font: font(size: size, bold: bold), .foregroundColor: color, .paragraphStyle: paragraph]
    }

    static func attributed(_ text: String, size: CGFloat, bold: Bool, color: CGColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: attributes(size: size, bold: bold, color: NSColor(cgColor: color) ?? .black))
    }

    // The painted text and the right pane's selectable text are both laid out by TextKit 1 with these
    // settings, so the selection highlight sits exactly on the painted words (CJK breaks and bold included).

    /// Taller than any image. Not `greatestFiniteMagnitude`: TextKit then ignores container breaks.
    static let containerHeight: CGFloat = 1_000_000

    /// A container as wide as the text's rect, with no line padding and room for any number of lines.
    static func container(width: CGFloat) -> NSTextContainer {
        let container = NSTextContainer(size: CGSize(width: max(width, 1), height: containerHeight))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        return container
    }

    /// One translation laid out on its own, ready to draw or measure.
    struct Typeset {
        let storage: NSTextStorage
        let manager = NSLayoutManager()
        let container: NSTextContainer

        init(_ string: NSAttributedString, width: CGFloat) {
            storage = NSTextStorage(attributedString: string)
            container = TextLayout.container(width: width)
            storage.addLayoutManager(manager)
            manager.addTextContainer(container)
            manager.ensureLayout(for: container)
        }

        var usedSize: CGSize { manager.usedRect(for: container).size }

        /// Line fragment rects, origin at the container's top-left.
        var lineRects: [CGRect] {
            var rects: [CGRect] = []
            manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { rect, _, _, _, _ in rects.append(rect) }
            return rects
        }
    }

    /// TextKit's wrapped size; CJK falls back to a system CJK font automatically.
    static func textKitSize(_ text: String, size: CGFloat, bold: Bool, width: CGFloat) -> CGSize {
        let used = Typeset(attributed(text, size: size, bold: bold, color: .black), width: width).usedSize
        return CGSize(width: used.width.rounded(.up), height: used.height.rounded(.up))
    }
}

/// Draws the image with each translated block painted over its original text.
enum TranslatedImageRenderer {
    enum BlockState: Equatable, Sendable {
        /// Still translating: the original text is dimmed.
        case pending
        case translated(String)
        /// Left as it is.
        case failed
    }

    /// Extra pixels painted around a box so anti-aliased edges of the old text disappear.
    static let padding: CGFloat = 2

    /// One translated block as drawn: its index in the image's blocks, its text and where it sits.
    struct PlacedText: Equatable, Sendable {
        var block: Int
        var text: String
        /// Image pixels, origin top-left.
        var placement: TextLayout.Placement
    }

    struct Rendering: Sendable {
        var image: CGImage
        /// Translated blocks in reading order, laid out exactly as they are painted into `image`.
        var texts: [PlacedText]
    }

    /// Where each translated block is drawn in an image of `size` pixels.
    static func layout(size: CGSize, blocks: [(block: ImageTextBlock, state: BlockState)]) -> [PlacedText] {
        let bounds = CGRect(origin: .zero, size: size)
        let boxes = blocks.map { padded($0.block.box, in: bounds) }
        var items: [TextLayout.Item] = []
        var drawn: [(index: Int, text: String)] = []
        for (index, entry) in blocks.enumerated() {
            guard case .translated(let text) = entry.state, let box = boxes[index] else { continue }
            items.append(TextLayout.Item(box: box, lineHeight: entry.block.lineHeight, text: text, bold: entry.block.isBold,
                                         lineCount: entry.block.lines.count))
            drawn.append((index, text))
        }
        let placements = TextLayout.plan(items, obstacles: boxes.compactMap { $0 }, bounds: bounds)
        return zip(drawn, placements).map { PlacedText(block: $0.0.index, text: $0.0.text, placement: $0.1) }
    }

    static func render(_ image: CGImage, bitmap: PixelBitmap?, blocks: [(block: ImageTextBlock, state: BlockState)]) -> Rendering? {
        let width = image.width, height = image.height
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(image, in: bounds)

        let boxes = blocks.map { padded($0.block.box, in: bounds) }
        let texts = layout(size: bounds.size, blocks: blocks)

        // Image pixels have their origin at the top-left; CoreGraphics draws from the bottom-left.
        func flipped(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX, y: CGFloat(height) - rect.maxY, width: rect.width, height: rect.height)
        }
        for (index, entry) in blocks.enumerated() where entry.state == .pending {
            guard let box = boxes[index] else { continue }
            let background = entry.block.ink?.background ?? ImageColors.background(ring: bitmap?.ring(around: box) ?? [])
            context.setFillColor(background.cgColor.copy(alpha: 0.6) ?? background.cgColor)
            context.fill(flipped(box))
        }
        var toDraw: [(PlacedText, CGColor)] = []
        for text in texts {
            let block = blocks[text.block].block
            // Leave unchanged labels, timecodes and icons intact, including their original anti-aliasing.
            if block.correction == nil, text.text.utf8.elementsEqual(block.text.utf8) { continue }
            let box = boxes[text.block] ?? text.placement.rect
            let ink = block.ink ?? ImageInk(bitmap: bitmap, text: block.box, box: box)
            toDraw.append((text, ink.foreground.cgColor))
            let rect = flipped(box.union(text.placement.rect))
            fill(rect, with: ink, in: context)
        }
        // TextKit draws top-down, like the image's own coordinates.
        context.saveGState()
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        for (text, foreground) in toDraw {
            let placement = text.placement
            let string = TextLayout.attributed(text.text, size: placement.fontSize, bold: placement.bold, color: foreground)
            let typeset = TextLayout.Typeset(string, width: placement.rect.width)
            typeset.manager.drawGlyphs(forGlyphRange: typeset.manager.glyphRange(for: typeset.container), at: placement.rect.origin)
        }
        NSGraphicsContext.restoreGraphicsState()
        context.restoreGState()
        guard let rendered = context.makeImage() else { return nil }
        return Rendering(image: rendered, texts: texts)
    }

    /// Blend two horizontal gradients so the top and bottom edges both meet the original image.
    private static func fill(_ rect: CGRect, with ink: ImageInk, in context: CGContext) {
        let columns = ink.ramp.count / 2
        let space = CGColorSpace(name: CGColorSpace.sRGB)
        guard columns > 1,
              let top = CGGradient(colorsSpace: space, colors: ink.ramp.prefix(columns).map(\.cgColor) as CFArray, locations: nil),
              let bottom = CGGradient(colorsSpace: space, colors: ink.ramp.suffix(columns).map(\.cgColor) as CFArray, locations: nil),
              let mask = CGGradient(colorsSpace: space, colors: [CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 0)] as CFArray,
                                    locations: nil) else {
            context.setFillColor(ink.background.cgColor)
            context.fill(rect)
            return
        }
        context.saveGState()
        context.clip(to: rect)
        let left = CGPoint(x: rect.minX, y: rect.midY), right = CGPoint(x: rect.maxX, y: rect.midY)
        context.drawLinearGradient(top, start: left, end: right, options: [])
        context.beginTransparencyLayer(in: rect, auxiliaryInfo: nil)
        context.drawLinearGradient(bottom, start: left, end: right, options: [])
        context.setBlendMode(.destinationIn)
        context.drawLinearGradient(mask, start: CGPoint(x: rect.midX, y: rect.minY),
                                   end: CGPoint(x: rect.midX, y: rect.maxY), options: [])
        context.endTransparencyLayer()
        context.restoreGState()
    }

    static func padded(_ box: CGRect, in bounds: CGRect) -> CGRect? {
        let rect = box.insetBy(dx: -padding, dy: -padding).intersection(bounds)
        return rect.isNull || rect.width <= 0 || rect.height <= 0 ? nil : rect
    }
}
