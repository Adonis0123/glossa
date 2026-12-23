import CoreGraphics
import Foundation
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

    private struct Entry {
        let region: CGRect
        let frame: Frame
        let lines: [OCRLine]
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

    func lines(
        in image: CGImage,
        region: CGRect,
        recognize: @Sendable (CGImage, Bool) async throws -> [OCRLine] = VisionImageTextReader.pointerLines
    ) async throws -> [OCRLine] {
        try Task.checkCancellation()
        let (generation, enabled, detectsLanguage) = state.withLock {
            $0.generation &+= 1
            return ($0.generation, $0.enabled, $0.detectsLanguage)
        }
        guard enabled, let frame = Frame(image) else { return try await recognize(image, detectsLanguage) }
        // WHY: Dropping the old crop before the next Vision request bounds retained screen data even on failure.
        let cached: [OCRLine]? = state.withLock { state in
            guard state.generation == generation, let previous = state.entry else { return nil }
            if previous.region == region, previous.frame == frame, previous.deadline > .now {
                return previous.lines
            }
            state.expiry?.cancel()
            state.entry = nil
            return nil
        }
        try Task.checkCancellation()
        if let cached { return cached }
        let result = try await recognize(image, detectsLanguage)
        try Task.checkCancellation()
        let deadline = ContinuousClock.now.advanced(by: lifetime)
        state.withLock { state in
            guard state.generation == generation, state.enabled else { return }
            state.expiry?.cancel()
            state.entry = Entry(region: region, frame: frame, lines: result, deadline: deadline)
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
