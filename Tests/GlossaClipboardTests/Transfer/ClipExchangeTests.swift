import Foundation
import GlossaCore
import Testing
@testable import GlossaClipboard

// WHY: File formats and store each have their own tests. These catch what only shows when a whole library goes from one to the other.
@Suite struct ClipExchangeTests {
    private func library(_ store: ClipStore) async -> [[String?]] {
        let names = Dictionary(uniqueKeysWithValues: await store.categories().map { ($0.id, $0.name) })
        return await store.clips(matching: ClipQuery(scope: .library, order: .manual)).map { [$0.title, $0.preview, $0.categoryID.flatMap { names[$0] }] }
    }

    @Test func aTickTickBackupArrivesInItsListsAndOnlyOnce() async throws {
        let file = """
        "Date: 2026-01-02+0000"
        "Version: 7.2"
        "Folder Name","List Name","Title","Content","Status","taskId"
        "","提示词","审核","先读规则","0","1"
        "","提示词","精简","保留要点","0","2"
        "","生日","小明","5 月 1 日","0","3"
        """
        let archive = try ClipTransfer.read(Data(file.utf8)).archive
        let prompts = ClipCategory(name: "提示词", symbol: "text.quote", tint: .green), store = ClipStore(inMemory: ClipArchive(categories: [prompts]))
        let plan = await store.preview(archive, duplicates: .skip).plan
        #expect(plan.added == 3 && plan.newCategories == ["生日"])
        #expect(try await store.merge(archive, duplicates: .skip) == plan)
        let expected = [["审核", "先读规则", "提示词"], ["精简", "保留要点", "提示词"], ["小明", "5 月 1 日", "生日"]]
        #expect(await library(store) == expected)
        // WHY: Someone who is not sure whether the import worked does it again.
        #expect(try await store.merge(archive, duplicates: .skip).duplicates == 3)
        #expect(await library(store) == expected)
        #expect(await store.categories().count == 2)
    }

    @Test func anEncryptedExportRestoresTheLibraryOnAnotherMac() async throws {
        let documents = ClipCategory(name: "证件", symbol: "person.text.rectangle", tint: .orange, isPrivate: true)
        let old = ClipStore(inMemory: ClipArchive(categories: [documents]))
        try await old.write("E00000042", title: "护照", category: documents.id, replacing: nil)
        let png = Data((0...255).map { UInt8($0) }), picture = [PasteboardItemSnapshot(representations: [.init(type: "public.png", data: png)])]
        let scan = try #require(try await old.add(ClipCapture(kind: .image, items: picture, text: "")))
        try await old.setCategory(documents.id, [scan.id])
        try await old.rename(scan.id, to: "扫描件")

        let sealed = try ClipTransfer.write(await old.archive(of: .library), as: .encrypted, password: "p")
        let new = ClipStore(inMemory: ClipArchive())
        try await new.merge(ClipTransfer.read(sealed, password: "p").archive, duplicates: .skip)
        let expected = await library(old)
        #expect(await library(new) == expected)
        #expect(await new.categories().map { [$0.name, $0.symbol, $0.tint.rawValue, "\($0.isPrivate)"] } == [["证件", "person.text.rectangle", "orange", "true"]])
        let restored = try #require(await new.clips(matching: ClipQuery(kind: .image)).first)
        #expect(try await new.payload(of: restored.id) == picture)
    }
}
