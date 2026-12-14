import AppKit
import GlossaCapture
import GlossaCore
import Observation

enum ImageOrigin { case capture, clipboard, sample }

/// Where the pixels came from is independent of what the user asked us to do with them.
enum ImagePurpose: Equatable, Sendable {
    case translate
    case selectText

    var title: String { self == .selectText ? UIStrings.Image.selectText : UIStrings.Settings.imageKey }
    var alternate: Self { self == .selectText ? .translate : .selectText }
}

/// F7 points to one captured document, independent of the visible window and of the pasteboard.
/// Closing the window cancels work. Restoring never issues a second engine request by itself.
@MainActor
@Observable
final class ImageWorkspace {
    private let environment: AppEnvironment
    private let store: SettingsStore
    private let clipboard: ImageClipboard
    private let pasteboard: NSPasteboard
    private(set) var lastCapture: ImageTranslation? {
        didSet { environment.captureShortcuts.setCanReopen(lastCapture != nil) }
    }

    init(environment: AppEnvironment, store: SettingsStore, pasteboard: NSPasteboard) {
        self.environment = environment
        self.store = store
        self.pasteboard = pasteboard
        clipboard = ImageClipboard(pasteboard)
        store.onForgetCapture = { [weak self] in self?.forget() }
    }

    func open(_ image: CGImage, origin: ImageOrigin, purpose: ImagePurpose = .translate) -> ImageTranslation {
        let document = ImageTranslation(image: image, environment: environment, store: store, clipboard: clipboard,
                                        purpose: purpose)
        if origin == .capture {
            lastCapture = store.keepsLastCapture ? document : nil
            switch purpose {
            case .translate:
                if store.copiesCaptures { document.copyImage(.original, automatic: true) }
            case .selectText:
                if store.copiesCapturedText { document.prepareAutomaticTextCopy(to: pasteboard) }
            }
        }
        return document
    }

    func forget() { lastCapture = nil }
}
