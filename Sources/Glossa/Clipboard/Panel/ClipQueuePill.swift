import AppKit
import GlossaCapture
import GlossaCore
import SwiftUI

@MainActor
@Observable
final class ClipQueueProgress {
    var position = 1
    var count = 1
    var row: ClipPanelRow?
    var thumbnail: CGImage?
    var isDone = false
}

@MainActor
final class ClipQueuePill {
    static let size = CGSize(width: 260, height: 38)
    let progress = ClipQueueProgress()
    private(set) var window: SelectionFloatWindow?
    private let store: any ClipStoring
    private let status: ClipStatus
    private let skip: () -> Void
    private let stop: () -> Void
    private var watching = false
    private let isFinished: () -> Bool
    private var monitors: [Any] = []
    private var loading: Task<Void, Never>?
    private var leaving: Task<Void, Never>?

    init(store: any ClipStoring, status: ClipStatus, skip: @escaping () -> Void, stop: @escaping () -> Void, isFinished: @escaping () -> Bool) {
        self.store = store
        self.status = status
        self.skip = skip
        self.stop = stop
        self.isFinished = isFinished
    }

    func prepare() {
        guard !watching else { return }
        watching = true
        track()
    }

    private func track() {
        let queue = withObservationTracking { status.queue } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
        update(queue)
    }

    private func update(_ queue: PasteQueue.State?) {
        if let queue, let id = queue.current {
            show(id, position: queue.index + 1, count: queue.ids.count)
        } else if window?.isVisible == true, leaving == nil {
            // WHY: The last paste needs a moment to be seen. Stopping early does not.
            guard isFinished() else { hide(); return }
            progress.isDone = true
            leaving = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
                self?.hide()
            }
        }
    }

    func show(_ id: Clip.ID, position: Int, count: Int) {
        leaving?.cancel()
        leaving = nil
        (progress.position, progress.count, progress.isDone) = (position, count, false)
        loading?.cancel()
        loading = Task { [weak self, store] in
            let clip = await store.clip(id), folders = await store.categories()
            guard let clip, !Task.isCancelled else { return }
            let row = ClipPanelRow(clip, category: folders.first { $0.id == clip.categoryID })
            let picture = clip.kind == .image && !row.isPrivate ? await ClipPanelImages.thumbnail(of: clip, from: store) : nil
            guard let self, !Task.isCancelled else { return }
            (progress.row, progress.thumbnail) = (row, picture)
        }
        present()
    }

    private func present() {
        guard window?.isVisible != true, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let area = screen.visibleFrame
        let frame = NSRect(x: (screen.frame.midX - Self.size.width / 2).rounded(), y: area.maxY - 12 - Self.size.height, width: Self.size.width, height: Self.size.height)
        let window = window ?? SelectionFloatWindow(contentRect: frame)
        if self.window == nil {
            self.window = window
            let content = NSHostingView(rootView: ClipQueuePillView(progress: progress, skip: skip) { [weak self] in self?.stop() })
            content.sizingOptions = []
            window.contentView = content
            window.animationBehavior = .none
        }
        window.setFrame(frame, display: true)
        #if DEBUG
        if PreviewSnapshots.stage(window) { return }
        #endif
        window.orderFrontRegardless()
        // WHY: The pill never has the keyboard, so Escape is only observed. The app in front receives it too.
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53 else { return }
            MainActor.assumeIsolated { self?.stop() }
        }) { monitors.append(monitor) }
    }


    func hide() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        loading?.cancel()
        leaving?.cancel()
        leaving = nil
        window?.orderOut(nil)
        (progress.row, progress.thumbnail) = (nil, nil)
    }
}

private struct ClipQueuePillGlass: NSViewRepresentable {
    func makeNSView(context: Context) -> DesktopGlass { DesktopGlass(radius: ClipQueuePill.size.height / 2) }
    func updateNSView(_ view: DesktopGlass, context: Context) { view.refresh() }
}

private struct ClipQueuePillView: View {
    let progress: ClipQueueProgress
    let skip: () -> Void
    let stop: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        let pill = Capsule(style: .circular), inner = pill.inset(by: Theme.HUD.outerKeylineWidth)
        HStack(spacing: 8) {
            Text(UIStrings.text("\(progress.position) of \(progress.count)", "\(progress.position) / \(progress.count)"))
                .font(.system(size: Theme.FontSize.sm, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.HUD.selectedForeground)
                .contentTransition(reducedMotion ? .identity : .numericText())
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(Theme.HUD.selectedSurface, in: Capsule())
            if progress.isDone {
                Label(UIStrings.text("All pasted", "全部粘贴完成"), systemImage: "checkmark")
                    .font(.system(size: Theme.FontSize.sm, weight: .medium)).foregroundStyle(Theme.HUD.statusSuccess)
                Spacer(minLength: 0)
            } else {
                next
                Spacer(minLength: 0)
                Button(action: skip) {
                    Text(UIStrings.text("Skip", "跳过")).font(.system(size: Theme.FontSize.sm, weight: .medium)).fixedSize().padding(.horizontal, 6).frame(height: 24)
                }
                .buttonStyle(HUDButtonStyle(role: .quietChip))
                Button(action: stop) { ClipPanelKeycap("esc", on: .hud) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(UIStrings.text("Stop pasting one by one", "结束逐条粘贴"))
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 11)
        .frame(width: ClipQueuePill.size.width, height: ClipQueuePill.size.height)
        .background {
            ClipQueuePillGlass().clipShape(inner).allowsHitTesting(false)
            inner.fill(Theme.HUD.surface)
        }
        .overlay {
            inner.strokeBorder(Theme.HUD.specularGradient, lineWidth: Theme.HUD.innerRimWidth)
            pill.strokeBorder(Theme.HUD.outerKeyline, lineWidth: Theme.HUD.outerKeylineWidth)
        }
        .animation(reducedMotion ? nil : .easeOut(duration: 0.12), value: progress.position)
    }

    @ViewBuilder private var next: some View {
        if let row = progress.row {
            if let thumbnail = progress.thumbnail {
                Image(decorative: thumbnail, scale: 2).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: 20, height: 20)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
            }
            Text((row.title ?? row.body).replacing("\n", with: " "))
                .font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.HUD.foreground).lineLimit(1)
                .accessibilityLabel(UIStrings.text("Next: \(row.spoken)", "下一条：\(row.spoken)"))
        }
    }
}
