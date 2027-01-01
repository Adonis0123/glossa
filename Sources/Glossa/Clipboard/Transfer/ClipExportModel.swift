import Foundation
import GlossaClipboard
import GlossaCore
import Observation

@MainActor
@Observable
final class ClipExportModel {
    struct Library: Sendable {
        var categories: @Sendable () async -> [ClipCategory]
        var clips: @Sendable (ClipQuery) async -> [Clip]
        var archive: @Sendable (ClipQuery.Scope) async throws -> ClipArchive
    }

    struct Choice: Identifiable, Equatable {
        // WHY: Nil is the history.
        let category: ClipCategory?
        let count: Int
        let withoutText: Int
        var id: ClipCategory.ID? { category?.id }
        var isPrivate: Bool { category?.isPrivate == true }
    }

    enum Stage: Equatable {
        case loading, setup, exporting
        case done(URL, count: Int, leftOut: Int)
    }

    private(set) var stage = Stage.loading
    private(set) var choices: [Choice] = []
    private(set) var selected: Set<ClipCategory.ID?> = []
    private(set) var problem: String?
    var format = ClipExportFormat.encrypted {
        didSet {
            problem = nil
            // WHY: A readable file is another matter than a locked one. Private categories go into it only when chosen for it.
            if oldValue == .encrypted, format != .encrypted { selected.subtract(choices.filter(\.isPrivate).map(\.id)) }
        }
    }
    var password = ""
    var repeated = ""

    @ObservationIgnored private let library: Library
    @ObservationIgnored private let unlock: @MainActor () async -> Bool

    init(library: Library, unlock: @escaping @MainActor () async -> Bool) {
        self.library = library
        self.unlock = unlock
    }

    func load() async {
        var found: [Choice] = []
        for category in await library.categories() { found.append(await choice(.category(category.id), category)) }
        found.append(await choice(.history, nil))
        choices = found
        // WHY: The library is what people carry to another Mac, and a locked backup without the IDs would be missed only there. What was copied lately goes when asked for.
        selected = Set(found.filter { $0.category != nil && (format == .encrypted || !$0.isPrivate) }.map(\.id))
        stage = .setup
    }

    private func choice(_ scope: ClipQuery.Scope, _ category: ClipCategory?) async -> Choice {
        // WHY: Likely secrets never go into a file, so they do not count here.
        let clips = await library.clips(ClipQuery(scope: scope, limit: .max)).filter { !$0.isSensitive }
        return Choice(category: category, count: clips.count, withoutText: clips.count { $0.characterCount == 0 })
    }

    func toggle(_ choice: Choice) async {
        guard stage == .setup else { return }
        problem = nil
        if selected.contains(choice.id) { selected.remove(choice.id); return }
        if choice.isPrivate { guard await unlock() else { return } }
        selected.insert(choice.id)
    }

    var holdsTextOnly: Bool { format.holdsTextOnly }
    private var chosen: [Choice] { choices.filter { selected.contains($0.id) } }
    var leftOut: Int { holdsTextOnly ? chosen.reduce(0) { $0 + $1.withoutText } : 0 }
    var count: Int { chosen.reduce(0) { $0 + $1.count } - leftOut }

    enum Obstacle { case nothingChosen, nothingToExport, noPassword, notRepeated }

    var obstacle: Obstacle? {
        if selected.isEmpty { return .nothingChosen }
        if count == 0 { return .nothingToExport }
        guard format == .encrypted else { return nil }
        if password.isEmpty { return .noPassword }
        return password == repeated ? nil : .notRepeated
    }

    func export(to url: URL) async {
        guard stage == .setup, obstacle == nil else { return }
        problem = nil
        stage = .exporting
        do {
            // WHY: Asked again, because the window may have been open for a while and a category can have become private since.
            let categories = await library.categories()
            if categories.contains(where: { $0.isPrivate && selected.contains($0.id) }), await !unlock() {
                stage = .setup
                problem = UIStrings.text("Nothing was exported. Unlock the private categories, or leave them out.",
                                         "没有导出任何内容。请先解锁私密分类，或者不选它们。")
                return
            }
            // WHY: Chosen while it was open to all, private by now. A readable file needs the owner's word for it.
            let known = Set(choices.filter(\.isPrivate).map(\.id))
            if format != .encrypted, categories.contains(where: { $0.isPrivate && selected.contains($0.id) && !known.contains($0.id) }) {
                await load()
                problem = UIStrings.text("Nothing was exported. A category you chose is private now. Check your choice and export again.",
                                         "没有导出任何内容。你选的一个分类已改为私密，请检查选择后再导出。")
                return
            }
            // WHY: One scope at a time. Private content that was not chosen is never read.
            var archive = ClipArchive(categories: categories.filter { selected.contains($0.id) })
            for category in archive.categories { archive.items += try await library.archive(.category(category.id)).items }
            if selected.contains(nil) { archive.items += try await library.archive(.history).items }
            let leftOut = holdsTextOnly ? archive.items.count { $0.text.isEmpty } : 0
            try await ClipTransferFile.write(archive, as: format, password: format == .encrypted ? password : nil, to: url)
            (password, repeated) = ("", "")
            stage = .done(url, count: archive.items.count - leftOut, leftOut: leftOut)
        } catch {
            stage = .setup
            problem = ClipTransferText.exportProblem(error)
        }
    }

    var suggestedName: String {
        let day = Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        return "Keyling \(UIStrings.text("Clipboard", "剪贴板")) \(day).\(format.fileExtension)"
    }
}

extension ClipExportModel.Library {
    init(_ store: any ClipStoring) {
        self.init(categories: { await store.categories() }, clips: { await store.clips(matching: $0) }, archive: { try await store.archive(of: $0) })
    }
}
