import Darwin
import Foundation
import GlossaClipboard
import GlossaCore

// WHY: Reading, deriving a key and writing can each take seconds. None of it may run on the main thread.
enum ClipTransferFile {
    @concurrent static func load(_ url: URL) async throws -> Data {
        // WHY: Checked before reading, so choosing a huge file by mistake does not fill the memory.
        if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > ClipTransfer.maximumBytes { throw ClipTransferError.tooLarge }
        return try Data(contentsOf: url)
    }

    // WHY: Nil for everything that is not a folder or a single note. A note has no mark inside that tells its format.
    @concurrent static func notes(at url: URL) async throws -> (archive: ClipArchive, source: ClipImportSource)? {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey]
        let isFolder = try url.resourceValues(forKeys: Set(keys)).isDirectory == true
        guard isFolder || ClipTransfer.isText(url.lastPathComponent) else { return nil }
        guard isFolder else { return try ClipTransfer.read([ClipTextFile(path: url.lastPathComponent, data: await load(url))]) }
        var files: [ClipTextFile] = [], total = 0
        let found = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        while let found, let file = found.nextObject() as? URL {
            // WHY: From the chosen folder down. Its own name is a category when it holds nothing but notes.
            let values = try file.resourceValues(forKeys: Set(keys)), path = file.pathComponents.suffix(found.level + 1).joined(separator: "/")
            guard values.isRegularFile == true, ClipTransfer.isText(path) else { continue }
            total += values.fileSize ?? 0
            guard total <= ClipTransfer.maximumBytes else { throw ClipTransferError.tooLarge }
            files.append(ClipTextFile(path: path, data: try Data(contentsOf: file)))
        }
        return try ClipTransfer.read(files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending })
    }

    @concurrent static func read(_ data: Data, password: String?) async throws -> (archive: ClipArchive, source: ClipImportSource) {
        try ClipTransfer.read(data, password: password)
    }

    @concurrent static func write(_ archive: ClipArchive, as format: ClipExportFormat, password: String?, to url: URL) async throws {
        try save(ClipTransfer.write(archive, as: format, password: password), to: url)
    }

    // WHY: The file is private from its first byte, and an older export stays whole until the new one is complete.
    static func save(_ data: Data, to url: URL) throws {
        let draft = url.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).glossa-export")
        let descriptor = open(draft.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        do {
            let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try file.write(contentsOf: data)
            try file.synchronize()
            try file.close()
            guard rename(draft.path, url.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        } catch {
            unlink(draft.path)
            throw error
        }
    }
}
