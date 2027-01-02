import AppKit
import GlossaCore
import SwiftUI

struct ClipPictureZoom: Equatable {
    var turn = 0
    var action = ImageTranslation.Zoom.fit
}

struct ClipPictureScale: Equatable {
    // WHY: 100% puts one pixel of the picture on one pixel of the screen, as in the image window.
    var percent = 100
    var isFitted = true
    var isLargest = false
    var wantsDetail = false
}

// WHY: The document has the recorded size in pixels, so neither the thumbnail nor a sharper decode that replaces it moves what is on screen.
final class ClipPictureScroll: NSScrollView {
    private static let most: CGFloat = 8
    let picture = ClipPictureView(frame: .zero)
    var changed: ((ClipPictureScale) -> Void)?
    private var reported: ClipPictureScale?
    private var shown: AnyHashable?
    private var turn: Int
    private var fit: CGFloat = 1
    private var isFitted = true
    private var isArranging = false
    private var arranged: (size: CGSize, backing: CGFloat) = (.zero, 0)
    private var backing: CGFloat { window?.backingScaleFactor ?? 2 }

    init(turn: Int) {
        self.turn = turn
        super.init(frame: .zero)
        contentView = CenteringClipView()
        drawsBackground = false
        borderType = .noBorder
        automaticallyAdjustsContentInsets = false
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        usesPredominantAxisScrolling = false
        allowsMagnification = true
        documentView = picture
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: contentView)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect], owner: self))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // WHY: Never larger than one point for each pixel. A small icon blown up to the pane would only be a blur.
    static func fit(_ size: CGSize, in pane: CGSize) -> CGFloat {
        let space = 2 * ClipPanelStyle.inset
        return max(min((pane.width - space) / max(size.width, 1), (pane.height - space) / max(size.height, 1), 1), 0.001)
    }

    func show(_ image: CGImage?, size: CGSize, of id: AnyHashable) {
        picture.image = image
        picture.needsDisplay = true
        if shown != id || picture.frame.size != size {
            shown = id
            // WHY: The new size moves the clip while the old zoom still holds. Measured then, the picture would count as zoomed in.
            isArranging = true
            picture.setFrameSize(size)
            (isArranging, isFitted) = (false, true)
            arrange()
        } else {
            moved()
        }
    }

    func turn(to zoom: ClipPictureZoom) {
        guard zoom.turn != turn else { return }
        turn = zoom.turn
        switch zoom.action {
        case .larger: self.zoom(to: magnification * 1.25)
        case .smaller: self.zoom(to: magnification * 0.8)
        case .fit: self.zoom(to: fit)
        }
    }

    func toggle(at point: NSPoint) {
        let full = 1 / backing
        zoom(to: !isFitted ? fit : full > fit * 1.2 ? full : fit * 2, around: point)
    }

    private func zoom(to scale: CGFloat, around point: NSPoint? = nil) {
        let seen = contentView.bounds
        setMagnification(min(max(scale, minMagnification), maxMagnification), centeredAt: point ?? NSPoint(x: seen.midX, y: seen.midY))
        moved()
    }

    override func layout() {
        super.layout()
        // WHY: A pinch may stretch past the limits and spring back. Arranged at every step of it, the picture would be held at the limit and tremble.
        if arranged != (bounds.size, backing) { arrange() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    private func arrange() {
        guard bounds.width > 0, bounds.height > 0, picture.frame.width > 0, !isArranging else { return }
        isArranging = true
        arranged = (bounds.size, backing)
        fit = Self.fit(picture.frame.size, in: bounds.size)
        (minMagnification, maxMagnification) = (fit, max(fit, Self.most / backing))
        let wanted = isFitted ? fit : min(max(magnification, fit), maxMagnification)
        if abs(magnification - wanted) > wanted * 0.0001 { magnification = wanted }
        isArranging = false
        moved()
    }

    @objc private func moved() {
        guard !isArranging else { return }
        let scale = magnification
        isFitted = scale <= fit * 1.001
        picture.scale = scale
        let sharp = picture.image.map { CGFloat($0.width) / max(picture.frame.width, 1) } ?? 1
        let now = ClipPictureScale(percent: Int((scale * backing * 100).rounded()), isFitted: isFitted, isLargest: scale >= maxMagnification * 0.999,
                                   wantsDetail: !isFitted && sharp < 1 && scale * backing > sharp * 1.05)
        guard now != reported else { return }
        reported = now
        DispatchQueue.main.async { [weak self] in if let self, window != nil, let reported { changed?(reported) } }
    }

    // WHY: A wheel zooms as it does on a pin. Two fingers on a trackpad move the picture, and with Command they zoom it.
    override func scrollWheel(with event: NSEvent) {
        let keys = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard keys == .command || (keys.isEmpty && !event.hasPreciseScrollingDeltas) else { return super.scrollWheel(with: event) }
        if case .zoom(let factor) = PinWheel.decide(delta: event.scrollingDeltaY, isPrecise: event.hasPreciseScrollingDeltas,
                                                    isInverted: event.isDirectionInvertedFromDevice, isCoasting: !event.momentumPhase.isEmpty, flags: []) {
            zoom(to: magnification * factor, around: picture.convert(event.locationInWindow, from: nil))
        }
    }

    override func smartMagnify(with event: NSEvent) { toggle(at: picture.convert(event.locationInWindow, from: nil)) }

    // WHY: By the grabbed point of the picture, not by the way the hand went, so a wheel or key used during the drag cannot tear it loose.
    func bring(_ point: NSPoint, to place: NSPoint) {
        let target = contentView.bounds.offsetBy(dx: point.x - place.x, dy: point.y - place.y)
        contentView.scroll(to: contentView.constrainBoundsRect(target).origin)
        reflectScrolledClipView(contentView)
    }

    var canPan: Bool { !isFitted }

    // WHY: Cursor rects only count in the active app, which Keyling is not here. Where a menu or the window's edge lies on top, the cursor is theirs.
    func point(_ event: NSEvent) {
        guard let root = window?.contentView, root.hitTest(root.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow) === picture else { return }
        (canPan ? NSCursor.openHand : .arrow).set()
    }

    override func cursorUpdate(with event: NSEvent) { point(event) }
    override func mouseMoved(with event: NSEvent) { point(event) }
    override func mouseEntered(with event: NSEvent) { point(event) }
    override func mouseExited(with event: NSEvent) { NSCursor.arrow.set() }
}

final class ClipPictureView: NSView {
    var image: CGImage?
    var scale: CGFloat = 1 { didSet { if scale != oldValue { needsDisplay = true } } }
    private var grab: NSPoint?
    private var pane: ClipPictureScroll? { enclosingScrollView as? ClipPictureScroll }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // WHY: The layer grows with the zoom. Divided by it, corner and border keep their size on screen.
    override func updateLayer() {
        guard let layer else { return }
        layer.contents = image
        layer.contentsGravity = .resize
        layer.minificationFilter = .trilinear
        layer.backgroundColor = NSColor(Theme.muted).cgColor
        layer.borderColor = Theme.nsBorder.cgColor
        layer.borderWidth = 1 / scale
        layer.cornerRadius = Theme.Radius.md / scale
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
    }

    override func mouseDown(with event: NSEvent) {
        // WHY: A field that still has the keyboard keeps its cursor, and an input method its unfinished word.
        if let panel = window as? ClipPanelWindow, panel.field?.currentEditor() == nil { panel.returnToField() }
        guard let pane else { return }
        let place = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2 {
            pane.toggle(at: place)
            return pane.point(event)
        }
        guard pane.canPan else { return }
        grab = place
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pane, let grab else { return }
        pane.bring(grab, to: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        if grab != nil { pane?.point(event) }
        grab = nil
    }
}

struct ClipPicture: NSViewRepresentable {
    let theme = Theme.current
    let id: AnyHashable
    let image: CGImage?
    let size: CGSize
    let label: String
    let zoom: ClipPictureZoom
    let changed: (ClipPictureScale) -> Void

    func makeNSView(context: Context) -> ClipPictureScroll { ClipPictureScroll(turn: zoom.turn) }

    func updateNSView(_ view: ClipPictureScroll, context: Context) {
        view.changed = changed
        view.picture.setAccessibilityLabel(label)
        view.show(image, size: size, of: id)
        view.turn(to: zoom)
    }
}

struct ClipPictureControls: View {
    let model: ClipPanelModel
    let scale: ClipPictureScale

    var body: some View {
        HStack(spacing: 2) {
            IconAction(UIStrings.Image.zoomOut + "  ⌘−", "minus.magnifyingglass", size: 24) { model.perform(.zoom(.smaller)) }.disabled(scale.isFitted)
            Button { model.perform(.zoom(.fit)) } label: {
                Text(verbatim: "\(scale.percent)%").font(.system(size: Theme.FontSize.sm, weight: .medium).monospacedDigit()).frame(width: 42, height: 24)
            }
            .buttonStyle(ToolButtonStyle())
            .disabled(scale.isFitted)
            .help(UIStrings.Image.fit + "  ⌘0")
            .accessibilityLabel(UIStrings.Image.fit)
            .accessibilityValue("\(scale.percent)%")
            IconAction(UIStrings.Image.zoomIn + "  ⌘+", "plus.magnifyingglass", size: 24) { model.perform(.zoom(.larger)) }.disabled(scale.isLargest)
        }
        .fixedSize()
    }
}
