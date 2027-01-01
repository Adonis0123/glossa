import Compression
import CryptoKit
import Foundation
import GlossaCore

// WHY: A clip plus what only the store needs. Every one of these stays in memory, so searching never touches the disk.
struct StoredClip {
    static let searchLimit = 8_000

    var clip: Clip {
        didSet {
            if clip.title != oldValue.title { title = Self.fold(clip.title ?? "") }
            if clip.source != oldValue.source { app = Self.fold(clip.source?.name ?? "") }
        }
    }
    // WHY: Finds a repeat copy without comparing contents.
    var fingerprint: Data { clip.contentID }
    var search: [UInt8]
    // WHY: The owner's order in the library. The history has none.
    var position = 0
    // WHY: Retention counts from here, not from the last use. Otherwise an old item moved or imported into the history would vanish at the next sweep.
    var agesFrom: Date
    var storedBytes: Int
    // WHY: An image without any words has been read too and must not be read again.
    var isRead = false
    private(set) var title: [UInt8]
    private(set) var app: [UInt8]

    var id: Clip.ID { clip.id }

    init(clip: Clip, fingerprint: Data, search: [UInt8], agesFrom: Date, storedBytes: Int) {
        self.clip = clip
        self.clip.contentID = fingerprint
        self.search = search
        self.agesFrom = agesFrom
        self.storedBytes = storedBytes
        title = Self.fold(clip.title ?? "")
        app = Self.fold(clip.source?.name ?? "")
    }

    init(id: Clip.ID, _ capture: ClipCapture, _ content: ClipContent) {
        var clip = Clip(id: id, kind: capture.kind, preview: String(capture.text.prefix(Clip.previewLimit)), createdAt: capture.date)
        clip.fileURLs = capture.fileURLs
        clip.pixelSize = capture.pixelSize
        clip.hasFormatting = capture.hasFormatting
        clip.characterCount = capture.text.count
        clip.byteCount = capture.byteCount
        clip.source = capture.source
        clip.expiresAt = capture.expiresAt
        self.init(clip: clip, fingerprint: capture.fingerprint, search: Self.searchable(capture.text), agesFrom: capture.date, storedBytes: content.byteCount)
    }

    static func searchable(_ text: String, recognized: String? = nil) -> [UInt8] {
        let own = fold(String(text.prefix(searchLimit)))
        guard let recognized, !recognized.isEmpty else { return own }
        return own + [0x0A] + fold(String(recognized.prefix(searchLimit)))
    }

    static func fold(_ text: String) -> [UInt8] {
        let bytes = Array(text.utf8)
        // WHY: Most text is ASCII, where folding is only lowercasing.
        if bytes.allSatisfy({ $0 < 0x80 }) { return bytes.map { $0 >= 0x41 && $0 <= 0x5A ? $0 | 0x20 : $0 } }
        return Array(text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).utf8)
    }

    func hasInTitle(_ word: [UInt8]) -> Bool { title.holds(word) }
    func has(_ word: [UInt8]) -> Bool { title.holds(word) || search.holds(word) || app.holds(word) }
}

private extension [UInt8] {
    func holds(_ word: [UInt8]) -> Bool {
        guard count >= word.count else { return false }
        return withUnsafeBytes { text in word.withUnsafeBytes { memmem(text.baseAddress!, text.count, $0.baseAddress!, $0.count) != nil } }
    }
}

// WHY: The heavy half of a clip. It loads by id, and only secrets and an until-quit history keep it in memory.
struct ClipContent {
    struct Part {
        // WHY: Below this size compression saves nothing worth its time.
        static let smallestPacked = 16_384
        static let alreadyPacked: Set<String> = ["public.png", "public.jpeg", "public.heic", "public.heif", "org.webmproject.webp", "com.compuserve.gif", "com.adobe.pdf"]

        let item: Int
        let type: String
        let data: Data
        // WHY: The size before packing. Nil when the data is stored as it came.
        let unpackedSize: Int?

        init(item: Int, type: String, data: Data, unpackedSize: Int?) {
            self.item = item
            self.type = type
            self.data = data
            self.unpackedSize = unpackedSize
        }

        // WHY: Screenshots and browser images arrive as raw TIFF, up to 60 MB each. LZFSE gives back the same bytes, which a TIFF to PNG conversion does not promise.
        init(item: Int, packing representation: PasteboardItemSnapshot.Representation) {
            let raw = representation.data, room = raw.count / 10 * 9
            let packed = raw.count < Self.smallestPacked || Self.alreadyPacked.contains(representation.type) ? nil
                : Self.fill(room) { target in raw.withUnsafeBytes { compression_encode_buffer(target, room, $0.baseAddress!, $0.count, nil, COMPRESSION_LZFSE) } }
            self.init(item: item, type: representation.type, data: packed ?? raw, unpackedSize: packed == nil ? nil : raw.count)
        }

