import AppKit
import GlossaCanvas
import GlossaCore

@MainActor
enum AnnotateLane {
    static func makeEditor(_ source: EditorSource, _ document: AnnotationDocument, _ outputs: [SnipOutput],
                           renderer: any AnnotationRendering, storage: AnnotateStyleStorage = .init()) -> any AnnotationEditing {
        AnnotateEditor(source: source, document: document, outputs: outputs, renderer: renderer, storage: storage)
    }

    #if DEBUG
    static func preview(_ scene: String) -> NSWindow? { AnnotatePreviewWindow(scene, renderer: Canvas.renderer) }
    #endif
}

extension AnnotateEditor {
    var activeTool: AnnotateTool? { model.tool }
    var isDrawing: Bool { model.isDragging }
    var activePenColor: InkColor? {
        (model.tool != nil || model.selection != nil || isEditingText) && model.usesColor ? model.color : nil
    }

    func setActivePenColor(_ color: InkColor) -> Bool {
        guard activePenColor != nil else { return false }
        // WHY: A pixel of a see-through picture still names a solid colour. Ink with its alpha could be invisible.
        model.setColor(InkColor(red: color.red, green: color.green, blue: color.blue), isSampled: true)
        return true
    }

    func stepBack() -> Bool {
        if isEditingText { commitText(); return true }
        // WHY: `escape` drops the shape and the tool together. Here the tool stays for one more press.
        if let tool = model.tool, model.selection != nil, !model.isDragging {
            model.arm(nil)
            model.arm(tool)
            return true
        }
        return escape()
    }
}
