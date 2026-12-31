import AppKit
import GlossaCore
import SwiftUI

@MainActor
final class CopyToast {
    static let windowLevel = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)

    private(set) var panel: SelectionFloatWindow?
    private(set) lazy var pill = CopyToastPill()
    private var expiry: Task<Void, Never>?

    func show(_ text: String, succeeded: Bool, at point: NSPoint) {
        show(succeeded ? UIStrings.Popover.copied : UIStrings.Popover.copyFailed, text, succeeded: succeeded, at: point)
    }

    func show(_ title: String, _ text: String, succeeded: Bool, at point: NSPoint) {
        guard !succeeded || !text.isEmpty else { dismiss(); return }
        present(title, text, state: succeeded ? .success : .failure, at: point)
        #if DEBUG
        if PreviewSnapshots.isRendering { return }
        #endif
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1.2)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    // WHY: The full-display warm-up is silent. Only a requested crop or a pin that is still reading after 100 ms needs feedback.
    static func whileReading<T: Sendable>(_ read: @Sendable () async throws -> T) async throws -> T {
        let toast = CopyToast()
        let delay = Task {
            try await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, NSApp != nil else { return }
            toast.present(UIStrings.Popover.reading, "", state: .reading, at: NSEvent.mouseLocation)
        }
        defer { delay.cancel(); toast.dismiss() }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await read()
        } onCancel: {
            delay.cancel()
            Task { @MainActor in toast.dismiss() }
        }
    }

    func dismiss() {
        expiry?.cancel()
        expiry = nil
        panel?.orderOut(nil)
    }

    static func placement(near point: CGPoint, screens: [(frame: CGRect, visible: CGRect)]) -> CGRect? {
        // WHY: The right edge belongs to the neighbouring screen in CGRect.contains, even when SnipToast supplied this exact corner.
        screens.first { $0.visible.maxX == point.x && $0.visible.minY == point.y }?.visible
            ?? screens.first { $0.frame.contains(point) }?.visible
    }

    private func present(_ title: String, _ text: String, state: CopyToastPill.State, at point: CGPoint) {
        let screens = NSScreen.screens.map { (frame: $0.frame, visible: $0.visibleFrame) }
        guard let visible = Self.placement(near: point, screens: screens) ?? NSScreen.main?.visibleFrame else { return }
        expiry?.cancel()
        let area = visible.insetBy(dx: 16, dy: 16)
        let size = pill.configure(title, text, state: state, maximumWidth: area.width)
        let frame = CGRect(x: floor(area.maxX - size.width), y: ceil(area.minY), width: size.width, height: size.height)
        let panel = panel ?? SelectionFloatWindow(contentRect: frame)
        if self.panel == nil {
            self.panel = panel
            panel.contentView = CopyToastBackdrop(pill, size: frame.size)
            panel.ignoresMouseEvents = true
            panel.animationBehavior = .none
        }
        panel.level = Self.windowLevel
        panel.setFrame(frame, display: true)
        (panel.contentView as? CopyToastBackdrop)?.glass.refresh()
        panel.invalidateShadow()
        #if DEBUG
        if PreviewSnapshots.stage(panel) { return }
        #endif
        panel.orderFrontRegardless()
        if state != .reading {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: "\(title) \(pill.detail.stringValue)", .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }
}

// WHY: HUDSurface owns the glass of SwiftUI bars. A pill drawn by AppKit, or one with circular ends, needs the same desktop blur below its own fill.
final class DesktopGlass: NSVisualEffectView {
    init(radius: CGFloat) {
        super.init(frame: .zero)
        let side = radius * 2 + 1
        let mask = NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        mask.resizingMode = .stretch
        maskImage = mask
        blendingMode = .behindWindow
        state = .active
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    func refresh() {
        material = Theme.isDark(effectiveAppearance) ? .hudWindow : .popover
        let access = Theme.Accessibility.current(for: effectiveAppearance)
        alphaValue = access.increasesContrast || access.reducesTransparency ? 0 : 1
    }
}

final class CopyToastBackdrop: NSView {
    let glass = DesktopGlass(radius: Theme.HUD.Radius.compactBar)

