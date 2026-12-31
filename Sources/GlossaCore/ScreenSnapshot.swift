import CoreGraphics

// WHY: The crop must use the same pixels the user saw while dragging.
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

    // WHY: The far edges belong to the last row and column, because the pointer can rest there.
    public func pixel(at point: CGPoint) -> (x: Int, y: Int) {
        RegionGeometry.pixel(at: point, display: frame, pixelSize: pixelSize)
    }

    /// The pixels under `selection` (global points), cut from the frozen image.
    public func crop(_ selection: CGRect) -> CGImage? {
        // WHY: A CGImage crop retains the whole display. Copy its pixels before keeping it for reopen.
        guard let rect = pixelRect(for: selection), let part = image.cropping(to: rect) else { return nil }
        guard let context = CGContext.bitmap(width: part.width, height: part.height, space: part.colorSpace) else { return nil }
        context.setBlendMode(.copy)
        context.draw(part, in: CGRect(origin: .zero, size: rect.size))
        return context.makeImage()
    }
}

/// Global points start at the top left of the main display.
public enum RegionGeometry {
    /// Smaller drags, in points, are treated as a stray click and the picker keeps waiting.
    public static let minimumSize: CGFloat = 4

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

    /// Round outward to include partial pixels. The size label and crop share this rectangle.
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

    // WHY: The pointer can rest exactly on the far edge of a display, one past its last pixel.
    public static func pixel(at point: CGPoint, display: CGRect, pixelSize: CGSize) -> (x: Int, y: Int) {
        func index(_ value: CGFloat, _ length: CGFloat, _ pixels: CGFloat) -> Int {
            let place = value * pixels / length
            return place.isFinite ? Int(min(max(place.rounded(.down), 0), max(pixels - 1, 0))) : 0
        }
        return (index(point.x - display.minX, display.width, pixelSize.width), index(point.y - display.minY, display.height, pixelSize.height))
    }

    public static func pixelSize(of selection: CGRect, display: CGRect, pixelSize: CGSize) -> (width: Int, height: Int) {
        guard let rect = pixelRect(for: selection, display: display, pixelSize: pixelSize) else { return (0, 0) }
        return (Int(rect.width), Int(rect.height))
    }

    // WHY: Floating-point noise near an integer must not add a pixel to the crop.
    private static func outward(_ value: CGFloat, _ direction: FloatingPointRoundingRule) -> CGFloat {
        let nearest = value.rounded()
        return abs(value - nearest) < 0.001 ? nearest : value.rounded(direction)
    }
}
