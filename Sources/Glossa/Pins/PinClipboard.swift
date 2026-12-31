import AppKit
import GlossaCore
import ImageIO
import UniformTypeIdentifiers

enum PinColorText {
    // WHY: Six bare digits are far more often a login code than a colour, and a code pinned as a swatch cannot be read.
    static func parse(_ text: String) -> InkColor? {
        let bare = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard bare.count != 6 || !bare.allSatisfy(\.isHexDigit) else { return nil }
        return ColorText.parse(text)
    }

    static func string(_ color: InkColor) -> String {
        guard color.alpha < 1 else { return color.hexText }
        return "rgba(\(ColorText.channels(color)), \(color.alpha.formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US_POSIX")))))"
    }
}

@MainActor
enum PinClipboard {
    enum Content {
        case nothing
        // WHY: An image is there but too large or damaged. "Nothing to pin" would be wrong.
        case unreadable
        case image(CGImage)
        case color(InkColor)
        case text(String, styled: NSAttributedString?)
    }

    nonisolated static let maxBytes = 256 * 1024 * 1024
    nonisolated static let maxPixels = 64 * 1024 * 1024
    private static let maxStyledBytes = 2 * 1024 * 1024

    static func read(_ board: NSPasteboard) async -> Content {
        let types = board.types ?? []
        // WHY: Password managers mark secrets this way. A pin would keep one on screen and in later captures.
        guard !types.contains(.init("org.nspasteboard.ConcealedType")) else { return .nothing }
        let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        // WHY: Finder adds the file's icon as an image. The file itself must win, or a copied photo pins as an icon.
        if let file = files.first {
            if UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true {
                return await ImageFile.read(file).map(Content.image) ?? .unreadable
            }
        } else if let type = imageType(in: types) {
            guard let data = board.data(forType: type) else { return .unreadable }
            return await decode(data).map(Content.image) ?? .unreadable
        }
        guard let text = board.string(forType: .string), text.contains(where: { !$0.isWhitespace }) else { return .nothing }
        if let color = PinColorText.parse(text) { return .color(color) }
        // WHY: HTML is left out on purpose. AppKit's HTML importer can load remote images.
        let styled = board.data(forType: .rtf).flatMap { $0.count <= maxStyledBytes ? NSAttributedString(rtf: $0, documentAttributes: nil) : nil }
        return .text(text, styled: styled)
    }

    private static func imageType(in types: [NSPasteboard.PasteboardType]) -> NSPasteboard.PasteboardType? {
        if let common = [.png, .tiff].first(where: types.contains) { return common }
        return types.first { UTType($0.rawValue).map { $0.conforms(to: .image) && !$0.conforms(to: .svg) } ?? false }
    }

    // WHY: The header gives the size, so an oversized image is refused before any pixel is decoded.
    @concurrent
    nonisolated static func decode(_ data: Data) async -> CGImage? {
        guard !data.isEmpty, data.count <= maxBytes, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= maxPixels / height, !Task.isCancelled else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: max(width, height),
        ] as CFDictionary)
    }
}
