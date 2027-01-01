import AppKit
import GlossaCapture
import GlossaCore

@MainActor
final class RegionPicker {
    /// Global points start at the top left of the main display. A drag can span displays.
    struct Pick: Equatable {
        var displayID: CGDirectDisplayID
        var rect: CGRect
        var purpose: ImagePurpose = .translate
        // WHY: A click before the words are known opens `rect` and copies the word at this display pixel once it is read.
        var word: CGPoint?
        var copied: String?
    }

    typealias Present = @MainActor (_ snapshots: [ScreenSnapshot], _ purpose: ImagePurpose, _ text: FrozenText?, _ finish: @escaping @MainActor (Pick?) -> Void) -> @MainActor () -> Void

    private let present: Present
    private var continuation: CheckedContinuation<Pick?, Never>?
    private var dismiss: (@MainActor () -> Void)?

    init(present: @escaping Present = RegionPicker.presentOverlays) {
        self.present = present
    }

    // WHY: Escape stays with the event tap until a picker window really is key. Handing it over early could leave no way out.
    var tookKeyboard: (() -> Void)?
    private var keyObserver: (any NSObjectProtocol)?
    var isPicking: Bool { continuation != nil }

    func pick(on snapshots: [ScreenSnapshot], purpose: ImagePurpose = .translate, text: FrozenText? = nil) async -> Pick? {
        guard !isPicking else { return nil }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                if Task.isCancelled {
                    finish(nil)
                    return
                }
                keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: nil) { [weak self] note in
                    guard note.object is RegionWindow else { return }
                    MainActor.assumeIsolated { self?.tookKeyboard?() }
                }
                dismiss = present(snapshots, purpose, text) { [weak self] pick in self?.finish(pick) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(nil) }
        }
    }

    private func finish(_ pick: Pick?) {
        guard let continuation else { return }
        self.continuation = nil
        keyObserver.map(NotificationCenter.default.removeObserver)
        keyObserver = nil
        dismiss?()
        dismiss = nil
        continuation.resume(returning: pick)
    }

    static func presentOverlays(snapshots: [ScreenSnapshot], purpose: ImagePurpose, text: FrozenText?, finish: @escaping @MainActor (Pick?) -> Void) -> @MainActor () -> Void {
        let screens = Dictionary(NSScreen.screens.compactMap { screen in screen.displayID.map { ($0, screen) } }) { first, _ in first }
        let session = CaptureSession(purpose)
        session.selectingText = { text?.startIfNeeded() }
        let windows = snapshots.compactMap { snapshot in
            screens[snapshot.displayID].map { RegionWindow(screen: $0, snapshot: snapshot, session: session, onFinish: finish) }
        }
        guard !windows.isEmpty else {
            finish(nil)
            return {}
        }
        // WHY: Only one panel can own keyboard focus while the underlying app stays active.
        windows.forEach { $0.orderFrontRegardless() }
        let initial = windows.first { $0.frame.contains(NSEvent.mouseLocation) } ?? windows[0]
        initial.makeKeyAndOrderFront(nil)
        OpenMenus.close()
        NSCursor.crosshair.push()
        for window in windows {
            guard let view = window.contentView as? RegionView else { continue }
            text?.whenReady(view.snapshot.displayID) { [weak view] in view?.show($0) }
        }
        return {
            NSCursor.pop()
            windows.forEach { $0.orderOut(nil) }
        }
    }

    nonisolated static func pillFrame(size: CGSize, selection: CGRect, bounds: CGRect, gap: CGFloat = 6) -> CGRect {
        var y = selection.minY - gap - size.height
        if y < bounds.minY { y = selection.maxY + gap }
        if y + size.height > bounds.maxY { y = selection.minY + gap }
        let x = min(max(selection.minX, bounds.minX), bounds.maxX - size.width)
        y = min(max(y, bounds.minY), bounds.maxY - size.height)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

// WHY: All displays follow the same explicit choice, including a switch made before dragging.
@MainActor
private final class CaptureSession {
    private(set) var purpose: ImagePurpose
    var selectingText: @MainActor () -> Void = {}
    private let views = NSHashTable<RegionView>.weakObjects()
    var drag: RegionDrag?
    private(set) var desktop = CGRect.null
    private(set) var cropSize: CGSize = .zero
    private(set) var activeScreen: ScreenSnapshot?

    init(_ purpose: ImagePurpose) { self.purpose = purpose }
    func attach(_ view: RegionView) {
        views.add(view)
        desktop = desktop.union(view.snapshot.frame)
    }
    func update(magnifying: Bool) {
        let overlays = views.allObjects
        let screens = overlays.map(\.snapshot)
        cropSize = drag.flatMap { ScreenCrop($0.rect, on: screens) }?.size ?? .zero
        activeScreen = drag.flatMap { drag in
            screens.first { $0.frame.contains(drag.corner) } ??
                screens.min { $0.distance(to: drag.corner) < $1.distance(to: drag.corner) }
        }
        for view in overlays { view.selectionChanged(magnifying: magnifying) }
    }
    func toggle() {
        purpose = purpose.alternate
        if purpose == .selectText { selectingText() }
        for view in views.allObjects { view.purposeChanged() }
    }
}

private extension ScreenSnapshot {
    func distance(to point: CGPoint) -> CGFloat {
        let nearest = RegionGeometry.clamp(point, to: frame)
        return hypot(point.x - nearest.x, point.y - nearest.y)
    }
}

private final class RegionWindow: NSPanel {
    init(screen: NSScreen, snapshot: ScreenSnapshot, session: CaptureSession, onFinish: @escaping @MainActor (RegionPicker.Pick?) -> Void) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = false
        level = .screenSaver
        isOpaque = true
        backgroundColor = .black
        isReleasedWhenClosed = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = RegionView(frame: NSRect(origin: .zero, size: screen.frame.size), snapshot: snapshot, session: session)
        view.onFinish = onFinish
        contentView = view
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        super.resignKey()
        // WHY: Moving between displays transfers focus in the same event. Only leaving the picker should uncover all displays.
        DispatchQueue.main.async { [weak self] in
            guard let self, isVisible, !(NSApp.keyWindow is RegionWindow) else { return }
            (contentView as? RegionView)?.onFinish?(nil)
        }
    }
}

