import AppKit
import CoreGraphics
import Foundation
import GlossaCore
import ScreenCaptureKit

public struct ScreenCapturer: Sendable {
    public init() {}

    @MainActor public func prewarm() { Self.warmer.refresh() }

    @MainActor private static let warmer = Warmer()
    private static let cache = DisplayFilterCache<[Target]>()

    @MainActor
    private final class Warmer: NSObject {
        private(set) var screens = ScreenCapturer.screens()
        private var lastPins: Set<CGWindowID>?

        override init() {
            super.init()
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(displayChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
            center.addObserver(self, selector: #selector(windowChanged), name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        }

        @objc private func displayChanged(_ note: Notification) {
            screens = ScreenCapturer.screens()
            refresh()
        }

        @objc private func windowChanged(_ note: Notification) {
            guard let panel = note.object as? NSPanel, panel.level == .floating else { return }
            refresh(ifChanged: true)
        }

        func refresh(ifChanged: Bool = false) {
            // WHY: These are only hints. The exact pin IDs supplied by the board must match before a filter can be used.
            let pins = Set((NSApp?.windows ?? []).compactMap { window -> CGWindowID? in
                guard window.isVisible, window.isOnActiveSpace, window.level == .floating,
                      window.parent == nil, window.windowNumber > 0 else { return nil }
                return CGWindowID(window.windowNumber)
            })
            if ifChanged, pins == lastPins { return }
            lastPins = pins
            Task { [screens] in await prime(screens, showing: pins) }
        }
    }

    @concurrent
    private static func prime(_ screens: [Screen], showing pins: Set<CGWindowID>) async {
        guard !screens.isEmpty, Permissions.isGranted(.screenRecording) else { return }
        _ = await cache.lookup(screens, showing: pins, load: load)
        if !pins.isEmpty { _ = await cache.lookup(screens, showing: [], load: load) }
    }

    public func capture(rect: CGRect) async throws -> CGImage {
        guard Permissions.isGranted(.screenRecording) else { throw CaptureError.permissionDenied(.screenRecording) }
        do {
            try Task.checkCancellation()
            return try await Self.withTargets(.init(allowsUnfilteredRect: false), on: Self.warmer.screens) { filters in
                try Task.checkCancellation()
                guard let target = filters.first(where: { $0.screen.frame.contains(rect) }),
                      let crop = Self.localCrop(rect, on: target.screen.frame) else { throw CaptureError.noText }
                return try await Self.capture(target, crop: crop)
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
        let backingScaleFactor: CGFloat

        var pixelWidth: Int { Int((frame.width * backingScaleFactor).rounded()) }
        var pixelHeight: Int { Int((frame.height * backingScaleFactor).rounded()) }

        func configuration(crop: CGRect? = nil, showsPointer: Bool = false) -> SCStreamConfiguration {
            let config = SCStreamConfiguration()
            if let crop { config.sourceRect = crop }
            config.width = crop.map { Int(($0.width * backingScaleFactor).rounded()) } ?? pixelWidth
            config.height = crop.map { Int(($0.height * backingScaleFactor).rounded()) } ?? pixelHeight
            // WHY: The live pointer remains on top of the freeze, so a second one appears only if the user asked for it.
            // WHY: Leaving colorSpaceName unset retains the display profile.
            config.showsCursor = showsPointer
            config.capturesAudio = false
            return config
        }

        func rectangleConfiguration(showsPointer: Bool = false) -> SCScreenshotConfiguration {
            let config = SCScreenshotConfiguration()
            config.showsCursor = showsPointer
            config.width = pixelWidth
            config.height = pixelHeight
            return config
        }
    }

    @MainActor
    private static func screens() -> [Screen] {
        NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  !screen.frame.isEmpty, screen.backingScaleFactor > 0 else { return nil }
            // WHY: Quartz uses a top-left origin. AppKit's backing size matches the overlay even for scaled or rotated displays.
            let frame = CGRect(origin: CGDisplayBounds(id.uint32Value).origin, size: screen.frame.size)
            return Screen(id: id.uint32Value, frame: frame, backingScaleFactor: screen.backingScaleFactor)
        }
    }

    // WHY: SCContentFilter lacks Sendable conformance but is never mutated after creation.
    struct Target: @unchecked Sendable {
        let screen: Screen
        let filter: SCContentFilter?
    }

    @concurrent
    private static func load(_ screens: [Screen], _ visible: Set<CGWindowID>) async throws -> (value: [Target], reusable: Bool) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let pid = ProcessInfo.processInfo.processIdentifier
        let ownApp = content.applications.filter { $0.processID == pid }
        let kept = content.windows.filter { visible.contains($0.windowID) && $0.owningApplication?.processID == pid }
        guard Set(kept.map(\.windowID)) == visible else { throw CaptureError.noText }
        if ownApp.isEmpty {
            guard await canUseDisplayRect(showing: visible) else { throw CaptureError.noText }
        }
        let targets = try screens.map { screen in
            guard let display = content.displays.first(where: { $0.displayID == screen.id }) else { throw CaptureError.noText }
            let filter = SCContentFilter(display: display, excludingApplications: ownApp, exceptingWindows: kept)
            return Target(screen: screen, filter: filter)
        }
        // WHY: A menu-bar app can be absent from the list until its first visible window. Such a filter cannot exclude a later popover.
        return (targets, !ownApp.isEmpty)
    }

    @MainActor
    private static func canUseDisplayRect(showing visible: Set<CGWindowID>) -> Bool {
        guard let app = NSApp else { return false }
        return app.windows.allSatisfy { window in
            !window.isVisible || !window.isOnActiveSpace || (window.windowNumber > 0 && visible.contains(CGWindowID(window.windowNumber)))
        }
    }

    static func withTargets<T>(_ options: SnapshotOptions, on screens: [Screen], cache: DisplayFilterCache<[Target]> = cache,
                               _ body: ([Target]) async throws -> T) async throws -> T {
        guard !screens.isEmpty else { throw CaptureError.noText }
        // WHY: A second snip deliberately captures Glossa's visible tools, even when a filter is already warm.
        if options.allowsUnfilteredRect {
            return try await body(screens.map { Target(screen: $0, filter: nil) })
        }
        return try await withFilters(showing: options.visibleWindows, on: screens, cache: cache, body)
    }

    private static func withFilters<T>(showing visible: Set<CGWindowID>, on screens: [Screen], cache: DisplayFilterCache<[Target]>,
                                       _ body: ([Target]) async throws -> T) async throws -> T {
        var entry = await cache.lookup(screens, showing: visible, load: load)
        if let ready = entry.ready {
            do { return try await body(ready) } catch let error as SCStreamError where error.code != .userDeclined {
                await cache.discard(entry.id, showing: visible)
                try Task.checkCancellation()
                entry = await cache.lookup(screens, showing: visible, load: load)
            }
        }
        let targets = try await entry.task.value
        try Task.checkCancellation()
        return try await body(targets)
    }

    package func snapshotDisplays(_ options: SnapshotOptions = .init(allowsUnfilteredRect: false)) async throws -> [ScreenSnapshot] {
        guard Permissions.isGranted(.screenRecording) else { throw CaptureError.permissionDenied(.screenRecording) }
        do {
            try Task.checkCancellation()
            return try await Self.withTargets(options, on: Self.warmer.screens) { filters in
                try await withThrowingTaskGroup(of: ScreenSnapshot.self) { group in
                    for target in filters {
                        group.addTask {
                            let image = try await Self.capture(target, showsPointer: options.showsPointer)
                            return ScreenSnapshot(displayID: target.screen.id, frame: target.screen.frame, image: image)
                        }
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

    private static func capture(_ target: Target, crop: CGRect? = nil, showsPointer: Bool = false) async throws -> CGImage {
        try Task.checkCancellation()
        let screen = target.screen
        if let filter = target.filter {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: screen.configuration(crop: crop, showsPointer: showsPointer))
        }
        let result = try await SCScreenshotManager.captureScreenshot(rect: screen.frame, configuration: screen.rectangleConfiguration(showsPointer: showsPointer))
        guard let image = result.sdrImage else { throw CaptureError.noText }
        return image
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
