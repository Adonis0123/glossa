import AppKit
import GlossaCanvas
import GlossaCore
import SwiftUI

final class OverlayWindow: NSPanel, PreviewCapturable {
    let overlay: OverlayView

    init(screen: NSScreen, id: CGDirectDisplayID) {
        overlay = OverlayView(display: OverlayDisplay(id: id, frame: CGRect(origin: .zero, size: screen.frame.size), scale: screen.backingScaleFactor))
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = false
        level = .screenSaver
        isOpaque = true
        backgroundColor = .black
        animationBehavior = .none
        hasShadow = false
        allowsToolTipsWhenApplicationIsInactive = true
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = overlay
    }

    // WHY: A display can move or change its size between two captures.
    func fit(_ screen: NSScreen) {
        if frame != screen.frame { setFrame(screen.frame, display: false) }
        overlay.frame = CGRect(origin: .zero, size: screen.frame.size)
    }

    // WHY: AppKit moves windows out from under the menu bar and the notch. The frozen picture would then sit lower than the real screen.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    private var isTypingInTextView: Bool { firstResponder is NSTextView }

    // WHY: Glossa stays inactive during capture, and SwiftUI toolbar hosts can take firstResponder under Full Keyboard Access.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard !isTypingInTextView else { return super.performKeyEquivalent(with: event) }
        if event.type == .keyDown {
            overlay.controller?.interruptShift()
            let flags = KeyChord.Modifiers(rawValue: UInt64(event.modifierFlags.rawValue))
                .intersection([.shift, .control, .option, .command])
            if flags.contains(.command), overlay.controller?.key(event, modifiers: flags) == true {
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel:
            overlay.controller?.interruptShift()
        case .keyDown where !isTypingInTextView && firstResponder !== overlay:
            overlay.keyDown(with: event)
            return
        case .keyUp where !isTypingInTextView && firstResponder !== overlay:
            overlay.keyUp(with: event)
            return
        case .flagsChanged where firstResponder !== overlay:
            overlay.flagsChanged(with: event)
        default:
            break
        }
        super.sendEvent(event)
    }
}

extension CALayer {
    fileprivate func applyShadow(_ color: NSColor, radius: CGFloat, y: CGFloat) {
        let resolved = color.cgColor
        shadowColor = resolved.copy(alpha: 1)
        shadowOpacity = Float(resolved.alpha)
        shadowRadius = radius
        shadowOffset = CGSize(width: 0, height: y)
    }

    // WHY: A layer fades or slides to every new value unless told not to, and a change outside a transaction would show it.
    func stopAnimating() {
        let keys = [
            "contents", "position", "bounds", "frame", "path", "opacity", "transform", "sublayers", "hidden",
            "fillColor", "strokeColor", "lineWidth", "shadowPath", "shadowOpacity", "shadowRadius", "shadowOffset", "shadowColor",
        ]
        actions = Dictionary(uniqueKeysWithValues: keys.map { ($0, NSNull()) })
    }
}

// WHY: Shows layers only. It never draws, so moving the pointer costs no bitmap work, and it never takes a click.
private final class LayerView: NSView {
    init(_ layers: [CALayer] = []) {
        super.init(frame: .zero)
        wantsLayer = true
        autoresizingMask = [.width, .height]
        layers.forEach { layer?.addSublayer($0) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// WHY: Shows the notes where the finished picture will have them. A press goes through it to the area or the screen below.
final class CaptionStrip: NSView {
    var captions: Captions? {
        didSet {
            isHidden = captions == nil
            setAccessibilityLabel(captions?.words)
            needsDisplay = true
        }
    }

    init() {
        super.init(frame: .zero)
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        if let context = NSGraphicsContext.current?.cgContext { captions?.draw(in: context) }
    }
}

// WHY: Its bounds always start where its frame starts, so ink keeps its place on the display while this window onto it moves.
final class OverlayInkView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point).flatMap { $0 === self ? nil : $0 } }

    func clip(to rect: CGRect) {
        guard frame != rect || bounds.origin != rect.origin else { return }
        frame = rect
        setBoundsOrigin(rect.origin)
    }
}

final class OverlayLabel: NSView {
    static let singleLineHeight: CGFloat = 24
    static let horizontalPadding: CGFloat = 10
    static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
    static let unitFont = NSFont.systemFont(ofSize: 11, weight: .regular)
    static let noticeFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
    private var multiline = false
    private var radius: CGFloat { multiline ? Theme.HUD.Radius.notice : bounds.height / 2 }

