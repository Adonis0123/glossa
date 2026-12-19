import AppKit
import GlossaCore
import ImageIO
import UniformTypeIdentifiers

struct ImageTextSize: Equatable, Sendable {
    static let automatic = Self(percent: 100)
    static let range = 70...160
    let percent: Int

    init(percent: Int) {
        self.percent = Self.range.contains(percent) && percent.isMultiple(of: 10) ? percent : 100
    }

    var scale: CGFloat { CGFloat(percent) / 100 }
}

enum TextLayout {
    static let minimumSize: CGFloat = 11
    static let groupTolerance: CGFloat = 0.1
    static let margin: CGFloat = 4

    struct Item: Equatable {
        var box: CGRect
        var lineHeight: CGFloat
        var text: String
        var bold: Bool
        var lineCount: Int = 1
    }

    struct Placement: Equatable {
        var rect: CGRect
        var fontSize: CGFloat
        var bold: Bool
        var lineSpacing: CGFloat
        var overflows: Bool
        var limited = false
    }

    static func originalSize(lineHeight: CGFloat) -> CGFloat { max(minimumSize, lineHeight * 0.8) }

    static func plan(_ items: [Item], obstacles: [CGRect], bounds: CGRect, size: ImageTextSize) -> [Placement] {
        let free = items.map { freeSpace(for: $0, obstacles: obstacles, bounds: bounds) }
        let automatic = items.indices.map { index in
            let item = items[index]
            let base = originalSize(lineHeight: item.lineHeight)
            // WHY: A short translation can use the paragraph's leading, but a label must not grow into a neighbour.
            if item.lineCount > 1 {
                let grown = fit(item, base: base, percent: 150, in: item.box, minimum: base)
                if !grown.overflows { return grown }
            }
            return fit(item, base: base, percent: 100, in: free[index])
        }
        let group = groups(items)
        let medians = Dictionary(grouping: items.indices, by: { group[$0] }).mapValues { indices in
            let sizes = indices.map { automatic[$0].fontSize }.sorted()
            return sizes[sizes.count / 2]
        }
        return items.indices.map { index in
            let fitted = automatic[index]
            let baseline = min(fitted.fontSize, medians[group[index]] ?? fitted.fontSize)
            let target = baseline * size.scale
            if target == fitted.fontSize { return fitted }
            var result = fit(items[index], base: baseline, percent: size.percent, in: free[index],
                             minimum: size.percent > 100 ? baseline : minimumSize)
            result.limited = result.fontSize != target
            return result
        }
    }

    private static func fit(_ item: Item, base: CGFloat, percent: Int, in space: CGRect, minimum: CGFloat = minimumSize) -> Placement {
        let target = max(minimum, base * (CGFloat(percent) / 100))
        let desired = place(item, at: target, in: space)
        guard desired.overflows, target > minimum else { return desired }
        var best = place(item, at: minimum, in: space)
        guard !best.overflows else { return best }
        // WHY: The same percentage grid keeps repeated increases from shrinking a paragraph near its limit.
        var lower = Int((minimum / base * 100).rounded(.up)), upper = percent - 1
        while lower <= upper {
            let middle = (lower + upper) / 2
            let candidate = place(item, at: base * (CGFloat(middle) / 100), in: space)
            if candidate.overflows { upper = middle - 1 }
            else { best = candidate; lower = middle + 1 }
        }
        return best
    }

    private static func place(_ item: Item, at size: CGFloat, in space: CGRect) -> Placement {
        let spacing = item.lineCount > 1 ? size * 0.15 : 0
        let string = attributed(item.text, size: size, bold: item.bold, color: .black, lineSpacing: spacing)
        let box = item.box
        var width = box.width
        var used = Typeset(string, width: width).usedSize
        let height = item.lineCount > 1 ? space.height : box.height
        if (used.height > height || used.width > width), space.width > width {
            let wide = Typeset(string, width: space.width).usedSize
            width = min(space.width, max(width, wide.width.rounded(.up)))
            used = width == space.width ? wide : Typeset(string, width: width).usedSize
        }
        let rect = CGRect(origin: box.origin, size: CGSize(width: width, height: min(space.height, max(box.height, used.height))))
        return Placement(rect: rect, fontSize: size, bold: item.bold, lineSpacing: spacing,
                         overflows: used.width > width || used.height > space.height)
    }

    private static func freeSpace(for item: Item, obstacles: [CGRect], bounds: CGRect) -> CGRect {
        let box = item.box
        let clearance = item.lineCount > 1 ? max(margin, item.lineHeight * 0.75) : margin
        let others = obstacles.filter { $0 != box }
        let beside = others.filter { $0.minY < box.maxY && $0.maxY > box.minY && $0.minX > box.minX && $0.maxX > box.maxX }
        let right = max(box.maxX, (beside.map(\.minX).min() ?? bounds.maxX) - clearance)
        let below = others.filter { $0.minX < right && $0.maxX > box.minX && $0.minY > box.minY && $0.maxY > box.maxY }
        let bottom = max(box.maxY, (below.map(\.minY).min() ?? bounds.maxY) - clearance)
        return CGRect(x: box.minX, y: box.minY, width: right - box.minX, height: bottom - box.minY)
    }

