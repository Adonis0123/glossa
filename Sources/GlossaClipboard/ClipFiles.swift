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
    // WHY: Each bookmark takes milliseconds, and nobody misses it on the thousandth file of a selection.
    private static let maxFollowed = 200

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

    private static func plainPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        return ["/private/tmp/", "/private/var/"].contains(where: path.hasPrefix) ? String(path.dropFirst("/private".count)) : path
    }

    @concurrent static func trace(_ urls: [URL], copyingInto folder: URL?, limit: Int) async -> [ClipFileTrace] {
        urls.prefix(maxFollowed).map { url in
            var trace = ClipFileTrace(bookmark: try? url.bookmarkData())
            if let folder, isPassing(url), let copy = copy(url, into: folder, limit: limit) { (trace.copy, trace.copyBytes) = copy }
            return trace
        }
    }

    // WHY: On the same disk macOS shares the blocks, so the copy takes no time and no space until the original goes.
    private static func copy(_ url: URL, into folder: URL, limit: Int) -> (String, Int)? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
              let bytes = values.fileSize, bytes <= limit else { return nil }
        let name = UUID().uuidString, home = folder.appendingPathComponent(name, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.copyItem(at: url, to: home.appendingPathComponent(url.lastPathComponent))
            return (name, bytes)
        } catch {
            try? FileManager.default.removeItem(at: home)
            return nil
        }
    }

    @concurrent static func find(_ urls: [URL], _ traces: [ClipFileTrace], copies folder: URL?) async -> [ClipFilePlace] {
        urls.enumerated().map { index, url in
            let trace = traces.indices.contains(index) ? traces[index] : ClipFileTrace()
            let copy = trace.copy.flatMap { name in folder?.appendingPathComponent(name, isDirectory: true).appendingPathComponent(url.lastPathComponent) }
            return ClipFilePlace(url: url, current: isThere(url) ? url : trace.bookmark.flatMap(follow), copy: copy.flatMap { isThere($0) ? $0 : nil })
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
