import CoreGraphics
import GlossaCore

// WHY: The raw value is the digit that arms the tool.
enum AnnotateTool: Int, CaseIterable {
    case rectangle = 1, ellipse, line, pen, highlighter, counter, text, redact, eraser

    var isBrush: Bool { self == .pen || self == .highlighter }

    var family: AnnotateFamily {
        switch self {
        case .rectangle, .ellipse, .line, .pen, .counter: .ink
        case .highlighter: .highlighter
        case .text: .text
        case .redact: .redact
        case .eraser: .eraser
        }
    }
}

// WHY: Tools in one family share a size and a colour. A highlighter as thin as a pen would be useless.
@MainActor
enum AnnotateFamily: Hashable {
    case ink, highlighter, text, redact, eraser

    var presets: [CGFloat] {
        switch self {
        case .ink: Theme.Ink.lineWidths
        case .text: Theme.Ink.fontSizes
        case .highlighter, .redact, .eraser: Theme.Ink.lineWidths.map { $0 * 4 }
        }
    }

    nonisolated var range: ClosedRange<CGFloat> {
        switch self {
        case .ink: 1...24
        case .text: 10...96
        case .highlighter, .redact, .eraser: 4...96
        }
    }

    nonisolated var storedSize: WritableKeyPath<AnnotateStylePreferences, CGFloat> {
        switch self {
        case .ink: \.inkWidth
        case .highlighter: \.highlighterWidth
        case .text: \.textSize
        case .redact: \.redactSize
        case .eraser: \.eraserWidth
        }
    }

    nonisolated var storedColor: WritableKeyPath<AnnotateStylePreferences, String?> {
        switch self {
        case .ink, .text, .eraser: \.inkColorHex
        case .highlighter: \.highlighterColorHex
        case .redact: \.redactColorHex
        }
    }

    var step: CGFloat {
        switch self {
        case .ink: 1
        case .text: 2
        case .highlighter, .redact, .eraser: 4
        }
    }

    var palette: [InkColor] {
        guard self == .highlighter else { return Theme.Ink.colors }
        return Theme.Ink.colors.enumerated().map { $0 == 2 ? Theme.Ink.highlighter : $1 }
    }

    var standardColor: InkColor {
        switch self {
        case .highlighter: palette[2]
        case .redact: palette[6]
        case .ink, .text, .eraser: Theme.Ink.standard
        }
    }
}

typealias AnnotateArea = AnnotateStylePreferences.RedactArea

enum AnnotateDim {
    static let presets = [0.38, 0.52, 0.68], range = 0.25...0.80, step = 0.05

    // WHY: Repeated steps of 0.05 drift. Whole percents bring a stepped value back onto its preset exactly.
    static func clamp(_ value: Double) -> Double { min(max((value * 100).rounded() / 100, range.lowerBound), range.upperBound) }
}

// WHY: The names match the stored preferences, so a remembered style turns into a variant without a table.
enum AnnotateVariant: String, Equatable {
    case outline, filled, spotlight, arrow, curve, line, dimension, mosaic, blur, solid, smartFill

    static let shapes: [Self] = [.outline, .filled, .spotlight]
    static let lines: [Self] = [.arrow, .curve, .line, .dimension]
    static let covers: [Self] = [.mosaic, .blur, .solid, .smartFill]

    var next: Self {
        let group = [Self.shapes, Self.lines, Self.covers].first { $0.contains(self) } ?? [self]
        return group[((group.firstIndex(of: self) ?? 0) + 1) % group.count]
    }

    func redaction(size: CGFloat) -> AnnotationNode.Redaction {
        switch self {
        // WHY: A blur at half this radius still lets large text be read, which is worse than no blur at all.
        case .blur: .blur(radius: size)
        case .solid: .solidMask
        case .smartFill: .smartFill
        default: .mosaic(block: size)
        }
    }

    func shaft(from start: CGPoint, to end: CGPoint, pixelScale: CGFloat) -> AnnotationNode.Shape {
        switch self {
        case .curve: .curve(from: start, control: AnnotateGeometry.bend(from: start, to: end), to: end, heads: .end)
        case .dimension: .dimension(from: start, to: end, pixelScale: pixelScale)
        case .line: .line(from: start, to: end, heads: .none)
        default: .line(from: start, to: end, heads: .end)
        }
    }

