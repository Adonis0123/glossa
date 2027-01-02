import CoreGraphics
import Foundation
import GlossaCanvas
import GlossaCore
import Observation

// WHY: The defaults keep nothing, so previews and tests never touch the user's settings.
@MainActor
struct AnnotateStyleStorage {
    var load: () -> AnnotateStylePreferences = { AnnotateStylePreferences() }
    var save: (AnnotateStylePreferences) -> Void = { _ in }
}

// WHY: Holds every rule of the editor without a window. The overlay and a pin host the same one.
@MainActor
@Observable
final class AnnotateModel {
    struct Typing: Equatable {
        var node: AnnotationNode
        var isNew: Bool
    }

    private enum Gesture {
        case draw(AnnotationNode.ID, from: CGPoint, points: [CGPoint], over: AnnotationNode.ID?)
        case move(AnnotationNode, from: CGPoint)
        case resize(AnnotationNode, AnnotateHandle)
    }

    private enum Step: Equatable { case nudge, size }

    private(set) var history: EditHistory<AnnotationDocument>
    // WHY: Tracks the live crop after resize or move so Spotlight dimming and hit-testing match output without adding undo steps.
    var viewport: CGRect
    // WHY: A drag changes only this copy, so one gesture is one undo step.
    private(set) var draft: AnnotationDocument?
    private(set) var tool: AnnotateTool?
    var canClose = false
    var canSelectText = false
    var isSelectingText = false
    var canPickColor = false
    var isPickingColor = false
    private(set) var selection: AnnotationNode.ID?
    private(set) var typing: Typing?
    private var styles: AnnotateStylePreferences
    // WHY: A colour taken from the screen is capture content. It lives here, apart from the styles, so it can never reach the disk.
    private var sampled: [AnnotateFamily: InkColor] = [:]

    @ObservationIgnored private let renderer: any AnnotationRendering
    @ObservationIgnored private var gesture: Gesture?
    @ObservationIgnored private var hasMoved = false
    @ObservationIgnored private var lastStep: (Step, AnnotationNode.ID, AnnotationDocument)?
    @ObservationIgnored var changed: (() -> Void)?
    // WHY: Source pixels per document point. Displays differ, and only the editor knows which picture lies under a point.
    @ObservationIgnored var pixelScale: (CGPoint) -> CGFloat = { _ in 1 }
    @ObservationIgnored private let storage: AnnotateStyleStorage

    init(_ document: AnnotationDocument, renderer: any AnnotationRendering, storage: AnnotateStyleStorage = .init()) {
        history = EditHistory(document)
        viewport = document.viewport
        self.renderer = renderer
        self.storage = storage
        styles = storage.load()
    }

    // WHY: A pin can keep its editor for hours. Changing one field of the stored styles leaves alone what other editors stored since.
    private func remember(_ change: (inout AnnotateStylePreferences) -> Void) {
        change(&styles)
        var stored = storage.load()
        change(&stored)
        storage.save(stored)
    }

    // WHY: The text view shows the words being typed. Drawing the old node below it would double them.
    var shown: AnnotationDocument {
        var document = draft ?? history.current
        if !viewport.isEmpty { document.viewport = viewport }
        if let typing {
            // WHY: A note is typed beside its number, which has to stay in view.
            if case .counter = typing.node.shape {
                var bare = typing.node
                bare.note = ""
                document.replace(bare)
            } else {
                document.nodes.removeAll { $0.id == typing.node.id }
            }
        }
        return document
    }

    // WHY: The host prints finished notes below the picture, so here they neither cover it nor take a click.
    @ObservationIgnored var notesBelow = false
    var drawn: AnnotationDocument { notesBelow ? Canvas.withoutNotes(shown) : shown }

    var selected: AnnotationNode? { shown.nodes.first { $0.id == selection } }
    var isDragging: Bool { gesture != nil }

    // MARK: Style

