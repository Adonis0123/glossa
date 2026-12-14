#if DEBUG
import AppKit

/// Renders only Glossa's own fixture views. This also works on build hosts where
/// WindowServer cannot provide a window screenshot. No desktop pixels are read.
@MainActor
enum PreviewSnapshots {
    static var isRendering: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["GLOSSA_STUBS"] == "1" && env["GLOSSA_DEBUG_SCENE"] != nil
            && env["GLOSSA_PREVIEW_OUTPUT"]?.isEmpty == false
    }

    /// Keep automated reviews from activating this app or intercepting the user's clicks.
    static func stage(_ window: NSWindow?) -> Bool {
        guard let window, isRendering else { return false }
        window.ignoresMouseEvents = true
        window.level = .normal
        window.alphaValue = 0
        window.orderBack(nil)
        return true
    }

    static func scheduleIfRequested(ready: @escaping @MainActor () -> Bool = { true }) {
        let env = ProcessInfo.processInfo.environment
        if env["GLOSSA_STUBS"] == "1", let lease = env["GLOSSA_PREVIEW_LEASE"] {
            // The watcher only touches its own lease. Quit without a signal on rebuild,
            // Ctrl-C or a dead watcher. One stat per second while a live preview is open.
            Task {
                while let info = try? FileManager.default.attributesOfItem(atPath: lease),
                      let stamp = info[.modificationDate] as? Date, stamp.timeIntervalSinceNow > -15 {
                    try? await Task.sleep(for: .seconds(1))
                }
                NSApp.terminate(nil)
            }
        }
        guard env["GLOSSA_STUBS"] == "1", env["GLOSSA_DEBUG_SCENE"] != nil,
              let path = env["GLOSSA_PREVIEW_OUTPUT"], !path.isEmpty else { return }
        print("Preview launch \(Bundle.main.bundleIdentifier ?? "unknown") pid=\(getpid()) ppid=\(getppid())")
        let times = (env["GLOSSA_PREVIEW_TIMES"] ?? "1.1").split(separator: ",")
            .compactMap { Double($0) }.filter { $0 >= 0 && $0 <= 90 }.prefix(40)
        let started = ContinuousClock.now
        Task {
            for (frame, delay) in times.enumerated() {
                try? await Task.sleep(until: started.advanced(by: .seconds(delay)), clock: .continuous)
                // Cold-start OCR and translation can outlast a fixed delay. Only
                // single-frame reviews wait for readiness. Timelines preserve every frame.
                if times.count == 1, !ready() {
                    for _ in 0..<160 {
                        try? await Task.sleep(for: .milliseconds(50))
                        if ready() { break }
                    }
                    guard ready() else {
                        print("Preview was not ready within eight seconds. Check OCR or installed language packs.")
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(80))
                }
                let windows = NSApp.windows.filter { $0.isVisible && $0.frame.height > 60 && ($0 is FloatingPanel || $0.styleMask.contains(.titled)) }
                for (index, window) in windows.enumerated() {
                    guard let content = window.contentView else { continue }
                    let view = window.styleMask.contains(.titled) ? (content.superview ?? content) : content
                    view.layoutSubtreeIfNeeded()
                    view.displayIfNeeded()
                    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                    view.cacheDisplay(in: view.bounds, to: rep)
                    let url = URL(fileURLWithPath: path + "-\(frame)-\(index).png")
                    do {
                        try rep.representation(using: .png, properties: [:])?.write(to: url, options: .atomic)
                        print("Preview \(frame) \(index) \(window.frame) at \(started.duration(to: .now))")
                    } catch { print("Unable to save preview \(frame)") }
                }
            }
            NSApp.terminate(nil)
        }
    }
}
#endif
