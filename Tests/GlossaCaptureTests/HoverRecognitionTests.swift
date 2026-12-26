import CoreGraphics
import Foundation
import GlossaCore
import Synchronization
import Testing
@testable import GlossaCapture

private let crop = CGRect(x: 0, y: 0, width: 100, height: 50)
private func frame(red: CGFloat) throws -> CGImage {
    let display = try #require(CGColorSpace(calibratedRGBWhitePoint: [0.95, 1, 1.09], blackPoint: nil, gamma: [2.2, 2.2, 2.2], matrix: nil)); #expect(display.name == nil)
    let context = try #require(CGContext(data: nil, width: 100, height: 50, bitsPerComponent: 8, bytesPerRow: 400, space: display, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: red, green: 0, blue: 0, alpha: 1)
    context.fill(crop)
    return try #require(context.makeImage())
}

@Test func onlyFreshIdenticalHoverPixelsCanReuseRecognition() async throws {
    let cache = HoverRecognition()
    let runs = Mutex(0)
    func read(_ red: CGFloat, dx: CGFloat = 0) async throws -> String? {
        try await cache.text(at: CGPoint(x: 25, y: 10), in: frame(red: red), region: crop.offsetBy(dx: dx, dy: 0)) { _, _ in
            let n = runs.withLock { $0 += 1; return $0 }
            return [OCRLine(text: "run\(n)", box: crop)]
        }?.text
    }
    #expect(try await read(1) == "run1")
    #expect(try await read(1) == "run2")
    cache.reset(enabled: true)
    #expect(try await read(1) == "run3")
    #expect(try await read(1) == "run3")
    #expect(try await read(0.5) == "run4")
    #expect(try await read(0.5, dx: 5) == "run5")
    cache.reset(enabled: false)
    #expect(try await read(0.5, dx: 5) == "run6")
}

@Test func expiringAndInvalidatingInFlightHoverReadsNeverResurrectsThem() async throws {
    let cache = HoverRecognition(lifetime: .zero)
    cache.reset(enabled: true)
    let image = try frame(red: 0)
    let runs = Mutex(0)
    for _ in 0..<2 {
        _ = try await cache.text(at: .zero, in: image, region: crop) { _, _ in runs.withLock { $0 += 1 }; return [] }
    }
    #expect(runs.withLock { $0 } == 2)
    let second = HoverRecognition()
    second.reset(enabled: true)
    _ = try await second.text(at: .zero, in: image, region: crop) { _, _ in
        second.reset(enabled: true)
        return [OCRLine(text: "discard", box: crop, segments: [])]
    }
    let latest = try await second.text(at: .zero, in: image, region: crop) { _, _ in [] }
    #expect(latest == nil)
}

@Test func initialRecognitionCannotRefillTheCacheWhenTheLanguageDetectorBecomesReady() async throws {
    let recognition = HoverRecognition()
    recognition.reset(enabled: true)
    let image = try frame(red: 1)
    #expect(HoverRecognition.recognitionImage(image, region: CGRect(x: 0, y: 0, width: 50, height: 25)) === image)
    _ = try await recognition.text(at: .zero, in: image, region: crop) { input, automatic in
        #expect(!automatic && input.width == 200 && input.height == 100)
        recognition.languageDetectorReady()
        return [OCRLine(text: "Isay", box: crop, segments: [])]
    }
    let calls = Mutex<[Bool]>([])
    func read(_ x: CGFloat) async throws -> String? {
        try await recognition.text(at: CGPoint(x: x, y: 10), in: image, region: crop) { _, automatic in
            calls.withLock { $0.append(automatic) }
            let box = CGRect(x: automatic ? 0 : 140, y: 0, width: 50, height: 24)
            return [OCRLine(text: automatic ? "first" : "second", box: box)]
        }?.text
    }
    #expect(try await read(5) == "first")
    #expect(calls.withLock { $0 } == [true])
    #expect(try await read(50) == nil)
    #expect(try await read(75) == "second")
    #expect(try await read(5) == "first")
    #expect(calls.withLock { $0 } == [true, false])
    recognition.reset(enabled: false)
    let fallback = try await recognition.text(at: .zero, in: image, region: crop) { _, automatic in
        if automatic { throw CaptureError.noText }
        return [OCRLine(text: "ready", box: crop)]
    }
    #expect(fallback?.text == "ready")
}

@Test func cancelledOrProtectedTextNeverReachesScreenRecognition() async {
    struct FailedRead: PointerTextReading {
        let error: (any Error)?
        func sourceText(at point: CGPoint) async throws -> SourceText {
            if let error { throw error }
            Issue.record("A cancelled query or a secure field must not trigger a screenshot.")
            throw CancellationError()
        }
    }
    func read(_ error: any Error) async throws {
        _ = try await PointerTextReader(accessibility: FailedRead(error: error), ocr: FailedRead(error: nil)).sourceText(at: .zero)
    }
    await #expect(throws: CancellationError.self) { try await read(CancellationError()) }
    await #expect(throws: CaptureError.noText) { try await read(AXPointerTextReader.ProtectedField()) }
}

@Test func theQuickReadOnlyAnswersWhileTheAccurateModelIsStillLoading() async throws {
    let accurate = SourceText(text: "accurate", origin: .hover), quick = SourceText(text: "quick", origin: .hover)
    let ready = try await OCRPointerTextReader.firstAnswer(after: .seconds(60)) { accurate } quick: { quick }
    #expect(ready == accurate)
    let cold = try await OCRPointerTextReader.firstAnswer(after: .zero) { try await Task.sleep(for: .seconds(60)); return accurate } quick: { quick }
    #expect(cold == quick)
    let (gate, open) = AsyncStream<Void>.makeStream()
    let distrusted = try await OCRPointerTextReader.firstAnswer(after: .zero) { for await _ in gate {}; return accurate } quick: { open.finish(); return nil }
    #expect(distrusted == accurate)
    #expect(await OCRPointerTextReader.readsAsEnglish("Release notes improve quality."))
    #expect(await !OCRPointerTextReader.readsAsEnglish("lJff Settings ie Trigger Key F5"))
    func verified(_ word: String, check: String) async throws -> SourceText? {
        await OCRPointerTextReader.quickText(at: .zero, in: try frame(red: 0), region: crop) { input in
            [OCRLine(text: input.width == 200 ? word : check, box: crop)]
        }
    }
    #expect(try await verified("sea", check: "seat") == nil)
    #expect(try await verified("seat", check: "seat")?.focusWord == "seat")
    #expect(try await verified("s8at7", check: "s8at7") == nil)
}
