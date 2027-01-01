import AppKit
import GlossaClipboard
import GlossaCore
import Testing
@testable import Glossa

private struct LoudEngine: TranslationEngine {
    let kind = EngineKind.chatGPT, displayName = ""
    func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.yield(request.text.uppercased()); $0.finish() }
    }
}

@MainActor @Suite struct ClipLibraryTests {
    private let store = ClipStore(inMemory: SampleClips.archive)

    private func library(copy: @escaping ([Clip.ID]) async -> Void = { _ in }, copyText: @escaping (String) -> Void = { _ in }, unlock: @escaping () async -> Bool = { false }) async -> ClipLibraryWindow {
        let library = ClipLibraryWindow(store: store, actions: ClipPanelActions(copy: { ids, _ in await copy(ids); return true }, copyText: copyText, assistant: { ClipAssistant(engine: LoudEngine()) }, unlock: unlock), importFile: {}, exportFile: {})
        await library.model.refresh()
        return library
    }

    private func item(in category: ClipCategory) async throws -> Clip {
        try #require(await store.clips(matching: ClipQuery(scope: .category(category.id))).first)
    }

    private func stored(_ text: String) async -> [Clip] {
        await store.clips(matching: ClipQuery(scope: .library, limit: .max)).filter { $0.preview == text }
    }

    @Test func switchingItemsBeforeTheAutosaveKeepsTheTypedText() async throws {
        let model = await library().model
        let first = try await item(in: SampleClips.prompts), second = try await item(in: SampleClips.other)
        let left = try await open(first, in: model)
        model.type("first", composing: false, in: left)
        model.select(second)
        // WHY: An input method commits its last word after the item is already left.
        model.type("first and last", composing: false, in: left)
        #expect(await model.finish())
        #expect(await stored("first and last").map(\.title) == [first.title])
        #expect(model.draft?.clip?.id == second.id && model.draft?.text == second.preview)

        let draft = try #require(model.draft), reviser = model.reviser
        func type(_ text: String, _ draft: ClipLibraryDraft) { model.type(text, composing: false, in: draft) }
        model.type("plain", composing: false, in: draft)
        model.revise()
        reviser.run(.improve)
        #expect(await eventually { reviser.state == .done })
        #expect(reviser.text == "PLAIN" && draft.text == "plain", "An answer is only a proposal")
        reviser.replace(type)
        #expect(await model.finish())
        #expect(await stored("PLAIN").count == 1)
        reviser.undo(type)
        #expect(draft.text == "plain")
    }

