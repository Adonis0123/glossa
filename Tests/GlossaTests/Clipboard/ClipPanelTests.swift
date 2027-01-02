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
        actions.copyText = { self.others.append("words " + $0) }
        actions.copy = { ids, _ in self.others.append("copy \(ids)"); return self.copies }
        actions.translate = { text in self.others.append("translate " + text); return .init { [translation = self.translation] in if let translation { $0.yield(.piece(translation)) }; $0.finish() } }
        actions.assistant = { ClipAssistant(engine: StubEngine(kind: .chatGPT)) }
        actions.suggester = actions.assistant
        actions.unlock = { self.unlocks += 1; return self.opens }
        return actions
    }
}

@MainActor func shownView<V: NSView>(in window: NSWindow?) -> V? {
    func find(_ view: NSView) -> V? { view as? V ?? view.subviews.lazy.compactMap(find).first }
    window?.contentView?.layoutSubtreeIfNeeded()
    return window?.contentView.flatMap(find)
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
        return await opened(ClipStore(inMemory: ClipArchive(categories: [prompts, ids], items: items)), service.actions)
    }

    private func opened(_ store: ClipStore, _ actions: ClipPanelActions) async -> ClipPanel {
        let panel = ClipPanel(store: store, status: status, actions: actions)
        panel.prepare()
        panel.model.begin()
        await panel.model.settle()
        return panel
    }

    private func run(_ commands: ClipPanelCommand..., on model: ClipPanelModel) async {
        for command in commands {
            model.perform(command)
            await model.settle()
        }
    }

    private func key(_ code: UInt16, _ characters: String, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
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
        let panel = await panel([("apple", nil), ("banana", nil)]), window = try #require(panel.window)
        let field = ClipPanelTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 20))
        window.contentView?.addSubview(field)
        #expect(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText())
        func press(_ code: UInt16, _ characters: String) throws -> Bool { panel.handle(try key(code, characters, in: window)) }
        for key in [(36, "\r"), (48, "\t"), (53, "\u{1B}"), (125, "\u{F701}")] as [(UInt16, String)] { #expect(try !press(key.0, key.1)) }
        await panel.model.settle()
        #expect(service.pasted.isEmpty && panel.model.picked.isEmpty && panel.model.selected == 1)
        editor.unmarkText()
        #expect(try press(125, "\u{F701}") && press(36, "\r"))
        await panel.model.settle()
        #expect(service.pasted.map(\.0) == [[2]])
    }

    @Test func privateItemStaysClosedUntilUnlocked() async throws {
        let panel = await panel([("note", nil), ("E00000042", ids)]), model = panel.model
        let row = model.row(try #require(model.clips.last))
        #expect(!row.body.contains("E0000") && !row.spoken.contains("E0000") && row.body.hasSuffix("0042"))
        #expect(service.unlocks == 0, "Showing the list asks for nothing")
        await run(.save, on: model)
        #expect(await eventually { _ = pane(in: panel); return panel.window?.field?.stringValue == "note" })
        panel.window?.makeFirstResponder(nil)
        panel.window?.returnToField()
        #expect(panel.window?.field?.currentEditor()?.selectedRange == NSRange(location: 4, length: 0), "After a click into the text, the next key must not replace the title")
        model.perform(.next)
        model.draft?.suggestion = ClipSuggestion(title: "Passport E00000042", category: nil)
        model.chooseDraftCategory(ids.id)
        #expect(model.draft?.suggestion == nil)
        #expect(model.draft?.category == ids.id && model.draft?.title == "", "A title is never masked, so it must not repeat the text")
        await run(.cancel, .move(1), .accept, .acceptPlain, .acceptQueue, .pasteRow(2), .copy, .pin, .edit, .save, .rename, .reveal, on: model)
        #expect(service.unlocks == 10 && model.reading?.state == .locked && model.reading?.text == "" && model.draft == nil)
        await run(.translate, .improve, .shorten, .instruct, .extend(-1), .accept, on: model)
        #expect(service.unlocks == 11 && service.pasted.isEmpty && service.others.isEmpty && model.answer == nil, "One private item locks the whole selection")
        service.opens = true
        await run(.cancel, .move(1), .accept, on: model)
        #expect(service.pasted.map(\.0) == [[2]])
        await run(.rename, .reveal, on: model)
        #expect(await eventually { pane(in: panel)?.string == "E00000042" })
        let text = try #require(pane(in: panel))
        text.selectAll(nil)
        text.copy(nil)
        #expect(service.others == ["words E00000042"], "Copied by AppKit, it would enter the history as an ordinary clip")
        await run(.cancel, .move(-1), on: model)
        #expect(model.reading?.text == "note")
        model.perform(.move(1))
        #expect(model.reading?.state == .locked)
    }

    private func pane(in panel: ClipPanel) -> ClipReadingTextView? { shownView(in: panel.window) }

    @Test func theTextBesideTheListIsTheWholeTextOfTheSelectedItem() async throws {
        let texts = ["one", "two", "three"].map { "\($0):\n\n1. First\n   - \(String(repeating: "\($0) word ", count: 120))\n\t- last \($0)  " }
        let panel = await panel(texts.map { ($0, prompts) }), model = panel.model
        #expect(await eventually { pane(in: panel)?.string == texts[0] })
        for (command, shown) in [(.move(1), 1), (.move(1), 2), (.move(-1), 1)] as [(ClipPanelCommand, Int)] {
            model.perform(command)
            let reading = try #require(model.reading)
            #expect(reading.clip.id == model.selected && texts[shown].hasPrefix(reading.text) && !reading.text.isEmpty, "Before the store answers")
        }
        #expect(await eventually { pane(in: panel)?.string == texts[1] })
        try await model.store.write("changed in the library", title: "Title", category: prompts.id, replacing: 2)
        #expect(await eventually { model.reading?.text == "changed in the library" })
        let window = try #require(panel.window), line = ClipLayout.shared.panelList(in: window.frame.width) + 0.5
        func owner(_ x: CGFloat, _ top: CGFloat) -> NSView? { window.contentView?.superview?.hitTest(NSPoint(x: x, y: window.frame.height - top)) }
        #expect([-6, 0, 10].allSatisfy { owner(line + $0, 200) is ClipDividerHandle }, "A hand does not hit one exact point")
        #expect([(1, 200), (5, 200), (555, 200), (280, 5), (280, 415), (13, 13), (547, 407)].allSatisfy { owner($0, $1) === window.edges } && window.edges.trackingAreas.count == 8)
        #expect([(24, 22), (500, 22), (500, 60), (60, 405)].allSatisfy { owner($0, $1) is ClipGripView }, "Search strip, tabs and footer move the panel")
        #expect([(100, 110), (100, 370), (252, 110), (285, 96), (400, 96), (400, 120), (400, 370), (540, 22)].allSatisfy { !(owner($0, $1) is ClipGripView) }, "The list, the text and the close button do not")
        let title = try #require(pane(in: panel))
        #expect(window.makeFirstResponder(title) && title.string == "Title")
        for act in [title.selectAll, title.copy] { act(nil) }
        #expect(service.others == ["words Title"])
        window.sendEvent(try key(17, "t", in: window))
        #expect(model.text == "t", "Letters search, also after a click into the text")
        await model.settle()
        try await model.store.setCategories([ClipCategory(id: prompts.id, name: prompts.name, isPrivate: true), ids], movingOrphansTo: nil)
        #expect(await eventually { model.reading?.state == .locked && model.reading?.text == "" && pane(in: panel)?.isSelectable != true }, "Its category turned private")
        model.end()
        #expect(model.reading == nil)
    }

    @Test func aPageKeepsItsItemWhateverIsSelectedOrPicked() async throws {
        let model = await panel([("a", nil), ("b", nil), ("c", nil)]).model
        for command in [.next, .instruct] as [ClipPanelCommand] { model.perform(command) }
        #expect(model.page == .instruct && model.chosen.map(\.id) == [1], "The page shows what will be sent, not the item under the cursor")
        try await model.store.remove([1])
        #expect(await eventually { model.page == .list })
        await run(.cancel, .next, .translate, on: model)
        model.retry()
        await model.settle()
        #expect(service.others == ["translate b", "translate b"] && model.current?.id == 3)
        try await model.store.remove([2])
        model.retry()
        await model.settle()
        #expect(service.others.count == 2)
    }

    @Test func draggedSizesComeBackAndASmallScreenDoesNotReplaceThem() throws {
        let suite = "ClipLayout-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let layout = ClipLayout(defaults: defaults)
        (layout[.panelWidth], layout[.panelHeight], layout[.panelList]) = (1_100, 700, 900)
        let later = ClipLayout(defaults: defaults), small = CGSize(width: 800, height: 500)
        #expect(later.panel(fitting: small) == small && later.panel(fitting: CGSize(width: 2_000, height: 1_200)) == CGSize(width: 1_100, height: 700))
        #expect(later.panelList(in: 800) == 800 - ClipLayout.smallestReading && later.panelList(in: 300) == ClipLayout.smallestList)
        #expect(ClipLayout(defaults: defaults)[.panelList] == 900)
        later.remember(CGSize(width: 700, height: 500), insteadOf: small, as: .panelWidth, .panelHeight)
        #expect(ClipLayout(defaults: defaults).panel(fitting: CGSize(width: 2_000, height: 1_200)) == CGSize(width: 700, height: 700), "Only the width was dragged")
        later.reset(ClipLayout.Part.panel)
        #expect(ClipLayout(defaults: defaults)[.panelWidth] == ClipLayout.standard(.panelWidth))
        #expect(later.sidebars(in: ClipLayout.smallestLibrary.width) == 140...180, "A drag stores only what the window can show")
        for (part, size) in [("librarySidebar", Double.nan), ("libraryList", -5)] { defaults.set(size, forKey: "clipboardLayout." + part) }
        let broken = ClipLayout(defaults: defaults)
        #expect(broken[.librarySidebar] == ClipLayout.standard(.librarySidebar) && broken[.libraryList] == ClipLayout.standard(.libraryList))
        let screen = NSRect(x: 0, y: 0, width: 1_728, height: 1_117), space = NSRect(x: 80, y: 0, width: 1_648, height: 1_080)
        #expect(ClipPanel.frame(of: CGSize(width: 1_640, height: 600), on: screen, visible: space).minX == 80, "Beside a Dock on the left, not under it")
        let start = NSRect(x: 500, y: 200, width: 820, height: 600), far = CGSize(width: 9_999, height: 9_999), smallest = ClipLayout.smallestPanel
        #expect(ClipPanelEdges.Pull(x: -1, y: -1).applied(to: start, by: far, smallest: smallest, within: space) == NSRect(x: 760, y: 380, width: 560, height: 420), "The other corner stays")
        #expect(ClipPanelEdges.Pull(x: 1).applied(to: start, by: far, smallest: smallest, within: space) == NSRect(x: 500, y: 200, width: 1_228, height: 600), "Ends at the screen's edge")
    }

    @Test func aFilledPrivateTemplateAsksAgainBeforeItIsPasted() async {
        let model = await panel([("No. {{number}}", ids)]).model
        service.opens = true
        await run(.accept, on: model)
        model.blanks?.values["number"] = "42"
        service.opens = false
        await run(.accept, on: model)
        #expect(service.others.isEmpty && model.blanks?.values["number"] == "42")
        service.opens = true
        await run(.accept, on: model)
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
        await run(.translate, .acceptReplacing, on: model)
        let replaced = try await model.store.text(of: id)
        await run(.undo, on: model)
        let restored = try await model.store.payload(of: id), clip = await model.store.clip(id)
        #expect(replaced == "new" && restored == item.items && clip?.title == "Reply" && clip?.hasFormatting == true)
    }

    @Test func lookingAtThePageBeforeTurningOnCreatesNothing() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("glossa-panel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let panel = await opened(ClipStore(folder: folder, retention: .month), service.actions)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        status.recording = .on
        panel.prepare()
        #expect(await eventually { panel.model.isLoaded })
    }

    @Test func deletingKeepsThePlaceInTheListAndUndoReturnsToTheItem() async {
        let model = await panel([("a", nil), ("b", nil), ("c", nil)]).model
        for command in [.move(1), .delete] as [ClipPanelCommand] { model.perform(command) }
        #expect(model.selected == 3, "Before the store answers")
        await model.settle()
        #expect(model.selected == 3 && model.clips.map(\.id) == [1, 3])
        await run(.delete, on: model)
        #expect(model.selected == 1, "The last row falls back to the one above")
        await run(.menu, .move(1), .cancel, .undo, on: model)
        #expect(model.selected == 3 && model.clips.map(\.id) == [1, 3])
    }

    @Test func severalItemsPasteInTheOrderTheyWereCopied() async {
        let model = await panel([("newest", nil), ("middle", nil), ("skipped", nil), ("oldest", nil)]).model
        await run(.next, .move(2), .next, .move(-2), .next, .accept, on: model)
        #expect(service.pasted.map(\.0) == [[4, 2, 1]] && service.pasted.first?.1 == .joined(separator: "\n"))
        for id in [3, 9] as [Clip.ID] { model.activate(id) }
        await model.settle()
        #expect(service.pasted.map(\.0) == [[4, 2, 1], [3]], "A double-click means its own row, not the ones picked before")
        await run(.move(.min), .extend(1), .extend(1), .extend(-1), .acceptQueue, on: model)
        #expect(service.others == ["queue [2, 1]"], "Going back shortens the range")
        for copies in [false, true] {
            service.copies = copies
            await run(.copy, on: model)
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

    @Test func aPictureIsZoomedAndDraggedAndTheNextOneStartsWhole() async throws {
        let store = ClipStore(inMemory: ClipArchive())
        for width in [3_200, 2_400] { try await store.merge(picture(width), duplicates: .keepBoth) }
        status.recording = .on
        let panel = await opened(store, service.actions), model = panel.model, window = try #require(panel.window)
        func pane() -> ClipPictureScroll? { shownView(in: window) }
        #expect(await eventually { _ = pane(); return model.scale?.isFitted == true && model.reading?.state == .ready })
        let scroll = try #require(pane()), view = scroll.picture, whole = scroll.magnification, width = model.reading?.clip.pixelSize?.width ?? 0
        #expect(model.reading?.image?.width == 1_600 && view.frame.width == CGFloat(width) && !model.perform(.scroll(1)))
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, clicks: Int = 1) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 200), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
        }
        func drag(by way: CGFloat) throws {
            view.mouseDown(with: try mouse(.leftMouseDown, 400))
            view.mouseDragged(with: try mouse(.leftMouseDragged, 400 + way))
            view.mouseUp(with: try mouse(.leftMouseUp, 400 + way))
        }
        let resting = scroll.contentView.bounds
        window.returnToField()
        let editor = try #require(window.field?.currentEditor())
        editor.string = "Scan"
        editor.selectedRange = NSRange(location: 1, length: 0)
        try drag(by: -50)
        #expect(scroll.contentView.bounds == resting, "A whole picture has nowhere to go")
        #expect(editor.selectedRange.location == 1 && window.field?.currentEditor() === editor, "The next letter goes where the cursor was")
        editor.string = ""
        view.mouseDown(with: try mouse(.leftMouseDown, 400, clicks: 2))
        #expect(scroll.magnification > whole * 1.5)
        #expect(await eventually { model.reading?.image?.width == width }, "Zoomed in, the decode made for the pane is a blur")
        let before = scroll.contentView.bounds.minX
        try drag(by: -50)
        #expect(abs(scroll.contentView.bounds.minX - before - 50 / scroll.magnification) < 1.5, "The picture stays under the hand")
        try drag(by: 100_000)
        #expect(abs(scroll.contentView.bounds.minX) < 1, "It cannot be dragged out of sight")
        for command in [.zoom(.larger), .zoom(.fit)] as [ClipPanelCommand] {
            #expect(model.perform(command))
            #expect(await eventually { _ = pane(); return model.scale?.isFitted == (command == .zoom(.fit)) })
        }
        model.perform(.zoom(.larger))
        #expect(await eventually { _ = pane(); return model.scale?.isFitted == false })
        await run(.move(1), on: model)
        #expect(await eventually { _ = pane(); return model.scale?.isFitted == true && model.reading?.state == .ready && model.reading?.image?.width == 1_600 })
    }

    @Test func pictureLimitsAndZoomKeysOfOtherKeyboards() {
        #expect(ClipPanelImages.detail(of: ClipPixelSize(width: 1_000, height: 15_000)) == 15_000)
        #expect(ClipPanelImages.detail(of: ClipPixelSize(width: 20_000, height: 20_000)) <= 6_400 && ClipPanelImages.detail(of: ClipPixelSize(width: 10, height: 60_000)) == 16_384)
        func press(_ code: UInt16, zooms: Bool) -> ClipPanelCommand? { ClipPanelKeystroke(code: code, characters: "+", flags: .command).command(isComposing: false, zooms: zooms) }
        #expect(press(30, zooms: true) == .zoom(.larger) && press(30, zooms: false) == .stepCategory(1) && press(18, zooms: true) == .pasteRow(1), "German, then Czech")
        #expect(ClipPictureScroll.fit(CGSize(width: 40, height: 40), in: CGSize(width: 500, height: 500)) == 1)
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
        let panel = await opened(store, actions)
        panel.model.perform(.copyImageText)
        #expect(await eventually { panel.model.notice != nil })
        #expect(service.others == (isReplaced ? [] : ["words old words"]))
    }
}
