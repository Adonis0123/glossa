import CoreGraphics

/// Where the Result Popover goes: below and to the right of the pointer, flipped above
/// when there is no room below, and always kept inside the screen's visible frame.
/// All rects use AppKit screen coordinates (origin bottom-left of the main display).
enum PopoverPlacement {
    static let gap: CGFloat = 14

    static func origin(for size: CGSize, pointer: CGPoint, visibleFrame screen: CGRect) -> CGPoint {
        var x = pointer.x - 24
        var y = pointer.y - gap - size.height
        if y < screen.minY {
            y = pointer.y + gap
        }
        x = min(max(x, screen.minX + 8), screen.maxX - size.width - 8)
        y = min(max(y, screen.minY + 8), screen.maxY - size.height - 8)
        return CGPoint(x: x, y: y)
    }

    /// Converts a global point with a top-left origin (as GlossaCore uses) to AppKit coordinates.
    static func appKitPoint(fromTopLeft point: CGPoint, mainScreenHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: mainScreenHeight - point.y)
    }

    static func topLeftPoint(fromAppKit point: CGPoint, mainScreenHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: mainScreenHeight - point.y)
    }

    static func topLeftRect(fromAppKit rect: CGRect, mainScreenHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: mainScreenHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}