    private static func groups(_ items: [Item]) -> [Int] {
        struct Style: Hashable {
            let bold: Bool
            let multiline: Bool
        }
        var result = Array(repeating: 0, count: items.count)
        var group = -1
        let styles = Dictionary(grouping: items.indices) { index in
            Style(bold: items[index].bold, multiline: items[index].lineCount > 1)
        }
        for members in styles.values {
            var base: CGFloat = -1
            for index in members.sorted(by: { items[$0].lineHeight < items[$1].lineHeight }) {
                let height = items[index].lineHeight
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

    static func attributes(size: CGFloat, bold: Bool, color: NSColor, lineSpacing: CGFloat = 0) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = lineSpacing
        return [.font: font(size: size, bold: bold), .foregroundColor: color, .paragraphStyle: paragraph]
    }

    static func attributed(_ text: String, size: CGFloat, bold: Bool, color: CGColor, lineSpacing: CGFloat = 0) -> NSAttributedString {
        let style = attributes(size: size, bold: bold, color: NSColor(cgColor: color) ?? .black, lineSpacing: lineSpacing)
        return NSAttributedString(string: text, attributes: style)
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

    static func layout(size: CGSize, blocks: [(block: ImageTextBlock, state: BlockState)],
                       textSize: ImageTextSize = .automatic) -> [PlacedText] {
        let bounds = CGRect(origin: .zero, size: size)
        let originals = blocks.map { $0.block.box }
        let boxes = originals.map { padded($0, in: bounds, avoiding: originals) }
        var items: [TextLayout.Item] = []
        var drawn: [(index: Int, text: String)] = []
        for (index, entry) in blocks.enumerated() {
            guard case .translated(let text) = entry.state, let box = boxes[index] else { continue }
            items.append(TextLayout.Item(box: box, lineHeight: entry.block.lineHeight, text: text, bold: entry.block.isBold,
                                         lineCount: entry.block.lines.count))
            drawn.append((index, text))
        }
        let placements = TextLayout.plan(items, obstacles: boxes.compactMap { $0 }, bounds: bounds, size: textSize)
        return zip(drawn, placements).map { PlacedText(block: $0.0.index, text: $0.0.text, placement: $0.1) }
    }

    static func render(_ image: CGImage, bitmap: PixelBitmap?, blocks: [(block: ImageTextBlock, state: BlockState)],
                       textSize: ImageTextSize = .automatic) -> Rendering? {
        let width = image.width, height = image.height
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(image, in: bounds)

        let boxes = blocks.map { padded($0.block.box, in: bounds) }
        var texts = layout(size: bounds.size, blocks: blocks, textSize: textSize)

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
            fill(flipped(text.placement.rect), with: ink, in: context)
        }
        context.saveGState()
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        for (text, foreground) in toDraw {
            let placement = text.placement
            let string = TextLayout.attributed(text.text, size: placement.fontSize, bold: placement.bold,
                                               color: foreground, lineSpacing: placement.lineSpacing)
            let typeset = TextLayout.Typeset(string, width: placement.rect.width)
            context.saveGState()
            if placement.overflows { context.clip(to: placement.rect) }
            typeset.manager.drawGlyphs(forGlyphRange: typeset.manager.glyphRange(for: typeset.container), at: placement.rect.origin)
            context.restoreGState()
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

    static func padded(_ box: CGRect, in bounds: CGRect, avoiding obstacles: [CGRect] = []) -> CGRect? {
        let expanded = box.insetBy(dx: -padding, dy: -padding).intersection(bounds)
        guard !expanded.isEmpty else { return nil }
        let nearby = expanded.insetBy(dx: -padding, dy: -padding)
        var left = expanded.minX, right = expanded.maxX, top = expanded.minY, bottom = expanded.maxY
        // WHY: Split narrow gaps without losing the anti-aliasing margin on the other three edges.
        for other in obstacles where nearby.intersects(other) {
            if other.maxX <= box.minX { left = max(left, (other.maxX + box.minX) / 2) }
            if other.minX >= box.maxX { right = min(right, (other.minX + box.maxX) / 2) }
            if other.maxY <= box.minY { top = max(top, (other.maxY + box.minY) / 2) }
            if other.minY >= box.maxY { bottom = min(bottom, (other.minY + box.maxY) / 2) }
        }
        guard right > left, bottom > top else { return nil }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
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
