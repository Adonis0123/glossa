import CoreGraphics
import Foundation

package struct DetectedRegion: Sendable, Equatable {
    package enum Kind: Sendable, Equatable { case display, window, element }
    package var kind: Kind
    package var frame: CGRect
    package var windowID: CGWindowID?
    package var ownerPID: pid_t?

    package init(kind: Kind, frame: CGRect, windowID: CGWindowID? = nil, ownerPID: pid_t? = nil) {
        self.kind = kind
        self.frame = frame
        self.windowID = windowID
        self.ownerPID = ownerPID
    }
}

// WHY: Windows are known when the screen freezes. Elements arrive later and only ever refine the answer.
package struct RegionIndex: Sendable, Equatable {
    // WHY: Front to back, so the first hit is the window the user sees.
    package let windows: [DetectedRegion]
    package let displays: [DetectedRegion]
    package private(set) var elements: [CGWindowID: [DetectedRegion]] = [:]

    package init(windows: [DetectedRegion] = [], displays: [DetectedRegion] = []) {
        self.windows = windows
        self.displays = displays
    }

    package mutating func add(_ found: [DetectedRegion], in window: CGWindowID) {
        for region in found where elements[window]?.contains(region) != true { elements[window, default: []].append(region) }
    }

    // WHY: Smallest first, because the wheel walks outward from what is under the pointer.
    package func candidates(at point: CGPoint) -> [DetectedRegion] {
        let window = windows.first { $0.frame.contains(point) }
        let inner = (window?.windowID).flatMap { elements[$0] } ?? []
        return inner.filter { $0.frame.contains(point) }.sorted { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
            + [window, displays.first { $0.frame.contains(point) }].compactMap { $0 }
    }
}
