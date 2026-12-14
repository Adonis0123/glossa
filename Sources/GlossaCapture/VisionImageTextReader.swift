import AppKit
import CoreGraphics
import Foundation
import GlossaCore
import Vision

/// Recognises text in an image with Vision for Image Translate and OCR Hover Translate.
public struct VisionImageTextReader: ImageTextReading {
    public init() {}

    public func lines(in image: CGImage) async throws -> [RecognizedLine] {
        // A second accurate pass is cheap for a crop. Never run two large
        // screenshots in parallel while Vision is loading its language model.
        let small = image.height > 0 && image.width <= 3_000_000 / image.height
        let lines = try await Self.readCapture(after: small ? .milliseconds(850) : nil) { detect in
            let lines = try await Self.recognize(image, detectLanguage: detect)
            guard !detect, small, !Task.isCancelled,
                  lines.contains(where: { LatinWordBoundaries.needsReview($0.text) }),
                  let english = try? await Self.recognize(image, englishOnly: true) else { return lines }
            return LatinWordBoundaries.reconcile(lines, with: english)
        }
        guard !lines.isEmpty else { throw CaptureError.noText }
        return lines
    }

    /// Blank pixels skip language selection. Warm the detector using only a fixed local sample.
    static func prepareLanguageDetection() async -> Bool {
        guard let context = CGContext(data: nil, width: 320, height: 56, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        let sample = NSAttributedString(string: "Select text to translate.", attributes: [.font: NSFont.systemFont(ofSize: 23)])
        context.textPosition = CGPoint(x: 12, y: 18)
        CTLineDraw(CTLineCreateWithAttributedString(sample), context)
        guard let image = context.makeImage(),
              let lines = try? await recognize(image, detectLanguage: true),
              !lines.isEmpty, !Task.isCancelled else { return false }
        return true
    }

    static func pointerLines(in image: CGImage, detectingLanguage: Bool) async throws -> [OCRLine] {
        if detectingLanguage {
            do {
                let lines = try await recognize(image, detectLanguage: true)
                if !lines.isEmpty { return lines }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // A language-specific model can fail even with the bilingual model installed.
            }
        }
        try Task.checkCancellation()
        return try await recognize(image)
    }

    /// Automatic detection keeps English word boundaries. On a slow cold start
    /// give the installed bilingual model one chance, without waiting for a
    /// losing Vision request to acknowledge cancellation. Never replace a
    /// user's selection with a later result.
    static func readCapture(
        after delay: Duration?,
        recognize: @escaping @Sendable (Bool) async throws -> [OCRLine]
    ) async throws -> [OCRLine] {
        try Task.checkCancellation()
        enum Event {
            case slow
            case finished(automatic: Bool, Result<[OCRLine], Error>)
        }
        let (events, output) = AsyncStream<Event>.makeStream()
        func start(automatic: Bool) -> Task<Void, Never> {
            Task {
                guard !Task.isCancelled else { return }
                do {
                    let lines = try await recognize(automatic)
                    output.yield(.finished(automatic: automatic, .success(lines)))
                } catch {
                    output.yield(.finished(automatic: automatic, .failure(error)))
                }
            }
        }
        let primary = start(automatic: true)
        let timer = delay.map { limit in
            Task {
                do { try await Task.sleep(for: limit) } catch { return }
                output.yield(.slow)
            }
        }
        var backup: Task<Void, Never>?
        defer {
            output.finish()
            primary.cancel()
            timer?.cancel()
            backup?.cancel()
        }
        var failed = false
        var inconclusive: Result<[OCRLine], Error>?
        for await event in events {
            try Task.checkCancellation()
            switch event {
            case .finished(true, .success(let lines)):
                return lines
            case .finished(true, .failure(let error)):
                if error is CancellationError { throw error }
                if let inconclusive { return try inconclusive.get() }
                failed = true
            case .finished(false, let result):
                if failed { return try result.get() }
                if let lines = try? result.get(), !lines.isEmpty { return lines }
                // An empty or failed backup cannot rule out another language.
                inconclusive = result
            case .slow: break
            }
            if backup == nil { backup = start(automatic: false) }
        }
        throw CancellationError()
    }

    /// Lines in reading order, boxes in image pixels with the origin at the top-left.
    static func recognize(_ image: CGImage, detectLanguage: Bool = false, englishOnly: Bool = false) async throws -> [OCRLine] {
        try Task.checkCancellation()
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = detectLanguage
        let languages = englishOnly ? ["en-US"] : ["zh-Hans", "en-US"]
        request.recognitionLanguages = languages.map { Locale.Language(identifier: $0) }
        let observations = try await request.perform(on: image)
        let size = CGSize(width: image.width, height: image.height)
        let lines: [OCRLine] = observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first, !candidate.string.isEmpty else { return nil }
            let box = observation.boundingBox.toImageCoordinates(size, origin: .upperLeft)
            let segments = Self.segments(of: candidate, imageSize: size)
            return OCRLine(text: candidate.string, box: box, segments: segments)
        }
        let ordered = OCRGeometry.readingOrder(lines.map(\.box)).map { lines[$0] }
        return resolvingInitials(in: resolvingLeadingIcons(in: ordered))
    }

