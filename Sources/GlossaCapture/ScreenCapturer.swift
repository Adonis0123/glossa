import CoreGraphics
import Foundation
import GlossaCore
import ScreenCaptureKit
import Synchronization

public struct ScreenCapturer: Sendable {
    public init() {}

    /// Captures `rect`, in global points with the origin at the top-left of the main display.
    /// The image is in display pixels, so it is larger than `rect` on Retina displays.
    public func capture(rect: CGRect) async throws -> CGImage {
        guard Permissions.isGranted(.screenRecording) else { throw CaptureError.permissionDenied(.screenRecording) }
        do {
            try Task.checkCancellation()
            return try await Self.withFilters { filters in
                try Task.checkCancellation()
                // WHY: The cursor or a previous answer can obscure the text under the pointer.
                guard let target = filters.first(where: { $0.screen.frame.contains(rect) }),
                      let crop = Self.localCrop(rect, on: target.screen.frame) else { throw CaptureError.noText }
                return try await Self.capture(target.filter, crop: crop)
            }
        } catch {
            throw Self.captureError(from: error)
        }
    }

    static func localCrop(_ rect: CGRect, on display: CGRect) -> CGRect? {
        guard !rect.isEmpty, display.contains(rect) else { return nil }
        return rect.offsetBy(dx: -display.minX, dy: -display.minY)
    }

    struct Screen: Equatable, Sendable {
        let id: CGDirectDisplayID
        let frame: CGRect
        let pixelWidth: Int

        init(_ id: CGDirectDisplayID) {
            self.id = id
            frame = CGDisplayBounds(id)
            pixelWidth = CGDisplayCopyDisplayMode(id)?.pixelWidth ?? 0
        }
    }

    // WHY: SCContentFilter lacks Sendable conformance but is never mutated after creation.
    private struct Target: @unchecked Sendable {
        let screen: Screen
        let filter: SCContentFilter
    }

    private static let cached = Mutex<[Target]>([])

    // WHY: Listing every window costs a third of a small capture. Reuse filters until the displays change or a capture fails.
    private static func withFilters<T>(_ body: ([Target]) async throws -> T) async throws -> T {
        let current = Set(displayIDs())
        let known = cached.withLock { $0 }
        if !known.isEmpty, Set(known.map(\.screen.id)) == current, known.allSatisfy({ $0.screen == Screen($0.screen.id) }) {
            do { return try await body(known) } catch let error as SCStreamError where error.code != .userDeclined {
                cached.withLock { $0 = [] }
            }
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let targets = content.displays.map { Target(screen: Screen($0.displayID), filter: filter(for: $0, in: content)) }
        // WHY: Without a visible window Glossa is missing from the list, and a reused filter would later capture its popover.
        let excludesGlossa = content.applications.contains { $0.processID == ProcessInfo.processInfo.processIdentifier }
        cached.withLock { $0 = excludesGlossa ? targets : [] }
        return try await body(targets)
    }

    private static func filter(for display: SCDisplay, in content: SCShareableContent) -> SCContentFilter {
        let pid = ProcessInfo.processInfo.processIdentifier
        let ownApp = content.applications.filter { $0.processID == pid }
        return SCContentFilter(display: display, excludingApplications: ownApp, exceptingWindows: [])
    }

    /// Exclude Glossa windows. A failure on any display fails the whole snapshot.
    public func snapshotDisplays() async throws -> [ScreenSnapshot] {
        guard Permissions.isGranted(.screenRecording) else { throw CaptureError.permissionDenied(.screenRecording) }
        do {
            return try await Self.withFilters { filters in
                try await withThrowingTaskGroup(of: ScreenSnapshot.self) { group in
                    for target in filters {
                        group.addTask { try await Self.snapshot(target.screen.id, filter: target.filter) }
                    }
                    var snapshots: [ScreenSnapshot] = []
                    for try await snapshot in group { snapshots.append(snapshot) }
                    return snapshots.sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
                }
            }
        } catch {
            throw Self.captureError(from: error)
        }
    }

    private static func snapshot(_ displayID: CGDirectDisplayID, filter: SCContentFilter) async throws -> ScreenSnapshot {
        let image = try await capture(filter)
        return ScreenSnapshot(displayID: displayID, frame: CGDisplayBounds(displayID), image: image)
    }

    private static func capture(_ filter: SCContentFilter, crop: CGRect? = nil) async throws -> CGImage {
        let configuration = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        let size = crop?.size ?? filter.contentRect.size
        if let crop { configuration.sourceRect = crop }
        configuration.width = Int((size.width * scale).rounded())
        configuration.height = Int((size.height * scale).rounded())
        configuration.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    // WHY: Screen Recording permission can change after the initial check.
    static func captureError(from error: any Error) -> any Error {
        if error is CaptureError { return error }
        let nsError = error as NSError
        if nsError.domain == SCStreamErrorDomain, nsError.code == SCStreamError.Code.userDeclined.rawValue {
            return CaptureError.permissionDenied(.screenRecording)
        }
        return error
    }

    static func displayBounds() -> [CGRect] { displayIDs().map(CGDisplayBounds) }

    private static func displayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }
}
