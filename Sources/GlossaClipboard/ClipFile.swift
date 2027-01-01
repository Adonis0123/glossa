import Foundation
import GlossaCore
import GRDB

// WHY: The encrypted database file. It holds the library and a history that outlives a quit. SQL stays in here.
final class ClipFile {
    struct Newer: Error {}

    private let queue: DatabaseQueue

    // WHY: No file means a private database in memory, for previews and tests.
    init(_ file: (url: URL, key: Data)?) throws {
        var configuration = Configuration()
        // WHY: SQL and values may hold what the user copied. They must not reach an error message or a log.
        configuration.publicStatementArguments = false
        guard let file else {
            queue = try DatabaseQueue(configuration: configuration)
            try Self.migrator.migrate(queue)
            return
        }
        // WHY: SQLite gives its side files the mode of the main file, so the main file must be private before SQLite sees it.
        let descriptor = Darwin.open(file.url.path, O_RDWR | O_CREAT, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        fchmod(descriptor, 0o600)
        Darwin.close(descriptor)
        // WHY: SQLCipher takes the raw key in this form and skips its slow password derivation.
        let key = "x'" + file.key.map { String(format: "%02x", $0) }.joined() + "'"
        configuration.busyMode = .timeout(2)
        configuration.prepareDatabase { db in
            try db.usePassphrase(key)
            // WHY: Rows live in memory, so a second Glossa writing the same file would corrupt what this one believes.
            try db.execute(sql: "PRAGMA locking_mode = EXCLUSIVE")
            // WHY: One large copy must not leave the log large.
            try db.execute(sql: "PRAGMA journal_size_limit = 4194304")
            guard try !Self.migrator.hasBeenSuperseded(db) else { throw Newer() }
            // WHY: Deleting a screenshot must give its space back. Only a new file takes this setting, and asking again would write to an old one.
            if try Int.fetchOne(db, sql: "PRAGMA page_count") == 0 { try db.execute(sql: "PRAGMA auto_vacuum = FULL") }
            // WHY: Set here and not through Configuration.journalMode, which writes to the file on every open, even to one from a newer version.
            try db.execute(sql: "PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL")
        }
        queue = try DatabaseQueue(path: file.url.path, configuration: configuration)
        do {
            try Self.migrator.migrate(queue)
        } catch {
            try? queue.close()
            throw error
        }
    }

    // WHY: Released versions keep their steps forever. A change to the tables is a new step below.
    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("1") { db in
            try db.execute(sql: """
                CREATE TABLE category (
                    id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, symbol TEXT NOT NULL, tint TEXT NOT NULL,
                    isPrivate INTEGER NOT NULL, position INTEGER NOT NULL
                );
                CREATE TABLE clip (
                    id INTEGER PRIMARY KEY, kind TEXT NOT NULL, preview TEXT NOT NULL, title TEXT, files TEXT, width INTEGER, height INTEGER,
                    hasFormatting INTEGER NOT NULL, characterCount INTEGER NOT NULL, byteCount INTEGER NOT NULL, appID TEXT, appName TEXT,
                    createdAt DOUBLE NOT NULL, usedAt DOUBLE NOT NULL, agesFrom DOUBLE NOT NULL, editedAt DOUBLE,
                    category TEXT REFERENCES category(id), position INTEGER NOT NULL, isRead INTEGER NOT NULL, hasRecognizedText INTEGER NOT NULL,
                    fingerprint BLOB NOT NULL, search BLOB NOT NULL, storedBytes INTEGER NOT NULL, isRemoved INTEGER NOT NULL
                );
                CREATE INDEX clip_category ON clip(category);
                CREATE TABLE content (clip INTEGER PRIMARY KEY REFERENCES clip(id) ON DELETE CASCADE, text TEXT NOT NULL, recognized TEXT);
                CREATE TABLE part (
                    id INTEGER PRIMARY KEY, clip INTEGER NOT NULL REFERENCES clip(id) ON DELETE CASCADE,
                    item INTEGER NOT NULL, type TEXT NOT NULL, unpackedSize INTEGER, data BLOB NOT NULL
                );
                CREATE INDEX part_clip ON part(clip);
                CREATE TABLE thumbnail (clip INTEGER PRIMARY KEY REFERENCES clip(id) ON DELETE CASCADE, data BLOB NOT NULL);
                CREATE TABLE file (
                    clip INTEGER NOT NULL REFERENCES clip(id) ON DELETE CASCADE, item INTEGER NOT NULL, bookmark BLOB, copy TEXT, copyBytes INTEGER NOT NULL,
                    PRIMARY KEY (clip, item)
                );
                """)
        }
        return migrator
    }

    func close() { try? queue.close() }

