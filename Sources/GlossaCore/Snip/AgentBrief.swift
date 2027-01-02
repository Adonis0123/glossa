import CoreGraphics
import Foundation

// WHY: The words that travel beside a numbered picture. Chats that keep only the text still learn where the picture is and what each number means.
package enum AgentBrief {
    // WHY: The path stands alone on the first line. Quotes, Markdown or punctuation around it would stop some agents from opening the file.
    // `page` is the whole picture when it is larger than the captured area.
    package static func text(for document: AnnotationDocument, picture: String?, legend: String, page: CGRect? = nil) -> String {
        let lines = numbers(in: document).map { number, node, center in
            let note = node.note.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            let subject = document.subject(of: node)?.label ?? ""
            let words = [note, subject].filter { !$0.isEmpty }.joined(separator: " — ")
            return ["\(number).", words, position(center, in: page ?? document.viewport)].filter { !$0.isEmpty }.joined(separator: " ")
        }
        return ([picture].compactMap(\.self) + (lines.isEmpty ? [] : [legend] + lines)).joined(separator: "\n")
    }

    // WHY: A number outside the crop is not in the picture, so a line about it would point at nothing.
    private static func numbers(in document: AnnotationDocument) -> [(Int, AnnotationNode, CGPoint)] {
        document.nodes.compactMap { node in
            guard case .counter(let number, let center) = node.shape, document.viewport.contains(center) else { return nil }
            return (number, node, center)
        }.sorted { $0.0 < $1.0 }
    }

    // WHY: Receivers shrink large pictures before they look at them. A share of the side stays true, a pixel count does not.
    private static func position(_ point: CGPoint, in area: CGRect) -> String {
        func percent(_ part: CGFloat, of whole: CGFloat) -> Int { whole > 0 ? Int((part / whole * 100).rounded()) : 0 }
        return "(\(percent(point.x - area.minX, of: area.width))%, \(percent(point.y - area.minY, of: area.height))%)"
    }
}
