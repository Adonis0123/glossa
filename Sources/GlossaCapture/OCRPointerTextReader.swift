import CoreGraphics
import Foundation
import GlossaCore

/// Reads the sentence under the pointer from a screenshot around it, for apps Accessibility cannot read.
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
        let lines = try await recognition.lines(in: image, region: region)
        try Task.checkCancellation()
        guard let text = Self.locate(point, region: region, imageSize: CGSize(width: image.width, height: image.height), lines: lines) else {
            throw CaptureError.noText
        }
        return text
    }

    /// Point → line → character → sentence, with no I/O.
    static func locate(_ point: CGPoint, region: CGRect, imageSize: CGSize, lines: [OCRLine]) -> SourceText? {
        let pixel = OCRGeometry.imagePoint(point, region: region, imageSize: imageSize)
        guard let lineIndex = OCRGeometry.lineIndex(at: pixel, boxes: lines.map(\.box)) else { return nil }
        let line = lines[lineIndex]
        let offset: Int
        if line.segments.isEmpty {
            // Vision can return the line but no word rectangles. Only an isolated word is unambiguous.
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

/// Hover Translate's reader: Accessibility first, OCR when Accessibility fails or finds nothing.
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
