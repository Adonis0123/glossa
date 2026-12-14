import Foundation

/// Check before creating NSApplication. A GUI launched as a CLI child can share
/// the terminal's process coalition, even when its windows are invisible.
enum LaunchContext {
    static let previewID = "io.github.adonis0123.glossa.preview"

    /// Permissions and self-updates belong to the installed copy, never to a mounted disk image.
    static let needsInstallation: Bool = {
        #if DEBUG
        if Bundle.main.bundleIdentifier == previewID {
            return ProcessInfo.processInfo.environment["GLOSSA_DEBUG_SCENE"] == "onboardingDisk"
        }
        #endif
        let url = Bundle.main.bundleURL
        return url.pathComponents.contains("AppTranslocation")
            || (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true
    }()

    static func allows(
        bundle: URL, identifier: String?, executable: URL?, parent: Int32, preview: Bool
    ) -> Bool {
        guard parent == 1, let identifier, !identifier.isEmpty, bundle.pathExtension == "app",
              let executable,
              executable.deletingLastPathComponent().standardizedFileURL.path
                == bundle.appendingPathComponent("Contents/MacOS").standardizedFileURL.path
        else { return false }

        return (identifier == previewID) == preview
    }
}
