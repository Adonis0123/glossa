import AppKit
import GlossaClipboard
import GlossaCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ClipTransferWindow: NSObject, NSWindowDelegate {
    private static var current: ClipTransferWindow?
    private static var isChoosing = false

    let window: NSWindow
    private let isBusy: () -> Bool
    private let onClose: () -> Void

    static func importFile(store: any ClipStoring) {
        guard makeRoom() else { return }
        let model = ClipImportModel(library: .init(store))
        Task {
            guard let url = await chooseFile() else { return }
            open(model).show()
            await model.open(url)
        }
    }

    static func exportFile(store: any ClipStoring, unlock: @escaping @MainActor () async -> Bool) {
        guard makeRoom() else { return }
        let model = ClipExportModel(library: .init(store), unlock: unlock)
        open(model).show()
        Task { await model.load() }
    }

    // WHY: One transfer at a time. A window that is still writing comes forward instead of being replaced.
    private static func makeRoom() -> Bool {
        guard !isChoosing else { return false }
        if let current, current.isBusy() {
            current.show()
            return false
        }
        current?.window.close()
        return true
    }

    @discardableResult
    static func open(_ model: ClipImportModel) -> ClipTransferWindow {
        ClipTransferWindow(title: UIStrings.text("Import Clipboard Items", "导入剪贴板内容"), isBusy: { model.stage == .importing },
                           onClose: { model.cancel() }) { window in
            ClipImportView(model: model, close: { [weak window] in window?.close() }) {
                Task { if let url = await chooseFile() { await model.open(url) } }
            }
        }
    }

    @discardableResult
    static func open(_ model: ClipExportModel) -> ClipTransferWindow {
        ClipTransferWindow(title: UIStrings.text("Export Clipboard Items", "导出剪贴板内容"), isBusy: { model.stage == .exporting }) { window in
            ClipExportView(model: model, close: { [weak window] in window?.close() }) { [weak window] in
                guard let window else { return }
                Task { if let url = await chooseDestination(for: model, on: window) { await model.export(to: url) } }
            }
        }
    }

    private init(title: String, isBusy: @escaping () -> Bool, onClose: @escaping () -> Void = {}, content: (NSWindow) -> some View) {
        window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        self.isBusy = isBusy
        self.onClose = onClose
        super.init()
        let hosting = NSHostingController(rootView: content(window))
        hosting.sizingOptions = [.preferredContentSize]
        window.contentViewController = hosting
        window.title = title
        window.titlebarAppearsTransparent = true
        window.backgroundColor = Theme.windowBackground
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        Self.current = self
    }

    private func show() {
        #if DEBUG
        if PreviewSnapshots.stage(window) { return }
        #endif
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { !isBusy() }

    func windowWillClose(_ notification: Notification) {
        onClose()
        if Self.current === self { Self.current = nil }
    }

    private static func chooseFile() async -> URL? {
        guard !isChoosing else { return nil }
        isChoosing = true
        defer { isChoosing = false }
        let panel = NSOpenPanel()
        panel.message = UIStrings.text("Choose a Keyling backup, a folder or ZIP of Markdown notes, an Alfred, Raycast or TickTick export, or a CSV file.",
                                       "选择 Keyling 备份、Markdown 笔记（文件夹或 ZIP）、Alfred、Raycast 或滴答清单的导出文件，或 CSV 文件。")
        panel.canChooseDirectories = true
        panel.prompt = UIStrings.text("Preview", "预览")
        panel.allowedContentTypes = [.json, .commaSeparatedText, .tabSeparatedText, .zip, .plainText, .folder]
            + type(for: .encrypted) + type(for: .alfred) + ["md", "markdown"].compactMap { UTType(filenameExtension: $0) }
        NSApp.activate()
        return await panel.begin() == .OK ? panel.url : nil
    }

    private static func chooseDestination(for model: ClipExportModel, on window: NSWindow) async -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = type(for: model.format)
        panel.nameFieldStringValue = model.suggestedName
        return await panel.beginSheetModal(for: window) == .OK ? panel.url : nil
    }

    private static func type(for format: ClipExportFormat) -> [UTType] {
        [UTType(filenameExtension: format.fileExtension)].compactMap(\.self)
    }
}
