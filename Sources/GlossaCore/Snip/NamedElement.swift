import CoreGraphics

// WHY: The control a number points at, in the words its own app gives to screen readers. It never holds a value, so what someone typed stays out.
package struct NamedElement: Sendable, Equatable {
    package var role: String
    package var name: String
    package var frame: CGRect
    // WHY: Where the app was asked. A number that moved since then points at something else.
    package var point: CGPoint

    package init(role: String, name: String, frame: CGRect, point: CGPoint) {
        self.role = role
        self.name = name
        self.frame = frame
        self.point = point
    }

    // WHY: A name can be a whole paragraph, and a line break or a quote in it would break the list it is printed in.
    package var label: String {
        // WHY: Some apps name a field after what it shows. Asked before shortening, because half a key no longer looks like one.
        guard !ClipSecret.isLikely(name) else { return role }
        let words = name.split(whereSeparator: \.isWhitespace).joined(separator: " ").replacing("\"", with: "'")
        let short = words.count > 80 ? words.prefix(80) + "…" : words[...]
        return [role, short.isEmpty ? "" : "\"\(short)\""].filter { !$0.isEmpty }.joined(separator: " ")
    }
}

extension AnnotationDocument {
    // WHY: The name was read from the live app, not from the picture. It may leave only if the picture shows all of the control:
    // a cover or the crop hides its words, and a number that was moved away no longer points at it.
    package func subject(of node: AnnotationNode) -> NamedElement? {
        guard case .counter(_, let center) = node.shape, let subject = node.subject, subject.point == center,
              viewport.contains(subject.frame),
              !nodes.contains(where: { $0.covers(subject.frame) }) else { return nil }
        return subject
    }
}