    /// Vision can decode one toolbar icon as several accented letters, which
    /// steers the entire label to the wrong language. Require two clean copies
    /// of the same label. A plausible word or a unique label stays untouched.
    static func resolvingLeadingIcons(in lines: [OCRLine]) -> [OCRLine] {
        guard lines.count >= 3 else { return lines }
        var counts: [String: Int]?
        return lines.map { line in
            guard line.segments.count >= 3, let first = line.segments.first,
                  first.range.lowerBound == 0, (4...8).contains(first.range.count),
                  first.box.width > 0, first.box.width <= first.box.height * 1.12,
                  first.box.width < first.box.height * CGFloat(first.range.count) * 0.27 else { return line }
            let second = line.segments[1]
            let offset = second.range.lowerBound
            guard offset > first.range.upperBound, second.box.minX >= first.box.maxX,
                  second.box.minX < line.box.maxX, offset < line.text.count,
                  line.text.dropFirst(first.range.count).prefix(offset - first.range.count).allSatisfy(\.isWhitespace)
            else { return line }
            let prefix = String(line.text.prefix(first.range.count))
            let marks = prefix.decomposedStringWithCanonicalMapping.unicodeScalars.filter {
                $0.properties.generalCategory == .nonspacingMark
            }
            guard marks.count >= 3,
                  Dictionary(grouping: marks, by: { $0 }).values.contains(where: { $0.count > first.range.count / 2 })
            else { return line }
            let label = String(line.text.dropFirst(offset))
            if counts == nil { counts = lines.reduce(into: [:]) { $0[$1.text, default: 0] += 1 } }
            guard counts?[label, default: 0] ?? 0 >= 2 else { return line }
            var box = line.box
            box.size.width = line.box.maxX - second.box.minX
            box.origin.x = second.box.minX
            let segments = line.segments.dropFirst().map {
                OCRLine.Segment(range: ($0.range.lowerBound - offset)..<($0.range.upperBound - offset), box: $0.box)
            }
            return OCRLine(text: label, box: box, segments: segments)
        }
    }

    /// A sans-serif capital I may be recognised as a lowercase L. Require an
    /// independent spelling nearby and article + noun context. Never touch a
    /// standalone name or change the segment offsets used for hit testing.
    static func resolvingInitials(in lines: [OCRLine]) -> [OCRLine] {
        guard lines.contains(where: { $0.text.contains("Al") }) else { return lines }
        let confirmed = Set(lines.indices.filter { index in
            lines[index].text.contains("AI") &&
                lines[index].text.range(of: #"(?<![A-Za-z0-9_])AI(?![A-Za-z0-9_])"#, options: .regularExpression) != nil
        })
        guard !confirmed.isEmpty else { return lines }
        var result = lines
        for index in lines.indices where lines[index].text.contains("Al") {
            guard (max(0, index - 3)...min(lines.count - 1, index + 3)).contains(where: confirmed.contains) else { continue }
            result[index].text = lines[index].text.replacingOccurrences(
                of: #"\b([Aa]n[ \t]+)Al(?=[ \t]+[a-z]{2,}\b)"#, with: "$1AI", options: .regularExpression
            )
        }
        return result
    }

    /// Word boxes for one candidate, by Character offset.
    static func segments(of candidate: RecognizedText, imageSize: CGSize) -> [OCRLine.Segment] {
        let text = candidate.string
        var segments: [OCRLine.Segment] = []
        var cursor = text.startIndex
        var offset = 0
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { _, range, _, _ in
            guard let box = candidate.boundingBox(for: range)?.boundingBox.toImageCoordinates(imageSize, origin: .upperLeft) else { return }
            let lower = offset + text.distance(from: cursor, to: range.lowerBound)
            let upper = lower + text.distance(from: range.lowerBound, to: range.upperBound)
            cursor = range.upperBound
            offset = upper
            segments.append(.init(range: lower..<upper, box: box))
        }
        return segments
    }
}
