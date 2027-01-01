import AppKit
import GlossaCore
import Observation

// WHY: Every change to the store runs through one queue, in the order the owner made them. Text waiting to be saved is written before anything that could move or delete it.
@MainActor
@Observable
final class ClipLibraryModel {
    enum Focus: Equatable { case search, list, title, text, categoryName, wish }

    static let savingDelay: Duration = .milliseconds(600)
    static let grace: Duration = .seconds(60)

    let store: any ClipStoring
    let actions: ClipPanelActions
    let undo = UndoManager()
    let reviser: ClipLibraryReviser
    let copied = CopyFeedback()
    // WHY: Off, one click shows private items and nothing asks again until the window closes or the Mac locks.
    var protectsPrivateItems: () -> Bool = { true }

    private(set) var isLoaded = false
    private(set) var categories: [ClipCategory] = []
    private(set) var items: [Clip] = []
    private(set) var counts: [ClipCategory.ID: Int] = [:]
    // WHY: Nil shows every category.
    private(set) var scope: ClipCategory.ID?
    private(set) var draft: ClipLibraryDraft?
    // WHY: A copy, so an unfinished name stays on screen while the stored one is still valid.
    private(set) var editedCategory: ClipCategory?
    private(set) var isUnlocked = false
    private(set) var removedTitle: String?
    private(set) var hasProblem = false
    var isDeletingCategory = false
    private(set) var focus: Focus?
    private(set) var focusRequest = 0
    var search = "" { didSet { if search != oldValue { reload() } } }
    var order = ClipQuery.Order.manual { didSet { if order != oldValue { reload() } } }

    // WHY: Left while unsaved. They stay here until the store has them.
    private(set) var waiting: [ClipLibraryDraft] = []
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var covering: Task<Void, Never>?
    @ObservationIgnored private var notice: Task<Void, Never>?
    @ObservationIgnored private var listening: Task<Void, Never>?
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var answered = 0

    init(store: any ClipStoring, actions: ClipPanelActions) {
        self.store = store
        self.actions = actions
        reviser = ClipLibraryReviser(store: store, assistant: actions.assistant)
    }

    var total: Int { counts.values.reduce(0, +) }
    var hasUnsavedText: Bool { draft?.isDirty == true || !waiting.isEmpty }
    var isArrangeable: Bool { order == .manual && search.isEmpty }
    func category(_ id: ClipCategory.ID?) -> ClipCategory? { categories.first { $0.id == id } }

    @discardableResult private func enqueue(_ job: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let before = work
        let task = Task { await before?.value; await job() }
        work = task
        return task
    }

    // WHY: Waits until everything asked for so far is stored. False means some text could not be saved and is still held here.
    @discardableResult func finish() async -> Bool {
        saving?.cancel()
        enqueue { [self] in await save() }
        while let current = work {
            await current.value
            if work == current { work = nil }
        }
        return !hasUnsavedText
    }

    private func save() async {
        for draft in waiting + [draft].compactMap(\.self) { await draft.save(to: store) }
        waiting.removeAll { !$0.isDirty }
        hasProblem = waiting.contains(where: \.hasFailed) || draft?.hasFailed == true
        await refresh()
    }

    private func change(_ edit: () async throws -> Void) async {
        do { try await edit(); hasProblem = false } catch { hasProblem = true }
        await refresh()
    }

    func saveNow() { enqueue { [self] in await save() } }

    func start() {
        listening?.cancel()
        listening = Task { [weak self, store] in
            for await _ in store.changes { await self?.refresh() }
        }
    }

    func stop() {
        listening?.cancel()
        notice?.cancel()
        removedTitle = nil
        reviser.close()
        cover()
    }

    private func reload() { Task { await refresh() } }

    func refresh() async {
        asked += 1
        let turn = asked, text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let categories = await store.categories()
        let all = await store.clips(matching: ClipQuery(scope: .library, order: order, limit: .max))
        let wanted = scope.flatMap { id in categories.contains { $0.id == id } ? id : nil }
        var found = all.filter { wanted == nil || $0.categoryID == wanted }
        if !text.isEmpty {
            found = await store.clips(matching: ClipQuery(text: text, scope: wanted.map { .category($0) } ?? .library, order: order, limit: .max))
        }
        // WHY: An older answer must not replace a newer one.
        guard turn > answered else { return }
        answered = turn
        self.categories = categories
        counts = all.reduce(into: [:]) { if let id = $1.categoryID { $0[id, default: 0] += 1 } }
        if scope == nil || scope == wanted { items = found } else { scope = nil; items = all }
        isLoaded = true
        await follow()
    }