    private var subject: AnnotationNode? { typing?.node ?? selected }
    // WHY: The settings on screen belong to the shape in hand first, then to the tool. Nil means there is nothing to set.
    var subjectTool: AnnotateTool? { subject?.annotateTool ?? tool }
    var family: AnnotateFamily { subject?.annotateFamily ?? tool?.family ?? .ink }
    // WHY: Pen and highlighter share one button, which brings back the one used last.
    var brush: AnnotateTool { styles.brush == .pen ? .pen : .highlighter }
    var size: CGFloat { subject?.annotateSize ?? size(of: family) }
    var area: AnnotateArea { subject?.annotateArea ?? styles.redactArea }
    var dimAlpha: Double { subject?.annotateDim ?? styles.spotlightDimAlpha }
    var color: InkColor { subject?.style.color ?? color(of: family) }

    var variant: AnnotateVariant? {
        if let subject { return subject.annotateVariant }
        return tool.flatMap(variant(of:))
    }

    private func variant(of tool: AnnotateTool) -> AnnotateVariant? {
        switch tool {
        case .rectangle, .ellipse: AnnotateVariant(rawValue: styles.shapeStyle.rawValue)
        case .line: AnnotateVariant(rawValue: styles.lineStyle.rawValue)
        case .redact: AnnotateVariant(rawValue: styles.redactStyle.rawValue)
        case .pen, .highlighter, .counter, .text, .eraser: nil
        }
    }

    var usesColor: Bool { family != .eraser && (family != .redact || variant == .solid) && variant != .spotlight }
    var usesSize: Bool {
        switch variant {
        case .spotlight, .dimension: false
        // WHY: These covers have no grain, so only a brush has something to size.
        case .solid, .smartFill: area == .brush
        default: true
        }
    }

    private func size(of family: AnnotateFamily) -> CGFloat { styles[keyPath: family.storedSize] }
    private func color(of family: AnnotateFamily) -> InkColor {
        let family = family == .text ? .ink : family, stored = styles[keyPath: family.storedColor]
        return sampled[family] ?? family.palette.first { $0.hexText == stored } ?? family.standardColor
    }

    func setColor(_ color: InkColor, isSampled: Bool = false) {
        guard usesColor else { return }
        let family = family == .text ? .ink : family
        if isSampled || !family.palette.contains(color) {
            sampled[family] = color
        } else {
            sampled[family] = nil
            remember { $0[keyPath: family.storedColor] = color == family.standardColor ? nil : color.hexText }
        }
        restyle { $0.style.color = color }
    }

    func setDim(_ value: Double, joining: Bool = false) {
        guard variant == .spotlight else { return }
        let value = AnnotateDim.clamp(value)
        remember { $0.spotlightDimAlpha = value }
        restyle(.size, joining: joining) { $0.annotateDim = value }
    }

    // WHY: A finished cover cannot turn from a box into a stroke, so this is about the next one.
    func setArea(_ area: AnnotateArea) {
        guard tool == .redact, self.area != area || styles.redactArea != area else { return }
        commitGesture()
        selection = nil
        remember { $0.redactArea = area }
        changed?()
    }

    func setSize(_ size: CGFloat, joining: Bool = false) {
        guard usesSize else { return }
        let size = min(max(size, family.range.lowerBound), family.range.upperBound)
        let family = family
        remember { $0[keyPath: family.storedSize] = size }
        restyle(.size, joining: joining) { $0.annotateSize = size }
    }

    func stepSize(_ steps: Int, joining: Bool = false) {
        if variant == .spotlight { return setDim(dimAlpha + Double(steps) * AnnotateDim.step, joining: joining) }
        setSize(size + CGFloat(steps) * family.step, joining: joining)
    }

    func cycleVariant() {
        if let next = variant?.next { choose(next) }
    }

    func choose(_ next: AnnotateVariant) {
        guard variant != nil, variant != next else { return }
        prefer(next)
        let dim = styles.spotlightDimAlpha
        restyle { $0.annotateChoose(next, dimAlpha: dim, pixelScale: self.pixelScale(CGPoint(x: $0.annotateBox.midX, y: $0.annotateBox.midY))) }
    }

    private func prefer(_ next: AnnotateVariant) {
        remember {
            if let style = AnnotateStylePreferences.ShapeStyle(rawValue: next.rawValue) { $0.shapeStyle = style }
            if let style = AnnotateStylePreferences.LineStyle(rawValue: next.rawValue) { $0.lineStyle = style }
            if let style = AnnotateStylePreferences.RedactStyle(rawValue: next.rawValue) { $0.redactStyle = style }
        }
    }

