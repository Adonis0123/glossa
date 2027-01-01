import CoreGraphics
import Foundation
import GlossaCore
import GRDB
import ImageIO
import Testing
@testable import GlossaClipboard

private let key = Data(repeating: 7, count: 32)
private let png = "public.png", tiff = "public.tiff", rtf = "public.rtf"

private final class Folder {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("clips-\(UUID().uuidString)", isDirectory: true)
    var database: URL { url.appendingPathComponent(ClipStore.fileName) }

    func store(_ retention: ClipRetention = .month, key: ClipStoreKey = .fixed(key), limits: ClipStore.Limits = .init()) -> ClipStore {
        ClipStore(folder: url, retention: retention, key: key, limits: limits)
    }

    // WHY: What a crash leaves behind: the files as they are, with the log not yet written back.
    func copy() throws -> Folder {
        let copy = Folder()
        try FileManager.default.copyItem(at: url, to: copy.url)
        return copy
    }

    func bytes() throws -> Data {
        try FileManager.default.subpathsOfDirectory(atPath: url.path).reduce(into: Data()) { all, name in
            all += (try? Data(contentsOf: url.appendingPathComponent(name))) ?? Data()
        }
    }

    // WHY: Opens the copy while it still exists. Holding only the store would delete the folder before the first read.
    func afterCrash<Value: Sendable>(_ read: (ClipStore) async throws -> Value) async throws -> Value {
        let copy = try copy(), store = copy.store()
        #expect(await store.open() == nil)
        defer { withExtendedLifetime(copy) {} }
        return try await read(store)
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

private func copied(_ text: String, at date: Date = .now, rich: String? = nil, expires: Date? = nil) -> ClipCapture {
    var item = PasteboardItemSnapshot.plain(text)
    if let rich { item.representations.append(.init(type: rtf, data: Data(rich.utf8))) }
    var capture = ClipCapture(kind: .text, items: [item], text: text, date: date)
    capture.hasFormatting = rich != nil
    capture.expiresAt = expires
    return capture
}

private func image(_ type: String, side: Int) throws -> Data {
    let context = try #require(CGContext(data: nil, width: side, height: side / 2, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 0.2, green: 0.6, blue: 0.4, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: side / 2, height: side / 2))
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
}

@Test func clipsNeverSitReadableOnDisk() async throws {
    let folder = Folder(), store = folder.store()
    let notes = ClipCategory(name: "MARKcategory")
    try await store.setCategories([notes], movingOrphansTo: nil)
    try await store.write("MARKbody", title: "MARKtitle", category: notes.id, replacing: nil)
    var file = ClipCapture(kind: .file, items: [.plain("MARKfile.pdf")], text: "MARKfile.pdf")
    file.fileURLs = [URL(filePath: "/tmp/MARKfile.pdf")]
    file.source = ClipSource(bundleID: "MARKapp", name: "MARKapp")
    try await store.add(file)
    let log = try Data(contentsOf: URL(filePath: folder.database.path + "-wal"))
    #expect(!log.isEmpty)
    let disk = try folder.bytes()
    for text in ["MARK", "mark", "SQLite format", "CREATE TABLE"] { #expect(disk.range(of: Data(text.utf8)) == nil, "\(text) is readable") }
    for path in try FileManager.default.subpathsOfDirectory(atPath: folder.url.path) {
        let mode = try FileManager.default.attributesOfItem(atPath: folder.url.appendingPathComponent(path).path)[.posixPermissions] as? Int
        #expect(mode == 0o600, "\(path)")
    }
}

@Test func aCrashLosesNothing() async throws {
    let folder = Folder(), store = folder.store(key: .file(folder.url.appendingPathComponent(ClipStore.keyName)))
    let notes = ClipCategory(name: "Notes", symbol: "note", tint: .pink, isPrivate: true), date = Date(timeIntervalSinceNow: -60)
    try await store.setCategories([notes], movingOrphansTo: nil)
    let first = try await store.write("one", title: "First", category: notes.id, replacing: nil)
    let second = try await store.write("two", title: "Second", category: notes.id, replacing: nil)
    try await store.move(second.id, before: first.id)
    let rich = try #require(try await store.add(copied("rich", at: date, rich: "{\\rtf1 rich}")))
    let zero = try #require(try await store.add(copied("before\0after")))

    let copy = try folder.copy(), reopened = copy.store(key: .file(copy.url.appendingPathComponent(ClipStore.keyName)))
    #expect(await reopened.open() == nil)
    #expect(await reopened.categories() == [notes])
    #expect(await reopened.clips(matching: ClipQuery(scope: .library, order: .manual)).map(\.id) == [second.id, first.id])
    #expect(await reopened.clip(rich.id) == rich)
    #expect(try await reopened.payload(of: rich.id) == copied("rich", rich: "{\\rtf1 rich}").items)
    #expect(try await reopened.payload(of: zero.id) == [.plain("before\0after")])
    #expect(try #require(try await reopened.add(copied("next"))).id > zero.id)
}

@Test func aWrongKeyKeepsTheOldFiles() async throws {
    let folder = Folder()
    try await folder.store().add(copied("old"))
    let store = folder.store(key: .fixed(Data(repeating: 8, count: 32)))
    guard case .setAside(let shelf) = await store.open() else { Issue.record("The old files were not set aside"); return }
    #expect(await store.clips(matching: ClipQuery()).isEmpty)
    #expect(try await store.add(copied("new")) != nil)
    let kept = ClipStore(folder: shelf, retention: .month, key: .fixed(key))
    #expect(await kept.clips(matching: ClipQuery()).map(\.preview) == ["old"])
}

@Test func aNewerFileIsLeftAlone() async throws {
    let folder = Folder()
    try await folder.store().add(copied("old"))
    do {
        let file = try ClipFile((folder.database, key))
        try file.write { try $0.execute(sql: "INSERT INTO grdb_migrations VALUES ('99')") }
        file.close()
    }
    let before = try Data(contentsOf: folder.database), store = folder.store()
    #expect(await store.open() == .newerVersion)
    #expect(try await store.add(copied("kept in memory")) != nil)
    await #expect(throws: ClipStoreError.self) { try await store.setCategories([ClipCategory(name: "Lost at quit")], movingOrphansTo: nil) }
    #expect(try Data(contentsOf: folder.database) == before)
}

@Test(.timeLimit(.minutes(1))) func likelySecretsStayOffTheDiskAndGoOnTime() async throws {
    let folder = Folder(), store = folder.store(.untilQuit), notes = ClipCategory(name: "Notes")
    try await store.setCategories([notes], movingOrphansTo: nil)
    let secret = try #require(try await store.add(copied("hunter2", expires: .now + 600)))
    let filed = try #require(try await store.add(copied("filed secret", expires: .now + 600)))
    try await store.setRetention(.month)
    try await store.markUsed([secret.id], at: .now)
    try await store.setCategory(notes.id, [filed.id])
    #expect(await store.clip(secret.id) != nil)
    #expect(try await store.archive(of: .everything).items.map(\.text) == ["filed secret"])
    #expect(try await folder.afterCrash { await $0.clips(matching: ClipQuery()).map(\.id) } == [filed.id])

    try await store.purgeExpired(at: try #require(secret.expiresAt) - 0.001)
    #expect(await store.clip(secret.id) != nil)
    try await store.purgeExpired(at: try #require(secret.expiresAt))
    #expect(await store.clip(secret.id) == nil)
    #expect(await store.clip(filed.id)?.expiresAt == nil)

    let changes = store.changes, code = try #require(try await store.add(copied("123456", expires: .now + 0.2)))
    for await _ in changes where await store.clip(code.id) == nil { break }
}

@Test func copyingAgainMovesOneClipToTheTop() async throws {
    let store = ClipStore(inMemory: ClipArchive()), start = Date.now
    let first = try #require(try await store.add(copied("same", at: start - 9, rich: "old format")))
    try await store.rename(first.id, to: "Kept title")
    try await store.add(copied("other", at: start - 5))
    let again = try #require(try await store.add(copied("same", at: start)))
    #expect(await store.clips(matching: ClipQuery()).map(\.preview) == ["same", "other"])
    #expect(again.id == first.id && again.createdAt == start - 9 && again.usedAt == start && again.title == "Kept title")
    #expect(try await store.payload(of: again.id) == [.plain("same")])
}

@Test func undoBringsBackExactlyWhatWasRemoved() async throws {
    let folder = Folder(), store = folder.store(), notes = ClipCategory(name: "Notes")
    try await store.setCategories([notes], movingOrphansTo: nil)
    let item = try await store.write("item", title: "Item", category: notes.id, replacing: nil)
    let clip = try #require(try await store.add(copied("clip")))
    try await store.remove([item.id, clip.id])
    #expect(await store.clips(matching: ClipQuery()).isEmpty)
    #expect(try await folder.afterCrash { await $0.clips(matching: ClipQuery()) }.isEmpty)
    try await store.add(copied("clip"))
    #expect(Set(try await store.undoRemoval()) == [item.id, clip.id])
    #expect(await store.clip(item.id) == item)
    #expect(await store.clips(matching: ClipQuery(scope: .history)).map(\.id) == [clip.id])

    try await store.remove([item.id, clip.id])
    try await store.clearHistory()
    #expect(try await store.undoRemoval() == [item.id])

    // WHY: The history is not masked, so a private item must follow its category's items instead of falling back there.
    let ids = ClipCategory(name: "IDs", isPrivate: true)
    try await store.setCategories([notes, ids], movingOrphansTo: nil)
    let passport = try await store.write("E00000042", title: nil, category: ids.id, replacing: nil)
    try await store.remove([passport.id])
    try await store.setCategories([notes], movingOrphansTo: notes.id)
    try await store.undoRemoval()
    #expect(await store.clip(passport.id)?.categoryID == notes.id)
}

@Test func theHistoryAgesOutAtTheLimitAndNotBefore() async throws {
    let store = ClipStore(inMemory: ClipArchive(), retention: .week), week: TimeInterval = 7 * 86_400, now = Date.now
    let notes = ClipCategory(name: "Notes")
    try await store.setCategories([notes], movingOrphansTo: nil)
    let clip = try #require(try await store.add(copied("clip", at: now)))
    let old = try await store.write("filed long ago", title: nil, category: notes.id, replacing: nil)
    try await store.purgeExpired(at: now + week - 1)
    #expect(await store.clip(clip.id) != nil)
    try await store.purgeExpired(at: now + week)
    #expect(await store.clip(clip.id) == nil)

    // WHY: Its last use is long past, but it only just came back to the history.
    try await store.markUsed([old.id], at: now - 10 * week)
    try await store.setCategories([], movingOrphansTo: nil)
    try await store.purgeExpired(at: .now)
    #expect(await store.clip(old.id)?.isInLibrary == false)

    // WHY: The settings page shows this number before anything is deleted, so it must be the number that goes.
    try await store.setRetention(.month)
    try await store.add(copied("ten days old", at: now - 10 * 86_400))
    let announced = await store.expiring(under: .week, at: .now), before = await store.usage().history
    try await store.setRetention(.week)
    let after = await store.usage().history
    #expect(announced == 1 && before - after == 1)
}

@Test func theLibrarySurvivesLimitsClearingAndUntilQuit() async throws {
    let folder = Folder(), store = folder.store(limits: .init(clips: 2, clipBytes: 100)), notes = ClipCategory(name: "Notes")
    try await store.setCategories([notes], movingOrphansTo: nil)
    let start = Date.now, item = try #require(try await store.add(copied("item", at: start - 50)))
    try await store.setCategory(notes.id, [item.id])
    for index in 1...4 { try await store.add(copied("clip \(index)", at: start + Double(index))) }
    #expect(try await store.add(copied(String(repeating: "x", count: 101))) == nil)
    #expect(await store.clips(matching: ClipQuery()).map(\.preview) == ["clip 4", "clip 3", "item"])

    try await store.setRetention(.untilQuit)
    #expect(await store.clips(matching: ClipQuery(scope: .history)).count == 2)
    let newest = try #require(await store.clips(matching: ClipQuery()).first)
    #expect(try await store.payload(of: newest.id) == [.plain("clip 4")])
    #expect(try await folder.afterCrash { await $0.clips(matching: ClipQuery()).map(\.preview) } == ["item"])
    try await store.setCategory(notes.id, [newest.id])
    try await store.clearHistory()
    #expect(Set(try await folder.afterCrash { await $0.clips(matching: ClipQuery()).map(\.id) }) == [item.id, newest.id])
}

@Test func importingTwiceAddsNothing() async throws {
    let store = ClipStore(inMemory: ClipArchive())
    var picture = ClipArchive.Item(text: "", category: "New", kind: .image)
    picture.items = [PasteboardItemSnapshot(representations: [.init(type: png, data: try image(png, side: 8))])]
    var archive = ClipArchive(categories: [ClipCategory(name: "Prompts")], items: [
        .init(title: "Bug", text: "first", category: "prompts"), .init(title: "Bug", text: "second", category: "Prompts"),
        .init(text: "first", category: "Prompts"), .init(text: "first"), picture,
    ])
    let expected = ClipImportPlan(added: 4, duplicates: 1, newCategories: ["Prompts", "New"])
    #expect(await store.preview(archive, duplicates: .skip).plan == expected)
    #expect(await store.clips(matching: ClipQuery()).isEmpty)
    #expect(try await store.merge(archive, duplicates: .skip) == expected)
    #expect(try await store.merge(archive, duplicates: .skip) == ClipImportPlan(duplicates: 5))
    #expect(try await store.merge(try await store.archive(of: .everything), duplicates: .skip) == ClipImportPlan(duplicates: 4))

    archive.items = [.init(title: "Bug", text: "third", category: "Prompts")]
    #expect(try await store.merge(archive, duplicates: .replaceSameTitle) == ClipImportPlan(sameTitle: 1))
    #expect(try await store.archive(of: .library).items.prefix(2).map(\.text) == ["third", "second"])
}

@Test(arguments: [false, true]) func updatingATitleKeepsTheOldTextWhenTheFileHasItElsewhere(_ isReversed: Bool) async throws {
    let store = ClipStore(inMemory: ClipArchive(categories: [ClipCategory(name: "Notes")], items: [.init(title: "Current", text: "old", category: "Notes")]))
    let items: [ClipArchive.Item] = [.init(title: "Current", text: "new", category: "Notes"), .init(title: "Archive", text: "old", category: "Notes")]
    let archive = ClipArchive(items: isReversed ? items.reversed() : items)
    #expect(try await store.merge(archive, duplicates: .replaceSameTitle) == ClipImportPlan(added: 1, sameTitle: 1))
    #expect(try await Set(store.archive(of: .library).items.map(\.text)) == ["old", "new"])
}

@Test func anImportStoresWhatItsPreviewShowedOrNothing() async throws {
    let notes = ClipCategory(name: "Notes"), archive = ClipArchive(items: [.init(title: "Plan", text: "from the file", category: "Notes")])
    let store = ClipStore(inMemory: ClipArchive(categories: [notes], items: [.init(title: "Plan", text: "before", category: "Notes")]))
    let id = try #require(await store.clips(matching: ClipQuery()).first).id
    let shown = await store.preview(archive, duplicates: .replaceSameTitle)
    try await store.write("edited meanwhile", title: "Plan", category: notes.id, replacing: id)
    await #expect(throws: ClipStoreError.changedSincePreview) { try await store.merge(archive, duplicates: .replaceSameTitle, as: shown) }
    #expect(try await store.text(of: id) == "edited meanwhile")
    try await store.merge(archive, duplicates: .replaceSameTitle, as: store.preview(archive, duplicates: .replaceSameTitle))
    #expect(try await store.text(of: id) == "from the file")
}

@Test func aPrivateCategoryWinsOverAnOpenOneOfTheSameName() async throws {
    let open = ClipCategory(name: "Travel"), closed = ClipCategory(name: "travel ", isPrivate: true)
    let store = ClipStore(inMemory: ClipArchive()), archive = ClipArchive(items: [.init(text: "E00000042", category: "Travel")])
    try await store.setCategories([open, closed], movingOrphansTo: nil)
    #expect(await store.preview(archive, duplicates: .skip).destinations == [closed])
    try await store.merge(archive, duplicates: .skip)
    #expect(await store.clips(matching: ClipQuery()).map(\.categoryID) == [closed.id])
}

@Test func wordsOfAReplacedPictureAreDropped() async throws {
    func picture(_ side: Int) throws -> ClipArchive {
        var item = ClipArchive.Item(title: "Scan", text: "", category: "Notes", kind: .image)
        item.items = [PasteboardItemSnapshot(representations: [.init(type: png, data: try image(png, side: side))])]
        return ClipArchive(items: [item])
    }
    let store = ClipStore(inMemory: ClipArchive())
    try await store.merge(picture(8), duplicates: .skip)
    let old = try #require(await store.imagesAwaitingText(limit: 1).first)
    try await store.merge(picture(16), duplicates: .replaceSameTitle)
    try await store.setRecognizedText("Invoice 42", for: old)
    let new = try #require(await store.imagesAwaitingText(limit: 1).first)
    #expect(new.id == old.id && new.contentID != old.contentID && !new.hasRecognizedText)
}

@Test func aBackupKeepsPrivacyFormatsAndItemsThatAreOnlyATitle() async throws {
    let open = ClipCategory(name: "IDs"), closed = ClipCategory(name: "IDs", isPrivate: true)
    let source = ClipStore(inMemory: ClipArchive(categories: [closed]))
    try await source.write("E00000042", title: nil, category: closed.id, replacing: nil)
    for title in ["Call the bank", "Renew passport"] { try await source.write("", title: title, category: closed.id, replacing: nil) }
    // WHY: An address with its page title, as Safari copies it. It has no formatting, but more than its text.
    var link = copied("https://example.com")
    link.kind = .link
    link.items[0].representations.append(.init(type: "public.url-name", data: Data("Example".utf8)))
    let added = try #require(try await source.add(link))
    let backup = try await source.archive(of: .everything)

    let target = ClipStore(inMemory: ClipArchive(categories: [open]))
    #expect(try await target.merge(backup, duplicates: .skip) == ClipImportPlan(added: 4, newCategories: ["IDs 2"]))
    #expect(try await target.merge(backup, duplicates: .skip) == ClipImportPlan(duplicates: 4))
    let folders = await target.categories(), items = await target.clips(matching: ClipQuery(scope: .library))
    #expect(folders.count == 2 && items.count == 3 && items.allSatisfy { item in folders.first { $0.id == item.categoryID }?.isPrivate == true })
    let copy = try #require(await target.clips(matching: ClipQuery(scope: .history)).first)
    #expect(try await target.payload(of: copy.id) == source.payload(of: added.id))
}

@Test func aLargeImageComesBackByteForByte() async throws {
    let folder = Folder(), store = folder.store(), data = try image(tiff, side: 1_200)
    let capture = ClipCapture(kind: .image, items: [PasteboardItemSnapshot(representations: [.init(type: tiff, data: data)])], text: "")
    let clip = try #require(try await store.add(capture))
    #expect(await store.usage().bytes < data.count / 2)
    #expect(try await store.payload(of: clip.id) == capture.items)
    let thumbnail = try #require(await store.thumbnail(of: clip.id))
    #expect(ClipImage.pixelSize(thumbnail) == ClipPixelSize(width: 480, height: 240))
    #expect(await store.imagesAwaitingText(limit: 5).map(\.id) == [clip.id])
    try await store.setRecognizedText("Invoice 42", for: clip)
    try await store.add(capture)
    #expect(await store.imagesAwaitingText(limit: 5).isEmpty)
    #expect(await store.clips(matching: ClipQuery(text: "invoice")).map(\.id) == [clip.id])
    #expect(try await folder.afterCrash { try await $0.text(of: clip.id) } == "Invoice 42")
}

@Test func searchFindsWhatPeopleType() async throws {
    let store = ClipStore(inMemory: ClipArchive(categories: [ClipCategory(name: "Notes")], items: [
        .init(title: "会议 Notes", text: "nothing else", category: "Notes"),
    ]))
    for (index, text) in ["Café résumé", "ＡＢＣ 全角", "会议改到周四下午", "notes about 会议"].enumerated() {
        try await store.add(copied(text, at: .now + Double(index + 1)))
    }
    func found(_ text: String) async -> [String] { await store.clips(matching: ClipQuery(text: text)).map(\.preview) }
    #expect(await found("RESUME cafe") == ["Café résumé"])
    #expect(await found("abc") == ["ＡＢＣ 全角"])
    #expect(await found("周四") == ["会议改到周四下午"])
    #expect(await found("会议　notes") == ["nothing else", "notes about 会议"])
    #expect(await found("cafe 周四").isEmpty)
}

@Test func editingTextDropsOldFormatsAndRetitlingKeepsThem() async throws {
    let store = ClipStore(inMemory: ClipArchive(categories: [ClipCategory(name: "Notes")])), notes = try #require(await store.categories().first)
    let clip = try #require(try await store.add(copied("text", rich: "rich")))
    let titled = try await store.write("text", title: "Title", category: notes.id, replacing: clip.id)
    #expect(titled.id == clip.id && titled.hasFormatting)
    let edited = try await store.write("new text", title: "Title", category: notes.id, replacing: clip.id)
    #expect(edited.id == clip.id && edited.editedAt != nil && !edited.hasFormatting)
    #expect(try await store.payload(of: clip.id) == [.plain("new text")])
}

@Test(.timeLimit(.minutes(1))) func everyListenerHearsAChange() async throws {
    let store = ClipStore(inMemory: ClipArchive()), panel = store.changes, library = store.changes
    try await store.add(copied("clip"))
    for changes in [panel, library] { for await _ in changes { break } }
}

private func copied(_ files: [URL], at date: Date = .now) -> ClipCapture {
    var capture = ClipCapture(kind: .file, items: files.map { .init(representations: [.init(type: "public.file-url", data: Data($0.absoluteString.utf8))]) },
                              text: files.map(\.lastPathComponent).joined(separator: "\n"), date: date)
    capture.fileURLs = files
    return capture
}

private extension Folder {
    func made(_ name: String) throws -> URL {
        let file = url.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("contents of \(name)".utf8).write(to: file)
        return file
    }
    var copies: [String] { (try? FileManager.default.contentsOfDirectory(atPath: url.appendingPathComponent(ClipFiles.folderName).path)) ?? [] }
}

@Test func aMovedFileIsFoundAndATrashedOneIsNot() async throws {
    let folder = Folder(), desk = Folder(), store = folder.store()
    let files = [try desk.made("moved.mov"), try desk.made("trashed.mov"), try desk.made("stays.mov")]
    let many = try (0..<201).map { try desk.made("many/\($0).jpg") }
    let clip = try #require(try await store.add(copied(files))), group = try #require(try await store.add(copied(many)))
    for clip in [clip, group] { await store.follow(clip, copyingPassingFiles: false) }
    try FileManager.default.moveItem(at: desk.url.appendingPathComponent("many"), to: desk.url.appendingPathComponent("renamed"))
    #expect(await store.files(of: group.id).map(\.pasteable?.lastPathComponent) == many.map(\.lastPathComponent))
    let new = desk.url.appendingPathComponent("new name.mov"), trash = desk.url.appendingPathComponent(".Trash")
    try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: files[0], to: new)
    try FileManager.default.moveItem(at: files[1], to: trash.appendingPathComponent("trashed.mov"))
    await store.follow(clip, copyingPassingFiles: false)
    let places = await store.files(of: clip.id)
    #expect(places.map { $0.pasteable?.lastPathComponent } == ["new name.mov", nil, "stays.mov"] && folder.copies.isEmpty)
}

// WHY: Everything a test of file copies needs: a store with small limits and a chat app's folder that empties itself.
private final class Chat {
    let folder = Folder(), desk = Folder()
    private(set) lazy var store = folder.store(limits: .init(fileBytes: 40, allFileBytes: 60))

    func copy(_ names: String..., bytes: Int = 20, at date: Date = .now) async throws -> Clip {
        for name in names {
            let file = try desk.made(name)
            try Data(count: bytes).write(to: file)
        }
        return try #require(try await store.add(copied(names.map { desk.url.appendingPathComponent($0) }, at: date)))
    }
    func keep(_ names: String..., bytes: Int = 20, at date: Date = .now) async throws -> Clip {
        var clip: Clip?
        if names.count == 1 { clip = try await copy(names[0], bytes: bytes, at: date) } else { clip = try await copy(names[0], names[1], bytes: bytes, at: date) }
        let made = try #require(clip)
        await store.follow(made, copyingPassingFiles: true)
        return made
    }
    func empty() throws { try FileManager.default.removeItem(at: desk.url) }
    func copies(_ clip: Clip) async -> Int { await store.files(of: clip.id).count { $0.copy != nil } }
}

// WHY: The copies are the only thing outside the encrypted file, so each way a clip can go must take them along.
@Test func aCopyOfAPassingFileLivesExactlyAsLongAsItsClip() async throws {
    let chat = Chat(), folder = chat.folder, store = chat.store
    let clip = try await chat.keep("a.mp4")
    try chat.empty()
    let kept = try #require(await store.files(of: clip.id).first?.pasteable)
    #expect(try Data(contentsOf: kept).count == 20 && kept.lastPathComponent == "a.mp4")
    #expect(try await folder.afterCrash { await $0.files(of: clip.id).first?.pasteable?.lastPathComponent } == "a.mp4")
    try await store.remove([clip.id])
    try await store.undoRemoval()
    #expect(await chat.copies(clip) == 1)

    // WHY: The file was still being copied when its clip was removed.
    let late = try await chat.copy("late.mp4")
    try await store.remove([late.id])
    await store.follow(late, copyingPassingFiles: true)
    try await store.undoRemoval()
    #expect(await chat.copies(late) == 1)
    try await store.remove([late.id])
    await store.finishRemovals()
    #expect(folder.copies.count == 1, "Quitting ends undo, with the history on or off")
    let deleted = try await chat.keep("deleted.mp4")
    try await store.remove([deleted.id])
    try await store.purgeExpired(at: .now.addingTimeInterval(540))
    #expect(folder.copies.count == 2, "Undo still works")
    try await store.purgeExpired(at: .now.addingTimeInterval(660))
    #expect(folder.copies.count == 1, "Deleted means deleted, also while Glossa keeps running")

    let stuck = try #require(folder.copies.first.map { folder.url.appendingPathComponent(ClipFiles.folderName).appendingPathComponent($0).path })
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: stuck)
    await #expect(throws: ClipStoreError.copiesRemain) { try await store.clearHistory() }
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stuck)
    try await store.purgeExpired(at: .now)
    #expect(folder.copies.isEmpty && !store.hasCopies)

    _ = try await chat.keep("b.mp4")
    try await store.setRetention(.untilQuit)
    _ = try await chat.keep("c.mp4")
    #expect(folder.copies.isEmpty)
    let gone = try await chat.copy("d.mp4")
    try await store.setRetention(.month)
    try await store.clearHistory()
    await store.follow(gone, copyingPassingFiles: true)
    #expect(folder.copies.isEmpty)
}

@Test func roomForCopiesComesFromOldHistoryAndNeverFromTheLibrary() async throws {
    let chat = Chat(), store = chat.store, category = ClipCategory(name: "Films")
    try await store.setCategories([category], movingOrphansTo: nil)
    let saved = try await chat.keep("saved.mp4", bytes: 30)
    try await store.setCategory(category.id, [saved.id])
    let old = try await chat.keep("old.mp4", bytes: 10, at: .now.addingTimeInterval(-60)), new = try await chat.keep("new.mp4", bytes: 10)
    for (names, bytes) in [(["pair 1.mp4", "pair 2.mp4"], 20), (["huge.mp4"], 41)] {
        let refused = names.count == 1 ? try await chat.keep(names[0], bytes: bytes) : try await chat.keep(names[0], names[1], bytes: bytes)
        #expect(await chat.copies(refused) == 0, "All files of a group or none")
    }
    #expect(await [chat.copies(saved), chat.copies(old), chat.copies(new)] == [1, 1, 1], "What does not fit costs nobody a copy")
    _ = try await chat.keep("fits.mp4", bytes: 20)
    #expect(await [chat.copies(saved), chat.copies(old), chat.copies(new)] == [1, 0, 1])

    // WHY: The chat app reused the name, and the owner saved the new file before its copy was made.
    _ = try await chat.keep("same.mp4", bytes: 5)
    let replaced = try await chat.copy("same.mp4", bytes: 6)
    try await store.setCategory(category.id, [replaced.id])
    await store.follow(replaced, copyingPassingFiles: true)
    #expect(try Data(contentsOf: try #require(await store.files(of: replaced.id).first?.copy)).count == 6)

    // WHY: Copying a library item again, now without copies, is only a use of it.
    await store.follow(try await chat.copy("saved.mp4", bytes: 25), copyingPassingFiles: false)
    let place = try #require(await store.files(of: saved.id).first)
    #expect(place.readable == place.current, "The picture shows the file that is pasted, not the older copy")
    try chat.empty()
    let kept = try #require(await store.files(of: saved.id).first?.pasteable)
    #expect(try Data(contentsOf: kept).count == 30)
}

@Test(arguments: [("Downloads/a.mov", ClipFileAccess.asks, false), ("Library/Mobile Documents/a.mov", .asks, false), ("Library/Containers/chat/a.mov", .never, true),
                  ("Library/Application Support/chat/a.mov", .free, true), ("Movies/a.mov", .free, false)])
func foldersAreToldApart(_ path: String, _ access: ClipFileAccess, _ isPassing: Bool) {
    let url = URL(filePath: NSHomeDirectory()).appending(path: path)
    #expect(ClipFiles.access(to: url) == access && ClipFiles.isPassing(url) == isPassing)
}