    // WHY: Keeps the open item in step with changes from the panel or an import.
    private func follow() async {
        guard let draft, let shown = draft.clip else { return }
        let clip = await store.clip(shown.id)
        guard draft === self.draft, draft.clip?.id == shown.id, clip != draft.clip, !draft.isDirty else { return }
        guard let clip, clip.isInLibrary else { return self.draft = nil }
        // WHY: An import can put a picture where a text was. The open editor would show it as empty text and save that over it.
        guard draft.isText != (clip.kind == .image || clip.kind == .file) else {
            let next = ClipLibraryDraft(clip)
            self.draft = next
            return await load(next)
        }
        await load(draft)
    }

    private func load(_ draft: ClipLibraryDraft) async {
        guard let id = draft.clip?.id, !isCovered(draft) else { return }
        do {
            let text = draft.isText ? try await store.text(of: id) ?? "" : ""
            guard let clip = await store.clip(id), !isCovered(draft) else { return }
            draft.show(clip, text: text)
        } catch {
            if draft.loading == .waiting { draft.loading = .failed }
        }
    }

    func reopen() { if let draft { draft.loading = .waiting; enqueue { [self] in await load(draft) } } }

    func open(item: Clip.ID?, category: ClipCategory.ID?) {
        enqueue { [self] in
            await refresh()
            if let item, let clip = await store.clip(item), clip.isInLibrary {
                if scope != nil { scope = clip.categoryID }
                search = ""
                select(clip)
                await refresh()
                // WHY: Edit was chosen for this very item. The panel has usually asked already, and then this passes without a second prompt.
                if let draft, isCovered(draft) { reveal() }
            } else if let category {
                newItem(in: category)
            } else if draft == nil, editedCategory == nil, let first = items.first {
                select(first)
            }
        }
    }

    // WHY: Nil starts a new category.
    func open(page category: ClipCategory.ID?, deleting: Bool) {
        enqueue { [self] in
            await refresh()
            guard let category else { return addCategory() }
            guard let found = self.category(category) else { return }
            edit(found)
            isDeletingCategory = deleting && categories.count > 1
        }
    }

    // WHY: Nothing to change, or text that must not leave the Mac.
    func mayRevise(_ draft: ClipLibraryDraft) -> Bool {
        draft.isText && draft.loading == .done && !isPrivate(draft.category) && draft.text.contains { !$0.isWhitespace }
    }

    func revise() {
        guard let draft, mayRevise(draft) else { return }
        if reviser.open(draft) { ask(for: .wish) } else { actions.openSettings() }
    }

    func choose(_ category: ClipCategory.ID?) {
        editedCategory = nil
        guard category != scope || draft == nil else { return }
        scope = category
        leave()
        enqueue { [self] in
            await refresh()
            if scope == category, draft == nil, editedCategory == nil, let first = items.first { select(first) }
        }
    }

    func select(_ clip: Clip) {
        editedCategory = nil
        guard clip.id != draft?.clip?.id else { return }
        leave()
        // WHY: Its text may still be on the way to the store. That draft is newer than anything the store could answer.
        let next = waiting.first { $0.clip?.id == clip.id } ?? ClipLibraryDraft(clip)
        draft = next
        enqueue { [self] in await load(next) }
    }

    func step(_ offset: Int) {
        guard !items.isEmpty else { return }
        let index = items.firstIndex { $0.id == draft?.clip?.id }.map { $0 + offset } ?? 0
        if items.indices.contains(index) { select(items[index]) }
    }

    private func leave() {
        saving?.cancel()
        reviser.close()
        copied.clear()
        guard let old = draft else { return }
        draft = nil
        old.isOwn = false
        guard old.isDirty else { return }
        if !waiting.contains(where: { $0 === old }) { waiting.append(old) }
        enqueue { [self] in await save() }
    }

    func ask(for focus: Focus) {
        self.focus = focus
        focusRequest += 1
    }

    func newItem(in category: ClipCategory.ID? = nil) {
        guard let target = category ?? scope ?? categories.first?.id else { return addCategory() }
        if scope != nil { scope = target }
        editedCategory = nil
        leave()
        search = ""
        draft = ClipLibraryDraft(in: target)
        reload()
        ask(for: .title)
        if isPrivate(target) { startGrace() }
    }

