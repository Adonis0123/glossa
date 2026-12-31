import CoreGraphics
import Foundation

package struct PinnedItem: Sendable, Identifiable {
    package enum Content: Sendable {
        // WHY: Pixels without ink, covering the document's viewport, so annotations stay editable after pinning.
        case image(CGImage)
        case text(String)
        case color(InkColor)
    }

    package struct Placement: Sendable, Equatable {
        // WHY: Global points. A centre survives zoom, rotation and thumbnail mode without drifting.
        package var center: CGPoint
        package var zoom: CGFloat = 1
        package var opacity: Double = 1
        package var quarterTurns = 0
        package var flippedHorizontally = false
        package var flippedVertically = false
        package var isThumbnail = false
        package var passesClicksThrough = false
        package var isLocked = false
        package var isFlushRim = false
        package init(center: CGPoint) { self.center = center }

        package static let zoomRange: ClosedRange<CGFloat> = 0.1...8
        package static let opacityRange = 0.1...1.0

        package mutating func zoom(by factor: CGFloat, around anchor: CGPoint) {
            let next = min(max(zoom * factor, Self.zoomRange.lowerBound), Self.zoomRange.upperBound), ratio = next / zoom
            center = CGPoint(x: anchor.x + (center.x - anchor.x) * ratio, y: anchor.y + (center.y - anchor.y) * ratio)
            zoom = next
        }
    }

    package let id: UUID
    package let content: Content
    package var document: AnnotationDocument
    package var placement: Placement
    package var isHidden = false
    // WHY: The words as read from the bare pixels, masked ones included. Show, select and copy only `selectableText`.
    package var ambientText: TextSelectionMap?

    package var selectableText: TextSelectionMap? {
        ambientText?.hiding(document).oriented(.init(quarterTurns: placement.quarterTurns, flippedHorizontally: placement.flippedHorizontally,
                                                     flippedVertically: placement.flippedVertically))
    }

    package init(id: UUID = UUID(), content: Content, document: AnnotationDocument, placement: Placement, ambientText: TextSelectionMap? = nil) {
        self.ambientText = ambientText
        self.id = id
        self.content = content
        self.document = document
        self.placement = placement
    }
}
