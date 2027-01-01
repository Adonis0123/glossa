#if DEBUG
import AppKit
import GlossaClipboard
import GlossaCore

@MainActor
enum ClipTransferPreview {
    static func window(for scene: String) -> NSWindow? {
        let store = ClipStore(inMemory: SampleClips.archive)
        switch scene {
        case "clipImport":
            let model = ClipImportModel(library: .init(store))
            Task { await model.show(incoming, from: .raycast, named: "Raycast Snippets 2026-12-28.json") }
            return ClipTransferWindow.open(model).window
        case "clipImportError":
            let model = ClipImportModel(library: .init(store))
            Task {
                let folder = FileManager.default.temporaryDirectory.appending(path: "GlossaPreview-\(UUID().uuidString)")
                await model.open(unreadable(in: folder))
                try? FileManager.default.removeItem(at: folder)
            }
            return ClipTransferWindow.open(model).window
        case "clipExport", "clipExportPlain":
            let model = ClipExportModel(library: .init(store)) { true }
            if scene == "clipExportPlain" { model.format = .markdown } else { (model.password, model.repeated) = ("sample password", "sample password") }
            Task { await model.load() }
            return ClipTransferWindow.open(model).window
        default: return nil
        }
    }

    // WHY: The first text is also in SampleClips, so the preview has a duplicate to report.
    private static var incoming: ClipArchive {
        let known = SampleClips.archive.items.first { $0.category == SampleClips.prompts.name }
        return ClipArchive(categories: [ClipCategory(name: UIStrings.text("Writing", "写作")), ClipCategory(name: ClipImportModel.importedName)], items: [
            ClipArchive.Item(title: UIStrings.text("Write release notes", "写更新说明"), text: "List what changed for the user. One line each, newest first.",
                             category: UIStrings.text("Writing", "写作")),
            ClipArchive.Item(title: UIStrings.text("Reply politely", "礼貌回复"), text: "Thank them, answer {{question}}, and offer one next step."),
            ClipArchive.Item(title: UIStrings.text("Office address", "办公室地址"), text: "示例市示例路 100 号 8 楼"),
        ] + (known.map { [$0] } ?? []) + (1...8).map { ClipArchive.Item(title: "Snippet \($0)", text: "Sample text \($0)") })
    }

    private static func unreadable(in folder: URL) -> URL {
        let file = folder.appending(path: "Meeting notes.csv")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data("Just a sentence, and no columns.".utf8).write(to: file)
        return file
    }
}
#endif
