import Foundation
import GlossaClipboard
import GlossaCore
import Observation

@MainActor
@Observable
final class ClipImportModel {
    struct Library: Sendable {
        var preview: @Sendable (ClipArchive, ClipDuplicatePolicy) async -> ClipImportPreview
        var merge: @Sendable (ClipArchive, ClipDuplicatePolicy, ClipImportPreview) async throws -> ClipImportPlan
    }

    enum Stage: Equatable {
        case reading, password(isWrong: Bool), preview, importing
        case done(ClipImportPlan)
        case failed(String)
    }

    enum Destination: Hashable {
        case history
        case category(String)
    }

    private(set) var stage = Stage.reading
    private(set) var fileName = ""
    private(set) var source = ClipImportSource.glossa
    private(set) var archive = ClipArchive()
    // WHY: Nil while it is being worked out, so nobody confirms numbers that belong to another choice.
    var plan: ClipImportPlan? { isCurrent ? preview?.plan : nil }
    private var preview: ClipImportPreview?
    private var isCurrent = false
    private(set) var known: [ClipCategory] = []
    // WHY: The library stays usable while this window is open. New numbers need another look before anything is stored.
    private(set) var hasChanged = false
    var password = ""
    var policy = ClipDuplicatePolicy.skip { didSet { if policy != oldValue { refresh() } } }
    var destination = Destination.history { didSet { if destination != oldValue { refresh() } } }

    @ObservationIgnored private let library: Library
    @ObservationIgnored private var sealed: Data?
    @ObservationIgnored private var planning: Task<Void, Never>?

    init(library: Library) { self.library = library }

    func open(_ url: URL) async {
        (stage, fileName, sealed) = (.reading, url.lastPathComponent, nil)
        do {
            if let notes = try await ClipTransferFile.notes(at: url) { return await show(notes.archive, from: notes.source, named: fileName) }
            let data = try await ClipTransferFile.load(url)
            await read(data, password: nil)
        } catch {
            stage = .failed(ClipTransferText.importProblem(error))
        }
    }

    func unlock() async {
        guard let sealed, case .password = stage, !password.isEmpty else { return }
        stage = .reading
        await read(sealed, password: password)
    }

    private func read(_ data: Data, password: String?) async {
        do {
            let found = try await ClipTransferFile.read(data, password: password)
            (sealed, self.password) = (nil, "")
            await show(found.archive, from: found.source, named: fileName)
        } catch ClipTransferError.needsPassword {
            sealed = data
            stage = .password(isWrong: false)
        } catch ClipTransferError.wrongPassword {
            sealed = data
            stage = .password(isWrong: true)
        } catch {
            stage = .failed(ClipTransferText.importProblem(error))
        }
    }

    func show(_ archive: ClipArchive, from source: ClipImportSource, named name: String) async {
        (self.archive, self.source, fileName, hasChanged) = (archive, source, name, false)
        // WHY: Our own backup knows which items were history. Another app's snippets would vanish there after a few weeks.
        destination = source == .glossa || uncategorized == 0 ? .history : .category(suggestedName)
        let first = await library.preview(prepared, policy)
        (preview, known, isCurrent, stage) = (first, first.categories, true, .preview)
    }

    func confirm() async {
        guard stage == .preview, isCurrent, let preview else { return }
        stage = .importing
        do {
            stage = .done(try await library.merge(prepared, policy, preview))
            archive = ClipArchive()
        } catch ClipStoreError.changedSincePreview {
            (hasChanged, stage) = (true, .preview)
            refresh()
        } catch {
            stage = .failed(UIStrings.text("Nothing was imported, because the items could not be stored. Check the free space on this Mac, then try again.",
                                           "内容没能存下来，所以一条都没有导入。请检查这台 Mac 的剩余空间，再试一次。"))
        }
    }

    func cancel() { planning?.cancel() }

    // WHY: Waits for the numbers that match the current choices. Tests and previews need the settled state.
    func settle() async {
        while let task = planning {
            await task.value
            if task == planning { return }
        }
    }

