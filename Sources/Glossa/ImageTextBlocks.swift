import CoreGraphics
import GlossaCore

struct ImageTextBlock: Equatable, Sendable {
    var lines: [RecognizedLine]
    var isBold = false

    // WHY: The bitmap and its selectable, spatially aligned lines remain verbatim after a text correction.
    var correction: String?
    // WHY: Keep AI Vision OCR refinements distinct from user-authored edits so userEdited stays accurate.
    var visionText: String?
    var ink: ImageInk?

    var isUserCorrected: Bool { correction != nil }

    /// Image pixels measured from the top left.
    var box: CGRect {
        lines.dropFirst().reduce(lines.first?.box ?? .zero) { $0.union($1.box) }
    }

    var lineHeight: CGFloat {
        let heights = lines.map(\.box.height).sorted()
        return heights.isEmpty ? 0 : heights[heights.count / 2]
    }

    var originalText: String { correction ?? visionText ?? recognizedText }

    var recognizedText: String {
        lines.map { $0.text.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    var text: String {
        if let correction { return correction }
        if let visionText { return visionText }
        return Self.joined(lines.map { $0.text.trimmingCharacters(in: .whitespaces) })
    }

    static func joined(_ lines: [String]) -> String {
        var result = ""
        for piece in lines where !piece.isEmpty {
            guard let last = result.last, let first = piece.first else {
                result = piece
                continue
            }
            if last == "-", first.isLowercase, result.count > 1, result.dropLast().last?.isLetter == true {
                result.removeLast()
            } else if !(ImageTextBlocks.isCJK(last) || ImageTextBlocks.isCJK(first)) {
                result += " "
            }
            result += piece
        }
        return result
    }
}

enum ImageTextBlocks {
    static let maxGapRatio: CGFloat = 0.8
    static let maxHeightRatio: CGFloat = 1.4
    // WHY: A line this much narrower than the capitalised line below it is a title, not the start of a paragraph.
    static let titleWidthRatio: CGFloat = 0.6

    static func blocks(from lines: [RecognizedLine]) -> [ImageTextBlock] {
        let usable = lines.filter {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.box.width > 0 && $0.box.height > 0
        }
        let sorted = usable.sorted { ($0.box.minY, $0.box.minX) < ($1.box.minY, $1.box.minX) }
        var blocks: [ImageTextBlock] = []
        for line in sorted {
            let candidates = blocks.indices.filter { belongs(line, after: blocks[$0].lines[blocks[$0].lines.count - 1]) }
            if let best = candidates.min(by: { gap(line, blocks[$0]) < gap(line, blocks[$1]) }) {
                blocks[best].lines.append(line)
            } else {
                blocks.append(ImageTextBlock(lines: [line]))
            }
        }
        return readingOrder(blocks)
    }

    static func belongs(_ line: RecognizedLine, after previous: RecognizedLine) -> Bool {
        let a = previous.box, b = line.box
        let height = max(a.height, b.height)
        // WHY: Merging a label with its value can rewrite a booking reference or time during translation.
        if isValue(line.text), previous.text.contains(where: \.isLetter) { return false }
        let ratio = max(a.height, b.height) / max(min(a.height, b.height), 1)
        guard ratio <= maxHeightRatio else { return false }
        let gap = b.minY - a.maxY
        guard gap >= -0.5 * height, gap < maxGapRatio * height else { return false }
        if a.width < titleWidthRatio * b.width, line.text.first?.isUppercase == true { return false }
        let overlap = min(a.maxX, b.maxX) - max(a.minX, b.minX)
        let leftAligned = abs(a.minX - b.minX) < height
        return overlap > 0.3 * min(a.width, b.width) || leftAligned
    }

    private static func gap(_ line: RecognizedLine, _ block: ImageTextBlock) -> CGFloat {
        abs(line.box.minY - block.lines[block.lines.count - 1].box.maxY)
    }

    static func isValue(_ text: String) -> Bool {
        text.utf8.count <= 32 && text.contains(where: \.isNumber) && ImageLanguage.isLiteral(text)
    }

    // WHY: Row membership is nontransitive. Pairwise tolerance can reorder the same OCR result.
    static func readingOrder(_ blocks: [ImageTextBlock]) -> [ImageTextBlock] {
        let sorted = blocks.sorted { ($0.box.minY, $0.box.minX) < ($1.box.minY, $1.box.minX) }
        var rows: [[ImageTextBlock]] = []
        for block in sorted {
            if let first = rows.last?.first,
               block.box.minY - first.box.minY < max(min(first.lineHeight, block.lineHeight) / 2, 1) {
                rows[rows.count - 1].append(block)
            } else {
                rows.append([block])
            }
        }
        for i in rows.indices { rows[i].sort { $0.box.minX < $1.box.minX } }
        var result: [ImageTextBlock] = []
        var row = 0
        while row < rows.count {
            let fields = rows[row]
            // WHY: Copy each label with its value even when columns are aligned.
            if fields.count > 1, row + 1 < rows.count, rows[row + 1].count == fields.count,
               zip(fields, rows[row + 1]).allSatisfy({ label, value in
                   let height = max(label.lineHeight, value.lineHeight)
                   return label.lines.count == 1 && value.lines.count == 1 && label.text.contains(where: \.isLetter)
                       && !isValue(label.text) && isValue(value.text)
                       && abs(label.box.minX - value.box.minX) <= height
                       && abs(value.box.minY - label.box.maxY) <= height * 1.5
               }) {
                for (label, value) in zip(fields, rows[row + 1]) { result += [label, value] }
                row += 2
            } else {
                result += fields
                row += 1
            }
        }
        return result
    }

    static func isCJK(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xAC00...0xD7AF, 0x3000...0x303F, 0xFF00...0xFFEF: true
            default: false
            }
        }
    }
}
