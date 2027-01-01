import Foundation
import GlossaCore

// WHY: What the store remembers about one copied file besides its address.
struct ClipFileTrace: Sendable, Equatable {
    // WHY: Finds the file again after it was renamed or moved. Making and reading one never makes macOS ask for access.
    var bookmark: Data?
    // WHY: The folder of Glossa's own copy. The file keeps its name inside it, because that is the name the user pastes.
    var copy: String?
    var copyBytes = 0
}

public enum ClipFileAccess: Sendable, Equatable {
    case free
    // WHY: macOS asks the user before Glossa may look inside a file here.
    case asks
    // WHY: Another app's own data. macOS would ask again after every launch.
    case never
}

// WHY: Everything that touches copied files. It runs outside the store, so a slow disk never holds up a search.
public enum ClipFiles {
    static let folderName = "Files"

    // WHY: Chat apps hand out files from their caches, which they empty on their own. Nobody keeps documents in these places.
    static func isPassing(_ url: URL) -> Bool {
        let path = plainPath(url), library = NSHomeDirectory() + "/Library/"
        if path.hasPrefix("/tmp/") || path.hasPrefix("/var/folders/") { return true }
        return path.hasPrefix(library) && !["Mobile Documents/", "CloudStorage/"].contains { path.hasPrefix(library + $0) }
    }

    public static func access(to url: URL) -> ClipFileAccess {
        let path = plainPath(url), home = NSHomeDirectory() + "/"
        if ["Library/Containers/", "Library/Group Containers/"].contains(where: { path.hasPrefix(home + $0) }) { return .never }
        let asking = ["Desktop", "Documents", "Downloads", "Library/Mobile Documents", "Library/CloudStorage"].map { home + $0 + "/" } + ["/Volumes/"]
        return asking.contains(where: path.hasPrefix) ? .asks : .free
    }

    // WHY: macOS takes a file address off the clipboard when the app that writes it may not read the file, and nobody is told. Opening it first makes macOS ask, once for each folder and right after the user's own key press.
    // Nil when neither the file nor its copy may be read. This waits for the answer.
    @concurrent public static func openable(_ place: ClipFilePlace) async -> URL? {
        [place.current, place.copy].compactMap(\.self).first { url in
            let file = open(url.path, O_RDONLY | O_NONBLOCK)
            guard file >= 0 else { return false }
            close(file)
            return true
        }
    }

    private static func plainPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        return ["/private/tmp/", "/private/var/"].contains(where: path.hasPrefix) ? String(path.dropFirst("/private".count)) : path
    }

    // WHY: What the store allows for one clip. Nil means no copies.
    struct Room: Sendable {
        var folder: URL
        var perFile: Int
        var total: Int
    }

    // WHY: A group is pasted as a whole or not at all, so copies of only some of its passing files would be for nothing.
    @concurrent static func trace(_ urls: [URL], old: [ClipFileTrace], keepsOld: Bool, folder: URL?, room: Room?) async -> [ClipFileTrace] {
        // WHY: A file moved just now cannot be marked at its old address, but the older mark still finds it.
        var traces = urls.enumerated().map { index, url in
            ClipFileTrace(bookmark: (try? url.bookmarkData()) ?? (old.indices.contains(index) ? old[index].bookmark : nil))
        }
        var missing: [Int] = [], bytes = 0
        for (index, url) in urls.enumerated() {
            if old.indices.contains(index), let name = old[index].copy, let copy = folder.map({ address(of: name, url, in: $0) }), isThere(copy), keepsOld || isSame(copy, url) {
                (traces[index].copy, traces[index].copyBytes) = (name, old[index].copyBytes)
                bytes += old[index].copyBytes
            } else if isPassing(url) { missing.append(index) }
        }
        guard let room else { return traces }
        let sizes = missing.compactMap { index -> Int? in
            guard let values = try? values(of: urls[index], [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true else { return nil }
            return values.fileSize
        }
        guard sizes.count == missing.count, sizes.allSatisfy({ $0 <= room.perFile }), sizes.reduce(bytes, +) <= room.total else { return traces }
        var made: [Int] = []
        for (index, size) in zip(missing, sizes) {
            guard let name = copy(urls[index], into: room.folder) else {
                for index in made {
                    if let name = traces[index].copy { try? FileManager.default.removeItem(at: room.folder.appendingPathComponent(name)) }
                    (traces[index].copy, traces[index].copyBytes) = (nil, 0)
                }
                return traces
            }
            (traces[index].copy, traces[index].copyBytes) = (name, size)
            made.append(index)
        }
        return traces
    }

    // WHY: A URL remembers what it read before, and clips keep theirs for days. The file may have been replaced meanwhile.
    public static func values(of url: URL, _ keys: Set<URLResourceKey>) throws -> URLResourceValues {
        var url = url
        url.removeAllCachedResourceValues()
        return try url.resourceValues(forKeys: keys)
    }

    private static func address(of copy: String, _ url: URL, in folder: URL) -> URL {
        folder.appendingPathComponent(copy, isDirectory: true).appendingPathComponent(url.lastPathComponent)
    }

    // WHY: Copying keeps the date, so a file that was replaced under the same name is told apart without reading it.
    private static func isSame(_ copy: URL, _ url: URL) -> Bool {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        guard let a = try? values(of: copy, keys), let b = try? values(of: url, keys) else { return false }
        return a.fileSize == b.fileSize && a.contentModificationDate == b.contentModificationDate
    }

    // WHY: On the same disk macOS shares the blocks, so the copy takes no time and no space until the original goes.
    private static func copy(_ url: URL, into folder: URL) -> String? {
        let name = UUID().uuidString, home = folder.appendingPathComponent(name, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.copyItem(at: url, to: home.appendingPathComponent(url.lastPathComponent))
            return name
        } catch {
            try? FileManager.default.removeItem(at: home)
            return nil
        }
    }

    @concurrent static func find(_ urls: [URL], _ traces: [ClipFileTrace], copies folder: URL?) async -> [ClipFilePlace] {
        urls.enumerated().map { index, url in
            let trace = traces.indices.contains(index) ? traces[index] : ClipFileTrace()
            let copy = trace.copy.flatMap { name in folder.map { address(of: name, url, in: $0) } }.flatMap { isThere($0) ? $0 : nil }
            var place = ClipFilePlace(url: url, current: isThere(url) ? url : trace.bookmark.flatMap(follow), copy: copy)
            place.readable = place.current.map { current in copy.flatMap { isSame($0, current) ? $0 : nil } ?? current } ?? copy
            return place
        }
    }

    private static func follow(_ bookmark: Data) -> URL? {
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &isStale),
              isThere(url) else { return nil }
        return url
    }

    // WHY: A file in the Trash still exists, but the user threw it away.
    private static func isThere(_ url: URL) -> Bool {
        !url.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" } && FileManager.default.fileExists(atPath: url.path)
    }
}
