import AppKit
import GlossaCanvas
import GlossaCore
import SwiftUI

final class PinView: NSView {
    private let pin: PinModel
    private var textHost: PinTextHost?
    private weak var editorView: NSView?
    private let input: PinInput
    private let marks = PinWordMarks()
    private var pressesWords = false
    private var drag: (mouse: CGPoint, start: CGPoint, hasMoved: Bool)?
    private var cornerDrag: (corner: PinCorner, mouse: CGPoint, start: PinGeometry, hasMoved: Bool)?
    private var lockedPress: CGPoint?
    private var wasLocked: Bool
    private(set) var note: String? { didSet { if oldValue != note { needsDisplay = true } } }
    private var noteSymbol: String?
    private var isMovingFast = false
    private var noteExpiry: Task<Void, Never>?
    var isActive = false { didSet { if oldValue != isActive { needsDisplay = true } } }

    init(pin: PinModel, input: PinInput) {
        self.pin = pin
        self.input = input
        wasLocked = pin.isLocked
        super.init(frame: .zero)
        marks.autoresizingMask = [.width, .height]
        addSubview(marks)
        layerContentsRedrawPolicy = .duringViewResize
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var insets = PinCardInsets.zero { didSet { if oldValue != insets { sync() } } }

    var card: CGRect { insets.card(in: bounds.insetBy(dx: PinPanel.border, dy: PinPanel.border)) }

    // WHY: Measured from the card as it is now, not where it is going, so the picture grows and shrinks together with an animated window.
    private var picture: (origin: CGPoint, scale: CGFloat) {
        let card = card, full = pin.geometry.fullSize
        guard full.width > 0, full.height > 0 else { return (card.origin, 1) }
        // WHY: Window frames round to whole pixels. Scaling by such a fraction would blur a picture shown at its own size.
        if !pin.geometry.placement.isThumbnail, abs(card.width - full.width) < 4, abs(card.height - full.height) < 4 { return (card.origin, 1) }
        let scale = min(card.width / full.width, card.height / full.height)
        return (CGPoint(x: card.midX - full.width * scale / 2, y: card.midY - full.height * scale / 2), scale)
    }

    private var isSettled: Bool {
        let target = pin.geometry.frame.size
        return abs(card.width - target.width) < 4 && abs(card.height - target.height) < 4
    }

    func sync() {
        setAccessibilityLabel(pin.title)
        if wasLocked != pin.isLocked {
            wasLocked = pin.isLocked
            if pin.isLocked {
                // WHY: Engaging lock mid-gesture stops window movement and corner zoom immediately while leaving text selection live.
                if drag != nil || cornerDrag != nil { (drag, cornerDrag, isMovingFast) = (nil, nil, false) }
                showLock()
            } else if note == Self.lockedText {
                noteExpiry?.cancel()
                noteSymbol = nil
                note = nil
            }
        }
        syncText()
        syncEditor()
        syncWords()
        needsDisplay = true
    }

    func syncWords() {
        let picture = picture, full = pin.geometry.fullSize
        marks.rects = pin.words.rects(in: CGRect(origin: picture.origin, size: CGSize(width: full.width * picture.scale, height: full.height * picture.scale)))
        updateCursor(input.flags())
    }

    private func syncText() {
        guard pin.reading.showsText || !pin.pieces.isEmpty, !pin.showsOriginal, !pin.geometry.placement.isThumbnail else {
            textHost?.removeFromSuperview()
            textHost = nil
            pin.selectedText = { "" }
            pin.selectAllText = {}
            return
        }
        let pane: SelectableTextLayer.Pane = pin.translation == nil ? .original : .translated
        if textHost?.textLayer.pane != pane {
            textHost?.removeFromSuperview()
            let host = PinTextHost(pane: pane)
            addSubview(host)
            textHost = host
            pin.selectedText = { [weak host] in host?.textLayer.selectedText ?? "" }
            pin.selectAllText = { [weak host] in host?.textLayer.selectAll(nil) }
        }
        let pixels = pin.pixelSize
        textHost?.place(CGRect(origin: card.origin, size: pin.geometry.fullSize), pixels: pixels)
        textHost?.textLayer.applyTheme(Theme.current)
        textHost?.textLayer.show(pin.pieces)
    }

    private func syncEditor() {
        guard pin.isEditing, let editor = pin.editor else {
            guard let editorView else { return }
            editorView.removeFromSuperview()
            self.editorView = nil
            window?.makeFirstResponder(self)
            return
        }
        if editorView !== editor.view {
            addSubview(editor.view)
            editorView = editor.view
            window?.makeFirstResponder(editor.view.acceptsFirstResponder ? editor.view : self)
        }
        // WHY: One unit in the editor is one document point at every zoom, so new ink lands where the pointer is.
        editor.view.frame = CGRect(origin: card.origin, size: pin.geometry.fullSize)
        editor.view.setBoundsSize(pin.home.size)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let unit = context.convertToDeviceSpace(CGSize(width: 1, height: 0))
        let scale = unit == .zero ? (window?.backingScaleFactor ?? 2) : hypot(unit.width, unit.height)
        let quality = quality(scale: scale)
        let geometry = pin.geometry, picture = picture
        let radius = pin.artwork.isCard ? PinArtwork.cardRadius * min(geometry.placement.zoom * picture.scale, 1) : 0
        context.saveGState()
        if radius > 0 { NSBezierPath(roundedRect: card, xRadius: radius, yRadius: radius).addClip() } else { context.clip(to: card) }
        // WHY: Only a strip that is thinner than its card leaves room beside it. A see-through picture keeps showing what is behind it.
        if max(card.width - geometry.fullSize.width * picture.scale, card.height - geometry.fullSize.height * picture.scale) > 1 {
            Theme.nsCard.setFill()
            card.fill()
        }
        context.translateBy(x: picture.origin.x, y: picture.origin.y)
        context.scaleBy(x: picture.scale, y: picture.scale)
        if let translated = pin.translatedImage {
            PinArtwork.draw(translated, in: CGRect(origin: .zero, size: geometry.fullSize), context: context, quality: quality)
        } else {
            context.concatenate(geometry.contentToFull)
            pin.artwork.draw(in: CGRect(origin: .zero, size: geometry.content), context: context, quality: quality)
            // WHY: The editor draws the ink while it is open. Drawing it here too would darken a highlighter.
            if !pin.isEditing, !pin.item.document.nodes.isEmpty, let base = pin.base {
                context.translateBy(x: -pin.home.minX, y: -pin.home.minY)
                pin.services.renderer.draw(pin.item.document, over: base, frame: pin.home, in: context)
            }
        }
        context.restoreGState()
        drawBorder(radius: radius, in: context)
        if pin.passesClicksThrough {
            drawClickThroughPill(scale: scale)
        } else if let note {
            let symbol = noteSymbol.flatMap { pillSize(note, hasSymbol: true).width <= card.width ? $0 : nil }
            drawPill(note, symbol: symbol, at: .topLeft, scale: scale)
        }
    }

    // WHY: Smooth scaling costs tens of milliseconds on a full-screen capture. Use it once the zoom has settled.
    private func quality(scale: CGFloat) -> CGInterpolationQuality {
        let shown = pin.geometry.placement.zoom * picture.scale * pin.home.width * scale
        if case .image(let image) = pin.artwork.content, abs(shown - CGFloat(image.width)) < 0.5 { return .none }
        return isMovingFast || !isSettled ? .low : .high
    }

    private func roundedPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
        let clamped = min(max(radius, 0), rect.width / 2, rect.height / 2)
        guard clamped > 0 else { return CGPath(rect: rect, transform: nil) }
        return CGPath(roundedRect: rect, cornerWidth: clamped, cornerHeight: clamped, transform: nil)
    }

