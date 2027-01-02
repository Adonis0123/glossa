import AppKit
import GlossaCore
import Observation
import SwiftUI

// WHY: Holds ids and light rows. Full text and pictures load for the selected item only and leave with the selection.
@MainActor
@Observable
final class ClipPanelModel {
    enum Page { case list, instruct, answer }

    struct Draft {
        enum Purpose {
            case save([Clip]), rename(Clip), text(String)

            var clip: Clip? {
                switch self {
                case .save(let clips): clips.first
                case .rename(let clip): clip
                case .text: nil
                }
            }
        }

        var purpose: Purpose
        var title: String
        var prefill: String
        var category: ClipCategory.ID?
        var suggestion: ClipSuggestion?

        init(_ purpose: Purpose, title: String) {
            (self.purpose, self.title, prefill) = (purpose, title, title)
        }

        // WHY: The list places its rows by height, so this card states its own.
        var height: CGFloat { 16 + 28 + (hasCategories ? 32 : 0) + (suggestion == nil ? 0 : 26) }
        var hasTitle: Bool { if case .save(let clips) = purpose { clips.count == 1 } else { true } }
        var hasCategories: Bool { if case .rename = purpose { false } else { true } }
    }

    struct Blanks {
        let clip: Clip
        let text: String
        let names: [String]
        var values: [String: String] = [:]
        var index = 0
    }

    // WHY: What stands beside the list. Clip and contents are one value and change in one step, so a title never stands over the text of another item.
    struct Reading {
        enum State { case locked, loading, ready, failed }

        var clip: Clip
        let isPrivate: Bool
        // WHY: While loading, the beginning that the list already holds. The rest is added below it.
        var text = ""
        var image: CGImage?
        var hasDetail = false
        var state = State.ready

        func shows(_ other: Clip, isPrivate: Bool) -> Bool { clip.id == other.id && clip.contentID == other.contentID && self.isPrivate == isPrivate }
    }

    struct Answer {
        enum Work: Equatable { case translate, command(ClipCommand) }
        enum State: Equatable { case running, done, failed(String) }
        let clip: Clip
        let work: Work
        var source = ""
        // WHY: Undoing a replacement must bring back every copied format, not only the words.
        var original: [PasteboardItemSnapshot] = []
        var engine: EngineKind?
        var text = ""
        var state = State.running
    }

    struct Menu {
        var text = "" { didSet { if text != oldValue { index = 0 } } }
        var index = 0
        var assistant: EngineKind?
    }

    struct Notice: Equatable {
        enum Tone { case plain, success, failure }
        var text: String
        var tone = Tone.plain
        var undo = false
    }

    private enum Undo { case removal, text(Clip.ID?, ClipArchive.Item) }

    static let readingLimit = 12_000

    let status: ClipStatus
    @ObservationIgnored let store: any ClipStoring
    @ObservationIgnored let actions: ClipPanelActions
    @ObservationIgnored var preferences: () -> ClipboardPreferences = { ClipboardPreferences() }
    @ObservationIgnored var blankNames: (String) -> [String] = { ClipTemplate($0).variables }
    @ObservationIgnored var close: () -> Void = {}
    @ObservationIgnored var resetLayout: () -> Void = {}
    // WHY: The Touch ID prompt takes the keyboard, and macOS does not give it back to a panel that never activates.
    @ObservationIgnored var takeKeyboard: () -> Void = {}

    var text = "" { didSet { if text != oldValue { newQuery() } } }
    var instruction = ""
    private(set) var kind: ClipKind?
    private(set) var scope = ClipQuery.Scope.everything
    private(set) var clips: [Clip] = [] {
        didSet {
            tops = clips.reduce(into: [0]) { $0.append($0[$0.count - 1] + ClipPanelRow.height(of: $1, isMatch: isSearching)) }
        }
    }
    // WHY: Where each row starts, and at the end where the last one stops. Rows have fixed heights, so 10,000 of them need no layout.
    @ObservationIgnored private(set) var tops: [CGFloat] = [0]
    // WHY: Belongs to the rows on screen, not to the letters typed since. Their heights depend on it.
    private(set) var isSearching = false
    private(set) var categories: [ClipCategory] = []
    private(set) var isLoaded = false
    private(set) var selected: Clip.ID? { didSet { read() } }
    private(set) var picked: [Clip.ID: Clip] = [:]
    private(set) var page = Page.list
    private(set) var reading: Reading?
    private(set) var scroll = ClipTextScroll()
    var edges = ClipTextEdges()
    private(set) var zoom = ClipPictureZoom()
    // WHY: Nil while no picture is shown, so the zoom keys have nothing to act on.
    private(set) var scale: ClipPictureScale?
    private(set) var answer: Answer?
    private var instructed: Clip?
    private(set) var notice: Notice?
    private(set) var isUnlocking = false
    private(set) var focus = 0
    // WHY: Changes when the list starts over. The first row can stay the same one, and the list must still return to it.
    private(set) var restarts = 0
    var draft: Draft?
    var blanks: Blanks?
    var menu: Menu?

