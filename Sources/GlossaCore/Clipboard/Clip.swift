import Foundation

public enum ClipKind: String, Codable, Sendable, CaseIterable {
    case text, link, color, image, file
}

public struct ClipSource: Codable, Sendable, Equatable, Hashable {
    public var bundleID: String
    public var name: String

    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }
}

public struct ClipPixelSize: Codable, Sendable, Equatable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

// WHY: What the clipboard held at one moment, before it has an identity. Only the store turns this into a Clip.
public struct ClipCapture: Sendable, Equatable {
    public var kind: ClipKind
    public var items: [PasteboardItemSnapshot]
    // WHY: Complete plain text. Files contribute their names here, so search needs no second path.
    public var text: String
    public var fileURLs: [URL] = []
    public var pixelSize: ClipPixelSize?
    public var hasFormatting = false
    public var source: ClipSource?
    public var date: Date
    // WHY: Set for likely passwords, keys and codes. The store keeps such a clip in memory only and drops it at this time.
    public var expiresAt: Date?

    public init(kind: ClipKind, items: [PasteboardItemSnapshot], text: String, date: Date = .now) {
        self.kind = kind
        self.items = items
        self.text = text
        self.date = date
    }

    public var byteCount: Int { items.reduce(0) { $0 + $1.representations.reduce(0) { $0 + $1.data.count } } }
}

// WHY: Everything a row needs and nothing heavy. All of these stay in memory. Payloads and thumbnails load on demand.
public struct Clip: Identifiable, Sendable, Equatable {
    public typealias ID = Int64
    public static let previewLimit = 400

    public let id: ID
    // WHY: Changes with the content. After an edit, an import or an undo the same id can hold another picture, so whoever keeps or writes something
    // made from the content compares this too.
    public var contentID = Data()
    public var kind: ClipKind
    public var preview: String
    public var title: String?
    public var fileURLs: [URL] = []
    public var pixelSize: ClipPixelSize?
    public var hasFormatting = false
    public var characterCount = 0
    public var byteCount = 0
    public var source: ClipSource?
    public var createdAt: Date
    // WHY: Copying or pasting something again moves it to the top instead of adding a second row.
    public var usedAt: Date
    // WHY: A clip in a category belongs to the library. It never expires and stays on disk even when the history does not.
    // One clip has one identity, so saving it to the library is a change of this field and never a second copy.
    public var categoryID: ClipCategory.ID?
    // WHY: Set when the user writes or edits an item. Only the library lets anyone change what was copied.
    public var editedAt: Date?
    public var hasRecognizedText = false
    public var expiresAt: Date?

    public init(id: ID, kind: ClipKind, preview: String, createdAt: Date) {
        self.id = id
        self.kind = kind
        self.preview = preview
        self.createdAt = createdAt
        usedAt = createdAt
    }

    public var isSensitive: Bool { expiresAt != nil }
    public var isInLibrary: Bool { categoryID != nil }
}

public struct ClipCategory: Identifiable, Codable, Sendable, Equatable, Hashable {
    public enum Tint: String, Codable, Sendable, CaseIterable { case gray, green, blue, purple, pink, orange, yellow }

    public let id: UUID
    public var name: String
    // WHY: An SF Symbol name.
    public var symbol: String
    public var tint: Tint
    // WHY: Identity documents and similar. Rows are masked. Pasting, copying, revealing, editing or exporting one needs Touch ID or the login password, and nothing here goes to an AI engine.
    public var isPrivate: Bool

    public init(id: UUID = UUID(), name: String, symbol: String = "folder", tint: Tint = .gray, isPrivate: Bool = false) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.tint = tint
        self.isPrivate = isPrivate
    }
}

// WHY: Where a copied file is now. History rows outlive files, so nobody may assume that the old address still works.
public struct ClipFilePlace: Sendable, Equatable {
    public let url: URL
    // WHY: Follows the file after a move or a new name. Nil when it is gone or in the Trash.
    public var current: URL?
    // WHY: Glossa's own copy of a file from a folder that gets emptied.
    public var copy: URL?
    // WHY: Holds the same contents as `pasteable`, so a picture never shows another file than the one pasted. The copy when it is equal, because opening it needs no permission.
    public var readable: URL?

    public init(url: URL, current: URL? = nil, copy: URL? = nil) {
        self.url = url
        self.current = current
        self.copy = copy
    }

    public var pasteable: URL? { current ?? copy }
}

public struct ClipQuery: Sendable, Equatable {
    public enum Scope: Sendable, Equatable {
        // WHY: Typing searches everything. The history and the library are two views of one collection.
        case everything, history, library
        case category(ClipCategory.ID)
    }

