import CoreGraphics
import Foundation
import GlossaCanvas
import GlossaCore

// WHY: The only way a capture or a pin reaches text or an engine. The pixels are sealed, and the cover names what they no longer say.
struct SnipTextCrop: Sendable {
    let image: CGImage
    let cover: TextCover

    @concurrent
    static func read(_ source: CGImage, annotations: AnnotationDocument, reader: any ImageTextReading) async throws -> [RecognizedLine] {
        let crop = try await sealed(source, annotations: annotations)
        let lines = try await reader.lines(in: crop.image)
        try Task.checkCancellation()
        return crop.cover.visible(lines)
    }

    @concurrent
    static func sealed(_ source: CGImage, annotations: AnnotationDocument) async throws -> Self {
        try Task.checkCancellation()
        let frame = annotations.viewport
        guard !frame.isEmpty, !frame.isInfinite, frame.minX.isFinite, frame.minY.isFinite,
              frame.maxX.isFinite, frame.maxY.isFinite else { throw CaptureError.noText }
        let scale = CGAffineTransform(scaleX: CGFloat(source.width) / frame.width, y: CGFloat(source.height) / frame.height)
        let transform = scale.translatedBy(x: -frame.minX, y: -frame.minY)
        // WHY: A filled shape hides words as a mask does, but its own ink already covers the pixels, so only a mask is painted again.
        var masks: [CGPath] = [], seals: [CGPath] = []
        for node in annotations.nodes where node.coversWords {
            guard let mask = node.coverPath(using: transform), !mask.isEmpty else { throw CaptureError.noText }
            masks.append(mask)
            if case .redact = node.shape { seals.append(mask) }
        }
        let shown: CGImage
        if seals.count == annotations.nodes.count {
            shown = source
        } else {
            guard let flattened = await Canvas.renderer.flatten(annotations, over: source, frame: frame) else { throw CaptureError.noText }
            shown = flattened
        }
        let cover = masks.isEmpty ? TextCover.none : TextCover(masks: masks, reach: CGSize(width: TextCover.reach * transform.a, height: TextCover.reach * transform.d))
        guard !seals.isEmpty else { return Self(image: shown, cover: cover) }
        // WHY: A vision-capable engine may receive the entire image. Seal the pixels before OCR, even if later ink erased a mask.
        guard let context = CGContext.bitmap(width: source.width, height: source.height, space: source.colorSpace) else {
            throw CaptureError.noText
        }
        context.setBlendMode(.copy)
        context.draw(shown, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        context.translateBy(x: 0, y: CGFloat(source.height))
        context.scaleBy(x: 1, y: -1)
        context.setShouldAntialias(false)
        context.setFillColor(gray: 0, alpha: 1)
        context.setStrokeColor(gray: 0, alpha: 1)
        context.setLineJoin(.round)
        context.setLineWidth(2)
        for mask in seals {
            try Task.checkCancellation()
            context.addPath(mask)
            // WHY: The extra pixel seals fractional box edges only. Adding it to word hit testing would hide adjacent lines.
            context.drawPath(using: mask.isRect(nil) ? .fillStroke : .fill)
        }
        guard let sealed = context.makeImage() else { throw CaptureError.noText }
        return Self(image: sealed, cover: cover)
    }
}

// WHY: Vision can guess a whole word from the half a mask leaves visible. The masks stay with the picture, and every reading of it is filtered.
// WHY: Finished paths never change, but Core Graphics does not say so to the compiler.
struct TextCover: @unchecked Sendable {
    // WHY: Vision's boxes are approximate, so a word that ends this close to a mask counts as touched.
    static let reach: CGFloat = 2

    // WHY: Pixels of the picture from its top left, as recognized text uses.
    fileprivate(set) var masks: [CGPath] = []
    fileprivate(set) var reach = CGSize.zero
    static let none = TextCover()
    var isEmpty: Bool { masks.isEmpty }

    private func hides(_ box: CGRect) -> Bool {
        guard !box.isEmpty, !box.isInfinite, box.minX.isFinite, box.minY.isFinite,
              box.maxX.isFinite, box.maxY.isFinite else { return true }
        let bounds = box.insetBy(dx: -reach.width, dy: -reach.height)
        return masks.contains { $0.boundingBoxOfPath.intersects(bounds) && $0.intersects(CGPath(rect: bounds, transform: nil)) }
    }

    func visible(_ lines: [RecognizedLine]) -> [RecognizedLine] { isEmpty ? lines : lines.flatMap(visibleWords) }

    private func visibleWords(_ line: RecognizedLine) -> [RecognizedLine] {
        guard hides(line.box) || line.segments.contains(where: { !$0.box.isEmpty && hides($0.box) }) else { return [line] }
        // WHY: An unboxed substring might be the secret. Rebuild only words with unambiguous character ranges and visible boxes.
        let characters = Array(line.text)
        var hidden = IndexSet(), limit = 0
        for segment in line.segments {
            let range = segment.range
            guard range.lowerBound >= limit, !range.isEmpty, range.upperBound <= characters.count else { return [] }
            if hides(segment.box) { hidden.insert(integersIn: range) }
            for index in limit..<range.lowerBound where !characters[index].isWhitespace { hidden.insert(index) }
            limit = range.upperBound
        }
        if limit < characters.count { hidden.insert(integersIn: limit..<characters.count) }
        // WHY: Splitting a word into caret boxes must not reveal the remaining letters of a partly covered word.
        var cursor = line.text.startIndex, offset = 0
        line.text.enumerateSubstrings(in: line.text.startIndex..., options: [.byWords, .substringNotRequired]) { _, range, _, _ in
            let lower = offset + line.text.distance(from: cursor, to: range.lowerBound)
            offset = lower + line.text.distance(from: range.lowerBound, to: range.upperBound)
            cursor = range.upperBound
            if hidden.intersects(integersIn: lower..<offset) { hidden.insert(integersIn: lower..<offset) }
        }
        var result: [RecognizedLine] = [], end = 0, start: Int?
        for segment in line.segments {
            let range = segment.range
            let gap = end..<range.lowerBound
            end = range.upperBound
            guard !hidden.intersects(integersIn: range) else { start = nil; continue }
            if let start, characters[gap].allSatisfy(\.isWhitespace) {
                let index = result.count - 1
                result[index].text += String(characters[gap.lowerBound..<end])
                result[index].box = result[index].box.union(segment.box)
                result[index].segments.append(.init(range: (range.lowerBound - start)..<(end - start), box: segment.box))
            } else {
                start = range.lowerBound
                result.append(RecognizedLine(text: String(characters[range]), box: segment.box,
                                             segments: [.init(range: 0..<range.count, box: segment.box)]))
            }
        }
        return result
    }
}