    // WHY: False from a keystroke until its rows arrive. Commands wait for that instead of acting on the old rows.
    @ObservationIgnored private var isSettled = false
    @ObservationIgnored private var deferred: [ClipPanelCommand] = []
    @ObservationIgnored private var followsNewest = true
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var session = 0
    // WHY: Files may go while the panel is closed. Rows look again each time it opens.
    private(set) var openings = 0
    @ObservationIgnored private var undoable: Undo?
    @ObservationIgnored private var rangeStart: Clip.ID?
    @ObservationIgnored private var beforeRange: [Clip.ID: Clip] = [:]
    @ObservationIgnored private var lastCategory: ClipCategory.ID?
    @ObservationIgnored private var folders: [ClipCategory.ID: ClipCategory] = [:]
    @ObservationIgnored private(set) var queryTask: Task<Void, Never>?
    @ObservationIgnored private(set) var job: Task<Void, Never>?
    @ObservationIgnored private var writing: Task<Void, Never>?
    @ObservationIgnored private(set) var answerTask: Task<Void, Never>?
    @ObservationIgnored private var suggestionTask: Task<Void, Never>?
    @ObservationIgnored private var readingTask: Task<Void, Never>?
    @ObservationIgnored private var isOpen = false
    @ObservationIgnored private var coverTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var changesTask: Task<Void, Never>?

    init(store: any ClipStoring, status: ClipStatus, actions: ClipPanelActions) {
        self.store = store
        self.status = status
        self.actions = actions
    }

    isolated deinit { changesTask?.cancel() }

    func listen() {
        // WHY: Before the owner turns the history on, not even an empty store may be created. The page shown then needs none.
        guard changesTask == nil, status.recording != .off else { return }
        refresh()
        changesTask = Task { [weak self, changes = store.changes] in
            for await _ in changes { self?.refresh() }
        }
    }

    func begin() {
        // WHY: Something may have been copied a moment ago. A quick Return waits for it instead of pasting the one before.
        isSettled = false
        isOpen = true
        followsNewest = true
        selected = clips.first?.id
        focus += 1
        restarts += 1
        openings += 1
        if status.recording != .off { refresh() }
    }

    // WHY: Everything read for one opening ends here, so a revealed document is not in memory while the panel is hidden.
    func end() {
        session += 1
        isOpen = false
        read()
        ClipPanelImages.forget()
        leavePage()
        deferred = []
        picked = [:]
        rangeStart = nil
        notice = nil
        undoable = nil
        menu = nil
        isUnlocking = false
        let isDefault = text.isEmpty && kind == nil && scope == .everything
        (kind, scope) = (nil, .everything)
        text = ""
        followsNewest = true
        if !isDefault { newQuery() }
    }

    private func newQuery() {
        isSettled = false
        deferred = []
        rangeStart = nil
        refresh()
    }

    private func refresh() {
        generation += 1
        let mine = generation
        let query = ClipQuery(text: text.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind, scope: scope, limit: .max)
        queryTask?.cancel()
        queryTask = Task { [weak self, store] in
            let found = await store.clips(matching: query)
            // WHY: Asked for second, so a clip never arrives before the category that makes it private.
            let categories = await store.categories()
            guard let self, mine == generation else { return }
            apply(found, categories)
        }
    }

    private func apply(_ found: [Clip], _ categories: [ClipCategory]) {
        if case .category(let id) = scope, !categories.contains(where: { $0.id == id }) {
            scope = .everything
            newQuery()
            return
        }
        let position = clips.firstIndex { $0.id == selected } ?? 0
        if self.categories != categories {
            self.categories = categories
            folders = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
        }
        isSearching = !words.isEmpty
        clips = found
        isLoaded = true
        if !picked.isEmpty { for clip in found where picked[clip.id] != nil { picked[clip.id] = clip } }
        if !isSettled || followsNewest {
            selected = found.first?.id
        } else if !found.contains(where: { $0.id == selected }) {
            selected = found.indices.contains(position) ? found[position].id : found.last?.id
        }
        // WHY: The clip on screen may be gone, or have moved to a private category since.
        if let shown = subject {
            if let now = found.first(where: { $0.id == shown.id }) {
                if isPrivate(now) != isPrivate(shown) { leavePage() }
            } else { leavePage() }
        }
        // WHY: The selected item can keep its place and still hold other words, or have become private.
        read()
        if !isSettled { restarts += 1 }
        isSettled = true
        let waiting = deferred
        deferred = []
        waiting.forEach { perform($0) }
    }

    var current: Clip? { clips.first { $0.id == selected } }

    // WHY: Oldest first, the order in which the user copied them. The numbers on the rows show it.
    var chosen: [Clip] {
        // WHY: On these pages one clip is on screen, and a command must not act on another one picked in the list.
        if let subject { return [subject] }
        guard !picked.isEmpty else { return current.map { [$0] } ?? [] }
        return picked.values.sorted { ($0.usedAt, $0.id) < ($1.usedAt, $1.id) }
    }

    private var subject: Clip? {
        switch page {
        case .instruct: instructed
        case .list, .answer: nil
        }
    }

