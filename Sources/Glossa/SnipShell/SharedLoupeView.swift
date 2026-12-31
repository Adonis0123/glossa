import AppKit
import GlossaCore

// WHY: The overlay and the pins show the same loupe, so one pixel can never read differently in the two places.
struct LoupeContent {
    var image: CGImage
    // WHY: Pixels from the top left. They may lie outside the picture, where there is nothing to read.
    var x: Int
    var y: Int
    var format = ColorFormat.rgb
    // WHY: Only the turn and mirroring of a pin. The magnified pixels must lie the way the user sees them.
    var orientation = CGAffineTransform.identity

    func isSame(as other: Self) -> Bool {
        image === other.image && x == other.x && y == other.y && format == other.format && orientation == other.orientation
    }
}

// WHY: Points count from the top left and grow downward, as in the overlay and in pin geometry.
struct LoupePlacement: Equatable {
    static let gap: CGFloat = 20
    // WHY: Without some slack the loupe jumps from side to side while the pointer moves along the edge of a display.
    static let slack: CGFloat = 16

    private(set) var isLeft = false, isAbove = false
    private var bounds = CGRect.null

    mutating func origin(for size: CGSize, pointer: CGPoint, in bounds: CGRect, scale: CGFloat) -> CGPoint {
        // WHY: Another display starts fresh. A side chosen at the last one's edge means nothing here.
        if bounds != self.bounds { self = Self(); self.bounds = bounds }
        func place(_ flipped: inout Bool, _ pointer: CGFloat, _ length: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            let after = pointer + Self.gap, before = pointer - Self.gap - length
            let room = high - (after + length)
            // WHY: Without room on the other side either, it slides along the edge. Turning would throw it across the picture.
            if before < low || room >= Self.slack { flipped = false } else if room < 0 { flipped = true }
            return max(low, min(flipped ? before : after, high - length))
        }
        let x = place(&isLeft, pointer.x, size.width, bounds.minX, bounds.maxX), y = place(&isAbove, pointer.y, size.height, bounds.minY, bounds.maxY)
        return OverlayGeometry.snap(CGRect(origin: CGPoint(x: x, y: y), size: size), scale: scale).origin
    }
}

// WHY: The host moves it on every pointer event, so it redraws only when the pixel or the format changes.
final class SharedLoupeView: NSView {
    static let cells = 19
    static let cell: CGFloat = 8
    static let size = CGSize(width: CGFloat(cells) * cell, height: CGFloat(cells) * cell + 56)

    private(set) var content: LoupeContent?
    private(set) var sample: PixelSample?
    private(set) var placement = LoupePlacement()
    private(set) var redraws = 0

