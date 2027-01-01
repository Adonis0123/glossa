import AppKit
import GlossaCore
import SwiftUI

struct PermissionPane {
    let permission: Permission
    let version: OperatingSystemVersion

    init(_ permission: Permission, version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) {
        self.permission = permission
        self.version = version
    }

    // WHY: macOS 27.3 moved permission setup to the app picker in Privacy & Security.
    var usesPicker: Bool { version.majorVersion > 27 || version.majorVersion == 27 && version.minorVersion >= 3 }

    var name: String {
        if permission == .screenRecording {
            return UIStrings.text("Screen & System Audio Recording", "屏幕与系统音频录制")
        }
        if usesPicker { return UIStrings.text("System & App Protection Override", "系统与 App 保护覆盖") }
        if version.majorVersion == 27 { return UIStrings.text("Device Control and Data Access", "设备控制和数据访问") }
        return UIStrings.Errors.name(of: .accessibility)
    }

    var instructions: String {
        UIStrings.text("System Settings → Privacy & Security → \(name). Use + if Keyling isn’t listed.",
                       "系统设置 → 隐私与安全性 → \(name)。找不到 Keyling 时，点「＋」添加。")
    }
}

// WHY: Only macOS can confirm a grant.
@MainActor @Observable
final class PermissionGuide {
    private let permissions: AppEnvironment.Permissions
    private let onAccessibilityGranted: () -> Void
    private let back: () -> Void
    private let onDismiss: (() -> Void)?
    private(set) var granted: Set<Permission> = []
    private(set) var requested: Set<Permission> = []
    private(set) var pending: Permission?
    private var watch: Task<Void, Never>?
    private var panel: FloatingPanel?
    private var anchor: CGRect?

    init(
        permissions: AppEnvironment.Permissions,
        onAccessibilityGranted: @escaping () -> Void,
        back: @escaping () -> Void,
        onDismiss: (() -> Void)? = nil
    ) {
        self.permissions = permissions
        self.onAccessibilityGranted = onAccessibilityGranted
        self.back = back
        self.onDismiss = onDismiss
    }

    func refresh() {
        let current = Set(Permission.allCases.filter { permissions.isGranted($0) })
        let gainedAccessibility = current.contains(.accessibility) && !granted.contains(.accessibility)
        if current != granted { granted = current }
        if let pending, current.contains(pending) { dismiss() }
        if gainedAccessibility { onAccessibilityGranted() }
    }

    func start(_ permission: Permission, openSettings: Bool = false) {
        guard !LaunchContext.needsInstallation else { return }
        dismiss()
        refresh()
        guard !granted.contains(permission) else { return }
        let firstRequest = requested.insert(permission).inserted
        if firstRequest {
            permissions.request(permission)
            refresh()
            guard !granted.contains(permission) else { return }
        }
        // WHY: The initial system alert offers Open Settings. A denied request may show no further alerts.
        if openSettings || !firstRequest || PermissionPane(permission).usesPicker {
            permissions.openSettings(permission)
        }
        monitor(permission)
    }

    func followCaptureRequest() {
        guard !LaunchContext.needsInstallation else { return }
        dismiss()
        requested.insert(.screenRecording)
        monitor(.screenRecording)
    }

