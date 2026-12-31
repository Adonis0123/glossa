import CoreGraphics
import CoreImage
import Foundation
import GlossaCore

// WHY: Maps document points to whole source pixels, so redactions neither split a pixel nor shift when the source is cropped.
struct SourceGrid: Equatable {
    let frame: CGRect
    let scale: CGSize
    let pixels: CGRect
    var pixelSize: CGFloat { 1 / min(scale.width, scale.height) }

    init?(_ source: CGImage, frame: CGRect) {
        guard frame.width > 0, frame.height > 0, frame.isFinite else { return nil }
        self.frame = frame
        scale = CGSize(width: CGFloat(source.width) / frame.width, height: CGFloat(source.height) / frame.height)
        pixels = CGRect(x: 0, y: 0, width: source.width, height: source.height)
    }

    func pixels(covering rect: CGRect) -> CGRect {
        CGRect(x: (rect.minX - frame.minX) * scale.width, y: (rect.minY - frame.minY) * scale.height,
               width: rect.width * scale.width, height: rect.height * scale.height).wholePixels
    }

    func points(_ pixels: CGRect) -> CGRect {
        CGRect(x: frame.minX + pixels.minX / scale.width, y: frame.minY + pixels.minY / scale.height,
               width: pixels.width / scale.width, height: pixels.height / scale.height)
    }
}

extension CGRect {
    var isFinite: Bool { [minX, minY, width, height].allSatisfy { $0.isFinite && abs($0) < 1e7 } }

    // WHY: Rounding errors must not claim an extra row, hence the slack.
    var wholePixels: CGRect {
        let left = (minX + 0.001).rounded(.down), top = (minY + 0.001).rounded(.down)
        return CGRect(x: left, y: top, width: (maxX - 0.001).rounded(.up) - left, height: (maxY - 0.001).rounded(.up) - top)
    }
}

struct SolidMask: Equatable {
    var area: AnnotationNode.Area
    var color: CGColor
    var gradient: CGImage?

    // WHY: A softened edge would mix in some of the secret. Every pixel the area touches is replaced whole, on the source and on the output grid.
    func paint(in context: CGContext, grid: SourceGrid?) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setShouldAntialias(false)
        context.setBlendMode(.copy)
        context.setAlpha(1)
        context.setFillColor(color)
        let path: CGPath
        switch area {
        case .rect(let rect):
            let covered = grid.map { $0.points($0.pixels(covering: rect.standardized)) } ?? rect.standardized
            let whole = context.convertToUserSpace(context.convertToDeviceSpace(covered).wholePixels)
            path = CGPath(rect: whole, transform: nil)
        case .brush(let points, let width):
            let pixel = max(grid?.pixelSize ?? 0, 1 / context.deviceScale)
            path = SmoothStroke(points).mask(width: width, pixelSize: pixel)
        }
        context.addPath(path)
        context.fillPath()
        guard let gradient, let grid else { return }
        // WHY: Keep the opaque seal under the gradient. The four texel centers must sit on the four corners of the sampled region.
        let bounds = grid.points(grid.pixels(covering: area.bounds).intersection(grid.pixels))
        context.addPath(path)
        context.clip()
        context.drawUpright(gradient, in: bounds.insetBy(dx: -bounds.width / 2, dy: -bounds.height / 2), quality: .low)
    }
}

enum Redactor {
    // WHY: Creating one compiles shaders and takes GPU memory. It is safe on any thread, so the whole app shares this one.
    static let context = CIContext(options: [.cacheIntermediates: false, .name: "GlossaCanvas"])
    private static let cache = PatchCache()

    struct Patch: Sendable {
        var image: CGImage
        var frame: CGRect
    }

    enum Filter: Equatable { case mosaic(block: CGFloat), blur(radius: CGFloat) }

    struct Key: Equatable {
        var filter: Filter
        var target: CGRect
        var grid: SourceGrid
        var masks: [SolidMask]
    }

    static func masks(for nodes: [AnnotationNode], source: CGImage, grid: SourceGrid?) -> [SolidMask] {
        var solids: [SolidMask] = [], fills: [AnnotationNode.Area] = []
        for node in nodes {
            switch node.shape {
            case .redact(let area, .solidMask): solids.append(SolidMask(area: area, color: node.style.color.opaque.cgColor))
            case .redact(let area, .smartFill): fills.append(area)
            default: break
            }
        }
        guard !fills.isEmpty else { return solids }
        // WHY: Another fill's secret may be on this perimeter. Exclude it before measuring either color, regardless of drawing order.
        let excluded = solids + fills.map { SolidMask(area: $0, color: CGColor(gray: 0, alpha: 0)) }
        return cache.masks(for: excluded, source: source, grid: grid) {
            solids + fills.map { area in
                grid.flatMap { perimeter(of: area, source: source, grid: $0, masks: excluded) }
                    ?? SolidMask(area: area, color: InkColor(hex: 0x808080).cgColor)
            }
        }
    }

