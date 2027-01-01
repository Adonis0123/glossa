import AppKit
import GlossaClipboard
import GlossaCore
import Testing
@testable import Glossa

@MainActor
private final class Service {
    var pasted: [([Clip.ID], ClipPasteStyle)] = []
    var others: [String] = []
    var unlocks = 0
    var opens = false
    var copies = true
    var translation: String?

    var actions: ClipPanelActions {
        var actions = ClipPanelActions()
        actions.paste = { self.pasted.append(($0, $1)) }
        actions.pasteText = { self.others.append("text " + $0) }
        actions.startQueue = { self.others.append("queue \($0)") }
        actions.annotate = { self.others.append("annotate \($0)") }
        actions.pinToScreen = { self.others.append("pin \($0)") }
        actions.openLibrary = { item, _ in self.others.append("library \(item ?? 0)") }
        actions.copy = { ids, _ in self.others.append("copy \(ids)"); return self.copies }
        actions.translate = { text in self.others.append("translate " + text); return .init { [translation = self.translation] in if let translation { $0.yield(.piece(translation)) }; $0.finish() } }
        actions.assistant = { ClipAssistant(engine: StubEngine(kind: .chatGPT)) }
        actions.suggester = actions.assistant
        actions.unlock = { self.unlocks += 1; return self.opens }
        return actions
    }
}

@Suite @MainActor struct ClipPanelTests {
    private let service = Service()
    private let status = ClipStatus()
    private let ids = ClipCategory(name: "IDs", isPrivate: true)
    private let prompts = ClipCategory(name: "Prompts")

    // WHY: Ids follow this order, from 1. The first text is the newest.
    private func panel(_ texts: [(String, ClipCategory?)]) async -> ClipPanel {
        status.recording = .on
        let items = texts.enumerated().map { index, text in
            var item = ClipArchive.Item(text: text.0, category: text.1?.name)
            item.createdAt = Date(timeIntervalSinceReferenceDate: 1_000 - Double(index))
            return item
        }
        let store = ClipStore(inMemory: ClipArchive(categories: [prompts, ids], items: items))
        let panel = ClipPanel(store: store, status: status, actions: service.actions)
        panel.prepare()
        panel.model.begin()
        await panel.model.settle()
        return panel
    }

    @Test func returnDuringARunningSearchPastesTheNewResultNotTheOldFirstRow() async {
        let model = await panel([("apple", nil), ("banana", nil), ("cherry", nil)]).model
        model.text = "ch"
        model.perform(.accept)
        #expect(service.pasted.isEmpty && model.selected == 1, "The old rows are still on screen")
        await model.settle()
        #expect(service.pasted.map(\.0) == [[3]])
        model.text = "ban"
        model.perform(.accept)
        model.text = "bananas"
        await model.settle()
        #expect(service.pasted.count == 1 && model.clips.isEmpty, "Typing on takes the waiting Return back")
    }

