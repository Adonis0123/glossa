import Foundation
import GlossaCore

// WHY: Alfred documents no format. This is what its own sample holds: a ZIP file with one JSON file per snippet and the keyword affixes in info.plist.
// One file is one collection. Keywords have no counterpart here and stay behind.
enum AlfredSnippets {
    private struct File: Codable {
        struct Snippet: Codable {
            var snippet: String?
            var uid: String?
            var name: String?
            var keyword: String?
        }

        var alfredsnippet: Snippet
    }

    static func read(_ files: [ClipTextFile]) throws -> ClipArchive {
        ClipArchive(items: try files.compactMap { file in
            guard let snippet = try? JSONDecoder().decode(File.self, from: file.data).alfredsnippet else { throw ClipTransferError.unknownFormat }
            return .init(title: RaycastSnippets.title(snippet.name, of: snippet.snippet), body: snippet.snippet, category: nil)
        })
    }

    static func write(_ items: [ClipArchive.Item]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let affixes = try PropertyListSerialization.data(fromPropertyList: ["snippetkeywordprefix": "", "snippetkeywordsuffix": ""], format: .xml, options: 0)
        return try ZipFile.write([ClipTextFile(path: "info.plist", data: affixes)] + items.map { item in
            let id = UUID().uuidString, name = item.title ?? RaycastSnippets.name(for: item.text)
            let content = try encoder.encode(File(alfredsnippet: .init(snippet: item.text, uid: id, name: name, keyword: "")))
            return ClipTextFile(path: "\(ZipFile.name(name)) [\(id)].json", data: content)
        })
    }
}
