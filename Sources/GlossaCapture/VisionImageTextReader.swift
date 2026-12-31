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

    @concurrent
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
        let lines: [OCRLine] = try observations.compactMap { observation in
            try Task.checkCancellation()
            guard let candidate = observation.topCandidates(1).first, candidate.string.contains(where: { !$0.isWhitespace }) else { return nil }
            let box = observation.boundingBox.toImageCoordinates(size, origin: .upperLeft)
            guard !box.isEmpty, !box.isInfinite else { return nil }
            let segments = Self.segments(in: candidate.string) { range in
                candidate.boundingBox(for: range)?.boundingBox.toImageCoordinates(size, origin: .upperLeft)
            }
            return OCRLine(text: candidate.string, box: box, segments: segments)
        }
        try Task.checkCancellation()
        let ordered = OCRGeometry.readingOrder(lines.map(\.box)).map { lines[$0] }
        return resolvingInitials(in: resolvingLeadingIcons(in: ordered))
    }

    // WHY: Vision can misread a toolbar icon as accented letters and skew language detection. Require two clean examples.
    static func resolvingLeadingIcons(in lines: [OCRLine]) -> [OCRLine] {
        guard lines.count >= 3 else { return lines }
        var counts: [String: Int]?
        return lines.map { line in
            let prefix = String(line.text.prefix(while: { !$0.isWhitespace }))
            guard (4...8).contains(prefix.count), line.segments.first?.range.lowerBound == 0 else { return line }
            let icon = line.segments.prefix { $0.range.upperBound <= prefix.count }
            let box = icon.reduce(CGRect.null) { $0.union($1.box) }
            let rest = line.segments.dropFirst(icon.count)
            guard icon.last?.range.upperBound == prefix.count,
                  box.width > 0, box.width <= box.height * 1.12, box.width < box.height * CGFloat(prefix.count) * 0.27,
                  rest.count >= 2, let second = rest.first else { return line }
            let offset = second.range.lowerBound
            guard offset > prefix.count, second.box.minX >= box.maxX,
                  second.box.minX < line.box.maxX, offset < line.text.count,
                  line.text.dropFirst(prefix.count).prefix(offset - prefix.count).allSatisfy(\.isWhitespace)
            else { return line }
            let marks = prefix.decomposedStringWithCanonicalMapping.unicodeScalars.filter {
                $0.properties.generalCategory == .nonspacingMark
            }
            guard marks.count >= 3,
                  Dictionary(grouping: marks, by: { $0 }).values.contains(where: { $0.count > prefix.count / 2 })
            else { return line }
            let label = String(line.text.dropFirst(offset))
            if counts == nil { counts = lines.reduce(into: [:]) { $0[$1.text, default: 0] += 1 } }
            guard counts?[label, default: 0] ?? 0 >= 2 else { return line }
            var bounds = line.box
            bounds.size.width = line.box.maxX - second.box.minX
            bounds.origin.x = second.box.minX
            let segments = rest.map {
                OCRLine.Segment(range: ($0.range.lowerBound - offset)..<($0.range.upperBound - offset), box: $0.box)
            }
            return OCRLine(text: label, box: bounds, segments: segments)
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

    static func segments(in text: String, box: (Range<String.Index>) -> CGRect?) -> [OCRLine.Segment] {
        let indices = Array(text.indices) + [text.endIndex]
        var segments: [OCRLine.Segment] = []
        segments.reserveCapacity(indices.count - 1)
        var run: (start: Int, box: CGRect)?
        func flush(_ end: Int) {
            guard let group = run else { return }
            run = nil
            if group.start + 1 == end {
                segments.append(.init(range: group.start..<end, box: group.box))
                return
            }
            let word = String(text[indices[group.start]..<indices[end]])
            let stops = caretStops(in: word, box: group.box)
            for index in group.start..<end {
                let offset = index - group.start
                let a = stops[offset], b = stops[offset + 1]
                let rect = CGRect(x: min(a, b), y: group.box.minY, width: abs(b - a), height: group.box.height)
                if !rect.isEmpty { segments.append(.init(range: index..<(index + 1), box: rect)) }
            }
        }
        for offset in 0..<(indices.count - 1) {
            if Task.isCancelled { return [] }
            let range = indices[offset]..<indices[offset + 1]
            // WHY: A Vision space can be .zero, or a zero-area box at the bottom after the origin flip.
            guard let rect = box(range), rect != .zero, !rect.isEmpty, !rect.isInfinite,
                  rect.minX.isFinite, rect.maxX.isFinite, rect.minY.isFinite, rect.maxY.isFinite,
                  !text[range.lowerBound].isWhitespace else { flush(offset); continue }
            if run?.box != rect {
                flush(offset)
                run = (offset, rect)
            }
        }
        flush(indices.count - 1)
        return segments
    }

    // WHY: Accurate Vision can give every letter the word's box. Core Text indexes UTF-16, while the selection indexes whole Characters.
    private static func caretStops(in text: String, box: CGRect) -> [CGFloat] {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 14)]))
        var positions = text.indices.map { CTLineGetOffsetForStringIndex(line, $0.utf16Offset(in: text), nil) }
        positions.append(CTLineGetOffsetForStringIndex(line, text.utf16.count, nil))
        let reversed = positions[0] > positions[positions.count - 1]
        let widths = zip(positions, positions.dropFirst()).map { abs($1 - $0) }
        let fallback = max(widths.reduce(0, +) / CGFloat(widths.count), 1)
        let advances = widths.map { $0.isFinite && $0 > 0 ? $0 : fallback }
        let total = advances.reduce(0, +)
        var distance: CGFloat = 0
        return [reversed ? box.maxX : box.minX] + advances.map { width in
            distance += width
            let delta = box.width * min(1, distance / total)
            return reversed ? box.maxX - delta : box.minX + delta
        }
    }
}