    private func drawBorder(radius: CGFloat, in context: CGContext) {
        let width = Theme.Pin.rimWidth
        guard card.width > 0, card.height > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        // WHY: The border runs outside the card. With the card's own radius, light would show between the two at each corner.
        if pin.isEditing {
            let innerRect = card.insetBy(dx: -width / 2, dy: -width / 2)
            Theme.Pin.editingInner.setStroke()
            context.setLineWidth(width)
            context.addPath(roundedPath(innerRect, radius: radius > 0 ? radius + width / 2 : 0))
            context.strokePath()

            let outerRect = card.insetBy(dx: -width * 1.5, dy: -width * 1.5)
            Theme.Pin.editingOuter.setStroke()
            context.setLineWidth(width)
            context.addPath(roundedPath(outerRect, radius: radius > 0 ? radius + width * 1.5 : 0))
            context.strokePath()
            return
        }
        let isFlush = pin.geometry.placement.isFlushRim
        if radius > 0, !isFlush, card.width > width * 2, card.height > width * 2,
           let space = CGColorSpace(name: CGColorSpace.sRGB),
           let gradient = CGGradient(colorsSpace: space,
                                     colors: [Theme.Pin.cardSpecular.cgColor, Theme.Pin.cardSpecularBottom.cgColor] as CFArray,
                                     locations: [0, 1]) {
            let innerRect = card.insetBy(dx: width / 2, dy: width / 2)
            let stroke = roundedPath(innerRect, radius: max(0, radius - width / 2))
                .copy(strokingWithWidth: width, lineCap: .butt, lineJoin: .round, miterLimit: 10)
            context.saveGState()
            context.addPath(stroke)
            context.clip()
            context.drawLinearGradient(gradient, start: CGPoint(x: card.midX, y: card.minY),
                                       end: CGPoint(x: card.midX, y: card.maxY),
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            context.restoreGState()
        }
        let outerRect = card.insetBy(dx: -width / 2, dy: -width / 2)
        (isFlush ? Theme.Pin.flushRim : Theme.Pin.outerRim).setStroke()
        context.setLineWidth(width)
        context.addPath(roundedPath(outerRect, radius: radius > 0 ? radius + width / 2 : 0))
        context.strokePath()
    }

    private enum Corner { case topLeft, bottom }

    private func drawClickThroughPill(scale: CGFloat) {
        let name = UIStrings.text("Clicks pass through", "鼠标穿透中")
        let options = [name + " · " + UIStrings.text("undo from the Keyling menu", "可在 Keyling 菜单恢复"), name, ""]
        let text = options.first { pillSize($0, hasSymbol: true).width + 16 <= card.width } ?? ""
        drawPill(text, symbol: "cursorarrow.slash", at: .bottom, scale: scale)
    }

    private var pillAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.monospacedDigitSystemFont(ofSize: Theme.FontSize.xs, weight: .medium), .foregroundColor: Theme.HUD.nsForeground]
    }

    private func pillSize(_ text: String, hasSymbol: Bool) -> CGSize {
        let size = (text as NSString).size(withAttributes: pillAttributes)
        return CGSize(width: (size.width + (hasSymbol ? (text.isEmpty ? 14 : 18) : 0) + 16).rounded(.up), height: 22)
    }

    private func drawPill(_ text: String, symbol: String?, at corner: Corner, scale: CGFloat) {
        let size = pillSize(text, hasSymbol: symbol != nil)
        guard size.width <= card.width, size.height <= card.height else { return }
        let gap = min(8, (card.height - size.height) / 2, (card.width - size.width) / 2)
        let frame = switch corner {
        case .topLeft: CGRect(origin: CGPoint(x: card.minX + gap, y: card.minY + gap), size: size)
        case .bottom: CGRect(origin: CGPoint(x: (card.midX - size.width / 2).rounded(), y: card.maxY - gap - size.height), size: size)
        }
        HUDSurface<EmptyView>.drawBezel(in: frame, radius: Theme.HUD.Radius.badge, scale: scale)
        var x = frame.minX + 8
        if let symbol, let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: Theme.FontSize.xs, weight: .medium).applying(.init(paletteColors: [Theme.HUD.nsForeground]))) {
            icon.draw(in: CGRect(x: x + (14 - icon.size.width) / 2, y: frame.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height),
                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            x += 18
        }
        let height = (text as NSString).size(withAttributes: pillAttributes).height
        (text as NSString).draw(at: CGPoint(x: x, y: frame.midY - height / 2), withAttributes: pillAttributes)
    }

    static var lockedText: String { UIStrings.text("Locked", "已锁定") }

    func showLock() { show(Self.lockedText, symbol: "lock.fill") }

    func showZoom() { show("\(Int((pin.geometry.placement.zoom * 100).rounded()))%") }

    func showOpacity() {
        show(UIStrings.text("Opacity ", "不透明度 ") + "\(Int((pin.geometry.placement.opacity * 100).rounded()))%")
    }

    func show(_ text: String, symbol: String? = nil) {
        noteSymbol = symbol
        note = text
        noteExpiry?.cancel()
        noteExpiry = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(150))
                self?.isMovingFast = false
                self?.needsDisplay = true
                try await Task.sleep(for: .milliseconds(750))
                self?.noteSymbol = nil
                self?.note = nil
            } catch {}
        }
    }

    // WHY: The window moves while events are queued, so their window coordinates are already stale. Screen coordinates are not.
    private var pointer: CGPoint { input.pointer() }

    private var canResizeCorners: Bool {
        !pin.isEditing && !pin.isLocked && !pin.geometry.placement.isThumbnail && !pin.passesClicksThrough
    }

    // WHY: The one place that decides the cursor over the picture. Views on top of it, such as ink or the text layer, choose their own.
    enum Pointing: Equatable { case arrow, words, move, moving, sample, resize(PinCorner) }

    func pointing(at point: CGPoint, _ flags: NSEvent.ModifierFlags) -> Pointing {
        if let cornerDrag { return .resize(cornerDrag.corner) }
        if drag?.hasMoved == true { return .moving }
        if pressesWords { return .words }
        if (window as? PinPanel)?.showsLens == true { return .sample }
        if canResizeCorners, let corner = pin.geometry.corner(at: point) { return .resize(corner) }
        // WHY: Command turns words back into something to grab, so a pin full of text can still be moved.
        guard pin.words.covers(point) else { return .arrow }
        return flags.contains(.command) ? (pin.isLocked ? .arrow : .move) : .words
    }

    func updateCursor(_ flags: NSEvent.ModifierFlags) {
        guard let window, window.isVisible, input.isOnTop(window) else { return }
        let place = window.mouseLocationOutsideOfEventStream
        guard cornerDrag != nil || drag != nil || pressesWords || hitTest(superview?.convert(place, from: nil) ?? place) === self else { return }
        switch pointing(at: pointer, flags) {
        case .arrow: NSCursor.arrow.set()
        case .words: NSCursor.iBeam.set()
        case .move: NSCursor.openHand.set()
        case .moving: NSCursor.closedHand.set()
        case .sample: NSCursor.crosshair.set()
        case .resize(let corner): NSCursor.frameResize(position: corner.cursorPosition, directions: .all).set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        let point = pointer
        if canResizeCorners, (window as? PinPanel)?.showsLens != true, let corner = pin.geometry.corner(at: point) {
            (pressesWords, drag, lockedPress) = (false, nil, nil)
            cornerDrag = (corner, point, pin.geometry, false)
            updateCursor(event.modifierFlags)
            return
        }
        cornerDrag = nil
        pressesWords = pin.words.press(at: point, flags: event.modifierFlags)
        if pressesWords {
            (drag, lockedPress) = (nil, nil)
        } else if pin.isLocked {
            drag = nil
            lockedPress = point
        } else {
            lockedPress = nil
            drag = (point, pin.geometry.placement.center, false)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if var cornerDrag {
            guard canResizeCorners else {
                let locked = pin.isLocked
                (self.cornerDrag, isMovingFast) = (nil, false)
                if locked { showLock() }
                updateCursor(event.modifierFlags)
                return
            }
            let point = pointer, dx = point.x - cornerDrag.mouse.x, dy = point.y - cornerDrag.mouse.y
            guard cornerDrag.hasMoved || hypot(dx, dy) > 1 else { return }
            cornerDrag.hasMoved = true
            self.cornerDrag = cornerDrag
            isMovingFast = true
            var resized = cornerDrag.start
            resized.resize(cornerDrag.corner, from: cornerDrag.mouse, to: point)
            // WHY: Copy only the computed zoom and center so flags toggled mid-drag (such as B or L) are never overwritten.
            pin.change {
                $0.placement.zoom = resized.placement.zoom
                $0.placement.center = resized.placement.center
            }
            showZoom()
            updateCursor(event.modifierFlags)
            return
        }
        if pressesWords { return pin.words.drag(to: pointer) }
        if pin.isLocked, drag != nil {
            drag = nil
            showLock()
            updateCursor(event.modifierFlags)
            return
        }
        if let start = lockedPress {
            if hypot(pointer.x - start.x, pointer.y - start.y) > 3 {
                lockedPress = nil
                showLock()
            }
            return
        }
        guard var drag else { return }
        let point = pointer, dx = point.x - drag.mouse.x, dy = point.y - drag.mouse.y
        guard drag.hasMoved || hypot(dx, dy) > 3 else { return }
        if !drag.hasMoved {
            drag.hasMoved = true
            self.drag = drag
            updateCursor(event.modifierFlags)
        }
        let snaps = event.modifierFlags.contains(.shift)
        let screens = snaps ? pin.host?.screens ?? [] : [], siblings = snaps ? pin.host?.otherFrames(excluding: pin) ?? [] : []
        pin.change {
            // WHY: Whole points only move the window. Anything finer would redraw the picture on every step.
            $0.placement.center = CGPoint(x: drag.start.x + dx.rounded(), y: drag.start.y + dy.rounded())
            guard snaps else { return }
            let shift = $0.snap(to: screens, siblings: siblings)
            $0.move(dx: shift.dx, dy: shift.dy)
        }
    }

    override func mouseUp(with event: NSEvent) {
        let resized = cornerDrag?.hasMoved == true
        let hasMoved = drag?.hasMoved == true, startedOnWords = pressesWords, tookWords = pressesWords && pin.words.release(at: pointer)
        (cornerDrag, lockedPress, drag, pressesWords) = (nil, nil, nil, false)
        defer { updateCursor(event.modifierFlags) }
        if resized {
            isMovingFast = false
            needsDisplay = true
            return
        }
        guard !hasMoved, !tookWords else { return }
        pin.words.clear()
        // WHY: While annotating, a quick double-click beside the ink must not close the work.
        guard event.clickCount == 2, !pin.isEditing else { return }
        if event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]), pin.words.selectWord(at: pointer) || startedOnWords { return }
        guard !pin.isLocked else {
            showLock()
            return
        }
        if event.modifierFlags.contains(.shift) {
            pin.perform(.thumbnail, at: pointer)
        } else if pin.services.preferences().doubleClickClosesPin, !pin.reading.showsText {
            pin.perform(.close)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if pin.isEditing, pin.editor?.stepBack() == true { return }
        super.rightMouseDown(with: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2, !pin.isEditing else { return super.otherMouseDown(with: event) }
        guard !pin.isLocked else {
            showLock()
            return
        }
        pin.perform(.reset, at: pointer)
        showZoom()
    }

    override func scrollWheel(with event: NSEvent) {
        // WHY: With a tool in hand the wheel sets its width.
        if pin.isEditing, pin.editor?.hasTool == true, event.modifierFlags.isDisjoint(with: [.command, .control]) { return }
        let wheel = PinWheel.decide(delta: event.scrollingDeltaY, isPrecise: event.hasPreciseScrollingDeltas,
                                    isInverted: event.isDirectionInvertedFromDevice, isCoasting: !event.momentumPhase.isEmpty, flags: event.modifierFlags)
        guard wheel != .ignore else { return }
        guard !pin.isLocked else {
            showLock()
            return
        }
        switch wheel {
        case .ignore: break
        case .zoom(let factor): zoom(by: factor)
        case .opacity(let step):
            pin.perform(.fade(step))
            showOpacity()
        }
    }

    override func magnify(with event: NSEvent) {
        guard !pin.isLocked else {
            showLock()
            return
        }
        zoom(by: 1 + event.magnification)
    }

    private func zoom(by factor: CGFloat) {
        guard !pin.geometry.placement.isThumbnail, !pin.isLocked else { return }
        isMovingFast = true
        let point = pointer
        pin.change { $0.zoom(by: factor, around: point) }
        showZoom()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        (window as? PinPanel)?.pointerEntered(event.modifierFlags)
        updateCursor(event.modifierFlags)
    }

    override func mouseMoved(with event: NSEvent) {
        (window as? PinPanel)?.pointerMoved(event.modifierFlags)
        updateCursor(event.modifierFlags)
    }

    override func mouseExited(with event: NSEvent) {
        (window as? PinPanel)?.pointerLeft()
        if cornerDrag == nil, drag == nil, !pressesWords { NSCursor.arrow.set() }
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor(event.modifierFlags) }
}

// WHY: Its own light view. Marking one more letter must not redraw a full-screen capture.
private final class PinWordMarks: NSView {
    var rects: [CGRect] = [] { didSet { if oldValue != rects { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(Theme.ring).withAlphaComponent(0.35).setFill()
        rects.forEach { $0.fill(using: .sourceOver) }
    }
}

// WHY: The text layer covers the whole pin. Only its words take the mouse, so the rest still drags the pin.
private final class PinTextHost: NSView {
    let textLayer: SelectableTextLayer

    init(pane: SelectableTextLayer.Pane) {
        textLayer = SelectableTextLayer(frame: .zero, pixelSize: CGSize(width: 1, height: 1), pane: pane)
        super.init(frame: .zero)
        textLayer.clickSelectsWord = pane == .original
        addSubview(textLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    func place(_ frame: CGRect, pixels: CGSize) {
        self.frame = frame
        textLayer.frame = bounds
        textLayer.setBoundsSize(pixels)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview, let hit = super.hitTest(point) else { return nil }
        let pixel = textLayer.convert(point, from: superview)
        return textLayer.pieces.contains { $0.rect.insetBy(dx: -$0.rect.height / 3, dy: -$0.rect.height / 4).contains(pixel) } ? hit : nil
    }
}
