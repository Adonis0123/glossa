import AppKit
import GlossaCore
import ImageIO
import UniformTypeIdentifiers

// WHY: One clipboard writer per app. The most recent copy wins, even if an earlier PNG is larger.
@MainActor
package final class ImageClipboard {
    package enum Result: Equatable, Sendable { case copied, superseded, failed }
    package typealias Encoder = @Sendable (CGImage) async throws -> Data
    private let pasteboard: NSPasteboard
    private let encode: Encoder
    private var pending: Task<Void, Never>?

    package init(_ pasteboard: NSPasteboard = .general, encode: @escaping Encoder = { try await ImageClipboard.png($0, forClipboard: true) }) {
        self.pasteboard = pasteboard
        self.encode = encode
    }

    @discardableResult
    package func copy(_ image: CGImage, completion: @escaping @MainActor (Result) -> Void) -> Task<Void, Never> {
        pending?.cancel()
        let baseline = pasteboard.changeCount
        let task = Task(priority: .userInitiated) { [pasteboard, encode] in
            guard !Task.isCancelled else { return completion(.superseded) }
            let data = try? await encode(image)
            guard !Task.isCancelled, pasteboard.changeCount == baseline else { return completion(.superseded) }
            let item = NSPasteboardItem()
            guard let data, !data.isEmpty, item.setData(data, forType: .png),
                  item.setString(AppIdentity.bundleID, forType: .init("org.nspasteboard.source")) else {
                return completion(.failed)
            }
            guard pasteboard.changeCount == baseline else { return completion(.superseded) }
            pasteboard.prepareForNewContents(with: .currentHostOnly)
            completion(pasteboard.writeObjects([item]) ? .copied : .failed)
        }
        pending = task
        return task
    }

    @concurrent
    package nonisolated static func png(_ image: CGImage, forClipboard: Bool = false) async throws -> Data {
        try Task.checkCancellation()
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        // WHY: One PNG filter reduces clipboard latency. Exported images still benefit from adaptive compression.
        let options: CFDictionary? = forClipboard
            ? [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGCompressionFilter: IMAGEIO_PNG_FILTER_UP]] as CFDictionary
            : nil
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }
}
