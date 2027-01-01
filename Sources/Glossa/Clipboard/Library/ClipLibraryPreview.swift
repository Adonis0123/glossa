#if DEBUG
import AppKit
import GlossaClipboard
import GlossaCore

@MainActor
enum ClipLibraryPreview {
    // WHY: A window does not keep its controller alive.
    private static var shown: ClipLibraryWindow?

    static func window(for scene: String) -> NSWindow? {
        var archive = SampleClips.archive
        if scene == "libraryEmpty" { archive.items = [] }
        if PreviewSnapshots.activeCompact { (ClipLayout.shared[.libraryWidth], ClipLayout.shared[.libraryHeight]) = (ClipLayout.smallestLibrary.width, ClipLayout.smallestLibrary.height) }
        let library = ClipLibraryWindow(store: ClipStore(inMemory: archive), actions: ClipPanelActions(assistant: { ClipAssistant(engine: StubEngine(kind: .chatGPT)) }, unlock: { true }), importFile: {}, exportFile: {})
        // WHY: The default. The Touch ID option is an extra.
        library.protectsPrivateItems = { false }
        shown = library
        let model = library.model
        model.start()
        Task {
            await model.refresh()
            switch scene {
            case "libraryEdit":
                model.newItem(in: SampleClips.prompts.id)
                if let draft = model.draft {
                    model.type(title: UIStrings.text("Review a change", "代码审查"), in: draft)
                    model.type(UIStrings.text("Review this change in {{repository}} as a senior engineer.\n\nLook at correctness first, then naming.\nAnswer in {{language}}, one line per finding, most serious first.",
                                              "以资深工程师的角度审查 {{仓库}} 里的这次改动。\n\n先看正确性，再看命名。\n用{{语言}}回答，每个问题一行，最严重的放最前面。"), composing: false, in: draft)
                    model.ask(for: .text)
                }
            case "libraryAI", "libraryAIAnswer":
                model.choose(SampleClips.prompts.id)
                await model.refresh()
                if let first = model.items.first { model.select(first) }
                await model.finish()
                model.revise()
                if scene == "libraryAIAnswer" { model.reviser.run(.improve) }
            case "libraryCategory":
                model.edit(SampleClips.birthdays)
                model.isDeletingCategory = true
            case "libraryPrivate": model.choose(SampleClips.documents.id)
            case "libraryReading":
                model.open(item: nil, category: nil)
                await model.finish()
                if let long = model.items.first(where: { $0.title == SamplePrompts.all[0].title }) { model.select(long) }
            case "library": model.choose(SampleClips.prompts.id)
            default: model.open(item: nil, category: nil)
            }
        }
        return library.window
    }
}
#endif
