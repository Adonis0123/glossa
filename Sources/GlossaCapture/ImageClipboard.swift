import AppKit
import GlossaCore
import ImageIO
import Synchronization
import UniformTypeIdentifiers

// WHY: One clipboard writer per app. The most recent copy wins, even if an earlier PNG is larger.
@MainActor
package final class ImageClipboard {
    package enum Result: Equatable, Sendable { case copied, superseded, failed }
    package typealias Encoder = @Sendable (CGImage) async throws -> Data
    private let pasteboard: NSPasteboard
    private let encode: Encoder?
    private var pending: Task<Void, Never>?
    private var latest = 0

    // WHY: Taken when the user copies. The picture may still need rendering, and whatever is copied meanwhile is newer.
    package struct Claim: Sendable {
        fileprivate let id: Int
        fileprivate let baseline: Int
    }

    package init(_ pasteboard: NSPasteboard = .general, encode: Encoder? = nil) {
        self.pasteboard = pasteboard
        self.encode = encode
    }

    package func claim() -> Claim {
        pending?.cancel()
        latest += 1
        return Claim(id: latest, baseline: pasteboard.changeCount)
    }

    // WHY: `scale` is pixels per point. A CGImage does not carry it, and guessing from a display would shrink a copied 1x picture.
    @discardableResult
    package func copy(_ image: CGImage, text: String? = nil, claim: Claim? = nil, scale: CGFloat = 1, completion: @escaping @MainActor (Result) -> Void) -> Task<Void, Never> {
        let claim = claim ?? self.claim(), baseline = claim.baseline
        // WHY: A slow older render must not cancel the newer copy that replaced it.
        guard claim.id == latest, pasteboard.changeCount == baseline else { return Task { completion(.superseded) } }
        let item = NSPasteboardItem()
        guard item.setString(AppIdentity.bundleID, forType: .init("org.nspasteboard.source")) else { return Task { completion(.failed) } }
        let task: Task<Void, Never>
        if let encode {
            // WHY: An arbitrary encoder can fail or suspend indefinitely. Only promise our own bounded ImageIO operation.
            task = Task(priority: .userInitiated) { [pasteboard] in
                guard !Task.isCancelled else { return completion(.superseded) }
                let data = try? await encode(image)
                guard !Task.isCancelled, pasteboard.changeCount == baseline else { return completion(.superseded) }
                guard let data, !data.isEmpty, item.setData(data, forType: .png) else { return completion(.failed) }
                if let text { item.setString(text, forType: .string) }
                completion(Self.publish(item, to: pasteboard, baseline: baseline))
            }
        } else {
            guard !image.isMask, item.setDataProvider(ClipboardPNG(image, scale: scale), forTypes: [.png]) else {
                return Task { completion(.failed) }
            }
            if let text { item.setString(text, forType: .string) }
            let result = Self.publish(item, to: pasteboard, baseline: baseline)
            let published = pasteboard.changeCount
            task = Task(priority: .userInitiated) { [pasteboard] in
                guard result == .copied else { return completion(result) }
                // WHY: Pasteboard registration makes the promise readable immediately, even for a noisy 4K PNG.
                guard !Task.isCancelled, pasteboard.changeCount == published else { return completion(.superseded) }
                completion(.copied)
            }
        }
        pending = task
        return task
    }

    private static func publish(_ item: NSPasteboardItem, to pasteboard: NSPasteboard, baseline: Int) -> Result {
        guard pasteboard.changeCount == baseline else { return .superseded }
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        return pasteboard.writeObjects([item]) ? .copied : .failed
    }

    @concurrent
    package nonisolated static func png(_ image: CGImage, scale: CGFloat = 1, forClipboard: Bool = false) async throws -> Data {
        try Task.checkCancellation()
        return try encodePNG(image, scale: scale, forClipboard: forClipboard)
    }

    fileprivate nonisolated static func encodePNG(_ image: CGImage, scale: CGFloat, forClipboard: Bool) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        // WHY: Other apps divide pixels by this density, so a Retina capture pastes at the size it had on screen.
        let density = 72 * (scale.isFinite && scale > 0 ? scale : 1)
        var options: [CFString: Any] = [kCGImagePropertyDPIWidth: density, kCGImagePropertyDPIHeight: density]
        // WHY: One PNG filter reduces clipboard latency. Exported images still benefit from adaptive compression.
        if forClipboard {
            options[kCGImagePropertyPNGDictionary] = [kCGImagePropertyPNGCompressionFilter: IMAGEIO_PNG_FILTER_UP]
        }
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }
}

// WHY: Publish the PNG type before Copy returns. An immediate Paste requests this exact image, even while it is encoding.
private final class ClipboardPNG: NSObject, NSPasteboardItemDataProvider, Sendable {
    private let done = DispatchGroup()
    private let bytes = Mutex<Data?>(nil)

    init(_ image: CGImage, scale: CGFloat) {
        super.init()
        DispatchQueue.global(qos: .userInitiated).async(group: done) { [self] in
            let data = try? ImageClipboard.encodePNG(image, scale: scale, forClipboard: true)
            bytes.withLock { $0 = data }
        }
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .png else { return }
        // WHY: The provider callback is synchronous. The encoder runs on a separate queue and never calls AppKit.
        done.wait()
        if let data = bytes.withLock({ $0 }) { item.setData(data, forType: type) }
    }
}