    nonisolated var hudIcon: HUDIconView.Icon { hudIcon(for: nil) }

    nonisolated func hudIcon(for tool: AnnotateTool?) -> HUDIconView.Icon {
        switch self {
        case .outline: .outline(ellipse: tool == .ellipse)
        case .filled: .filled(ellipse: tool == .ellipse)
        case .spotlight: .spotlight(ellipse: tool == .ellipse)
        case .arrow: .arrow
        case .curve: .curvedArrow
        case .dimension: .dimension
        case .smartFill: .smartFill
        case .line: .line
        case .mosaic: .mosaic
        case .blur: .blur
        case .solid: .solid
        }
    }
}

@MainActor
extension AnnotationNode {
    var annotateTool: AnnotateTool {
        switch shape {
        case .rectangle, .spotlight(.rectangle, _): .rectangle
        case .ellipse, .spotlight(.ellipse, _): .ellipse
        case .line, .curve, .dimension: .line
        case .pencil: .pen
        case .highlighter: .highlighter
        case .text: .text
        case .counter: .counter
        case .redact: .redact
        case .erase: .eraser
        }
    }

    var annotateFamily: AnnotateFamily {
        switch shape {
        case .rectangle, .ellipse, .spotlight, .line, .curve, .dimension, .pencil, .counter: .ink
        case .highlighter: .highlighter
        case .text: .text
        case .redact: .redact
        case .erase: .eraser
        }
    }

    var annotateVariant: AnnotateVariant? {
        switch shape {
        case .rectangle, .ellipse: style.filled ? .filled : .outline
        case .spotlight: .spotlight
        case .line(_, _, let heads): heads == .none ? .line : .arrow
        case .curve: .curve
        case .dimension: .dimension
        case .redact(_, .mosaic): .mosaic
        case .redact(_, .blur): .blur
        case .redact(_, .solidMask): .solid
        case .redact(_, .smartFill): .smartFill
        case .pencil, .highlighter, .text, .counter, .erase: nil
        }
    }

    mutating func annotateChoose(_ variant: AnnotateVariant, dimAlpha: Double, pixelScale: CGFloat) {
        switch shape {
        case .rectangle(let box, let radius), .spotlight(.rectangle(let box, let radius), _):
            style.filled = variant == .filled
            shape = variant == .spotlight ? .spotlight(.rectangle(box, cornerRadius: radius), dimAlpha: dimAlpha) : .rectangle(box, cornerRadius: radius)
        case .ellipse(let box), .spotlight(.ellipse(let box), _):
            style.filled = variant == .filled
            shape = variant == .spotlight ? .spotlight(.ellipse(box), dimAlpha: dimAlpha) : .ellipse(box)
        case .line(let from, let to, _), .curve(let from, _, let to, _), .dimension(let from, let to, _):
            shape = variant.shaft(from: from, to: to, pixelScale: pixelScale)
        case .redact(let area, _): shape = .redact(area, variant.redaction(size: annotateSize))
        case .pencil, .highlighter, .text, .counter, .erase: break
        }
    }

    var annotateArea: AnnotateArea? {
        switch shape {
        case .redact(.rect, _): .box
        case .redact(.brush, _): .brush
        default: nil
        }
    }

    var annotateDim: Double? {
        get { if case .spotlight(_, let dim) = shape { dim } else { nil } }
        set { if let newValue, case .spotlight(let cutout, _) = shape { shape = .spotlight(cutout, dimAlpha: newValue) } }
    }

    // WHY: The style keeps the size for every kind, so a mask turned back into a mosaic gets its old blocks.
    var annotateSize: CGFloat {
        get { if case .text(_, _, let size) = shape { size } else { style.lineWidth } }
        set {
            style.lineWidth = newValue
            switch shape {
            case .text(let text, let origin, _): shape = .text(text, origin: origin, fontSize: newValue)
            case .redact(let area, _):
                let kind = (annotateVariant ?? .mosaic).redaction(size: newValue)
                if case .brush(let points, _) = area { shape = .redact(.brush(points: points, width: newValue), kind) } else { shape = .redact(area, kind) }
            case .erase(.brush(let points, _)): shape = .erase(.brush(points: points, width: newValue))
            default: break
            }
        }
    }
}