private final class RegionView: NSView {
    var onFinish: (@MainActor (RegionPicker.Pick?) -> Void)?
    let snapshot: ScreenSnapshot
    private let session: CaptureSession
    private var drag: RegionDrag? {
        get { session.drag }
        set { session.drag = newValue }
    }
    private var words: ScreenWords?
    private var hovered: ScreenWords.Hit? {
        didSet {
            guard oldValue != hovered else { return }
            for hit in [oldValue, hovered].compactMap({ $0 }) { setNeedsDisplay(outline(of: hit).insetBy(dx: -4, dy: -4)) }
        }
    }
    private var moving = false
    private var lens: CGPoint?
    private var hintAtTop = false
    private var painted: CGRect?

    private static let dim = Theme.Overlay.dim
    private static var ring: NSColor { Theme.Overlay.handleActiveRing }
    private static let pillFill = Theme.Overlay.pillFill
    private static let pillText = Theme.Overlay.pillText

    init(frame: NSRect, snapshot: ScreenSnapshot, session: CaptureSession) {
        self.snapshot = snapshot
        self.session = session
        super.init(frame: frame)
        session.attach(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        window?.makeFirstResponder(self)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    private var selection: CGRect? {
        drag?.rect
    }

    private func global(_ local: CGPoint) -> CGPoint {
        CGPoint(x: snapshot.frame.minX + local.x, y: snapshot.frame.minY + bounds.height - local.y)
    }

    private func local(_ global: CGRect) -> CGRect {
        CGRect(x: global.minX - snapshot.frame.minX, y: bounds.height - (global.maxY - snapshot.frame.minY),
               width: global.width, height: global.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.interpolationQuality = .high
        context.draw(snapshot.image, in: bounds)
        defer { if let lens { drawLens(at: lens, context: context) } }
        Self.dim.setFill()
        bounds.fill(using: .sourceOver)
        guard let selection else {
            drawHovered()
            drawHint()
            return
        }
        let rect = local(selection)
        // WHY: The window is opaque, so clearing the selection cannot reveal the frozen pixels.
        context.saveGState()
        context.clip(to: rect)
        context.draw(snapshot.image, in: bounds)
        context.restoreGState()
        let strokeW = Theme.Overlay.cutoutStrokeWidth
        let border = NSBezierPath(rect: rect.insetBy(dx: -strokeW / 2, dy: -strokeW / 2))
        border.lineWidth = strokeW
        Self.ring.setStroke()
        border.stroke()
        if rect.width > 38 && rect.height > 38 { drawCorners(rect) }
        if session.activeScreen?.displayID == snapshot.displayID { drawPill(regionLabel, below: rect) }
    }

    private var regionLabel: String {
        session.purpose.title + "   " + UIStrings.Image.regionSize(width: Int(session.cropSize.width), height: Int(session.cropSize.height))
    }

    private var pillAttributes: [NSAttributedString.Key: Any] {
        [
            .font: NSFont.monospacedDigitSystemFont(ofSize: Theme.FontSize.sm, weight: .medium),
            .foregroundColor: Self.pillText,
        ]
    }

    private func pillSize(_ text: String) -> CGSize {
        let size = (text as NSString).size(withAttributes: pillAttributes)
        return CGSize(width: (size.width + 16).rounded(.up), height: (size.height + 8).rounded(.up))
    }

    private var hint: (text: String, frame: CGRect) {
        let mode = session.purpose
        let prompt = mode == .selectText ? UIStrings.text("Click to copy or drag an area", "点一下复制，或拖动框选") :
            UIStrings.text("Drag to translate the image", "拖动框选并翻译全图")
        let toggle = UIStrings.text("Tab for ", "Tab 切换到") + mode.alternate.title
        let options = [prompt + "    " + toggle + "    " + UIStrings.Image.regionHint,
                       prompt + "    " + toggle + "    " + UIStrings.text("Esc to cancel", "Esc 取消"), prompt]
        let text = options.first { pillSize($0).width + 42 <= bounds.width } ?? UIStrings.Image.regionShort
        let size = pillSize(text)
        let height = size.height + 12
        let width = min(size.width + 20, bounds.width - 6)
        let gap = min(38, max(0, (bounds.height - height) / 2))
        let y = hintAtTop ? bounds.height - height - gap : gap
        return (text, CGRect(x: (bounds.midX - width / 2).rounded(), y: y, width: width, height: height))
    }

    private func drawHint() {
        let (text, frame) = hint
        let path = NSBezierPath(roundedRect: frame, xRadius: Theme.Radius.xl, yRadius: Theme.Radius.xl)
        Self.pillFill.setFill()
        path.fill()
        Self.pillText.withAlphaComponent(0.2).setStroke()
        path.lineWidth = 1
        path.stroke()
        let size = (text as NSString).size(withAttributes: pillAttributes)
        (text as NSString).draw(at: CGPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2),
                                withAttributes: pillAttributes)
    }

    private func drawCorners(_ rect: CGRect) {
        let bracket = NSBezierPath()
        for x in [rect.minX - 1, rect.maxX + 1] {
            for y in [rect.minY - 1, rect.maxY + 1] {
                bracket.move(to: CGPoint(x: x + (x < rect.midX ? 11 : -11), y: y))
                bracket.line(to: CGPoint(x: x, y: y))
                bracket.line(to: CGPoint(x: x, y: y + (y < rect.midY ? 11 : -11)))
            }
        }
        Self.pillText.setStroke()
        bracket.lineWidth = 2
        bracket.stroke()
    }

    private func drawPill(_ text: String, below selection: CGRect) {
        drawPill(text, in: sizePillFrame(selection, label: text))
    }

    private func sizePillFrame(_ selection: CGRect, label: String) -> CGRect {
        RegionPicker.pillFrame(size: pillSize(label), selection: selection, bounds: bounds)
    }

    // WHY: Full-screen redraws on every drag can stall large displays.
    func selectionChanged(magnifying: Bool) {
        hovered = nil
        setLens(magnifying && session.activeScreen?.displayID == snapshot.displayID ? activeCorner : nil)
        guard let selection, let painted else {
            needsDisplay = true
            painted = selection == nil ? nil : bounds
            return
        }
        let rect = local(selection)
        var area = rect.insetBy(dx: -3, dy: -3).intersection(bounds)
        if session.activeScreen?.displayID == snapshot.displayID {
            area = area.union(sizePillFrame(rect, label: regionLabel))
        }
        let dirty = painted.union(area)
        if !dirty.isNull { setNeedsDisplay(dirty) }
        self.painted = area
    }

    private func drawPill(_ text: String, in frame: CGRect) {
        Self.pillFill.setFill()
        NSBezierPath(roundedRect: frame, xRadius: Theme.Radius.md, yRadius: Theme.Radius.md).fill()
        let textSize = (text as NSString).size(withAttributes: pillAttributes)
        (text as NSString).draw(at: CGPoint(x: frame.midX - textSize.width / 2, y: frame.midY - textSize.height / 2),
                                withAttributes: pillAttributes)
    }

    private func lensFrame(at point: CGPoint) -> CGRect {
        let width: CGFloat = 112, gap: CGFloat = 24
        var x = point.x + gap, y = point.y + gap
        if x + width > bounds.maxX { x = point.x - gap - width }
        if y + width > bounds.maxY { y = point.y - gap - width }
        return CGRect(x: max(0, x), y: max(0, y), width: width, height: width)
    }

    private func drawLens(at point: CGPoint, context: CGContext) {
        let frame = lensFrame(at: point)
        let shape = NSBezierPath(roundedRect: frame, xRadius: Theme.Radius.xl, yRadius: Theme.Radius.xl)
        context.saveGState()
        shape.addClip()
        Self.pillFill.setFill()
        frame.fill()
        context.interpolationQuality = .none
        context.translateBy(x: frame.midX, y: frame.midY)
        context.scaleBy(x: 4, y: 4)
        context.draw(snapshot.image, in: bounds.offsetBy(dx: -point.x, dy: -point.y))
        context.restoreGState()
        Self.pillText.setStroke()
        shape.lineWidth = 2
        shape.stroke()
        Self.ring.setStroke()
        let cross = NSBezierPath()
        cross.move(to: CGPoint(x: frame.midX - 12, y: frame.midY))
        cross.line(to: CGPoint(x: frame.midX + 12, y: frame.midY))
        cross.move(to: CGPoint(x: frame.midX, y: frame.midY - 12))
        cross.line(to: CGPoint(x: frame.midX, y: frame.midY + 12))
        cross.lineWidth = 1.5
        cross.stroke()
    }

    private func setLens(_ point: CGPoint?) {
        if let lens { setNeedsDisplay(lensFrame(at: lens).insetBy(dx: -2, dy: -2)) }
        lens = point
        if let lens { setNeedsDisplay(lensFrame(at: lens).insetBy(dx: -2, dy: -2)) }
    }

    private var activeCorner: CGPoint? {
        guard let point = drag?.corner else { return nil }
        return CGPoint(x: point.x - snapshot.frame.minX, y: bounds.height - (point.y - snapshot.frame.minY))
    }

    private func updateLens(_ event: NSEvent) {
        if drag != nil { session.update(magnifying: event.modifierFlags.contains(.option)); return }
        let position = convert(event.locationInWindow, from: nil)
        setLens(event.modifierFlags.contains(.option) && bounds.contains(position) ? position : nil)
    }

    func show(_ text: ScreenText) {
        let words = ScreenWords(text)
        self.words = words
        guard let window, drag == nil else { return }
        hover(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    func purposeChanged() {
        hovered = nil
        needsDisplay = true
        if let window { hover(at: convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
    }

    private func pixel(_ local: CGPoint) -> CGPoint {
        CGPoint(x: local.x * snapshot.pixelSize.width / bounds.width,
                y: (bounds.height - local.y) * snapshot.pixelSize.height / bounds.height)
    }

    private func outline(of hit: ScreenWords.Hit) -> CGRect {
        let x = bounds.width / snapshot.pixelSize.width, y = bounds.height / snapshot.pixelSize.height
        return CGRect(x: hit.box.minX * x, y: bounds.height - hit.box.maxY * y, width: hit.box.width * x, height: hit.box.height * y)
            .insetBy(dx: -2, dy: -2)
    }

    private func hover(at point: CGPoint) {
        guard session.purpose == .selectText, drag == nil, bounds.contains(point) else { hovered = nil; return }
        hovered = words?.hit(at: pixel(point))
    }

    private func drawHovered() {
        guard let hovered else { return }
        let mark = NSBezierPath(roundedRect: outline(of: hovered), xRadius: Theme.Radius.sm, yRadius: Theme.Radius.sm)
        Self.ring.withAlphaComponent(0.28).setFill()
        mark.fill()
        // WHY: The frozen screen ignores Glossa's appearance, so the accent alone can fade into the page.
        NSColor(Theme.card).setStroke()
        mark.lineWidth = 4
        mark.stroke()
        Self.ring.setStroke()
        mark.lineWidth = 2
        mark.stroke()
    }

    private func pickWord(at point: CGPoint) -> Bool {
        guard session.purpose == .selectText else { return false }
        let clicked = pixel(point)
        // WHY: Without words yet, or when reading failed, the area around the click still reaches the same result.
        guard let words else {
            let size = CGSize(width: 900, height: 160), center = global(point)
            let rect = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
            onFinish?(RegionPicker.Pick(displayID: snapshot.displayID, rect: rect.intersection(snapshot.frame), purpose: .selectText, word: clicked))
            return true
        }
        guard let hit = words.hit(at: clicked) else { return false }
        onFinish?(RegionPicker.Pick(displayID: snapshot.displayID, rect: .zero, purpose: .selectText, copied: hit.text))
        return true
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        hover(at: point)
        if drag == nil, (hintAtTop ? point.y > bounds.maxY - 105 : point.y < 105),
           hint.frame.insetBy(dx: -18, dy: -18).contains(point) {
            setNeedsDisplay(hint.frame.insetBy(dx: -2, dy: -2))
            hintAtTop.toggle()
            setNeedsDisplay(hint.frame.insetBy(dx: -2, dy: -2))
        }
        updateLens(event)
    }
    override func flagsChanged(with event: NSEvent) { updateLens(event) }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        drag = RegionDrag(start: global(convert(event.locationInWindow, from: nil)), display: session.desktop)
        updateLens(event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard drag != nil else { return }
        drag?.update(to: global(convert(event.locationInWindow, from: nil)), moving: moving)
        updateLens(event)
    }

    override func mouseUp(with event: NSEvent) {
        guard drag != nil else { return }
        drag?.update(to: global(convert(event.locationInWindow, from: nil)), moving: moving)
        moving = false
        guard let selection, RegionGeometry.isLargeEnough(selection) else {
            let moved = selection.map { max($0.width, $0.height) } ?? 0
            drag = nil
            session.update(magnifying: false)
            let point = convert(event.locationInWindow, from: nil)
            // WHY: A long flat drag is a failed area, not a click on the word where it ended.
            if moved >= RegionGeometry.minimumSize || !pickWord(at: point) { hover(at: point) }
            return
        }
        finish(selection)
    }

    private func finish(_ rect: CGRect) {
        guard drag != nil else { return }
        drag = nil
        onFinish?(RegionPicker.Pick(displayID: snapshot.displayID, rect: rect, purpose: session.purpose))
    }

    override func rightMouseDown(with event: NSEvent) {
        onFinish?(nil)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onFinish?(nil); return }
        if event.keyCode == 48, event.modifierFlags.intersection([.control, .command, .option]).isEmpty {
            if !event.isARepeat { session.toggle() }
            return
        }
        if event.keyCode == 49 { moving = true; return }
        guard drag != nil else { return }
        if event.keyCode == 36 || event.keyCode == 76 {
            if !event.isARepeat, let selection, RegionGeometry.isLargeEnough(selection) { finish(selection) }
            return
        }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        let screen = session.activeScreen ?? snapshot
        let x = step * screen.frame.width / screen.pixelSize.width
        let y = step * screen.frame.height / screen.pixelSize.height
        switch event.keyCode {
        case 123: drag?.nudge(dx: -x, dy: 0, moving: moving)
        case 124: drag?.nudge(dx: x, dy: 0, moving: moving)
        case 125: drag?.nudge(dx: 0, dy: y, moving: moving)
        case 126: drag?.nudge(dx: 0, dy: -y, moving: moving)
        default: return
        }
        updateLens(event)
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { moving = false }
    }

    override func cancelOperation(_ sender: Any?) {
        onFinish?(nil)
    }
}

#if DEBUG
extension RegionPicker {
    // WHY: Fixtures must never capture the screen or install screen-level overlays.
    static func preview(withSelection: Bool, purpose: ImagePurpose = .translate, word: String? = nil) -> NSWindow? {
        guard let image = try? StubImages.sample() else { return nil }
        let frame = CGRect(origin: .zero, size: StubImages.size)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let snapshot = ScreenSnapshot(displayID: 0, frame: frame, image: image)
        let view = RegionView(frame: frame, snapshot: snapshot, session: CaptureSession(purpose))
        view.onFinish = { [weak window] _ in window?.close() }
        window.acceptsMouseMovedEvents = true
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.title = purpose.title
        if withSelection { view.previewSelection() }
        if let word { view.previewHover(word) }
        return window
    }
}

private extension RegionView {
    func previewHover(_ word: String) {
        let text = StubImages.screenText(width: snapshot.pixelSize.width)
        show(text)
        guard let line = text.lines.first(where: { $0.text.contains(word) }),
              let mark = TextPiece.words(in: line).first(where: { (line.text as NSString).substring(with: $0.range) == word }) else { return }
        hovered = words?.hit(at: CGPoint(x: mark.box.midX, y: mark.box.midY))
    }

    func previewSelection() {
        drag = RegionDrag(start: CGPoint(x: 22, y: 94), display: snapshot.frame)
        drag?.update(to: CGPoint(x: 518, y: 206), moving: false)
        session.update(magnifying: true)
    }
}
#endif
