import Foundation
import GlossaCore

// WHY: What note apps have in common: one folder per category, one text file per item, and a few properties between two lines of dashes at its top.
enum MarkdownFiles {
    private struct Properties {
        var title: String?
        var category: String?
        var created: Date?
        var updated: Date?
    }

    static func isText(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        // WHY: Obsidian keeps its settings and deleted notes in hidden folders, and Finder adds `__MACOSX` to its ZIP files.
        guard let name = parts.last, parts.allSatisfy({ !$0.hasPrefix(".") && $0 != "__MACOSX" }) else { return false }
        return ["md", "markdown", "txt"].contains((name as NSString).pathExtension.lowercased())
    }

    static func read(_ files: [ClipTextFile]) throws -> ClipArchive {
        var paths = files.map { $0.path.split(separator: "/").map(String.init) }
        // WHY: A folder that only holds the folders of the categories is the library itself and not a category.
        if let root = paths.first?.first, paths.allSatisfy({ $0.count > 1 && $0[0] == root }), paths.contains(where: { $0.count > 2 }) {
            paths = paths.map { Array($0.dropFirst()) }
        }
        return ClipArchive(items: try zip(files, paths).compactMap { file, path in
            guard let text = ClipTable.decode(file.data) else { throw ClipTransferError.unknownFormat }
            let (properties, body) = split(text)
            let name = ((path.last ?? "") as NSString).deletingPathExtension
            // WHY: An empty title is how our own files say that there is none.
            let title = properties?.title ?? (body.allSatisfy(\.isWhitespace) ? nil : name)
            var item = ClipArchive.Item(title: title, body: body, category: properties?.category ?? (path.count > 1 ? path[0] : nil))
            item?.createdAt = properties?.created
            item?.editedAt = properties?.updated
            return item
        })
    }

    static func write(_ items: [ClipArchive.Item]) throws -> Data {
        var taken: Set<String> = [], folders: [String: String] = [:]
        // WHY: Two names that differ only in case are one file on most disks.
        func free(_ name: String, in folder: String, ending: String) -> String {
            var number = 1
            while true {
                let path = folder + name + (number == 1 ? "" : " \(number)") + ending
                if taken.insert(path.precomposedStringWithCanonicalMapping.lowercased()).inserted { return path }
                number += 1
            }
        }
        return try ZipFile.write(items.map { item in
            var lines = [(key: String, value: String)](), folder = ""
            lines.append(("title", try quoted(item.title ?? "")))
            if let category = item.category {
                if folders[category] == nil { folders[category] = free(ZipFile.name(category), in: "", ending: "") }
                folder = folders[category]! + "/"
                // WHY: Only when the folder cannot carry the name. Otherwise moving a file to another folder would change nothing here.
                if folders[category] != category { lines.append(("category", try quoted(category))) }
            }
            if let date = item.createdAt { lines.append(("created", date.formatted(.iso8601))) }
            if let date = item.editedAt { lines.append(("updated", date.formatted(.iso8601))) }
            let path = free(ZipFile.name(item.title ?? item.text), in: folder, ending: ".md")
            let head = lines.map { "\($0.key): \($0.value)\n" }.joined()
            return ClipTextFile(path: path, data: Data("---\n\(head)---\n\n\(item.text)\n".utf8))
        })
    }

    // WHY: A JSON string is also a YAML string, whatever characters it holds.
    private static func quoted(_ text: String) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return String(decoding: try encoder.encode(text), as: UTF8.self)
    }

    // WHY: On scalars, because Swift treats CR LF as one Character. The text itself comes back exactly as it was written, without the line break that ends a file.
    private static func split(_ text: String) -> (Properties?, body: String) {
        let all = text.unicodeScalars
        func line(from start: String.Index) -> (text: String, next: String.Index)? {
            guard start < all.endIndex else { return nil }
            guard let end = all[start...].firstIndex(of: "\n") else { return (String(all[start...]), all.endIndex) }
            let line = all[start..<end]
            return (String(line.last == "\r" ? line.dropLast() : line), all.index(after: end))
        }
        func content(from start: String.Index) -> String {
            var rest = all[start...]
            if rest.last == "\n" { rest.removeLast(); if rest.last == "\r" { rest.removeLast() } }
            return String(rest)
        }
        guard let first = line(from: all.startIndex), first.text == "---" else { return (nil, content(from: all.startIndex)) }
        var properties = Properties(), position = first.next, isEmpty = true
        while let (text, next) = line(from: position) {
            position = next
            if text == "---" {
                // WHY: Two lines of dashes around a heading or a list are part of a note.
                if isEmpty { break }
                if let blank = line(from: position), blank.text.isEmpty { position = blank.next }
                return (properties, content(from: position))
            }
            if text.isEmpty || text.hasPrefix(" ") || text.hasPrefix("\t") || text.hasPrefix("-") || text.hasPrefix("#") { continue }
            // WHY: A line of dashes can also be part of the text. Then what follows is not a list of properties and has to stay.
            guard let colon = text.firstIndex(of: ":"), text.index(after: colon) == text.endIndex || text[text.index(after: colon)] == " " else { break }
            let value = scalar(text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces))
            isEmpty = false
            switch text[..<colon].lowercased() {
            case "title", "name": properties.title = properties.title ?? value
            // WHY: Note templates leave fields empty. Then the folder still tells the category.
            case "category": properties.category = value.isEmpty ? nil : value
            case "created", "date": properties.created = properties.created ?? date(value)
            case "updated", "modified": properties.updated = properties.updated ?? date(value)
            default: break
            }
        }
        return (nil, content(from: all.startIndex))
    }

    private static func scalar(_ text: String) -> String {
        if text.count > 1, text.hasPrefix("\""), text.hasSuffix("\"") {
            return (try? JSONDecoder().decode(String.self, from: Data(text.utf8))) ?? String(text.dropFirst().dropLast())
        }
        if text.count > 1, text.hasPrefix("'"), text.hasSuffix("'") { return text.dropFirst().dropLast().replacingOccurrences(of: "''", with: "'") }
        return text
    }

    // WHY: Obsidian writes no time zone, Joplin a space in the middle, and many people only the day.
    private static func date(_ text: String) -> Date? {
        let text = text.replacing(" ", with: "T", maxReplacements: 1), day = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
        let local = day.time(includingFractionalSeconds: false)
        return (try? Date(text, strategy: .iso8601)) ?? (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(text, strategy: local)) ?? (try? Date(text, strategy: day))
    }
}
