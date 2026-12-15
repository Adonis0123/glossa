import AppKit
import Darwin
import Foundation
import GlossaCapture
import GlossaCore

let bundle = Bundle.main
#if DEBUG
let usesPreview = ProcessInfo.processInfo.environment["GLOSSA_STUBS"] == "1"
#else
let usesPreview = false
#endif
guard LaunchContext.allows(
    bundle: bundle.bundleURL, identifier: bundle.bundleIdentifier,
    executable: bundle.executableURL, parent: getppid(), preview: usesPreview
) else {
    FileHandle.standardError.write(Data("Launch the app bundle with open or use scripts/preview.sh.\n".utf8))
    exit(64)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    #if DEBUG
    // GLOSSA_STUBS=1 runs the UI against fakes, for screenshots and UI work without permissions.
    let delegate: any NSApplicationDelegate
    if usesPreview {
        if PreviewSnapshots.isBatchMode {
            delegate = PreviewBatchRunner()
        } else {
            let automatic = ProcessInfo.processInfo.environment["GLOSSA_DEBUG_SCENE"] != nil
            delegate = AppDelegate.makePreview(automatic: automatic)
        }
    } else {
        delegate = AppDelegate(environment: .live())
    }
    #else
    let delegate = AppDelegate(environment: .live())
    #endif
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