    // WHY: Pixel dimensions carry primary tabular weight while separator and unit tokens recede into muted ink.
    static func attributedString(for text: String) -> NSAttributedString {
        if !text.contains(where: \.isNewline),
           let sepRange = text.range(of: " × "),
           text.hasSuffix(" px") {
            let unitStart = text.index(text.endIndex, offsetBy: -3)
            if sepRange.upperBound <= unitStart {
                let widthText = String(text[..<sepRange.lowerBound])
                let heightText = String(text[sepRange.upperBound..<unitStart])
                if !widthText.isEmpty, !heightText.isEmpty,
                   widthText.allSatisfy(\.isNumber), heightText.allSatisfy(\.isNumber) {
                    let numAttrs: [NSAttributedString.Key: Any] = [
                        .font: numberFont,
                        .foregroundColor: Theme.HUD.nsForeground,
                    ]
                    let unitAttrs: [NSAttributedString.Key: Any] = [
                        .font: unitFont,
                        .foregroundColor: Theme.HUD.nsMuted,
                    ]
                    let result = NSMutableAttributedString(string: widthText, attributes: numAttrs)
                    result.append(NSAttributedString(string: " × ", attributes: unitAttrs))
                    result.append(NSAttributedString(string: heightText, attributes: numAttrs))
                    result.append(NSAttributedString(string: " px", attributes: unitAttrs))
                    return result
                }
            }
        }
        return NSAttributedString(string: text, attributes: [
            .font: noticeFont,
            .foregroundColor: Theme.HUD.nsForeground,
        ])
    }

    static func size(_ text: String) -> CGSize {
        let wraps = text.contains(where: \.isNewline)
        let size = attributedString(for: text).size()
        let width = (size.width + horizontalPadding * 2).rounded(.up)
        let height = wraps ? (size.height + 10).rounded(.up) : singleLineHeight
        return CGSize(width: width, height: height)
    }