    func type(title: String, in draft: ClipLibraryDraft) {
        guard draft.title != title else { return }
        draft.title = title
        edited(draft)
    }

    func type(_ text: String, composing: Bool, in draft: ClipLibraryDraft) {
        draft.type(text)
        // WHY: Half-typed pinyin is not worth storing. Leaving the item stores it all the same.
        if !composing || draft !== self.draft { edited(draft) }
    }

    private func edited(_ draft: ClipLibraryDraft) {
        guard draft.isDirty else { return }
        if isPrivate(draft.category) { startGrace() }
        saving?.cancel()
        guard draft === self.draft else {
            if !waiting.contains(where: { $0 === draft }) { waiting.append(draft) }
            return saveNow()
        }
        saving = Task { [weak self] in
            do { try await Task.sleep(for: Self.savingDelay) } catch { return }
            self?.saveNow()
        }
    }

    func move(_ id: Clip.ID, to category: ClipCategory.ID) {
        Task {
            guard let clip = await store.clip(id), clip.categoryID != category, await mayChange(clip.categoryID) else { return }
            let open = draft?.clip?.id == id ? draft : nil
            enqueue { [self] in
                await open?.save(to: store)
                let id = open?.clip?.id ?? id
                open?.isOwn = true
                open?.category = category
                if open != nil, scope != nil { scope = category }
                if isPrivate(category) { startGrace() }
                await change { try await store.setCategory(category, [id]) }
            }
        }
    }

    func move(_ draft: ClipLibraryDraft, to category: ClipCategory.ID) {
        if let id = draft.clip?.id { return move(id, to: category) }
        draft.category = category
        if scope != nil { scope = category; reload() }
        if isPrivate(category) { startGrace() }
    }

    func move(_ id: Clip.ID, before other: Clip.ID?) {
        guard id != other else { return }
        enqueue { [self] in await change { try await store.move(id, before: other) } }
    }

    func delete(_ id: Clip.ID) {
        if draft?.clip?.id == id { return deleteOpenItem() }
        enqueue { [self] in await remove(id, title: items.first { $0.id == id }.map(name(of:)) ?? "") }
    }

    func deleteOpenItem() {
        guard let old = draft else { return }
        saving?.cancel()
        let index = items.firstIndex { $0.id == old.clip?.id }
        let next = index.flatMap { index in [index + 1, index - 1].first(where: items.indices.contains).map { items[$0] } } ?? (index == nil ? items.first : nil)
        draft = nil
        if let next { select(next) }
        enqueue { [self] in
            // WHY: Undo must bring back the last words typed, not the last words saved.
            await old.save(to: store)
            guard !old.hasFailed else { waiting.append(old); hasProblem = true; return }
            guard let clip = old.clip else { return }
            await remove(clip.id, title: name(of: clip))
        }
    }

    // WHY: After the last words typed are stored, or the copy would be the text from before them.
    func copyOpenItem() {
        guard let draft, !isCovered(draft) else { return }
        enqueue { [self] in
            await save()
            guard !draft.hasFailed, !isCovered(draft), let id = draft.clip?.id else { return }
            let isDone = await actions.copy([id], .original)
            if draft === self.draft { copied.record(isDone) }
        }
    }

    func name(of clip: Clip) -> String { isPrivate(clip.categoryID) ? ClipLibraryText.hiddenName(clip) : ClipLibraryText.name(clip) }

