import AppKit

// WHY: Borderless windows are left out of snapshots by default. A window under review opts in.
@MainActor
protocol PreviewCapturable: NSWindow {}

#if DEBUG
import Darwin
import Foundation
import Synchronization

// WHY: Rendering fixture views avoids desktop capture even when WindowServer cannot supply a screenshot.
@MainActor
enum PreviewSnapshots {
    struct Job: Codable, Equatable, Sendable {
        var scene: String
        var output: String
        var dark: Bool?
        var times: [Double]?
        var engine: String?
        var theme: String?
        var language: String?
        var compact: Bool?
        var image: String?
        var realOCR: Bool?
        var realTranslation: Bool?
    }

    struct Configuration: Equatable, Sendable {
        var scene: String?
        var output: String?
        var dark: Bool?
        var times: [Double]
        var engine: String?
        var theme: String?
        var language: String?
        var compact: Bool
        var image: String?
        var realOCR: Bool
        var realTranslation: Bool

        nonisolated static func resolve(
            _ job: Job,
            environment: [String: String] = ProcessInfo.processInfo.environment
        ) -> Configuration {
            let envDark = environment["GLOSSA_DEBUG_DARK"].map { $0 == "1" }
            let resolvedTimes = job.times.map(filterTimes) ?? parseTimes(environment["GLOSSA_PREVIEW_TIMES"])
            return Configuration(
                scene: job.scene,
                output: job.output,
                dark: job.dark ?? envDark,
                times: resolvedTimes.isEmpty ? [1.1] : resolvedTimes,
                engine: job.engine ?? environment["GLOSSA_DEBUG_ENGINE"],
                theme: job.theme ?? environment["GLOSSA_DEBUG_THEME"],
                language: job.language ?? environment["GLOSSA_DEBUG_LANGUAGE"],
                compact: job.compact ?? (environment["GLOSSA_DEBUG_COMPACT"] == "1"),
                image: job.image ?? environment["GLOSSA_DEBUG_IMAGE"],
                realOCR: job.realOCR ?? (environment["GLOSSA_DEBUG_REAL_OCR"] == "1"),
                realTranslation: job.realTranslation ?? (environment["GLOSSA_DEBUG_REAL_TRANSLATION"] == "1")
            )
        }
    }

    nonisolated private static let activeOverride = Mutex<Configuration?>(nil)

    nonisolated static func setActiveConfiguration(_ configuration: Configuration?) {
        activeOverride.withLock { $0 = configuration }
    }

    nonisolated static var activeConfiguration: Configuration? {
        activeOverride.withLock { $0 }
    }

