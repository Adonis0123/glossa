import CoreGraphics
import GlossaCapture
import GlossaCore

@MainActor
struct AppEnvironment {
    var engines: any EngineProviding
    var secrets: any SecretStoring
    var chatGPT: any ChatGPTAccount
    var pointerText: any PointerTextReading
    var selection: any SelectionReading
    var imageText: any ImageTextReading
    var trigger: any TriggerMonitoring
    // WHY: The picker and crop must share a frozen frame without Glossa windows. The options name the pins that stay in it.
    var snapshotScreens: @Sendable (SnapshotOptions) async throws -> [ScreenSnapshot]
    // WHY: Asks nothing of the user. Without the permission it does nothing.
    var prewarmScreens: @MainActor () -> Void = {}
    // WHY: Without a display reader, recognition waits for the crop as it does for pasted images.
    var readScreen: FrozenText.Read?
    var permissions: Permissions
    var speech = SpeechPlayback()
    var captureShortcuts: CaptureShortcuts = .init()
    var hoverRecognition: HoverRecognition?

    struct Permissions {
        var isGranted: @MainActor (Permission) -> Bool
        var request: @MainActor (Permission) -> Void
        var openSettings: @MainActor (Permission) -> Void
    }
}
