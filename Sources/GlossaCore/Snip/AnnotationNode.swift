import CoreGraphics
import Foundation

package struct InkColor: Codable, Sendable, Hashable {
    // WHY: sRGB from 0 to 1, whatever display the capture came from.
    package var red, green, blue, alpha: Double
    package init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        (self.red, self.green, self.blue, self.alpha) = (red, green, blue, alpha)
    }

    package init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    package init?(hexString: String) {
        let digits = hexString.trimmingCharacters(in: .whitespacesAndNewlines).trimmingPrefix("#")
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(hex: value)
    }

    package var bytes: (red: Int, green: Int, blue: Int) {
        (Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
    }

    package var hexText: String { String(format: "#%02X%02X%02X", bytes.red, bytes.green, bytes.blue) }
}

package struct AnnotationStyle: Codable, Sendable, Equatable {
    package enum Dash: String, Codable, Sendable { case solid, dashed, dotted }
    package var color: InkColor
    // WHY: Document points, so a pin zoomed to 200% scales its strokes with the image.
    package var lineWidth: CGFloat
    package var filled = false
    package var dash = Dash.solid
    package init(color: InkColor, lineWidth: CGFloat) { (self.color, self.lineWidth) = (color, lineWidth) }
}

package struct AnnotationNode: Sendable, Equatable, Identifiable {
    package enum SpotlightShape: Sendable, Equatable {
        case rectangle(CGRect, cornerRadius: CGFloat)
        case ellipse(CGRect)
    }
    package enum ArrowHeads: String, Codable, Sendable { case none, end, both }
    package enum Redaction: Sendable, Equatable { case mosaic(block: CGFloat), blur(radius: CGFloat), solidMask, smartFill }
    package enum Area: Sendable, Equatable { case rect(CGRect), brush(points: [CGPoint], width: CGFloat) }
    package enum Shape: Sendable, Equatable {
        case rectangle(CGRect, cornerRadius: CGFloat)
        case ellipse(CGRect)
        case spotlight(SpotlightShape, dimAlpha: Double)
        case line(from: CGPoint, to: CGPoint, heads: ArrowHeads)
        case curve(from: CGPoint, control: CGPoint, to: CGPoint, heads: ArrowHeads)
        case dimension(from: CGPoint, to: CGPoint, pixelScale: CGFloat)
        case pencil([CGPoint])
        case highlighter([CGPoint])
        case text(String, origin: CGPoint, fontSize: CGFloat)
        case counter(Int, center: CGPoint)
        case redact(Area, Redaction)
        // WHY: Clears the ink below it, never the screenshot.
        case erase(Area)
    }

    package let id: UUID
    package var shape: Shape
    package var style: AnnotationStyle
    // WHY: What the user wrote about a number. It lives on the node, so both move, delete and undo as one.
    package var note: String
    package var subject: NamedElement?

    package init(id: UUID = UUID(), shape: Shape, style: AnnotationStyle, note: String = "", subject: NamedElement? = nil) {
        self.id = id
        self.shape = shape
        self.style = style
        self.note = note
        self.subject = subject
    }
}

package typealias SpotlightShape = AnnotationNode.SpotlightShape

// WHY: Nodes use global points of the frozen desktop. Resizing the crop moves only `viewport`, never a node.
package struct AnnotationDocument: Sendable, Equatable {
    package var viewport: CGRect
    package var nodes: [AnnotationNode] = []
    package init(viewport: CGRect) { self.viewport = viewport }

    package var nextCounter: Int {
        1 + (nodes.compactMap { if case .counter(let number, _) = $0.shape { number } else { nil } }.max() ?? 0)
    }
}

// WHY: One entry per finished gesture. Values share storage, so an entry costs far less than a rendered bitmap.
package struct EditHistory<Value: Equatable & Sendable>: Sendable {
    package private(set) var current: Value
    private var past: [Value] = [], future: [Value] = []
    private let limit: Int

    package init(_ value: Value, limit: Int = 200) {
        current = value
        self.limit = limit
    }

    package var canUndo: Bool { !past.isEmpty }
    package var canRedo: Bool { !future.isEmpty }

    package mutating func commit(_ value: Value) {
        guard value != current else { return }
        past.append(current)
        if past.count > limit { past.removeFirst() }
        future = []
        current = value
    }

    package mutating func undo() {
        guard let last = past.popLast() else { return }
        future.append(current)
        current = last
    }

    package mutating func redo() {
        guard let next = future.popLast() else { return }
        past.append(current)
        current = next
    }
}