    // WHY: The history follows time. A library is arranged by its owner.
    public enum Order: Sendable, Equatable { case recent, title, manual }

    public var text = ""
    public var kind: ClipKind?
    public var scope = Scope.everything
    public var order = Order.recent
    public var limit = 200

    public init(text: String = "", kind: ClipKind? = nil, scope: Scope = .everything, order: Order = .recent, limit: Int = 200) {
        self.text = text
        self.kind = kind
        self.scope = scope
        self.order = order
        self.limit = limit
    }
}

public struct ClipUsage: Sendable, Equatable {
    public var history = 0
    public var library = 0
    public var bytes = 0

    public init(history: Int = 0, library: Int = 0, bytes: Int = 0) {
        self.history = history
        self.library = library
        self.bytes = bytes
    }
}

// WHY: Every caller works on ids and small values, so no screen ever holds the history's contents.
public protocol ClipStoring: Sendable {
    // WHY: Yields once per change, coalesced. Listeners query again instead of patching their own copy.
    var changes: AsyncStream<Void> { get }
    // WHY: Nil means the capture was refused, such as one above the size limit.
    @discardableResult func add(_ capture: ClipCapture) async throws -> Clip?
    // WHY: Newest use first. With text, matches in the title, text, file names, app name and words recognized in images.
    func clips(matching query: ClipQuery) async -> [Clip]
    func clip(_ id: Clip.ID) async -> Clip?
    func payload(of id: Clip.ID) async throws -> [PasteboardItemSnapshot]
    // WHY: The complete plain text, or the recognized words of an image. Nil when there are none.
    func text(of id: Clip.ID) async throws -> String?
    // WHY: One place per copied file, in the same order. Looks at the disk, so ask only when the answer is shown or pasted.
    func files(of id: Clip.ID) async -> [ClipFilePlace]
    // WHY: PNG data at most 480 pixels on its longer side.
    func thumbnail(of id: Clip.ID) async -> Data?
    func markUsed(_ ids: [Clip.ID], at date: Date) async throws
    // WHY: Moves clips into the library, or back to the history with nil. A likely secret stops expiring once the user files it.
    func setCategory(_ category: ClipCategory.ID?, _ ids: [Clip.ID]) async throws
    func rename(_ id: Clip.ID, to title: String?) async throws
    // WHY: For items typed by hand and for edits. The new text replaces every copied format, so a paste never brings the old words back.
    @discardableResult func write(_ text: String, title: String?, category: ClipCategory.ID, replacing id: Clip.ID?) async throws -> Clip
    // WHY: Takes a rewrite back with every format the item had. Its category and place stay as they are now.
    @discardableResult func restore(_ item: ClipArchive.Item, to id: Clip.ID) async throws -> Clip
    func move(_ id: Clip.ID, before other: Clip.ID?) async throws

    // WHY: In the owner's order.
    func categories() async -> [ClipCategory]
    // WHY: Adds, changes and reorders in one step. A category missing from the list is deleted, and its items move to `fallback`, or back to the history when that is nil.
    func setCategories(_ categories: [ClipCategory], movingOrphansTo fallback: ClipCategory.ID?) async throws

    // WHY: Removal can be undone until the next removal or the end of the session.
    func remove(_ ids: [Clip.ID]) async throws
    @discardableResult func undoRemoval() async throws -> [Clip.ID]
    // WHY: Clearing the history never touches the library.
    func clearHistory() async throws
    // WHY: Images recorded while the setting was off, or before Glossa quit, still need reading.
    func imagesAwaitingText(limit: Int) async -> [Clip]
    // WHY: Reading a picture takes seconds. Words of a picture that was replaced meanwhile are dropped.
    func setRecognizedText(_ text: String, for clip: Clip) async throws
    // WHY: Applies to the history. With `.untilQuit` its clips leave the disk and live in memory, while the library stays on disk.
    func setRetention(_ retention: ClipRetention) async throws
    func purgeExpired(at date: Date) async throws
    func usage() async -> ClipUsage

    func archive(of scope: ClipQuery.Scope) async throws -> ClipArchive
    // WHY: Compares with what is already stored and writes nothing, so the user can see the outcome first.
    func preview(_ archive: ClipArchive, duplicates: ClipDuplicatePolicy) async -> ClipImportPreview
    // WHY: With a preview, stores either exactly what it showed or nothing.
    @discardableResult func merge(_ archive: ClipArchive, duplicates: ClipDuplicatePolicy, as preview: ClipImportPreview?) async throws -> ClipImportPlan
}

public extension ClipStoring {
    @discardableResult func merge(_ archive: ClipArchive, duplicates: ClipDuplicatePolicy) async throws -> ClipImportPlan {
        try await merge(archive, duplicates: duplicates, as: nil)
    }
}