    var words: [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }
    func category(of clip: Clip) -> ClipCategory? { clip.categoryID.flatMap { folders[$0] } }
    func isPrivate(_ clip: Clip) -> Bool { clip.isInLibrary && category(of: clip)?.isPrivate != false }
    func row(_ clip: Clip) -> ClipPanelRow { ClipPanelRow(clip, category: category(of: clip), words: words, blanks: blankNames) }
    func shortcut(of id: Clip.ID) -> Int? { clips.prefix(9).firstIndex { $0.id == id }.map { $0 + 1 } }
    func mayUseEngine(_ clip: Clip) -> Bool { !isPrivate(clip) }

    var returnVerb: String { preferences().pastesOnReturn ? UIStrings.text("Paste", "粘贴") : UIStrings.text("Copy", "复制") }

    var scopes: [ClipQuery.Scope] { [.everything, .history] + categories.map { .category($0.id) } }

    // WHY: False hands the key to the focused text field.
    @discardableResult
    func perform(_ command: ClipPanelCommand) -> Bool {
        if command == .nothing || isUnlocking { return true }
        if command == .close { close(); return true }
        guard status.recording != .off else {
            switch command {
            case .cancel: close()
            case .accept: actions.turnOn()
            default: break
            }
            return true
        }
        if case .scroll(let pages) = command {
            // WHY: Option with an arrow moves the cursor to the start or end of a field. Forms keep that, and so does a search with nothing to scroll.
            guard page == .list, menu == nil, draft == nil, blanks == nil, edges.scrolls else { return false }
            scroll = ClipTextScroll(turn: scroll.turn + 1, pages: pages)
            return true
        }
        if case .zoom(let action) = command {
            guard page == .list, menu == nil, scale != nil else { return false }
            zoom = ClipPictureZoom(turn: zoom.turn + 1, action: action)
            return true
        }
        if menu != nil { return performInMenu(command) }
        // WHY: The text beside an open form still has its Show button.
        if command == .reveal, draft != nil || blanks != nil {
            toggleCover()
            return true
        }
        if draft != nil { return performInDraft(command) }
        if blanks != nil { return performInBlanks(command) }
        switch page {
        case .list: return performInList(command)
        case .instruct: return performInInstruction(command)
        case .answer: return performInAnswer(command)
        }
    }

    private func performInList(_ command: ClipPanelCommand) -> Bool {
        if command.actsOnRows, !isSettled {
            deferred.append(command)
            return true
        }
        switch command {
        case .move(let step): move(step)
        case .extend(let step): extend(step)
        case .next, .previous: togglePick(thenMove: command == .next ? 1 : -1)
        case .pasteRow(let number): if clips.indices.contains(number - 1) { paste([clips[number - 1]], plain: false) }
        case .cancel: stepBack()
        case .complete: return false
        default: return performOnItem(command)
        }
        return true
    }

    private func performOnItem(_ command: ClipPanelCommand) -> Bool {
        let chosen = chosen
        if command.actsOnRows { followsNewest = false }
        switch command {
        case .accept, .acceptReplacing: paste(chosen, plain: false)
        case .acceptPlain: paste(chosen, plain: true)
        case .acceptQueue: withAccess(to: chosen) { [actions] in actions.startQueue(chosen.map(\.id)) }
        case .pasteJoined(let separator): withAccess(to: chosen) { [actions] in actions.paste(chosen.map(\.id), .joined(separator: separator)) }
        case .copy: copy(chosen)
        case .menu: menu = Menu(assistant: actions.assistant()?.engine.kind)
        case .reveal: toggleCover()
        case .translate: ask(.translate)
        case .improve: ask(.command(.improve))
        case .shorten: ask(.command(.shorten))
        case .instruct: startInstruction()
        case .copyImageText: copyImageText()
        case .annotate: if let clip = single(.image) { withAccess(to: [clip]) { [actions] in actions.annotate(clip.id) } }
        case .pin: if let clip = single(), clip.kind != .file { withAccess(to: [clip]) { [actions] in actions.pinToScreen(clip.id) } }
        case .save: startDraft(renaming: false)
        case .rename: startDraft(renaming: true)
        case .edit: if let clip = single(), clip.isInLibrary { withAccess(to: [clip]) { [actions] in actions.openLibrary(clip.id, clip.categoryID) } }
        case .newItem: if case .category(let id) = scope { actions.openLibrary(nil, id) } else { actions.openLibrary(nil, defaultCategory) }
        case .newCategory: actions.editCategory(nil, false)
        case .delete: delete()
        case .undo: return undo()
        case .nextKind: choose(kind: kind.map { ClipKind.allCases.firstIndex(of: $0).flatMap { ClipKind.allCases.dropFirst($0 + 1).first } } ?? .text)
        case .stepCategory(let step):
            let index = scopes.firstIndex(of: scope) ?? 0
            choose(scopes[(index + step + scopes.count) % scopes.count])
        case .category(let number): if scopes.indices.contains(number - 1) { choose(scopes[number - 1]) }
        case .setPaused(let paused): actions.setPaused(paused)
        case .openEngines: actions.openSettings()
        case .resetLayout: resetLayout()
        case .saveAsNew: break
        default: return false
        }
        return true
    }