    func write(_ work: (Database) throws -> Void) throws { try queue.write(work) }

    func load() throws -> (rows: [StoredClip], categories: [ClipCategory]) {
        try queue.write { db in
            // WHY: Undo ends with the session, so what was removed before the last quit goes now.
            try db.execute(sql: "DELETE FROM clip WHERE isRemoved")
            return (try StoredClip.fetchAll(db, sql: "SELECT * FROM clip"),
                    try Row.fetchAll(db, sql: "SELECT * FROM category ORDER BY position").map(ClipCategory.init))
        }
    }

    func text(of id: Clip.ID) throws -> (own: String, recognized: String?)? {
        try queue.read { db in
            try Row.fetchOne(db, sql: "SELECT text, recognized FROM content WHERE clip = ?", arguments: [id]).map { ($0["text"], $0["recognized"]) }
        }
    }

    func content(of id: Clip.ID) throws -> ClipContent? { try queue.read { try ClipContent.fetch($0, id) } }

    func thumbnail(of id: Clip.ID) throws -> Data? {
        try queue.read { try Data.fetchOne($0, sql: "SELECT data FROM thumbnail WHERE clip = ?", arguments: [id]) }
    }

    func files(of id: Clip.ID) throws -> [ClipFileTrace] { try queue.read { try $0.files(of: id) } }

    func copies() throws -> [(clip: Clip.ID, copy: String, bytes: Int)] {
        try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT clip, copy, copyBytes FROM file WHERE copy IS NOT NULL").map { ($0["clip"], $0["copy"], $0["copyBytes"]) }
        }
    }

    func setThumbnail(_ data: Data, of id: Clip.ID) throws {
        try queue.write { try $0.execute(sql: "INSERT OR REPLACE INTO thumbnail VALUES (?, ?)", arguments: [id, data]) }
    }

    // WHY: Overwrites the log and shortens both files, so cleared clips are gone from the disk and not only from the tables.
    func compact() throws { try queue.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) } }
}

extension Database {
    func insert(_ clip: StoredClip, _ content: ClipContent) throws {
        try delete([clip.id])
        try clip.insert(self)
        try cachedStatement(sql: "INSERT INTO content VALUES (?, ?, ?)").execute(arguments: [clip.id, content.text, content.recognized])
        for part in content.parts {
            try cachedStatement(sql: "INSERT INTO part (clip, item, type, unpackedSize, data) VALUES (?, ?, ?, ?, ?)")
                .execute(arguments: [clip.id, part.item, part.type, part.unpackedSize, part.data])
        }
        if let thumbnail = content.thumbnail { try execute(sql: "INSERT INTO thumbnail VALUES (?, ?)", arguments: [clip.id, thumbnail]) }
        try setFiles(content.files, of: clip.id)
    }

    func setFiles(_ files: [ClipFileTrace], of id: Clip.ID) throws {
        try execute(sql: "DELETE FROM file WHERE clip = ?", arguments: [id])
        for (item, file) in files.enumerated() {
            try cachedStatement(sql: "INSERT INTO file VALUES (?, ?, ?, ?, ?)").execute(arguments: [id, item, file.bookmark, file.copy, file.copyBytes])
        }
    }

    func dropCopies(of id: Clip.ID) throws { try execute(sql: "UPDATE file SET copy = NULL, copyBytes = 0 WHERE clip = ?", arguments: [id]) }

    func files(of id: Clip.ID) throws -> [ClipFileTrace] {
        try Row.fetchAll(cachedStatement(sql: "SELECT bookmark, copy, copyBytes FROM file WHERE clip = ? ORDER BY item"), arguments: [id])
            .map { ClipFileTrace(bookmark: $0["bookmark"], copy: $0["copy"], copyBytes: $0["copyBytes"]) }
    }

    func delete(_ ids: [Clip.ID]) throws {
        let statement = try cachedStatement(sql: "DELETE FROM clip WHERE id = ?")
        for id in ids { try statement.execute(arguments: [id]) }
    }

    func hide(_ ids: [Clip.ID]) throws {
        let statement = try cachedStatement(sql: "UPDATE clip SET isRemoved = 1 WHERE id = ?")
        for id in ids { try statement.execute(arguments: [id]) }
    }

    func setRecognizedText(_ text: String, of id: Clip.ID) throws {
        try execute(sql: "UPDATE content SET recognized = ? WHERE clip = ?", arguments: [text, id])
    }

    func save(_ categories: [ClipCategory]) throws {
        for (position, category) in categories.enumerated() {
            try execute(sql: """
                INSERT INTO category VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET
                name = excluded.name, symbol = excluded.symbol, tint = excluded.tint, isPrivate = excluded.isPrivate, position = excluded.position
                """, arguments: [category.id.uuidString, category.name, category.symbol, category.tint.rawValue, category.isPrivate, position])
        }
    }

