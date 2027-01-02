import AppKit
import GlossaCapture
import GlossaClipboard
import GlossaCore
import ImageIO
import UniformTypeIdentifiers

// WHY: Decoding runs off the main thread and at the size shown, so scrolling never waits for a large screenshot.
@MainActor
enum ClipPanelImages {
    static let row = CGSize(width: 72, height: 46)
    private static let thumbnails: NSCache<NSData, CGImage> = {
        let cache = NSCache<NSData, CGImage>()
        cache.countLimit = 60
        return cache
    }()
    private static var apps: [String: NSImage?] = [:]
    private static var fileTypes: [String: NSImage] = [:]

    static func thumbnail(of clip: Clip, from store: any ClipStoring) async -> CGImage? {
        if let ready = thumbnails.object(forKey: clip.contentID as NSData) { return ready }
        guard let data = await store.thumbnail(of: clip.id), !Task.isCancelled, let image = await decode(data, longest: 368),
              // WHY: The store knows only ids. What it returned may already belong to the next picture.
              await store.clip(clip.id)?.contentID == clip.contentID else { return nil }
        thumbnails.setObject(image, forKey: clip.contentID as NSData)
        return image
    }

    static func forget() { thumbnails.removeAllObjects() }

    // WHY: Everything a picture holds, up to 40 megapixels. That is 160 MB before the graphics card makes its own copy, and a longer side than this no graphics card takes.
    static func detail(of size: ClipPixelSize) -> Int {
        let longest = Double(max(size.width, size.height, 1)), area = Double(max(size.width, 1)) * Double(max(size.height, 1))
        return Int(longest * min(1, (40_000_000 / area).squareRoot(), 16_384 / longest))
    }

    static func picture(_ items: [PasteboardItemSnapshot], longest: Int = 1_600) async -> CGImage? {
        for shape in items.flatMap(\.representations) where UTType(shape.type)?.conforms(to: .image) == true {
            if let image = await decode(shape.data, longest: longest) { return image }
        }
        return nil
    }

    @concurrent nonisolated private static func decode(_ data: Data, longest: Int) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: longest,
        ] as CFDictionary)
    }

    static func app(_ source: ClipSource) -> NSImage? {
        if let known = apps[source.bundleID] { return known }
        let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: source.bundleID).map { NSWorkspace.shared.icon(forFile: $0.path) }
        apps[source.bundleID] = icon
        return icon
    }

    // WHY: By type, not by file. Asking for the file's own icon could wait for a sleeping disk or a server.
    static func file(_ url: URL?) -> NSImage {
        let ending = url?.pathExtension.lowercased() ?? ""
        let key = url?.hasDirectoryPath == true && ending.isEmpty ? "/" : ending
        if let known = fileTypes[key] { return known }
        let icon = NSWorkspace.shared.icon(for: key == "/" ? .folder : UTType(filenameExtension: ending) ?? .data)
        fileTypes[key] = icon
        return icon
    }

    struct FileLook: Sendable {
        var places: [ClipFilePlace] = []
        var picture: CGImage?
        var seconds: Double?
        var bytes: Int?
        // WHY: A picture exists, but macOS would have to ask the user first.
        var needsPermission = false

        var missing: Int { places.count { $0.pasteable == nil } }
    }

    // WHY: Follows the setting. Until it is on, nothing in a folder that macOS guards is opened.
    static var readsFolders = false
    private static let fileLooks: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 60
        return cache
    }()

    static func look(at clip: Clip, from store: any ClipStoring, longest: CGFloat = 96) async -> FileLook {
        var look = FileLook(places: await store.files(of: clip.id))
        let mayAsk = readsFolders
        guard let first = look.places.first, let url = first.readable, let facts = await facts(of: look.places.compactMap(\.readable)) else { return look }
        look.bytes = facts.bytes
        // WHY: Other files look no better than their icon at this size, and opening them would be for nothing.
        guard look.places.count == 1, facts.isLocal, let type = UTType(filenameExtension: url.pathExtension),
              type.conforms(to: .image) || type.conforms(to: .audiovisualContent) || type.conforms(to: .pdf) else { return look }
        switch ClipFiles.access(to: url) {
        case .free: break
        case .asks where mayAsk: break
        case .asks:
            look.needsPermission = true
            return look
        case .never: return look
        }
        // WHY: The same path may hold another file by now.
        let key = "\(url.path)|\(facts.changed)|\(facts.bytes)|\(longest)" as NSString
        look.picture = fileLooks.object(forKey: key)
        if look.picture == nil, let made = await FilePictures.picture(of: url, longest: longest) {
            look.picture = made
            fileLooks.setObject(made, forKey: key)
        }
        if type.conforms(to: .audiovisualContent) { look.seconds = await FilePictures.seconds(of: url) }
        return look
    }

    // WHY: A file that only exists in iCloud, or on a server that may sleep, is not worth a wait.
    @concurrent nonisolated private static func facts(of urls: [URL]) async -> (bytes: Int, changed: TimeInterval, isLocal: Bool)? {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .volumeIsLocalKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        let all = urls.prefix(50).compactMap { try? ClipFiles.values(of: $0, keys) }
        guard let first = all.first else { return nil }
        return (all.reduce(0) { $0 + ($1.fileSize ?? 0) }, first.contentModificationDate?.timeIntervalSince1970 ?? 0,
                first.volumeIsLocal != false && (first.isUbiquitousItem != true || first.ubiquitousItemDownloadingStatus == .current))
    }

    static func requestFolders() {
        Task.detached {
            for folder in [FileManager.SearchPathDirectory.desktopDirectory, .documentDirectory, .downloadsDirectory] {
                for url in FileManager.default.urls(for: folder, in: .userDomainMask) { _ = try? FileManager.default.contentsOfDirectory(atPath: url.path) }
            }
        }
    }
}