    init(_ pill: CopyToastPill, size: CGSize) {
        super.init(frame: CGRect(origin: .zero, size: size))
        for view in [glass, pill] {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

final class CopyToastPill: NSView {
    enum State { case success, failure, reading }
    private static let glyphRect = CGRect(x: 12, y: 8.5, width: 15, height: 15)
    private let title = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: "")
    private(set) var state = State.success
    private(set) var swatch: InkColor?

    init() {
        super.init(frame: .zero)
        title.font = .systemFont(ofSize: Theme.FontSize.sm, weight: .semibold)
        detail.font = .systemFont(ofSize: Theme.FontSize.sm)
        detail.lineBreakMode = .byTruncatingMiddle
        detail.usesSingleLineMode = true
        for view in [title, detail] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func configure(_ heading: String, _ text: String, state: State, maximumWidth: CGFloat) -> CGSize {
        self.state = state
        title.textColor = Theme.HUD.nsForeground
        detail.textColor = Theme.HUD.nsSecondary
        title.stringValue = heading
        let preview = text.utf8.count > 256 ? String(text.prefix(56)) + "…" + String(text.suffix(24)) : text
        detail.stringValue = preview.split(whereSeparator: \.isNewline).joined(separator: " ")
        swatch = state == .success && text.utf8.count <= 64 ? ColorText.parse(text) : nil
        let height: CGFloat = 32, padding: CGFloat = 12, space: CGFloat = 6
        func place(_ label: NSTextField, x: CGFloat, limit: CGFloat) -> CGFloat {
            let size = label.intrinsicContentSize
            // WHY: NSTextField can report an intrinsic width that omits its 2 pt cell padding on each side, shaving 1 pt off the final glyph.
            let natural = max(size.width, label.attributedStringValue.size().width + 6)
            let width = min(ceil(natural), max(0, min(limit, maximumWidth - padding - x)))
            label.frame = CGRect(x: x, y: floor((height - size.height) / 2), width: width, height: size.height)
            return label.frame.maxX
        }
        let end = place(title, x: Self.glyphRect.maxX + space, limit: 200)
        // WHY: `title` already holds trailing cell margin inside `end`, so `space - 2` keeps a balanced optical gap to the swatch or detail.
        let x = end + (space - 2) + (swatch == nil ? 0 : 20)
        let right = text.isEmpty ? end : place(detail, x: x, limit: 260)
        detail.isHidden = text.isEmpty
        needsDisplay = true
        return CGSize(width: min(maximumWidth, right + padding), height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let scale = max(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2, 1)
        let rimWidth = max(Theme.HUD.innerRimWidth, 1 / scale)
        HUDSurface.drawBezel(in: bounds, radius: Theme.HUD.Radius.compactBar, fill: Theme.HUD.nsSurface, scale: scale, flipped: true)
        let (glyph, glyphColor): (HUDIconView.Icon, NSColor) = switch state {
        case .success: (.statusSuccess, Theme.HUD.nsStatusSuccess)
        case .failure: (.statusWarning, Theme.HUD.nsStatusWarning)
        case .reading: (.statusReading, Theme.HUD.nsAccent)
        }
        HUDIconView.draw(glyph, in: Self.glyphRect, color: glyphColor)
        if let swatch {
            let swatchRect = CGRect(x: detail.frame.minX - 20, y: 9, width: 14, height: 14)
            let dot = NSBezierPath(roundedRect: swatchRect, xRadius: Theme.HUD.Radius.swatch, yRadius: Theme.HUD.Radius.swatch)
            NSColor(cgColor: swatch.annotateCGColor)?.setFill()
            dot.fill()
            let strokeRadius = max(0, Theme.HUD.Radius.swatch - rimWidth / 2)
            let rim = NSBezierPath(roundedRect: swatchRect.insetBy(dx: rimWidth / 2, dy: rimWidth / 2),
                                   xRadius: strokeRadius, yRadius: strokeRadius)
            Theme.HUD.nsSwatchBorder(for: swatch).setStroke()
            rim.lineWidth = rimWidth
            rim.stroke()
        }
    }
}
