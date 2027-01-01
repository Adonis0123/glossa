import Foundation
import ZIPFoundation

// WHY: A note or snippet from a ZIP file or a folder. The path tells its category and often its title.
public struct ClipTextFile: Sendable, Equatable {
    public var path: String
    public var data: Data

    public init(path: String, data: Data) {
        self.path = path
        self.data = data
    }
}

enum ZipFile {
    private static let maximumEntries = 100_000

    static func matches(_ data: Data) -> Bool { data.starts(with: [0x50, 0x4B, 0x03, 0x04]) }

    // WHY: Nothing is unpacked to the disk, so a path in the file can never reach outside a folder.
    static func read(_ data: Data, where isWanted: (String) -> Bool) throws -> [ClipTextFile] {
        do {
            let archive = try Archive(data: data, accessMode: .read), entries = Array(archive.prefix(maximumEntries + 1))
            guard entries.count <= maximumEntries else { throw ClipTransferError.tooLarge }
            var files: [ClipTextFile] = [], total = 0
            for entry in entries {
                let path = path(of: entry)
                guard entry.type == .file, isWanted(path) else { continue }
                var content = Data()
                _ = try archive.extract(entry) { part in
                    total += part.count
                    // WHY: Counted while unpacking. The size written in the file may be a lie, and a few kilobytes can hold many gigabytes.
                    guard total <= ClipTransfer.maximumBytes else { throw ClipTransferError.tooLarge }
                    content.append(part)
                }
                files.append(ClipTextFile(path: path, data: content))
            }
            return files
        } catch let error as ClipTransferError {
            throw error
        } catch {
            throw ClipTransferError.unknownFormat
        }
    }

    static func write(_ files: [ClipTextFile]) throws -> Data {
        let archive = try Archive(accessMode: .create)
        for file in files {
            try archive.addEntry(with: file.path, type: .file, uncompressedSize: Int64(file.data.count), compressionMethod: .deflate) { position, size in
                file.data.subdata(in: Int(position)..<Int(position) + size)
            }
        }
        guard let data = archive.data else { throw ClipTransferError.unknownFormat }
        return data
    }

    // WHY: Finder writes UTF-8 names without saying so, and older Chinese Windows tools write GB18030.
    private static func path(of entry: Entry) -> String {
        for encoding in [String.Encoding.utf8, .gb18030] {
            let path = entry.path(using: encoding)
            if !path.isEmpty { return path }
        }
        return entry.path
    }

    // WHY: Names have to work on every system these files are carried to. 180 bytes leave room for what is added to them.
    static func name(_ text: String) -> String {
        var name = ""
        for character in text.split(whereSeparator: \.isNewline).lazy.map({ $0.trimmingCharacters(in: .whitespaces) }).first(where: { !$0.isEmpty }) ?? "" {
            let isSafe = character.unicodeScalars.allSatisfy { !"/\\:*?\"<>|".unicodeScalars.contains($0) && !$0.properties.isDefaultIgnorableCodePoint && $0.value >= 0x20 && $0.value != 0x7F }
            let next = isSafe || character.unicodeScalars.count > 1 ? String(character) : "-"
            guard name.count < 60, name.utf8.count + next.utf8.count <= 180 else { break }
            name += next
        }
        name = name.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        return name.isEmpty ? "Untitled" : name
    }
}