    var text: String? {
        didSet {
            guard text != oldValue else { return }
            let wraps = text?.contains(where: \.isNewline) == true
            if wraps != multiline {
                multiline = wraps
                needsLayout = true
            }
            isHidden = text == nil
            needsDisplay = true
        }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        updateShadow()
        isHidden = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // WHY: A changing pixel count can reuse the same capsule while its size stays fixed.
    override func layout() {
        super.layout()
        layer?.cornerRadius = radius
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateShadow()
        needsDisplay = true
    }

    private func updateShadow() {
        let appearance = effectiveAppearance
        appearance.performAsCurrentDrawingAppearance {
            let dark = Theme.isDark(appearance)
            layer?.applyShadow(Theme.HUD.Elevation.nsBadgeColor, radius: Theme.HUD.Elevation.badgeRadius(dark: dark),
                               y: Theme.HUD.Elevation.badgeY(dark: dark))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let text else { return }
        let scale = max(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2, 1)
        let appearance = effectiveAppearance
        appearance.performAsCurrentDrawingAppearance {
            HUDSurface.drawBezel(in: bounds, radius: radius, fill: Theme.HUD.nsBadgeFill, scale: scale, appearance: appearance, flipped: true)
            let styled = Self.attributedString(for: text)
            let textSize = styled.size()
            let originY = ((bounds.height - textSize.height) / 2 * scale).rounded() / scale
            styled.draw(at: CGPoint(x: Self.horizontalPadding, y: originY))
        }
    }
}

struct OverlayWordsBar: View {
    let perform: (OverlayCommand) -> Void

    var body: some View {
        HUDSurface(radius: Theme.HUD.Radius.compactBar, padding: 4) {
            HStack(spacing: 2) {
                button(UIStrings.text("Copy", "复制"), icon: .copySheets, iconColor: nil,
                       voiceOver: UIStrings.text("Copy Text (⌘C)", "复制文字（⌘C）"),
                       tooltip: HUDTooltipItem(UIStrings.text("Copy Text", "复制文字"), keycap: "⌘C"), .copyText)
                Theme.HUD.divider.frame(width: 1, height: 14)
                button(UIStrings.text("Translate", "翻译"), icon: .translateGlyph, iconColor: Theme.HUD.accent,
                       voiceOver: UIStrings.text("Translate Text", "翻译文字"),
                       tooltip: HUDTooltipItem(UIStrings.text("Translate Text", "翻译文字")), .translateText)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(UIStrings.text("Selected text", "选中的文字"))
    }

    private func button(_ title: String, icon: HUDIconView.Icon, iconColor: Color?,
                        voiceOver: String, tooltip: HUDTooltipItem, _ command: OverlayCommand) -> some View {
        Button {
            HUDTooltipController.shared.dismissImmediately()
            perform(command)
        } label: {
            HStack(spacing: 5) {
                HUDIconView(icon, size: 14, color: iconColor)
                Text(title)
                    .font(.system(size: Theme.FontSize.sm, weight: .medium))
                    .foregroundStyle(Theme.HUD.foreground)
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
        }
        .buttonStyle(HUDButtonStyle(radius: Theme.HUD.Radius.compactCell))
        .hudTooltip(tooltip)
        .accessibilityLabel(voiceOver)
    }
}

// WHY: The panels never activate Glossa, so the first click must already press the button.
private final class OverlayWordsBarHost: NSHostingView<OverlayWordsBar> {
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// WHY: Proof that a moving pointer leaves the picture, the shade and the frame alone.
struct OverlayUpdates: Equatable { var picture = 0, shade = 0, frame = 0, words = 0 }

// WHY: One display's share of the frozen desktop. It shows and forwards input, and keeps no state of its own.
@MainActor
final class OverlayView: NSView {
    private(set) var display: OverlayDisplay
    weak var controller: OverlayController?
    let loupe = SharedLoupeView(), ink = OverlayInkView()
    let captions = CaptionStrip()
    private(set) var updates = OverlayUpdates()
    private(set) var cursor = OverlayCursor.crosshair
    private var shown: OverlayState?
    private var scrolled: CGFloat = 0
    private var escaped: TimeInterval?

    private let shade = CAShapeLayer(), cutoutShadow = CAShapeLayer(), cutoutShadowMask = CAShapeLayer()
    private let wash = CAShapeLayer(), outer = CAShapeLayer(), line = CAShapeLayer()
    private let handles = CAShapeLayer(), activeRing = CAShapeLayer(), marked = CAShapeLayer()
    private let picture: LayerView, shadeView: LayerView, frameView: LayerView
    let sizeLabel = OverlayLabel(), noticeLabel = OverlayLabel()
    private(set) lazy var wordsBar: NSView = OverlayWordsBarHost(rootView: OverlayWordsBar { [weak self] in self?.controller?.send(.command($0)) })
    private var clear: CGRect?, framed: CGRect?, image: CGImage?
    private(set) var hasHandles = false
    private var wasDetect = false, highContrast = false
    private var shownActiveHandle: OverlayHandle?
    private var marks: (revision: Int, picked: TextSelectionMap.Selection?, finished: Bool)?
    private var markedRects: [CGRect] = [], textRects: [CGRect] = []
    private var sizeSide = OverlaySide(), noticeSide = OverlaySide()

    init(display: OverlayDisplay) {
        self.display = display
        picture = LayerView()
        shadeView = LayerView([shade, cutoutShadow])
        frameView = LayerView([wash, marked, outer, line, handles, activeRing])
        super.init(frame: NSRect(origin: .zero, size: display.frame.size))
        wantsLayer = true
        autoresizingMask = [.width, .height]
        shade.fillRule = .evenOdd
        cutoutShadowMask.fillRule = .evenOdd
        cutoutShadowMask.fillColor = NSColor.black.cgColor
        cutoutShadow.mask = cutoutShadowMask
        wash.strokeColor = nil
        for layer in [outer, line, activeRing] { layer.fillColor = nil }
        for view in [picture, shadeView, frameView] { view.frame = bounds }
        ink.clipsToBounds = true
        ink.clip(to: bounds)
        loupe.isHidden = true
        wordsBar.isHidden = true
        for view in [picture, shadeView, ink, captions, frameView, sizeLabel, wordsBar, noticeLabel, loupe] { addSubview(view) }
        if let loupeLayer = loupe.layer {
            loupeLayer.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: SharedLoupeView.size),
                                           cornerWidth: Theme.HUD.Radius.bar, cornerHeight: Theme.HUD.Radius.bar, transform: nil)
        }
        // WHY: The picture has exactly the display's pixels, so each one is shown as it is and never blended with its neighbours.
        picture.layer?.contentsGravity = .resize
        picture.layer?.magnificationFilter = .nearest
        picture.layer?.minificationFilter = .nearest
        stillLayers.forEach { $0.stopAnimating() }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(UIStrings.Menu.snip)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
                                       owner: self))
        highContrast = Theme.isHighContrast(effectiveAppearance)
        color()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func viewDidMoveToWindow() { window?.makeFirstResponder(self) }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        color()
    }

    var stillLayers: [CALayer] {
        [shade, cutoutShadow, cutoutShadowMask, wash, outer, line, handles, activeRing, marked]
            + [self, picture, shadeView, ink, captions, frameView, sizeLabel, noticeLabel, loupe].compactMap(\.layer)
    }

    func local(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY) }
    private func local(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x - display.frame.minX, y: point.y - display.frame.minY) }
    private func global(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x + display.frame.minX, y: point.y + display.frame.minY) }
    private func global(_ event: NSEvent) -> CGPoint { global(convert(event.locationInWindow, from: nil)) }

    func load(_ display: OverlayDisplay, image: CGImage) {
        self.display = display
        (escaped, scrolled, updates) = (nil, 0, OverlayUpdates())
        for layer in [shade, cutoutShadow, cutoutShadowMask, wash, outer, line, handles, activeRing, marked] {
            layer.contentsScale = display.scale
        }
        picture.layer?.contentsScale = display.scale
        (sizeSide, noticeSide) = (OverlaySide(), OverlaySide())
        // WHY: The accent can change in Settings between two captures.
        color()
        show(image)
        window?.makeFirstResponder(self)
    }

    var wordsBarIsAboveSelection: Bool {
        guard let shown else { return false }
        return wordsBar.frame.midY < local(shown.selection).midY
    }

    func unload() {
        HUDTooltipController.shared.dismissImmediately()
        controller = nil
        captions.captions = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.layer?.contents = nil
        for layer in [shade, cutoutShadow, cutoutShadowMask, wash, outer, line, handles, activeRing, marked] { layer.path = nil }
        cutoutShadow.shadowPath = nil
        handles.shadowPath = nil
        CATransaction.commit()
        (image, shown, clear, framed, marks, hasHandles, wasDetect, shownActiveHandle) = (nil, nil, nil, nil, nil, false, false, nil)
        (sizeLabel.text, noticeLabel.text, loupe.isHidden, wordsBar.isHidden) = (nil, nil, true, true)
        loupe.show(nil)
        ink.clip(to: bounds)
    }

    private func color() {
        let appearance = effectiveAppearance
        let nextHC = Theme.isHighContrast(appearance)
        appearance.performAsCurrentDrawingAppearance {
            shade.fillColor = Theme.Overlay.dim.cgColor
            cutoutShadow.fillColor = NSColor.black.cgColor
            cutoutShadow.applyShadow(Theme.Overlay.cutoutShadow, radius: Theme.Overlay.cutoutShadowRadius, y: Theme.Overlay.cutoutShadowY)
            wash.fillColor = Theme.Overlay.detectWash.cgColor
            handles.fillColor = Theme.Overlay.handleFill.cgColor
            handles.strokeColor = Theme.Overlay.handleActiveRing.cgColor
            handles.applyShadow(Theme.Overlay.handleShadow, radius: Theme.Overlay.handleShadowRadius, y: Theme.Overlay.handleShadowY)
            let dark = Theme.isDark(appearance)
            loupe.layer?.applyShadow(Theme.HUD.Elevation.nsAmbientColor, radius: Theme.HUD.Elevation.ambientRadius(dark: dark),
                                     y: Theme.HUD.Elevation.ambientY(dark: dark))
            activeRing.strokeColor = Theme.Overlay.handleActiveRing.cgColor
            // WHY: Bright highlighter washes and crisp edge strokes keep OCR selections vibrant across light and dark captures.
            marked.fillColor = Theme.Overlay.ocrSelectionWash.cgColor
            marked.strokeColor = Theme.Overlay.ocrSelectionEdge.cgColor
            marked.lineWidth = 1 / max(display.scale, 1)
            applyFrameColors(isDetect: wasDetect)
        }
        if nextHC != highContrast {
            highContrast = nextHC
            if let framed {
                drawFramePaths(framed, isDetect: wasDetect)
                drawHandles(on: framed, showsHandles: hasHandles, active: shownActiveHandle)
            }
        }
        sizeLabel.needsDisplay = true
        noticeLabel.needsDisplay = true
        loupe.needsDisplay = true
    }

    private func applyFrameColors(isDetect: Bool) {
        line.strokeColor = (isDetect ? Theme.Overlay.cutoutInner.withAlphaComponent(0.92) : Theme.Overlay.cutoutInner).cgColor
        outer.strokeColor = (isDetect ? Theme.Overlay.detectStroke : Theme.Overlay.handleActiveRing).cgColor
    }

    private static func isHandleVisible(_ handle: OverlayHandle, for rect: CGRect) -> Bool {
        OverlayGeometry.isHandleVisible(handle, for: rect)
    }

    private static func visibleHandles(for rect: CGRect) -> [OverlayHandle] {
        OverlayHandle.allCases.filter { isHandleVisible($0, for: rect) }
    }

    private static func visibleHandle(at point: CGPoint, of rect: CGRect) -> OverlayHandle? {
        guard let handle = OverlayGeometry.handle(at: point, of: rect), isHandleVisible(handle, for: rect) else { return nil }
        return handle
    }

    private static func handleBoxes(for rect: CGRect) -> [CGRect] {
        visibleHandles(for: rect).map { handle in
            let center = handle.point(on: rect)
            return CGRect(x: center.x - 6, y: center.y - 6, width: 12, height: 12)
        }
    }

    private func activeHandle(for state: OverlayState, localArea: CGRect) -> OverlayHandle? {
        switch state.gesture {
        case .resize(let handle, _, _, _):
            return Self.isHandleVisible(handle, for: localArea) ? handle : nil
        case .move, .words:
            return nil
        case nil:
            guard !state.editing.isTyping, !state.pickingColor else { return nil }
            let spot = local(state.pointer)
            if !wordsBar.isHidden, wordsBar.frame.contains(spot) { return nil }
            if let toolbar = controller?.editor?.toolbar, toolbar.superview === self, !toolbar.isHidden, toolbar.hitTest(spot) != nil { return nil }
            return Self.visibleHandle(at: state.pointer, of: state.selection)
        }
    }

    private func show(_ next: CGImage) {
        guard next !== image else { return }
        image = next
        picture.layer?.contents = next
        updates.picture += 1
    }

    func clipInk(to selection: CGRect) { ink.clip(to: local(selection.intersection(display.frame).isNull ? .zero : selection.intersection(display.frame))) }

    // WHY: Each part is compared first and touched only when its own pixels change.
    func render(_ state: OverlayState, image: CGImage, sizeLabel text: String?, notice: String?) {
        let isFirst = shown == nil
        shown = state
        show(image)
        let area = (state.marquee ?? state.highlight).map(local).flatMap { $0.intersects(bounds) ? $0 : nil }
        if isFirst || area != clear { shade(around: area) }
        clear = area
        let isDetect = area != nil && state.marquee == nil
        let showsHandles = !state.finished && state.phase == .ready && area != nil
        if isFirst || marks?.revision != state.wordsRevision || marks?.picked != state.picked || marks?.finished != state.finished { mark(state) }
        marks = (state.wordsRevision, state.picked, state.finished)
        aim(state, image: image)
        place(state, text: text, notice: notice)
        let nextActive = showsHandles ? area.flatMap { activeHandle(for: state, localArea: $0) } : nil
        if isFirst || area != framed || showsHandles != hasHandles || isDetect != wasDetect {
            frame(area, isDetect: isDetect, showsHandles: showsHandles, activeHandle: nextActive)
        } else if nextActive != shownActiveHandle {
            drawHandles(on: area, showsHandles: showsHandles, active: nextActive)
        }
        (framed, hasHandles, wasDetect, shownActiveHandle) = (area, showsHandles, isDetect, nextActive)
    }

    private func shade(around area: CGRect?) {
        let path = CGMutablePath()
        path.addRect(bounds)
        let clipped = area.map { $0.intersection(bounds) }.flatMap { $0.isEmpty ? nil : $0 }
        if let clipped {
            path.addRect(clipped)
            let rectPath = CGPath(rect: clipped, transform: nil)
            let maskPath = CGMutablePath()
            // WHY: Even-odd mask clips the cutout drop shadow strictly outside the crop so zero dark pixels bleed into captured content.
            maskPath.addRect(bounds.insetBy(dx: -64, dy: -64))
            maskPath.addRect(clipped)
            cutoutShadowMask.path = maskPath
            (cutoutShadow.path, cutoutShadow.shadowPath) = (rectPath, rectPath)
        } else {
            (cutoutShadow.path, cutoutShadow.shadowPath, cutoutShadowMask.path) = (nil, nil, nil)
        }
        shade.path = path
        updates.shade += 1
    }

    private func frame(_ area: CGRect?, isDetect: Bool, showsHandles: Bool, activeHandle: OverlayHandle?) {
        updates.frame += 1
        if isDetect != wasDetect {
            effectiveAppearance.performAsCurrentDrawingAppearance { applyFrameColors(isDetect: isDetect) }
        }
        guard let area else {
            (wash.path, outer.path, line.path, handles.path, handles.shadowPath, activeRing.path) = (nil, nil, nil, nil, nil, nil)
            return
        }
        drawFramePaths(area, isDetect: isDetect)
        drawHandles(on: area, showsHandles: showsHandles, active: activeHandle)
    }

    private func drawFramePaths(_ area: CGRect, isDetect: Bool) {
        let guardW = Theme.Overlay.cutoutGuardWidth
        let outerW = isDetect ? Theme.Overlay.detectStrokeWidth : Theme.Overlay.cutoutStrokeWidth
        wash.path = isDetect ? CGPath(rect: area, transform: nil) : nil
        // WHY: A 0.75pt inner white guard ring plus 1.5pt outer theme ring stay strictly outside the crop so zero framing pixels enter the image.
        (line.lineWidth, line.path) = (guardW, CGPath(rect: area.insetBy(dx: -guardW / 2, dy: -guardW / 2), transform: nil))
        (outer.lineWidth, outer.path) = (outerW, CGPath(rect: area.insetBy(dx: -(guardW + outerW / 2), dy: -(guardW + outerW / 2)), transform: nil))
    }

    private func drawHandles(on area: CGRect?, showsHandles: Bool, active: OverlayHandle?) {
        guard showsHandles, let area else {
            (handles.path, handles.shadowPath, activeRing.path) = (nil, nil, nil)
            return
        }
        let scale = max(display.scale, 1)
        let casingW = Theme.Overlay.handleCasingWidth
        let ringW = Theme.Overlay.handleActiveRingWidth
        let corePath = CGMutablePath(), shadowPath = CGMutablePath(), ringPath = CGMutablePath()
        for handle in Self.visibleHandles(for: area) {
            let raw = handle.point(on: area)
            let center = CGPoint(x: (raw.x * scale).rounded() / scale, y: (raw.y * scale).rounded() / scale)
            let isActive = handle == active
            let outerSize = isActive ? Theme.Overlay.handleActiveSize : Theme.Overlay.handleSize
            let outerBox = CGRect(x: center.x - outerSize / 2, y: center.y - outerSize / 2, width: outerSize, height: outerSize)
            let strokeW = isActive ? ringW : casingW
            corePath.addEllipse(in: outerBox.insetBy(dx: strokeW / 2, dy: strokeW / 2))
            shadowPath.addEllipse(in: outerBox)
            if isActive {
                ringPath.addEllipse(in: outerBox.insetBy(dx: ringW / 2, dy: ringW / 2))
            }
        }
        (handles.lineWidth, handles.path, handles.shadowPath) = (casingW, corePath, shadowPath)
        (activeRing.lineWidth, activeRing.path) = (ringW, active == nil ? nil : ringPath)
    }

    private func mark(_ state: OverlayState) {
        updates.words += 1
        let rects = state.finished ? [] : state.pickedRects.map { OverlayGeometry.snap(local($0), scale: display.scale) }.filter { $0.intersects(bounds) }
        let path = CGMutablePath()
        rects.forEach { path.addRoundedRect(in: $0, cornerWidth: min(2, $0.width / 2), cornerHeight: min(2, $0.height / 2)) }
        marked.path = path
        markedRects = rects
        textRects = rects.isEmpty ? [] : state.words.flatMap { words in words.all.map { words.rects(of: $0).map { local(words.rect($0, shownIn: state.wordsFrame)) } } } ?? []
    }

    private func place(_ state: OverlayState, text: String?, notice: String?) {
        let edge = bounds.insetBy(dx: 4, dy: 4)
        var taken: [CGRect] = []
        if !state.finished, state.phase == .ready {
            let localSelection = local(state.selection)
            if localSelection.intersects(bounds) {
                taken += Self.handleBoxes(for: localSelection).filter { $0.intersects(bounds) }
            }
        }
        if !captions.isHidden {
            if state.finished { captions.captions = nil } else { taken.append(captions.frame) }
        }
        if let toolbar = controller?.editor?.toolbar, toolbar.superview === self {
            if state.finished {
                if !toolbar.isHidden { toolbar.isHidden = true }
            } else if !toolbar.isHidden {
                // WHY: The settings row extends outside AnnotateToolbarHost's frame, while leading space inside its frame is empty.
                if let tools = toolbar as? AnnotateToolbarHost {
                    taken += tools.rows.map { tools.convert($0, to: self) }
                } else if !toolbar.frame.isEmpty {
                    taken.append(toolbar.frame)
                }
            }
        }
        if !loupe.isHidden { taken.append(loupe.frame) }
        if !state.finished, let notice, let point = controller?.noticePoint, display.frame.contains(point) {
            let size = OverlayLabel.size(notice), spot = local(point)
            let anchor = CGRect(x: spot.x - size.width / 2, y: spot.y - 8, width: size.width, height: 16)
            let place = noticeSide.frame(size, beside: anchor, in: edge, scale: display.scale, gap: 12, above: true, avoiding: taken)
            if noticeLabel.frame != place { noticeLabel.frame = place }
            noticeLabel.text = notice
            taken.append(place)
        } else {
            noticeLabel.text = nil
        }
        // WHY: Shifting 6pt clear of the corner handle with a 12pt gap leaves +8pt net clearance past the handle radius, and placing sizeLabel first lets WordsBarPlacement step 8pt beside it.
        if !state.finished, let text, let marquee = state.marquee, display.frame.intersects(marquee) {
            let localMarquee = local(marquee)
            let sizeAnchor = CGRect(x: localMarquee.minX + 6, y: localMarquee.minY,
                                    width: max(0, localMarquee.width - 12), height: localMarquee.height)
            let place = sizeSide.frame(OverlayLabel.size(text), beside: sizeAnchor, in: edge, scale: display.scale,
                                       gap: 12, above: true, avoiding: taken)
            if sizeLabel.frame != place { sizeLabel.frame = place }
            sizeLabel.text = text
            taken.append(place)
        } else {
            sizeLabel.text = nil
        }
        let showsBar = !state.finished && state.picked != nil && state.gesture == nil && !markedRects.isEmpty
        if showsBar {
            let place = OverlayGeometry.snap(
                WordsBarPlacement.frame(wordsBar.fittingSize, selected: markedRects, text: textRects, area: local(state.selection),
                                        in: edge, outsideGap: WordsBarPlacement.handleClearance, avoiding: taken),
                scale: display.scale
            )
            if wordsBar.frame != place { wordsBar.frame = place }
            taken.append(place)
            if !sizeLabel.isHidden, abs(place.maxY - sizeLabel.frame.maxY) <= 2 || abs(place.minY - sizeLabel.frame.minY) <= 2 {
                let aligned = OverlayGeometry.snap(
                    CGRect(x: sizeLabel.frame.minX, y: place.midY - sizeLabel.frame.height / 2,
                           width: sizeLabel.frame.width, height: sizeLabel.frame.height),
                    scale: display.scale
                )
                if edge.contains(aligned), !aligned.intersects(place) {
                    sizeLabel.frame = aligned
                }
            }
        }
        if wordsBar.isHidden == showsBar { wordsBar.isHidden = !showsBar }
    }

    private func aim(_ state: OverlayState, image: CGImage) {
        let target = state.aim
        guard !state.finished, state.loupe, OverlayGeometry.display(at: target, in: state.displays).id == display.id else {
            if !loupe.isHidden { loupe.isHidden = true }
            return
        }
        let pixel = RegionGeometry.pixel(at: target, display: display.frame, pixelSize: CGSize(width: image.width, height: image.height))
        loupe.show(LoupeContent(image: image, x: pixel.x, y: pixel.y, format: state.format))
        loupe.follow(local(target), in: bounds, scale: display.scale)
        if loupe.isHidden { loupe.isHidden = false }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit.isDescendant(of: wordsBar) { return hit }
        guard let editor = controller?.editor, let shown, shown.phase == .ready else { return self }
        if hit.isDescendant(of: editor.toolbar), hit !== editor.toolbar || !editor.toolbar.subviews.isEmpty { return hit }
        if shown.pickingColor { return self }
        let onHandle = Self.visibleHandle(at: global(convert(point, from: superview)), of: shown.selection) != nil
        // WHY: The editor answers only for its tool, its shapes and its selection. Everywhere else the press belongs to the words or the area.
        return editor.views.contains(where: hit.isDescendant) && !onHandle ? hit : self
    }

    override func mouseEntered(with event: NSEvent) {
        // WHY: The words being typed may sit on another display. Taking the keyboard would interrupt an unfinished Chinese word.
        if controller?.editor?.isEditingText != true { window?.makeKey() }
    }

    override func mouseMoved(with event: NSEvent) {
        controller?.modifiers(event.modifierFlags, isKeyChange: false)
        controller?.send(.pointer(global(event)))
    }

    // WHY: AppKit asks on entry and when views change under a resting pointer. Without an answer it would show the arrow.
    override func cursorUpdate(with event: NSEvent) { updateCursor(isPointerMove: false) }

    // WHY: The only place that decides the pointer's shape. The editor's canvas still answers for its own handles and ink.
    func updateCursor(isPointerMove: Bool) {
        guard let shown, display.frame.contains(shown.pointer) else { return }
        var next = shown.cursor(at: shown.pointer)
        if shown.gesture == nil, shown.phase == .ready {
            let spot = local(shown.pointer), hit = hitTest(superview.map { convert(spot, to: $0) } ?? spot)
            if let editor = controller?.editor, let hit, editor.views.contains(where: hit.isDescendant) {
                guard shown.editing.isArmed, !shown.editing.isTyping, !isPointerMove else { return }
                next = editor.activeTool == .text ? .iBeam : .crosshair
            } else if hit !== self {
                next = .arrow
            }
        }
        cursor = next
        if window?.isVisible == true { next.system.set() }
    }

    override func mouseDown(with event: NSEvent) {
        HUDTooltipController.shared.dismissImmediately()
        if window?.isKeyWindow == false { window?.makeKey() }
        window?.makeFirstResponder(self)
        controller?.modifiers(event.modifierFlags, isKeyChange: false)
        controller?.press(.mouseDown(global(event), clicks: event.clickCount))
    }
    override func mouseDragged(with event: NSEvent) { controller?.send(.mouseDragged(global(event))) }
    override func mouseUp(with event: NSEvent) { controller?.send(.mouseUp(global(event))) }
    override func rightMouseDown(with event: NSEvent) {
        HUDTooltipController.shared.dismissImmediately()
        controller?.rightClick()
    }
    override func otherMouseDown(with event: NSEvent) {
        HUDTooltipController.shared.dismissImmediately()
        if event.buttonNumber == 2 { controller?.press(.middleClick(global(event))) }
    }

    override func scrollWheel(with event: NSEvent) {
        HUDTooltipController.shared.dismissImmediately()
        // WHY: A trackpad keeps sending movement after the fingers lift. One swipe must not run through every depth.
        guard event.momentumPhase.isEmpty, event.scrollingDeltaY != 0 else { return }
        if event.phase == .began { scrolled = 0 }
        scrolled += event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : (event.scrollingDeltaY > 0 ? 16 : -16)
        guard abs(scrolled) >= 16 else { return }
        controller?.send(.scroll(outward: scrolled > 0))
        scrolled = 0
    }

    override func flagsChanged(with event: NSEvent) { controller?.modifiers(event.modifierFlags, isKeyChange: true) }

    private func modifiers(_ event: NSEvent) -> KeyChord.Modifiers {
        KeyChord.Modifiers(rawValue: UInt64(event.modifierFlags.rawValue)).intersection([.shift, .control, .option, .command])
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown { controller?.interruptShift() }
        guard event.type == .keyDown, event.modifierFlags.contains(.command), !(window?.firstResponder is NSTextView) else {
            return super.performKeyEquivalent(with: event)
        }
        return controller?.key(event, modifiers: modifiers(event)) ?? false
    }

    // WHY: An unhandled key would beep, and none of them belongs to the app under the frozen screen.
    override func keyDown(with event: NSEvent) {
        HUDTooltipController.shared.dismissImmediately()
        controller?.interruptShift()
        if event.keyCode == OverlayKeys.space {
            if !event.isARepeat { controller?.send(.space(true)) }
            return
        }
        if event.keyCode == 53 { escaped = event.timestamp }
        _ = controller?.key(event, modifiers: modifiers(event))
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == OverlayKeys.space { controller?.send(.space(false)) }
    }

    // WHY: One press leaves one level, even if AppKit reports the same Escape a second time this way.
    override func cancelOperation(_ sender: Any?) {
        if let escaped, NSApp.currentEvent?.timestamp == escaped { return }
        controller?.escape()
    }
}

private extension OverlayCursor {
    @MainActor var system: NSCursor {
        switch self {
        case .crosshair: .crosshair
        case .arrow: .arrow
        case .iBeam: .iBeam
        case .openHand: .openHand
        case .closedHand: .closedHand
        case .resize(let handle): .frameResize(position: handle.position, directions: .all)
        }
    }
}

private extension OverlayHandle {
    var position: NSCursor.FrameResizePosition {
        switch self {
        case .topLeft: .topLeft
        case .top: .top
        case .topRight: .topRight
        case .right: .right
        case .bottomRight: .bottomRight
        case .bottom: .bottom
        case .bottomLeft: .bottomLeft
        case .left: .left
        }
    }
}
