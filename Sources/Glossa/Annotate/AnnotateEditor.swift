import AppKit
import GlossaCanvas
import GlossaCore

@MainActor
final class AnnotateEditor: AnnotationEditing {
    let model: AnnotateModel
    let renderer: any AnnotationRendering
    var onChange: ((AnnotationDocument) -> Void)?
    var onOutput: ((SnipOutput) -> Void)?
    // WHY: Only a host knows what closing means. Without one the bar shows no close button.
    var onClose: (() -> Void)? { didSet { model.canClose = onClose != nil } }
    // WHY: Only the snip overlay offers live OCR text selection alongside annotation tools; pins select text directly on their surface.
    var onToggleSelectText: (() -> Void)? { didSet { model.canSelectText = onToggleSelectText != nil } }
    var onToggleEyedropper: (() -> Void)? { didSet { model.canPickColor = onToggleEyedropper != nil } }
    var onStateChange: (() -> Void)?
    // WHY: A stroke keeps the mouse to itself, but the host's loupe still needs to know where the pointer is.
    var onPointer: ((CGPoint) -> Void)?
    var sources: [EditorSource] { didSet { syncViewport(); syncCanvases() } }

    private var canvases: [AnnotateCanvas] = []
    private(set) lazy var toolbar: NSView = AnnotateToolbarHost(rootView: AnnotateToolbar(
        model: model, outputs: outputs, perform: { [weak self] in self?.perform($0) }
    ))
    private let outputs: [SnipOutput]
    private var reported: AnnotationDocument

    init(source: EditorSource, document: AnnotationDocument, outputs: [SnipOutput], renderer: any AnnotationRendering,
         storage: AnnotateStyleStorage = .init()) {
        sources = [source]
        self.outputs = outputs
        self.renderer = renderer
        model = AnnotateModel(document, renderer: renderer, storage: storage)
        reported = document
        syncViewport()
        syncCanvases()
        model.changed = { [weak self] in self?.modelChanged() }
        model.pixelScale = { [weak self] in self?.pixelScale(at: $0) ?? 1 }
    }

    func setViewport(_ viewport: CGRect) {
        guard !viewport.isEmpty, model.viewport != viewport else { return }
        model.viewport = viewport
        syncAll()
    }

    private func syncViewport() {
        let union = sources.reduce(CGRect.null) { $0.union($1.frame) }
        if !union.isNull, !union.isEmpty { model.viewport = union }
    }

    // WHY: Views keep their place in the list, so a drag that is under way keeps the view that receives its events.
    private func syncCanvases() {
        while canvases.count > sources.count { canvases.removeLast().removeFromSuperview() }
        while canvases.count < sources.count {
            let canvas = AnnotateCanvas()
            canvas.editor = self
            canvases.append(canvas)
        }
        for (canvas, source) in zip(canvases, sources) { canvas.source = source }
        syncAll()
    }

    private func pixelScale(at point: CGPoint) -> CGFloat {
        let source = sources.first { $0.frame.contains(point) } ?? sources[0]
        return source.image.width > 0 && source.frame.width > 0 ? CGFloat(source.image.width) / source.frame.width : 1
    }

    private func syncAll() { canvases.forEach { $0.sync() } }

    var views: [NSView] { canvases }
    var history: EditHistory<AnnotationDocument> { model.history }
    var hasTool: Bool { model.tool != nil }
    var isEditingText: Bool { model.typing != nil }
    var textView: DraftTextView? { canvases.lazy.compactMap(\.textView).first }

    // WHY: Only one view can hold the caret. It is the one nearest to where the words begin.
    func hostsText(_ canvas: AnnotateCanvas) -> Bool {
        let origin: CGPoint
        switch model.typing?.node.shape {
        case .text(_, let start, _): origin = start
        // WHY: A note can begin across the seam from its number. Its plate also moves while words change, and a new host would lose them.
        case .counter:
            if textView != nil { return canvas.textView != nil }
            guard let node = model.typing?.node, let place = Canvas.notePlace(of: node, in: model.viewport) else { return false }
            origin = place.origin(for: Canvas.noteSize(node.note, at: place))
        default: return false
        }
        func distance(_ canvas: AnnotateCanvas) -> CGFloat {
            AnnotateGeometry.distance(RegionGeometry.clamp(origin, to: canvas.source?.frame ?? .zero), origin)
        }
        return canvases.min { distance($0) < distance($1) } === canvas
    }

