import Foundation
import GlossaCore

enum RaycastSnippets {
    private struct Snippet: Codable {
        var name: String?
        var text: String?
    }

    static func read(_ data: Data) throws -> ClipArchive {
        guard let snippets = try? JSONDecoder().decode([Snippet].self, from: data),
              snippets.allSatisfy({ $0.name != nil || $0.text != nil }) else { throw ClipTransferError.unknownFormat }
        return ClipArchive(items: snippets.compactMap { .init(title: title($0.name, of: $0.text), body: $0.text, category: nil) })
    }

    static func write(_ items: [ClipArchive.Item]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(items.map { Snippet(name: $0.title ?? name(for: $0.text), text: $0.text) })
    }

    // WHY: A name made from the text is no title. Kept as one, it would show the start of a private item that its mask covers.
    static func title(_ name: String?, of text: String?) -> String? { text.map(self.name) == name ? nil : name }

    // WHY: Raycast requires a name, and its first words are how the user would recognise an untitled clip.
    static func name(for text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return String((line ?? text).prefix(60))
    }
}