        func unpacked() throws -> Data {
            guard let size = unpackedSize else { return data }
            let raw = Self.fill(size) { target in data.withUnsafeBytes { compression_decode_buffer(target, size, $0.baseAddress!, $0.count, nil, COMPRESSION_LZFSE) } }
            guard let raw, raw.count == size else { throw CocoaError(.fileReadCorruptFile) }
            return raw
        }

        // WHY: NSData's own decompression never gives its buffer back. Measured: 40 MB lost with every read of a 40 MB image.
        private static func fill(_ room: Int, _ work: (UnsafeMutablePointer<UInt8>) -> Int) -> Data? {
            var data = Data(count: room)
            let count = data.withUnsafeMutableBytes { work($0.bindMemory(to: UInt8.self).baseAddress!) }
            guard count > 0 else { return nil }
            return count == room ? data : Data(data.prefix(count))
        }
    }

    var text: String
    var recognized: String?
    // WHY: Empty for plain text, which `text` already holds.
    var parts: [Part] = []
    var thumbnail: Data?
    var files: [ClipFileTrace] = []

    init(text: String) { self.text = text }

    init(_ capture: ClipCapture) {
        text = capture.text
        // WHY: SQLite hands text back only up to a zero byte. Such text keeps its bytes as a part.
        guard capture.items != [.plain(text)] || text.utf8.contains(0) else { return }
        parts = capture.items.enumerated().flatMap { index, item in item.representations.map { Part(item: index, packing: $0) } }
    }

    var byteCount: Int { parts.reduce(text.utf8.count) { $0 + $1.data.count } }

    func items() throws -> [PasteboardItemSnapshot] {
        guard !parts.isEmpty else { return [.plain(text)] }
        var items: [PasteboardItemSnapshot] = []
        for (index, part) in parts.enumerated() {
            if index == 0 || part.item != parts[index - 1].item { items.append(PasteboardItemSnapshot(representations: [])) }
            items[items.count - 1].representations.append(.init(type: part.type, data: try part.unpacked()))
        }
        return items
    }
}

extension PasteboardItemSnapshot {
    static func plain(_ text: String) -> Self { Self(representations: [.init(type: "public.utf8-plain-text", data: Data(text.utf8))]) }
}

extension ClipCapture {
    private static let formats: Set<String> = ["public.rtf", "com.apple.flat-rtfd", "public.html", "com.apple.webarchive"]

    // WHY: For text that never was on the clipboard, such as an item typed by hand.
    init(typed text: String, date: Date) {
        self.init(kind: Self.isLink(text) ? .link : .text, items: [.plain(text)], text: text, date: date)
    }

    init(_ item: ClipArchive.Item, date: Date) {
        self.init(kind: item.kind, items: item.items.isEmpty ? [.plain(item.text)] : item.items, text: item.text, date: item.createdAt ?? date)
        let representations = item.items.flatMap(\.representations)
        hasFormatting = representations.contains { Self.formats.contains($0.type) }
        if kind == .file {
            fileURLs = representations.filter { $0.type == "public.file-url" }.compactMap { URL(dataRepresentation: $0.data, relativeTo: nil) }
        }
        if kind == .image { pixelSize = representations.lazy.filter { ClipImage.isImage($0.type) }.compactMap { ClipImage.pixelSize($0.data) }.first }
    }

    var isEmpty: Bool { text.isEmpty && items.allSatisfy { $0.representations.allSatisfy(\.data.isEmpty) } }

    // WHY: The same words copied from another app, or without their formatting, are the same clip. Files compare by path, because `text` holds only their names.
    var fingerprint: Data {
        var hash = SHA256()
        if kind == .file, !fileURLs.isEmpty {
            hash.update(data: Data("file\n".utf8))
            for url in fileURLs { hash.update(data: Data((url.absoluteString + "\n").utf8)) }
        } else if kind != .image, kind != .file, !text.isEmpty {
            hash.update(data: Data("text\n".utf8))
            hash.update(data: Data(text.utf8))
        } else {
            let all = items.flatMap(\.representations), images = all.filter { ClipImage.isImage($0.type) }
            for part in images.isEmpty ? all : images {
                hash.update(data: Data("\(part.type)\n\(part.data.count)\n".utf8))
                hash.update(data: part.data)
            }
        }
        return Data(hash.finalize())
    }

    private static func isLink(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains(where: \.isWhitespace), let url = URL(string: text), url.host()?.isEmpty == false else { return false }
        return ["http", "https"].contains(url.scheme?.lowercased())
    }
}