    private func performInMenu(_ command: ClipPanelCommand) -> Bool {
        let items = menuItems
        switch command {
        case .cancel, .menu: closeMenu()
        case .move(let step):
            guard let index = menu?.index, !items.isEmpty else { break }
            menu?.index = min(max(index.addingClamped(step), 0), items.count - 1)
        case .accept: if let index = menu?.index, items.indices.contains(index) { run(items[index]) }
        case .complete, .undo, .copy: return false
        case .extend, .next, .previous, .pasteRow: break
        // WHY: A shortcut read in the menu works while the menu is open.
        default: if let item = menuItems(matching: "").first(where: { $0.command == command }) { run(item) }
        }
        return true
    }

    private func performInDraft(_ command: ClipPanelCommand) -> Bool {
        switch command {
        case .accept, .save: commitDraft()
        case .cancel: closeDraft()
        case .next, .previous: stepDraftCategory(command == .next ? 1 : -1)
        case .copy, .complete, .undo, .delete: return false
        default: break
        }
        return true
    }

    private func performInBlanks(_ command: ClipPanelCommand) -> Bool {
        guard let blanks else { return false }
        switch command {
        case .accept, .acceptPlain: pasteFilled(blanks)
        case .cancel:
            self.blanks = nil
            focus += 1
        case .next, .move(1): self.blanks?.index = (blanks.index + 1) % blanks.names.count
        case .previous, .move(-1): self.blanks?.index = (blanks.index + blanks.names.count - 1) % blanks.names.count
        case .copy, .complete, .undo, .delete: return false
        default: break
        }
        return true
    }

    private func performInInstruction(_ command: ClipPanelCommand) -> Bool {
        switch command {
        case .accept:
            let wish = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
            if !wish.isEmpty { ask(.command(.custom(wish))) }
        case .cancel: leavePage()
        case .copy, .complete, .undo, .delete: return false
        default: break
        }
        return true
    }

    private func performInAnswer(_ command: ClipPanelCommand) -> Bool {
        guard let answer else { return false }
        let isDone = answer.state == .done
        switch command {
        case .cancel: leavePage()
        case .translate where answer.work == .translate: if !isDone, answer.state != .running { retry() }
        case .accept, .acceptPlain:
            if isDone { finish(answer.clip) { [actions] in actions.pasteText(answer.text) } } else if answer.state != .running { retry() }
        case .acceptReplacing: if isDone, canReplace(answer) { replace(answer) }
        case .saveAsNew: if isDone { startDraft(text: answer.text, category: answer.clip.categoryID) }
        case .copy:
            if isDone {
                actions.copyText(answer.text)
                show(Notice(text: UIStrings.Popover.copied, tone: .success))
            }
        default: break
        }
        return true
    }

    private func move(_ step: Int) {
        rangeStart = nil
        shift(step)
    }

    private func shift(_ step: Int) {
        followsNewest = false
        guard !clips.isEmpty else { return }
        let index = clips.firstIndex { $0.id == selected } ?? 0
        select(clips[min(max(index.addingClamped(step), 0), clips.count - 1)].id)
    }