    @Test func closingTheWindowWaitsForTheTypedText() async throws {
        var copied: String?
        let library = await library(copy: { [store] in copied = try? await store.text(of: $0[0]) }), window = try #require(library.window)
        library.model.newItem(in: SampleClips.other.id)
        library.model.type("typed just now", composing: true, in: try #require(library.model.draft))
        #expect(!library.windowShouldClose(window))
        #expect(await library.finish())
        #expect(await stored("typed just now").map(\.categoryID) == [SampleClips.other.id])
        #expect(library.windowShouldClose(window))
        library.model.type("typed, then copied", composing: false, in: try #require(library.model.draft))
        library.model.copyOpenItem()
        #expect(await library.finish() && copied == "typed, then copied")
    }

    @Test func changesFromElsewhereLeaveUnsavedTextAlone() async throws {
        let model = await library().model, clip = try await item(in: SampleClips.prompts)
        model.type("still typing", composing: true, in: try await open(clip, in: model))
        try await store.rename(clip.id, to: "Renamed in the panel")
        await model.refresh()
        #expect(model.draft?.text == "still typing")
        try await store.remove([clip.id])
        await model.refresh()
        #expect(await model.finish())
        #expect(await stored("still typing").count == 1)
    }

    @Test func anImportedPictureNeverOpensInTheTextEditorOfTheItemItReplaced() async throws {
        let model = await library().model, clip = try await item(in: SampleClips.prompts)
        _ = try await open(clip, in: model)
        var picture = ClipArchive.Item(title: clip.title, text: "", category: SampleClips.prompts.name, kind: .image)
        picture.items = [.init(representations: [.init(type: "public.png", data: Data([1, 2, 3]))])]
        try await store.merge(ClipArchive(items: [picture]), duplicates: .replaceSameTitle)
        await model.refresh()
        let draft = try #require(model.draft)
        #expect(draft.clip?.id == clip.id && !draft.isText)
        model.type("over it", composing: false, in: draft)
        #expect(await model.finish())
        #expect(try await store.payload(of: clip.id) == picture.items)
    }

    @Test func deletingACategoryKeepsItsItemsAndTheLastOneStays() async throws {
        let model = await library().model
        let before = await store.usage().library
        let prompts = await store.clips(matching: ClipQuery(scope: .category(SampleClips.prompts.id))).count
        // WHY: Added by an import after this window read its list.
        let imported = ClipCategory(name: "Imported")
        try await store.setCategories(SampleClips.categories + [imported], movingOrphansTo: nil)
        model.deleteCategory(SampleClips.prompts.id, movingItemsTo: SampleClips.other.id)
        #expect(await eventually { model.categories.map(\.id) == [SampleClips.birthdays, SampleClips.documents, SampleClips.other, imported].map(\.id) })
        #expect(model.counts[SampleClips.other.id] == prompts + 1)
        #expect(await store.usage().library == before)
        try await store.setCategories([SampleClips.other], movingOrphansTo: SampleClips.other.id)
        await model.refresh()
        model.deleteCategory(SampleClips.other.id, movingItemsTo: imported.id)
        await model.finish()
        #expect(await store.categories() == [SampleClips.other])
    }

    @Test func aPrivateItemStaysCoveredUntilUnlocked() async throws {
        var allows = false, copied: [String] = []
        let library = await library(copyText: { copied.append($0) }) { allows }
        let model = library.model, passport = try await item(in: SampleClips.documents)
        let draft = try await open(passport, in: model)
        #expect(model.isCovered(draft) && draft.text.isEmpty)
        model.move(passport.id, to: SampleClips.other.id)
        var open = SampleClips.documents
        open.isPrivate = false
        model.edit(SampleClips.documents)
        model.update(open)
        for _ in 0..<50 { await Task.yield() }
        await model.finish()
        #expect(await store.clip(passport.id)?.categoryID == SampleClips.documents.id)
        #expect(await store.categories().first { $0.id == open.id }?.isPrivate == true)

        allows = true
        model.select(passport)
        model.reveal()
        #expect(await eventually { model.draft?.text == passport.preview })
        // WHY: The page hides the button. This is the check behind it, for a category that turned private while the card was open.
        #expect(model.draft.map { !model.mayRevise($0) && model.reviser.open($0) } == true)
        model.reviser.run(.improve)
        #expect(await eventually { model.reviser.draft == nil && model.reviser.text.isEmpty })

        var editor: ClipLibraryTextView?
        #expect(await eventually { editor = shownView(in: library.window); return editor?.string == model.draft?.text })
        editor?.selectAll(nil)
        // WHY: Copied by AppKit, the text would enter the history as an ordinary clip.
        #expect(editor?.copySelectionPrivately() == true)
        #expect(copied == [passport.preview])
        model.cover()
        await model.finish()
        #expect(model.draft.map { model.isCovered($0) && $0.text.isEmpty } == true)

        // WHY: The name of an untitled item is its text, and the undo notice shows that name.
        try await store.rename(passport.id, to: nil)
        model.choose(nil)
        await model.finish()
        #expect(model.items.contains { $0.id == passport.id } && model.draft?.clip?.id != passport.id)
        model.delete(passport.id)
        await model.finish()
        let notice = try #require(model.removedTitle)
        #expect(!notice.isEmpty && !notice.contains(passport.preview))
    }

    private func open(_ clip: Clip, in model: ClipLibraryModel) async throws -> ClipLibraryDraft {
        model.select(clip)
        await model.finish()
        return try #require(model.draft)
    }
}
