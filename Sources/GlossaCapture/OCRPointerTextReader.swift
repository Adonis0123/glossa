import AppKit
import CoreGraphics
import Foundation
import GlossaCore

public struct OCRPointerTextReader: PointerTextReading {
    private let capturer: ScreenCapturer
    private let recognition: HoverRecognition

    public init(capturer: ScreenCapturer = ScreenCapturer()) {
        self.capturer = capturer
        recognition = HoverRecognition()
    }

    package init(capturer: ScreenCapturer, recognition: HoverRecognition) {
        self.capturer = capturer
        self.recognition = recognition
    }

    public func sourceText(at point: CGPoint) async throws -> SourceText {
        try Task.checkCancellation()
        guard let display = OCRGeometry.display(containing: point, in: ScreenCapturer.displayBounds()) else { throw CaptureError.noText }
        let region = recognition.region(at: point, display: display)
        let image = try await capturer.capture(rect: region)
        try Task.checkCancellation()
        let size = CGSize(width: image.width, height: image.height)
        return try await Self.firstAnswer(after: .milliseconds(900)) {
            let lines = try await recognition.lines(in: image, region: region)
            if let text = Self.locate(point, region: region, imageSize: size, lines: lines) { return text }
            // WHY: Automatic detection can skip small or faint text that the bilingual model reads.
            guard !lines.isEmpty, let text = Self.locate(point, region: region, imageSize: size,
                                                         lines: try await VisionImageTextReader.recognize(image)) else { throw CaptureError.noText }
            return text
        } quick: {
            guard let lines = try? await VisionImageTextReader.quickLines(in: image),
                  let text = Self.locate(point, region: region, imageSize: size, lines: lines),
                  await Self.readsAsEnglish(text.text) else { return nil }
            return text
        }
    }

    // WHY: The quick read only covers a cold start, so it never replaces an accurate answer that arrives in time.
    static func firstAnswer(
        after delay: Duration,
        accurate: @escaping @Sendable () async throws -> SourceText,
        quick: @escaping @Sendable () async -> SourceText?
    ) async throws -> SourceText {
        let (answers, output) = AsyncStream<Result<SourceText, any Error>>.makeStream()
        let main = Task {
            do { output.yield(.success(try await accurate())) } catch { output.yield(.failure(error)) }
        }
        let backup = Task {
            do { try await Task.sleep(for: delay) } catch { return }
            if let text = await quick(), !Task.isCancelled { output.yield(.success(text)) }
        }
        defer {
            output.finish()
            main.cancel()
            backup.cancel()
        }
        for await answer in answers {
            try Task.checkCancellation()
            return try answer.get()
        }
        throw CancellationError()
    }

    // WHY: The quick reader turns Chinese into Latin noise. Wait for the accurate model unless every word is real English.
    @MainActor
    static func readsAsEnglish(_ text: String) -> Bool {
        guard text.contains(where: \.isLetter), text.allSatisfy({ $0.isASCII || $0.isPunctuation }) else { return false }
        let checker = NSSpellChecker.shared
        // WHY: Without an English dictionary the checker reports no mistakes at all.
        guard checker.availableLanguages.contains(where: { $0.hasPrefix("en") }) else { return false }
        return checker.checkSpelling(of: text, startingAt: 0, language: "en", wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).length == 0
    }

    static func locate(_ point: CGPoint, region: CGRect, imageSize: CGSize, lines: [OCRLine]) -> SourceText? {
        let pixel = OCRGeometry.imagePoint(point, region: region, imageSize: imageSize)
        guard let lineIndex = OCRGeometry.lineIndex(at: pixel, boxes: lines.map(\.box)) else { return nil }
        let line = lines[lineIndex]
        let offset: Int
        if line.segments.isEmpty {
            // WHY: Vision can return the line but no word rectangles. Only an isolated word is unambiguous.
            guard line.text.split(whereSeparator: \.isWhitespace).count == 1,
                  let start = line.text.firstIndex(where: { $0.isLetter || $0.isNumber }) else { return nil }
            offset = line.text.distance(from: line.text.startIndex, to: start)
        } else {
            guard let hit = OCRGeometry.characterOffset(atX: pixel.x, segments: line.segments, reach: line.box.height),
                  (0..<line.text.count).contains(hit) else { return nil }
            offset = hit
        }
        let paragraph = OCRGeometry.paragraph(around: lineIndex, in: lines)
        let text = paragraph.text
        guard let index = text.index(text.startIndex, offsetBy: paragraph.lineStart + offset, limitedBy: text.endIndex) else { return nil }
        return SentenceLocator.sourceText(in: text, at: index)
    }
}

public struct PointerTextReader: PointerTextReading {
    private let accessibility: any PointerTextReading
    private let ocr: any PointerTextReading

    public init(accessibility: any PointerTextReading = AXPointerTextReader(), ocr: any PointerTextReading = OCRPointerTextReader()) {
        self.accessibility = accessibility
        self.ocr = ocr
    }

    /// Throws `permissionDenied(.screenRecording)` only when OCR is needed and not permitted.
    public func sourceText(at point: CGPoint) async throws -> SourceText {
        try Task.checkCancellation()
        do {
            let text = try await accessibility.sourceText(at: point)
            if !text.text.isEmpty { return text }
        } catch is AXPointerTextReader.ProtectedField {
            throw CaptureError.noText
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Image-only text and unsupported accessibility attributes use the same OCR route.
        }
        try Task.checkCancellation()
        return try await ocr.sourceText(at: point)
    }
}
