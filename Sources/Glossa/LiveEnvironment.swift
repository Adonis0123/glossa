import CoreGraphics
import GlossaCapture
import GlossaCore
import GlossaEngines

extension AppEnvironment {
    /// The real services: engines from GlossaEngines, screen capture and the Trigger Key from GlossaCapture.
    static func live() -> AppEnvironment {
        let secrets = FileSecretStore()
        let engines = EngineProvider(secrets: secrets)
        let capturer = ScreenCapturer()
        let monitor = TriggerMonitor()
        let recognition = HoverRecognition()
        return AppEnvironment(
            engines: engines,
            secrets: secrets,
            chatGPT: engines.chatGPTAccount,
            pointerText: PointerTextReader(ocr: OCRPointerTextReader(capturer: capturer, recognition: recognition)),
            selection: SelectionReader(),
            imageText: VisionImageTextReader(),
            trigger: monitor,
            snapshotScreens: { try await capturer.snapshotDisplays() },
            permissions: .init(
                isGranted: { GlossaCapture.Permissions.isGranted($0) },
                request: { _ = GlossaCapture.Permissions.request($0) },
                openSettings: { GlossaCapture.Permissions.openSettings(for: $0) }
            ),
            captureShortcuts: monitor.captureShortcuts,
            hoverRecognition: recognition
        )
    }
}
