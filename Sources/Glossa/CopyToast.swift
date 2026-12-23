import AppKit
import SwiftUI

// WHY: Copying straight from the frozen screen opens no window, so nothing else would confirm it.
@MainActor
final class CopyToast {
    private var panel: SelectionFloatWindow?
    private var expiry: Task<Void, Never>?

    func show(_ text: String, succeeded: Bool, at point: NSPoint) {
        expiry?.cancel()
        let title = succeeded ? UIStrings.Popover.copied : UIStrings.Popover.copyFailed
        let host = NSHostingController(rootView: CopyToastView(title: title, text: text, succeeded: succeeded))
        let size = host.view.fittingSize
        let panel = panel ?? SelectionFloatWindow(contentRect: CGRect(origin: .zero, size: size))
        self.panel = panel
        panel.contentViewController = host
        panel.ignoresMouseEvents = true
        let visible = (NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main)?.visibleFrame ?? .infinite
        // WHY: RegionPicker already places its size label clear of the pointer and inside the display.
        panel.setFrame(RegionPicker.pillFrame(size: size, selection: CGRect(x: point.x + 8, y: point.y - 8, width: 1, height: 16),
                                              bounds: visible.insetBy(dx: 8, dy: 8)), display: true)
        #if DEBUG
        if PreviewSnapshots.stage(panel) { return }
        #endif
        panel.orderFrontRegardless()
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: "\(title) \(text)", .priority: NSAccessibilityPriorityLevel.high.rawValue])
        expiry = Task { [weak panel] in
            do { try await Task.sleep(for: .seconds(1.2)) } catch { return }
            panel?.orderOut(nil)
        }
    }
}

private struct CopyToastView: View {
    let title: String
    let text: String
    let succeeded: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(succeeded ? Theme.success : Theme.warningText)
            Text(title).fontWeight(.semibold).foregroundStyle(Theme.foreground)
            Text(text).lineLimit(1).truncationMode(.middle).foregroundStyle(Theme.mutedForeground).frame(maxWidth: 260)
        }
        .font(.system(size: Theme.FontSize.sm))
        .fixedSize()
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(Theme.popover, in: Capsule())
        .overlay { Capsule().strokeBorder(Theme.border) }
    }
}
