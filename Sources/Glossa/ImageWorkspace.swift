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
    let clipboard: ImageClipboard
    private let pasteboard: NSPasteboard
    private(set) var lastCapture: ImageTranslation? {
        didSet { environment.captureShortcuts.set(.canReopen, lastCapture != nil) }
    }

    private(set) var history = CaptureHistoryRing()
    var hasCaptures: Bool { lastCapture != nil || !history.entries.isEmpty }

    // WHY: Plain snips are kept too, and the reopen shortcut does not bring them back. Settings must name everything that Forget clears.
    var retention: (title: String, detail: String) {
        let count = history.entries.count
        let kept = UIStrings.text(count == 1 ? "1 recent capture kept" : "\(count) recent captures kept", "已保留 \(count) 张最近截图")
        guard lastCapture == nil else {
            let shortcut = store.listeningKeys[.reopen].map(KeyChordFormatter.string(for:))
            let reopen = shortcut.map { UIStrings.text("Press \($0) to reopen it.", "按 \($0) 重新打开。") }
                ?? UIStrings.text("Reopen from the menu bar.", "从菜单栏重新打开。")
            return (UIStrings.Menu.reopen, count == 0 ? reopen : reopen + UIStrings.text(" \(kept).", "\(kept)。"))
        }
        guard count > 0 else {
            return (UIStrings.text("No screenshot yet", "暂无截图"), UIStrings.text("Capture a region to get started.", "框选屏幕区域即可保留截图。"))
        }
        return (kept, UIStrings.text("While snipping, press the comma key to step back to them.", "截图时按逗号键（,）往前翻看。"))
    }

    init(environment: AppEnvironment, store: SettingsStore, pasteboard: NSPasteboard) {
        self.environment = environment
        self.store = store
        self.pasteboard = pasteboard
        clipboard = ImageClipboard(pasteboard)
        history.limit(to: store.recentCaptures.rawValue)
        store.onRetentionChange = { [weak self] in self?.retentionChanged() }
    }

    func open(_ image: CGImage, cover: TextCover = .none, origin: ImageOrigin, purpose: ImagePurpose = .translate, head: CaptureHead? = nil) -> ImageTranslation {
        let document = document(for: image, cover: cover, purpose: purpose, head: head)
        if origin == .capture {
            lastCapture = store.keepsLastCapture ? document : nil
            switch purpose {
            case .translate:
                if store.copiesCaptures { document.copyImage(.original, automatic: true) }
            case .selectText:
                document.prepareAutomaticTextCopy(to: pasteboard, clicked: head?.word != nil)
            }
        }
        return document
    }

    // WHY: A pin reads text without replacing the capture F7 reopens or the clipboard.
    func document(for image: CGImage, cover: TextCover = .none, purpose: ImagePurpose, head: CaptureHead? = nil) -> ImageTranslation {
        ImageTranslation(image: image, cover: cover, environment: environment, store: store, clipboard: clipboard, purpose: purpose, head: head)
    }

    func remember(_ entry: CaptureHistoryRing.Entry) { history.record(entry) }

    func forget() {
        lastCapture = nil
        history.removeAll()
    }

    private func retentionChanged() {
        history.limit(to: store.recentCaptures.rawValue)
        if !store.keepsLastCapture { forget() }
    }
}