    private func remove(_ id: Clip.ID, title: String) async {
        do { try await store.remove([id]) } catch { return hasProblem = true }
        // WHY: The store can bring back the last removal only.
        undo.removeAllActions()
        undo.registerUndo(withTarget: self) { model in MainActor.assumeIsolated { model.restore() } }
        removedTitle = title
        notice?.cancel()
        notice = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            self?.removedTitle = nil
        }
        await refresh()
    }

    private func restore() {
        removedTitle = nil
        enqueue { [self] in
            guard let ids = try? await store.undoRemoval(), let id = ids.first, let clip = await store.clip(id), clip.isInLibrary else { return await refresh() }
            if scope != nil { scope = clip.categoryID }
            select(clip)
            await refresh()
        }
    }

    var categoryIssue: String? {
        guard let edited = editedCategory else { return nil }
        if edited.name.isEmpty { return UIStrings.text("Enter a name.", "请输入名称。") }
        // WHY: Export files find a category by its name, so two of the same name would come back as one.
        if categories.contains(where: { $0.id != edited.id && $0.name.localizedCaseInsensitiveCompare(edited.name) == .orderedSame }) {
            return UIStrings.text("Another category has this name.", "已有同名分类。")
        }
        return nil
    }

    func edit(_ category: ClipCategory) {
        leave()
        scope = category.id
        editedCategory = category
        isDeletingCategory = false
        reload()
    }

    func closeCategory() {
        let id = editedCategory?.id
        editedCategory = nil
        choose(id)
    }

    func addCategory() {
        let base = UIStrings.text("New category", "新分类")
        let taken = Set(categories.map(\.name))
        let name = ([base] + (2...99).map { "\(base) \($0)" }).first { !taken.contains($0) } ?? base
        let category = ClipCategory(name: name)
        leave()
        editedCategory = category
        isDeletingCategory = false
        ask(for: .categoryName)
        enqueue { [self] in
            await rearrange { $0.append(category) }
            if editedCategory?.id == category.id { scope = category.id; await refresh() }
        }
    }

    func update(_ edited: ClipCategory) {
        guard category(edited.id)?.isPrivate == true, !edited.isPrivate else { return apply(edited) }
        Task { if await mayChange(edited.id), editedCategory?.id == edited.id { apply(edited) } }
    }

    private func apply(_ edited: ClipCategory) {
        editedCategory = edited
        guard categoryIssue == nil else { return }
        enqueue { [self] in
            await rearrange { list in if let index = list.firstIndex(where: { $0.id == edited.id }) { list[index] = edited } }
        }
    }

    func moveCategory(_ id: ClipCategory.ID, before other: ClipCategory.ID?) {
        guard id != other else { return }
        enqueue { [self] in
            await rearrange { list in
                guard let from = list.firstIndex(where: { $0.id == id }) else { return }
                let moved = list.remove(at: from)
                list.insert(moved, at: list.firstIndex { $0.id == other } ?? list.count)
            }
        }
    }

    func deleteCategory(_ id: ClipCategory.ID, movingItemsTo target: ClipCategory.ID) {
        guard categories.count > 1, id != target else { return }
        Task {
            if !isPrivate(target) { guard await mayChange(id) else { return } }
            enqueue { [self] in
                await save()
                await rearrange(orphansTo: target) { $0.removeAll { $0.id == id } }
                guard !hasProblem else { return }
                editedCategory = nil
                choose(target)
            }
        }
    }

    // WHY: The store deletes every category missing from the list it is given, so the list is read again right before each change. An import may have added some.
    private func rearrange(orphansTo target: ClipCategory.ID? = nil, _ edit: (inout [ClipCategory]) -> Void) async {
        await change {
            var list = await store.categories()
            edit(&list)
            try await store.setCategories(list, movingOrphansTo: target ?? list.first?.id)
        }
    }

    // WHY: A category that is not loaded yet counts as private. Showing a document for one frame is already a leak.
    func isPrivate(_ id: ClipCategory.ID?) -> Bool { category(id)?.isPrivate != false }

    func isCovered(_ draft: ClipLibraryDraft) -> Bool {
        guard isPrivate(draft.category), !(draft.isNew && !draft.isDirty) else { return false }
        return !isUnlocked && !draft.isOwn
    }

    // WHY: Moving a document to an open category or removing the protection reveals it just as reading does.
    private func mayChange(_ category: ClipCategory.ID?) async -> Bool {
        guard isPrivate(category), protectsPrivateItems(), !isUnlocked else { return true }
        guard await actions.unlock() else { return false }
        isUnlocked = true
        startGrace()
        return true
    }

    func reveal() {
        Task {
            guard let draft, await mayChange(draft.category) else { return }
            isUnlocked = true
            enqueue { [self] in await load(draft) }
        }
    }

    private func startGrace() {
        covering?.cancel()
        guard protectsPrivateItems() else { return }
        covering = Task { [weak self] in
            do { try await Task.sleep(for: Self.grace) } catch { return }
            self?.cover()
        }
    }

    func cover() {
        covering?.cancel()
        isUnlocked = false
        draft?.isOwn = false
        guard let draft, isCovered(draft) else { return }
        enqueue { [self] in
            await save()
            if isCovered(draft) { draft.cover() }
        }
    }
}
