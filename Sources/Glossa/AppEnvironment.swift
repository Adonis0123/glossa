import CoreGraphics
import GlossaCapture
import GlossaCore

/// The composition root: every service the app uses, typed by its GlossaCore protocol.
/// Fill it from real engines and capture at integration; the UI only sees these properties.
@MainActor
struct AppEnvironment {
    var engines: any EngineProviding
    var secrets: any SecretStoring
    var chatGPT: any ChatGPTAccount
    var pointerText: any PointerTextReading
    var selection: any SelectionReading
    var imageText: any ImageTextReading
    var trigger: any TriggerMonitoring
    /// Freezes every display in memory, without Glossa's own windows, for the Image Shortcut.
    var snapshotScreens: @Sendable () async throws -> [ScreenSnapshot]
    var permissions: Permissions
    var captureShortcuts: CaptureShortcuts = .init()
    var hoverRecognition: HoverRecognition?

    struct Permissions {
        var isGranted: @MainActor (Permission) -> Bool
        /// Shows the system prompt where macOS has one.
        var request: @MainActor (Permission) -> Void
        /// Opens the matching pane in System Settings.
        var openSettings: @MainActor (Permission) -> Void
    }
}
