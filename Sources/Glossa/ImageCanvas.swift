import AppKit
import GlossaCore
import SwiftUI

struct SideBySideImages: NSViewRepresentable {
    let theme = Theme.current
    let translation: ImageTranslation

    /// Image size in points: pixels divided by the screen's backing scale, so a Retina screenshot shows at its real size.
    @MainActor
    static func pointSize(of image: CGImage) -> CGSize {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        return CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
    }

    func makeNSView(context: Context) -> SideBySideView {
        let image = translation.image
        let view = SideBySideView(imageSize: Self.pointSize(of: image), pixelSize: CGSize(width: image.width, height: image.height))
        view.original.imageView.image = NSImage(cgImage: image, size: .zero)
        connect(view)
        update(view)
        return view
    }

    /// The left pane's selection is what Translate Selection and the Trigger Key translate.
    func connect(_ view: SideBySideView) {
        let original = view.original.textLayer, translation = translation
        translation.zoom = { [weak view] in view?.zoom($0) }
        translation.selectAllOnCanvas = { [weak original] in original?.selectAll(nil) }
        translation.clearCanvasSelection = { [weak original] in original?.clearSelection() }
        translation.selectedText = { [weak original] in original?.selectedText ?? "" }
        translation.selectionFrame = { [weak original] in original?.selectionFrameInWindow }
        let translated = view.translated.textLayer
        original.copied = translation.selectionFeedback.record
        translated.copied = translation.selectionFeedback.record
        original.onSelectionChange = { [weak original, weak translated, weak translation] in
            guard let original, let translation, translation.viewMode == .compare else { return }
            if original.hasSelection { translated?.clearSelection() }
            translation.selectCanvas(original.selectedText, side: .original, ranges: original.selectedRanges)
        }
        translated.onSelectionChange = { [weak original, weak translated, weak translation] in
            guard let translated, let translation, translation.viewMode != .text else { return }
            if translated.hasSelection { original?.clearSelection() }
            translation.selectCanvas(translated.selectedText, side: .translated)
        }
    }

    func updateNSView(_ view: SideBySideView, context: Context) {
        update(view)
    }

    func update(_ view: SideBySideView) {
        view.applyTheme(theme)
        view.focus(translation.selectingText ? .original : translation.viewMode == .translated ? .translated : nil)
        view.original.textLayer.clickSelectsWord = translation.selectingText
        if view.shownBlocks != translation.blocks {
            view.shownBlocks = translation.blocks
            let layer = view.original.textLayer
            layer.show(TextPiece.lines(of: translation.blocks))
            if translation.selectingText, let pick = translation.selection, !pick.originalRanges.isEmpty,
               ReadOnlyTextView.plainText(layer.text, ranges: pick.originalRanges) == pick.text,
               let first = layer.textViews.first {
                first.setSelectedRanges(pick.originalRanges.map(NSValue.init(range:)), affinity: .downstream, stillSelecting: false)
                DispatchQueue.main.async { [weak first] in
                    guard let first, let window = first.window, window.firstResponder === window,
                          first.selectedRange().length > 0 else { return }
                    window.makeFirstResponder(first)
                }
            }
        }
        if translation.selectingText {
            view.original.textLayer.updateRecognition(
                reading: translation.phase == .reading && translation.viewMode == .compare,
                ready: translation.phase == .selectable && translation.viewMode == .compare
            )
            return
        }
        let shown = translation.showsOriginal ? translation.image : (translation.rendered ?? translation.image)
        if view.shownImage !== shown {
            view.shownImage = shown
            view.translated.imageView.image = NSImage(cgImage: shown, size: .zero)
        }
        let scale = view.imageSize.width / CGFloat(max(translation.image.width, 1))
        let pending = translation.showsOriginal ? [] : zip(translation.blocks, translation.states).compactMap { block, state in
            state == .pending ? block.box.applying(CGAffineTransform(scaleX: scale, y: scale)) : nil
        }
        view.translated.showSpinners(at: pending)
        view.translated.textLayer.isHidden = translation.showsOriginal
        view.translated.textLayer.show(translation.showsOriginal ? [] : translation.placedTexts.map(TextPiece.init))
    }
}

