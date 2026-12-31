import CoreGraphics
import Foundation

// WHY: Every display is frozen by one shortcut press and never changes, so any thread may read it.
package struct CaptureFrame: Sendable, Identifiable {
    package let id: UUID
    package let displays: [ScreenSnapshot]

    package init?(id: UUID = UUID(), displays: [ScreenSnapshot]) {
        guard !displays.isEmpty else { return nil }
        self.id = id
        self.displays = displays
    }

    package var desktop: CGRect { displays.reduce(.null) { $0.union($1.frame) } }

    package func display(at point: CGPoint) -> ScreenSnapshot? { displays.first { $0.frame.contains(point) } }

    // WHY: bytesPerRow includes row padding, so width × 4 would undercount what the ring really holds.
    package var byteCount: Int { displays.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height } }
}

package struct SnapshotOptions: Sendable, Equatable {
    // WHY: Captures leave out Glossa's own windows. Pins are content the user placed, so they stay in the picture.
    // A snip also keeps the windows the user reads. Translating an area does not, or Glossa would read its own answer back.
    package var visibleWindows: Set<CGWindowID>
    package var showsPointer: Bool
    // WHY: Only a re-snip inside an active overlay turns this on so Glossa's visible tools stay in the picture.
    package var allowsUnfilteredRect: Bool

    package init(visibleWindows: Set<CGWindowID> = [], showsPointer: Bool = false, allowsUnfilteredRect: Bool = false) {
        self.visibleWindows = visibleWindows
        self.showsPointer = showsPointer
        self.allowsUnfilteredRect = allowsUnfilteredRect
    }
}
