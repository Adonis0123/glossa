import Foundation

// WHY: The one shape every import and export format maps to. The store never sees a file format, and a format never sees the store.
public struct ClipArchive: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public struct Item: Codable, Sendable, Equatable {
        public var title: String?
        public var text: String
        // WHY: A name, because other apps know no identifiers of ours. Nil means the history.
        public var category: String?
        public var kind: ClipKind
        public var createdAt: Date?
        public var editedAt: Date?
        // WHY: Images, files and formatted text. Empty for plain text, which `text` already holds.
        public var items: [PasteboardItemSnapshot] = []

        public init(title: String? = nil, text: String, category: String? = nil, kind: ClipKind = .text) {
            self.title = title
            self.text = text
            self.category = category
            self.kind = kind
        }
    }

    public var version = Self.currentVersion
    public var categories: [ClipCategory] = []
    public var items: [Item] = []

    public init(categories: [ClipCategory] = [], items: [Item] = []) {
        self.categories = categories
        self.items = items
    }
}

public enum ClipDuplicatePolicy: Sendable, Equatable, CaseIterable {
    case skip, keepBoth
    // WHY: Matches the title within the same category, so an edited export can update the library.
    case replaceSameTitle
}

public struct ClipImportPlan: Sendable, Equatable {
    public var added = 0
    // WHY: Same text already in the same category. Importing one file twice must not double the library.
    public var duplicates = 0
    // WHY: Same title and category with different text. Only `.replaceSameTitle` changes these.
    public var sameTitle = 0
    public var newCategories: [String] = []

    public init(added: Int = 0, duplicates: Int = 0, sameTitle: Int = 0, newCategories: [String] = []) {
        self.added = added
        self.duplicates = duplicates
        self.sameTitle = sameTitle
        self.newCategories = newCategories
    }
}

public struct ClipImportPreview: Sendable {
    public var plan: ClipImportPlan
    // WHY: Where each item of the file goes, nil for the history. Only the store decides that, so a screen never guesses whether an item is private.
    public var destinations: [ClipCategory?]
    // WHY: What the plan was made from. An import that finds anything else here must ask again.
    public var categories: [ClipCategory]
    public var replaced: [Clip.ID: Data]

    public init(plan: ClipImportPlan, destinations: [ClipCategory?], categories: [ClipCategory], replaced: [Clip.ID: Data]) {
        self.plan = plan
        self.destinations = destinations
        self.categories = categories
        self.replaced = replaced
    }

    // WHY: Destinations are left out. They follow from the rest, and a category that does not exist yet has a new id each time.
    public func isStill(_ other: Self) -> Bool { plan == other.plan && categories == other.categories && replaced == other.replaced }
}
