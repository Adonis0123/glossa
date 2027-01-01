import AppKit
import GlossaCore
import SwiftUI

@MainActor
final class WritingToast {
    enum Copy: Equatable { case original(String), translation(String) }

    enum State: Equatable {
        case working
        case replaced(EngineKind, choices: [EngineKind])
        case restored
        case hint(String)
        case kept(String, copy: Copy)
        case failed(String)
    }

    var onWork: @MainActor (MenuBarEyes.Work) -> Void = { _ in }
    private var panel: SelectionFloatWindow?
    private var expiry: Task<Void, Never>?

    func show(_ state: State, at anchor: CGRect, choose: @escaping (EngineKind) -> Void = { _ in }, openEngines: @escaping () -> Void = {}) {
        expiry?.cancel()
        onWork(state.work)
        let host = NSHostingController(rootView: WritingToastView(state: state, choose: choose, openEngines: openEngines, close: { [weak self] in self?.hide() }))
        let size = host.view.fittingSize
        let panel = panel ?? SelectionFloatWindow(contentRect: CGRect(origin: .zero, size: size))
        self.panel = panel
        panel.contentViewController = host
        let height = NSScreen.screens.first?.frame.height ?? 0
        let field = CGRect(x: anchor.minX, y: height - anchor.maxY, width: max(1, anchor.width), height: max(1, anchor.height))
        let visible = (NSScreen.screens.first { $0.frame.contains(CGPoint(x: field.midX, y: field.midY)) } ?? NSScreen.main)?
            .visibleFrame.insetBy(dx: 8, dy: 8) ?? .infinite
        let above = field.maxY + 8, below = field.minY - size.height - 8
        let y = above + size.height <= visible.maxY ? above : max(visible.minY, below)
        let x = min(max(visible.minX, field.midX - size.width / 2), max(visible.minX, visible.maxX - size.width))
        panel.setFrame(CGRect(origin: CGPoint(x: x, y: y), size: size), display: true)
        #if DEBUG
        if PreviewSnapshots.stage(panel) { return }
        #endif
        panel.orderFrontRegardless()
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: state.title, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        guard state != .working else { return }
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            self?.hide()
        }
    }

    func hide() {
        expiry?.cancel()
        onWork(.none)
        panel?.orderOut(nil)
        // WHY: The view holds the user's text. Release it with the window.
        panel?.contentViewController = nil
    }
}

extension WritingToast.State {
    var work: MenuBarEyes.Work {
        switch self {
        case .working: .busy
        case .replaced, .restored: .succeeded
        case .hint, .kept, .failed: .none
        }
    }

    var title: String {
        switch self {
        case .working: UIStrings.Writing.working
        case .replaced: UIStrings.Writing.replaced
        case .restored: UIStrings.Writing.restored
        case .hint(let message), .kept(let message, _), .failed(let message): message
        }
    }
}

struct WritingToastView: View {
    let state: WritingToast.State
    let choose: (EngineKind) -> Void
    let openEngines: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            switch state {
            case .working:
                ProgressView().controlSize(.small)
                title
                Text(UIStrings.Writing.escape).foregroundStyle(Theme.mutedForeground)
            case .replaced(let engine, let choices):
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
                title
                EngineMenu(active: engine, choices: choices, preferred: engine, choose: { if $0 != engine { choose($0) } },
                           makeDefault: { _ in }, settings: openEngines)
            case .restored:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
                title
            case .hint:
                Image(systemName: "info.circle").foregroundStyle(Theme.mutedForeground)
                title
            case .kept(_, .original(let text)):
                warning
                title
                CopyButton(title: UIStrings.Popover.copyOriginal, text: text).fixedSize()
            case .kept(_, .translation(let text)):
                warning
                title
                CopyButton(title: UIStrings.Popover.copyTranslation, text: text).fixedSize()
            case .failed:
                warning
                title
            }
            if state != .working { IconAction(UIStrings.Writing.dismiss, "xmark", action: close) }
        }
        .font(.system(size: Theme.FontSize.sm))
        .fixedSize()
        .padding(.leading, 14)
        .padding(.trailing, state == .working ? 14 : 6)
        .frame(height: 40)
        .background(Theme.popover, in: Capsule())
        .overlay { Capsule().strokeBorder(Theme.border) }
    }

    private var title: some View { Text(state.title).fontWeight(.semibold).foregroundStyle(Theme.foreground) }
    private var warning: some View { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warningText) }
}
