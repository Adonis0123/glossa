import AppKit
import GlossaCore
import ImageIO
import UniformTypeIdentifiers

// WHY: Decoding runs off the main thread and at the size shown, so scrolling never waits for a large screenshot.
@MainActor
enum ClipPanelImages {
    static let row = CGSize(width: 92, height: 58)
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

    static func picture(_ items: [PasteboardItemSnapshot], fallback: () async -> Data?) async -> CGImage? {
        for shape in items.flatMap(\.representations) where UTType(shape.type)?.conforms(to: .image) == true {
            if let image = await decode(shape.data, longest: 1_600) { return image }
        }
        guard let data = await fallback() else { return nil }
        return await decode(data, longest: 1_600)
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

    @concurrent nonisolated static func size(of urls: [URL]) async -> Int? {
        let sizes = urls.prefix(50).compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
        return sizes.isEmpty ? nil : sizes.reduce(0, +)
    }
}
