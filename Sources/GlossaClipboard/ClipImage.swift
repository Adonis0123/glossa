import Foundation
import GlossaCore
import ImageIO
import UniformTypeIdentifiers

enum ClipImage {
    static let thumbnailSide = 480

    static func isImage(_ type: String) -> Bool { UTType(type)?.conforms(to: .image) == true }

    static func pixelSize(_ data: Data) -> ClipPixelSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return ClipPixelSize(width: width, height: height)
    }

    static func thumbnail(_ data: Data) -> Data? {
        // WHY: ImageIO scales while it reads, so a 5K screenshot never sits decoded in memory.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnailSide, kCGImageSourceShouldCache: false,
        ]
        let output = NSMutableData()
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}
