import CoreGraphics
import Foundation

// WHY: The picker label and the final crop must agree even across displays with different scales.
package struct ScreenCrop: Sendable {
    private let screens: [ScreenSnapshot]
    private let bounds: CGRect
    package let size: CGSize
    // WHY: Whole pixels can reach past the drawn rectangle. Ink placed on the drawn one would sit a fraction off.
    package let frame: CGRect
    package var singleScreen: ScreenSnapshot? { screens.count == 1 ? screens.first : nil }

    package init?(_ rect: CGRect, on snapshots: [ScreenSnapshot]) {
        let screens = snapshots.filter { !$0.frame.intersection(rect).isEmpty }
        guard let first = screens.first else { return nil }
        self.screens = screens
        bounds = screens.reduce(CGRect.null) { $0.union(rect.intersection($1.frame)) }
        if screens.count == 1 {
            guard let pixels = first.pixelRect(for: bounds) else { return nil }
            size = pixels.size
            frame = Self.points(for: pixels, on: first)
        } else {
            let scales = screens.map(\.scale)
            guard scales.allSatisfy({ $0.isFinite && $0 > 0 }), let scale = scales.max() else { return nil }
            size = CGSize(width: ceil(bounds.width * scale), height: ceil(bounds.height * scale))
            // WHY: The overlay converts the size to whole pixels before image() can reject an oversized allocation.
            guard Int(exactly: size.width) != nil, Int(exactly: size.height) != nil else { return nil }
            frame = bounds
        }
    }

    private static func points(for pixels: CGRect, on screen: ScreenSnapshot) -> CGRect {
        let x = screen.frame.width / screen.pixelSize.width, y = screen.frame.height / screen.pixelSize.height
        return CGRect(x: screen.frame.minX + pixels.minX * x, y: screen.frame.minY + pixels.minY * y,
                      width: pixels.width * x, height: pixels.height * y)
    }

    @concurrent
    package func image() async -> CGImage? {
        if let singleScreen { return singleScreen.crop(bounds) }
        // WHY: Empty space in a sparse desktop must not trigger an unbounded bitmap allocation.
        guard size.width * size.height <= 64 * 1024 * 1024,
              let context = CGContext.bitmap(width: Int(size.width), height: Int(size.height), space: colorSpace) else { return nil }
        context.clear(CGRect(origin: .zero, size: size))
        func x(_ value: CGFloat) -> CGFloat { ((value - bounds.minX) * size.width / bounds.width).rounded() }
        func y(_ value: CGFloat) -> CGFloat { ((bounds.maxY - value) * size.height / bounds.height).rounded() }
        func destination(_ rect: CGRect) -> CGRect {
            CGRect(x: x(rect.minX), y: y(rect.maxY), width: x(rect.maxX) - x(rect.minX), height: y(rect.minY) - y(rect.maxY))
        }
        for screen in screens {
            let area = screen.frame.intersection(bounds)
            guard !Task.isCancelled, let pixels = screen.pixelRect(for: area),
                  let tile = screen.image.cropping(to: pixels) else { return nil }
            // WHY: A half-point edge on a 1x screen includes an extra half pixel. Clip it instead of compressing the tile.
            context.saveGState()
            context.clip(to: destination(area))
            let target = destination(Self.points(for: pixels, on: screen))
            // WHY: Masks are painted later. Blending neighbouring native pixels would carry a secret past its mask.
            context.interpolationQuality = target.size == pixels.size ? .high : .none
            context.draw(tile, in: target)
            context.restoreGState()
        }
        return context.makeImage()
    }

    // WHY: One bitmap has one space. Display P3 holds the colours of both an sRGB and a wide-gamut display.
    private var colorSpace: CGColorSpace? {
        let spaces = screens.map(\.image.colorSpace)
        guard let first = spaces.first, spaces.allSatisfy({ $0 == first }) else { return CGColorSpace(name: CGColorSpace.displayP3) }
        return first
    }
}

extension CGContext {
    // WHY: Device RGB has no defined colours. Pixels keep the space they were captured in, or sRGB when a bitmap cannot use it.
    package static func bitmap(width: Int, height: Int, space: CGColorSpace?) -> CGContext? {
        let usable = space.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
        for space in [usable, CGColorSpace(name: CGColorSpace.sRGB)].compactMap({ $0 }) {
            if let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) { return context }
        }
        return nil
    }
}
