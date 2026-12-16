import Foundation

// WHY: A GUI started as a CLI child can share the terminal’s process coalition even with no visible windows.
enum LaunchContext {
    static let previewID = "io.github.adonis0123.glossa.preview"

    enum InstallationSource {
        case readOnly, translocated

        init?(bundle: URL, readOnly: Bool) {
            // WHY: A translocated app also lives on a read-only volume. Never reveal its temporary path.
            if bundle.pathComponents.contains("AppTranslocation") {
                self = .translocated
            } else if readOnly {
                self = .readOnly
            } else {
                return nil
            }
        }
    }

    // WHY: Permissions and self-updates belong to the installed copy, never to a mounted disk image.
    static var needsInstallation: Bool { installationSource != nil }

    private static let bundleInstallationSource: InstallationSource? = {
        let url = Bundle.main.bundleURL
        let readOnly = (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true
        return InstallationSource(bundle: url, readOnly: readOnly)
    }()

    #if DEBUG
    static func previewInstallationSource(for scene: String?) -> InstallationSource? {
        switch scene {
        case "onboardingDisk": return .readOnly
        case "onboardingRelocated": return .translocated
        default: return nil
        }
    }
    #endif

    static var installationSource: InstallationSource? {
        #if DEBUG
        if Bundle.main.bundleIdentifier == previewID {
            return previewInstallationSource(for: PreviewSnapshots.activeScene)
        }
        #endif
        return bundleInstallationSource
    }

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

    static func hasConflictingProductionInstance(
        currentPID: Int32, otherPIDs: [Int32], isPreview: Bool, needsInstallation: Bool
    ) -> Bool {
        guard !isPreview, !needsInstallation else { return false }
        return otherPIDs.contains { $0 != currentPID }
    }
}
