import Foundation
import GlossaCore

public enum ClipExportFormat: String, Sendable, CaseIterable {
    // WHY: `encrypted` and `glossa` keep everything. The others carry words to other apps.
    case encrypted, glossa, markdown, csv, alfred, raycast

    public var holdsTextOnly: Bool { self != .encrypted && self != .glossa }

    public var fileExtension: String {
        switch self {
        case .encrypted: "glossaclips"
        case .glossa, .raycast: "json"
        case .markdown: "zip"
        case .csv: "csv"
        case .alfred: "alfredsnippets"
        }
    }
}

public enum ClipImportSource: Sendable, Equatable {
    case glossa, markdown, alfred, raycast, tickTick, csv
}

public enum ClipTransferError: Error, Sendable, Equatable {
    case needsPassword, wrongPassword
    // WHY: Written by a later Glossa. Reading part of it could drop content without a word.
    case newerVersion
    case unknownFormat, tooLarge, empty
}

public enum ClipTransfer {
    public static let maximumBytes = 512 * 1_024 * 1_024

    // WHY: Recognises the format from the content, because TickTick, other apps and spreadsheets all write ".csv".
    public static func read(_ data: Data, password: String? = nil) throws -> (archive: ClipArchive, source: ClipImportSource) {
        guard data.count <= maximumBytes else { throw ClipTransferError.tooLarge }
        guard !data.isEmpty else { throw ClipTransferError.empty }
        let result = try parse(data, password: password)
        guard !result.archive.items.isEmpty || !result.archive.categories.isEmpty else { throw ClipTransferError.empty }
        return result
    }

    public static func isText(_ path: String) -> Bool { MarkdownFiles.isText(path) }

    // WHY: For a folder of notes, which is how most note apps keep or export them.
    public static func read(_ files: [ClipTextFile]) throws -> (archive: ClipArchive, source: ClipImportSource) {
        let archive = try MarkdownFiles.read(files)
        guard !archive.items.isEmpty else { throw ClipTransferError.empty }
        return (archive, .markdown)
    }

    private static func parse(_ data: Data, password: String?) throws -> (archive: ClipArchive, source: ClipImportSource) {
        if SealedClips.matches(data) { return (try GlossaFile.read(SealedClips.open(data, password: password)), .glossa) }
        if ZipFile.matches(data) {
            let notes = try ZipFile.read(data, where: MarkdownFiles.isText)
            if !notes.isEmpty { return (try MarkdownFiles.read(notes), .markdown) }
            let snippets = try ZipFile.read(data) { $0.lowercased().hasSuffix(".json") }
            guard !snippets.isEmpty else { throw ClipTransferError.unknownFormat }
            return (try AlfredSnippets.read(snippets), .alfred)
        }
        let content = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data
        switch content.first(where: { !" \t\r\n".utf8.contains($0) }) {
        case UInt8(ascii: "{"): return (try GlossaFile.read(content), .glossa)
        case UInt8(ascii: "["): return (try RaycastSnippets.read(content), .raycast)
        default: return try ClipTable.read(data)
        }
    }

    // WHY: Most formats hold words only. Clips without any, such as pictures, are left out, and nothing but such clips is `empty`.
    public static func write(_ archive: ClipArchive, as format: ClipExportFormat, password: String? = nil) throws -> Data {
        let content = archive.items.reduce(0) { total, item in
            total + item.text.utf8.count + item.items.reduce(0) { $0 + $1.representations.reduce(0) { $0 + $1.data.count } }
        }
        let withText = archive.items.filter { !$0.text.isEmpty }
        let data: Data
        switch format {
        case .encrypted, .glossa:
            guard !archive.items.isEmpty || !archive.categories.isEmpty else { throw ClipTransferError.empty }
            // WHY: Checked before encoding too, so an export that cannot succeed does not first fill the memory.
            guard content <= maximumBytes else { throw ClipTransferError.tooLarge }
            let plain = try GlossaFile.write(archive)
            data = format == .encrypted ? try SealedClips.seal(plain, password: password) : plain
        case .markdown, .csv, .alfred, .raycast:
            guard !withText.isEmpty else { throw ClipTransferError.empty }
            guard content <= maximumBytes else { throw ClipTransferError.tooLarge }
            data = switch format {
            case .markdown: try MarkdownFiles.write(withText)
            case .alfred: try AlfredSnippets.write(withText)
            case .raycast: try RaycastSnippets.write(withText)
            default: ClipTable.write(withText)
            }
        }
        // WHY: A backup that `read` would refuse is worse than none.
        guard data.count <= maximumBytes else { throw ClipTransferError.tooLarge }
        return data
    }
}

extension ClipArchive.Item {
    // WHY: For formats of other apps. Something with only a title keeps it as its text, because pasting must give something. Nil when there is neither.
    init?(title: String?, body: String?, category: String?) {
        func filled(_ value: String?) -> String? { value.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 } }
        guard let text = body.flatMap({ $0.isEmpty ? nil : $0 }) ?? filled(title) else { return nil }
        self.init(title: filled(title), text: text, category: filled(category)?.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