    private func monitor(_ permission: Permission) {
        pending = permission
        guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != LaunchContext.previewID else { return }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(activationChanged(_:)), name: NSWorkspace.didActivateApplicationNotification, object: nil
        )
        updatePanel()
        // WHY: Inspect only window geometry while Settings is frontmost. Poll at most once a second for a minute.
        watch = Task { [weak self] in
            let deadline = ContinuousClock.now.advanced(by: .seconds(60))
            while ContinuousClock.now < deadline {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.refresh()
                guard self.pending != nil else { return }
                self.updatePanel()
            }
            self?.dismiss()
        }
    }

    func dismiss() {
        let hadPanel = panel != nil
        watch?.cancel()
        watch = nil
        pending = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        panel?.orderOut(nil)
        panel = nil
        anchor = nil
        if hadPanel { onDismiss?() }
    }

    @objc nonisolated private func activationChanged(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.updatePanel() }
    }

    private func updatePanel() {
        guard let pending, let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier == "com.apple.systempreferences",
              let frame = Self.settingsFrame(pid: app.processIdentifier),
              let screen = NSScreen.screens.max(by: { $0.frame.overlap(with: frame) < $1.frame.overlap(with: frame) }),
              screen.frame.intersects(frame) else {
            panel?.orderOut(nil)
            return
        }
        present(PermissionPane(pending), settings: frame, screen: screen.visibleFrame)
    }

    private static func settingsFrame(pid: pid_t) -> CGRect? {
        guard let height = NSScreen.screens.first?.frame.height,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for window in windows where window[kCGWindowOwnerPID as String] as? pid_t == pid
            && window[kCGWindowLayer as String] as? Int == 0 {
            guard let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  frame.width >= 480, frame.height >= 350 else { continue }
            return PopoverPlacement.topLeftRect(fromAppKit: frame, mainScreenHeight: height)
        }
        return nil
    }

    private func present(_ pane: PermissionPane, settings: CGRect, screen: CGRect) {
        if panel?.isVisible == true, anchor == settings { return }
        anchor = settings
        let panel: FloatingPanel
        if let existing = self.panel {
            panel = existing
        } else {
            panel = FloatingPanel(contentRect: .zero)
            panel.level = .floating
            panel.onCancel = { [weak self] in self?.dismiss() }
            let view = PermissionGuideView(pane: pane, arrow: { [weak self] in self?.arrow ?? "arrow.up.circle.fill" }) { [weak self] in
                self?.dismiss()
                self?.back()
            }
            let hosting = NSHostingView(rootView: view)
            panel.contentView = hosting
            panel.setContentSize(hosting.fittingSize)
            self.panel = panel
        }
        let origin = Self.origin(size: panel.frame.size, settings: settings, screen: screen)
        let rect = CGRect(origin: origin, size: panel.frame.size)
        if rect.minX >= settings.maxX { arrow = "arrow.left.circle.fill" }
        else if rect.maxX <= settings.minX { arrow = "arrow.right.circle.fill" }
        else if rect.midY >= settings.midY { arrow = "arrow.down.circle.fill" }
        else { arrow = "arrow.up.circle.fill" }
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
        guard !panel.isVisible else { return }
        #if DEBUG
        if PreviewSnapshots.stage(panel) { return }
        #endif
        panel.orderFrontRegardless()
    }

    private var arrow = "arrow.up.circle.fill"

    static func origin(size: CGSize, settings: CGRect, screen: CGRect) -> CGPoint {
        let margin: CGFloat = 8
        let visible = screen.insetBy(dx: margin, dy: margin)
        let x = settings.midX + settings.width * 0.12 - size.width / 2
        let y = settings.minY - size.height - margin
        let candidates = [
            CGPoint(x: x, y: y),
            CGPoint(x: settings.maxX + margin, y: settings.midY - size.height / 2),
            CGPoint(x: settings.minX - size.width - margin, y: settings.midY - size.height / 2),
            CGPoint(x: x, y: settings.maxY + margin)
        ]
        if let fit = candidates.first(where: { visible.contains(CGRect(origin: $0, size: size)) }) {
            return CGPoint(x: fit.x.rounded(), y: fit.y.rounded())
        }
        // WHY: Keep the list's lower-left Add button and the switches on the right clear.
        return CGPoint(x: visible.minX, y: max(visible.minY, min(visible.maxY - size.height, settings.maxY - size.height)))
    }

    #if DEBUG
    func preview(scene: String?) {
        guard let frame = NSScreen.main?.visibleFrame else { return }
        let pane = PermissionPane(scene == "screenGuide" ? .screenRecording : .accessibility,
                                  version: .init(majorVersion: 27, minorVersion: scene == "accessibilityPicker" ? 3 : 2,
                                                 patchVersion: 0))
        present(pane, settings: CGRect(x: frame.midX - 300, y: frame.midY, width: 600, height: 350), screen: frame)
    }
    #endif
}

