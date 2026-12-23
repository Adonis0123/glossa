import AppKit
import GlossaCore

// WHY: A retry must preserve both the data source and the choice to translate.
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

struct CaptureHead {
    var reader: RegionReader
    // WHY: A click on the frozen screen already names the word. Crop pixels, origin top-left.
    var word: CGPoint?
}

// WHY: The picker label and the final crop must agree even across displays with different scales.
struct ScreenCrop: Sendable {
    private let screens: [ScreenSnapshot]
    private let bounds: CGRect
    let size: CGSize
    var singleScreen: ScreenSnapshot? { screens.count == 1 ? screens.first : nil }

    init?(_ rect: CGRect, on snapshots: [ScreenSnapshot]) {
        let screens = snapshots.filter { !$0.frame.intersection(rect).isEmpty }
        guard let first = screens.first else { return nil }
        self.screens = screens
        bounds = screens.reduce(CGRect.null) { $0.union(rect.intersection($1.frame)) }
        if screens.count == 1 {
            guard let pixels = first.pixelRect(for: bounds) else { return nil }
            size = pixels.size
        } else {
            let scale = screens.map(\.scale).max() ?? 1
            size = CGSize(width: ceil(bounds.width * scale), height: ceil(bounds.height * scale))
        }
    }

    @concurrent
    func image() async -> CGImage? {
        if let singleScreen { return singleScreen.crop(bounds) }
        // WHY: Empty space in a sparse desktop must not trigger an unbounded bitmap allocation.
        guard size.width * size.height <= 64 * 1024 * 1024,
              let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.clear(CGRect(origin: .zero, size: size))
        context.interpolationQuality = .high
        func x(_ value: CGFloat) -> CGFloat { ((value - bounds.minX) * size.width / bounds.width).rounded() }
        func y(_ value: CGFloat) -> CGFloat { ((bounds.maxY - value) * size.height / bounds.height).rounded() }
        for screen in screens {
            let area = screen.frame.intersection(bounds)
            guard !Task.isCancelled, let pixels = screen.pixelRect(for: area),
                  let tile = screen.image.cropping(to: pixels) else { return nil }
            context.draw(tile, in: CGRect(x: x(area.minX), y: y(area.maxY),
                                          width: x(area.maxX) - x(area.minX), height: y(area.minY) - y(area.maxY)))
        }
        return context.makeImage()
    }
}

@MainActor
final class ImageCaptureFlow {
    struct Actions {
        var showOnboarding: @MainActor () -> Void
        var deliver: @MainActor (CGImage, ImageOrigin, ImagePurpose, CaptureHead?) -> Void
        var showFailure: @MainActor (ImageRequest) -> Void
        var confirmCopy: @MainActor (_ text: String, _ succeeded: Bool) -> Void = { _, _ in }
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

    @discardableResult
    func capture(_ purpose: ImagePurpose = .translate) -> Task<Void, Never>? {
        guard !isBusy else {
            Diagnostics.log.notice("image shortcut ignored: a capture is already running")
            return nil
        }
        // WHY: Permission prompts can change the screen. Wait for another shortcut before capturing it.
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
        let text = environment.readScreen.map { FrozenText(snapshots, pointer: Self.pointer, read: $0) }
        defer { text?.cancel() }
        if purpose == .selectText { text?.startIfNeeded() }
        guard let pick = await picker.pick(on: snapshots, purpose: purpose, text: text) else {
            Diagnostics.log.notice("image region cancelled")
            return
        }
        if let text = pick.copied {
            Diagnostics.log.notice("copied \(text.count, privacy: .public) characters from the frozen screen")
            actions.confirmCopy(text, TextClipboard.write(text, to: pasteboard))
            return
        }
        guard snapshots.contains(where: { $0.displayID == pick.displayID }),
              let crop = ScreenCrop(pick.rect, on: snapshots), let image = await crop.image() else {
            guard !Task.isCancelled else { return }
            Diagnostics.log.error("image region could not be cropped")
            actions.showFailure(.screen(pick.purpose))
            return
        }
        Diagnostics.log.notice("image region captured: \(image.width, privacy: .public)×\(image.height, privacy: .public) px")
        guard !Task.isCancelled else { return }
        var head: CaptureHead?
        if pick.purpose == .selectText, let text, let snapshot = crop.singleScreen, let region = snapshot.pixelRect(for: pick.rect) {
            let reader = text.reader(for: snapshot.displayID, region: region, direct: environment.imageText)
            head = CaptureHead(reader: reader, word: pick.word.map { CGPoint(x: $0.x - region.minX, y: $0.y - region.minY) })
        }
        actions.deliver(image, .capture, pick.purpose, head)
    }

    private static var pointer: CGPoint {
        let location = NSEvent.mouseLocation
        // WHY: AppKit measures from the bottom of the main display, snapshots from its top.
        return CGPoint(x: location.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - location.y)
    }

    private func askForScreenRecording() {
        actions.showOnboarding()
        environment.permissions.request(.screenRecording)
    }

    // MARK: Clipboard

    var clipboardHasImage: Bool {
        pasteboard.canReadObject(forClasses: [NSImage.self], options: nil)
    }

    // WHY: The clipboard may have changed since the menu opened.
    @discardableResult
    func openClipboardImage(_ purpose: ImagePurpose) -> Bool {
        guard let image = (pasteboard.readObjects(forClasses: [NSImage.self])?.first as? NSImage)?
            .cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            Diagnostics.log.notice("clipboard has no image")
            return false
        }
        Diagnostics.log.notice("image from clipboard")
        actions.deliver(image, .clipboard, purpose, nil)
        return true
    }
}
