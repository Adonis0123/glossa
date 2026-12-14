import AppKit
import GlossaCore

/// A retry must preserve both the data source and the choice to translate.
enum ImageRequest: Equatable, Sendable {
    case screen(ImagePurpose)
    case clipboard(ImagePurpose)

    var title: String {
        switch self {
        case .screen(.selectText): UIStrings.Menu.selectImageText
        case .screen(.translate): UIStrings.Menu.translateImage
        case .clipboard(.selectText): UIStrings.Menu.selectClipboardText
        case .clipboard(.translate): UIStrings.Menu.translateClipboardImage
        }
    }
}

/// A capture owns its purpose until the user commits or cancels the selection.
@MainActor
final class ImageCaptureFlow {
    struct Actions {
        /// Opens onboarding so the user can grant a missing permission.
        var showOnboarding: @MainActor () -> Void
        /// Loads an image into the image window.
        var deliver: @MainActor (CGImage, ImageOrigin, ImagePurpose) -> Void
        /// Tells the user the capture failed; never only a log line.
        var showFailure: @MainActor (ImageRequest) -> Void
    }

    private let environment: AppEnvironment
    private let picker: RegionPicker
    private let pasteboard: NSPasteboard
    private let actions: Actions
    private var active: Task<Void, Never>? {
        didSet { environment.captureShortcuts.setCapture(active) }
    }
    var isBusy: Bool { active != nil }

    func cancel() { active?.cancel() }

    init(environment: AppEnvironment, picker: RegionPicker = RegionPicker(), pasteboard: NSPasteboard = .general, actions: Actions) {
        self.environment = environment
        self.picker = picker
        self.pasteboard = pasteboard
        self.actions = actions
    }

    func open(_ request: ImageRequest) {
        switch request {
        case .screen(let purpose): capture(purpose)
        case .clipboard(let purpose):
            if !openClipboardImage(purpose) { actions.showFailure(request) }
        }
    }

    // MARK: Image Shortcut

    /// Permission check, snapshot of every display, region pick, crop, delivery. Returns the running
    /// capture, or nil when nothing started (busy, or Screen Recording missing).
    @discardableResult
    func capture(_ purpose: ImagePurpose = .translate) -> Task<Void, Never>? {
        guard !isBusy else {
            Diagnostics.log.notice("image shortcut ignored: a capture is already running")
            return nil
        }
        // Ask before freezing the screen, so the user never draws a region only to learn it cannot be read.
        // After granting, the user presses the shortcut again; capturing on its own could grab the wrong screen.
        guard environment.permissions.isGranted(.screenRecording) else {
            Diagnostics.log.notice("image shortcut: screen recording not granted")
            askForScreenRecording()
            return nil
        }
        active = Task {
            defer { active = nil }
            guard !Task.isCancelled else { return }
            await run(purpose)
        }
        return active
    }

    private func run(_ purpose: ImagePurpose) async {
        let snapshots: [ScreenSnapshot]
        do {
            snapshots = try await environment.snapshotScreens()
        } catch where Task.isCancelled {
            return
        } catch CaptureError.permissionDenied {
            Diagnostics.log.error("screen snapshot: screen recording revoked")
            askForScreenRecording()
            return
        } catch {
            Diagnostics.log.error("screen snapshot failed: \(String(describing: error), privacy: .public)")
            actions.showFailure(.screen(purpose))
            return
        }
        guard !Task.isCancelled else { return }
        guard !snapshots.isEmpty else {
            Diagnostics.log.error("screen snapshot returned no displays")
            actions.showFailure(.screen(purpose))
            return
        }
        guard let pick = await picker.pick(on: snapshots, purpose: purpose) else {
            Diagnostics.log.notice("image region cancelled")
            return
        }
        guard let snapshot = snapshots.first(where: { $0.displayID == pick.displayID }), let image = snapshot.crop(pick.rect) else {
            Diagnostics.log.error("image region could not be cropped")
            actions.showFailure(.screen(pick.purpose))
            return
        }
        Diagnostics.log.notice("image region captured: \(image.width, privacy: .public)×\(image.height, privacy: .public) px")
        guard !Task.isCancelled else { return }
        actions.deliver(image, .capture, pick.purpose)
    }

    private func askForScreenRecording() {
        actions.showOnboarding()
        environment.permissions.request(.screenRecording)
    }

    // MARK: Clipboard

    /// Whether the clipboard holds something that reads as an image; checked without decoding it.
    var clipboardHasImage: Bool {
        pasteboard.canReadObject(forClasses: [NSImage.self], options: nil)
    }

    /// Loads the clipboard image, decoded now (the clipboard may have changed since the menu opened).
    /// Does nothing when it holds no image. Returns whether an image was loaded.
    @discardableResult
    func openClipboardImage(_ purpose: ImagePurpose) -> Bool {
        guard let image = (pasteboard.readObjects(forClasses: [NSImage.self])?.first as? NSImage)?
            .cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            Diagnostics.log.notice("clipboard has no image")
            return false
        }
        Diagnostics.log.notice("image from clipboard")
        actions.deliver(image, .clipboard, purpose)
        return true
    }
}
