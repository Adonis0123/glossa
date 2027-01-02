import AppKit
import GlossaCanvas
import GlossaCapture
import GlossaCore

@MainActor
final class SnipCoordinator {
    struct Actions {
        var askForScreenRecording: @MainActor () -> Void
        var openText: @MainActor (SnipTextCrop, ImagePurpose, CaptureHead?) -> Void
        var showFailure: @MainActor () -> Void
        var confirm: SnipExporter.Confirm
        var translateText: @MainActor (_ text: String, _ point: CGPoint) -> Void = { _, _ in }
        var contentWindows: @MainActor () -> Set<CGWindowID> = { [] }
    }

    // WHY: Escape cancels a freeze from the event tap. An overlay that has the keyboard handles Escape itself.
    private enum Phase {
        case idle
        case freezing(Task<Void, Never>)
        case showing(Task<Void, Never>)
    }

    private let environment: AppEnvironment
    private let store: SettingsStore
    private let workspace: ImageWorkspace
    private let actions: Actions
    private let services: SnipServices
    private let overlay: any SnipOverlayPresenting
    let pins: any PinBoarding
    private var phase = Phase.idle
    private var resnipRequested = false

    var isBusy: Bool { if case .idle = phase { false } else { true } }

    init(environment: AppEnvironment, store: SettingsStore, workspace: ImageWorkspace, pasteboard: NSPasteboard, actions: Actions,
         overlay: (@MainActor (SnipServices) -> any SnipOverlayPresenting) = OverlayLane.makeOverlay,
         pins: (@MainActor (SnipServices) -> any PinBoarding) = PinsLane.makeBoard) {
        self.environment = environment
        self.store = store
        self.workspace = workspace
        self.actions = actions
        let updateStyles: @MainActor (AnnotateStylePreferences) -> Void = { [store] in store.updateAnnotateStyles($0) }
        let styles = AnnotateStyleStorage(load: { [store] in store.settings.capture.annotateStyles }, save: updateStyles)
        let services = SnipServices(
            detector: DetectionLane.makeDetector(),
            text: TextLane.makeText(reader: environment.imageText) { [workspace] in workspace.document(for: $0.image, cover: $0.cover, purpose: $1) },
            renderer: Canvas.renderer,
            makeEditor: { AnnotateLane.makeEditor($0, $1, $2, renderer: Canvas.renderer, storage: styles) },
            exporter: SnipExporter(clipboard: workspace.clipboard, pasteboard: pasteboard,
                                   folder: { [store] in store.saveFolder }, confirm: actions.confirm),
            pasteboard: pasteboard,
            preferences: { [store] in store.settings.capture },
            translateText: actions.translateText,
            rememberDraft: workspace.remember,
            updateAnnotateStyles: updateStyles
        )
        self.services = services
        self.overlay = overlay(services)
        self.pins = pins(services)
        self.pins.onChange = { [weak self] in self?.pinsChanged() }
    }

    // WHY: Creating this object already queues the overlay's windows. The system must know them before it lists what to leave out of a capture.
    @discardableResult
    func prewarm() -> Task<Void, Never> { Task { [environment] in environment.prewarmScreens() } }

    @discardableResult
    func start() -> Task<Void, Never>? {
        guard !isBusy else { return nil }
        // WHY: Permission prompts can change the screen. Wait for another shortcut before capturing it.
        guard environment.permissions.isGranted(.screenRecording) else {
            actions.askForScreenRecording()
            return nil
        }
        pins.commitEditing()
        let task = Task { await run() }
        beginFreeze(task)
        return task
    }

    private func beginFreeze(_ task: Task<Void, Never>) {
        phase = .freezing(task)
        environment.captureShortcuts.setCapture(task)
    }

    func cancel() {
        resnipRequested = false
        switch phase {
        case .idle: break
        case .freezing(let task), .showing(let task): task.cancel()
        }
    }

    func receive(_ action: HotkeyAction) {
        switch (phase, action) {
        case (.freezing, .snip): resnipRequested = true
        case (.showing, .snip), (.showing, .pin), (.showing, .image), (.showing, .selectText): overlay.receive(action)
        default: break
        }
    }

    private func freeze(replacing: Bool) async throws -> ([ScreenSnapshot], RegionIndex) {
        let preferences = store.settings.capture, detector = services.detector
        let visible = pins.windowIDs.union(actions.contentWindows())
        async let regions = preferences.detectsWindows ? detector.regions(showing: visible) : RegionIndex()
        let options = SnapshotOptions(visibleWindows: visible, showsPointer: preferences.includesPointer, allowsUnfilteredRect: replacing)
        let displays = try await environment.snapshotScreens(options)
        try Task.checkCancellation()
        return (displays, await regions)
    }

