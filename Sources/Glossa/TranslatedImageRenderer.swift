import AppKit
import GlossaCore
import ImageIO
import UniformTypeIdentifiers

// WHY: The median prevents one cramped button from shrinking every paragraph of similar height.
enum TextLayout {
    static let minimumSize: CGFloat = 11
    static let minimumLineHeightRatio: CGFloat = 0.7
    // WHY: A line box is taller than the font size that produced it (ascenders, descenders, line gap).
    static let fontPerLineHeight: CGFloat = 0.8
    static let groupTolerance: CGFloat = 0.1
    static let margin: CGFloat = 4

    typealias Measure = (_ text: String, _ size: CGFloat, _ bold: Bool, _ width: CGFloat) -> CGSize

    struct Item: Equatable {
        /// The original block's box (with padding), image pixels, origin top-left.
        var box: CGRect
        var lineHeight: CGFloat
        var text: String
        var bold: Bool
        // WHY: Growing multi-line paragraphs downward first preserves their column.
        var lineCount: Int = 1
    }

    struct Placement: Equatable {
        var rect: CGRect
        var fontSize: CGFloat
        var bold: Bool
        var overflows: Bool
    }

    static func originalSize(lineHeight: CGFloat) -> CGFloat { lineHeight * fontPerLineHeight }

    static func minimumSize(lineHeight: CGFloat) -> CGFloat { max(minimumSize, lineHeight * minimumLineHeightRatio) }

    static func plan(_ items: [Item], obstacles: [CGRect], bounds: CGRect, measure: Measure = textKitSize) -> [Placement] {
        let free = items.map { freeSpace(for: $0.box, obstacles: obstacles, bounds: bounds) }
        let alone = items.indices.map { fit(items[$0], free: free[$0], measure: measure) }
        let group = groups(items.map(\.lineHeight), bold: items.map(\.bold))
        return items.indices.map { index in
            let sizes = items.indices.filter { group[$0] == group[index] }.map { alone[$0].fontSize }.sorted()
            let size = max(sizes[sizes.count / 2], minimumSize(lineHeight: items[index].lineHeight))
            guard size != alone[index].fontSize else { return alone[index] }
            return place(items[index], at: size, free: free[index], measure: measure)
        }
    }

    static func fit(_ item: Item, free: CGRect, measure: Measure = textKitSize) -> Placement {
        let minimum = minimumSize(lineHeight: item.lineHeight)
        var size = max(originalSize(lineHeight: item.lineHeight), minimum)
        while true {
            let placement = place(item, at: size, free: free, measure: measure)
            if !placement.overflows || size <= minimum { return placement }
            size = max(minimum, (size * 0.92).rounded(.down))
        }
    }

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

    static func freeSpace(for box: CGRect, obstacles: [CGRect], bounds: CGRect) -> CGRect {
        let others = obstacles.filter { $0 != box }
        let beside = others.filter { $0.minY < box.maxY && $0.maxY > box.minY && $0.minX >= box.maxX - 1 }
        let right = max(box.maxX, min(beside.map { $0.minX - margin }.min() ?? bounds.maxX - margin, bounds.maxX))
        let below = others.filter { $0.minX < right && $0.maxX > box.minX && $0.minY >= box.maxY - 1 }
        let bottom = max(box.maxY, min(below.map { $0.minY - margin }.min() ?? bounds.maxY - margin, bounds.maxY))
        return CGRect(x: box.minX, y: box.minY, width: right - box.minX, height: bottom - box.minY)
    }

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

    static func attributes(size: CGFloat, bold: Bool, color: NSColor) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        return [.font: font(size: size, bold: bold), .foregroundColor: color, .paragraphStyle: paragraph]
    }

    static func attributed(_ text: String, size: CGFloat, bold: Bool, color: CGColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: attributes(size: size, bold: bold, color: NSColor(cgColor: color) ?? .black))
    }

    // ADR-0005: Share TextKit layout with the selection layer so highlights match painted glyphs.

    // WHY: TextKit ignores container breaks at greatestFiniteMagnitude.
    static let containerHeight: CGFloat = 1_000_000

    static func container(width: CGFloat) -> NSTextContainer {
        let container = NSTextContainer(size: CGSize(width: max(width, 1), height: containerHeight))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        return container
    }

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

    static func textKitSize(_ text: String, size: CGFloat, bold: Bool, width: CGFloat) -> CGSize {
        let used = Typeset(attributed(text, size: size, bold: bold, color: .black), width: width).usedSize
        return CGSize(width: used.width.rounded(.up), height: used.height.rounded(.up))
    }
}