    private func refresh() {
        guard stage == .preview else { return }
        isCurrent = false
        planning?.cancel()
        planning = Task { [library, prepared, policy] in
            let result = await library.preview(prepared, policy)
            guard !Task.isCancelled else { return }
            guard result.categories == known else {
                hasChanged = true
                follow(result.categories)
                return refresh()
            }
            (preview, isCurrent) = (result, true)
        }
    }

    // WHY: The file and the chosen destination know a category only by its name. What was on its way into one stays on its way there when it gets another name,
    // and what was covered stays covered when its private category is deleted.
    private func follow(_ now: [ClipCategory]) {
        let old = known, shown = preview?.destinations ?? []
        var closed: [ClipCategory] = []
        func name(of category: ClipCategory) -> String {
            if let new = now.first(where: { $0.id == category.id }) { return new.name }
            if category.isPrivate, !closed.contains(where: { $0.id == category.id }) { closed.append(category) }
            return category.name
        }
        func match(_ name: String, isPrivate: Bool = false) -> ClipCategory? {
            let same = old.filter { Self.isSame($0.name, name) }
            return same.first(where: \.isPrivate) ?? (isPrivate ? nil : same.first)
        }
        known = now
        for (index, category) in zip(archive.items.indices, shown) where archive.items[index].category != nil {
            if let category, old.contains(where: { $0.id == category.id }) { archive.items[index].category = name(of: category) }
        }
        for index in archive.categories.indices {
            let category = archive.categories[index]
            if let own = match(category.name, isPrivate: category.isPrivate), let new = now.first(where: { $0.id == own.id }) { archive.categories[index].name = new.name }
        }
        // WHY: Where the store sent the loose items, not what the menu said. An open category of the chosen name can have a private one next to it.
        let loose = zip(archive.items, shown).first { $0.0.category == nil }?.1
        if case .category = destination, let loose, old.contains(where: { $0.id == loose.id }) { destination = .category(name(of: loose)) }
        archive.categories += closed
    }

    // WHY: Alfred names the file after the collection.
    private var suggestedName: String {
        let name = (fileName as NSString).deletingPathExtension.trimmingCharacters(in: .whitespaces)
        return source == .alfred && !name.isEmpty ? name : Self.importedName
    }

    static var importedName: String { UIStrings.text("Imported", "导入") }

    var uncategorized: Int { archive.items.count { $0.category == nil } }

    // WHY: What the store compares and writes is exactly what the preview showed.
    private var prepared: ClipArchive {
        guard case .category(let name) = destination else { return archive }
        var result = archive
        for index in result.items.indices where result.items[index].category == nil { result.items[index].category = name }
        return result
    }

    var destinations: [Destination] {
        var names: [String] = []
        for name in known.map(\.name) + archive.categories.map(\.name) + archive.items.compactMap(\.category) + [suggestedName, Self.importedName]
        where !names.contains(where: { Self.isSame($0, name) }) { names.append(name) }
        return [.history] + names.map(Destination.category)
    }

    struct Sample: Identifiable {
        let id: Int
        let title: String?
        let text: String
        let kind: ClipKind
        let category: ClipCategory?
    }

    var samples: [Sample] {
        guard let preview else { return [] }
        return zip(archive.items, preview.destinations).prefix(3).enumerated().map { index, pair in
            let (item, category) = pair
            // WHY: Private items are covered in every list, and this is one.
            let text = category?.isPrivate == true ? ClipPanelText.masked(item.text, kind: item.kind) : item.text
            return Sample(id: index, title: item.title, text: String(text.prefix(200)), kind: item.kind, category: category)
        }
    }

    func category(_ name: String) -> ClipCategory {
        preview?.destinations.lazy.compactMap(\.self).first { $0.name == name } ?? archive.categories.first { Self.isSame($0.name, name) } ?? ClipCategory(name: name)
    }

    private static func isSame(_ first: String, _ second: String) -> Bool {
        first.trimmingCharacters(in: .whitespacesAndNewlines).compare(second.trimmingCharacters(in: .whitespacesAndNewlines),
                                                                      options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame
    }
}

extension ClipImportModel.Library {
    init(_ store: any ClipStoring) {
        self.init(preview: { await store.preview($0, duplicates: $1) }, merge: { try await store.merge($0, duplicates: $1, as: $2) })
    }
}
