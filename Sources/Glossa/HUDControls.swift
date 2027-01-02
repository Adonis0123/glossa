import AppKit
import CoreGraphics
import GlossaCore
import SwiftUI

enum HUDVibrancy: Sendable, Equatable {
    case withinWindow
    case behindWindow
    case none
}

// WHY: Opaque capture overlays blur the frozen screenshot inside the window (.withinWindow), while transparent floating panels blur the live desktop (.behindWindow).
struct HUDVibrancyBacking: NSViewRepresentable {
    let vibrancy: HUDVibrancy
    let radius: CGFloat
    let isDark: Bool

    func makeNSView(context: Context) -> BackingView {
        let view = BackingView()
        view.apply(vibrancy: vibrancy, radius: radius, fallbackDark: isDark)
        return view
    }

    func updateNSView(_ nsView: BackingView, context: Context) {
        nsView.apply(vibrancy: vibrancy, radius: radius, fallbackDark: isDark)
    }

    final class BackingView: NSVisualEffectView {
        @MainActor private static var maskCache: [Int: NSImage] = [:]
        private var currentRadius: CGFloat = -1
        private var fallbackDark = false

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            state = .active
            isEmphasized = false
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            syncMaterial()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncMaterial()
        }

        func apply(vibrancy: HUDVibrancy, radius: CGFloat, fallbackDark: Bool) {
            self.fallbackDark = fallbackDark
            state = .active
            isEmphasized = false
            blendingMode = vibrancy == .behindWindow ? .behindWindow : .withinWindow
            syncMaterial()
            if abs(currentRadius - radius) > 0.01 {
                currentRadius = radius
                maskImage = Self.roundedMask(radius: radius)
            }
        }

        private func syncMaterial() {
            let dark = window != nil ? Theme.isDark(effectiveAppearance) : fallbackDark
            let target: Material = dark ? .hudWindow : .popover
            if material != target { material = target }
        }

        private static func roundedMask(radius: CGFloat) -> NSImage {
            let key = Int((max(radius, 0) * 100).rounded())
            if let cached = maskCache[key] { return cached }
            let r = max(radius, 1)
            let side = r * 2 + 2
            let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
                NSColor.black.setFill()
                NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
                return true
            }
            image.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
            image.resizingMode = .stretch
            maskCache[key] = image
            return image
        }
    }
}

// WHY: Even-odd cutout masks interior shadow pixels to alpha 0 so .withinWindow vibrancy blurs only the clean frozen picture underneath.
private struct HUDExteriorShadowCutout: Shape {
    let radius: CGFloat
    let inset: CGFloat

    func path(in rect: CGRect) -> Path {
        let inner = rect.insetBy(dx: inset, dy: inset)
        guard inner.width > 0, inner.height > 0 else { return Path() }
        let style: RoundedCornerStyle = radius * 2 >= min(inner.width, inner.height) - 0.5 ? .circular : .continuous
        var path = Path()
        path.addRect(rect)
        path.addPath(RoundedRectangle(cornerRadius: radius, style: style).path(in: inner))
        return path
    }
}

enum HUDSurfaceTier: Sendable, Equatable {
    case primary
    case secondary
}

// WHY: Top-lit 0.5pt specular inner bevel and 0pt inside slate/obsidian outer hairline keep frosted HUDs crisp without clipping at NSHostingView bounds.
struct HUDSurface<Content: View>: View {
    typealias Vibrancy = HUDVibrancy
    private static var shadowOutset: CGFloat { 64 }

    var radius: CGFloat
    var padding: CGFloat
    var vibrancy: HUDVibrancy
    var tier: HUDSurfaceTier
    var opaque: Bool
    var showsShadow: Bool
    private let content: Content
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme

    init(radius: CGFloat = Theme.HUD.Radius.bar, padding: CGFloat = 0,
         vibrancy: HUDVibrancy = .withinWindow, tier: HUDSurfaceTier = .primary,
         opaque: Bool = false, showsShadow: Bool = true,
         @ViewBuilder content: () -> Content) {
        self.radius = radius
        self.padding = padding
        self.vibrancy = vibrancy
        self.tier = tier
        self.opaque = opaque
        self.showsShadow = showsShadow
        self.content = content()
    }

    var body: some View {
        let outerWidth = Theme.HUD.outerKeylineWidth
        let cornerStyle: RoundedCornerStyle = radius >= 12 ? .circular : .continuous
        let shape = RoundedRectangle(cornerRadius: radius, style: cornerStyle)
        let innerShape = shape.inset(by: outerWidth)
        let reduces = reduceTransparency || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let highContrast = contrast == .increased || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let usesVibrancy = !opaque && !reduces && !highContrast && vibrancy != .none
        let fill: Color = switch (tier, opaque || reduces) {
        case (.primary, true): Theme.HUD.surfaceOpaque
        case (.primary, false): Theme.HUD.surface
        case (.secondary, true): Theme.HUD.subBarSurfaceOpaque
        case (.secondary, false): Theme.HUD.subBarSurface
        }
        let isDark = colorScheme == .dark
        content
            .padding(padding)
            .background {
                ZStack {
                    if showsShadow {
                        // WHY: Two independent outer capsule shadow casters prevent ambient blur from shadowing contact shadow and never smudge child cells.
                        ZStack {
                            shape
                                .fill(Color.black)
                                .shadow(
                                    color: Theme.HUD.Elevation.contactColor,
                                    radius: Theme.HUD.Elevation.contactRadius(dark: isDark),
                                    x: 0,
                                    y: Theme.HUD.Elevation.contactY
                                )
                            shape
                                .fill(Color.black)
                                .shadow(
                                    color: tier == .secondary ? Theme.HUD.Elevation.subBarAmbientColor : Theme.HUD.Elevation.ambientColor,
                                    radius: tier == .secondary ? Theme.HUD.Elevation.subBarRadius(dark: isDark) : Theme.HUD.Elevation.ambientRadius(dark: isDark),
                                    x: 0,
                                    y: tier == .secondary ? Theme.HUD.Elevation.subBarY : Theme.HUD.Elevation.ambientY(dark: isDark)
                                )
                        }
                        .padding(Self.shadowOutset)
                        .mask {
                            HUDExteriorShadowCutout(radius: radius, inset: Self.shadowOutset)
                                .fill(style: FillStyle(eoFill: true))
                        }
                        .padding(-Self.shadowOutset)
                        .allowsHitTesting(false)
                    }
                    if usesVibrancy {
                        HUDVibrancyBacking(vibrancy: vibrancy, radius: max(0, radius - outerWidth), isDark: isDark)
                            .clipShape(innerShape)
                            .allowsHitTesting(false)
                    }
                    innerShape.fill(fill)
                }
            }
            .overlay {
                if highContrast {
                    innerShape.strokeBorder(Theme.HUD.highContrastRim, lineWidth: Theme.HUD.innerRimHighContrastWidth)
                } else {
                    innerShape.strokeBorder(Theme.HUD.specularGradient, lineWidth: Theme.HUD.innerRimWidth)
                }
                shape.strokeBorder(Theme.HUD.outerKeyline, lineWidth: outerWidth)
            }
    }
}