    private func select(_ id: Clip.ID) {
        selected = id
        guard NSWorkspace.shared.isVoiceOverEnabled, let current else { return }
        // WHY: The keyboard stays in the search field, so VoiceOver does not see the selection move.
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: row(current).spoken, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    func click(_ id: Clip.ID, toggling: Bool, extending: Bool) {
        guard draft == nil, blanks == nil, menu == nil, let index = clips.firstIndex(where: { $0.id == id }) else { return }
        followsNewest = false
        if extending, let from = clips.firstIndex(where: { $0.id == selected }) {
            extend(index - from)
        } else {
            rangeStart = nil
            selected = id
            if toggling { togglePick(thenMove: 0) }
        }
    }

    // WHY: A double-click means this row. Items picked earlier only come along when the row is one of them.
    func activate(_ id: Clip.ID, _ command: ClipPanelCommand = .accept) {
        guard draft == nil, blanks == nil, menu == nil, clips.contains(where: { $0.id == id }) else { return }
        if picked[id] == nil { picked = [:] }
        click(id, toggling: false, extending: false)
        perform(command)
    }

    private func togglePick(thenMove step: Int) {
        rangeStart = nil
        guard let current else { return }
        if picked.removeValue(forKey: current.id) == nil { picked[current.id] = current }
        shift(step)
    }

    private func extend(_ step: Int) {
        if rangeStart == nil {
            rangeStart = selected
            beforeRange = picked
        }
        shift(step)
        guard let from = clips.firstIndex(where: { $0.id == rangeStart }), let to = clips.firstIndex(where: { $0.id == selected }) else { return }
        picked = beforeRange
        for clip in clips[min(from, to)...max(from, to)] { picked[clip.id] = clip }
    }

    func choose(_ scope: ClipQuery.Scope) {
        guard self.scope != scope else { return }
        self.scope = scope
        newQuery()
    }

    func choose(kind: ClipKind?) {
        guard self.kind != kind else { return }
        self.kind = kind
        newQuery()
    }

    private func stepBack() {
        if !text.isEmpty || kind != nil {
            kind = nil
            if text.isEmpty { newQuery() } else { text = "" }
        } else if !picked.isEmpty {
            picked = [:]
            rangeStart = nil
        } else {
            close()
        }
    }

    // WHY: A page covers the list, so the search field needs the keyboard again afterwards.
    func leavePage() {
        answerTask?.cancel()
        suggestionTask?.cancel()
        (page, answer, draft, blanks, instruction) = (.list, nil, nil, nil, "")
        instructed = nil
        focus += 1
    }

    // WHY: The only way to an item's contents. A refused or outdated unlock ends here, before anything is read, pasted or sent.
    private func withAccess(to clips: [Clip], _ work: @escaping @MainActor () async -> Void) {
        guard !clips.isEmpty else { return }
        let mine = session, needsUnlock = clips.contains(where: isPrivate)
        isUnlocking = needsUnlock
        job = Task { [weak self, actions] in
            if needsUnlock {
                let isOpen = await actions.unlock()
                guard let self, mine == session else { return }
                isUnlocking = false
                takeKeyboard()
                focus += 1
                guard isOpen else { return }
            }
            guard mine == self?.session else { return }
            await work()
        }
    }

    // WHY: Pasting text by hand tells the service no id, so the panel records the use itself.
    private func finish(_ clip: Clip, _ paste: () -> Void) {
        paste()
        job = Task { [store] in try? await store.markUsed([clip.id], at: .now) }
    }

    private func style(_ clips: [Clip], plain: Bool) -> ClipPasteStyle {
        if clips.count > 1, clips.allSatisfy({ [.text, .link, .color].contains($0.kind) }) { return .joined(separator: "\n") }
        return plain ? .plain : .original
    }

    private func paste(_ clips: [Clip], plain: Bool) {
        let style = style(clips, plain: plain)
        withAccess(to: clips) { [weak self, actions, store] in
            // WHY: Blanks are for the owner's own templates. Copied code is full of double braces that mean something else.
            if let clip = clips.first, clips.count == 1, clip.isInLibrary, clip.kind == .text {
                let text = clip.characterCount > Clip.previewLimit ? try? await store.text(of: clip.id) : clip.preview
                if let self, let text, case let names = blankNames(text), !names.isEmpty {
                    leavePage()
                    blanks = Blanks(clip: clip, text: text, names: names)
                    return
                }
            }
            actions.paste(clips.map(\.id), style)
        }
    }

    private func pasteFilled(_ blanks: Blanks) {
        let values = blanks.values.filter { !$0.value.isEmpty }
        // WHY: The form can stay open longer than the unlock lasts.
        withAccess(to: [blanks.clip]) { [weak self, actions] in
            self?.finish(blanks.clip) { actions.pasteText(ClipTemplate(blanks.text).filled(with: values)) }
        }
    }

    private func copy(_ clips: [Clip]) {
        let style = style(clips, plain: false)
        withAccess(to: clips) { [weak self, actions] in
            guard await actions.copy(clips.map(\.id), style) else { return }
            self?.show(Notice(text: UIStrings.Popover.copied, tone: .success))
        }
    }

    private func single(_ kind: ClipKind? = nil) -> Clip? {
        guard let clip = chosen.first, chosen.count == 1, kind == nil || clip.kind == kind else { return nil }
        return clip
    }

    private func copyImageText() {
        guard let clip = single(.image) else { return }
        withAccess(to: [clip]) { [weak self, actions, store] in
            var words: String?
            if clip.hasRecognizedText { words = try? await store.text(of: clip.id) }
            if words?.isEmpty != false { words = await actions.recognizeText(clip.id) }
            guard let words, !words.isEmpty else {
                self?.show(Notice(text: UIStrings.text("No text in this image", "这张图片里没有文字"), tone: .failure))
                return
            }
            // WHY: Reading takes seconds. These words may belong to a picture that an import has replaced.
            guard await store.clip(clip.id)?.contentID == clip.contentID else {
                self?.show(Notice(text: UIStrings.text("This image has changed. Try again.", "这张图片已经变了，请再试一次。"), tone: .failure))
                return
            }
            actions.copyText(words)
            self?.show(Notice(text: UIStrings.Popover.copied, tone: .success))
        }
    }

    // WHY: Runs on every move of the selection, so it must cost nothing when the same item is still there.
    private func read() {
        guard isOpen, let clip = current else {
            readingTask?.cancel()
            coverTask?.cancel()
            reading = nil
            return
        }
        let isPrivate = isPrivate(clip)
        if reading?.shows(clip, isPrivate: isPrivate) == true {
            if reading?.clip != clip { reading?.clip = clip }
            return
        }
        coverTask?.cancel()
        guard isPrivate else { return open(clip) }
        readingTask?.cancel()
        reading = Reading(clip: clip, isPrivate: true, state: .locked)
    }

    private func open(_ clip: Clip) {
        readingTask?.cancel()
        var next = Reading(clip: clip, isPrivate: isPrivate(clip))
        switch clip.kind {
        case .file: break
        case .image: next.state = .loading
        default:
            next.text = clip.preview
            if clip.characterCount > Clip.previewLimit { next.state = .loading }
        }
        // WHY: How far the last picture was zoomed in says nothing about this one, and the pane reports the new one only after it is laid out.
        scale?.wantsDetail = false
        reading = next
        guard next.state == .loading else { return }
        readingTask = Task { [weak self, store] in
            guard clip.kind == .image else {
                let text = try? await store.text(of: clip.id)
                self?.fill(clip) { now in
                    if let text { now.text = String(text.prefix(Self.readingLimit)) }
                    now.state = text == nil ? .failed : .ready
                }
                return
            }
            let small = await ClipPanelImages.thumbnail(of: clip, from: store)
            self?.fill(clip) { $0.image = small }
            // WHY: A screenshot can be 60 MB. With the arrow key held down, only the one it stops on is worth decoding.
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            let items = try? await store.payload(of: clip.id)
            guard !Task.isCancelled else { return }
            let large = await ClipPanelImages.picture(items ?? [])
            self?.fill(clip) { now in
                now.image = large ?? now.image
                now.state = now.image == nil ? .failed : .ready
            }
            self?.sharpen()
        }
    }

    func show(_ scale: ClipPictureScale?) {
        self.scale = scale
        sharpen()
    }

    // WHY: The pane needs 1,600 pixels at most. The rest of a large screenshot is decoded once someone zooms into it, and goes with the selection.
    private func sharpen() {
        guard scale?.wantsDetail == true, let reading, reading.state == .ready, !reading.hasDetail, let size = reading.clip.pixelSize else { return }
        let clip = reading.clip
        self.reading?.hasDetail = true
        readingTask = Task { [weak self, store] in
            let items = try? await store.payload(of: clip.id)
            guard !Task.isCancelled else { return }
            let sharp = await ClipPanelImages.picture(items ?? [], longest: ClipPanelImages.detail(of: size))
            // WHY: After a failure, the next step of the zoom tries again.
            self?.fill(clip) { now in (now.image, now.hasDetail) = (sharp ?? now.image, sharp != nil) }
        }
    }

    // WHY: The store may answer after the selection moved on. Only a task that still runs, for contents that are still there, may write.
    private func fill(_ clip: Clip, _ change: (inout Reading) -> Void) {
        guard !Task.isCancelled, var now = reading, now.clip.id == clip.id, now.clip.contentID == clip.contentID else { return }
        change(&now)
        reading = now
    }

    func readAgain() { if let reading, reading.state == .failed { open(reading.clip) } }

    private func toggleCover() {
        guard let clip = reading?.clip, reading?.isPrivate == true else { return }
        guard reading?.state == .locked else { return cover() }
        withAccess(to: [clip]) { [weak self] in
            // WHY: The item may have changed while the prompt was up. What is opened is the one on screen now.
            guard let self, let now = reading, now.clip.id == clip.id, now.state == .locked else { return }
            open(now.clip)
            // WHY: The unlock lasts 60 seconds. What it revealed must not stay on screen longer.
            coverTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                self?.cover()
            }
        }
    }

