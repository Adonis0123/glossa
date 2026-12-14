import CoreGraphics
import Foundation
import GlossaCore
import Synchronization
import Testing
@testable import GlossaCapture

private let crop = CGRect(x: 0, y: 0, width: 100, height: 50)
private func frame(red: CGFloat) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: 100, height: 50, bitsPerComponent: 8, bytesPerRow: 400,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: red, green: 0, blue: 0, alpha: 1)
    context.fill(crop)
    return try #require(context.makeImage())
}

@Test func onlyFreshIdenticalHoverPixelsCanReuseRecognition() async throws {
    let cache = HoverRecognition()
    let runs = Mutex(0)
    let recognize: @Sendable (CGImage, Bool) async throws -> [OCRLine] = { _, _ in
        let n = runs.withLock { $0 += 1; return $0 }
        return [OCRLine(text: String(n), box: crop, segments: [])]
    }
    let red = try frame(red: 1)
    _ = try await cache.lines(in: red, region: crop, recognize: recognize)
    _ = try await cache.lines(in: red, region: crop, recognize: recognize)
    #expect(runs.withLock { $0 } == 2)
    cache.reset(enabled: true)
    let first = try await cache.lines(in: red, region: crop, recognize: recognize)
    let next = try await cache.lines(in: frame(red: 1), region: crop, recognize: recognize)
    #expect(first == next)
    let changed = try await cache.lines(in: frame(red: 0.5), region: crop, recognize: recognize)
    #expect(changed != next)
    let moved = try await cache.lines(in: frame(red: 0.5), region: crop.offsetBy(dx: 5, dy: 0), recognize: recognize)
    #expect(moved != changed)
    cache.reset(enabled: false)
    let cleared = try await cache.lines(in: frame(red: 0.5), region: crop.offsetBy(dx: 5, dy: 0), recognize: recognize)
    #expect(cleared != moved)
}

@Test func expiringAndInvalidatingInFlightHoverReadsNeverResurrectsThem() async throws {
    let cache = HoverRecognition(lifetime: .zero)
    cache.reset(enabled: true)
    let image = try frame(red: 0)
    let runs = Mutex(0)
    for _ in 0..<2 {
        _ = try await cache.lines(in: image, region: crop) { _, _ in runs.withLock { $0 += 1 }; return [] }
    }
    #expect(runs.withLock { $0 } == 2)
    let second = HoverRecognition()
    second.reset(enabled: true)
    _ = try await second.lines(in: image, region: crop) { _, _ in
        second.reset(enabled: true)
        return [OCRLine(text: "discard", box: crop, segments: [])]
    }
    let latest = try await second.lines(in: image, region: crop) { _, _ in [] }
    #expect(latest.isEmpty)
}

@Test func preparingLanguageDetectionReplacesEarlierResultsWithoutChangingPrivacySettings() async throws {
    let recognition = HoverRecognition()
    let image = try frame(red: 1)
    let modes = Mutex<[Bool]>([])
    let read: @Sendable (CGImage, Bool) async throws -> [OCRLine] = { _, automatic in
        modes.withLock { $0.append(automatic) }
        return [OCRLine(text: automatic ? "record" : "recora", box: crop, segments: [])]
    }
    recognition.reset(enabled: true)
    _ = try await recognition.lines(in: image, region: crop, recognize: read)
    recognition.languageDetectorReady()
    let new = try await recognition.lines(in: image, region: crop, recognize: read)
    #expect(new.first?.text == "record")
    _ = try await recognition.lines(in: image, region: crop, recognize: read)
    recognition.reset(enabled: false)
    _ = try await recognition.lines(in: image, region: crop, recognize: read)
    _ = try await recognition.lines(in: image, region: crop, recognize: read)
    #expect(modes.withLock { $0 } == [false, true, true, true])
}

@Test func initialRecognitionCannotRefillTheCacheWhenTheLanguageDetectorBecomesReady() async throws {
    let recognition = HoverRecognition()
    recognition.reset(enabled: true)
    let image = try frame(red: 1)
    _ = try await recognition.lines(in: image, region: crop) { _, automatic in
        #expect(!automatic)
        recognition.languageDetectorReady()
        return [OCRLine(text: "Isay", box: crop, segments: [])]
    }
    let next = try await recognition.lines(in: image, region: crop) { _, automatic in
        #expect(automatic)
        return [OCRLine(text: "I say", box: crop, segments: [])]
    }
    #expect(next.first?.text == "I say")
}

@Test func cancellationDoesNotStartScreenRecognition() async {
    struct CancelledRead: PointerTextReading {
        func sourceText(at point: CGPoint) async throws -> SourceText { throw CancellationError() }
    }
    struct UnexpectedRead: PointerTextReading {
        func sourceText(at point: CGPoint) async throws -> SourceText {
            Issue.record("A cancelled Accessibility query must not trigger a screenshot.")
            throw CaptureError.noText
        }
    }
    let reader = PointerTextReader(accessibility: CancelledRead(), ocr: UnexpectedRead())
    await #expect(throws: CancellationError.self) { try await reader.sourceText(at: .zero) }
}

@Test func protectedTextNeverFallsThroughToARegionCapture() async {
    struct Secure: PointerTextReading {
        func sourceText(at point: CGPoint) async throws -> SourceText { throw AXPointerTextReader.ProtectedField() }
    }
    struct UnexpectedRead: PointerTextReading {
        func sourceText(at point: CGPoint) async throws -> SourceText {
            Issue.record("A secure field must not be recognised from a screenshot.")
            throw CaptureError.noText
        }
    }
    let reader = PointerTextReader(accessibility: Secure(), ocr: UnexpectedRead())
    await #expect(throws: CaptureError.noText) { try await reader.sourceText(at: .zero) }
}