extension HUDSurface where Content == EmptyView {
    // WHY: AppKit HUD pills and loupes draw directly in CGContext and must match SwiftUI HUDSurface's 4-way adaptive specular geometry pixel for pixel.
    nonisolated static func drawBezel(in bounds: CGRect, radius: CGFloat, fill: NSColor = Theme.HUD.nsBadgeFill,
                                      scale: CGFloat = 2, appearance: NSAppearance? = nil,
                                      context: CGContext? = NSGraphicsContext.current?.cgContext,
                                      flipped: Bool = NSGraphicsContext.current?.isFlipped ?? true) {
        guard let context, bounds.width > 1, bounds.height > 1 else { return }
        let resolvedAppearance = appearance ?? NSAppearance.currentDrawing()
        let pixel = 1 / max(scale, 1)
        let outerWidth = max(Theme.HUD.outerKeylineWidth, pixel)
        let bodyRect = bounds.insetBy(dx: outerWidth, dy: outerWidth)
        guard bodyRect.width > 0, bodyRect.height > 0 else { return }
        let bodyRadius = max(0, radius - outerWidth)
        let bodyPath = CGPath(roundedRect: bodyRect, cornerWidth: bodyRadius, cornerHeight: bodyRadius, transform: nil)

        resolvedAppearance.performAsCurrentDrawingAppearance {
            context.saveGState()
            let resolvedFill = fill.cgColor
            if resolvedFill.alpha > 0 {
                context.setFillColor(resolvedFill)
                context.addPath(bodyPath)
                context.fillPath()
            }

            let highContrast = Theme.Accessibility.current(for: resolvedAppearance).increasesContrast
            let innerWidth = highContrast ? Theme.HUD.innerRimHighContrastWidth : max(Theme.HUD.innerRimWidth, pixel)
            let innerInset = outerWidth + innerWidth / 2
            if bounds.width > innerInset * 2, bounds.height > innerInset * 2 {
                let innerRect = bounds.insetBy(dx: innerInset, dy: innerInset)
                let innerRadius = max(0, radius - innerInset)
                let innerPath = CGPath(roundedRect: innerRect, cornerWidth: innerRadius, cornerHeight: innerRadius, transform: nil)
                if highContrast {
                    context.setStrokeColor(Theme.HUD.nsHighContrastRim.cgColor)
                    context.setLineWidth(innerWidth)
                    context.addPath(innerPath)
                    context.strokePath()
                } else if let gradient = Theme.HUD.makeSpecularGradient(for: resolvedAppearance) {
                    let strokePath = innerPath.copy(strokingWithWidth: innerWidth, lineCap: .butt, lineJoin: .round, miterLimit: 10)
                    context.saveGState()
                    context.addPath(strokePath)
                    context.clip()
                    let top = CGPoint(x: bodyRect.midX, y: flipped ? bodyRect.minY : bodyRect.maxY)
                    let bottom = CGPoint(x: bodyRect.midX, y: flipped ? bodyRect.maxY : bodyRect.minY)
                    context.drawLinearGradient(gradient, start: top, end: bottom,
                                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                    context.restoreGState()
                }
            }

            let outerRect = bounds.insetBy(dx: outerWidth / 2, dy: outerWidth / 2)
            let outerRadius = max(0, radius - outerWidth / 2)
            context.setStrokeColor(Theme.HUD.nsOuterKeyline.cgColor)
            context.setLineWidth(outerWidth)
            context.addPath(CGPath(roundedRect: outerRect, cornerWidth: outerRadius, cornerHeight: outerRadius, transform: nil))
            context.strokePath()
            context.restoreGState()
        }
    }
}

extension View {
    func hudSurface(radius: CGFloat = Theme.HUD.Radius.bar, vibrancy: HUDVibrancy = .withinWindow,
                    opaque: Bool = false, showsShadow: Bool = true) -> some View {
        HUDSurface(radius: radius, padding: 0, vibrancy: vibrancy, opaque: opaque, showsShadow: showsShadow) { self }
    }
}

struct HUDButtonStyle: ButtonStyle {
    enum Role: Equatable {
        case standard
        case dismiss
        case primaryKeycap
        case elevatedChip
        case quietChip
    }

    nonisolated static let primaryKeycapWidth: CGFloat = Theme.HUD.Keycap.width
    nonisolated static let primaryKeycapSize: CGFloat = Theme.HUD.Keycap.size
    nonisolated static let primaryKeycapRadius: CGFloat = Theme.HUD.Keycap.radius

    var selected: Bool
    var role: Role
    var radius: CGFloat
    var drawsSelection: Bool
    var drawsHover: Bool

    nonisolated static func defaultRadius(for role: Role) -> CGFloat {
        switch role {
        case .primaryKeycap: Theme.HUD.Keycap.radius
        case .elevatedChip, .quietChip: Theme.HUD.Radius.compactCell
        case .standard, .dismiss: Theme.HUD.Radius.cell
        }
    }

    init(selected: Bool = false, prominent: Bool = false, radius: CGFloat? = nil, drawsSelection: Bool = true, drawsHover: Bool = true) {
        let resolvedRole: Role = prominent ? .primaryKeycap : .standard
        self.init(selected: selected, role: resolvedRole, radius: radius, drawsSelection: drawsSelection, drawsHover: drawsHover)
    }

    init(selected: Bool = false, role: Role, radius: CGFloat? = nil, drawsSelection: Bool = true, drawsHover: Bool = true) {
        self.selected = selected
        self.role = role
        self.radius = radius ?? Self.defaultRadius(for: role)
        self.drawsSelection = drawsSelection
        self.drawsHover = drawsHover
    }

    func makeBody(configuration: Configuration) -> some View {
        Cell(configuration: configuration, selected: selected, role: role, radius: radius,
             drawsSelection: drawsSelection, drawsHover: drawsHover)
    }

    private struct Cell: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        let role: Role
        let radius: CGFloat
        let drawsSelection: Bool
        let drawsHover: Bool
        @Environment(\.accessibilityReduceMotion) private var reducedMotion
        @Environment(\.accessibilityDifferentiateWithoutColor) private var distinguish
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.isEnabled) private var enabled
        @ViewState private var hovering = false

        private var keycapInteraction: Theme.HUD.Keycap.Interaction {
            if configuration.isPressed { return .pressed }
            return hovering ? .hover : .rest
        }

        private var foreground: Color {
            if role == .primaryKeycap {
                return Theme.HUD.Keycap.foreground(enabled: enabled)
            }
            guard enabled else { return Theme.HUD.disabled }
            switch role {
            case .primaryKeycap:
                return Theme.HUD.Keycap.foreground
            case .elevatedChip:
                return hovering || configuration.isPressed ? Theme.HUD.foreground : Theme.HUD.accent
            case .quietChip:
                return hovering || configuration.isPressed ? Theme.HUD.foreground : Theme.HUD.muted
            case .dismiss:
                return hovering || configuration.isPressed ? Theme.HUD.dismissHoverForeground : Theme.HUD.secondary
            case .standard:
                if selected && drawsSelection { return Theme.HUD.selectedForeground }
                return hovering || configuration.isPressed ? Theme.HUD.foreground : Theme.HUD.secondary
            }
        }