    private func cover() {
        readingTask?.cancel()
        coverTask?.cancel()
        if let clip = reading?.clip, reading?.isPrivate == true { reading = Reading(clip: clip, isPrivate: true, state: .locked) }
    }

    func copySelection(_ text: String) {
        actions.copyText(text)
        show(Notice(text: UIStrings.Popover.copied, tone: .success))
    }

    private func engineClip(_ given: Clip? = nil) -> Clip? {
        guard let clip = given ?? single() else { return nil }
        guard mayUseEngine(clip) else {
            show(Notice(text: UIStrings.text("Items in a private category are never sent", "私密分类里的内容不会发给引擎"), tone: .failure))
            return nil
        }
        guard hasWords(clip) else {
            show(Notice(text: UIStrings.text("No text to work with", "这一条没有文字"), tone: .failure))
            return nil
        }
        return clip
    }

    private func hasWords(_ clip: Clip) -> Bool { clip.kind == .text || clip.kind == .link || (clip.kind == .image && clip.hasRecognizedText) }

    private func startInstruction() {
        guard let clip = engineClip() else { return }
        guard actions.assistant() != nil else { actions.openSettings(); return }
        (page, instructed) = (.instruct, clip)
        focus += 1
    }

    private func ask(_ work: Answer.Work, on given: Clip? = nil) {
        guard let clip = engineClip(given) else { return }
        let assistant = actions.assistant()
        if work != .translate, assistant == nil { actions.openSettings(); return }
        answerTask?.cancel()
        answer = Answer(clip: clip, work: work, engine: work == .translate ? nil : assistant?.engine.kind)
        page = .answer
        answerTask = Task { [weak self, actions, store] in
            do {
                guard let source = try await store.text(of: clip.id), !source.isEmpty else { throw EngineError.incomplete }
                try Task.checkCancellation()
                let original = clip.isInLibrary && clip.kind == .text ? try await store.payload(of: clip.id) : []
                try Task.checkCancellation()
                self?.answer?.source = source
                self?.answer?.original = original
                switch work {
                case .translate:
                    for try await event in actions.translate(source) {
                        try Task.checkCancellation()
                        switch event {
                        case .started(let engine): self?.answer?.engine = engine
                        case .piece(let piece): self?.answer?.text += piece
                        case .fellBack(_, let engine, _):
                            self?.answer?.engine = engine
                            self?.answer?.text = ""
                        case .wordAlignment, .translated: break
                        }
                    }
                case .command(let command):
                    guard let assistant else { throw EngineError.incomplete }
                    for try await piece in assistant.run(command, on: source) {
                        try Task.checkCancellation()
                        self?.answer?.text += piece
                    }
                }
                try Task.checkCancellation()
                guard self?.answer?.text.isEmpty == false else { throw EngineError.incomplete }
                self?.answer?.state = .done
            } catch {
                guard !Task.isCancelled else { return }
                self?.answer?.state = .failed(work == .translate ? PopoverProblem(error).message : PopoverProblem.answer(error))
            }
        }
    }