private extension CGRect {
    func overlap(with rect: CGRect) -> CGFloat {
        let common = intersection(rect)
        return common.width * common.height
    }
}

private struct PermissionGuideView: View {
    let pane: PermissionPane
    let arrow: () -> String
    let back: () -> Void
    @ViewState private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        HStack(spacing: 12) {
            IconAction(UIStrings.text("Back to Setup Guide", "返回使用指南"), "chevron.left", action: back)
                .background(Theme.hover, in: Circle())
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: pane.usesPicker ? "plus.circle.fill" : arrow())
                        .font(.system(size: Theme.FontSize.xl))
                        .foregroundStyle(Theme.accentForeground)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(pane.name).font(.system(size: Theme.FontSize.md, weight: .semibold))
                        Text(instruction).font(.system(size: Theme.FontSize.base))
                            .foregroundStyle(Theme.mutedForeground)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                if !pane.usesPicker {
                    HStack(spacing: 8) {
                        AppMark(size: 32)
                        Text(UIStrings.appName).font(.system(size: Theme.FontSize.md, weight: .medium))
                        Spacer()
                        Image(systemName: "hand.point.up.left").foregroundStyle(Theme.mutedForeground)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(hovering ? Theme.selected : Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.lg))
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg).strokeBorder(hovering ? Theme.ring : Theme.border))
                    .overlay { AppDragSource() }
                    .onHover { hovering = $0 }
                    .animation(reducedMotion ? nil : Theme.Motion.touch, value: hovering)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(UIStrings.text("Drag Keyling to the list", "将 Keyling 拖入列表"))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14).frame(width: 442)
        .foregroundStyle(Theme.foreground)
        .background(Theme.background, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.xl).strokeBorder(Theme.border))
    }

    private var instruction: String {
        if pane.usesPicker {
            return UIStrings.text("Click +, choose Keyling, then review the access you want to allow.",
                                  "点「＋」选择 Keyling，按系统提示选择允许的范围。")
        }
        return UIStrings.text("Turn on Keyling. Not listed? Drag it in or click +.",
                              "打开 Keyling 开关。没找到就拖入列表或点「＋」。")
    }
}

struct AppDragSource: NSViewRepresentable {
    static func item(bundle: URL, identifier: String?) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        if identifier == LaunchContext.previewID {
            // WHY: The fixture can demonstrate dragging but must never be added to System Settings.
            item.setString(UIStrings.appName, forType: .init(LaunchContext.previewID))
        } else {
            item.setString(bundle.absoluteString, forType: .fileURL)
        }
        return item
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}

    final class DragView: NSView, NSDraggingSource {
        private var readyToDrag = false

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func mouseDown(with event: NSEvent) { readyToDrag = true }
        override func mouseUp(with event: NSEvent) { readyToDrag = false }

        func takeDragItem() -> NSPasteboardItem? {
            // WHY: AppKit can deliver another mouseDragged before the session takes over.
            guard readyToDrag, !LaunchContext.needsInstallation else { return nil }
            readyToDrag = false
            return AppDragSource.item(bundle: Bundle.main.bundleURL, identifier: Bundle.main.bundleIdentifier)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let source = takeDragItem() else { return }
            let item = NSDraggingItem(pasteboardWriter: source)
            let pointer = convert(event.locationInWindow, from: nil)
            item.setDraggingFrame(CGRect(x: pointer.x - 18, y: pointer.y - 18, width: 36, height: 36),
                                  contents: NSApp.applicationIconImage)
            beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            .copy
        }
    }
}
