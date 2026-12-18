import AppKit
import GlossaCapture
import GlossaCore
import Observation

enum ImageOrigin { case capture, clipboard, file, sample }

// WHY: Where the pixels came from is independent of what the user asked us to do with them.
enum ImagePurpose: Equatable, Sendable {
    case translate
    case selectText

    var title: String { self == .selectText ? UIStrings.Image.selectText : UIStrings.Settings.imageKey }
    var alternate: Self { self == .selectText ? .translate : .selectText }
}

// WHY: F7 must restore the same document without rereading the clipboard or repeating a request.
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

    func open(_ image: CGImage, origin: ImageOrigin, purpose: ImagePurpose = .translate, head: CaptureHead? = nil) -> ImageTranslation {
        let document = ImageTranslation(image: image, environment: environment, store: store, clipboard: clipboard,
                                        purpose: purpose, head: head)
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