    // WHY: The item on the page is sent again, never the selection behind it. It may have become private or gone since.
    func retry() {
        guard let failed = answer else { return }
        let mine = session
        job = Task { [weak self, store] in
            let clip = await store.clip(failed.clip.id)
            guard let self, mine == session, page == .answer, let answer, answer.clip.id == failed.clip.id, answer.state != .running else { return }
            guard let clip else { return show(Notice(text: UIStrings.text("This item no longer exists", "这一条已经不在了"), tone: .failure)) }
            ask(failed.work, on: clip)
        }
    }

    // WHY: History shows what was copied and is never rewritten. Only a library text belongs to the owner.
    func canReplace(_ answer: Answer) -> Bool { answer.clip.isInLibrary && answer.clip.kind == .text }

    private func replace(_ answer: Answer) {
        guard let category = answer.clip.categoryID else { return }
        var original = ClipArchive.Item(title: answer.clip.title, text: answer.source)
        (original.items, original.editedAt) = (answer.original, answer.clip.editedAt)
        leavePage()
        change(UIStrings.text("Replaced", "已替换"), undo: .text(nil, original)) { [store] in
            try await store.write(answer.text, title: answer.clip.title, category: category, replacing: answer.clip.id).id
        }
    }

    private func startDraft(renaming: Bool) {
        let clips = renaming ? single().map { [$0] } ?? [] : chosen
        withAccess(to: clips) { [weak self] in
            guard let self, let clip = clips.first else { return }
            if page != .list { leavePage() }
            selected = current?.id ?? clip.id
            let title = clips.count == 1 ? ClipPanelText.suggestedTitle(clip) : ""
            draft = Draft(renaming ? .rename(clip) : .save(clips), title: title)
            chooseDraftCategory(renaming ? clip.categoryID : clip.categoryID ?? defaultCategory)
            if !renaming, clips.count == 1, clip.title == nil { suggest(for: clip) }
        }
    }

    private func startDraft(text: String, category: ClipCategory.ID?) {
        draft = Draft(.text(text), title: ClipPanelText.suggestedTitle(text))
        chooseDraftCategory(category ?? defaultCategory)
    }

    private var defaultCategory: ClipCategory.ID? {
        if case .category(let id) = scope { return id }
        return lastCategory.flatMap { folders[$0]?.id } ?? categories.first?.id
    }

    private func suggest(for clip: Clip) {
        guard preferences().suggestsWithAI, mayUseEngine(clip), hasWords(clip), !draftIsPrivate, let assistant = actions.suggester() else { return }
        suggestionTask?.cancel()
        // WHY: The name of a private category already says something about its owner.
        let open = categories.filter { !$0.isPrivate }
        suggestionTask = Task { [weak self, store] in
            guard let text = try? await store.text(of: clip.id), !Task.isCancelled,
                  let suggestion = try? await assistant.suggestion(for: text, categories: open), !suggestion.title.isEmpty,
                  let self, !Task.isCancelled, draft != nil else { return }
            draft?.suggestion = suggestion
        }
    }

    // WHY: The field is the owner's. A suggestion only enters it when asked to.
    @discardableResult
    func acceptSuggestion() -> Bool {
        guard let suggestion = draft?.suggestion else { return false }
        draft?.title = suggestion.title
        if let category = suggestion.category, folders[category] != nil { chooseDraftCategory(category) }
        draft?.suggestion = nil
        return true
    }

    var draftIsPrivate: Bool { draft?.category.flatMap { folders[$0] }?.isPrivate == true }

    func chooseDraftCategory(_ id: ClipCategory.ID?) {
        draft?.category = id
        if draftIsPrivate {
            // WHY: The text belongs to a private category from here on. It is not sent, and an answer on its way must not become a title anyone can read.
            suggestionTask?.cancel()
            draft?.suggestion = nil
        }
        guard let draft, case let owned = draft.purpose.clip?.title, owned == nil, draft.title.isEmpty || draft.title == draft.prefill else { return }
        // WHY: Titles are never masked. One taken from the text would print a passport number in the list.
        let title = draftIsPrivate ? "" : draft.prefill
        self.draft?.title = title
    }

    private func stepDraftCategory(_ step: Int) {
        guard draft?.hasCategories == true, !categories.isEmpty else { return }
        let index = categories.firstIndex { $0.id == draft?.category } ?? 0
        chooseDraftCategory(categories[(index + step + categories.count) % categories.count].id)
    }

    func closeDraft() {
        suggestionTask?.cancel()
        draft = nil
        focus += 1
    }

