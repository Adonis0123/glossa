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
    // WHY: Menus and floating panels nobody can snap to. They still hide what lies below them.
    package let overlays: [CGRect]
    package private(set) var elements: [CGWindowID: [DetectedRegion]] = [:]

    package init(windows: [DetectedRegion] = [], displays: [DetectedRegion] = [], overlays: [CGRect] = []) {
        self.windows = windows
        self.displays = displays
        self.overlays = overlays
    }

    package mutating func add(_ found: [DetectedRegion], in window: CGWindowID) {
        guard !found.isEmpty else { return }
        var stored = elements[window] ?? []
        for region in found {
            // WHY: Evict stale cross-hover boxes that partially overlap or nearly duplicate fresh AX controls while keeping disjoint siblings and true ancestors.
            stored.removeAll { existing in
                guard existing != region else { return true }
                if Self.isNearDuplicate(existing.frame, region.frame) { return true }
                let overlap = existing.frame.intersection(region.frame)
                guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { return false }
                return !existing.frame.contains(region.frame) && !region.frame.contains(existing.frame)
            }
            stored.append(region)
        }
        elements[window] = stored
    }

    // WHY: An app names its control in full, so the name is safe only if the picture shows all of the control: nothing in front of it,
    // and no part of it past a display or in the gap between two displays.
    package func showsAll(of frame: CGRect, in window: CGWindowID, on displays: [CGRect]) -> Bool {
        guard let place = windows.firstIndex(where: { $0.windowID == window }) else { return false }
        let shown = displays.map { $0.intersection(frame) }.filter { !$0.isNull }.reduce(0) { $0 + $1.width * $1.height }
        return shown >= frame.width * frame.height - 0.5
            && !(windows[..<place].map(\.frame) + overlays).contains { $0.intersects(frame) }
    }

    // WHY: Smallest first, because the wheel walks outward from what is under the pointer.
    package func candidates(at point: CGPoint) -> [DetectedRegion] {
        let window = windows.first { $0.frame.contains(point) }
        let inner = (window?.windowID).flatMap { elements[$0] } ?? []
        let sorted = inner
            .filter { $0.frame.contains(point) }
            .sorted { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        var distinct: [DetectedRegion] = []
        for region in sorted {
            if let last = distinct.last, Self.isNearDuplicate(last.frame, region.frame) { continue }
            distinct.append(region)
        }
        return distinct + [window, displays.first { $0.frame.contains(point) }].compactMap { $0 }
    }

    private static func isNearDuplicate(_ a: CGRect, _ b: CGRect) -> Bool {
        let edgeDelta = max(
            abs(a.minX - b.minX),
            abs(a.maxX - b.maxX),
            abs(a.minY - b.minY),
            abs(a.maxY - b.maxY)
        )
        if edgeDelta <= 4 { return true }
        let inter = a.intersection(b)
        guard !inter.isNull, inter.width > 0, inter.height > 0 else { return false }
        let interArea = inter.width * inter.height
        let unionArea = a.width * a.height + b.width * b.height - interArea
        return unionArea > 0 && interArea / unionArea > 0.92
    }
}
