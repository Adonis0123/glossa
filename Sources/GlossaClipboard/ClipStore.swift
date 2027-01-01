import Foundation
import GlossaCore
import GRDB
import Synchronization

// WHY: What the owner should hear about after the store opened. In every case recording goes on.
public enum ClipStoreIssue: Sendable, Equatable {
    // WHY: The key did not fit or the file was damaged. The old files are in this folder and a new store was started.
    case setAside(URL)
    // WHY: A newer Glossa wrote the file. It was not touched. Until the next launch the history lives in memory and the library cannot change.
    case newerVersion
    // WHY: The file could not be opened for a reason that may pass, such as a full disk or a second Glossa. It was not touched either.
    case unavailable(String)
}

public enum ClipStoreError: Error, Equatable {
    case notFound, unknownCategory
    // WHY: Nothing may be added to the library while it cannot reach the disk. It would be gone after a quit.
    case libraryUnavailable
    // WHY: The library is no longer what an import preview was made from.
    case changedSincePreview
    // WHY: The clips are gone, but a copy of one of their files could not be deleted.
    case copiesRemain
}

// WHY: The only writer. Every method runs start to end without suspending, so no other call ever sees half a change.
public actor ClipStore: ClipStoring {
    struct Limits {
        var clips = 10_000
        var diskBytes = 1_000_000_000
        var memoryBytes = 200_000_000
        var clipBytes = 128 * 1024 * 1024
        var fileBytes = 200_000_000
        var allFileBytes = 2_000_000_000
    }

    private enum Place {
        case folder(URL, ClipStoreKey)
        case memory(ClipArchive)
    }

    private struct Change {
        var clips: [StoredClip] = []
        var contents: [Clip.ID: ClipContent] = [:]
        var deleted: [Clip.ID] = []
        var categories: [ClipCategory]?
    }

    // WHY: Searching walks all clips on every keystroke. Walking references is about four times faster than copying each clip out of the dictionary.
    private final class Kept: Sendable {
        let value: StoredClip
        init(_ value: StoredClip) { self.value = value }
    }

    private let place: Place
    private let limits: Limits
    private let listeners = Listeners()
    private var retention: ClipRetention
    private var isOpen = false
    private var issue: ClipStoreIssue?
    private var file: ClipFile?
    private var clips: [Clip.ID: Kept] = [:]
    private var twins: [Data: Set<Clip.ID>] = [:]
    // WHY: Holds likely secrets and an until-quit history. A clip is either here or in the file, never in both.
    private var contents: [Clip.ID: ClipContent] = [:]
    private var folders: [ClipCategory] = []
    private var removed: [StoredClip] = []
    // WHY: A menu-bar app runs for weeks. What the user deleted must not wait for the next quit.
    private static let undoLifetime: TimeInterval = 600
    private var removedAt = Date.distantPast
    // WHY: Names and sizes of the file copies each clip owns. A copy on the disk that nobody here names is deleted.
    private var copies: [Clip.ID: [String: Int]] = [:]
    private var copiesOnDisk: Set<String> = []
    // WHY: One counter for both places, so a clip keeps its id when it moves between memory and disk.
    private var nextID: Clip.ID = 1
    private var expiring: [Clip.ID: Date] = [:]
    private var expiry: (date: Date, task: Task<Void, Never>)?

    // WHY: Nothing is opened here, so launching never waits for the disk. The first call opens the store.
    public init(folder: URL, retention: ClipRetention) {
        self.init(folder: folder, retention: retention, key: .file(folder.appendingPathComponent(Self.keyName)))
    }

    public init(folder: URL, retention: ClipRetention, key: ClipStoreKey) { self.init(.folder(folder, key), retention, Limits()) }

    // WHY: Never touches the disk. For previews and tests, filled from the same archive an import uses.
    public init(inMemory archive: ClipArchive, retention: ClipRetention = .month) { self.init(.memory(archive), retention, Limits()) }

    init(folder: URL, retention: ClipRetention, key: ClipStoreKey, limits: Limits) { self.init(.folder(folder, key), retention, limits) }

    private init(_ place: Place, _ retention: ClipRetention, _ limits: Limits) {
        self.place = place
        self.retention = retention
        self.limits = limits
    }

    // WHY: Each access is a separate stream. The panel, the library window and the settings page all listen, and one stream would split the events between them.
    public nonisolated var changes: AsyncStream<Void> { listeners.stream() }

    static let fileName = "clips.db", keyName = "clips.key"

    // WHY: Tells whether an earlier session left something, without opening or creating anything.
    public nonisolated var hasFile: Bool {
        guard case .folder(let folder, _) = place else { return false }
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent(Self.fileName).path)
    }

    // WHY: Optional. Calling it early warms the store up and tells whether something went wrong.
    @discardableResult public func open() -> ClipStoreIssue? {
        guard !isOpen else { return issue }
        isOpen = true
        do {
            switch place {
            case .memory(let archive):
                file = try ClipFile(nil)
                _ = try merge(archive, duplicates: .keepBoth, as: nil)
            case .folder(let folder, let key):
                try load(from: folder, key)
            }
        } catch is ClipFile.Newer {
            issue = .newerVersion
        } catch {
            issue = .unavailable(error.localizedDescription)
        }
        // WHY: A failed sweep, such as on a full disk, is no reason to refuse a store that can be read.
        _ = try? dropLeftovers()
        dropCopies()
        return issue
    }

    private func dropLeftovers() throws {
        // WHY: The setting may have changed to until-quit while the last session could not clean up.
        if !retention.isOnDisk, file != nil {
            let shown = history.map(\.id)
            if !shown.isEmpty {
                try commit(Change(deleted: shown))
                try file?.compact()
            }
        }
        try trim(at: .now)
    }

    private func load(from folder: URL, _ key: ClipStoreKey) throws {
        let manager = FileManager.default, url = folder.appendingPathComponent(Self.fileName)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        if let bytes = try key.load() {
            do { return try adopt(ClipFile((url, bytes))) } catch let error as DatabaseError where error.isUnreadable { try setAside(folder) }
        } else if [Self.fileName, Self.keyName].contains(where: { manager.fileExists(atPath: folder.appendingPathComponent($0).path) }) {
            try setAside(folder)
        }
        try adopt(ClipFile((url, key.create())))
    }

    private func adopt(_ file: ClipFile) throws {
        do {
            // WHY: Everything is read before anything is kept. A file that fails halfway leaves no clips behind in the new store.
            let loaded = try file.load(), owned = try file.copies()
            folders = loaded.categories
            loaded.rows.forEach(put)
            nextID = (loaded.rows.map(\.id).max() ?? 0) + 1
            for copy in owned { copies[copy.clip, default: [:]][copy.copy] = copy.bytes }
            // WHY: A crash between copying a file and noting it leaves a copy without an owner.
            copiesOnDisk = Set(copyFolder.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) } ?? [])
            self.file = file
        } catch {
            file.close()
            throw error
        }
    }

    // WHY: The key goes along with its files. Someone may still find the right key, or repair the file, and then needs both.
    private func setAside(_ folder: URL) throws {
        let manager = FileManager.default
        let shelf = folder.appendingPathComponent("Unreadable \(Date.now.formatted(.iso8601.timeSeparator(.omitted))) \(UUID().uuidString.prefix(4))", isDirectory: true)
        try manager.createDirectory(at: shelf, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // WHY: The main file goes last. If this stops halfway, the next launch finds it and tries again.
        for name in [Self.keyName, Self.fileName + "-wal", Self.fileName + "-shm", ClipFiles.folderName, Self.fileName] {
            let old = folder.appendingPathComponent(name)
            if manager.fileExists(atPath: old.path) { try manager.moveItem(at: old, to: shelf.appendingPathComponent(name)) }
        }
        issue = .setAside(shelf)
    }

    private var keepsHistoryOnDisk: Bool { retention.isOnDisk && file != nil }

    private func belongsOnDisk(_ clip: StoredClip) -> Bool { clip.clip.isInLibrary || (keepsHistoryOnDisk && !clip.clip.isSensitive) }

    // WHY: The one place that writes. The file changes first, in one transaction, and memory follows only when that worked.
    private func commit(_ change: Change) throws {
        var arriving: [Clip.ID: ClipContent] = [:], leaving = change.deleted
        func apply(_ db: Database?) throws {
            if let categories = change.categories { try db?.save(categories) }
            for clip in change.clips {
                let content = change.contents[clip.id] ?? contents[clip.id]
                if belongsOnDisk(clip) {
                    guard let db else { throw ClipStoreError.libraryUnavailable }
                    if let content { try db.insert(clip, content) } else { try clip.update(db) }
                    leaving.append(clip.id)
                } else {
                    guard var content = try content ?? db.flatMap({ try ClipContent.fetch($0, clip.id) }) else { throw ClipStoreError.notFound }
                    // WHY: What may not stay on the disk takes its file copies along.
                    for index in content.files.indices { (content.files[index].copy, content.files[index].copyBytes) = (nil, 0) }
                    arriving[clip.id] = content
                    try db?.delete([clip.id])
                }
            }
            try db?.delete(change.deleted)
            if let categories = change.categories {
                guard let db else { throw ClipStoreError.libraryUnavailable }
                let kept = Set(categories.map(\.id))
                try db.deleteCategories(folders.map(\.id).filter { !kept.contains($0) })
            }
        }
        if let file { try file.write(apply) } else { try apply(nil) }
        for id in leaving { contents[id] = nil }
        contents.merge(arriving) { _, new in new }
        for (id, content) in change.contents.merging(arriving, uniquingKeysWith: { $1 }) { noteCopies(content.files, of: id) }
        for id in change.deleted { forget(id) }
        change.clips.forEach(put)
        if let categories = change.categories { folders = categories }
    }

    private var history: [StoredClip] { clips.values.lazy.map(\.value).filter { !$0.clip.isInLibrary } }
    private var library: [StoredClip] { clips.values.lazy.map(\.value).filter(\.clip.isInLibrary) }

    private func put(_ clip: StoredClip) {
        forget(clip.id)
        clips[clip.id] = Kept(clip)
        expiring[clip.id] = clip.clip.expiresAt
        twins[clip.fingerprint, default: []].insert(clip.id)
    }

    private func forget(_ id: Clip.ID) {
        guard let old = clips.removeValue(forKey: id)?.value else { return }
        expiring[id] = nil
        twins[old.fingerprint]?.remove(id)
        if twins[old.fingerprint]?.isEmpty == true { twins[old.fingerprint] = nil }
    }

    // WHY: The same text may sit in the history and in several categories. The history's own entry is the one a repeat copy moves to the top.
    private func twin(of fingerprint: Data) -> StoredClip? {
        let found = (twins[fingerprint] ?? []).compactMap { clips[$0]?.value }
        return found.first { !$0.clip.isInLibrary } ?? found.min { $0.id < $1.id }
    }

    private func newID() -> Clip.ID {
        defer { nextID += 1 }
        return nextID
    }

    private nonisolated var copyFolder: URL? {
        guard case .folder(let folder, _) = place else { return nil }
        return folder.appendingPathComponent(ClipFiles.folderName, isDirectory: true)
    }

    private func noteCopies(_ files: [ClipFileTrace], of id: Clip.ID) {
        let own: [String: Int] = files.reduce(into: [:]) { own, file in if let copy = file.copy { own[copy] = file.copyBytes } }
        copies[id] = own.isEmpty ? nil : own
    }

    // WHY: False when a copy that belongs to nobody is still on the disk.
    @discardableResult private func dropCopies() -> Bool {
        guard !copiesOnDisk.isEmpty, file != nil, let copyFolder else { return true }
        // WHY: A removed clip can still come back with undo, and then needs its copy.
        let hidden = Set(removed.map(\.id))
        copies = copies.filter { clips[$0.key] != nil || hidden.contains($0.key) }
        let strays = copiesOnDisk.subtracting(copies.values.flatMap(\.keys))
        for name in strays {
            let url = copyFolder.appendingPathComponent(name, isDirectory: true)
            try? FileManager.default.removeItem(at: url)
            // WHY: What could not be deleted now is tried again with the next change and every hour.
            if !FileManager.default.fileExists(atPath: url.path) { copiesOnDisk.remove(name) }
        }
        return copiesOnDisk.isDisjoint(with: strays)
    }

    // WHY: Undo ends with the session. What it kept back must not wait for a next launch that may never open the store.
    public func finishRemovals() {
        guard isOpen, !removed.isEmpty, (try? commit(Change(deleted: removed.map(\.id)))) != nil else { return }
        removed = []
        dropCopies()
    }

    // WHY: Tells whether an earlier session left file copies, without opening anything.
    public nonisolated var hasCopies: Bool {
        guard let copyFolder else { return false }
        return (try? FileManager.default.contentsOfDirectory(atPath: copyFolder.path))?.isEmpty == false
    }

    // WHY: Call after a file clip was added, one clip at a time. It may take as long as the copying does, and the clip is usable meanwhile.
    public nonisolated func follow(_ clip: Clip, copyingPassingFiles: Bool) async {
        guard let (old, room) = await rules(for: clip) else { return }
        // WHY: Copying something again is only a use of a library item, and the bytes the owner saved stay. What counts is where it was when it was
        // copied. A history clip saved since then may carry the copy of an older file.
        await setFiles(await ClipFiles.trace(clip.fileURLs, old: old, keepsOld: clip.isInLibrary, folder: copyFolder, room: copyingPassingFiles ? room : nil), of: clip)
    }

    // WHY: A removed clip counts, because undo may bring it back.
    private func owner(_ traced: Clip) -> StoredClip? {
        let clip = clips[traced.id]?.value ?? removed.first { $0.id == traced.id }
        return clip?.fingerprint == traced.contentID ? clip : nil
    }

    private func rules(for traced: Clip) -> (old: [ClipFileTrace], room: ClipFiles.Room?)? {
        open()
        guard let clip = owner(traced) else { return nil }
        let old = contents[clip.id]?.files ?? (try? file?.files(of: clip.id)) ?? []
        guard file != nil, belongsOnDisk(clip), let copyFolder else { return (old, nil) }
        // WHY: Counted before anything is copied. Copies of older history clips can make room, the others cannot.
        let fixed = copies.reduce(0) { $1.key == clip.id || clips[$1.key]?.value.clip.isInLibrary == false ? $0 : $0 + $1.value.values.reduce(0, +) }
        let room = ClipFiles.Room(folder: copyFolder, perFile: limits.fileBytes, total: limits.allFileBytes - fixed)
        return (old, room)
    }

    private func setFiles(_ found: [ClipFileTrace], of traced: Clip) {
        copiesOnDisk.formUnion(found.compactMap(\.copy))
        defer { dropCopies() }
        guard let clip = owner(traced) else { return }
        var files = found
        let victims = belongsOnDisk(clip) && file != nil ? victims(for: files.reduce(0) { $0 + $1.copyBytes }, sparing: clip.id) : nil
        if victims == nil { files = files.map { ClipFileTrace(bookmark: $0.bookmark) } }
        if contents[clip.id] != nil { contents[clip.id]?.files = files } else {
            // WHY: One transaction. A full disk must not cost the older clips their copies.
            let isWritten: Void? = try? file?.write { db in
                for id in victims ?? [] { try db.dropCopies(of: id) }
                try db.setFiles(files, of: clip.id)
            }
            guard isWritten != nil else { return }
        }
        for id in victims ?? [] { copies[id] = nil }
        noteCopies(files, of: clip.id)
        listeners.yield()
    }

    // WHY: Old history gives up its copies first. The library keeps its own. Nil when there is no room even then, and nobody loses anything.
    private func victims(for bytes: Int, sparing id: Clip.ID) -> Set<Clip.ID>? {
        guard bytes > 0 else { return [] }
        var total = copies.reduce(0) { $1.key == id ? $0 : $0 + $1.value.values.reduce(0, +) }, victims: Set<Clip.ID> = []
        let old = copies.keys.compactMap { clips[$0]?.value.clip }.filter { $0.id != id && !$0.isInLibrary }.sorted { $0.usedAt < $1.usedAt }
        for clip in old where total + bytes > limits.allFileBytes {
            victims.insert(clip.id)
            total -= copies[clip.id]?.values.reduce(0, +) ?? 0
        }
        return total + bytes <= limits.allFileBytes ? victims : nil
    }

    public nonisolated func files(of id: Clip.ID) async -> [ClipFilePlace] {
        let (urls, traces) = await traces(of: id)
        return await ClipFiles.find(urls, traces, copies: copyFolder)
    }

    private func traces(of id: Clip.ID) -> ([URL], [ClipFileTrace]) {
        open()
        guard let clip = clips[id]?.value.clip, clip.kind == .file else { return ([], []) }
        return (clip.fileURLs, contents[id]?.files ?? (try? file?.files(of: id)) ?? [])
    }

    private func changed() {
        dropCopies()
        scheduleExpiry()
        listeners.yield()
    }

    // WHY: Secrets go on time even when nobody opens the panel or calls purgeExpired.
    private func scheduleExpiry() {
        let next = (Array(expiring.values) + removed.compactMap(\.clip.expiresAt)).min()
        guard next != expiry?.date else { return }
        expiry?.task.cancel()
        expiry = next.map { date in
            (date, Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0.05, date.timeIntervalSinceNow)))
                if !Task.isCancelled { await self?.expire() }
            })
        }
    }

    private func expire() {
        expiry = nil
        _ = try? trim(at: .now)
        changed()
    }

    public func purgeExpired(at date: Date) throws {
        open()
        if date.timeIntervalSince(removedAt) >= Self.undoLifetime { finishRemovals() }
        if try trim(at: date) { changed() } else { dropCopies() }
    }

    // WHY: How many clips choosing this deletes, by the same clock `trim` uses. Nobody else knows when a clip came back from the library.
    public func expiring(under retention: ClipRetention, at date: Date) -> Int {
        open()
        guard let days = retention.days else { return history.count }
        let cutoff = date.addingTimeInterval(-Double(days) * 86_400)
        return history.count { $0.agesFrom <= cutoff }
    }

    // WHY: Applies age and size limits to the history. The library has neither.
    @discardableResult private func trim(at date: Date) throws -> Bool {
        // WHY: Secrets live in memory only, so they go first and without the file. A full disk must not keep a password alive.
        let secrets = expiring.filter { $0.value <= date }.map(\.key) + removed.filter { $0.clip.expiresAt.map { $0 <= date } == true }.map(\.id)
        for id in secrets {
            forget(id)
            contents[id] = nil
        }
        removed.removeAll { secrets.contains($0.id) }
        let cutoff = retention.days.map { date.addingTimeInterval(-Double($0) * 86_400) } ?? .distantPast
        var gone: [Clip.ID] = [], kept: [(agesFrom: TimeInterval, usedAt: TimeInterval, id: Clip.ID, bytes: Int)] = [], bytes = 0
        for clip in clips.values where !clip.value.clip.isInLibrary {
            if clip.value.agesFrom <= cutoff { gone.append(clip.value.id) } else {
                kept.append((clip.value.agesFrom.timeIntervalSinceReferenceDate, clip.value.clip.usedAt.timeIntervalSinceReferenceDate, clip.value.id, clip.value.storedBytes))
                bytes += clip.value.storedBytes
            }
        }
        let room = keepsHistoryOnDisk ? limits.diskBytes : limits.memoryBytes
        if kept.count > limits.clips || bytes > room {
            kept.sort { ($0.agesFrom, $0.usedAt, $0.id) < ($1.agesFrom, $1.usedAt, $1.id) }
            var count = kept.count
            for clip in kept {
                guard count > limits.clips || bytes > room else { break }
                gone.append(clip.id)
                count -= 1
                bytes -= clip.bytes
            }
        }
        guard !gone.isEmpty else { return !secrets.isEmpty }
        try commit(Change(deleted: gone))
        return true
    }

    @discardableResult public func add(_ capture: ClipCapture) throws -> Clip? {
        open()
        guard !capture.isEmpty, capture.byteCount <= limits.clipBytes else { return nil }
        let twin = twin(of: capture.fingerprint)
        if var twin, twin.clip.isInLibrary {
            // WHY: The owner arranged this item, so copying the same text again only counts as a use.
            twin.clip.usedAt = max(twin.clip.usedAt, capture.date)
            try commit(Change(clips: [twin]))
            changed()
            return twin.clip
        }
        // WHY: The newest copy wins, formats included, so pasting the top clip equals pasting the clipboard.
        var content = ClipContent(capture)
        var clip = StoredClip(id: twin?.id ?? newID(), capture, content)
        if let twin {
            if capture.kind == .file { content.files = traces(of: twin.id).1 }
            clip.clip.createdAt = twin.clip.createdAt
            clip.clip.usedAt = max(twin.clip.usedAt, capture.date)
            clip.agesFrom = max(twin.agesFrom, capture.date)
            clip.clip.title = twin.clip.title
            // WHY: The same image has the same words, so nothing reads it a second time.
            clip.isRead = twin.isRead
            clip.clip.hasRecognizedText = twin.clip.hasRecognizedText
            if twin.isRead {
                content.recognized = try storedText(of: twin.id)?.recognized
                clip.search = StoredClip.searchable(content.text, recognized: content.recognized)
            }
        }
        try commit(Change(clips: [clip], contents: [clip.id: content]))
        // WHY: The clip is saved at this point. A failed sweep comes round again with the next copy.
        _ = try? trim(at: capture.date)
        changed()
        return clip.clip
    }

    private func edit(_ ids: [Clip.ID], _ change: (inout StoredClip) -> Void) throws {
        open()
        let edited = ids.compactMap { clips[$0]?.value }.map { clip in
            var clip = clip
            change(&clip)
            return clip
        }
        guard !edited.isEmpty else { return }
        try commit(Change(clips: edited))
        changed()
    }

    public func markUsed(_ ids: [Clip.ID], at date: Date) throws {
        try edit(ids) { clip in
            clip.clip.usedAt = date
            clip.agesFrom = date
        }
    }

    public func rename(_ id: Clip.ID, to title: String?) throws { try edit([id]) { $0.clip.title = Self.cleaned(title) } }

    public func setCategory(_ category: ClipCategory.ID?, _ ids: [Clip.ID]) throws {
        open()
        try check(category)
        var end = endOfLibrary
        try edit(ids) { Self.file(&$0, in: category, at: &end) }
    }

    private static func file(_ clip: inout StoredClip, in category: ClipCategory.ID?, at end: inout Int) {
        if category == nil, clip.clip.isInLibrary { clip.agesFrom = .now }
        if category != nil, !clip.clip.isInLibrary {
            clip.position = end
            end += 1
        }
        clip.clip.categoryID = category
        if category != nil { clip.clip.expiresAt = nil }
    }

    private static func cleaned(_ title: String?) -> String? {
        title.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    private var endOfLibrary: Int { (library.map(\.position).max() ?? -1) + 1 }

    private func check(_ category: ClipCategory.ID?) throws {
        guard let category else { return }
        guard file != nil else { throw ClipStoreError.libraryUnavailable }
        guard folders.contains(where: { $0.id == category }) else { throw ClipStoreError.unknownCategory }
    }

    @discardableResult
    public func write(_ text: String, title: String?, category: ClipCategory.ID, replacing id: Clip.ID?) throws -> Clip {
        open()
        try check(category)
        var end = endOfLibrary
        let old = try id.map { id in
            guard let clip = clips[id]?.value else { throw ClipStoreError.notFound }
            return clip
        }
        var clip: StoredClip, content: ClipContent?
        if let old, try (self.text(of: old.id) ?? "") == text {
            // WHY: Only the title or category changed, so an image stays an image and formatted text keeps its formats.
            clip = old
            if clip.clip.title != Self.cleaned(title) { clip.clip.editedAt = .now }
        } else {
            let capture = ClipCapture(typed: text, date: .now), fresh = ClipContent(capture)
            clip = StoredClip(id: old?.id ?? newID(), capture, fresh)
            content = fresh
            clip.clip.editedAt = .now
            if let old {
                clip.clip.createdAt = old.clip.createdAt
                clip.clip.usedAt = old.clip.usedAt
                clip.clip.source = old.clip.source
                clip.clip.categoryID = old.clip.categoryID
                clip.position = old.position
            }
        }
        clip.clip.title = Self.cleaned(title)
        Self.file(&clip, in: category, at: &end)
        try commit(Change(clips: [clip], contents: content.map { [clip.id: $0] } ?? [:]))
        changed()
        return clip.clip
    }

    @discardableResult
    public func restore(_ item: ClipArchive.Item, to id: Clip.ID) throws -> Clip {
        open()
        guard let now = clips[id]?.value else { throw ClipStoreError.notFound }
        let capture = ClipCapture(item, date: now.clip.createdAt), content = ClipContent(capture)
        var clip = StoredClip(id: id, capture, content)
        clip.clip.title = Self.cleaned(item.title)
        clip.clip.createdAt = now.clip.createdAt
        clip.clip.editedAt = item.editedAt
        clip.clip.usedAt = now.clip.usedAt
        clip.clip.source = now.clip.source
        clip.clip.categoryID = now.clip.categoryID
        clip.position = now.position
        clip.agesFrom = now.agesFrom
        try commit(Change(clips: [clip], contents: [id: content]))
        changed()
        return clip.clip
    }

    public func move(_ id: Clip.ID, before other: Clip.ID?) throws {
        open()
        guard id != other, let clip = clips[id]?.value, clip.clip.isInLibrary else { return }
        var order = library.filter { $0.id != id }.sorted { $0.position < $1.position }
        order.insert(clip, at: other.flatMap { other in order.firstIndex { $0.id == other } } ?? order.count)
        let moved = order.enumerated().compactMap { index, clip -> StoredClip? in
            guard clip.position != index else { return nil }
            var clip = clip
            clip.position = index
            return clip
        }
        guard !moved.isEmpty else { return }
        try commit(Change(clips: moved))
        changed()
    }

    public func categories() -> [ClipCategory] {
        open()
        return folders
    }

    public func setCategories(_ categories: [ClipCategory], movingOrphansTo fallback: ClipCategory.ID?) throws {
        open()
        let kept = Set(categories.map(\.id))
        guard kept.count == categories.count, fallback.map(kept.contains) ?? true else { throw ClipStoreError.unknownCategory }
        var end = endOfLibrary
        let orphans = library.filter { !kept.contains($0.clip.categoryID!) }.map { orphan in
            var orphan = orphan
            Self.file(&orphan, in: fallback, at: &end)
            return orphan
        }
        try commit(Change(clips: orphans, categories: categories))
        // WHY: Undo must not bring a private item back into the open history because its category went meanwhile.
        for index in removed.indices {
            guard let old = removed[index].clip.categoryID, !kept.contains(old) else { continue }
            Self.file(&removed[index], in: fallback, at: &end)
        }
        changed()
    }

    public func remove(_ ids: [Clip.ID]) throws {
        open()
        let gone = Set(ids).compactMap { clips[$0]?.value }
        guard !gone.isEmpty else { return }
        let old = removed.map(\.id)
        // WHY: Removed clips stay in the file, only marked, so undoing the removal of large images needs no memory.
        try file?.write { db in
            try db.delete(old)
            try db.hide(gone.map(\.id))
        }
        for id in old { contents[id] = nil }
        for clip in gone { forget(clip.id) }
        removed = gone
        removedAt = .now
        changed()
    }

    @discardableResult public func undoRemoval() throws -> [Clip.ID] {
        open()
        guard !removed.isEmpty else { return [] }
        var change = Change()
        for var clip in removed {
            if let category = clip.clip.categoryID, !folders.contains(where: { $0.id == category }) {
                clip.clip.categoryID = nil
                clip.agesFrom = .now
            }
            // WHY: The same text may have been copied again meanwhile. The restored clip takes that copy's place instead of standing next to it.
            if let copy = twin(of: clip.fingerprint), !copy.clip.isInLibrary {
                clip.clip.usedAt = max(clip.clip.usedAt, copy.clip.usedAt)
                clip.agesFrom = max(clip.agesFrom, copy.agesFrom)
                change.deleted.append(copy.id)
            }
            change.clips.append(clip)
        }
        try commit(change)
        removed = []
        changed()
        return change.clips.map(\.id)
    }

    public func clearHistory() throws {
        open()
        let shown = history.map(\.id), hidden = removed.filter { !$0.clip.isInLibrary }.map(\.id)
        try commit(Change(deleted: shown + hidden))
        removed.removeAll { hidden.contains($0.id) }
        try file?.compact()
        changed()
        guard dropCopies() else { throw ClipStoreError.copiesRemain }
    }

    public func setRetention(_ retention: ClipRetention) throws {
        open()
        guard retention != self.retention else { return }
        let old = self.retention
        self.retention = retention
        do {
            // WHY: Sweep first. Memory has less room than the disk, so moving everything there could need a gigabyte.
            try trim(at: .now)
            if old.isOnDisk != retention.isOnDisk, file != nil {
                let hidden = removed.filter { !$0.clip.isInLibrary }.map(\.id)
                try commit(Change(clips: history, deleted: hidden))
                removed.removeAll { hidden.contains($0.id) }
                try file?.compact()
            }
        } catch {
            self.retention = old
            throw error
        }
        changed()
        guard dropCopies() else { throw ClipStoreError.copiesRemain }
    }

    public func clips(matching query: ClipQuery) -> [Clip] {
        open()
        let words = query.text.split(whereSeparator: \.isWhitespace).map { StoredClip.fold(String($0)) }
        var found: [(isTitled: Bool, usedAt: TimeInterval, id: Clip.ID)] = []
        for (id, kept) in clips {
            let category = kept.value.clip.categoryID
            let isInScope = switch query.scope {
            case .everything: true
            case .history: category == nil
            case .library: category != nil
            case .category(let wanted): category == wanted
            }
            guard isInScope, query.kind == nil || kept.value.clip.kind == query.kind, words.allSatisfy({ kept.value.has($0) }) else { continue }
            let isTitled = !words.isEmpty && category != nil && words.allSatisfy { kept.value.hasInTitle($0) }
            found.append((isTitled, kept.value.clip.usedAt.timeIntervalSinceReferenceDate, id))
        }
        switch query.order {
        case .recent: found.sort { $0.isTitled != $1.isTitled ? $0.isTitled : ($0.usedAt, $0.id) > ($1.usedAt, $1.id) }
        case .manual, .title:
            let names = query.order == .manual ? [:] : Dictionary(uniqueKeysWithValues: found.map { ($0.id, clips[$0.id]!.value.clip.title ?? clips[$0.id]!.value.clip.preview) })
            found.sort { left, right in
                if left.isTitled != right.isTitled { return left.isTitled }
                guard query.order == .title else { return (clips[left.id]!.value.position, left.id) < (clips[right.id]!.value.position, right.id) }
                let order = names[left.id]!.localizedStandardCompare(names[right.id]!)
                return order == .orderedSame ? left.id < right.id : order == .orderedAscending
            }
        }
        return found.prefix(max(0, query.limit)).map { clips[$0.id]!.value.clip }
    }

    public func clip(_ id: Clip.ID) -> Clip? {
        open()
        return clips[id]?.value.clip
    }

    private func content(of id: Clip.ID) throws -> ClipContent {
        open()
        guard clips[id] != nil, let content = try contents[id] ?? file?.content(of: id) else { throw ClipStoreError.notFound }
        return content
    }

    private func storedText(of id: Clip.ID) throws -> (own: String, recognized: String?)? {
        guard clips[id] != nil else { return nil }
        return try contents[id].map { ($0.text, $0.recognized) } ?? file?.text(of: id)
    }

    public func payload(of id: Clip.ID) throws -> [PasteboardItemSnapshot] { try content(of: id).items() }

    public func text(of id: Clip.ID) throws -> String? {
        open()
        guard let text = try storedText(of: id) else { return nil }
        return [text.own, text.recognized ?? ""].first { !$0.isEmpty }
    }

    public func thumbnail(of id: Clip.ID) -> Data? {
        open()
        guard clips[id]?.value.clip.kind == .image else { return nil }
        if let ready = contents[id]?.thumbnail ?? (try? file?.thumbnail(of: id)) { return ready }
        // WHY: Made when first shown, so copying a large image stays quick.
        guard let parts = try? content(of: id).parts,
              let data = parts.lazy.filter({ ClipImage.isImage($0.type) }).compactMap({ (try? $0.unpacked()).flatMap(ClipImage.thumbnail) }).first else { return nil }
        if contents[id] != nil { contents[id]?.thumbnail = data } else { try? file?.setThumbnail(data, of: id) }
        return data
    }

    public func imagesAwaitingText(limit: Int) -> [Clip] {
        open()
        let waiting = clips.values.lazy.map(\.value).filter { $0.clip.kind == .image && !$0.isRead }.sorted { $0.clip.usedAt > $1.clip.usedAt }
        return waiting.prefix(max(0, limit)).map(\.clip)
    }

    public func setRecognizedText(_ text: String, for read: Clip) throws {
        open()
        let id = read.id
        guard var clip = clips[id]?.value, clip.fingerprint == read.contentID, let own = try storedText(of: id)?.own else { return }
        clip.isRead = true
        clip.clip.hasRecognizedText = !text.isEmpty
        clip.search = StoredClip.searchable(own, recognized: text)
        if contents[id] != nil { contents[id]?.recognized = text } else {
            // WHY: Not through commit, which would write the whole image again.
            try file?.write { db in
                try clip.update(db)
                try db.setRecognizedText(text, of: id)
            }
        }
        put(clip)
        changed()
    }

    public func usage() -> ClipUsage {
        open()
        let library = clips.values.count { $0.value.clip.isInLibrary }
        return ClipUsage(history: clips.count - library, library: library,
                         bytes: clips.values.reduce(0) { $0 + $1.value.storedBytes } + copies.values.reduce(0) { $0 + $1.values.reduce(0, +) })
    }

    public func archive(of scope: ClipQuery.Scope) throws -> ClipArchive {
        open()
        let folders = switch scope {
        case .everything, .library: folders
        case .history: [ClipCategory]()
        case .category(let id): folders.filter { $0.id == id }
        }
        let names = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0.name) })
        let library = scope == .history ? [] : clips(matching: ClipQuery(scope: scope == .everything ? .library : scope, order: .manual, limit: .max))
        let history = scope == .everything || scope == .history ? clips(matching: ClipQuery(scope: .history, limit: .max)) : []
        // WHY: An archive becomes a file. A likely secret never reaches the disk unless the owner filed it.
        return ClipArchive(categories: folders, items: try (library + history).filter { !$0.isSensitive }.map { clip in
            let content = try content(of: clip.id)
            var item = ClipArchive.Item(title: clip.title, text: content.text, category: clip.categoryID.flatMap { names[$0] }, kind: clip.kind)
            item.createdAt = clip.createdAt
            item.editedAt = clip.editedAt
            if !content.parts.isEmpty { item.items = try content.items() }
            return item
        })
    }

    private struct Import {
        struct Entry {
            var capture: ClipCapture
            var item: ClipArchive.Item
            var category: ClipCategory.ID?
            var replaced: Clip.ID?
        }

        var plan = ClipImportPlan()
        var categories: [ClipCategory]
        var destinations: [ClipCategory?] = []
        var entries: [Entry] = []
    }

    // WHY: The preview and the import share this, so what the owner sees first is what happens.
    private func plan(_ archive: ClipArchive, _ policy: ClipDuplicatePolicy) -> Import {
        struct Spot: Hashable {
            var key: Data
            var category: ClipCategory.ID?
        }
        func name(_ text: String) -> Data { Data(StoredClip.fold(text.trimmingCharacters(in: .whitespacesAndNewlines))) }

        var work = Import(categories: folders)
        // WHY: Names that differ only in case or spaces count as one. When one of them is private, everything of that name goes there.
        var ids = Dictionary((folders.filter(\.isPrivate) + folders.filter { !$0.isPrivate }).map { (name($0.name), $0.id) }) { first, _ in first }
        let used = Set(folders.map(\.id)), closed = Set(archive.categories.filter(\.isPrivate).map { name($0.name) })
        for category in archive.categories + archive.items.compactMap(\.category).map({ ClipCategory(name: $0) }) where !name(category.name).isEmpty {
            guard category.isPrivate || !closed.contains(name(category.name)) else { continue }
            var title = category.name
            if let known = work.categories.first(where: { $0.id == ids[name(title)] }) {
                guard category.isPrivate, !known.isPrivate else { continue }
                // WHY: Private items must not land in an open category that happens to have the same name. They get a private one next to it, and a second import finds it again.
                var number = 2
                while let taken = work.categories.first(where: { name($0.name) == name("\(category.name) \(number)") }), !taken.isPrivate { number += 1 }
                title = "\(category.name) \(number)"
                if let own = work.categories.first(where: { name($0.name) == name(title) }) {
                    ids[name(category.name)] = own.id
                    continue
                }
            }
            let isTaken = used.contains(category.id) || work.categories.contains { $0.id == category.id }
            let new = ClipCategory(id: isTaken ? UUID() : category.id, name: title, symbol: category.symbol, tint: category.tint, isPrivate: category.isPrivate)
            work.categories.append(new)
            work.plan.newCategories.append(new.name)
            ids[name(category.name)] = new.id
        }
        // WHY: An item that is only a title has no text to compare, so its title stands in.
        func key(_ fingerprint: Data, isEmpty: Bool, title: Data) -> Data { isEmpty ? Data("title\n".utf8) + title : fingerprint }
        func spot(of clip: StoredClip) -> Spot {
            Spot(key: key(clip.fingerprint, isEmpty: clip.clip.kind == .text && clip.clip.characterCount == 0, title: Data(clip.title)), category: clip.clip.categoryID)
        }
        var stored = Dictionary(clips.values.map { (spot(of: $0.value), 1) }, uniquingKeysWith: +)
        // WHY: Holds only what was there before. Two items with one title in the same file are two items, and neither may replace the other.
        var titles: [Spot: Clip.ID] = [:]
        for clip in clips.values.map(\.value).sorted(by: { $0.id > $1.id }) where !clip.title.isEmpty { titles[Spot(key: Data(clip.title), category: clip.clip.categoryID)] = clip.id }
        let now = Date.now
        var incoming: [(entry: Import.Entry, spot: Spot, title: Spot)] = []
        for (index, item) in archive.items.enumerated() {
            // WHY: Items without a date keep the order of the file.
            let capture = ClipCapture(item, date: now.addingTimeInterval(-Double(index) / 1_000))
            let category = item.category.flatMap { ids[name($0)] }
            work.destinations.append(category.flatMap { id in work.categories.first { $0.id == id } })
            let title = Spot(key: name(item.title ?? ""), category: category), isEmpty = capture.isEmpty
            guard !isEmpty || (category != nil && !title.key.isEmpty), category != nil || capture.byteCount <= limits.clipBytes else { continue }
            incoming.append((Import.Entry(capture: capture, item: item, category: category),
                             Spot(key: key(capture.fingerprint, isEmpty: isEmpty, title: title.key), category: category), title))
        }
        // WHY: A replaced text is gone afterwards. An item in the file that holds the same text is then its only copy, not a duplicate,
        // so all replacements are known before anything is skipped. Each round can free another text.
        var texts: Set<Spot> = [], isSettled = policy != .replaceSameTitle
        while !isSettled {
            isSettled = true
            for index in incoming.indices where incoming[index].entry.replaced == nil && !incoming[index].title.key.isEmpty {
                let own = incoming[index].spot, title = incoming[index].title
                guard stored[own, default: 0] == 0, !texts.contains(own), let old = titles[title], let value = clips[old]?.value else { continue }
                incoming[index].entry.replaced = old
                titles[title] = nil
                stored[spot(of: value), default: 0] -= 1
                texts.insert(own)
                isSettled = false
            }
        }
        for (entry, own, title) in incoming {
            if entry.replaced != nil {
                work.plan.sameTitle += 1
            } else if stored[own, default: 0] > 0 || !texts.insert(own).inserted {
                work.plan.duplicates += 1
                if policy != .keepBoth { continue }
            } else if policy != .replaceSameTitle, !title.key.isEmpty, titles[title] != nil {
                work.plan.sameTitle += 1
            }
            if entry.replaced == nil { work.plan.added += 1 }
            work.entries.append(entry)
        }
        return work
    }

    private func preview(_ work: Import) -> ClipImportPreview {
        let replaced = work.entries.compactMap(\.replaced).compactMap { id in clips[id].map { (id, $0.value.fingerprint) } }
        return ClipImportPreview(plan: work.plan, destinations: work.destinations, categories: folders, replaced: Dictionary(uniqueKeysWithValues: replaced))
    }

    public func preview(_ archive: ClipArchive, duplicates: ClipDuplicatePolicy) -> ClipImportPreview {
        open()
        return preview(plan(archive, duplicates))
    }

    @discardableResult public func merge(_ archive: ClipArchive, duplicates: ClipDuplicatePolicy, as shown: ClipImportPreview?) throws -> ClipImportPlan {
        open()
        let work = plan(archive, duplicates)
        if let shown, !shown.isStill(preview(work)) { throw ClipStoreError.changedSincePreview }
        guard !work.entries.isEmpty || !work.plan.newCategories.isEmpty else { return work.plan }
        var change = Change(categories: work.plan.newCategories.isEmpty ? nil : work.categories), end = endOfLibrary
        let now = Date.now
        for entry in work.entries {
            let content = ClipContent(entry.capture), old = entry.replaced.flatMap { clips[$0]?.value }
            var clip = StoredClip(id: old?.id ?? newID(), entry.capture, content)
            clip.clip.title = Self.cleaned(entry.item.title)
            clip.clip.editedAt = entry.item.editedAt
            clip.agesFrom = now
            if let old {
                clip.clip.createdAt = old.clip.createdAt
                clip.clip.usedAt = old.clip.usedAt
                clip.clip.categoryID = old.clip.categoryID
                clip.position = old.position
                clip.clip.editedAt = entry.item.editedAt ?? now
            }
            Self.file(&clip, in: entry.category, at: &end)
            change.clips.append(clip)
            change.contents[clip.id] = content
        }
        try commit(change)
        _ = try? trim(at: now)
        changed()
        return work.plan
    }
}

private extension DatabaseError {
    // WHY: Only these two mean the contents cannot be read. A full disk, a lock or a read error may pass, and then nothing may be moved.
    var isUnreadable: Bool { resultCode == .SQLITE_NOTADB || resultCode == .SQLITE_CORRUPT }
}

private final class Listeners: Sendable {
    private let all = Mutex<[UUID: AsyncStream<Void>.Continuation]>([:])

    func stream() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        all.withLock { $0[id] = continuation }
        continuation.onTermination = { [weak self] _ in _ = self?.all.withLock { $0.removeValue(forKey: id) } }
        return stream
    }

    func yield() { for listener in all.withLock({ Array($0.values) }) { listener.yield() } }

    deinit { for listener in all.withLock({ Array($0.values) }) { listener.finish() } }
}