    private func restyle(_ step: Step? = nil, joining: Bool = false, _ change: (inout AnnotationNode) -> Void) {
        cancelGesture()
        if typing != nil {
            change(&typing!.node)
            changed?()
        } else {
            edit(step, joining: joining, change)
        }
    }

    // MARK: Tools and history

    // WHY: Arming the armed tool puts it down, which gives a way back to selecting without Escape.
    func arm(_ next: AnnotateTool?) {
        hold(next == tool ? nil : next)
    }

    // WHY: A letter names a tool with its kind. While the tool is armed with another kind, the letter changes the kind instead of putting it down.
    func arm(_ next: AnnotateTool, as kind: AnnotateVariant) {
        let isSame = tool == next && variant(of: next) == kind
        if !isSame { prefer(kind) }
        hold(isSame ? nil : next)
    }

    // WHY: S has its own key, so R and O must always bring back a shape that draws.
    func armShape(_ next: AnnotateTool) {
        if variant(of: next) == .spotlight { arm(next, as: .outline) } else { arm(next) }
    }

    private func hold(_ next: AnnotateTool?) {
        // WHY: Commit any valid drawable draft before changing tools so an in-progress cover is never silently dropped.
        commitGesture()
        if next != nil {
            isSelectingText = false
            isPickingColor = false
        }
        tool = next
        if let next, next.isBrush, next != brush { remember { $0.brush = next == .pen ? .pen : .highlighter } }
        selection = nil
        changed?()
    }

    // WHY: A tool and a selection are one level, so leaving the editor never takes a second useless press.
    func escape() -> Bool {
        if gesture != nil {
            cancelGesture()
            changed?()
            return true
        }
        guard tool != nil || selection != nil else { return false }
        (tool, selection) = (nil, nil)
        changed?()
        return true
    }

    func apply(_ document: AnnotationDocument) {
        cancelGesture()
        viewport = document.viewport
        commit(document)
    }

    func undo() { travel { $0.undo() } }
    func redo() { travel { $0.redo() } }

    private func travel(_ step: (inout EditHistory<AnnotationDocument>) -> Void) {
        cancelGesture()
        step(&history)
        settle()
    }

    private func commit(_ document: AnnotationDocument, _ step: Step? = nil, joining: Bool = false) {
        // WHY: A held arrow key or a spinning wheel is one intention, so its repeats replace the first result.
        if joining, let step, let selection, let last = lastStep, last == (step, selection, history.current) { history.undo() }
        history.commit(document)
        lastStep = nil
        if let step, let selection { lastStep = (step, selection, document) }
        settle()
    }

    private func settle() {
        if let id = selection, !history.current.nodes.contains(where: { $0.id == id }) { selection = nil }
        changed?()
    }

    private func edit(_ step: Step? = nil, joining: Bool = false, _ change: (inout AnnotationNode) -> Void) {
        var document = history.current
        if let index = document.nodes.firstIndex(where: { $0.id == selection }) {
            change(&document.nodes[index])
            commit(document, step, joining: joining)
        } else {
            changed?()
        }
    }

    func deleteSelection() {
        cancelGesture()
        remove(selection)
    }

    private func remove(_ id: AnnotationNode.ID?) {
        var document = history.current
        document.nodes.removeAll { $0.id == id }
        commit(document)
    }

    func nudge(by offset: CGVector, joining: Bool) {
        cancelGesture()
        edit(.nudge, joining: joining) { $0 = $0.annotateMoved(by: offset) }
    }

    // MARK: Typing

    func finishTyping(_ text: String) {
        guard var typing else { return }
        self.typing = nil
        if case .counter = typing.node.shape {
            typing.node.note = text.trimmingCharacters(in: .whitespacesAndNewlines)
            var document = history.current
            document.replace(typing.node)
            return commit(document)
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if typing.isNew { changed?() } else { remove(typing.node.id) }
            return
        }
        guard case .text(_, let origin, let size) = typing.node.shape else { return }
        typing.node.shape = .text(text, origin: origin, fontSize: size)
        var document = history.current
        if let index = document.nodes.firstIndex(where: { $0.id == typing.node.id }) {
            document.nodes[index] = typing.node
        } else {
            document.nodes.append(typing.node)
        }
        selection = typing.node.id
        commit(document)
    }