        private var fill: Color {
            switch role {
            case .primaryKeycap:
                return Theme.HUD.Keycap.fill(for: keycapInteraction, enabled: enabled)
            case .elevatedChip:
                if !enabled { return Theme.HUD.elevated }
                if configuration.isPressed { return Theme.HUD.pressed }
                return hovering ? Theme.HUD.hover : Theme.HUD.elevated
            case .quietChip:
                if !enabled { return .clear }
                if configuration.isPressed { return Theme.HUD.pressed }
                return hovering ? Theme.HUD.hover : .clear
            case .dismiss:
                if !enabled { return .clear }
                return hovering || configuration.isPressed ? Theme.HUD.dismissHoverFill : .clear
            case .standard:
                if !enabled { return .clear }
                if selected && drawsSelection { return Theme.HUD.selectedSurface }
                if configuration.isPressed { return Theme.HUD.pressed }
                return hovering && drawsHover ? Theme.HUD.hover : .clear
            }
        }

        var body: some View {
            let cornerStyle: RoundedCornerStyle = radius >= 12 ? .circular : .continuous
            let shape = RoundedRectangle(cornerRadius: radius, style: cornerStyle)
            let highContrast = contrast == .increased || distinguish || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let showsRaisedSelected = role == .standard && selected && drawsSelection && enabled
            configuration.label
                .foregroundStyle(foreground)
                .background {
                    if role == .primaryKeycap {
                        // WHY: Flat solid Arc UI confirm capsule uses pure fill colour with zero outer glow or inner bevel ring.
                        shape
                            .fill(Theme.HUD.Keycap.fill(for: keycapInteraction, enabled: enabled))
                            .overlay {
                                if enabled && highContrast {
                                    shape.strokeBorder(Theme.HUD.Keycap.foreground, lineWidth: 1)
                                }
                            }
                            .frame(width: Theme.HUD.Keycap.width, height: Theme.HUD.Keycap.height)
                    } else if showsRaisedSelected {
                        shape
                            .fill(fill)
                            .shadow(
                                color: highContrast ? .clear : Theme.HUD.selectedShadowColor,
                                radius: Theme.HUD.selectedShadowRadius,
                                x: 0,
                                y: Theme.HUD.selectedShadowY
                            )
                            .overlay {
                                if configuration.isPressed {
                                    shape.fill(Theme.HUD.pressed)
                                }
                            }
                    } else {
                        shape.fill(fill)
                    }
                }
                .overlay {
                    if showsRaisedSelected {
                        if highContrast {
                            shape.strokeBorder(Theme.HUD.selectedForeground, lineWidth: 1.0)
                        } else {
                            shape.strokeBorder(Theme.HUD.selectedRimGradient, lineWidth: 1.0)
                        }
                    }
                }
                .contentShape(Rectangle())
                .scaleEffect(configuration.isPressed && enabled && !reducedMotion ? (role == .primaryKeycap ? 0.97 : 0.96) : 1)
                .onHover { hovering = $0 }
                .animation(reducedMotion ? nil : (role == .primaryKeycap ? Theme.Motion.keycap : Theme.Motion.touch), value: hovering)
                .animation(reducedMotion ? nil : (role == .primaryKeycap ? Theme.Motion.keycap : Theme.Motion.touch), value: configuration.isPressed)
                .animation(reducedMotion || !drawsSelection ? nil : Theme.Motion.feedback, value: selected)
        }
    }
}

// WHY: Round ink dots inside rectangular tool boxes look misaligned; a concentric 18.5pt @ 1.25pt ring marks the active ink cleanly inside the 24x26pt slot.
struct HUDSwatchButtonStyle: ButtonStyle {
    var color: InkColor?
    var selected: Bool
    var cellWidth: CGFloat
    var cellHeight: CGFloat

    init(color: InkColor? = nil, selected: Bool, cellWidth: CGFloat = 24, cellHeight: CGFloat = 26) {
        self.color = color
        self.selected = selected
        self.cellWidth = cellWidth
        self.cellHeight = cellHeight
    }

    func makeBody(configuration: Configuration) -> some View {
        Swatch(configuration: configuration, color: color, selected: selected, cellWidth: cellWidth, cellHeight: cellHeight)
    }

    private struct Swatch: View {
        let configuration: ButtonStyleConfiguration
        let color: InkColor?
        let selected: Bool
        let cellWidth: CGFloat
        let cellHeight: CGFloat
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.accessibilityReduceMotion) private var reducedMotion
        @Environment(\.isEnabled) private var enabled
        @ViewState private var hovering = false

        var body: some View {
            ZStack {
                if let color {
                    Circle()
                        .fill(Color(cgColor: color.annotateCGColor))
                        .overlay {
                            Circle().strokeBorder(Theme.HUD.swatchBorder(for: color, colorScheme: colorScheme),
                                                  lineWidth: Theme.HUD.outerKeylineWidth)
                        }
                        .frame(width: 14, height: 14)
                        .frame(width: cellWidth, height: cellHeight)
                } else {
                    configuration.label
                }
                if selected {
                    Circle()
                        .stroke(Theme.HUD.swatchActiveRing, lineWidth: 1.25)
                        .frame(width: 18.5, height: 18.5)
                } else if hovering && enabled {
                    Circle()
                        .stroke(Theme.HUD.swatchHoverRing, lineWidth: 1.0)
                        .frame(width: 18.5, height: 18.5)
                }
            }
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed && enabled && !reducedMotion ? 0.95 : 1)
            .onHover { hovering = $0 }
            .animation(reducedMotion ? nil : Theme.Motion.touch, value: hovering)
            .animation(reducedMotion ? nil : Theme.Motion.touch, value: configuration.isPressed)
            .animation(reducedMotion ? nil : Theme.Motion.feedback, value: selected)
        }
    }
}

// WHY: Horizontal stroke-weight bars distinguish line thickness from round ink colour swatches sitting beside them on Tier 2.
struct HUDStrokeWeightIcon: View {
    static let weights: [CGFloat] = [1.6, 3.2, 5.2]
    let index: Int
    var width: CGFloat = 12

    var height: CGFloat {
        guard !Self.weights.isEmpty else { return 1.6 }
        return Self.weights[min(max(index, 0), Self.weights.count - 1)]
    }

    var body: some View {
        Capsule(style: .continuous)
            .frame(width: width, height: height)
    }
}

