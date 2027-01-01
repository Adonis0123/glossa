import Foundation
import GlossaCore
import Observation

// WHY: What the owner is typing, apart from the list. It keeps its text until the store has it, so a switch, a refresh or a failed write cannot drop a word.
@MainActor
@Observable
final class ClipLibraryDraft: Identifiable {
    enum Loading { case waiting, done, failed }

    // WHY: A clip gets its number from the first save. The editor needs one identity from the first key press on.
    nonisolated let id = UUID()
    let kind: ClipKind
    private(set) var clip: Clip?
    var category: ClipCategory.ID?
    var title: String
    private(set) var text = ""
    var loading: Loading
    private(set) var hasFailed = false
    // WHY: The owner just wrote it or moved it here, so asking for Touch ID at once would hide their own sentence from them.
    var isOwn: Bool
    private var savedTitle: String
    private var savedText = ""

    init(_ clip: Clip) {
        self.clip = clip
        kind = clip.kind
        category = clip.categoryID
        title = clip.title ?? ""
        savedTitle = clip.title ?? ""
        loading = .waiting
        isOwn = false
    }

    init(in category: ClipCategory.ID) {
        kind = .text
        self.category = category
        title = ""
        savedTitle = ""
        loading = .done
        isOwn = true
    }

    var isNew: Bool { clip == nil }
    var isText: Bool { kind != .image && kind != .file }
    var isDirty: Bool { title != savedTitle || text != savedText }

    func type(_ text: String) {
        guard loading == .done, isText else { return }
        self.text = text
    }

    // WHY: Covered text leaves memory. It is not merely hidden behind a view.
    func cover() {
        guard !isDirty, clip != nil else { return }
        text = ""
        savedText = ""
        loading = .waiting
    }

    // WHY: A change made elsewhere replaces what is shown only while nothing here waits to be saved.
    func show(_ clip: Clip, text: String) {
        self.clip = clip
        category = clip.categoryID ?? category
        guard !isDirty else { return }
        title = clip.title ?? ""
        savedTitle = title
        self.text = text
        savedText = text
        loading = .done
    }

    func save(to store: any ClipStoring) async {
        guard isDirty else { return hasFailed = false }
        let title = title, text = text
        var known = clip
        if let id = clip?.id { known = await store.clip(id) }
        // WHY: Deleted elsewhere while it was being edited here. Text is stored again as a new item. An image has nothing left to keep.
        if known == nil, !isText { return savedTitle = title }
        do {
            if let known, text == savedText {
                try await store.rename(known.id, to: title.isEmpty ? nil : title)
                clip = await store.clip(known.id) ?? known
            } else {
                let categories = await store.categories().map(\.id)
                let wishes = [known?.categoryID, category].compactMap(\.self)
                guard let target = wishes.first(where: categories.contains) ?? categories.first else { return hasFailed = true }
                clip = try await store.write(text, title: title.isEmpty ? nil : title, category: target, replacing: known?.id)
                category = target
            }
            savedTitle = title
            savedText = text
            hasFailed = false
        } catch {
            hasFailed = true
        }
    }
}