    init() {
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.stopAnimating()
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    // WHY: The loupe follows the pointer, so it must never take a click meant for the picture.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var colorText: String? { sample.flatMap { sample in content.map { $0.format.text(sample) } } }

    func show(_ next: LoupeContent?) {
        switch (content, next) {
        case (nil, nil): return
        case (let old?, let new?) where old.isSame(as: new): return
        default: break
        }
        // WHY: Switching the format keeps the pixel, and converting its colour again would be wasted work.
        if let old = content, let new = next, old.image === new.image, old.x == new.x, old.y == new.y {} else {
            sample = next.flatMap { PixelSample($0.image, x: $0.x, y: $0.y) }
        }
        content = next
        redraws += 1
        needsDisplay = true
    }

    // WHY: A pin shows the loupe in its own window and converts the returned origin itself. Only a flipped superview shares these coordinates.
    @discardableResult
    func follow(_ pointer: CGPoint, in bounds: CGRect, scale: CGFloat) -> CGPoint {
        let origin = placement.origin(for: Self.size, pointer: pointer, in: bounds, scale: scale)
        if superview?.isFlipped == true, frame.origin != origin { setFrameOrigin(origin) }
        return origin
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance { drawLoupe(in: context) }
    }

    private func drawLoupe(in context: CGContext) {
        let side = CGFloat(Self.cells) * Self.cell, grid = CGRect(x: 0, y: 0, width: side, height: side)
        let scale = max(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2, 1)
        let line = 1 / scale
        let outerWidth = max(Theme.HUD.outerKeylineWidth, line)
        let bodyRect = bounds.insetBy(dx: outerWidth, dy: outerWidth)
        let bodyRadius = max(0, Theme.HUD.Radius.bar - outerWidth)
        context.saveGState()
        context.addPath(CGPath(roundedRect: bodyRect, cornerWidth: bodyRadius, cornerHeight: bodyRadius, transform: nil))
        context.clip()
        // WHY: A pin may contain transparent pixels or end halfway through the grid. Neither should reveal content behind the loupe.
        context.setFillColor(Theme.HUD.Loupe.outOfBoundsFill.cgColor)
        context.fill(grid)
        drawPixels(in: grid, context)
        drawGuides(on: grid, bodyRect: bodyRect, bodyRadius: bodyRadius, line: line, context)
        context.setFillColor(Theme.HUD.nsSurfaceOpaque.cgColor)
        context.fill(CGRect(x: 0, y: grid.maxY, width: bounds.width, height: bounds.height - grid.maxY))
        context.setFillColor(Theme.HUD.nsDivider.cgColor)
        context.fill(CGRect(x: 0, y: grid.maxY, width: bounds.width, height: line))
        drawReadout(below: grid, line: line, context)
        context.restoreGState()
        HUDSurface.drawBezel(in: bounds, radius: Theme.HUD.Radius.bar, fill: .clear, scale: scale,
                             appearance: effectiveAppearance, context: context, flipped: true)
    }

    // WHY: Cropping first keeps the cost the same for a small pin and a 6K display. Core Graphics draws images bottom-up.
    private func drawPixels(in grid: CGRect, _ context: CGContext) {
        guard let content else { return }
        let half = Self.cells / 2
        let wanted = CGRect(x: CGFloat(content.x) - CGFloat(half), y: CGFloat(content.y) - CGFloat(half), width: CGFloat(Self.cells), height: CGFloat(Self.cells))
        let source = wanted.intersection(CGRect(x: 0, y: 0, width: content.image.width, height: content.image.height))
        guard !source.isEmpty, let patch = content.image.cropping(to: source) else { return }
        context.saveGState()
        context.clip(to: grid)
        // WHY: Each source pixel becomes one flat square. Smoothing would invent colours the screen never showed.
        context.interpolationQuality = .none
        context.translateBy(x: grid.midX, y: grid.midY)
        context.concatenate(content.orientation)
        context.scaleBy(x: Self.cell, y: -Self.cell)
        context.draw(patch, in: CGRect(x: source.minX - wanted.midX, y: wanted.midY - source.maxY, width: source.width, height: source.height))
        context.restoreGState()
    }

    // WHY: Neutral dual-tone rails frame the target row and column outside the center reticle without tinting sampled pixels.
    private func drawGuides(on grid: CGRect, bodyRect: CGRect, bodyRadius: CGFloat, line: CGFloat, _ context: CGContext) {
        let cell = Self.cell, halfIndex = Self.cells / 2, half = CGFloat(halfIndex)
        let center = CGRect(x: half * cell, y: half * cell, width: cell, height: cell)
        let reticleOuter = center.insetBy(dx: -2 * line, dy: -2 * line)

        context.setFillColor(Theme.HUD.Loupe.pixelGrid.cgColor)
        for index in 1..<Self.cells where index != halfIndex && index != halfIndex + 1 {
            let pos = CGFloat(index) * cell
            context.fill(CGRect(x: pos, y: 0, width: line, height: grid.height))
            context.fill(CGRect(x: 0, y: pos, width: grid.width, height: line))
        }

        let leftWidth = max(0, reticleOuter.minX), rightX = reticleOuter.maxX, rightWidth = max(0, grid.maxX - rightX)
        let topHeight = max(0, reticleOuter.minY), bottomY = reticleOuter.maxY, bottomHeight = max(0, grid.maxY - bottomY)
        context.setFillColor(Theme.HUD.Loupe.guideDark.cgColor)
        context.fill([
            CGRect(x: 0, y: center.minY - 2 * line, width: leftWidth, height: line),
            CGRect(x: rightX, y: center.minY - 2 * line, width: rightWidth, height: line),
            CGRect(x: 0, y: center.maxY + line, width: leftWidth, height: line),
            CGRect(x: rightX, y: center.maxY + line, width: rightWidth, height: line),
            CGRect(x: center.minX - 2 * line, y: 0, width: line, height: topHeight),
            CGRect(x: center.minX - 2 * line, y: bottomY, width: line, height: bottomHeight),
            CGRect(x: center.maxX + line, y: 0, width: line, height: topHeight),
            CGRect(x: center.maxX + line, y: bottomY, width: line, height: bottomHeight),
        ])
        context.setFillColor(Theme.HUD.Loupe.guideLight.cgColor)
        context.fill([
            CGRect(x: 0, y: center.minY - line, width: leftWidth, height: line),
            CGRect(x: rightX, y: center.minY - line, width: rightWidth, height: line),
            CGRect(x: 0, y: center.maxY, width: leftWidth, height: line),
            CGRect(x: rightX, y: center.maxY, width: rightWidth, height: line),
            CGRect(x: center.minX - line, y: 0, width: line, height: topHeight),
            CGRect(x: center.minX - line, y: bottomY, width: line, height: bottomHeight),
            CGRect(x: center.maxX, y: 0, width: line, height: topHeight),
            CGRect(x: center.maxX, y: bottomY, width: line, height: bottomHeight),
        ])

        let borderRect = CGRect(x: bodyRect.minX, y: bodyRect.minY, width: bodyRect.width, height: grid.maxY - bodyRect.minY)
            .insetBy(dx: line / 2, dy: line / 2)
        if borderRect.width > 0, borderRect.height > 0 {
            let r = min(max(0, bodyRadius - line / 2), borderRect.width / 2, borderRect.height / 2)
            let borderPath = CGMutablePath()
            borderPath.move(to: CGPoint(x: borderRect.minX, y: borderRect.maxY))
            borderPath.addLine(to: CGPoint(x: borderRect.minX, y: borderRect.minY + r))
            borderPath.addArc(tangent1End: CGPoint(x: borderRect.minX, y: borderRect.minY),
                              tangent2End: CGPoint(x: borderRect.minX + r, y: borderRect.minY), radius: r)
            borderPath.addLine(to: CGPoint(x: borderRect.maxX - r, y: borderRect.minY))
            borderPath.addArc(tangent1End: CGPoint(x: borderRect.maxX, y: borderRect.minY),
                              tangent2End: CGPoint(x: borderRect.maxX, y: borderRect.minY + r), radius: r)
            borderPath.addLine(to: CGPoint(x: borderRect.maxX, y: borderRect.maxY))
            borderPath.closeSubpath()
            context.setLineWidth(line)
            context.setStrokeColor(Theme.HUD.Loupe.gridBorder.cgColor)
            context.addPath(borderPath)
            context.strokePath()
        }

        context.setLineWidth(line)
        context.setStrokeColor(Theme.HUD.Loupe.reticleDark.cgColor)
        context.stroke(center.insetBy(dx: -line * 1.5, dy: -line * 1.5))
        context.setStrokeColor(Theme.HUD.Loupe.reticleLight.cgColor)
        context.stroke(center.insetBy(dx: -line / 2, dy: -line / 2))
    }

    static var footer: String { UIStrings.text("C copy · ⇧ RGB/HEX", "C 复制 · ⇧ RGB/HEX") }

    private func drawReadout(below grid: CGRect, line: CGFloat, _ context: CGContext) {
        let swatch = CGRect(x: 8, y: grid.maxY + 7, width: 26, height: 26)
        let swatchRadius = Theme.HUD.Radius.swatch
        if let sample {
            context.setFillColor(CGColor(srgbRed: sample.sRGB.red, green: sample.sRGB.green, blue: sample.sRGB.blue, alpha: 1))
            context.addPath(CGPath(roundedRect: swatch, cornerWidth: swatchRadius, cornerHeight: swatchRadius, transform: nil))
            context.fillPath()
        }
        let border = sample.map { Theme.HUD.nsSwatchBorder(for: $0.sRGB, dark: Theme.isDark(effectiveAppearance)) } ?? Theme.HUD.nsSwatchBorder
        let strokeRadius = max(0, swatchRadius - line / 2)
        context.setLineWidth(line)
        context.setStrokeColor(border.cgColor)
        context.addPath(CGPath(roundedRect: swatch.insetBy(dx: line / 2, dy: line / 2),
                               cornerWidth: strokeRadius, cornerHeight: strokeRadius, transform: nil))
        context.strokePath()
        // WHY: Outside the picture there is no colour. A dash is honest, black would look like a reading.
        let value = sample.flatMap { sample in content?.format.label(sample) } ?? "–"
        let place = sample == nil ? "–" : content.map { "(\($0.x), \($0.y))" } ?? "–"
        func write(_ text: String, x: CGFloat, y: CGFloat, color: NSColor) {
            (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: Theme.FontSize.xs, weight: .medium),
                .foregroundColor: color,
            ])
        }
        write(value, x: swatch.maxX + 8, y: grid.maxY + 6, color: Theme.HUD.nsForeground)
        write(place, x: swatch.maxX + 8, y: grid.maxY + 20, color: Theme.HUD.nsSecondary)
        write(Self.footer, x: 8, y: grid.maxY + 38, color: Theme.HUD.nsMuted)
    }
}