    @Test func keysBelongToTheInputMethodWhileItComposes() async throws {
        let panel = await panel([("apple", nil), ("banana", nil)])
        let window = try #require(panel.window)
        let field = ClipPanelTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 20))
        window.contentView?.addSubview(field)
        #expect(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText())
        func press(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) throws -> Bool {
            panel.handle(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
        }
        for key in [(36, "\r"), (48, "\t"), (53, "\u{1B}"), (125, "\u{F701}")] as [(UInt16, String)] { #expect(try !press(key.0, key.1)) }
        await panel.model.settle()
        #expect(service.pasted.isEmpty && panel.model.picked.isEmpty && panel.model.selected == 1)
        editor.unmarkText()
        #expect(try press(125, "\u{F701}") && press(36, "\r"))
        await panel.model.settle()
        #expect(service.pasted.map(\.0) == [[2]])
    }

    @Test func privateItemStaysClosedUntilUnlocked() async throws {
        let model = await panel([("note", nil), ("E00000042", ids)]).model
        let row = model.row(try #require(model.clips.last))
        #expect(!row.body.contains("E0000") && !row.spoken.contains("E0000") && row.body.hasSuffix("0042"))
        #expect(service.unlocks == 0, "Showing the list asks for nothing")
        model.perform(.save)
        await model.settle()
        #expect(model.draft?.title == "note")
        model.perform(.next)
        model.draft?.suggestion = ClipSuggestion(title: "Passport E00000042", category: nil)
        model.chooseDraftCategory(ids.id)
        #expect(model.draft?.suggestion == nil)
        #expect(model.draft?.category == ids.id && model.draft?.title == "", "A title is never masked, so it must not repeat the text")
        model.perform(.cancel)
        model.perform(.move(1))
        for command in [.accept, .acceptPlain, .acceptQueue, .pasteRow(2), .copy, .pin, .edit, .save, .rename, .preview] as [ClipPanelCommand] {
            model.perform(command)
            await model.settle()
        }
        #expect(service.unlocks == 10 && model.preview == nil && model.draft == nil)
        for command in [.translate, .improve, .shorten, .instruct] as [ClipPanelCommand] {
            model.perform(command)
            await model.settle()
        }
        model.perform(.extend(-1))
        model.perform(.accept)
        await model.settle()
        #expect(service.unlocks == 11 && service.pasted.isEmpty && service.others.isEmpty && model.answer == nil, "One private item locks the whole selection")
        model.perform(.cancel)
        model.perform(.move(1))
        service.opens = true
        model.perform(.accept)
        await model.settle()
        #expect(service.pasted.map(\.0) == [[2]])
    }

    @Test func aCommandActsOnTheItemOnScreenNotOnOnePickedBefore() async {
        let model = await panel([("a", nil), ("b", nil), ("E00000042", ids)]).model
        for command in [.next, .preview] as [ClipPanelCommand] { model.perform(command) }
        await model.settle()
        #expect(model.preview?.clip.id == 2 && model.picked.keys.sorted() == [1])
        model.perform(.accept)
        await model.settle()
        #expect(service.pasted.map(\.0) == [[2]])
        for command in [.cancel, .move(1), .instruct] as [ClipPanelCommand] { model.perform(command) }
        #expect(model.page == .instruct && model.chosen.map(\.id) == [1], "The page shows what will be sent, not the private item under the cursor")
        try? await model.store.remove([1])
        #expect(await eventually { model.page == .list })
    }

    @Test func aRetrySendsTheItemOnThePageNotTheOnePickedBefore() async throws {
        let model = await panel([("a", nil), ("b", nil)]).model
        for command in [.next, .preview] as [ClipPanelCommand] { model.perform(command) }
        await model.settle()
        model.perform(.translate)
        await model.settle()
        model.retry()
        await model.settle()
        #expect(service.others == ["translate b", "translate b"])
        try await model.store.remove([2])
        model.retry()
        await model.settle()
        #expect(service.others.count == 2)
    }

    @Test func aDoubleClickPastesItsOwnRowNotTheOnePickedBefore() async {
        let model = await panel([("a", nil), ("b", nil)]).model
        model.perform(.next)
        for id in [2, 9] as [Clip.ID] { model.activate(id) }
        await model.settle()
        #expect(service.pasted.map(\.0) == [[2]])
    }

    @Test func aFilledPrivateTemplateAsksAgainBeforeItIsPasted() async {
        let model = await panel([("No. {{number}}", ids)]).model
        service.opens = true
        model.perform(.accept)
        await model.settle()
        model.blanks?.values["number"] = "42"
        service.opens = false
        model.perform(.accept)
        await model.settle()
        #expect(service.others.isEmpty && model.blanks?.values["number"] == "42")
        service.opens = true
        model.perform(.accept)
        await model.settle()
        #expect(service.others == ["text No. 42"])
    }

    @Test func undoingAReplacementBringsTheFormatsBack() async throws {
        let model = await panel([]).model
        var item = ClipArchive.Item(title: "Reply", text: "old", category: "Prompts")
        item.items = [.init(representations: [.init(type: "public.utf8-plain-text", data: Data("old".utf8)), .init(type: "public.rtf", data: Data("{\\rtf1 old}".utf8))])]
        try await model.store.merge(ClipArchive(items: [item]), duplicates: .skip)
        #expect(await eventually { model.clips.count == 1 })
        let id = try #require(model.clips.first?.id)
        service.translation = "new"
        model.perform(.translate)
        await model.settle()
        model.perform(.acceptReplacing)
        await model.settle()
        let replaced = try await model.store.text(of: id)
        model.perform(.undo)
        await model.settle()
        let restored = try await model.store.payload(of: id), clip = await model.store.clip(id)
        #expect(replaced == "new" && restored == item.items && clip?.title == "Reply" && clip?.hasFormatting == true)
    }

    @Test func lookingAtThePageBeforeTurningOnCreatesNothing() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("glossa-panel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let panel = ClipPanel(store: ClipStore(folder: folder, retention: .month), status: status, actions: service.actions)
        panel.prepare()
        panel.model.begin()
        await panel.model.settle()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        status.recording = .on
        panel.prepare()
        #expect(await eventually { panel.model.isLoaded })
    }

    @Test func deletingKeepsThePlaceInTheListAndUndoReturnsToTheItem() async {
        let model = await panel([("a", nil), ("b", nil), ("c", nil)]).model
        model.perform(.move(1))
        model.perform(.delete)
        #expect(model.selected == 3, "Before the store answers")
        await model.settle()
        #expect(model.selected == 3 && model.clips.map(\.id) == [1, 3])
        model.perform(.delete)
        await model.settle()
        #expect(model.selected == 1, "The last row falls back to the one above")
        for command in [.menu, .move(1), .cancel, .undo] as [ClipPanelCommand] { model.perform(command) }
        await model.settle()
        #expect(model.selected == 3 && model.clips.map(\.id) == [1, 3])
    }

    @Test func severalItemsPasteInTheOrderTheyWereCopied() async {
        let model = await panel([("newest", nil), ("middle", nil), ("skipped", nil), ("oldest", nil)]).model
        model.perform(.next)
        model.perform(.move(2))
        model.perform(.next)
        model.perform(.move(-2))
        model.perform(.next)
        model.perform(.accept)
        await model.settle()
        #expect(service.pasted.map(\.0) == [[4, 2, 1]] && service.pasted.first?.1 == .joined(separator: "\n"))
        model.perform(.cancel)
        model.perform(.move(.min))
        model.perform(.extend(1))
        model.perform(.extend(1))
        model.perform(.extend(-1))
        model.perform(.acceptQueue)
        await model.settle()
        #expect(service.others == ["queue [2, 1]"], "Going back shortens the range")
        for copies in [false, true] {
            service.copies = copies
            model.perform(.copy)
            await model.settle()
            #expect((model.notice != nil) == copies, "Says Copied only when something was copied")
        }
    }

    private func picture(_ width: Int) throws -> ClipArchive {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 40, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        var item = ClipArchive.Item(title: "Scan", text: "", category: "Notes", kind: .image)
        item.items = [.init(representations: [.init(type: "public.png", data: try #require(bitmap.representation(using: .png, properties: [:])))])]
        return ClipArchive(items: [item])
    }

    @Test func aReplacedPictureShowsItself() async throws {
        let store = ClipStore(inMemory: ClipArchive())
        for width in [60, 90] {
            try await store.merge(picture(width), duplicates: .replaceSameTitle)
            let clip = try #require(await store.clips(matching: ClipQuery()).first)
            #expect(await ClipPanelImages.thumbnail(of: clip, from: store)?.width == width)
        }
    }

    @Test(arguments: [false, true]) func wordsOfAPictureAreCopiedOnlyWhileItIsThere(isReplaced: Bool) async throws {
        let store = ClipStore(inMemory: try picture(60)), next = try picture(90)
        status.recording = .on
        var actions = service.actions
        actions.recognizeText = { _ in
            if isReplaced { _ = try? await store.merge(next, duplicates: .replaceSameTitle) }
            return "old words"
        }
        actions.copyText = { [service] in service.others.append("words " + $0) }
        let panel = ClipPanel(store: store, status: status, actions: actions)
        panel.prepare()
        panel.model.begin()
        await panel.model.settle()
        panel.model.perform(.copyImageText)
        #expect(await eventually { panel.model.notice != nil })
        #expect(service.others == (isReplaced ? [] : ["words old words"]))
    }
}
