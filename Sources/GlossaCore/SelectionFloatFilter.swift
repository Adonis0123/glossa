import CoreGraphics
import Foundation

public enum SelectionFloatFilter {
    public static let maxLength = 16_384

    public static func translatableText(from raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.utf16.count <= maxLength else {
            return nil
        }
        guard trimmed.unicodeScalars.contains(where: \.properties.isAlphabetic) else {
            return nil
        }
        return trimmed
    }
}

public struct SelectionFloatGesture: Sendable {
    public static let minDragDistance: CGFloat = 10
    public static let maxDragDuration: TimeInterval = 15
    public static let maxDoubleClickDistance: CGFloat = 6

    private var downPoint: CGPoint?
    private var downTime: TimeInterval = 0
    private var dragged = false
    private var lastUpPoint: CGPoint?
    private var lastUpTime: TimeInterval = 0

    public init() {}

    public mutating func reset() {
        downPoint = nil
        dragged = false
        lastUpPoint = nil
        lastUpTime = 0
    }

    public mutating func mouseDown(at point: CGPoint, timestamp: TimeInterval, hasDisqualifyingModifiers: Bool) {
        if hasDisqualifyingModifiers {
            reset()
            return
        }
        downPoint = point
        downTime = timestamp
        dragged = false
    }

    public mutating func mouseDragged(to point: CGPoint, hasDisqualifyingModifiers: Bool) {
        if hasDisqualifyingModifiers {
            reset()
            return
        }
        guard let start = downPoint else { return }
        if hypot(point.x - start.x, point.y - start.y) >= Self.minDragDistance {
            dragged = true
        }
    }

    public mutating func mouseUp(
        at point: CGPoint,
        timestamp: TimeInterval,
        clickCount: Int,
        doubleClickInterval: TimeInterval,
        hasDisqualifyingModifiers: Bool
    ) -> Bool {
        defer {
            downPoint = nil
            dragged = false
        }
        if hasDisqualifyingModifiers {
            reset()
            return false
        }
        guard let start = downPoint else { return false }
        let duration = timestamp - downTime
        let distance = hypot(point.x - start.x, point.y - start.y)
        let isDragSelection = (dragged || distance >= Self.minDragDistance)
            && duration >= 0 && duration <= Self.maxDragDuration

        let clampedDoubleClick = min(1.5, max(0.15, doubleClickInterval))
        let isMultiClick: Bool
        if clickCount >= 2 {
            isMultiClick = true
        } else if let previous = lastUpPoint {
            let interval = timestamp - lastUpTime
            let drift = hypot(point.x - previous.x, point.y - previous.y)
            isMultiClick = interval >= 0 && interval <= clampedDoubleClick && drift <= Self.maxDoubleClickDistance
        } else {
            isMultiClick = false
        }

        if isDragSelection || isMultiClick {
            lastUpPoint = nil
            lastUpTime = 0
            return true
        }

        lastUpPoint = point
        lastUpTime = timestamp
        return false
    }
}