/// Two equal scroll views side by side; zooming or scrolling one moves the other the same way.
final class SideBySideView: NSView {
    let imageSize: CGSize
    let original: ImagePane
    let translated: ImagePane
    var shownImage: CGImage?
    /// The blocks whose lines the left pane's text holds.
    var shownBlocks: [ImageTextBlock] = []
    private var syncing = false
    private var originalFrame: PaneFrame?
    private var translatedFrame: PaneFrame?
    private var displayedTheme = Theme.current

    func applyTheme(_ theme: ColorTheme) {
        guard theme != displayedTheme else { return }
        displayedTheme = theme
        for pane in [original, translated] {
            pane.scrollView.backgroundColor = theme.colors.nsCard
            pane.textLayer.applyTheme(theme)
        }
        originalFrame?.updateColors()
        translatedFrame?.updateColors()
    }

    private var single: ImageTranslation.ImageSide?
    private var activePane: ImagePane { single == .translated ? translated : original }

    func focus(_ pane: ImageTranslation.ImageSide?) {
        guard single != pane else { return }
        single = pane
        originalFrame?.isHidden = pane == .translated
        translatedFrame?.isHidden = pane == .original
        original.textLayer.clearSelection()
        translated.textLayer.clearSelection()
        userZoomed = false
        needsLayout = true
        DispatchQueue.main.async { [weak self] in self?.fitToViewport() }
    }
    /// Until the user zooms, both panes keep fitting the image to the pane as the window resizes.
    private var userZoomed = false