enum TranslatedImageRenderer {
    enum BlockState: Equatable, Sendable {
        case pending
        case translated(String)
        case failed
    }

    // WHY: Extra pixels painted around a box so anti-aliased edges of the old text disappear.
    static let padding: CGFloat = 2

    struct PlacedText: Equatable, Sendable {
        var block: Int
        var text: String
        /// Image pixels, origin top-left.
        var placement: TextLayout.Placement
        var preservedLines: [TextPiece] = []
        var pieces: [TextPiece] { preservedLines.isEmpty ? [TextPiece(self)] : preservedLines }
    }

    struct Rendering: Sendable {
        var image: CGImage
        var texts: [PlacedText]
    }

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
        var texts = layout(size: bounds.size, blocks: blocks)

        // WHY: Image pixels start at the top left. CoreGraphics draws from the bottom left.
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
        for index in texts.indices {
            let text = texts[index]
            let block = blocks[text.block].block
            // WHY: Unchanged pixels need the original line geometry for selection, not the unused replacement font.
            if block.correction == nil, text.text.utf8.elementsEqual(block.text.utf8) {
                texts[index].preservedLines = TextPiece.lines(of: [block], preservedBlock: text.block)
                continue
            }
            let box = boxes[text.block] ?? text.placement.rect
            let ink = block.ink ?? ImageInk(bitmap: bitmap, text: block.box, box: box)
            toDraw.append((text, ink.foreground.cgColor))
            let rect = flipped(box.union(text.placement.rect))
            fill(rect, with: ink, in: context)
        }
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

    static func encodeForVision(_ image: CGImage) -> ImagePayload? {
        let origWidth = image.width
        let origHeight = image.height
        guard origWidth > 0, origHeight > 0 else { return nil }

        let primary = resizedForVision(image, maxLongEdge: 1600) ?? image
        if primary.width * primary.height <= 1_200_000,
           let png = encodeImage(primary, type: UTType.png.identifier, quality: nil),
           png.count <= 512 * 1024 {
            return ImagePayload(data: png, mimeType: "image/png", pixelWidth: origWidth, pixelHeight: origHeight)
        }
        if let jpeg = encodeImage(primary, type: UTType.jpeg.identifier, quality: 0.88),
           jpeg.count <= 3 * 1024 * 1024 {
            return ImagePayload(data: jpeg, mimeType: "image/jpeg", pixelWidth: origWidth, pixelHeight: origHeight)
        }
        let compact = resizedForVision(image, maxLongEdge: 1200) ?? primary
        if let jpeg = encodeImage(compact, type: UTType.jpeg.identifier, quality: 0.80),
           jpeg.count <= 3 * 1024 * 1024 {
            return ImagePayload(data: jpeg, mimeType: "image/jpeg", pixelWidth: origWidth, pixelHeight: origHeight)
        }
        return nil
    }

    private static func resizedForVision(_ image: CGImage, maxLongEdge: Int) -> CGImage? {
        let width = image.width
        let height = image.height
        let longest = max(width, height)
        guard longest > maxLongEdge else { return image }
        let scale = Double(maxLongEdge) / Double(longest)
        let targetWidth = max(1, Int((Double(width) * scale).rounded()))
        let targetHeight = max(1, Int((Double(height) * scale).rounded()))
        guard let context = CGContext(
            data: nil, width: targetWidth, height: targetHeight,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        return context.makeImage()
    }

    private static func encodeImage(_ image: CGImage, type: String, quality: CGFloat?) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else { return nil }
        let properties: CFDictionary? = quality.map {
            [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary
        }
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
