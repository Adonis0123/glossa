import AppKit
import GlossaCanvas
import GlossaCore
import SwiftUI

// WHY: Shows only the ink. The host draws the picture below it, so moving a pin never redraws the capture here.
final class AnnotateCanvas: NSView {
    weak var editor: AnnotateEditor?
    // WHY: This view's own share of the picture. Another display can have another scale.
    var source: EditorSource?
    private(set) var textView: DraftTextView?
    private weak var previousResponder: NSResponder?
    private var lastPoint: CGPoint?
    private var shiftMonitor: Any?
    private var scrolled: CGFloat = 0
    private var sendsToHost = false
    private var activeHandle: AnnotateHandle? { didSet { if oldValue != activeHandle { needsDisplay = true } } }

    private static let reach: CGFloat = 6, clickSlop: CGFloat = 3

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        setAccessibilityRole(.group)
        setAccessibilityLabel(UIStrings.text("Annotations", "标注"))
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect], owner: self))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    isolated deinit { stopWatchingShift() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Coordinates

    private var frameInDocument: CGRect { source?.frame ?? .zero }
    private var zoom: CGFloat {
        let width = frameInDocument.width
        return width > 0 && bounds.width > 0 ? bounds.width / width : 1
    }

    // WHY: A pin zooms by scaling this view's bounds. Handles and reach must keep their size on screen.
    private var screenPoint: CGFloat {
        let width = abs(convert(CGSize(width: 1, height: 1), to: nil).width)
        return width > 0 ? 1 / width : 1
    }

    private var reach: CGFloat { Self.reach * screenPoint / zoom }
    private var clickSlop: CGFloat { Self.clickSlop * screenPoint / zoom }

    private func document(_ point: CGPoint) -> CGPoint {
        CGPoint(x: frameInDocument.minX + point.x / zoom, y: frameInDocument.minY + point.y / zoom)
    }

    private func local(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - frameInDocument.minX) * zoom, y: (point.y - frameInDocument.minY) * zoom)
    }

    private func local(_ rect: CGRect) -> CGRect {
        CGRect(origin: local(rect.origin), size: CGSize(width: rect.width * zoom, height: rect.height * zoom))
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let editor, let source, let context = NSGraphicsContext.current?.cgContext, !frameInDocument.isEmpty else { return }
        context.saveGState()
        context.scaleBy(x: zoom, y: zoom)
        context.translateBy(x: -frameInDocument.minX, y: -frameInDocument.minY)
        editor.renderer.draw(editor.shown(on: self), over: source.image, frame: frameInDocument, in: context)
        context.restoreGState()
        if let textView {
            // WHY: Room for the tails of g, j, p, q and y. Only the frame grows, because moving the words would make them jump when typing ends.
            let box = textView.frame.insetBy(dx: -6 * screenPoint, dy: -5 * screenPoint)
            if notePlace != nil {
                NSColor(cgColor: editor.model.color.annotateCGColor)?.setFill()
                rounded(box).fill()
            } else {
                backdrop(box, for: editor.model.color)
            }
            outline(box)
        }
        if let node = editor.model.selected { drawSelection(node) }
    }

    // WHY: The renderer puts a halo around finished words. A text view cannot, so the box behind it separates ink from picture meanwhile.
    private func backdrop(_ rect: CGRect, for ink: InkColor) {
        (ink.needsDarkBackdrop ? Theme.Overlay.pillFill : Theme.Overlay.lightFill).setFill()
        rounded(rect).fill()
    }

    private func rounded(_ rect: CGRect) -> NSBezierPath {
        let radius = min(Theme.Radius.sm * screenPoint, rect.width / 2, rect.height / 2)
        return NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    }

    private func outline(_ rect: CGRect) {
        let unit = screenPoint, path = rounded(rect)
        // WHY: The picture can have any colour. A white line in a dark casing stays visible on all of them and tints none.
        Theme.Overlay.reticleOuter.setStroke()
        path.lineWidth = 2 * unit
        path.stroke()
        Theme.Overlay.reticleInner.setStroke()
        path.lineWidth = unit
        path.stroke()
    }

    private func drawSelection(_ node: AnnotationNode) {
        let box = local(node.annotateBox)
        switch node.shape {
        // WHY: An outline on these would lie exactly on the ink and hide the colour just chosen. The handles are enough.
        case .rectangle, .spotlight(.rectangle, _), .line, .curve, .dimension, .redact(.rect, _), .erase: break
        case .ellipse, .spotlight(.ellipse, _), .pencil, .highlighter, .redact(.brush, _): outline(box)
        case .text, .counter: outline(box.insetBy(dx: -3 * screenPoint, dy: -3 * screenPoint))
        }
        for handle in node.annotateHandles(minimumSide: reach * 5) {
            drawKnob(at: local(handle.point), isActive: handle.handle == activeHandle)
        }
    }

    private func drawKnob(at center: CGPoint, isActive: Bool) {
        typealias Style = Theme.Overlay
        func circle(_ side: CGFloat) -> NSBezierPath {
            let side = side * screenPoint
            return NSBezierPath(ovalIn: CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side))
        }
        let size = isActive ? Style.handleActiveSize : Style.handleSize
        NSGraphicsContext.saveGraphicsState()
        // WHY: AppKit measures shadows in screen points whatever this view's zoom, which is what a knob of fixed size needs.
        let shadow = NSShadow()
        shadow.shadowColor = Style.handleShadowColor
        shadow.shadowBlurRadius = Style.handleShadowRadius
        shadow.shadowOffset = CGSize(width: 0, height: -Style.handleShadowY)
        shadow.set()
        Style.handleFill.setFill()
        circle(size).fill()
        NSGraphicsContext.restoreGraphicsState()
        if isActive {
            let ring = circle(size - 2 * Style.handleCasingWidth - Style.handleActiveRingWidth)
            Style.handleActiveRing.setStroke()
            ring.lineWidth = Style.handleActiveRingWidth * screenPoint
            ring.stroke()
        }
        let casing = circle(size - Style.handleCasingWidth)
        Style.handleCasing.setStroke()
        casing.lineWidth = Style.handleCasingWidth * screenPoint
        casing.stroke()
    }

    // MARK: Pointer

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let editor, !editor.model.isPickingColor, let found = super.hitTest(point) else { return nil }
        // WHY: Empty space belongs to the host while no tool is armed, so a drag there still moves the pin or the area.
        if editor.hasTool || editor.isEditingText || editor.model.selection != nil || found !== self { return found }
        return editor.model.hit(document(convert(point, from: superview)), tolerance: reach) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        guard let editor else { return super.mouseDown(with: event) }
        sendsToHost = false
        lastPoint = nil
        // WHY: The click outside the text box only leaves it. Drawing at once would start a shape the user did not ask for.
        if editor.isEditingText { return editor.commitText() }
        let point = document(convert(event.locationInWindow, from: nil))
        if event.clickCount == 2, let node = editor.model.hit(point, tolerance: reach), editor.model.type(in: node.id) { return }
        guard editor.model.begin(at: point, tolerance: reach) else {
            sendsToHost = true
            return super.mouseDown(with: event)
        }
        lastPoint = point
        activeHandle = editor.model.handle(at: point, tolerance: reach)
        watchShift()
        editor.onPointer?(point)
    }

    override func mouseDragged(with event: NSEvent) {
        if sendsToHost { return super.mouseDragged(with: event) }
        guard lastPoint != nil else { return }
        let point = document(convert(event.locationInWindow, from: nil))
        lastPoint = point
        editor?.model.drag(to: point, constrained: event.modifierFlags.contains(.shift), tolerance: clickSlop)
        // WHY: Dragging a side past the other one turns the shape over, and then another knob lies under the pointer.
        if activeHandle != nil, let handle = editor?.model.handle(at: point, tolerance: reach) { activeHandle = handle }
        editor?.onPointer?(point)
    }

    override func mouseUp(with event: NSEvent) {
        if sendsToHost { return super.mouseUp(with: event) }
        guard lastPoint != nil else { return }
        lastPoint = nil
        stopWatchingShift()
        let point = document(convert(event.locationInWindow, from: nil))
        editor?.model.end(at: point, constrained: event.modifierFlags.contains(.shift), tolerance: clickSlop)
        editor?.onPointer?(point)
    }

    // WHY: Pressing Shift must straighten the shape at once, not only after the pointer moves again. The host keeps
    // the keyboard, because it handles Copy and Save only while it is the first responder. So this only listens.
    private func watchShift() {
        stopWatchingShift()
        shiftMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            if let self, let lastPoint {
                editor?.model.drag(to: lastPoint, constrained: event.modifierFlags.contains(.shift), tolerance: clickSlop)
            }
            return event
        }
    }

    private func stopWatchingShift() {
        if let shiftMonitor { NSEvent.removeMonitor(shiftMonitor) }
        shiftMonitor = nil
    }

    override func rightMouseDown(with event: NSEvent) {
        guard editor?.isEditingText == true else { return super.rightMouseDown(with: event) }
        editor?.commitText()
    }

    override func scrollWheel(with event: NSEvent) {
        guard let editor, editor.hasTool, event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else {
            return super.scrollWheel(with: event)
        }
        // WHY: A flick keeps scrolling after the fingers left. That would run the width to its limit.
        guard event.momentumPhase.isEmpty else { return }
        if event.phase == .began { scrolled = 0 }
        // WHY: A wheel notch reports about one line, a trackpad many small distances.
        scrolled += event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 12 : event.scrollingDeltaY.signum
        let steps = Int(scrolled)
        guard steps != 0 else { return }
        scrolled -= CGFloat(steps)
        editor.model.stepSize(steps, joining: true)
    }

    override func mouseMoved(with event: NSEvent) { showCursor(event) }
    override func cursorUpdate(with event: NSEvent) { showCursor(event) }
    override func mouseExited(with event: NSEvent) { if lastPoint == nil { activeHandle = nil } }

    // WHY: A key can arm a tool or remove a shape under a resting pointer. The cursor must not wait for the next move.
    func refreshCursor() {
        guard let window, window.isVisible, editor?.model.isDragging == false, let content = window.contentView else { return }
        let point = window.mouseLocationOutsideOfEventStream
        if content.hitTest(content.superview?.convert(point, from: nil) ?? point) === self { showCursor(at: point) }
    }

    private func showCursor(_ event: NSEvent) { showCursor(at: event.locationInWindow) }

    private func showCursor(at place: CGPoint) {
        guard let editor, !editor.isEditingText, !editor.model.isPickingColor else { return }
        let point = document(convert(place, from: nil)), tolerance = reach, model = editor.model
        activeHandle = model.handle(at: point, tolerance: tolerance)
        if let handle = activeHandle {
            cursor(for: handle).set()
        } else if let tool = model.tool {
            (tool == .text ? NSCursor.iBeam : .crosshair).set()
        } else if model.hit(point, tolerance: tolerance) != nil {
            NSCursor.openHand.set()
        } else if model.selection != nil {
            NSCursor.arrow.set()
        }
    }

    private func cursor(for handle: AnnotateHandle) -> NSCursor {
        guard case .box(let x, let y) = handle else { return .crosshair }
        let position: NSCursor.FrameResizePosition = switch (x, y) {
        case (-1, -1): .topLeft
        case (0, -1): .top
        case (1, -1): .topRight
        case (-1, 0): .left
        case (1, 0): .right
        case (-1, _): .bottomLeft
        case (0, _): .bottom
        default: .bottomRight
        }
        return .frameResize(position: position, directions: .all)
    }

    // MARK: Text

    override func layout() {
        super.layout()
        sync()
    }

    // WHY: Glossa is not active under its own panels, so no Edit menu would copy or undo the words being typed.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let textView, window?.firstResponder === textView, textView.handleTextCommand(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    // WHY: Escape inside the text view travels up the responder chain as this action.
    override func cancelOperation(_ sender: Any?) {
        if editor?.escape() != true { super.cancelOperation(sender) }
    }

    func sync() {
        needsDisplay = true
        guard let editor, editor.hostsText(self), let node = editor.model.typing?.node else { return closeText() }
        let text: String, size: CGFloat, ink: InkColor, place = notePlace
        if let place {
            (text, size, ink) = (node.note, place.fontSize, node.style.color.contrast)
        } else if case .text(let words, _, let fontSize) = node.shape {
            (text, size, ink) = (words, fontSize, node.style.color)
        } else { return closeText() }
        let view = textView ?? openText(text, label: place == nil ? UIStrings.text("Annotation text", "标注文字") : UIStrings.text("Note", "说明"))
        view.textContainer?.size.width = place.map { $0.width * zoom } ?? .greatestFiniteMagnitude
        // WHY: Changing the font under unfinished Pinyin would end the composition.
        if !view.hasMarkedText(), view.font?.pointSize != size * zoom {
            view.font = AnnotateGeometry.font(size: size * zoom)
            view.readingSize = size * zoom
        }
        if let color = NSColor(cgColor: ink.annotateCGColor), view.textColor != color {
            view.textColor = color
            view.insertionPointColor = color
        }
        fit(view)
    }

    private var notePlace: NotePlace? {
        guard let editor, let node = editor.model.typing?.node else { return nil }
        return Canvas.notePlace(of: node, in: editor.model.viewport)
    }

    private func fit(_ view: DraftTextView) {
        let place = notePlace
        let note = place.map { Canvas.noteSize(view.string, at: $0) }
        let size = note.map { CGSize(width: $0.width * zoom, height: $0.height * zoom) } ?? AnnotateGeometry.textSize(view.string, fontSize: view.readingSize)
        var origin: CGPoint
        if let place, let note {
            origin = local(place.origin(for: note))
            // WHY: In an area lower than the note, the line with the caret stays in view, because that is where the user types.
            if let viewport = editor?.model.viewport {
                origin.y = min(origin.y, local(CGPoint(x: viewport.minX, y: viewport.maxY)).y - (caretBottom(in: view) ?? size.height))
            }
        } else if case .text(_, let start, _)? = editor?.model.typing?.node.shape {
            origin = local(start)
        } else { return }
        // WHY: The caret needs room after the last letter, or typing would scroll the words inside their own box.
        view.frame = CGRect(origin: origin, size: CGSize(width: size.width + view.readingSize / 2, height: size.height))
        needsDisplay = true
    }

    private var lastSelection = NSRange(), selectsBackward = false

    // WHY: Nil at the end of the words, where the caret stands below the last finished line.
    private func caretBottom(in view: DraftTextView) -> CGFloat? {
        let range = view.selectedRange(), end = NSMaxRange(range)
        // WHY: AppKit does not tell which end of a selection moves. It is the first one when the other end stayed where it was.
        if range != lastSelection {
            selectsBackward = range.length > 0 && range.location != lastSelection.location && [lastSelection.location, NSMaxRange(lastSelection)].contains(end)
            lastSelection = range
        }
        let caret = selectsBackward ? range.location : end
        guard caret < view.string.utf16.count, let manager = view.layoutManager, let container = view.textContainer else { return nil }
        // WHY: Where a line wraps, one position ends a line and begins the next. Only the letter before it tells that the caret is at the end.
        // A selection carries no such sign, so its last letter counts, unless that is a line break.
        let isAtEnd = caret > 0 && !selectsBackward
            && (range.length > 0 ? (view.string as NSString).character(at: caret - 1) != 0x0A : view.selectionAffinity == .upstream)
        manager.ensureLayout(for: container)
        return manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: isAtEnd ? caret - 1 : caret), effectiveRange: nil).maxY
    }

    private func openText(_ text: String, label: String) -> DraftTextView {
        let view = DraftTextView()
        view.isRichText = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.size = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.setAccessibilityLabel(label)
        view.string = text
        view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        view.changed = { [weak self, weak view] _, _ in
            guard let self, let view else { return }
            fit(view)
            editor?.textChanged()
        }
        view.selectionChanged = { [weak self, weak view] _ in
            guard let self, let view, view === textView else { return }
            fit(view)
        }
        // WHY: Free text may have several lines, so Return breaks the line and Command-Return finishes it. A note beside a number is
        // one remark, so Return finishes it as in a chat box, and Shift-Return breaks the line.
        view.submit = { [weak self, weak view] in
            if self?.notePlace != nil || NSApp.currentEvent?.modifierFlags.contains(.command) == true {
                self?.editor?.commitText()
            } else {
                view?.insertText("\n", replacementRange: NSRange(location: NSNotFound, length: 0))
            }
        }
        textView = view
        addSubview(view)
        // WHY: A double-click on one display can open words that begin on the other. Typing needs the window that shows them.
        if let window, window.isVisible, !window.isKeyWindow, window.canBecomeKey { window.makeKey() }
        previousResponder = window?.firstResponder
        window?.makeFirstResponder(view)
        return view
    }

    private func closeText() {
        guard let view = textView else { return }
        textView = nil
        let hadFocus = window?.firstResponder === view
        view.removeFromSuperview()
        guard hadFocus, let window else { return }
        window.makeFirstResponder((previousResponder as? NSView)?.window === window ? previousResponder : nil)
    }
}

private extension CGFloat {
    var signum: CGFloat { self > 0 ? 1 : self < 0 ? -1 : 0 }
}
