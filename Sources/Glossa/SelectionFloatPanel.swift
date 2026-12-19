import AppKit
import ApplicationServices
import GlossaCapture
import GlossaCore
import SwiftUI

final class SelectionFloatWindow: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .popUpMenu
        hidesOnDeactivate = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct SelectionFloatPillView: View {
    let onTap: () -> Void
    let onHover: (Bool) -> Void
    @ViewState private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let pill = Capsule(style: .circular)
        Button(action: onTap) {
            HStack(spacing: 6) {
                Image(systemName: "character.book.closed.fill")
                    .font(.system(size: Theme.FontSize.sm, weight: .semibold))
                    .foregroundStyle(Theme.primary)
                Text(UIStrings.Popover.selectionFloatAction)
                    .font(.system(size: Theme.FontSize.sm, weight: .semibold))
                    .foregroundStyle(Theme.foreground)
            }
            .fixedSize()
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(hovering ? Theme.hover : Theme.popover, in: pill)
            .overlay {
                pill.strokeBorder(
                    hovering || contrast == .increased ? Theme.tintBorder : Theme.border,
                    lineWidth: contrast == .increased ? 1.5 : 1
                )
            }
            .clipShape(pill)
            .contentShape(pill)
        }
        .buttonStyle(.plain)
        .help(UIStrings.Popover.selectionFloatTooltip)
        .accessibilityLabel(UIStrings.Popover.selectionFloatTooltip)
        .onHover { inside in
            hovering = inside
            onHover(inside)
        }
        .animation(reducedMotion ? nil : Theme.Motion.touch, value: hovering)
    }
}

@MainActor
final class SelectionFloatCoordinator {
    var isSuppressed: () -> Bool = { false }
    var onTranslate: ((String, CGPoint) -> Void)?

    private let monitor = SelectionMonitor()
    private var panel: SelectionFloatWindow?
    private var hosting: NSHostingController<SelectionFloatPillView>?
    private var probeTask: Task<Void, Never>?
    private var autoHideTask: Task<Void, Never>?
    private var currentText: String?
    private var currentAnchor: CGPoint = .zero
    private var enabled = false

    init() {
        monitor.isPointInsideOverlay = { [weak self] point in
            guard let panel = self?.panel, panel.isVisible else { return false }
            return panel.frame.contains(point)
        }
        monitor.onSelectionGesture = { [weak self] point in
            self?.scheduleProbe(at: point)
        }
        monitor.onDismiss = { [weak self] in
            self?.dismiss()
        }
    }

    func update(enabled: Bool) {
        self.enabled = enabled
        if enabled {
            monitor.start()
        } else {
            monitor.stop()
            dismiss()
        }
    }

    func dismiss() {
        probeTask?.cancel()
        probeTask = nil
        autoHideTask?.cancel()
        autoHideTask = nil
        currentText = nil
        panel?.orderOut(nil)
    }

    func refreshAppearance() {
        guard let panel, panel.isVisible else { return }
        rebuildHosting(for: panel)
        position(panel, near: currentAnchor)
    }

    func stop() {
        monitor.stop()
        dismiss()
        panel?.close()
        panel = nil
        hosting = nil
    }

    #if DEBUG
    func showPreview(at point: CGPoint? = nil) {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let anchor = point ?? CGPoint(
            x: (screen?.visibleFrame.midX ?? 400),
            y: (screen?.visibleFrame.midY ?? 300)
        )
        present(text: LookupSample.sentence, at: anchor, autoHide: false)
    }
    #endif

    private func scheduleProbe(at point: CGPoint) {
        probeTask?.cancel()
        guard enabled, AXIsProcessTrusted(), !isSuppressed() else { return }
        probeTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
            guard !Task.isCancelled, let self, self.enabled, !self.isSuppressed() else { return }
            guard case .text(let raw) = await SelectionReader.readAccessibilitySelectionOnly() else { return }
            guard !Task.isCancelled, self.enabled, !self.isSuppressed(),
                  let text = SelectionFloatFilter.translatableText(from: raw) else { return }
            self.present(text: text, at: point, autoHide: true)
        }
    }

    private func present(text: String, at point: CGPoint, autoHide: Bool) {
        currentText = text
        currentAnchor = point
        let panel = ensurePanel()
        rebuildHosting(for: panel)
        position(panel, near: point)
        #if DEBUG
        if PreviewSnapshots.stage(panel) { return }
        #endif
        panel.orderFrontRegardless()
        if autoHide {
            scheduleAutoHide(after: .milliseconds(4500))
        }
    }

    private func ensurePanel() -> SelectionFloatWindow {
        if let panel { return panel }
        let created = SelectionFloatWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 38))
        panel = created
        return created
    }

    private func rebuildHosting(for panel: SelectionFloatWindow) {
        let view = SelectionFloatPillView(
            onTap: { [weak self] in self?.activateTranslation() },
            onHover: { [weak self] inside in self?.handleHover(inside) }
        )
        if let hosting {
            hosting.rootView = view
        } else {
            let controller = NSHostingController(rootView: view)
            controller.sizingOptions = .preferredContentSize
            hosting = controller
            panel.contentViewController = controller
        }
        panel.contentView?.layoutSubtreeIfNeeded()
        let raw = hosting?.view.fittingSize ?? NSSize(width: 96, height: 30)
        panel.setContentSize(NSSize(width: ceil(raw.width), height: ceil(raw.height)))
    }

    private func position(_ panel: SelectionFloatWindow, near point: CGPoint) {
        let size = panel.frame.size
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let margin: CGFloat = 8
        var x = point.x + 8
        var y = point.y - 12 - size.height
        if y < visible.minY + margin {
            y = point.y + 12
        }
        x = min(max(x, visible.minX + margin), max(visible.minX + margin, visible.maxX - size.width - margin))
        y = min(max(y, visible.minY + margin), max(visible.minY + margin, visible.maxY - size.height - margin))
        panel.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
    }

    private func handleHover(_ inside: Bool) {
        if inside {
            autoHideTask?.cancel()
            autoHideTask = nil
        } else if panel?.isVisible == true {
            scheduleAutoHide(after: .milliseconds(1500))
        }
    }

    private func scheduleAutoHide(after duration: Duration) {
        autoHideTask?.cancel()
        autoHideTask = Task { [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    private func activateTranslation() {
        guard let text = currentText else { dismiss(); return }
        let anchor = currentAnchor
        dismiss()
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        let topLeft = PopoverPlacement.topLeftPoint(fromAppKit: anchor, mainScreenHeight: mainHeight)
        onTranslate?(text, topLeft)
    }
}