    private func type(at point: CGPoint) {
        let size = size(of: .text), height = AnnotateGeometry.textSize("", fontSize: size).height
        selection = nil
        // WHY: The pointer marks the middle of the first line, as the I-beam does.
        typing = Typing(node: node(UUID(), .text("", origin: CGPoint(x: point.x, y: point.y - height / 2), fontSize: size), .text), isNew: true)
        changed?()
    }

    func type(in id: AnnotationNode.ID) -> Bool {
        guard let node = history.current.nodes.first(where: { $0.id == id }), node.holdsWords else { return false }
        cancelGesture()
        selection = nil
        typing = Typing(node: node, isNew: false)
        changed?()
        return true
    }

    // MARK: Pointer

    // WHY: An eraser stroke has nothing to show, so clicking one would select empty space.
    func hit(_ point: CGPoint, tolerance: CGFloat) -> AnnotationNode? {
        guard let id = renderer.node(at: point, in: drawn, tolerance: tolerance),
              let node = shown.nodes.first(where: { $0.id == id }) else { return nil }
        if case .erase = node.shape { return nil }
        return node
    }

    func handle(at point: CGPoint, tolerance: CGFloat) -> AnnotateHandle? {
        selected?.annotateHandles(minimumSide: tolerance * 5)
            .map { ($0.handle, AnnotateGeometry.distance($0.point, point)) }
            .filter { $0.1 <= tolerance }.min { $0.1 < $1.1 }?.0
    }

    // WHY: False means the press belongs to the host, which moves the area or the pin.
    func begin(at point: CGPoint, tolerance: CGFloat) -> Bool {
        hasMoved = false
        if let selected, let handle = handle(at: point, tolerance: tolerance) {
            gesture = .resize(selected, handle)
            return true
        }
        let node = hit(point, tolerance: tolerance)
        if let node, tool == nil || node.id == selection || grabs(node) {
            selection = node.id
            gesture = .move(node, from: point)
        } else if let tool {
            selection = nil
            gesture = .draw(UUID(), from: point, points: [point], over: node?.id)
            if tool == .counter { drag(to: point, constrained: false, tolerance: 0) }
        } else {
            selection = nil
            changed?()
            return false
        }
        changed?()
        return true
    }

    // WHY: These tools act on a click, so a press on their own kind means that node and not a new one on top of it.
    private func grabs(_ node: AnnotationNode) -> Bool {
        switch (tool, node.shape) {
        case (.text, .text), (.counter, .counter): true
        default: false
        }
    }

    func drag(to point: CGPoint, constrained: Bool, tolerance: CGFloat) {
        guard let gesture else { return }
        let start: CGPoint? = switch gesture {
        case .draw(_, let from, _, _), .move(_, let from): from
        case .resize: nil
        }
        // WHY: A hand moves a little during a click. Without this a click would nudge the shape it selects.
        if !hasMoved, let start, AnnotateGeometry.distance(start, point) < tolerance { return }
        hasMoved = true
        var document = history.current
        switch gesture {
        case .move(let node, let from):
            var offset = CGVector(dx: point.x - from.x, dy: point.y - from.y)
            if constrained { if abs(offset.dx) >= abs(offset.dy) { offset.dy = 0 } else { offset.dx = 0 } }
            document.replace(node.annotateMoved(by: offset))
        case .resize(let node, let handle):
            document.replace(node.annotateResized(handle, to: point, constrained: constrained))
        case .draw(let id, let from, var points, let over):
            if let last = points.last, AnnotateGeometry.distance(last, point) > 0.5 { points.append(point) }
            self.gesture = .draw(id, from: from, points: points, over: over)
            guard let node = drawn(id, from: from, to: point, points: points, constrained: constrained) else { return }
            document.nodes.append(node)
        }
        draft = document
        changed?()
    }

    func end(at point: CGPoint, constrained: Bool, tolerance: CGFloat) {
        guard gesture != nil else { return }
        drag(to: point, constrained: constrained, tolerance: tolerance)
        guard let gesture else { return }
        let result = draft
        cancelGesture()
        guard hasMoved else { return click(gesture, at: point) }
        if case .draw = gesture, tool == .text { return type(at: point) }
        keep(result, of: gesture)
    }

