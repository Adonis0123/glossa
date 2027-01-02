#if DEBUG
import AppKit
import GlossaCanvas
import GlossaCore

extension AnnotateEditor {
    func addSampleNotes(in area: CGRect) {
        perform(.tool(.counter))
        for (x, y, note) in [(0.48, 0.18, UIStrings.text("Make this heading shorter", "这个标题改短一点")),
                             (0.87, 0.32, UIStrings.text("The total is wrong. It should include tax and the delivery fee.", "合计算错了，应该把税和运费都加进去，再保留两位小数。")),
                             (0.09, 0.72, "")] {
            let place = CGPoint(x: area.minX + area.width * x, y: area.minY + area.height * y)
            _ = model.begin(at: place, tolerance: 0)
            model.end(at: place, constrained: false, tolerance: 0)
            guard !note.isEmpty, let node = model.history.current.nodes.last, model.type(in: node.id) else { continue }
            model.finishTyping(note)
        }
    }
}

// WHY: Hosts the editor the way a pin does, so its keys and its text box can be tried before the pin exists.
final class AnnotatePreviewWindow: NSPanel, PreviewCapturable {
    private let editor: AnnotateEditor

    init?(_ scene: String, renderer: any AnnotationRendering) {
        let isTicket = scene == "annotateTicket"
        guard let image = isTicket ? SampleTicket.image() : try? StubImages.sample() else { return nil }
        let scale: CGFloat = isTicket ? 2 : 1
        let area = CGRect(x: 120, y: 90, width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        var document = AnnotationDocument(viewport: area)
        if scene == "annotateRedact" { document.nodes = Self.covers(area) }
        if isTicket { document.nodes = [Self.cover(.solid, CGRect(x: area.minX + 432, y: area.minY + 275, width: 98, height: 28))] }
        editor = AnnotateEditor(source: EditorSource(image: image, frame: area), document: document,
                                outputs: [.copy, .save, .pin, .text(.selectText), .text(.translate), .agent], renderer: renderer)
        let bar = editor.toolbar, size = (bar as? AnnotateToolbarHost)?.fullSize ?? bar.fittingSize, margin: CGFloat = 24
        let width = max(area.width, size.width) + margin * 2
        super.init(contentRect: CGRect(x: 0, y: 0, width: width, height: area.height + size.height + margin * 2 + 8),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        isMovableByWindowBackground = true
        backgroundColor = Theme.windowBackground
        let picture = NSImageView(image: NSImage(cgImage: image, size: area.size))
        picture.frame = CGRect(x: (width - area.width) / 2, y: size.height + margin + 8, width: area.width, height: area.height)
        editor.view.frame = picture.frame
        bar.frame = CGRect(x: (width - size.width) / 2, y: margin, width: size.width, height: size.height)
        for view in [picture, editor.view, bar] { contentView?.addSubview(view) }
        editor.onOutput = { print("Preview output \($0)") }
        editor.onClose = { [weak self] in self?.close() }
        play(scene, in: area)
    }

    override var canBecomeKey: Bool { !ignoresMouseEvents }

    override func keyDown(with event: NSEvent) {
        if editor.handleKey(event) { return }
        if event.keyCode == 53 { close() } else { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        editor.handleKey(event) || super.performKeyEquivalent(with: event)
    }

    private func play(_ scene: String, in area: CGRect) {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: area.minX + x, y: area.minY + y) }
        func draw(_ tool: AnnotateTool, _ points: CGPoint...) {
            if editor.model.tool != tool { editor.perform(.tool(tool)) }
            _ = editor.model.begin(at: points[0], tolerance: 0)
            points.dropFirst().forEach { editor.model.drag(to: $0, constrained: false, tolerance: 0) }
            editor.model.end(at: points[points.count - 1], constrained: false, tolerance: 0)
        }
        switch scene {
        case "annotateText":
            draw(.text, at(420, 52))
            editor.textView?.insertText("在这里按快捷键\nPress the shortcut here", replacementRange: NSRange(location: NSNotFound, length: 0))
        case "annotateNotes", "annotateNoteTyping":
            editor.addSampleNotes(in: area)
            if scene == "annotateNoteTyping", let node = editor.model.history.current.nodes.last, editor.model.type(in: node.id) {
                editor.textView?.insertText(UIStrings.text("Align with the field", "和输入框对齐"), replacementRange: NSRange(location: NSNotFound, length: 0))
            }
        case "annotateTicket":
            draw(.highlighter, at(28, 293), at(88, 293))
            draw(.line, at(352, 344), at(328, 313))
            draw(.rectangle, at(288, 250), at(346, 308))
            draw(.text, at(358, 332))
            editor.textView?.insertText(UIStrings.text("Window seat!", "靠窗的座位！"), replacementRange: NSRange(location: NSNotFound, length: 0))
            editor.perform(.tool(.rectangle))
        case "annotateRedact":
            editor.perform(.tool(.redact))
        case "annotateSpotlight":
            editor.perform(.tool(.ellipse))
            editor.perform(.choose(.spotlight))
            draw(.ellipse, at(440, 40), at(660, 170))
            draw(.rectangle, at(26, 100), at(330, 180))
        case "annotateMeasure":
            editor.perform(.tool(.line))
            editor.perform(.choose(.dimension))
            draw(.line, at(30, 90), at(330, 94))
            editor.model.arm(.line, as: .curve)
            draw(.line, at(420, 280), at(620, 150))
        case "annotateTooltip", "annotateTooltipBelow":
            draw(.highlighter, at(34, 118), at(300, 118))
            draw(.line, at(600, 300), at(500, 190))
            for x in [440.0, 490, 540] { draw(.counter, at(x, 40)) }
            draw(.pen, at(400, 200), at(440, 214), at(480, 196), at(510, 212))
            draw(.rectangle, at(26, 226), at(552, 300))
            if scene == "annotateTooltipBelow" {
                editor.model.arm(nil)
            }
            let targetKeycap = scene == "annotateTooltipBelow" ? "R" : "⌘T"
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.contentView?.layoutSubtreeIfNeeded()
                if let tracking = HUDTooltipTrackingView.find(in: self.editor.toolbar, matching: { $0.keycap == targetKeycap }) {
                    HUDTooltipController.shared.showImmediately(for: tracking)
                }
            }
        default:
            draw(.highlighter, at(34, 118), at(300, 118))
            draw(.line, at(600, 300), at(500, 190))
            for x in [440.0, 490, 540] { draw(.counter, at(x, 40)) }
            draw(.pen, at(400, 200), at(440, 214), at(480, 196), at(510, 212))
            draw(.rectangle, at(26, 226), at(552, 300))
        }
    }

    private static func covers(_ area: CGRect) -> [AnnotationNode] {
        let kinds: [AnnotateVariant] = AnnotateVariant.covers
        return zip(kinds, [104.0, 135, 166, 236]).map { kind, y in
            cover(kind, CGRect(x: area.minX + 30, y: area.minY + y, width: 300, height: 27))
        }
    }

    private static func cover(_ kind: AnnotateVariant, _ box: CGRect) -> AnnotationNode {
        AnnotationNode(shape: .redact(.rect(box), kind.redaction(size: AnnotateFamily.redact.presets[1])),
                       style: AnnotationStyle(color: AnnotateFamily.redact.standardColor, lineWidth: AnnotateFamily.redact.presets[1]))
    }
}
#endif