    private static func perimeter(of area: AnnotationNode.Area, source: CGImage, grid: SourceGrid, masks: [SolidMask]) -> SolidMask? {
        let inside = grid.pixels(covering: area.bounds).intersection(grid.pixels)
        guard !inside.isEmpty else { return nil }
        let outer = inside.insetBy(dx: -3, dy: -3), gap = inside.insetBy(dx: -1, dy: -1)
        // WHY: Four disjoint strips keep the interior out of the sampler entirely, even on a full-display selection.
        let strips = [
            CGRect(x: outer.minX, y: outer.minY, width: outer.width, height: 2),
            CGRect(x: outer.minX, y: gap.maxY, width: outer.width, height: 2),
            CGRect(x: outer.minX, y: gap.minY, width: 2, height: gap.height),
            CGRect(x: gap.maxX, y: gap.minY, width: 2, height: gap.height),
        ]
        var total = Histogram(), edges: [SIMD3<Double>] = [], space: CGColorSpace?
        for strip in strips {
            let pixels = strip.intersection(grid.pixels)
            guard !pixels.isEmpty else { continue }
            guard let crop = source.cropping(to: pixels),
                  let bitmap = maskedBitmap(crop, pixels: pixels, grid: grid, masks: masks, space: source.colorSpace),
                  let data = bitmap.data else { return nil }
            space = bitmap.colorSpace
            var edge = Histogram()
            for y in 0..<bitmap.height {
                let row = data.advanced(by: y * bitmap.bytesPerRow).assumingMemoryBound(to: UInt8.self)
                for x in 0..<bitmap.width {
                    let pixel = row.advanced(by: 4 * x), alpha = Int(pixel[3])
                    guard alpha > 0 else { continue }
                    for channel in 0..<3 {
                        let value = min((Int(pixel[channel]) * 255 + alpha / 2) / alpha, 255)
                        edge.buckets[channel * 256 + value] += 1
                    }
                    edge.count += 1
                }
            }
            if let median = edge.median { edges.append(median) }
            total.count += edge.count
            for i in total.buckets.indices { total.buckets[i] += edge.buckets[i] }
        }
        guard let space, let median = total.median else { return nil }
        func color(_ rgb: SIMD3<Double>) -> CGColor? {
            CGColor(colorSpace: space, components: [rgb.x / 255, rgb.y / 255, rgb.z / 255, 1])
        }
        guard let base = color(median) else { return nil }
        var mask = SolidMask(area: area, color: base)
        guard edges.count == 4 else { return mask }
        let top = edges[0], bottom = edges[1], left = edges[2], right = edges[3]
        // WHY: A gentle ramp has matching midpoints on both axes. Sharp transitions or unrelated edges get the robust median.
        let x = (right - left) * (inside.width / (inside.width + 4) / 2)
        let y = (bottom - top) * (inside.height / (inside.height + 4) / 2)
        let center = (left + right + top + bottom) / 4
        let spread = (0..<3).map { abs(x[$0]) + abs(y[$0]) }.max() ?? 0
        guard (1...16).contains(spread), (0..<3).allSatisfy({ abs(left[$0] + right[$0] - top[$0] - bottom[$0]) <= 8 }),
              let tile = CGContext.bitmap(width: 2, height: 2, space: space) else { return mask }
        for (index, corner) in [center - x - y, center + x - y, center - x + y, center + x + y].enumerated() {
            guard let value = color(corner) else { return mask }
            tile.setFillColor(value)
            tile.fill(CGRect(x: index % 2, y: 1 - index / 2, width: 1, height: 1))
        }
        mask.gradient = tile.makeImage()
        return mask
    }

    private struct Histogram {
        var buckets = [Int](repeating: 0, count: 3 * 256)
        var count = 0

        var median: SIMD3<Double>? {
            guard count > 0 else { return nil }
            func channel(_ channel: Int) -> Double {
                var sum = 0, low = 0
                for value in 0..<256 {
                    if sum <= (count - 1) / 2 { low = value }
                    sum += buckets[channel * 256 + value]
                    if sum > count / 2 { return Double(low + value) / 2 }
                }
                return 255
            }
            return SIMD3(channel(0), channel(1), channel(2))
        }
    }

    // WHY: `masks` are painted into the input first. Otherwise a blur beside or above a solid mask would smear the secret back out.
    static func patch(_ filter: Filter, covering area: CGRect, source: CGImage, grid: SourceGrid, masks: [SolidMask]) -> Patch? {
        let inside = grid.pixels(covering: area).intersection(grid.pixels)
        guard !inside.isEmpty else { return nil }
        // WHY: One spare pixel outside the clip, so a zoomed-in patch never fades at its own border.
        let target = inside.insetBy(dx: -1, dy: -1)
        let key = Key(filter: filter, target: target, grid: grid, masks: masks)
        let frame = grid.points(target)
        if let image = cache.image(for: key, source: source) { return Patch(image: image, frame: frame) }
        guard let image = render(key, source: source) else { return nil }
        cache.store(image, for: key, source: source)
        return Patch(image: image, frame: frame)
    }

