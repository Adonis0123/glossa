import AppKit
import GlossaCore

/// Lets the user drag a rectangle on frozen screen snapshots. `Esc` or a right-click cancels.
@MainActor
final class RegionPicker {
    /// What the user drew: a rectangle in global points (origin top-left of the main display),
    /// always inside the display where the drag started.
    struct Pick: Equatable {
        var displayID: CGDirectDisplayID
        var rect: CGRect
        var purpose: ImagePurpose = .translate
    }

    /// Shows the picking UI over `snapshots` and calls `finish` with the pick (nil when cancelled).
    /// Returns a closure that removes the UI; it is called exactly once per presentation.
    typealias Present = @MainActor (_ snapshots: [ScreenSnapshot], _ purpose: ImagePurpose, _ finish: @escaping @MainActor (Pick?) -> Void) -> @MainActor () -> Void

    private let present: Present
    private var continuation: CheckedContinuation<Pick?, Never>?
    private var dismiss: (@MainActor () -> Void)?

    init(present: @escaping Present = RegionPicker.presentOverlays) {
        self.present = present
    }

    var isPicking: Bool { continuation != nil }

    /// Returns the region the user drew on `snapshots`, or nil if cancelled. While a pick is
    /// already on screen, another call returns nil at once and leaves it alone.
    func pick(on snapshots: [ScreenSnapshot], purpose: ImagePurpose = .translate) async -> Pick? {
        guard !isPicking else { return nil }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                if Task.isCancelled {
                    finish(nil)
                    return
                }
                dismiss = present(snapshots, purpose) { [weak self] pick in self?.finish(pick) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(nil) }
        }
    }

    /// Ends the current pick: removes the UI, then resumes the caller. Safe to call more than once.
    private func finish(_ pick: Pick?) {
        guard let continuation else { return }
        self.continuation = nil
        dismiss?()
        dismiss = nil
        continuation.resume(returning: pick)
    }

    /// One overlay window per display showing its frozen image, and a crosshair cursor, removed together.
    static func presentOverlays(snapshots: [ScreenSnapshot], purpose: ImagePurpose, finish: @escaping @MainActor (Pick?) -> Void) -> @MainActor () -> Void {
        let screens = Dictionary(NSScreen.screens.compactMap { screen in screen.displayID.map { ($0, screen) } }) { first, _ in first }
        let session = CaptureSession(purpose)
        let windows = snapshots.compactMap { snapshot in
            screens[snapshot.displayID].map { RegionWindow(screen: $0, snapshot: snapshot, session: session, onFinish: finish) }
        }
        guard !windows.isEmpty else {
            finish(nil)
            return {}
        }
        // Give only one panel keyboard focus. The app underneath stays active.
        windows.forEach { $0.orderFrontRegardless() }
        let initial = windows.first { $0.frame.contains(NSEvent.mouseLocation) } ?? windows[0]
        initial.makeKeyAndOrderFront(nil)
        NSCursor.crosshair.push()
        return {
            NSCursor.pop()
            windows.forEach { $0.orderOut(nil) }
        }
    }

    /// Where the W×H pill goes (AppKit view coordinates): below the selection's left edge, else above it,
    /// else inside it; always fully inside `bounds`, so it stays on screen.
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

/// All displays follow the same explicit choice, including a switch made before dragging.
@MainActor
private final class CaptureSession {
    private(set) var purpose: ImagePurpose
    private let views = NSHashTable<RegionView>.weakObjects()

    init(_ purpose: ImagePurpose) { self.purpose = purpose }
    func attach(_ view: RegionView) { views.add(view) }
    func toggle() {
        purpose = purpose.alternate
        for view in views.allObjects { view.needsDisplay = true }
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
        // Changing displays moves focus to a sibling panel in the same event.
        // Leaving the picker entirely must uncover every display.
        DispatchQueue.main.async { [weak self] in
            guard let self, isVisible, !(NSApp.keyWindow is RegionWindow) else { return }
            (contentView as? RegionView)?.onFinish?(nil)
        }
    }
}

/// Draws one display's frozen image dimmed, with the selection redrawn undimmed from the same pixels.
private final class RegionView: NSView {
    var onFinish: (@MainActor (RegionPicker.Pick?) -> Void)?
    private let snapshot: ScreenSnapshot
    private let session: CaptureSession
    /// Drag ends in global points (origin top-left of the main display).
    private var drag: RegionDrag?
    private var moving = false
    private var lens: CGPoint?
    private var hintAtTop = false
    /// The part of the view the selection, ring and pill covered at the last redraw; starts as everything (the hint).
    private var painted: CGRect?