    // WHY: The words being typed can reach onto the next display, where no text view shows them.
    func shown(on canvas: AnnotateCanvas) -> AnnotationDocument {
        var document = model.drawn
        guard var node = model.typing?.node, canvas.textView == nil, let textView else { return document }
        if case .text(_, let origin, let size) = node.shape {
            node.shape = .text(textView.string, origin: origin, fontSize: size)
            document.nodes.append(node)
        } else if let index = document.nodes.firstIndex(where: { $0.id == node.id }) {
            document.nodes[index].note = textView.string
        }
        return document
    }

    func textChanged() { for canvas in canvases where canvas.textView == nil { canvas.needsDisplay = true } }

    func apply(_ document: AnnotationDocument) { model.apply(document) }

    private func modelChanged() {
        syncAll()
        canvases.forEach { $0.refreshCursor() }
        onStateChange?()
        guard model.history.current != reported else { return }
        reported = model.history.current
        onChange?(reported)
    }

    // WHY: Words still in the text box belong in the picture, so they join it before it leaves or changes.
    func perform(_ action: AnnotateAction) {
        switch action {
        case .color(let color): model.setColor(color)
        case .size(let size): model.setSize(size)
        case .variant: model.cycleVariant()
        case .choose(let variant): model.choose(variant)
        case .area(let area): model.setArea(area)
        case .dim(let dim): model.setDim(dim)
        case .tool(let tool): commitText(); model.arm(tool)
        case .toggleSelectText:
            commitText()
            if model.tool != nil || model.selection != nil { _ = model.escape() }
            onToggleSelectText?()
        case .toggleEyedropper:
            commitText()
            if model.tool != nil || model.selection != nil { _ = model.escape() }
            onToggleEyedropper?()
        case .undo: commitText(); model.undo()
        case .redo: commitText(); model.redo()
        case .output(let output): commitForOutput(); onOutput?(output)
        case .close: onClose?()
        }
        if !isEditingText, let window = toolbar.window, !(window.firstResponder is NSTextView),
           let contentView = window.contentView, window.firstResponder !== contentView {
            // WHY: Clicking a SwiftUI toolbar host under Full Keyboard Access must return keyboard focus to the capture canvas.
            window.makeFirstResponder(contentView)
        }
    }

    func commitText() {
        guard isEditingText, let textView else { return }
        // WHY: Leaving the box accepts the letters typed so far, as every macOS text field does.
        if textView.hasMarkedText() {
            textView.unmarkText()
            textView.inputContext?.discardMarkedText()
        }
        model.finishTyping(textView.string)
    }

    func commitForOutput() {
        commitText()
        model.commitGesture()
    }

    func escape() -> Bool {
        guard isEditingText, let textView else { return model.escape() }
        if textView.hasMarkedText() {
            // WHY: `unmarkText` would keep the half-typed Pinyin. Escape means the user does not want it.
            textView.setMarkedText("", selectedRange: NSRange(), replacementRange: NSRange(location: NSNotFound, length: 0))
            textView.unmarkText()
            textView.inputContext?.discardMarkedText()
        } else {
            commitText()
        }
        return true
    }