// WHY: SF Symbols mix thin slivers, dotted tickets and heavy 45%-fill checkerboards; an 18x18pt 1.6pt geometric vector set keeps optical mass uniform across every HUD control.
struct HUDIconView: View {
    enum Icon: String, CaseIterable, Sendable {
        case undo
        case redo
        case rectangle
        case ellipse
        case arrow
        case line
        case pen
        case highlighter
        case counter
        case text
        case redact
        case mosaic
        case blur
        case solid
        case eraser
        case outlineSquare
        case filledSquare
        case spotlightSquare
        case outlineCircle
        case filledCircle
        case spotlightCircle
        case curvedArrow
        case dimension
        case smartFill
        case brushRedact
        case translate
        case viewfinder
        case eyedropper
        case save
        case quickSave
        case pin
        case agent
        case close
        case confirm
        case copySheets
        case checkCircle
        case warningTriangle
        case noText
        case clickThrough

        nonisolated static let translateGlyph: Self = .translate
        nonisolated static let selectText: Self = .viewfinder
        nonisolated static let statusReading: Self = .viewfinder
        nonisolated static let statusSuccess: Self = .checkCircle
        nonisolated static let statusWarning: Self = .warningTriangle
        nonisolated static let checkmark: Self = .confirm

        nonisolated static func outline(ellipse: Bool) -> Self { ellipse ? .outlineCircle : .outlineSquare }
        nonisolated static func filled(ellipse: Bool) -> Self { ellipse ? .filledCircle : .filledSquare }
        nonisolated static func spotlight(ellipse: Bool) -> Self { ellipse ? .spotlightCircle : .spotlightSquare }
    }

    private enum Op {
        case stroke(CGPath, width: CGFloat = 1.6, alpha: CGFloat = 1)
        case fill(CGPath, alpha: CGFloat = 1, evenOdd: Bool = false)
    }

    let icon: Icon
    var size: CGFloat
    var color: Color?

    init(_ icon: Icon, size: CGFloat? = nil, color: Color? = nil) {
        self.icon = icon
        self.size = size ?? (icon == .confirm ? Theme.HUD.Keycap.glyphSize : 18)
        self.color = color
    }

