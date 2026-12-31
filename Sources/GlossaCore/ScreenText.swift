import CoreGraphics
import Foundation

public struct ScreenText: Sendable, Equatable {
    package var lines: [RecognizedLine]
    // WHY: A line cut in every band has no reliable text. Reading the crop itself is the only safe answer there.
    package var unreadable: [CGRect]

    package init(lines: [RecognizedLine], unreadable: [CGRect] = []) {
        self.lines = lines
        self.unreadable = unreadable
    }

    package func lines(in region: CGRect) -> [RecognizedLine]? {
        guard !unreadable.contains(where: region.intersects) else { return nil }
        var result: [RecognizedLine] = []
        for line in lines {
            let seen = line.box.intersection(region)
            guard !seen.isNull, seen.height >= line.box.height / 2, seen.width > 0 else { continue }
            let startsInside = line.box.minX >= region.minX - 2, endsInside = line.box.maxX <= region.maxX + 2
            if startsInside, endsInside { result.append(line.moved(into: region)); continue }
            // WHY: A word without a box may sit outside the region. Never guess and hand over text the user left out.
            guard line.everyWordHasABox else { return nil }
            let parts = line.separateWords, words = RecognizedLine.words(of: parts, in: line.text), inside = region.minX...region.maxX
            guard let first = words.firstIndex(where: { inside.contains($0.box.midX) }),
                  let last = words.lastIndex(where: { inside.contains($0.box.midX) }) else { continue }
            // WHY: Mixed writing directions can place an outside word between two inside ones.
            guard words[first...last].allSatisfy({ inside.contains($0.box.midX) }) else { return nil }
            let part = line.cut(words, to: first...last, keeping: parts, startsInside: startsInside, endsInside: endsInside)
            result.append(part.moved(into: region))
        }
        return result.isEmpty ? nil : result
    }
}

private extension RecognizedLine {
    var everyWordHasABox: Bool {
        var covered = IndexSet()
        for segment in segments where !segment.box.isEmpty { covered.insert(integersIn: segment.range) }
        return !wordSegments.isEmpty && text.enumerated().allSatisfy { index, character in
            covered.contains(index) || !(character.isLetter || character.isNumber)
        }
    }

    // WHY: Vision can give joined words such as “call(value” one box. Share it out by character so an edge can fall between them.
    var separateWords: [Segment] {
        // WHY: Vision also reports spaces as words, with an empty box at the origin.
        let segments = segments.filter { !$0.box.isEmpty }
        var result: [Segment] = [], index = 0
        while index < segments.count {
            let box = segments[index].box
            var end = index + 1
            while end < segments.count, segments[end].box.intersection(box).width > min(segments[end].box.width, box.width) / 2 { end += 1 }
            let start = segments[index].range.lowerBound, count = segments[end - 1].range.upperBound - start
            for word in segments[index..<end] {
                guard end > index + 1, count > 0 else { result.append(word); continue }
                let step = box.width / CGFloat(count)
                result.append(Segment(range: word.range, box: CGRect(x: box.minX + CGFloat(word.range.lowerBound - start) * step, y: box.minY,
                                                                     width: CGFloat(word.range.count) * step, height: box.height)))
            }
            index = end
        }
        return result
    }

    // WHY: A word belongs to the region that holds its centre, so a tight drag cannot leave half a word.
    func cut(_ words: [Segment], to kept: ClosedRange<Int>, keeping parts: [Segment], startsInside: Bool, endsInside: Bool) -> RecognizedLine {
        let first = kept.lowerBound, last = kept.upperBound
        let characters = Array(text)
        let start = startsInside && first == 0 ? 0 : words[first].range.lowerBound
        var end = words[last].range.upperBound
        // WHY: Keep closing punctuation, but not a symbol that leads into the next word.
        let next = last == words.count - 1 ? characters.count : words[last + 1].range.lowerBound
        if endsInside, last == words.count - 1 {
            end = characters.count
        } else if end < next {
            let gap = characters[end..<next].prefix { !$0.isWhitespace }
            if end + gap.count < next || next == characters.count { end += gap.count }
        }
        let span = words[kept].reduce(CGRect.null) { $0.union($1.box) }
        return RecognizedLine(
            text: String(characters[start..<end]),
            box: CGRect(x: span.minX, y: box.minY, width: span.width, height: box.height),
            // WHY: The words decide where to cut. The boxes inside them stay as fine as they came, for selecting single characters.
            segments: parts.filter { $0.range.lowerBound >= start && $0.range.upperBound <= end }.map { Segment(range: ($0.range.lowerBound - start)..<($0.range.upperBound - start), box: $0.box) }
        )
    }

    func moved(into region: CGRect) -> RecognizedLine {
        func local(_ box: CGRect) -> CGRect {
            let seen = box.intersection(region)
            return (seen.isNull ? box : seen).offsetBy(dx: -region.minX, dy: -region.minY)
        }
        return RecognizedLine(text: text, box: local(box), segments: segments.map { Segment(range: $0.range, box: local($0.box)) })
    }
}
