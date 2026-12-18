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

if !usesPreview, !LaunchContext.needsInstallation, let bundleID = bundle.bundleIdentifier {
    let currentPID = getpid()
    let activeOthers = {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { app in
            guard app.processIdentifier != currentPID, !app.isTerminated else { return false }
            if let url = app.bundleURL {
                let readOnly = (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true
                if LaunchContext.InstallationSource(bundle: url, readOnly: readOnly) != nil { return false }
            }
            return true
        }
    }
    var others = activeOthers()
    if LaunchContext.hasConflictingProductionInstance(
        currentPID: currentPID,
        otherPIDs: others.map(\.processIdentifier),
        isPreview: usesPreview,
        needsInstallation: LaunchContext.needsInstallation
    ) {
        for _ in 0..<10 {
            if others.isEmpty { break }
            Thread.sleep(forTimeInterval: 0.05)
            others = activeOthers()
        }
        if let existing = others.first {
            let request = LaunchContext.Request(arguments: Array(CommandLine.arguments.dropFirst()), login: false)
            if request == .silent { exit(0) }
            // WHY: Launch arguments stop at the new process. Send only a window link or a file to this same installation.
            if let url = request.openURL, let target = existing.bundleURL,
               target.standardizedFileURL == bundle.bundleURL.standardizedFileURL {
                let options = NSWorkspace.OpenConfiguration()
                options.allowsRunningApplicationSubstitution = false
                options.addsToRecentItems = false
                let delivered = DispatchSemaphore(value: 0)
                NSWorkspace.shared.open([url], withApplicationAt: target, configuration: options) { app, _ in
                    if app != nil { delivered.signal() }
                }
                if delivered.wait(timeout: .now() + 2) == .success { exit(0) }
            }
            existing.activate()
            exit(0)
        }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    #if DEBUG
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