    init(imageSize: CGSize, pixelSize: CGSize) {
        self.imageSize = imageSize
        original = ImagePane(imageSize: imageSize, pixelSize: pixelSize, pane: .original)
        translated = ImagePane(imageSize: imageSize, pixelSize: pixelSize, pane: .translated)
        super.init(frame: .zero)
        let first = PaneFrame(original.scrollView)
        originalFrame = first
        let second = PaneFrame(translated.scrollView)
        translatedFrame = second
        let stack = NSStackView(views: [first, second])
        stack.orientation = .horizontal
        stack.distribution = .fillEqually
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 2, left: 2, bottom: 8, right: 2)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        for pane in [original, translated] {
            let scroll = pane.scrollView
            scroll.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(beginZoom),
                                                    name: NSScrollView.willStartLiveMagnifyNotification, object: scroll)
            NotificationCenter.default.addObserver(self, selector: #selector(didScroll(_:)),
                                                    name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        }
        // The hosting view can finish resizing the clips after our own layout pass. Their
        // frames are viewport sizes, whereas the bounds also change as magnification changes.
        for pane in [original, translated] {
            let clip = pane.scrollView.contentView
            clip.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(fitToViewport),
                                                    name: NSView.frameDidChangeNotification, object: clip)
        }
    }

    @objc private func beginZoom() { userZoomed = true }

    @objc private func didScroll(_ notification: Notification) {
        if notification.object as? NSClipView === original.scrollView.contentView {
            sync(from: original, to: translated)
        } else {
            sync(from: translated, to: original)
        }
    }

    func zoom(_ action: ImageTranslation.Zoom) {
        guard action != .fit else {
            userZoomed = false
            fitToViewport()
            return
        }
        userZoomed = true
        let scroll = activePane.scrollView
        let visible = scroll.documentVisibleRect
        let factor: CGFloat = action == .larger ? 1.25 : 0.8
        let scale = min(scroll.maxMagnification, max(scroll.minMagnification, scroll.magnification * factor))
        scroll.setMagnification(scale, centeredAt: CGPoint(x: visible.midX, y: visible.midY))
        sync(from: original, to: translated)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func fitToViewport() {
        // WHY: Legacy scrollers shrink the clip while zoomed, then hide when the image fits.
        // The borderless scroll view gives us the full viewport in either state.
        let viewport = activePane.scrollView.bounds.size
        guard !userZoomed, viewport.width > 0, viewport.height > 0, imageSize.width > 0, imageSize.height > 0 else { return }
        let fit = min(viewport.width / imageSize.width, viewport.height / imageSize.height, single == .original ? 3 : single == .translated ? 2 : 1)
        for pane in [original, translated] where abs(pane.scrollView.magnification - fit) > 0.001 {
            pane.scrollView.magnification = fit
        }
    }

    private func sync(from source: ImagePane, to target: ImagePane) {
        guard single == nil, !syncing else { return }
        syncing = true
        defer { syncing = false }
        if target.scrollView.magnification != source.scrollView.magnification {
            target.scrollView.magnification = source.scrollView.magnification
        }
        // The clips can be different sizes during a resize. Copying the raw origin
        // would shift a centred image (and its drag coordinates) by half that difference.
        let clip = target.scrollView.contentView
        let proposed = CGRect(origin: source.scrollView.contentView.bounds.origin, size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        target.scrollView.reflectScrolledClipView(clip)
    }
}

/// One zoomable pane: a scroll view whose document is the image at its point size, with its selectable text over it.
@MainActor
final class ImagePane {
    let scrollView = NSScrollView()
    let imageView = NSImageView()
    let textLayer: SelectableTextLayer
    private let canvas: FlippedView
    private var spinners: [NSProgressIndicator] = []
    private var pendingRects: [CGRect] = []

    init(imageSize: CGSize, pixelSize: CGSize, pane: SelectableTextLayer.Pane) {
        canvas = FlippedView(frame: CGRect(origin: .zero, size: imageSize))
        textLayer = SelectableTextLayer(frame: canvas.bounds, pixelSize: pixelSize, pane: pane)
        let clipView = CenteringClipView()
        // A drag that starts in the pane's margin, outside the image, selects too.
        clipView.textLayer = textLayer
        scrollView.contentView = clipView
        imageView.frame = canvas.bounds
        imageView.imageScaling = .scaleAxesIndependently
        imageView.autoresizingMask = [.width, .height]
        canvas.addSubview(imageView)
        canvas.addSubview(textLayer)
        scrollView.documentView = canvas
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.05
        scrollView.maxMagnification = 8
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Theme.nsCard
    }

    /// Small spinners at the top-right corner of blocks still being translated, clear of their text;
    /// `rects` are in image points, origin top-left.
    func showSpinners(at rects: [CGRect]) {
        // A busy page uses one progress indicator in the footer instead of dozens of animations.
        let visible = rects.count <= 3 ? rects : []
        guard visible != pendingRects else { return }
        pendingRects = visible
        spinners.forEach { $0.stopAnimation(nil); $0.removeFromSuperview() }
        spinners = visible.map { rect in
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.isIndeterminate = true
            let side: CGFloat = 14
            // Just right of the block's top edge, clear of its text; inside the block only at the image's right edge.
            let x = rect.maxX + side + 4 <= canvas.bounds.maxX ? rect.maxX + 4 : rect.maxX - side
            spinner.frame = CGRect(x: x, y: rect.minY, width: side, height: side)
            canvas.addSubview(spinner)
            spinner.startAnimation(nil)
            return spinner
        }
    }
}

/// A rounded, bordered card with a soft shadow around one image pane, so it stands apart from the window.
private final class PaneFrame: NSView {
    private let clip = NSView()

    init(_ content: NSView) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.shadowOpacity = 0.07
        layer?.shadowRadius = 8
        layer?.shadowOffset = CGSize(width: 0, height: -1)
        clip.wantsLayer = true
        clip.layer?.cornerRadius = Theme.Radius.lg
        clip.layer?.borderWidth = 1
        clip.layer?.masksToBounds = true
        for (view, parent) in [(clip, self as NSView), (content, clip)] {
            view.translatesAutoresizingMaskIntoConstraints = false
            parent.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
                view.topAnchor.constraint(equalTo: parent.topAnchor),
                view.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
            ])
        }
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// A shadow without a path is re-rendered off-screen whenever anything inside the pane redraws, such as a selection.
    override func layout() {
        super.layout()
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: Theme.Radius.lg, cornerHeight: Theme.Radius.lg, transform: nil)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    /// Layer colours do not follow the appearance by themselves; resolve them for the current one.
    func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            clip.layer?.borderColor = Theme.nsBorder.cgColor
            layer?.shadowColor = Theme.nsShadowTint.cgColor
        }
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Keeps a document smaller than the visible area centred instead of pinned to the top-left.
private final class CenteringClipView: NSClipView {
    weak var textLayer: SelectableTextLayer?

    // The first click in an inactive window selects too, as it does over the image.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { textLayer != nil || super.acceptsFirstMouse(for: event) }

    override func mouseDown(with event: NSEvent) {
        guard let textLayer else { return super.mouseDown(with: event) }
        textLayer.mouseDown(with: event)
    }

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView?.frame else { return rect }
        if rect.width > document.width { rect.origin.x = (document.width - rect.width) / 2 }
        if rect.height > document.height { rect.origin.y = (document.height - rect.height) / 2 }
        return rect
    }
}