    nonisolated static var isPreviewProcess: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["GLOSSA_STUBS"] == "1" || Bundle.main.bundleIdentifier == LaunchContext.previewID
    }

    static var isLivePreview: Bool {
        isPreviewProcess && !isRendering
    }

    nonisolated static func shouldShowMenuBarIcon(isPreview: Bool) -> Bool {
        !isPreview
    }

    nonisolated static func shouldTerminateAfterWindowDismiss(
        isLivePreview: Bool,
        isRendering: Bool,
        hasVisiblePreviewWindow: Bool,
        needsInstallation: Bool
    ) -> Bool {
        if isRendering { return false }
        if isLivePreview { return !hasVisiblePreviewWindow }
        return needsInstallation
    }

    nonisolated static var isBatchMode: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["GLOSSA_STUBS"] == "1" && env["GLOSSA_PREVIEW_BATCH"]?.isEmpty == false
    }

    nonisolated static var isAutomated: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["GLOSSA_STUBS"] == "1"
            && (env["GLOSSA_DEBUG_SCENE"] != nil || env["GLOSSA_PREVIEW_BATCH"]?.isEmpty == false)
    }

    nonisolated static var activeScene: String? {
        if let active = activeOverride.withLock({ $0 }) { return active.scene }
        return ProcessInfo.processInfo.environment["GLOSSA_DEBUG_SCENE"]
    }

    nonisolated static var activeDark: Bool? {
        if let active = activeOverride.withLock({ $0 }) { return active.dark }
        return ProcessInfo.processInfo.environment["GLOSSA_DEBUG_DARK"].map { $0 == "1" }
    }

    nonisolated static var activeEngine: String? {
        if let active = activeOverride.withLock({ $0 }) { return active.engine }
        return ProcessInfo.processInfo.environment["GLOSSA_DEBUG_ENGINE"]
    }

    nonisolated static var activeTheme: String? {
        if let active = activeOverride.withLock({ $0 }) { return active.theme }
        return ProcessInfo.processInfo.environment["GLOSSA_DEBUG_THEME"]
    }

    nonisolated static var activeLanguage: String? {
        if let active = activeOverride.withLock({ $0 }) { return active.language }
        return ProcessInfo.processInfo.environment["GLOSSA_DEBUG_LANGUAGE"]
    }

    nonisolated static var activeCompact: Bool {
        if let active = activeOverride.withLock({ $0 }) { return active.compact }
        return ProcessInfo.processInfo.environment["GLOSSA_DEBUG_COMPACT"] == "1"
    }

    nonisolated static var activeImage: String? {
        if let active = activeOverride.withLock({ $0 }) { return active.image }
        return ProcessInfo.processInfo.environment["GLOSSA_DEBUG_IMAGE"]
    }

    nonisolated static var activeRealOCR: Bool {
        if let active = activeOverride.withLock({ $0 }) { return active.realOCR }
        return ProcessInfo.processInfo.environment["GLOSSA_DEBUG_REAL_OCR"] == "1"
    }

    nonisolated static var activeRealTranslation: Bool {
        if let active = activeOverride.withLock({ $0 }) { return active.realTranslation }
        return ProcessInfo.processInfo.environment["GLOSSA_DEBUG_REAL_TRANSLATION"] == "1"
    }

    nonisolated static var hasOutput: Bool {
        if let active = activeOverride.withLock({ $0 }) { return active.output?.isEmpty == false }
        let env = ProcessInfo.processInfo.environment
        return env["GLOSSA_PREVIEW_OUTPUT"]?.isEmpty == false || env["GLOSSA_PREVIEW_BATCH"]?.isEmpty == false
    }

    static var isRendering: Bool {
        let env = ProcessInfo.processInfo.environment
        guard env["GLOSSA_STUBS"] == "1" else { return false }
        if isBatchMode { return true }
        return env["GLOSSA_DEBUG_SCENE"] != nil && env["GLOSSA_PREVIEW_OUTPUT"]?.isEmpty == false
    }

    nonisolated static func filterTimes(_ values: [Double]) -> [Double] {
        Array(values.filter { $0 >= 0 && $0 <= 90 }.prefix(40))
    }

    nonisolated static func parseTimes(_ raw: String?) -> [Double] {
        filterTimes((raw ?? "1.1").split(separator: ",").compactMap { Double($0) })
    }

    nonisolated static func loadBatch(from path: String) throws -> [Job] {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        return try JSONDecoder().decode([Job].self, from: data)
    }

    static func printLaunchBanner() {
        print("Preview launch \(Bundle.main.bundleIdentifier ?? "unknown") pid=\(getpid()) ppid=\(getppid())")
        fflush(stdout)
    }

    // WHY: Keep automated reviews from activating this app or intercepting the user's clicks.
    static func stage(_ window: NSWindow?) -> Bool {
        guard let window, isRendering else { return false }
        window.colorSpace = .sRGB
        if let appearance = NSApp.appearance { window.appearance = appearance }
        window.ignoresMouseEvents = true
        window.level = .normal
        window.alphaValue = 0
        window.orderBack(nil)
        return true
    }

    static func captureFrames(
        output path: String,
        times: [Double],
        label: String? = nil,
        ready: @escaping @MainActor () -> Bool = { true }
    ) async {
        let started = ContinuousClock.now
        let prefix = label.map { "\($0) " } ?? ""
        for (frame, delay) in times.enumerated() {
            try? await Task.sleep(until: started.advanced(by: .seconds(delay)), clock: .continuous)
            // WHY: Cold-start OCR can outlast a fixed delay. Waiting in a timeline would drop intermediate frames.
            if times.count == 1, !ready() {
                for _ in 0..<160 {
                    try? await Task.sleep(for: .milliseconds(50))
                    if ready() { break }
                }
                guard ready() else {
                    print("Preview \(prefix)timed out after 8 seconds. Check OCR and your installed language packs.")
                    fflush(stdout)
                    break
                }
                try? await Task.sleep(for: .milliseconds(80))
            }
            let windows = NSApp.windows.filter {
                $0.isVisible && (
                    $0 is SelectionFloatWindow || $0 is any PreviewCapturable
                    || ($0.frame.height > 60 && ($0 is FloatingPanel || $0.styleMask.contains(.titled)))
                )
            }
            for (index, window) in windows.enumerated() {
                if let appearance = NSApp.appearance, window.appearance != appearance {
                    window.appearance = appearance
                }
                guard let content = window.contentView else { continue }
                let view = window.styleMask.contains(.titled) ? (content.superview ?? content) : content
                window.layoutIfNeeded()
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
                guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: rep)
                // WHY: Floating HUDTooltipPanel is a separate child NSPanel; composite it onto the host snapshot at its real screen offset.
                let tooltipPanels = (window.childWindows ?? []).compactMap { $0 as? HUDTooltipPanel }
                if !tooltipPanels.isEmpty, let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = ctx
                    for tooltipPanel in tooltipPanels {
                        if let appearance = NSApp.appearance, tooltipPanel.appearance != appearance {
                            tooltipPanel.appearance = appearance
                        }
                        guard let tipView = tooltipPanel.contentView else { continue }
                        tooltipPanel.layoutIfNeeded()
                        tipView.layoutSubtreeIfNeeded()
                        tipView.displayIfNeeded()
                        guard let tipRep = tipView.bitmapImageRepForCachingDisplay(in: tipView.bounds) else { continue }
                        tipView.cacheDisplay(in: tipView.bounds, to: tipRep)
                        let inWindow = window.convertFromScreen(tooltipPanel.frame)
                        let localRect = view.convert(inWindow, from: nil)
                        let drawY = view.isFlipped ? (view.bounds.height - localRect.maxY) : localRect.minY
                        let dest = CGRect(x: localRect.minX, y: drawY, width: localRect.width, height: localRect.height)
                        tipRep.draw(in: dest, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: false, hints: nil)
                    }
                    NSGraphicsContext.restoreGraphicsState()
                }
                let url = URL(fileURLWithPath: path + "-\(frame)-\(index).png")
                do {
                    let srgbRep = rep.converting(to: .sRGB, renderingIntent: .default) ?? rep
                    try srgbRep.representation(using: .png, properties: [:])?.write(to: url, options: .atomic)
                    print("Preview \(prefix)\(frame) \(index) \(window.frame) at \(started.duration(to: .now))")
                } catch {
                    print("Couldn't save preview \(prefix)\(frame)")
                }
                fflush(stdout)
            }
        }
    }

    private static var leaseTask: Task<Void, Never>?

    static func watchLeaseIfRequested() {
        guard leaseTask == nil else { return }
        let env = ProcessInfo.processInfo.environment
        guard env["GLOSSA_STUBS"] == "1", let lease = env["GLOSSA_PREVIEW_LEASE"], !lease.isEmpty else { return }
        // WHY: A one-second lease check lets the preview exit if the watcher dies without sending a signal.
        leaseTask = Task {
            while let info = try? FileManager.default.attributesOfItem(atPath: lease),
                  let stamp = info[.modificationDate] as? Date, stamp.timeIntervalSinceNow > -15 {
                try? await Task.sleep(for: .seconds(1))
            }
            NSApp.terminate(nil)
        }
    }

    nonisolated static func markClosedByUserIfLeased(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        guard environment["GLOSSA_STUBS"] == "1",
              let lease = environment["GLOSSA_PREVIEW_LEASE"],
              !lease.isEmpty,
              FileManager.default.fileExists(atPath: lease) else { return }
        // WHY: Only signal user-close while our lease is still active; a watcher rebuild removes the lease first.
        try? "closed\n".write(toFile: lease + ".closed", atomically: true, encoding: .utf8)
    }

    static func scheduleIfRequested(ready: @escaping @MainActor () -> Bool = { true }) {
        watchLeaseIfRequested()
        let env = ProcessInfo.processInfo.environment
        guard env["GLOSSA_STUBS"] == "1", !isBatchMode, env["GLOSSA_DEBUG_SCENE"] != nil,
              let path = env["GLOSSA_PREVIEW_OUTPUT"], !path.isEmpty else { return }
        printLaunchBanner()
        let times = parseTimes(env["GLOSSA_PREVIEW_TIMES"])
        Task {
            await captureFrames(output: path, times: times, ready: ready)
            NSApp.terminate(nil)
        }
    }
}
#endif