    func handleKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        HUDTooltipController.shared.dismissImmediately()
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if isEditingText, let textView { return type(event, flags, in: textView) }
        if event.charactersIgnoringModifiers?.lowercased() == "z", flags == .command || flags == [.command, .shift] {
            flags == .command ? model.undo() : model.redo()
            return true
        }
        if event.charactersIgnoringModifiers?.lowercased() == "y", flags == .command {
            model.redo()
            return true
        }
        guard flags.isEmpty || flags == .shift else { return false }
        if let direction = Key.arrows[event.keyCode] {
            guard let box = model.selected?.annotateBox else { return false }
            let step = (flags == .shift ? 10 : 1) / pixelScale(at: CGPoint(x: box.midX, y: box.midY))
            model.nudge(by: CGVector(dx: direction.dx * step, dy: direction.dy * step), joining: event.isARepeat)
            return true
        }
        guard flags.isEmpty else { return false }
        // WHY: Matched by key code, because a Chinese input method turns the bracket keys into other characters.
        if let index = Key.digits.firstIndex(of: event.keyCode), let tool = AnnotateTool(rawValue: index + 1) {
            if !event.isARepeat, !model.isDragging { perform(.tool(tool)) }
            return true
        }
        if let letter = Key.letters[event.keyCode] {
            if !event.isARepeat { arm(letter) }
            return true
        }
        switch event.keyCode {
        case Key.escape: return escape()
        case Key.delete, Key.forwardDelete:
            guard model.selected != nil else { return false }
            model.deleteSelection()
        case Key.leftBracket, Key.rightBracket:
            guard model.tool != nil || model.selected != nil else { return false }
            if !model.isDragging { model.stepSize(event.keyCode == Key.leftBracket ? -1 : 1, joining: event.isARepeat) }
        case Key.tab:
            guard model.variant != nil else { return false }
            if !model.isDragging { model.cycleVariant() }
        default: return false
        }
        return true
    }

    private func arm(_ letter: Character) {
        // WHY: Ignore tool mnemonics while a drag is active so pressing the next tool early never drops an unfinished mask.
        guard !model.isDragging else { return }
        switch letter {
        case "R": model.armShape(.rectangle)
        case "O": model.armShape(.ellipse)
        case "S": model.arm(model.tool == .ellipse ? .ellipse : .rectangle, as: .spotlight)
        case "A": model.arm(.line, as: .arrow)
        case "L": model.arm(.line, as: .line)
        case "D": model.arm(.line, as: .dimension)
        case "P": model.arm(.pen)
        case "H": model.arm(.highlighter)
        case "T": model.arm(.text)
        case "N": model.arm(.counter)
        case "M": model.arm(.redact)
        default: model.arm(.eraser)
        }
    }

    // WHY: The host asks here first, so a key that ended here would never reach the input method. Pass it on instead.
    private func type(_ event: NSEvent, _ flags: NSEvent.ModifierFlags, in textView: DraftTextView) -> Bool {
        if textView.handleTextCommand(event) { return true }
        if flags == .command, event.keyCode == 36 || event.keyCode == 76 {
            commitText()
            return true
        }
        // WHY: Save, pin and quit chords stay with the host. The arrows and Delete edit text even with Command.
        if flags.contains(.command), Key.arrows[event.keyCode] == nil, event.keyCode != Key.delete { return false }
        if textView.window?.firstResponder !== textView { textView.window?.makeFirstResponder(textView) }
        textView.keyDown(with: event)
        return true
    }

    private enum Key {
        // WHY: Virtual key codes from HIToolbox Events.h. The digits do not follow each other there.
        static let digits: [UInt16] = [0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19]
        // WHY: C is missing on purpose. It copies the colour under the pointer.
        static let letters: [UInt16: Character] = [
            0x0F: "R", 0x1F: "O", 0x00: "A", 0x25: "L", 0x02: "D", 0x23: "P", 0x04: "H", 0x11: "T", 0x2D: "N", 0x01: "S", 0x2E: "M", 0x0E: "E",
        ]
        static let arrows: [UInt16: CGVector] = [
            0x7B: CGVector(dx: -1, dy: 0), 0x7C: CGVector(dx: 1, dy: 0), 0x7D: CGVector(dx: 0, dy: 1), 0x7E: CGVector(dx: 0, dy: -1),
        ]
        static let escape: UInt16 = 0x35, tab: UInt16 = 0x30, delete: UInt16 = 0x33, forwardDelete: UInt16 = 0x75
        static let leftBracket: UInt16 = 0x21, rightBracket: UInt16 = 0x1E
    }
}