    // WHY: Removed items that can still be undone may point at a deleted category, so they let go of it first.
    func deleteCategories(_ ids: [ClipCategory.ID]) throws {
        for id in ids.map(\.uuidString) {
            try execute(sql: "UPDATE clip SET category = NULL WHERE category = ? AND isRemoved", arguments: [id])
            try execute(sql: "DELETE FROM category WHERE id = ?", arguments: [id])
        }
    }
}

extension ClipContent {
    static func fetch(_ db: Database, _ id: Clip.ID) throws -> ClipContent? {
        guard let row = try Row.fetchOne(db.cachedStatement(sql: "SELECT text, recognized FROM content WHERE clip = ?"), arguments: [id]) else { return nil }
        var content = ClipContent(text: row["text"])
        content.recognized = row["recognized"]
        content.parts = try Row.fetchAll(db.cachedStatement(sql: "SELECT item, type, data, unpackedSize FROM part WHERE clip = ? ORDER BY id"), arguments: [id])
            .map { Part(item: $0["item"], type: $0["type"], data: $0["data"], unpackedSize: $0["unpackedSize"]) }
        content.thumbnail = try Data.fetchOne(db.cachedStatement(sql: "SELECT data FROM thumbnail WHERE clip = ?"), arguments: [id])
        content.files = try db.files(of: id)
        return content
    }
}

extension StoredClip: FetchableRecord, PersistableRecord {
    static let databaseTableName = "clip"

    init(row: Row) {
        func date(_ column: String) -> Date? { (row[column] as Double?).map(Date.init(timeIntervalSinceReferenceDate:)) }
        var clip = Clip(id: row["id"], kind: ClipKind(rawValue: row["kind"]) ?? .text, preview: row["preview"], createdAt: date("createdAt") ?? .now)
        clip.title = row["title"]
        clip.fileURLs = (row["files"] as String?)?.split(separator: "\n").compactMap { URL(string: String($0)) } ?? []
        if let width = row["width"] as Int?, let height = row["height"] as Int? { clip.pixelSize = ClipPixelSize(width: width, height: height) }
        clip.hasFormatting = row["hasFormatting"]
        clip.characterCount = row["characterCount"]
        clip.byteCount = row["byteCount"]
        if let bundleID = row["appID"] as String? { clip.source = ClipSource(bundleID: bundleID, name: row["appName"] ?? "") }
        clip.usedAt = date("usedAt") ?? clip.createdAt
        clip.categoryID = (row["category"] as String?).flatMap(UUID.init(uuidString:))
        clip.editedAt = date("editedAt")
        clip.hasRecognizedText = row["hasRecognizedText"]
        self.init(clip: clip, fingerprint: row["fingerprint"], search: [UInt8](row["search"] as Data),
                  agesFrom: date("agesFrom") ?? clip.usedAt, storedBytes: row["storedBytes"])
        position = row["position"]
        isRead = row["isRead"]
    }

    func encode(to row: inout PersistenceContainer) {
        row["id"] = clip.id
        row["kind"] = clip.kind.rawValue
        row["preview"] = clip.preview
        row["title"] = clip.title
        row["files"] = clip.fileURLs.isEmpty ? nil : clip.fileURLs.map(\.absoluteString).joined(separator: "\n")
        row["width"] = clip.pixelSize?.width
        row["height"] = clip.pixelSize?.height
        row["hasFormatting"] = clip.hasFormatting
        row["characterCount"] = clip.characterCount
        row["byteCount"] = clip.byteCount
        row["appID"] = clip.source?.bundleID
        row["appName"] = clip.source?.name
        row["createdAt"] = clip.createdAt.timeIntervalSinceReferenceDate
        row["usedAt"] = clip.usedAt.timeIntervalSinceReferenceDate
        row["agesFrom"] = agesFrom.timeIntervalSinceReferenceDate
        row["editedAt"] = clip.editedAt?.timeIntervalSinceReferenceDate
        row["category"] = clip.categoryID?.uuidString
        row["position"] = position
        row["isRead"] = isRead
        row["hasRecognizedText"] = clip.hasRecognizedText
        row["fingerprint"] = fingerprint
        row["search"] = Data(search)
        row["storedBytes"] = storedBytes
        row["isRemoved"] = false
    }
}

private extension ClipCategory {
    init(_ row: Row) {
        self.init(id: UUID(uuidString: row["id"]) ?? UUID(), name: row["name"], symbol: row["symbol"],
                  tint: Tint(rawValue: row["tint"]) ?? .gray, isPrivate: row["isPrivate"])
    }
}
