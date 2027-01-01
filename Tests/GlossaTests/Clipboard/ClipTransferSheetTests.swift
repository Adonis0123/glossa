import Foundation
import GlossaClipboard
import GlossaCore
import Synchronization
import Testing
@testable import Glossa

@MainActor @Suite struct ClipTransferSheetTests {
    nonisolated private static let prompts = ClipCategory(name: "Prompts"), documents = ClipCategory(name: "IDs", isPrivate: true)

    private final class Log: Sendable {
        let read = Mutex<[ClipQuery.Scope]>([])
        let isAllPrivate = Mutex(false)
    }

    private func exporter(_ log: Log, unlock: @escaping @MainActor () async -> Bool) async -> ClipExportModel {
        let model = ClipExportModel(library: .init(
            categories: {
                var prompts = Self.prompts
                prompts.isPrivate = log.isAllPrivate.withLock { $0 }
                return [prompts, Self.documents]
            },
            clips: { _ in
                var clip = Clip(id: 1, kind: .text, preview: "text", createdAt: .now)
                clip.characterCount = 4
                return [clip]
            },
            archive: { scope in
                log.read.withLock { $0.append(scope) }
                let name = scope == .category(Self.documents.id) ? "IDs" : scope == .history ? nil : "Prompts"
                return ClipArchive(categories: [Self.prompts, Self.documents], items: [.init(text: name ?? "history", category: name)])
            }), unlock: unlock)
        model.format = .glossa
        await model.load()
        return model
    }

    @Test func privateCategoriesStayOutOfAnExportUntilUnlocked() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ClipExport-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "export.json"), log = Log()
        try Data("older".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)

        var opens = false
        var model = await exporter(log) { opens }
        let locked = try #require(model.choices.first { $0.isPrivate })
        await model.toggle(locked)
        await model.export(to: file)
        var written = try ClipTransfer.read(Data(contentsOf: file)).archive
        #expect(written.categories == [Self.prompts] && written.items.map(\.text) == ["Prompts"])
        #expect(log.read.withLock { $0 } == [.category(Self.prompts.id)])
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)

        opens = true
        model = await exporter(log) { opens }
        await model.toggle(locked)
        opens = false
        await model.export(to: file)
        #expect(model.problem != nil && !log.read.withLock { $0.contains(.category(Self.documents.id)) })
        opens = true
        await model.export(to: file)
        written = try ClipTransfer.read(Data(contentsOf: file)).archive
        #expect(written.items.map(\.text) == ["Prompts", "IDs"])

        // WHY: The window stays open while the library changes. Nobody chose a private category here.
        model = await exporter(log) { true }
        log.isAllPrivate.withLock { $0 = true }
        await model.export(to: file)
        #expect(model.stage == .setup && model.problem != nil && !model.selected.contains(Self.prompts.id))
    }

    private func importer(_ categories: [ClipCategory], _ archive: ClipArchive) async -> (ClipImportModel, ClipStore) {
        let store = ClipStore(inMemory: ClipArchive(categories: categories)), model = ClipImportModel(library: .init(store))
        await model.show(archive, from: .csv, named: "a.csv")
        return (model, store)
    }

    private func stored(in store: ClipStore) async throws -> [String] {
        try await store.archive(of: .everything).items.map { "\($0.category ?? "-"): \($0.text)" }.sorted()
    }

    @Test func anImportStoresNothingBeforeItsPreviewIsConfirmed() async throws {
        let (model, store) = await importer([Self.documents], ClipArchive(items: [.init(text: "E00000042", category: "ids"), .init(text: "123456", category: "IDs"), .init(text: "loose")]))
        #expect(model.samples.map(\.text) == ["•••••• 0042", "••••••", "loose"])
        model.policy = .keepBoth
        #expect(model.plan == nil)
        await model.confirm()
        model.destination = .category("Prompts")
        await model.settle()
        #expect(model.plan?.added == 3 && model.plan?.newCategories == ["Prompts"])
        #expect(try await stored(in: store).isEmpty)
        await model.confirm()
        #expect(try await stored(in: store) == ["IDs: 123456", "IDs: E00000042", "Prompts: loose"])
        #expect(model.stage == .done(ClipImportPlan(added: 3, newCategories: ["Prompts"])))
    }

    // WHY: The library can be changed while the preview is open. Nothing that was on its way into a private category may end up in an open one.
    @Test(arguments: [false, true]) func whatWasBoundForAPrivateCategoryStaysPrivate(isDeleted: Bool) async throws {
        let (model, store) = await importer([Self.documents], ClipArchive(items: [.init(text: "E00000042", category: "ids"), .init(text: "E00000077")]))
        model.destination = .category("IDs")
        await model.settle()
        var renamed = Self.documents
        renamed.name = "Papers"
        try await store.setCategories(isDeleted ? [] : [renamed, ClipCategory(name: "IDs")], movingOrphansTo: nil)
        await model.confirm()
        await model.settle()
        #expect(model.stage == .preview && model.hasChanged && model.samples.map(\.text) == ["•••••• 0042", "•••••• 0077"])
        #expect(try await stored(in: store).isEmpty)
        await model.confirm()
        let name = isDeleted ? "IDs" : "Papers"
        #expect(try await stored(in: store) == ["\(name): E00000042", "\(name): E00000077"])
        #expect(await store.categories().first { $0.name == name }?.isPrivate == true)
    }

    @Test func aLooseItemStaysWithThePrivateCategoryThatTheFileBrings() async throws {
        let open = ClipCategory(name: "Travel")
        let (model, store) = await importer([open], ClipArchive(categories: [.init(name: "Travel", isPrivate: true)], items: [.init(text: "E00000042")]))
        model.destination = .category("Travel")
        await model.settle()
        #expect(model.samples.map(\.text) == ["•••••• 0042"])
        try await store.setCategories([ClipCategory(id: open.id, name: "Work")], movingOrphansTo: nil)
        await model.confirm()
        await model.settle()
        #expect(model.hasChanged && model.samples.map(\.text) == ["•••••• 0042"])
        await model.confirm()
        let item = try #require(await store.clips(matching: ClipQuery()).first)
        #expect(await store.categories().first { $0.id == item.categoryID }?.isPrivate == true)
    }

    @Test func aSampleIsCoveredWhenAnyCategoryOfThatNameIsPrivate() async {
        let (model, _) = await importer([], ClipArchive(categories: [.init(name: "Travel"), .init(name: "Travel ", isPrivate: true)],
                                                       items: [.init(text: "E00000042", category: "Travel")]))
        #expect(model.samples.map(\.text) == ["•••••• 0042"])
    }

    @Test func aFolderOfNotesAndAnAlfredCollectionKeepTheirNames() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Vault-\(UUID().uuidString)"), files = FileManager.default
        defer { try? files.removeItem(at: folder) }
        for (path, text) in [("提示词/审核.md", "先读规则\n"), ("Loose.txt", "no folder"), (".obsidian/app.md", "settings"), ("photo.png", "x")] {
            let file = folder.appending(path: path)
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        let model = ClipImportModel(library: .init(ClipStore(inMemory: ClipArchive())))
        await model.open(folder)
        #expect(model.source == .markdown && Set(model.archive.items.map { [$0.title, $0.text, $0.category] }) == [["审核", "先读规则", "提示词"], ["Loose", "no folder", nil]])
        let collection = folder.appending(path: "Work replies.alfredsnippets")
        try ClipTransfer.write(ClipArchive(items: [.init(title: "Thanks", text: "Thank you")]), as: .alfred).write(to: collection)
        await model.open(collection)
        #expect(model.source == .alfred && model.destination == .category("Work replies"))
    }
}