    func commitDraft() {
        guard let draft else { return }
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines), name = title.isEmpty ? nil : title
        if case .rename(let clip) = draft.purpose {
            closeDraft()
            change(UIStrings.text("Renamed", "已重命名")) { [store] in
                try await store.rename(clip.id, to: name)
                return clip.id
            }
            return
        }
        guard let category = draft.category.flatMap({ folders[$0] }) else { return }
        lastCategory = category.id
        let saved = UIStrings.text("Saved to \(category.name)", "已存入「\(category.name)」")
        switch draft.purpose {
        case .save(let clips):
            closeDraft()
            picked = [:]
            change(saved) { [store] in
                try await store.setCategory(category.id, clips.map(\.id))
                if let clip = clips.first, clips.count == 1 { try await store.rename(clip.id, to: name) }
                return clips.first?.id
            }
        case .text(let text):
            leavePage()
            change(saved) { [store] in try await store.write(text, title: name, category: category.id, replacing: nil).id }
        case .rename: break
        }
    }

    private func delete() {
        let gone = Set(chosen.map(\.id))
        guard !gone.isEmpty else { return }
        let index = clips.firstIndex { $0.id == selected } ?? 0
        let next = clips[index...].first { !gone.contains($0.id) } ?? clips[..<index].last { !gone.contains($0.id) }
        // WHY: An answer already under way still holds these rows and would bring them back for a moment.
        generation += 1
        followsNewest = false
        withAnimation(ClipPanelStyle.removal) { clips.removeAll { gone.contains($0.id) } }
        selected = next?.id
        picked = [:]
        rangeStart = nil
        let text = gone.count == 1 ? UIStrings.text("Deleted", "已删除") : UIStrings.text("Deleted \(gone.count) items", "已删除 \(gone.count) 条")
        change(text, undo: .removal) { [store] in
            try await store.remove(Array(gone))
            return nil
        }
    }

    private func undo() -> Bool {
        // WHY: Once the message is gone and a search is typed, Command-Z means the typing.
        guard let undoable, text.isEmpty || notice?.undo == true else { return false }
        self.undoable = nil
        change(UIStrings.text("Restored", "已恢复")) { [store] in
            switch undoable {
            case .removal: try await store.undoRemoval().first
            case .text(let id, let original): if let id { try await store.restore(original, to: id).id } else { nil }
            }
        }
        return true
    }

    private func change(_ done: String, undo: Undo? = nil, _ work: @escaping @Sendable () async throws -> Clip.ID?) {
        let mine = session, earlier = writing
        let task = Task { [weak self] in
            await earlier?.value
            do {
                let id = try await work()
                guard let self else { return }
                refresh()
                // WHY: The store announces the same change, and the query that follows replaces this one before it has answered.
                while let query = queryTask {
                    await query.value
                    if query == queryTask { break }
                }
                guard mine == session else { return }
                if let id, clips.contains(where: { $0.id == id }) {
                    followsNewest = false
                    selected = id
                }
                // WHY: A rewritten item may come back under a new id, and undoing must replace that one.
                undoable = if case .text(_, let original) = undo { .text(id, original) } else { undo }
                show(Notice(text: done, tone: undo == nil ? .success : .plain, undo: undo != nil))
            } catch {
                guard let self, mine == session else { return }
                refresh()
                show(Notice(text: UIStrings.text("Couldn’t save that change", "没能保存这次修改"), tone: .failure))
            }
        }
        (job, writing) = (task, task)
    }

    // WHY: For quitting. Closing the panel does not end a change the owner already confirmed.
    func finish() async { await writing?.value }

    private func show(_ notice: Notice) {
        self.notice = notice
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            self?.notice = nil
        }
    }

    func closeMenu() {
        menu = nil
        focus += 1
    }

    func run(_ item: ClipPanelMenuItem) {
        closeMenu()
        if item.isEnabled { perform(item.command) }
    }

    var menuItems: [ClipPanelMenuItem] { menuItems(matching: menu?.text ?? "") }

    #if DEBUG
    func stage(_ reading: Reading) { self.reading = reading }
    func stage(_ answer: Answer) { (self.answer, page) = (answer, .answer) }

    // WHY: A job can start a query, and a query can release a waiting command that starts another job.
    func settle() async {
        for _ in 0..<3 {
            await queryTask?.value
            await job?.value
        }
        await readingTask?.value
        await answerTask?.value
    }
    #endif

    private func menuItems(matching text: String) -> [ClipPanelMenuItem] {
        let clips = chosen, words = text.split(separator: " ").map(String.init)
        return ClipPanelMenuItem.items(for: ClipPanelMenuItem.Context(
            clips: clips, returnCopies: !preferences().pastesOnReturn, usesEngine: clips.count == 1 && clips.allSatisfy { mayUseEngine($0) && hasWords($0) },
            isCovered: reading.flatMap { $0.isPrivate ? $0.state == .locked : nil }, isResized: ClipLayout.shared.isChanged(ClipLayout.Part.panel),
            assistant: menu?.assistant, canUndo: undoable != nil, isPaused: status.recording == .paused
        )).filter { item in words.allSatisfy { item.title.localizedStandardContains($0) } }
    }
}

private extension Int {
    // WHY: Page and edge keys use very large steps.
    func addingClamped(_ step: Int) -> Int {
        let (sum, overflows) = addingReportingOverflow(step)
        return overflows ? (step > 0 ? .max : .min) : sum
    }
}