    // WHY: The picture can leave while the button is still down. What the canvas shows then is what the user sends.
    func commitGesture() {
        guard let gesture else { return }
        let result = draft
        cancelGesture()
        keep(result, of: gesture)
    }

    private func keep(_ result: AnnotationDocument?, of gesture: Gesture) {
        guard let result, let node = result.nodes.last else { changed?(); return }
        guard case .draw = gesture else { return commit(result) }
        // WHY: A level brush stroke has a box without height, but it is as wide as its brush.
        let isStroke = node.annotateArea == .brush
        if tool == .rectangle || tool == .ellipse || tool == .redact, !isStroke, min(node.annotateBox.width, node.annotateBox.height) < 1 {
            changed?()
            return
        }
        // WHY: A shape is often adjusted right after drawing. A stroke is usually followed by the next stroke.
        if tool == .rectangle || tool == .ellipse || tool == .line || tool == .redact, !isStroke { selection = node.id }
        commit(result)
    }

    private func click(_ gesture: Gesture, at point: CGPoint) {
        switch gesture {
        case .move(let node, _) where tool == .text && node.annotateTool == .text: _ = type(in: node.id)
        case .draw(_, _, _, let over):
            if tool == .text {
                type(at: point)
            } else if tool == .eraser, let over {
                remove(over)
            } else {
                selection = over
                changed?()
            }
        case .move, .resize: changed?()
        }
    }

    private func cancelGesture() { (gesture, draft) = (nil, nil) }

    private func node(_ id: AnnotationNode.ID, _ shape: AnnotationNode.Shape, _ family: AnnotateFamily) -> AnnotationNode {
        var style = AnnotationStyle(color: color(of: family), lineWidth: size(of: family))
        if tool == .rectangle || tool == .ellipse { style.filled = styles.shapeStyle == .filled }
        return AnnotationNode(id: id, shape: shape, style: style)
    }

    // WHY: One gesture keeps one identity while it is redrawn, so a renderer may cache by node.
    private func drawn(_ id: AnnotationNode.ID, from start: CGPoint, to end: CGPoint, points: [CGPoint], constrained: Bool) -> AnnotationNode? {
        guard let tool else { return nil }
        let box = AnnotateGeometry.rect(start, constrained ? AnnotateGeometry.square(from: start, to: end) : end)
        let tip = constrained ? AnnotateGeometry.angle(from: start, to: end) : end
        let stroke = constrained ? [start, tip] : points, isSpotlight = styles.shapeStyle == .spotlight, dim = styles.spotlightDimAlpha
        let shape: AnnotationNode.Shape
        switch tool {
        case .rectangle where isSpotlight: shape = .spotlight(.rectangle(box, cornerRadius: Theme.Radius.sm), dimAlpha: dim)
        case .ellipse where isSpotlight: shape = .spotlight(.ellipse(box), dimAlpha: dim)
        case .rectangle: shape = .rectangle(box, cornerRadius: Theme.Radius.sm)
        case .ellipse: shape = .ellipse(box)
        case .line:
            let kind = variant(of: .line) ?? .arrow
            let end = kind == .dimension ? AnnotateGeometry.ruler(from: start, to: end, constrained: constrained) : tip
            shape = kind.shaft(from: start, to: end, pixelScale: pixelScale(start))
        case .pen: shape = .pencil(stroke)
        case .highlighter: shape = .highlighter(stroke)
        // WHY: Counted from the committed nodes, so undoing a step frees its number again.
        case .counter: shape = .counter(history.current.nextCounter, center: end)
        case .redact:
            let size = size(of: .redact), kind = variant(of: .redact) ?? .mosaic
            shape = .redact(styles.redactArea == .brush ? .brush(points: stroke, width: size) : .rect(box), kind.redaction(size: size))
        case .eraser: shape = .erase(.brush(points: stroke, width: size(of: .eraser)))
        case .text: return nil
        }
        return node(id, shape, tool.family)
    }
}

private extension AnnotationNode {
    var holdsWords: Bool {
        switch shape {
        case .text, .counter: true
        default: false
        }
    }
}

private extension AnnotationDocument {
    mutating func replace(_ node: AnnotationNode) {
        if let index = nodes.firstIndex(where: { $0.id == node.id }) { nodes[index] = node }
    }
}
