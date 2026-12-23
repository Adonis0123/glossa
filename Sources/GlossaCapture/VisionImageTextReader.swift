import AppKit
import CoreGraphics
import Foundation
import GlossaCore
import Vision

public struct VisionImageTextReader: ImageTextReading {
    public init() {}

    public func lines(in image: CGImage) async throws -> [RecognizedLine] {
        // WHY: Avoid processing two large screenshots at once while Vision loads its model.
        let small = image.height > 0 && image.width <= 3_000_000 / image.height
        let lines = try await Self.readCapture(after: small ? .milliseconds(850) : nil) { detect in
            let lines = try await ScreenTextReader.lines(in: image) { try await Self.recognize($0, detectLanguage: detect) }
            guard !detect, small, !Task.isCancelled,
                  lines.contains(where: { LatinWordBoundaries.needsReview($0.text) }),
                  let english = try? await Self.recognize(image, englishOnly: true) else { return lines }
            return LatinWordBoundaries.reconcile(lines, with: english)
        }
        guard !lines.isEmpty else { throw CaptureError.noText }
        return lines
    }

    // WHY: Blank pixels skip language selection. Use a fixed local sample to warm the detector.
    static func prepare(_ text: String = "Select text to translate.", detectingLanguage: Bool) async -> Bool {
        guard let context = CGContext(data: nil, width: 320, height: 56, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        let sample = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 23)])
        context.textPosition = CGPoint(x: 12, y: 18)
        CTLineDraw(CTLineCreateWithAttributedString(sample), context)
        guard let image = context.makeImage(),
              let lines = try? await recognize(image, detectLanguage: detectingLanguage),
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

    // WHY: After installing Glossa or updating macOS the system compiles the accurate models for many seconds. The fast one is ready at once but reads only Latin text.
    static func quickLines(in image: CGImage) async throws -> [OCRLine] {
        try await recognize(image, englishOnly: true, level: .fast)
    }

    // WHY: Automatic detection preserves English spacing. A late result must never replace a user’s selection.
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
                // WHY: An empty or failed backup cannot rule out another language.
                inconclusive = result
            case .slow: break
            }
            if backup == nil { backup = start(automatic: false) }
        }
        throw CancellationError()
    }

    static func recognize(_ image: CGImage, detectLanguage: Bool = false, englishOnly: Bool = false,
                          level: RecognizeTextRequest.RecognitionLevel = .accurate) async throws -> [OCRLine] {
        try Task.checkCancellation()
        var request = RecognizeTextRequest()
        request.recognitionLevel = level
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

    // WHY: Vision can misread a toolbar icon as accented letters and skew language detection. Require two clean examples.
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

    // WHY: A sans-serif I can look like a lowercase l. Require corroborating context and preserve hit-test offsets.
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
