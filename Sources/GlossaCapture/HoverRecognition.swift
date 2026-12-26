import CoreGraphics
import Foundation
import GlossaCore
import Synchronization

// WHY: Only recognition can be reused. The screen may change between presses.
package final class HoverRecognition: Sendable {
    private struct Frame: Equatable {
        let width: Int
        let height: Int
        let rowBytes: Int
        let bits: Int
        let channels: Int
        let bitmap: UInt32
        // WHY: Many displays use an unnamed profile, so compare the profile itself.
        let colorSpace: CGColorSpace
        let pixels: Data

        init?(_ image: CGImage) {
            let limit = 4 * 1024 * 1024
            guard image.height > 0, image.bytesPerRow > 0, image.bytesPerRow <= limit / image.height,
                  let space = image.colorSpace, let raw = image.dataProvider?.data,
                  CFDataGetLength(raw) == image.bytesPerRow * image.height else { return nil }
            width = image.width
            height = image.height
            rowBytes = image.bytesPerRow
            bits = image.bitsPerPixel
            channels = image.bitsPerComponent
            bitmap = image.bitmapInfo.rawValue
            colorSpace = space
            pixels = raw as Data
        }
    }

    private struct Reading {
        let lines: [OCRLine]
        let size: CGSize
    }

    private struct Entry {
        let region: CGRect
        let frame: Frame
        let automatic: Reading?
        var bilingual: Reading?
        let deadline: ContinuousClock.Instant
    }

    private struct State {
        var enabled = false
        var detectsLanguage = false
        var entry: Entry?
        var generation = 0
        var expiry: Task<Void, Never>?

        mutating func invalidate() {
            generation &+= 1
            expiry?.cancel()
            expiry = nil
            entry = nil
        }
    }

    private let state = Mutex(State())
    private let lifetime: Duration

    package init(lifetime: Duration = .seconds(2)) { self.lifetime = lifetime }

    // WHY: The first use after installing Glossa or updating macOS compiles each model for many seconds. The bilingual one alone can already serve lookups.
    package func prepare() async {
        _ = await VisionImageTextReader.prepare(detectingLanguage: false)
        guard !Task.isCancelled, await VisionImageTextReader.prepare(detectingLanguage: true), !Task.isCancelled else { return }
        languageDetectorReady()
        // WHY: Icons and cut-off lines can pass for Arabic or Hindi. Their separate models would then compile during a screenshot.
        for sample in ["حدد النص للترجمة.", "अनुवाद के लिए पाठ चुनें।"] where !Task.isCancelled {
            _ = await VisionImageTextReader.prepare(sample, detectingLanguage: true)
        }
    }

    func languageDetectorReady() {
        state.withLock {
            $0.invalidate()
            $0.detectsLanguage = true
        }
    }

    package func reset(enabled: Bool) {
        state.withLock {
            $0.invalidate()
            $0.enabled = enabled
        }
    }

    func region(at point: CGPoint, display: CGRect) -> CGRect {
        let normal = OCRGeometry.region(around: point, display: display)
        guard let previous = state.withLock({ $0.entry }), previous.deadline > .now,
              display.contains(previous.region), previous.region.size == normal.size,
              abs(previous.region.midX - normal.midX) <= normal.width / 5,
              abs(previous.region.midY - normal.midY) <= normal.height / 5 else { return normal }
        return previous.region
    }

    // WHY: Vision misses small text on 1× displays. Enlarge only the pointer crop
    // after comparing the original pixels. The cold-start check uses a different scale.
    static func recognitionImage(_ image: CGImage, region: CGRect, confirming: Bool = false) -> CGImage {
        let scale: CGFloat = confirming ? 3 : 2
        let width = region.width * scale, height = region.height * scale
        guard region.width <= OCRGeometry.regionSize.width, region.height <= OCRGeometry.regionSize.height,
              CGFloat(image.width) < width, CGFloat(image.height) < height,
              let context = CGContext(data: nil, width: Int(width.rounded()), height: Int(height.rounded()), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        return context.makeImage() ?? image
    }

    func text(
        at point: CGPoint, in image: CGImage, region: CGRect,
        recognize: @Sendable (CGImage, Bool) async throws -> [OCRLine] = {
            try await VisionImageTextReader.recognize($0, detectLanguage: $1)
        }
    ) async throws -> SourceText? {
        try Task.checkCancellation()
        let (generation, enabled, detectsLanguage) = state.withLock {
            $0.generation &+= 1
            return ($0.generation, $0.enabled, $0.detectsLanguage)
        }
        let frame = enabled ? Frame(image) : nil
        let cached: Entry? = state.withLock { state in
            guard state.generation == generation, let previous = state.entry else { return nil }
            if previous.region == region, previous.frame == frame, previous.deadline > .now { return previous }
            state.expiry?.cancel()
            state.entry = nil
            return nil
        }
        try Task.checkCancellation()
        var prepared: CGImage?
        func read(automatic: Bool) async throws -> Reading {
            let input = prepared ?? Self.recognitionImage(image, region: region)
            prepared = input
            return Reading(lines: try await recognize(input, automatic), size: CGSize(width: input.width, height: input.height))
        }
        func locate(_ reading: Reading) -> SourceText? {
            OCRPointerTextReader.locate(point, region: region, imageSize: reading.size, lines: reading.lines)
        }

        // WHY: Automatic detection can omit the pointed word. Keep both readings so moving the
        // pointer can still find other languages, and never run the bilingual model twice.
        var automatic = cached?.automatic
        if cached == nil, detectsLanguage {
            do { automatic = try await read(automatic: true) }
            catch is CancellationError { throw CancellationError() }
            catch { automatic = nil }
            try Task.checkCancellation()
        }
        var result = automatic.flatMap(locate)
        var bilingual = cached?.bilingual
        if result == nil {
            if bilingual == nil { bilingual = try await read(automatic: false) }
            try Task.checkCancellation()
            result = bilingual.flatMap(locate)
        }
        guard let frame else { return result }
        state.withLock { state in
            guard state.generation == generation, state.enabled else { return }
            if cached != nil {
                // WHY: Enriching a hit must not extend the original pixel retention deadline.
                state.entry?.bilingual = bilingual
                return
            }
            let deadline = ContinuousClock.now.advanced(by: lifetime)
            state.expiry?.cancel()
            state.entry = Entry(region: region, frame: frame, automatic: automatic, bilingual: bilingual, deadline: deadline)
            state.expiry = Task { [weak self] in
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                self?.state.withLock {
                    if $0.entry?.deadline == deadline { $0.entry = nil }
                }
            }
        }
        return result
    }
}
