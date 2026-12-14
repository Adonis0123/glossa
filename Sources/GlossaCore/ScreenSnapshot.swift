import CoreGraphics

/// One display frozen in memory for the Image Shortcut: the user draws a region on it and the
/// crop comes from these same pixels, so nothing on screen can change between drag and capture.
public struct ScreenSnapshot: Sendable {
    public var displayID: CGDirectDisplayID
    /// The display's frame in global points, origin top-left of the main display.
    public var frame: CGRect
    /// The display's pixels, top row first.
    public var image: CGImage

    public init(displayID: CGDirectDisplayID, frame: CGRect, image: CGImage) {
        self.displayID = displayID
        self.frame = frame
        self.image = image
    }

    public var pixelSize: CGSize { CGSize(width: image.width, height: image.height) }

    /// Pixels per point, e.g. 2 on a Retina display.
    public var scale: CGFloat { frame.width > 0 ? CGFloat(image.width) / frame.width : 1 }

    /// The pixel rect `selection` (global points) covers on this display; nil when it covers nothing.
    public func pixelRect(for selection: CGRect) -> CGRect? {
        RegionGeometry.pixelRect(for: selection, display: frame, pixelSize: pixelSize)
    }

    /// The pixels under `selection` (global points), cut from the frozen image.
    public func crop(_ selection: CGRect) -> CGImage? {
        // CGImage.cropping retains the entire display. Detach the pixels before the crop
        // can be kept for reopening, including when the original screen was Display P3.
        guard let rect = pixelRect(for: selection), let part = image.cropping(to: rect) else { return nil }
        let space = part.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: part.width, height: part.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.setBlendMode(.copy)
        context.draw(part, in: CGRect(origin: .zero, size: rect.size))
        return context.makeImage()
    }
}

/// Pure geometry for drawing a region on a frozen display. Rects are global points with the
/// origin at the top-left of the main display, unless they say pixels.
public enum RegionGeometry {
    /// Smaller drags, in points, are treated as a stray click and the picker keeps waiting.
    public static let minimumSize: CGFloat = 4

    /// The rectangle a drag from `start` to `end` spans, with both ends held inside `display`,
    /// so a selection never leaves the display where the drag started.
    public static func selection(from start: CGPoint, to end: CGPoint, within display: CGRect) -> CGRect {
        let a = clamp(start, to: display), b = clamp(end, to: display)
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    public static func clamp(_ point: CGPoint, to display: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x, display.minX), display.maxX), y: min(max(point.y, display.minY), display.maxY))
    }

    public static func isLargeEnough(_ selection: CGRect) -> Bool {
        selection.width >= minimumSize && selection.height >= minimumSize
    }

    /// Maps `selection` on `display` to a crop rect in an image of `pixelSize` (origin top-left).
    /// Edges round outwards, so a partly covered pixel at the edge is kept rather than cut;
    /// the W×H label shows this rect's size, so it always matches the image that comes out.
    public static func pixelRect(for selection: CGRect, display: CGRect, pixelSize: CGSize) -> CGRect? {
        let covered = selection.standardized.intersection(display)
        guard !covered.isNull, display.width > 0, display.height > 0 else { return nil }
        let scaleX = pixelSize.width / display.width, scaleY = pixelSize.height / display.height
        let minX = outward((covered.minX - display.minX) * scaleX, .down)
        let maxX = outward((covered.maxX - display.minX) * scaleX, .up)
        let minY = outward((covered.minY - display.minY) * scaleY, .down)
        let maxY = outward((covered.maxY - display.minY) * scaleY, .up)
        let rect = CGRect(x: max(minX, 0), y: max(minY, 0),
                          width: min(maxX, pixelSize.width) - max(minX, 0), height: min(maxY, pixelSize.height) - max(minY, 0))
        return rect.width >= 1 && rect.height >= 1 ? rect : nil
    }

    /// The crop's size in pixels, for the W×H label; zero while the selection covers nothing.
    public static func pixelSize(of selection: CGRect, display: CGRect, pixelSize: CGSize) -> (width: Int, height: Int) {
        guard let rect = pixelRect(for: selection, display: display, pixelSize: pixelSize) else { return (0, 0) }
        return (Int(rect.width), Int(rect.height))
    }

    /// Floor or ceiling, but a value within a hair of a whole pixel (floating-point noise) snaps to it.
    private static func outward(_ value: CGFloat, _ direction: FloatingPointRoundingRule) -> CGFloat {
        let nearest = value.rounded()
        return abs(value - nearest) < 0.001 ? nearest : value.rounded(direction)
    }
}