    var body: some View {
        Canvas { context, canvasSize in
            let side = min(canvasSize.width, canvasSize.height)
            guard side > 0 else { return }
            let scale = side / 18
            let strokeScale = Self.opticalStrokeScale(for: side)
            var transform = CGAffineTransform(
                translationX: (canvasSize.width - side) / 2,
                y: (canvasSize.height - side) / 2
            ).scaledBy(x: scale, y: scale)
            let shading: GraphicsContext.Shading = color.map { .color($0) } ?? .foreground

            for op in Self.ops(for: icon) {
                switch op {
                case .stroke(let cgPath, let width, let alpha):
                    guard let scaled = cgPath.copy(using: &transform) else { continue }
                    var layer = context
                    if alpha < 1 { layer.opacity *= alpha }
                    layer.stroke(
                        Path(scaled),
                        with: shading,
                        style: StrokeStyle(lineWidth: width * strokeScale, lineCap: .round, lineJoin: .round)
                    )
                case .fill(let cgPath, let alpha, let evenOdd):
                    guard let scaled = cgPath.copy(using: &transform) else { continue }
                    var layer = context
                    if alpha < 1 { layer.opacity *= alpha }
                    layer.fill(Path(scaled), with: shading, style: FillStyle(eoFill: evenOdd))
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    nonisolated private static func opticalStrokeScale(for side: CGFloat) -> CGFloat {
        if side >= 15 { return side > 18 ? side / 18 : 1 }
        return (15.0 / 16.0) * max(side / 14, 0.75)
    }

    nonisolated static func draw(_ icon: Icon, in rect: CGRect, color: CGColor, context: CGContext, flipped: Bool = true) {
        let side = min(rect.width, rect.height)
        guard side > 0 else { return }
        let scale = side / 18
        let strokeScale = opticalStrokeScale(for: side)
        let originX = rect.minX + (rect.width - side) / 2
        let originY = rect.minY + (rect.height - side) / 2

        context.saveGState()
        if flipped {
            context.translateBy(x: originX, y: originY)
            context.scaleBy(x: scale, y: scale)
        } else {
            context.translateBy(x: originX, y: originY + side)
            context.scaleBy(x: scale, y: -scale)
        }
        context.setLineCap(.round)
        context.setLineJoin(.round)

        let baseAlpha = color.alpha
        for op in ops(for: icon) {
            switch op {
            case .stroke(let path, let width, let alpha):
                let resolved = alpha < 1 ? (color.copy(alpha: baseAlpha * alpha) ?? color) : color
                context.setStrokeColor(resolved)
                context.setLineWidth((width * strokeScale) / scale)
                context.addPath(path)
                context.strokePath()
            case .fill(let path, let alpha, let evenOdd):
                let resolved = alpha < 1 ? (color.copy(alpha: baseAlpha * alpha) ?? color) : color
                context.setFillColor(resolved)
                context.addPath(path)
                context.fillPath(using: evenOdd ? .evenOdd : .winding)
            }
        }
        context.restoreGState()
    }

    static func draw(_ icon: Icon, in rect: CGRect, color: NSColor,
                     context: CGContext? = NSGraphicsContext.current?.cgContext,
                     flipped: Bool = NSGraphicsContext.current?.isFlipped ?? true) {
        guard let context else { return }
        draw(icon, in: rect, color: color.cgColor, context: context, flipped: flipped)
    }

    static func image(_ icon: Icon, size: CGFloat = 18, color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(icon, in: rect, color: color.cgColor, context: context, flipped: true)
            return true
        }
    }

    nonisolated private static func build(_ body: (CGMutablePath) -> Void) -> CGPath {
        let path = CGMutablePath()
        body(path)
        return path
    }

    nonisolated private static func undoPath() -> CGPath {
        build { path in
            path.move(to: CGPoint(x: 5.0, y: 6.5))
            path.addLine(to: CGPoint(x: 11.0, y: 6.5))
            path.addArc(tangent1End: CGPoint(x: 14.5, y: 6.5), tangent2End: CGPoint(x: 14.5, y: 10.0), radius: 3.5)
            path.addArc(tangent1End: CGPoint(x: 14.5, y: 13.5), tangent2End: CGPoint(x: 11.0, y: 13.5), radius: 3.5)
            path.addLine(to: CGPoint(x: 7.5, y: 13.5))
            path.move(to: CGPoint(x: 7.8, y: 4.0))
            path.addLine(to: CGPoint(x: 4.8, y: 6.5))
            path.addLine(to: CGPoint(x: 7.8, y: 9.0))
        }
    }

    nonisolated private static func mosaicOps() -> [Op] {
        let outer = CGPath(roundedRect: CGRect(x: 2.8, y: 2.8, width: 12.4, height: 12.4), cornerWidth: 2.2, cornerHeight: 2.2, transform: nil)
        let grid = build { path in
            path.move(to: CGPoint(x: 6.93, y: 3.3))
            path.addLine(to: CGPoint(x: 6.93, y: 14.7))
            path.move(to: CGPoint(x: 11.07, y: 3.3))
            path.addLine(to: CGPoint(x: 11.07, y: 14.7))
            path.move(to: CGPoint(x: 3.3, y: 6.93))
            path.addLine(to: CGPoint(x: 14.7, y: 6.93))
            path.move(to: CGPoint(x: 3.3, y: 11.07))
            path.addLine(to: CGPoint(x: 14.7, y: 11.07))
        }
        let cells = build { path in
            path.addRoundedRect(in: CGRect(x: 3.4, y: 3.4, width: 3.53, height: 3.53), cornerWidth: 1.1, cornerHeight: 1.1)
            path.addRect(CGRect(x: 6.93, y: 6.93, width: 4.14, height: 4.14))
            path.addRoundedRect(in: CGRect(x: 11.07, y: 11.07, width: 3.53, height: 3.53), cornerWidth: 1.1, cornerHeight: 1.1)
        }
        return [
            .fill(cells, alpha: 0.26),
            .stroke(grid, width: 1.0, alpha: 0.45),
            .stroke(outer, width: 1.6),
        ]
    }

    nonisolated private static func ops(for icon: Icon) -> [Op] {
        switch icon {
        case .undo:
            return [.stroke(undoPath())]

        case .redo:
            var mirror = CGAffineTransform(translationX: 18, y: 0).scaledBy(x: -1, y: 1)
            return [.stroke(undoPath().copy(using: &mirror) ?? undoPath())]

        case .rectangle:
            return [.stroke(CGPath(roundedRect: CGRect(x: 2.5, y: 3.8, width: 13.0, height: 10.4), cornerWidth: 2.2, cornerHeight: 2.2, transform: nil))]

        case .ellipse:
            return [.stroke(CGPath(ellipseIn: CGRect(x: 2.8, y: 2.8, width: 12.4, height: 12.4), transform: nil))]

        case .arrow:
            return [.stroke(build { path in
                path.move(to: CGPoint(x: 3.8, y: 14.2))
                path.addLine(to: CGPoint(x: 13.8, y: 4.2))
                path.move(to: CGPoint(x: 8.6, y: 4.0))
                path.addLine(to: CGPoint(x: 14.0, y: 4.0))
                path.addLine(to: CGPoint(x: 14.0, y: 9.4))
            })]

        case .line:
            return [.stroke(build { path in
                path.move(to: CGPoint(x: 4.2, y: 13.8))
                path.addLine(to: CGPoint(x: 13.8, y: 4.2))
            })]

        case .pen:
            return [.stroke(build { path in
                path.move(to: CGPoint(x: 11.8, y: 3.0))
                path.addLine(to: CGPoint(x: 15.0, y: 6.2))
                path.addLine(to: CGPoint(x: 6.8, y: 14.4))
                path.addLine(to: CGPoint(x: 3.2, y: 14.8))
                path.addLine(to: CGPoint(x: 3.6, y: 11.2))
                path.closeSubpath()
                path.move(to: CGPoint(x: 10.2, y: 4.6))
                path.addLine(to: CGPoint(x: 13.4, y: 7.8))
            })]

        case .highlighter:
            let body = build { path in
                path.move(to: CGPoint(x: 11.2, y: 2.8))
                path.addLine(to: CGPoint(x: 15.2, y: 6.8))
                path.addLine(to: CGPoint(x: 8.4, y: 13.6))
                path.addLine(to: CGPoint(x: 4.4, y: 9.6))
                path.closeSubpath()
                path.move(to: CGPoint(x: 4.4, y: 9.6))
                path.addLine(to: CGPoint(x: 3.0, y: 13.0))
                path.addLine(to: CGPoint(x: 5.6, y: 14.4))
                path.addLine(to: CGPoint(x: 8.4, y: 13.6))
            }
            let swatch = build { path in
                path.move(to: CGPoint(x: 3.0, y: 15.6))
                path.addLine(to: CGPoint(x: 10.2, y: 15.6))
            }
            return [.stroke(swatch, width: 1.8, alpha: 0.35), .stroke(body, width: 1.6)]

        case .counter:
            let ring = CGPath(ellipseIn: CGRect(x: 2.7, y: 2.7, width: 12.6, height: 12.6), transform: nil)
            let numeral = build { path in
                path.move(to: CGPoint(x: 7.6, y: 7.2))
                path.addLine(to: CGPoint(x: 9.2, y: 5.8))
                path.addLine(to: CGPoint(x: 9.2, y: 12.4))
                path.move(to: CGPoint(x: 7.6, y: 12.4))
                path.addLine(to: CGPoint(x: 10.8, y: 12.4))
            }
            return [.stroke(ring, width: 1.6), .stroke(numeral, width: 1.5)]

        case .text:
            return [.stroke(build { path in
                path.move(to: CGPoint(x: 3.8, y: 5.6))
                path.addLine(to: CGPoint(x: 3.8, y: 3.8))
                path.addLine(to: CGPoint(x: 14.2, y: 3.8))
                path.addLine(to: CGPoint(x: 14.2, y: 5.6))
                path.move(to: CGPoint(x: 9.0, y: 3.8))
                path.addLine(to: CGPoint(x: 9.0, y: 14.4))
                path.move(to: CGPoint(x: 6.8, y: 14.4))
                path.addLine(to: CGPoint(x: 11.2, y: 14.4))
            })]

        case .redact, .mosaic:
            return mosaicOps()

        case .blur:
            let drop = build { path in
                path.move(to: CGPoint(x: 9.0, y: 3.2))
                path.addCurve(to: CGPoint(x: 13.2, y: 10.6), control1: CGPoint(x: 11.2, y: 6.1), control2: CGPoint(x: 13.2, y: 8.4))
                path.addArc(tangent1End: CGPoint(x: 13.2, y: 14.8), tangent2End: CGPoint(x: 9.0, y: 14.8), radius: 4.2)
                path.addArc(tangent1End: CGPoint(x: 4.8, y: 14.8), tangent2End: CGPoint(x: 4.8, y: 10.6), radius: 4.2)
                path.addCurve(to: CGPoint(x: 9.0, y: 3.2), control1: CGPoint(x: 4.8, y: 8.4), control2: CGPoint(x: 6.8, y: 6.1))
                path.closeSubpath()
            }
            let waves = build { path in
                path.move(to: CGPoint(x: 6.7, y: 10.1))
                path.addQuadCurve(to: CGPoint(x: 11.3, y: 10.1), control: CGPoint(x: 9.0, y: 9.3))
                path.move(to: CGPoint(x: 7.0, y: 12.2))
                path.addQuadCurve(to: CGPoint(x: 11.0, y: 12.2), control: CGPoint(x: 9.0, y: 13.0))
            }
            return [.stroke(waves, width: 1.2, alpha: 0.45), .stroke(drop, width: 1.6)]

        case .solid:
            let outer = CGPath(roundedRect: CGRect(x: 2.8, y: 4.0, width: 12.4, height: 10.0), cornerWidth: 2.0, cornerHeight: 2.0, transform: nil)
            let hatch = build { path in
                path.move(to: CGPoint(x: 4.6, y: 9.6))
                path.addLine(to: CGPoint(x: 9.4, y: 4.8))
                path.move(to: CGPoint(x: 5.8, y: 13.2))
                path.addLine(to: CGPoint(x: 13.4, y: 5.6))
                path.move(to: CGPoint(x: 10.2, y: 13.2))
                path.addLine(to: CGPoint(x: 14.2, y: 9.2))
            }
            return [.stroke(hatch, width: 1.25, alpha: 0.55), .stroke(outer, width: 1.6)]

        case .eraser:
            return [.stroke(build { path in
                path.move(to: CGPoint(x: 10.4, y: 3.2))
                path.addLine(to: CGPoint(x: 14.8, y: 7.6))
                path.addLine(to: CGPoint(x: 8.2, y: 14.2))
                path.addLine(to: CGPoint(x: 3.4, y: 14.2))
                path.addLine(to: CGPoint(x: 2.8, y: 10.8))
                path.closeSubpath()
                path.move(to: CGPoint(x: 6.6, y: 7.0))
                path.addLine(to: CGPoint(x: 11.0, y: 11.4))
                path.move(to: CGPoint(x: 8.2, y: 14.2))
                path.addLine(to: CGPoint(x: 15.0, y: 14.2))
            })]

        case .outlineSquare:
            return [.stroke(CGPath(roundedRect: CGRect(x: 3.2, y: 3.2, width: 11.6, height: 11.6), cornerWidth: 2.0, cornerHeight: 2.0, transform: nil))]

        case .filledSquare:
            return [.fill(CGPath(roundedRect: CGRect(x: 2.7, y: 2.7, width: 12.6, height: 12.6), cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))]

        case .spotlightSquare:
            let outer = CGPath(roundedRect: CGRect(x: 2.6, y: 2.6, width: 12.8, height: 12.8), cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)
            let inner = CGPath(roundedRect: CGRect(x: 5.7, y: 5.7, width: 6.6, height: 6.6), cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)
            let mask = build { path in path.addPath(outer); path.addPath(inner) }
            return [.fill(mask, alpha: 0.32, evenOdd: true), .stroke(outer, width: 1.2, alpha: 0.50), .stroke(inner, width: 1.6)]

        case .outlineCircle:
            return [.stroke(CGPath(ellipseIn: CGRect(x: 3.2, y: 3.2, width: 11.6, height: 11.6), transform: nil))]

        case .filledCircle:
            return [.fill(CGPath(ellipseIn: CGRect(x: 2.7, y: 2.7, width: 12.6, height: 12.6), transform: nil))]

        case .spotlightCircle:
            let outer = CGPath(roundedRect: CGRect(x: 2.6, y: 2.6, width: 12.8, height: 12.8), cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)
            let inner = CGPath(ellipseIn: CGRect(x: 5.4, y: 5.4, width: 7.2, height: 7.2), transform: nil)
            let mask = build { path in path.addPath(outer); path.addPath(inner) }
            return [.fill(mask, alpha: 0.32, evenOdd: true), .stroke(outer, width: 1.2, alpha: 0.50), .stroke(inner, width: 1.6)]

        case .curvedArrow:
            return [.stroke(build { path in
                path.move(to: CGPoint(x: 3.6, y: 14.0))
                path.addQuadCurve(to: CGPoint(x: 14.2, y: 5.2), control: CGPoint(x: 4.6, y: 4.8))
                path.move(to: CGPoint(x: 10.8, y: 2.4))
                path.addLine(to: CGPoint(x: 14.2, y: 5.2))
                path.addLine(to: CGPoint(x: 10.6, y: 8.2))
            })]

        case .dimension:
            let ticks = build { path in
                path.move(to: CGPoint(x: 2.6, y: 4.8))
                path.addLine(to: CGPoint(x: 2.6, y: 13.2))
                path.move(to: CGPoint(x: 15.4, y: 4.8))
                path.addLine(to: CGPoint(x: 15.4, y: 13.2))
            }
            let caliper = build { path in
                path.move(to: CGPoint(x: 5.2, y: 9.0))
                path.addLine(to: CGPoint(x: 12.8, y: 9.0))
                path.move(to: CGPoint(x: 7.4, y: 6.8))
                path.addLine(to: CGPoint(x: 5.0, y: 9.0))
                path.addLine(to: CGPoint(x: 7.4, y: 11.2))
                path.move(to: CGPoint(x: 10.6, y: 6.8))
                path.addLine(to: CGPoint(x: 13.0, y: 9.0))
                path.addLine(to: CGPoint(x: 10.6, y: 11.2))
            }
            return [.stroke(ticks, width: 1.6), .stroke(caliper, width: 1.5)]

        case .smartFill:
            let healed = CGPath(roundedRect: CGRect(x: 3.6, y: 5.8, width: 8.8, height: 7.8), cornerWidth: 1.4, cornerHeight: 1.4, transform: nil)
            let patch = build { path in
                path.move(to: CGPoint(x: 8.8, y: 5.0))
                path.addArc(tangent1End: CGPoint(x: 2.8, y: 5.0), tangent2End: CGPoint(x: 2.8, y: 7.0), radius: 2.0)
                path.addArc(tangent1End: CGPoint(x: 2.8, y: 14.4), tangent2End: CGPoint(x: 4.8, y: 14.4), radius: 2.0)
                path.addArc(tangent1End: CGPoint(x: 13.2, y: 14.4), tangent2End: CGPoint(x: 13.2, y: 12.4), radius: 2.0)
                path.addLine(to: CGPoint(x: 13.2, y: 9.2))
            }
            let star = build { path in
                path.move(to: CGPoint(x: 13.2, y: 2.2))
                path.addQuadCurve(to: CGPoint(x: 15.8, y: 4.8), control: CGPoint(x: 13.2, y: 4.8))
                path.addQuadCurve(to: CGPoint(x: 13.2, y: 7.4), control: CGPoint(x: 13.2, y: 4.8))
                path.addQuadCurve(to: CGPoint(x: 10.6, y: 4.8), control: CGPoint(x: 13.2, y: 4.8))
                path.addQuadCurve(to: CGPoint(x: 13.2, y: 2.2), control: CGPoint(x: 13.2, y: 4.8))
                path.closeSubpath()
            }
            return [.fill(healed, alpha: 0.22), .stroke(patch, width: 1.6), .stroke(star, width: 1.4)]

        case .brushRedact:
            let swath = build { path in
                path.move(to: CGPoint(x: 3.4, y: 15.2))
                path.addLine(to: CGPoint(x: 13.8, y: 15.2))
            }
            let handle = build { path in
                path.move(to: CGPoint(x: 13.2, y: 2.8))
                path.addLine(to: CGPoint(x: 15.2, y: 4.8))
                path.addLine(to: CGPoint(x: 10.4, y: 9.6))
                path.addLine(to: CGPoint(x: 8.4, y: 7.6))
                path.closeSubpath()
            }
            let bristles = build { path in
                path.move(to: CGPoint(x: 8.4, y: 7.6))
                path.addQuadCurve(to: CGPoint(x: 3.4, y: 13.4), control: CGPoint(x: 4.6, y: 8.8))
                path.addQuadCurve(to: CGPoint(x: 10.4, y: 9.6), control: CGPoint(x: 8.8, y: 13.0))
            }
            return [.stroke(swath, width: 2.0, alpha: 0.45), .stroke(handle, width: 1.5), .stroke(bristles, width: 1.6)]

        case .translate:
            return [.stroke(build { path in
                path.move(to: CGPoint(x: 2.6, y: 9.6))
                path.addLine(to: CGPoint(x: 5.0, y: 3.4))
                path.addLine(to: CGPoint(x: 7.4, y: 9.6))
                path.move(to: CGPoint(x: 3.4, y: 7.5))
                path.addLine(to: CGPoint(x: 6.6, y: 7.5))

                path.move(to: CGPoint(x: 12.2, y: 6.5))
                path.addLine(to: CGPoint(x: 12.7, y: 7.4))
                path.move(to: CGPoint(x: 9.5, y: 8.6))
                path.addLine(to: CGPoint(x: 15.5, y: 8.6))
                path.move(to: CGPoint(x: 14.0, y: 8.6))
                path.addQuadCurve(to: CGPoint(x: 9.6, y: 14.6), control: CGPoint(x: 13.1, y: 12.3))
                path.move(to: CGPoint(x: 10.7, y: 9.8))
                path.addQuadCurve(to: CGPoint(x: 15.4, y: 14.6), control: CGPoint(x: 12.5, y: 12.6))
            }, width: 1.5)]

        case .viewfinder:
            let corners = build { path in
                path.move(to: CGPoint(x: 3.2, y: 6.4))
                path.addArc(tangent1End: CGPoint(x: 3.2, y: 3.2), tangent2End: CGPoint(x: 6.4, y: 3.2), radius: 1.4)
                path.addLine(to: CGPoint(x: 6.4, y: 3.2))

                path.move(to: CGPoint(x: 11.6, y: 3.2))
                path.addArc(tangent1End: CGPoint(x: 14.8, y: 3.2), tangent2End: CGPoint(x: 14.8, y: 6.4), radius: 1.4)
                path.addLine(to: CGPoint(x: 14.8, y: 6.4))

                path.move(to: CGPoint(x: 3.2, y: 11.6))
                path.addArc(tangent1End: CGPoint(x: 3.2, y: 14.8), tangent2End: CGPoint(x: 6.4, y: 14.8), radius: 1.4)
                path.addLine(to: CGPoint(x: 6.4, y: 14.8))

                path.move(to: CGPoint(x: 11.6, y: 14.8))
                path.addArc(tangent1End: CGPoint(x: 14.8, y: 14.8), tangent2End: CGPoint(x: 14.8, y: 11.6), radius: 1.4)
                path.addLine(to: CGPoint(x: 14.8, y: 11.6))
            }
            let lines = build { path in
                path.move(to: CGPoint(x: 6.2, y: 7.5))
                path.addLine(to: CGPoint(x: 11.8, y: 7.5))
                path.move(to: CGPoint(x: 6.2, y: 10.5))
                path.addLine(to: CGPoint(x: 10.2, y: 10.5))
            }
            return [.stroke(corners, width: 1.6), .stroke(lines, width: 1.5)]

        case .eyedropper:
            let bulb = build { path in
                path.move(to: CGPoint(x: 9.76, y: 5.76))
                path.addLine(to: CGPoint(x: 11.56, y: 3.96))
                path.addArc(center: CGPoint(x: 12.8, y: 5.2), radius: 1.75, startAngle: -.pi * 0.75, endAngle: .pi * 0.25, clockwise: false)
                path.addLine(to: CGPoint(x: 12.24, y: 8.24))
                path.closeSubpath()
            }
            let pipette = build { path in
                path.move(to: CGPoint(x: 8.45, y: 4.45))
                path.addLine(to: CGPoint(x: 13.55, y: 9.55))
                path.move(to: CGPoint(x: 9.76, y: 5.76))
                path.addLine(to: CGPoint(x: 5.36, y: 10.16))
                path.addLine(to: CGPoint(x: 4.65, y: 12.15))
                path.addLine(to: CGPoint(x: 3.2, y: 14.8))
                path.addLine(to: CGPoint(x: 5.85, y: 13.35))
                path.addLine(to: CGPoint(x: 7.84, y: 12.64))
                path.addLine(to: CGPoint(x: 12.24, y: 8.24))
            }
            return [.fill(bulb, alpha: 0.24), .stroke(bulb, width: 1.6), .stroke(pipette, width: 1.6)]

        case .save:
            return [.stroke(build { path in
                path.move(to: CGPoint(x: 9.0, y: 3.2))
                path.addLine(to: CGPoint(x: 9.0, y: 10.6))
                path.move(to: CGPoint(x: 6.0, y: 7.8))
                path.addLine(to: CGPoint(x: 9.0, y: 10.8))
                path.addLine(to: CGPoint(x: 12.0, y: 7.8))

                path.move(to: CGPoint(x: 3.2, y: 11.2))
                path.addArc(tangent1End: CGPoint(x: 3.2, y: 14.4), tangent2End: CGPoint(x: 6.0, y: 14.4), radius: 1.5)
                path.addArc(tangent1End: CGPoint(x: 14.8, y: 14.4), tangent2End: CGPoint(x: 14.8, y: 11.2), radius: 1.5)
                path.addLine(to: CGPoint(x: 14.8, y: 11.2))
            })]

        case .quickSave:
            return [.stroke(build { path in
                path.move(to: CGPoint(x: 2.8, y: 5.8))
                path.addArc(tangent1End: CGPoint(x: 2.8, y: 4.2), tangent2End: CGPoint(x: 4.6, y: 4.2), radius: 1.4)
                path.addLine(to: CGPoint(x: 7.0, y: 4.2))
                path.addLine(to: CGPoint(x: 8.5, y: 5.8))
                path.addArc(tangent1End: CGPoint(x: 15.2, y: 5.8), tangent2End: CGPoint(x: 15.2, y: 7.6), radius: 1.4)
                path.addArc(tangent1End: CGPoint(x: 15.2, y: 13.8), tangent2End: CGPoint(x: 13.4, y: 13.8), radius: 1.4)
                path.addArc(tangent1End: CGPoint(x: 2.8, y: 13.8), tangent2End: CGPoint(x: 2.8, y: 12.0), radius: 1.4)
                path.closeSubpath()
            })]

        case .pin:
            return [.stroke(build { path in
                path.move(to: CGPoint(x: 6.0, y: 3.4))
                path.addLine(to: CGPoint(x: 12.0, y: 3.4))
                path.move(to: CGPoint(x: 7.0, y: 3.4))
                path.addLine(to: CGPoint(x: 6.6, y: 7.1))
                path.addLine(to: CGPoint(x: 4.6, y: 9.6))
                path.addLine(to: CGPoint(x: 13.4, y: 9.6))
                path.addLine(to: CGPoint(x: 11.4, y: 7.1))
                path.addLine(to: CGPoint(x: 11.0, y: 3.4))
                path.move(to: CGPoint(x: 9.0, y: 9.8))
                path.addLine(to: CGPoint(x: 9.0, y: 14.8))
            })]

        case .agent:
            let bubble = build { path in
                path.move(to: CGPoint(x: 6.2, y: 12.4))
                path.addLine(to: CGPoint(x: 6.2, y: 15.2))
                path.addLine(to: CGPoint(x: 9.4, y: 12.4))
                path.addArc(tangent1End: CGPoint(x: 15.0, y: 12.4), tangent2End: CGPoint(x: 15.0, y: 3.4), radius: 2.0)
                path.addArc(tangent1End: CGPoint(x: 15.0, y: 3.4), tangent2End: CGPoint(x: 3.0, y: 3.4), radius: 2.0)
                path.addArc(tangent1End: CGPoint(x: 3.0, y: 3.4), tangent2End: CGPoint(x: 3.0, y: 12.4), radius: 2.0)
                path.addArc(tangent1End: CGPoint(x: 3.0, y: 12.4), tangent2End: CGPoint(x: 6.2, y: 12.4), radius: 2.0)
                path.closeSubpath()
            }
            let lines = build { path in
                path.move(to: CGPoint(x: 6.2, y: 6.6))
                path.addLine(to: CGPoint(x: 11.8, y: 6.6))
                path.move(to: CGPoint(x: 6.2, y: 9.3))
                path.addLine(to: CGPoint(x: 9.8, y: 9.3))
            }
            return [.stroke(bubble, width: 1.6), .stroke(lines, width: 1.5)]

        case .close:
            return [.stroke(build { path in
                path.move(to: CGPoint(x: 4.6, y: 4.6))
                path.addLine(to: CGPoint(x: 13.4, y: 13.4))
                path.move(to: CGPoint(x: 13.4, y: 4.6))
                path.addLine(to: CGPoint(x: 4.6, y: 13.4))
            })]

        case .confirm:
            return [.stroke(build { path in
                path.move(to: CGPoint(x: 5.0, y: 9.4))
                path.addLine(to: CGPoint(x: 7.8, y: 12.2))
                path.addLine(to: CGPoint(x: 13.4, y: 6.0))
            }, width: 2.1)]

        case .copySheets:
            let front = CGPath(roundedRect: CGRect(x: 6.0, y: 5.6, width: 8.6, height: 9.2), cornerWidth: 1.8, cornerHeight: 1.8, transform: nil)
            let back = build { path in
                path.move(to: CGPoint(x: 6.0, y: 12.0))
                path.addArc(tangent1End: CGPoint(x: 3.4, y: 12.0), tangent2End: CGPoint(x: 3.4, y: 9.8), radius: 1.8)
                path.addArc(tangent1End: CGPoint(x: 3.4, y: 3.2), tangent2End: CGPoint(x: 5.6, y: 3.2), radius: 1.8)
                path.addArc(tangent1End: CGPoint(x: 11.6, y: 3.2), tangent2End: CGPoint(x: 11.6, y: 5.6), radius: 1.8)
                path.addLine(to: CGPoint(x: 11.6, y: 5.6))
            }
            return [.stroke(back, width: 1.6), .stroke(front, width: 1.6)]

        case .checkCircle:
            let ring = CGPath(ellipseIn: CGRect(x: 2.6, y: 2.6, width: 12.8, height: 12.8), transform: nil)
            let check = build { path in
                path.move(to: CGPoint(x: 6.0, y: 9.2))
                path.addLine(to: CGPoint(x: 8.1, y: 11.3))
                path.addLine(to: CGPoint(x: 12.2, y: 6.9))
            }
            return [.stroke(ring, width: 1.6), .stroke(check, width: 1.6)]

        case .warningTriangle:
            let triangle = build { path in
                path.move(to: CGPoint(x: 9.0, y: 14.2))
                path.addArc(tangent1End: CGPoint(x: 2.8, y: 14.2), tangent2End: CGPoint(x: 5.9, y: 8.6), radius: 1.3)
                path.addArc(tangent1End: CGPoint(x: 9.0, y: 3.0), tangent2End: CGPoint(x: 12.1, y: 8.6), radius: 1.3)
                path.addArc(tangent1End: CGPoint(x: 15.2, y: 14.2), tangent2End: CGPoint(x: 9.0, y: 14.2), radius: 1.3)
                path.closeSubpath()
                path.move(to: CGPoint(x: 9.0, y: 7.4))
                path.addLine(to: CGPoint(x: 9.0, y: 10.3))
            }
            let dot = CGPath(ellipseIn: CGRect(x: 8.1, y: 11.9, width: 1.8, height: 1.8), transform: nil)
            return [.stroke(triangle, width: 1.6), .fill(dot)]

        case .noText:
            let page = build { path in
                path.move(to: CGPoint(x: 4.4, y: 12.6))
                path.addArc(tangent1End: CGPoint(x: 4.4, y: 3.2), tangent2End: CGPoint(x: 7.0, y: 3.2), radius: 1.4)
                path.addLine(to: CGPoint(x: 11.0, y: 3.2))
                path.addLine(to: CGPoint(x: 13.6, y: 5.8))
                path.addArc(tangent1End: CGPoint(x: 13.6, y: 14.8), tangent2End: CGPoint(x: 11.0, y: 14.8), radius: 1.4)
                path.addLine(to: CGPoint(x: 6.2, y: 14.8))
            }
            let slash = build { path in
                path.move(to: CGPoint(x: 3.4, y: 14.6))
                path.addLine(to: CGPoint(x: 14.6, y: 3.4))
            }
            return [.stroke(page, width: 1.5, alpha: 0.72), .stroke(slash, width: 1.6)]

        case .clickThrough:
            let arrow = build { path in
                path.move(to: CGPoint(x: 5.0, y: 3.4))
                path.addLine(to: CGPoint(x: 5.0, y: 13.4))
                path.addLine(to: CGPoint(x: 7.8, y: 10.8))
                path.addLine(to: CGPoint(x: 10.0, y: 14.6))
                path.move(to: CGPoint(x: 5.0, y: 3.4))
                path.addLine(to: CGPoint(x: 12.2, y: 9.8))
                path.addLine(to: CGPoint(x: 8.8, y: 10.0))
            }
            let slash = build { path in
                path.move(to: CGPoint(x: 3.4, y: 14.6))
                path.addLine(to: CGPoint(x: 14.6, y: 3.4))
            }
            return [.stroke(arrow, width: 1.5, alpha: 0.72), .stroke(slash, width: 1.6)]
        }
    }
}

extension AnnotateTool {
    nonisolated var hudIcon: HUDIconView.Icon {
        switch self {
        case .rectangle: .rectangle
        case .ellipse: .ellipse
        case .line: .arrow
        case .pen: .pen
        case .highlighter: .highlighter
        case .counter: .counter
        case .text: .text
        case .redact: .redact
        case .eraser: .eraser
        }
    }
}

extension SnipOutput {
    nonisolated var hudIcon: HUDIconView.Icon {
        switch self {
        case .copy: .confirm
        case .save: .save
        case .quickSave: .quickSave
        case .pin: .pin
        case .agent: .agent
        case .text(.translate): .translate
        case .text(.selectText): .viewfinder
        }
    }
}