    private func run() async {
        guard case .freezing(let task) = phase else { return }
        do {
            var replacing = false
            defer {
                if replacing { overlay.dismiss(); CATransaction.flush() }
            }
            while !Task.isCancelled {
                let (displays, regions) = try await freeze(replacing: replacing)
                try Task.checkCancellation()
                if resnipRequested {
                    resnipRequested = false
                    continue
                }
                guard let frame = CaptureFrame(displays: displays) else { throw CaptureError.noText }
                let pointer = NSEvent.mouseLocation, height = NSScreen.screens.first?.frame.maxY ?? 0
                let text = environment.readScreen.map { FrozenText(displays, pointer: CGPoint(x: pointer.x, y: height - pointer.y), read: $0) }
                let liveText = LiveText(frame: frame, frozen: text, reader: environment.imageText)
                defer { liveText.cancel() }
                let session = SnipSession(frame: frame, regions: regions, namesControls: !replacing, history: workspace.history, hotkeys: store.listeningKeys,
                                          text: text, liveText: liveText)
                // WHY: OverlayPresenter keeps the outgoing window visible until the new one is ordered front, preventing a backdrop flash.
                replacing = false
                let result = await overlay.run(session) { [weak self] in
                    self?.overlayTookKeyboard()
                    liveText.warmUp()
                }
                switch result {
                case .resnip(let entry):
                    replacing = true
                    try Task.checkCancellation()
                    if let entry { workspace.remember(entry) }
                    beginFreeze(task)
                case .image(.pin, let entry):
                    defer { end() }
                    return await deliver(.pin, entry, text: nil, liveText: liveText)
                default:
                    // WHY: Slow exports and save panels must not block a new capture.
                    end()
                    guard !Task.isCancelled else { return }
                    return await finish(result, liveText: liveText) { $0.frame.id == frame.id ? text : nil }
                }
            }
            end()
        } catch {
            end()
            guard !Task.isCancelled else { return }
            if case CaptureError.permissionDenied = error { return actions.askForScreenRecording() }
            Diagnostics.log.error("snip: screen snapshot failed: \(String(describing: error), privacy: .public)")
            actions.showFailure()
        }
    }

    private func overlayTookKeyboard() {
        guard case .freezing(let task) = phase, !task.isCancelled else { return }
        environment.captureShortcuts.endCapture(task)
        phase = .showing(task)
        if resnipRequested {
            resnipRequested = false
            overlay.receive(.snip)
        }
    }

    private func end() {
        if case .freezing(let task) = phase { environment.captureShortcuts.endCapture(task) }
        resnipRequested = false
        phase = .idle
    }

    private func finish(_ result: SnipResult, liveText: LiveText, text: (CaptureHistoryRing.Entry) -> FrozenText?) async {
        switch result {
        case .cancelled(let entry): if let entry { workspace.remember(entry) }
        case .resnip: break
        case .color(let text): services.exporter.copy(text)
        case .pinColor(let sample, let point): pins.pinColor(sample.sRGB, at: point)
        case .copyText(let words, let entry):
            if let entry { workspace.remember(entry) }
            services.exporter.copy(words)
        case .translateText(let words, let point, let entry):
            if let entry { workspace.remember(entry) }
            actions.translateText(words, point)
        case .image(let output, let entry):
            await deliver(output, entry, text: text(entry), liveText: liveText)
        }
    }

    private func deliver(_ output: SnipOutput, _ entry: CaptureHistoryRing.Entry, text frozen: FrozenText?, liveText: LiveText) async {
        defer {
            if output == .pin { overlay.dismiss(); CATransaction.flush() }
        }
        guard !Task.isCancelled else { return }
        workspace.remember(entry)
        let claim = output == .copy || output == .agent ? services.exporter.claimClipboard() : nil
        guard let crop = ScreenCrop(entry.document.viewport, on: entry.frame.displays), let image = await crop.image() else {
            guard !Task.isCancelled else { return }
            Diagnostics.log.error("snip: region could not be cropped")
            return actions.showFailure()
        }
        guard !Task.isCancelled else { return }
        var document = entry.document
        document.viewport = crop.frame
        if output == .pin {
            let center = CGPoint(x: crop.frame.midX, y: crop.frame.midY)
            // WHY: A pin must appear at once. Without a finished reading it finds its own words later.
            let item = PinnedItem(content: .image(image), document: document, placement: .init(center: center),
                                  ambientText: liveText.ready(in: crop.frame, of: entry.frame))
            pins.add(item, inPlace: true)
            CATransaction.flush()
            return
        }
        let captions = Captions(Canvas.legible(document, notesBelow: true)), picture = Canvas.withoutNotes(document)
        if case .text(let purpose) = output {
            // WHY: A word the user masked must never reach an engine or come back as selectable text.
            guard let shown = try? await SnipTextCrop.sealed(image, annotations: picture) else { return actions.showFailure() }
            // WHY: As with Capture Text, the early display read serves selecting. Translating waits for the more exact crop.
            let head = purpose == .selectText ? services.text.head(for: crop, annotations: document, frozen: frozen) : nil
            return actions.openText(shown, purpose, head)
        }
        let ratio = Double(image.width) / crop.frame.width, scale = ratio.isFinite && ratio > 0 ? ratio : 1
        var shown = document.nodes.isEmpty ? image : await services.renderer.flatten(picture, over: image, frame: crop.frame)
        if let captions, let inked = shown { shown = await captions.printed(below: inked, scale: scale) }
        guard let shown else { return actions.showFailure() }
        switch output {
        case .copy: if let claim { services.exporter.copy(shown, claim: claim, scale: scale) }
        case .save: await services.exporter.save(shown, scale: scale)
        case .quickSave: await services.exporter.quickSave(shown, scale: scale)
        case .agent: if let claim { await services.exporter.copyForAgent(shown, document: document, claim: claim, scale: scale) }
        case .pin, .text: break
        }
    }

    @discardableResult
    func pinClipboard(at point: CGPoint) -> Task<Void, Never> {
        Task { [pins, actions] in
            guard await !pins.pinClipboard(at: point) else { return }
            actions.confirm(UIStrings.text("Nothing to pin", "没有可贴的内容"),
                            UIStrings.text("Copy an image, text or a color first.", "请先复制图片、文字或颜色。"), false)
        }
    }

    private func pinsChanged() { environment.captureShortcuts.set(.hasPins, !pins.isEmpty) }

    #if DEBUG
    func preview(_ scene: String) -> NSWindow? {
        if scene.hasPrefix("annotate") { return AnnotateLane.preview(scene) }
        return scene.hasPrefix("pin") ? pins.preview(scene) : overlay.preview(scene)
    }
    #endif
}
