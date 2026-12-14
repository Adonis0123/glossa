import CoreGraphics
import Foundation
import GlossaCore
import ScreenCaptureKit

/// Captures a screen region for OCR, and freezes every display for the Image Shortcut.
public struct ScreenCapturer: Sendable {
    public init() {}

    /// Captures `rect`, in global points with the origin at the top-left of the main display.
    /// The image is in display pixels, so it is larger than `rect` on Retina displays.
    public func capture(rect: CGRect) async throws -> CGImage {
        guard Permissions.isGranted(.screenRecording) else { throw CaptureError.permissionDenied(.screenRecording) }
        do {
            try Task.checkCancellation()
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            try Task.checkCancellation()
            // A loading panel or the previous answer can overlap this line. Keep
            // it and the moving cursor out of the captured pixels, without hiding it.
            guard let display = content.displays.first(where: { CGDisplayBounds($0.displayID).contains(rect) }),
                  let crop = Self.localCrop(rect, on: CGDisplayBounds(display.displayID)) else { throw CaptureError.noText }
            let filter = Self.filter(for: display, in: content)
            return try await Self.capture(filter, crop: crop)
        } catch {
            throw Self.captureError(from: error)
        }
    }

    static func localCrop(_ rect: CGRect, on display: CGRect) -> CGRect? {
        guard !rect.isEmpty, display.contains(rect) else { return nil }
        return rect.offsetBy(dx: -display.minX, dy: -display.minY)
    }

    private static func filter(for display: SCDisplay, in content: SCShareableContent) -> SCContentFilter {
        let pid = ProcessInfo.processInfo.processIdentifier
        let ownApp = content.applications.filter { $0.processID == pid }
        return SCContentFilter(display: display, excludingApplications: ownApp, exceptingWindows: [])
    }

    /// Every active display in memory at full resolution, without Glossa's own windows (they stay
    /// where they are on screen). Displays are captured at the same time; if any one fails, so does the whole call.
    public func snapshotDisplays() async throws -> [ScreenSnapshot] {
        guard Permissions.isGranted(.screenRecording) else { throw CaptureError.permissionDenied(.screenRecording) }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let filters = content.displays.map { display in
                (display.displayID, Self.filter(for: display, in: content))
            }
            return try await withThrowingTaskGroup(of: ScreenSnapshot.self) { group in
                for (displayID, filter) in filters {
                    // SCContentFilter is not marked Sendable; each one is built above, never mutated, and used by one task only.
                    nonisolated(unsafe) let filter = filter
                    group.addTask { try await Self.snapshot(displayID, filter: filter) }
                }
                var snapshots: [ScreenSnapshot] = []
                for try await snapshot in group { snapshots.append(snapshot) }
                return snapshots.sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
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

    /// Screen Recording turned off since the check (the user declined) becomes `permissionDenied`; anything else passes through.
    static func captureError(from error: any Error) -> any Error {
        if error is CaptureError { return error }
        let nsError = error as NSError
        if nsError.domain == SCStreamErrorDomain, nsError.code == SCStreamError.Code.userDeclined.rawValue {
            return CaptureError.permissionDenied(.screenRecording)
        }
        return error
    }

    /// Bounds of every active display in global points.
    static func displayBounds() -> [CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map(CGDisplayBounds)
    }
}