    private static let dim = Theme.nsDynamic(light: 0x000000, dark: 0x000000).withAlphaComponent(0.28) // overlay
    private static var ring: NSColor { NSColor(Theme.ring) }
    private static let pillFill = Theme.nsDynamic(light: 0x000000, dark: 0x000000).withAlphaComponent(0.72) // overlay
    private static let pillText = Theme.nsDynamic(light: 0xFCFCFD, dark: 0xFCFCFD) // neutral-1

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

    /// The selection in global points, held inside this display.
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
            drawHint()
            return
        }
        let rect = local(selection)
        // Redraw the selection from the frozen pixels rather than punching a hole: the window is opaque.
        context.saveGState()
        context.clip(to: rect)
        context.draw(snapshot.image, in: bounds)
        context.restoreGState()
        let border = NSBezierPath(rect: rect.insetBy(dx: -1, dy: -1))
        border.lineWidth = 2
        Self.ring.setStroke()
        border.stroke()
        if rect.width > 38 && rect.height > 38 { drawCorners(rect) }
        let size = RegionGeometry.pixelSize(of: selection, display: snapshot.frame, pixelSize: snapshot.pixelSize)
        let label = regionLabel(width: size.width, height: size.height)
        drawPill(label, below: rect)
    }

    private func regionLabel(width: Int, height: Int) -> String {
        session.purpose.title + "   " + UIStrings.Image.regionSize(width: width, height: height)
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
        let prompt = mode == .selectText ? UIStrings.text("Drag to select text only", "拖动框选，仅选词") :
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

    /// Redraws only what the selection covered before and covers now, so dragging stays smooth on
    /// large displays; anything else (the hint coming or going) redraws the whole view.
    private func selectionChanged() {
        guard let selection, let painted else {
            needsDisplay = true
            painted = selection == nil ? nil : bounds
            return
        }
        let rect = local(selection)
        let size = RegionGeometry.pixelSize(of: selection, display: snapshot.frame, pixelSize: snapshot.pixelSize)
        let area = rect.insetBy(dx: -3, dy: -3).union(sizePillFrame(rect, label: regionLabel(width: size.width, height: size.height)))
        setNeedsDisplay(painted.union(area))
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
        let position = activeCorner ?? convert(event.locationInWindow, from: nil)
        setLens(event.modifierFlags.contains(.option) && bounds.contains(position) ? position : nil)
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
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
        drag = RegionDrag(start: global(convert(event.locationInWindow, from: nil)), display: snapshot.frame)
        updateLens(event)
        selectionChanged()
    }

    override func mouseDragged(with event: NSEvent) {
        guard drag != nil else { return }
        drag?.update(to: global(convert(event.locationInWindow, from: nil)), moving: moving)
        updateLens(event)
        selectionChanged()
    }

    override func mouseUp(with event: NSEvent) {
        guard drag != nil else { return }
        drag?.update(to: global(convert(event.locationInWindow, from: nil)), moving: moving)
        moving = false
        // Release captures at once; a click or a tiny drag keeps waiting for a real one.
        guard let selection, RegionGeometry.isLargeEnough(selection) else {
            drag = nil
            selectionChanged()
            return
        }
        onFinish?(RegionPicker.Pick(displayID: snapshot.displayID, rect: selection, purpose: session.purpose))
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
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        let x = step * snapshot.frame.width / snapshot.pixelSize.width
        let y = step * snapshot.frame.height / snapshot.pixelSize.height
        switch event.keyCode {
        case 123: drag?.nudge(dx: -x, dy: 0, moving: moving)
        case 124: drag?.nudge(dx: x, dy: 0, moving: moving)
        case 125: drag?.nudge(dx: 0, dy: y, moving: moving)
        case 126: drag?.nudge(dx: 0, dy: -y, moving: moving)
        default: return
        }
        if lens != nil { setLens(activeCorner) }
        selectionChanged()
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
    /// A normal fixture window, never a screen-level overlay, and no display capture.
    static func preview(withSelection: Bool, purpose: ImagePurpose = .translate) -> NSWindow? {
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
        return window
    }
}

private extension RegionView {
    func previewSelection() {
        drag = RegionDrag(start: CGPoint(x: 22, y: 94), display: snapshot.frame)
        drag?.update(to: CGPoint(x: 518, y: 206), moving: false)
        setLens(activeCorner)
        selectionChanged()
    }
}
#endif