    private static func render(_ key: Key, source: CGImage) -> CGImage? {
        let grid = key.grid, target = key.target
        let block: CGFloat, margin: CGFloat
        switch key.filter {
        case .mosaic(let size):
            block = max(2, (size * grid.scale.width).rounded())
            margin = block * 2
        case .blur(let radius):
            block = max(1, radius * grid.scale.width)
            margin = (block * 3).rounded(.up) + 1
        }
        let sampled = target.insetBy(dx: -margin, dy: -margin).intersection(grid.pixels)
        guard margin.isFinite, let crop = masked(source, to: sampled, key: key) else { return nil }
        // WHY: Counting pixels from the desktop origin keeps mosaic blocks still while the area moves, and after a pin crops the source.
        // WHY: Core Image points up, so rows count down from zero.
        let x = (grid.frame.minX * grid.scale.width).rounded(), y = (grid.frame.minY * grid.scale.height).rounded()
        func place(_ rect: CGRect) -> CGRect { CGRect(x: x + rect.minX, y: -(y + rect.maxY), width: rect.width, height: rect.height) }
        let origin = place(sampled).origin
        let input = CIImage(cgImage: crop).transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y)).clampedToExtent()
        let output = switch key.filter {
        // WHY: CIPixellate copies one pixel per block, which can be a piece of the secret. Averaging first makes each block the mean of its area.
        case .mosaic: input.applyingFilter("CIBoxBlur", parameters: [kCIInputRadiusKey: block / 2]).applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: block, kCIInputCenterKey: CIVector(x: 0, y: 0)])
        case .blur: input.applyingGaussianBlur(sigma: block)
        }
        let space = source.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)
        return context.createCGImage(output, from: place(target), format: .RGBA8, colorSpace: space)
    }

    private static func masked(_ source: CGImage, to pixels: CGRect, key: Key) -> CGImage? {
        guard let crop = source.cropping(to: pixels) else { return nil }
        guard !key.masks.isEmpty else { return crop }
        return maskedBitmap(crop, pixels: pixels, grid: key.grid, masks: key.masks, space: source.colorSpace)?.makeImage()
    }

    private static func maskedBitmap(_ crop: CGImage, pixels: CGRect, grid: SourceGrid, masks: [SolidMask], space: CGColorSpace?) -> CGContext? {
        guard let bitmap = CGContext.bitmap(width: crop.width, height: crop.height, space: space) else { return nil }
        let area = grid.points(pixels), margin = 4 * grid.pixelSize
        bitmap.translateBy(x: 0, y: pixels.height)
        bitmap.scaleBy(x: grid.scale.width, y: -grid.scale.height)
        bitmap.translateBy(x: -area.minX, y: -area.minY)
        bitmap.drawUpright(crop, in: area, quality: .none)
        for mask in masks where mask.area.bounds.insetBy(dx: -margin, dy: -margin).intersects(area) {
            mask.paint(in: bitmap, grid: grid)
        }
        return bitmap
    }
}

// WHY: Drawing a pen stroke repaints every redaction on each pointer move. Reusing finished patches keeps the GPU out of that loop.
private final class PatchCache: @unchecked Sendable {
    private struct Fills {
        weak var source: CGImage?
        let grid: SourceGrid?
        let areas, resolved: [SolidMask]
    }

    private struct Entry {
        // WHY: Weak, so a closed capture is freed at once and a reused address cannot match.
        weak var source: CGImage?
        var key: Redactor.Key
        var image: CGImage
    }

    private let lock = NSLock()
    private var lastFills: Fills?
    private var entries: [Entry] = []
    private let maxBytes = 64 * 1024 * 1024

    func masks(for areas: [SolidMask], source: CGImage, grid: SourceGrid?, make: () -> [SolidMask]) -> [SolidMask] {
        if let cached = lock.withLock({ lastFills }), cached.source === source, cached.grid == grid, cached.areas == areas {
            return cached.resolved
        }
        let resolved = make()
        lock.withLock { lastFills = Fills(source: source, grid: grid, areas: areas, resolved: resolved) }
        return resolved
    }

    func image(for key: Redactor.Key, source: CGImage) -> CGImage? {
        lock.withLock {
            guard let index = entries.lastIndex(where: { $0.source === source && $0.key == key }) else { return nil }
            let entry = entries.remove(at: index)
            entries.append(entry)
            return entry.image
        }
    }

    func store(_ image: CGImage, for key: Redactor.Key, source: CGImage) {
        lock.withLock {
            entries.removeAll { $0.source == nil }
            entries.append(Entry(source: source, key: key, image: image))
            var bytes = entries.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height }
            while entries.count > 32 || bytes > maxBytes, let first = entries.first {
                bytes -= first.image.bytesPerRow * first.image.height
                entries.removeFirst()
            }
        }
    }
}
