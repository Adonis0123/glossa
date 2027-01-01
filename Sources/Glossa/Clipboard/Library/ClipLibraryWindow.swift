import AppKit
import GlossaCore
import SwiftUI

@MainActor
final class ClipLibraryWindow: NSWindowController, NSWindowDelegate {
    let model: ClipLibraryModel
    // WHY: Follows the Touch ID setting. Without it, private items would ask for a click that protects nothing.
    var protectsPrivateItems: () -> Bool {
        get { model.protectsPrivateItems }
        set { model.protectsPrivateItems = newValue }
    }
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init(store: any ClipStoring, actions: ClipPanelActions, importFile: @escaping () -> Void, exportFile: @escaping () -> Void) {
        model = ClipLibraryModel(store: store, actions: actions)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: ClipLibraryStyle.size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        super.init(window: window)
        window.contentView = NSHostingView(rootView: ClipLibraryView(model: model, importFile: importFile))
        window.setContentSize(ClipLibraryStyle.size)
        window.contentMinSize = ClipLibraryStyle.minimum
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        let menu = NSTitlebarAccessoryViewController()
        menu.layoutAttribute = .trailing
        let content = NSHostingView(rootView: ClipLibraryMenu(model: model, importFile: importFile, exportFile: exportFile))
        content.setFrameSize(content.fittingSize)
        menu.view = content
        window.addTitlebarAccessoryViewController(menu)
        window.center()
        refreshAppearance()
        coverWhenTheMacLocks()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func open(item: Clip.ID? = nil, category: ClipCategory.ID? = nil) {
        guard let window else { return }
        refreshAppearance()
        model.start()
        model.open(item: item, category: category)
        #if DEBUG
        if PreviewSnapshots.stage(window) { return }
        #endif
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    // WHY: For quitting. Text typed in the last moment is still on its way to the store. False means some of it could not be stored.
    func finish() async -> Bool { await model.finish() }

    private func refreshAppearance() {
        window?.title = UIStrings.text("Clipboard Library", "剪贴板资料库")
        window?.backgroundColor = Theme.windowBackground
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // WHY: The second try may close. Unsaved text stays in the model and is there again when the window opens.
        guard model.hasUnsavedText, !model.hasProblem else { return true }
        Task { if await model.finish() { sender.close() } }
        return false
    }

    func windowWillClose(_ notification: Notification) { model.stop() }
    func windowDidResignKey(_ notification: Notification) { model.saveNow() }
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { model.undo }

    private func coverWhenTheMacLocks() {
        let cover: @Sendable (Notification) -> Void = { [weak model] _ in MainActor.assumeIsolated { model?.cover() } }
        let workspace = NSWorkspace.shared.notificationCenter, system = DistributedNotificationCenter.default()
        observers = [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification].map {
            (workspace, workspace.addObserver(forName: $0, object: nil, queue: .main, using: cover))
        }
        observers.append((system, system.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main, using: cover)))
    }

    isolated deinit { for (center, observer) in observers { center.removeObserver(observer) } }
}

private struct ClipLibraryMenu: View {
    @Bindable var model: ClipLibraryModel
    let importFile: () -> Void
    let exportFile: () -> Void

    var body: some View {
        let title = UIStrings.text("Import, export and sort", "导入、导出和排序")
        Menu {
            Button(UIStrings.text("Import…", "导入…"), action: importFile)
            Button(UIStrings.text("Export…", "导出…")) { exportFile() }
                .disabled(model.total == 0)
            Divider()
            Picker(UIStrings.text("Sort items by", "排序方式"), selection: $model.order) {
                Text(UIStrings.text("My order", "我的顺序")).tag(ClipQuery.Order.manual)
                Text(UIStrings.text("Title", "标题")).tag(ClipQuery.Order.title)
                Text(UIStrings.text("Last used", "最近使用")).tag(ClipQuery.Order.recent)
            }.pickerStyle(.inline)
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: Theme.FontSize.md, weight: .medium)).frame(width: 28, height: 26)
        }
        .menuStyle(.button)
        .buttonStyle(ToolButtonStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.trailing, 12)
        .frame(height: 28)
        .help(title)
        .accessibilityLabel(title)
    }
}
