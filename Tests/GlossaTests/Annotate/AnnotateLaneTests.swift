import AppKit
import GlossaCanvas
import GlossaCapture
import GlossaCore
import Testing
@testable import Glossa

// WHY: The real renderer belongs to another lane. This one answers clicks from the plain box of each node.
private struct BoxRenderer: AnnotationRendering {
    func draw(_ document: AnnotationDocument, over source: CGImage, frame: CGRect, in context: CGContext) {}
    func node(at point: CGPoint, in document: AnnotationDocument, tolerance: CGFloat) -> AnnotationNode.ID? {
        document.nodes.last { $0.annotateBox.insetBy(dx: -tolerance, dy: -tolerance).contains(point) }?.id
    }
}

@MainActor
@Suite struct AnnotateLaneTests {
    @MainActor private final class Styles {
        var stored: AnnotateStylePreferences, saves = 0
        init(_ stored: AnnotateStylePreferences = .init()) { self.stored = stored }
        var storage: AnnotateStyleStorage { .init(load: { self.stored }, save: { self.stored = $0; self.saves += 1 }) }
    }

    @MainActor private final class Fixture {
        static let area = CGRect(x: -400, y: 100, width: 720, height: 340)
        let editor: any AnnotationEditing, model: AnnotateModel, inner: AnnotateEditor, window: NSWindow
        var changes: [AnnotationDocument] = [], outputs: [SnipOutput] = []

        init(nodes: [AnnotationNode] = [], styles: Styles = Styles()) throws {
            var document = AnnotationDocument(viewport: Self.area)
            document.nodes = nodes
            editor = AnnotateLane.makeEditor(EditorSource(image: try StubImages.sample(size: CGSize(width: 1440, height: 680)), frame: Self.area),
                                             document, [.copy, .pin], renderer: BoxRenderer(), storage: styles.storage)
            inner = try #require(editor as? AnnotateEditor)
            model = inner.model
            window = NSWindow(contentRect: CGRect(origin: .zero, size: Self.area.size), styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            editor.view.frame = CGRect(origin: .zero, size: Self.area.size)
            window.contentView?.addSubview(editor.view)
            editor.onChange = { [weak self] in self?.changes.append($0) }
            editor.onOutput = { [weak self] in self?.outputs.append($0) }
        }

        var nodes: [AnnotationNode] { editor.history.current.nodes }
        var counters: [Int] { nodes.compactMap { if case .counter(let number, _) = $0.shape { number } else { nil } } }

        @discardableResult func key(_ code: UInt16, _ characters: String = "", _ flags: NSEvent.ModifierFlags = [], held: Bool = false) throws -> Bool {
            editor.handleKey(try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: held, keyCode: code)))
        }

        // WHY: Real mouse events also cover the conversion from the window to document points.
        func drag(_ from: CGPoint, _ to: CGPoint, shift: Bool = false, clicks: Int = 1) {
            let view = editor.view
            func send(_ type: NSEvent.EventType, _ point: CGPoint, _ action: (NSEvent) -> Void) {
                let place = view.convert(CGPoint(x: point.x - Self.area.minX, y: point.y - Self.area.minY), to: nil)
                NSEvent.mouseEvent(with: type, location: place, modifierFlags: shift ? .shift : [], timestamp: 0, windowNumber: window.windowNumber,
                                   context: nil, eventNumber: 0, clickCount: clicks, pressure: 1).map(action)
            }
            send(.leftMouseDown, from, view.mouseDown); send(.leftMouseDragged, to, view.mouseDragged); send(.leftMouseUp, to, view.mouseUp)
        }

        func click(_ point: CGPoint) { drag(point, point) }
        func type(_ text: String) { inner.textView?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)) }
        func compose(_ text: String) {
            inner.textView?.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0),
                                          replacementRange: NSRange(location: NSNotFound, length: 0))
        }
    }

    private static let digits: [UInt16] = [0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19]
    private static let escape: UInt16 = 0x35, z: UInt16 = 0x06, tab: UInt16 = 0x30, left: UInt16 = 0x7B, bracket: UInt16 = 0x1E

    @Test func aNoteBelongsToItsNumberAndSurvivesEditingDeletingAndUndo() async throws {
        let badge = AnnotationNode(shape: .counter(1, center: CGPoint(x: 0, y: 200)), style: AnnotationStyle(color: Theme.Ink.colors[0], lineWidth: 3))
        let fixture = try Fixture(nodes: [badge]), model = fixture.model // WHY: With the number tool in hand, the first click must take the badge, not put a second one on top of it.
        model.arm(.counter); for clicks in [1, 2] { fixture.drag(CGPoint(x: 0, y: 200), CGPoint(x: 0, y: 200), clicks: clicks) }
        #expect(fixture.inner.textView != nil && fixture.counters == [1] && model.shown.nodes.count == 1)
        fixture.type("  Wrong total \n"); fixture.inner.commitText(); #expect(fixture.nodes.map(\.note) == ["Wrong total"] && fixture.nodes[0].shape == badge.shape && fixture.changes.count == 1 && model.type(in: badge.id)); model.finishTyping("")
        // WHY: Emptying a note must leave the number, unlike emptying free text, which removes it.
        #expect(fixture.nodes.map(\.note) == [""] && fixture.counters == [1])
        // WHY: With the words printed below, the spot beside the number is free, and moving the number must not drop them.
        model.undo(); model.notesBelow = true; fixture.drag(CGPoint(x: 0, y: 200), CGPoint(x: 10, y: 210)); #expect(model.hit(CGPoint(x: 50, y: 210), tolerance: 0) == nil && fixture.nodes.map(\.note) == ["Wrong total"] && fixture.nodes[0].shape != badge.shape)
        // WHY: An area lower than the note shows the line with the caret, also at the start, at the end of a line and while selecting upwards.
        fixture.inner.setViewport(CGRect(x: -20, y: 195, width: 40, height: 30)); #expect(model.type(in: badge.id)); let view = try #require(fixture.inner.textView), end = view.frame.minY
        view.setSelectedRange(NSRange(location: 0, length: 0)); await waitUntil { view.frame.minY > end }; let start = view.frame.minY
        view.moveToEndOfLine(nil); for _ in 0..<5 { await Task.yield(); try await Task.sleep(for: .milliseconds(5)) }; #expect(view.frame.minY == start && view.selectedRange().location > 0 && start >= 95 && end < 95)
        view.setSelectedRange(NSRange(location: view.selectedRange().location + 1, length: 0)); await waitUntil { view.frame.minY < start }; let second = view.frame.minY; view.moveUpAndModifySelection(nil); await waitUntil { view.frame.minY == start }; #expect(view.frame.minY == start && second < start && view.selectedRange().length > 0); view.string = "abc\ndef\nghi"; view.setSelectedRange(NSRange(location: 4, length: 0)); await waitUntil { view.frame.minY == second }; view.moveDownAndModifySelection(nil); await waitUntil { view.frame.minY < second }; #expect(view.frame.minY < second && view.selectedRange() == NSRange(location: 4, length: 4))
    }

    // WHY: The user checks the picture before handing it over. Words it no longer shows must not travel beside it.
    @Test func wordsHiddenInThePictureDoNotTravelBesideIt() async throws {
        var style = AnnotationStyle(color: Theme.Ink.colors[0], lineWidth: 3), document = AnnotationDocument(viewport: Fixture.area)
        let badge = AnnotationNode(shape: .counter(1, center: CGPoint(x: 0, y: 200)), style: style, note: "Secret"); style.filled = true
        let beside = CGRect(x: 20, y: 190, width: 30, height: 20), over = CGRect(x: -20, y: 180, width: 40, height: 40)
        func left(_ nodes: [AnnotationNode]) -> [String] { document.nodes = nodes; return Canvas.legible(document).nodes.filter { $0.id == badge.id }.map(\.note) }
        func node(_ shape: AnnotationNode.Shape, _ width: CGFloat? = nil) -> AnnotationNode { var style = style; style.lineWidth = width ?? style.lineWidth; return .init(shape: shape, style: style) }
        #expect(left([badge, node(.rectangle(beside, cornerRadius: 0))]) == [""] && left([badge, node(.erase(.rect(beside)))]) == [""] && left([badge, node(.ellipse(over))]) == [] && left([badge, node(.erase(.rect(over)))]) == [])
        // WHY: Below the picture no ink reaches the words, so there they go only with their number.
        func below(_ nodes: [AnnotationNode]) -> String? { document.nodes = nodes; return Captions(Canvas.legible(document, notesBelow: true))?.words }
        func arrow(_ width: CGFloat) -> AnnotationNode { node(.line(from: CGPoint(x: -180, y: 200), to: CGPoint(x: 44, y: 200), heads: .end), width) }; // WHY: A small number on a broad one, which hides the first though it is itself hidden. Then three things that hide it only together.
        let covers = [[node(.ellipse(over))], [node(.text("Over", origin: over.origin, fontSize: 30))], [arrow(24)], [node(.counter(2, center: CGPoint(x: 12, y: 200)), 12), node(.counter(3, center: CGPoint(x: 12, y: 200)))], [-40, 2].map { node(.rectangle(CGRect(x: -40, y: 200 + $0, width: 80, height: 38), cornerRadius: 0)) } + [arrow(8)]]
        #expect([node(.rectangle(beside, cornerRadius: 0)), arrow(3)].allSatisfy { below([badge, $0]) == "1. Secret" } && covers.map { below([badge] + $0) } == [nil, nil, nil, nil, nil])
        // WHY: A thick pen hides words as a fill does, while a thin line under them leaves them readable.
        func pen(_ width: CGFloat, _ y: CGFloat) -> AnnotationNode { node(.pencil([CGPoint(x: 18, y: y), CGPoint(x: 90, y: y)]), width) }
        #expect(left([badge, pen(24, 200)]) == [""] && left([badge, pen(2, 206)]) == ["Secret"])
        // WHY: A flat frame with a broad line closes over its own inside. A frame around a control only points at it.
        style.filled = false; style.lineWidth = 24; #expect(left([badge, node(.rectangle(CGRect(x: 18, y: 193, width: 70, height: 14), cornerRadius: 0))]) == [""]); style.filled = true
        // WHY: Earlier ink and every mask lie beneath the number.
        #expect(left([node(.rectangle(beside, cornerRadius: 0)), badge, node(.redact(.rect(beside), .solidMask))]) == ["Secret"])
        // WHY: The edge pushes a note back into the picture. One whose number was cropped away must stay out.
        document.viewport = CGRect(x: -100, y: 230, width: 300, height: 100); #expect(below([badge]) == nil)
        let blank = try StubImages.sample(size: CGSize(width: 300, height: 100)), cropped = await Canvas.renderer.flatten(document, over: blank, frame: document.viewport)
        document.nodes = []; let bare = await Canvas.renderer.flatten(document, over: blank, frame: document.viewport); #expect(cropped?.dataProvider?.data == bare?.dataProvider?.data && bare != nil)
    }

    @Test func digitsArmToolsAndTabChangesTheirStyle() throws {
        let fixture = try Fixture()
        for (code, tool) in zip(Self.digits, AnnotateTool.allCases) {
            // WHY: A Chinese input method reports other characters for the same key.
            #expect(try fixture.key(code, "，") && fixture.model.tool == tool && fixture.editor.hasTool)
        }
        #expect(try fixture.key(Self.digits[8]) && !fixture.editor.hasTool)
        #expect(try !fixture.key(Self.tab) && !fixture.key(Self.bracket) && !fixture.key(Self.digits[0], "1", .command))
        try fixture.key(Self.digits[2])
        fixture.drag(CGPoint(x: 0, y: 200), CGPoint(x: 60, y: 200))
        #expect(try fixture.key(Self.tab) && fixture.key(Self.tab) && fixture.key(Self.bracket))
        fixture.model.arm(.line); fixture.model.arm(.line)
        fixture.drag(CGPoint(x: 0, y: 300), CGPoint(x: 60, y: 300))
        for node in fixture.nodes {
            guard case .line(_, _, let heads) = node.shape else { Issue.record("Expected a line"); continue }
            #expect(heads == .none && node.style.lineWidth == 5)
        }
        #expect(fixture.nodes.count == 2)

        let letters: [(UInt16, AnnotateTool, AnnotateVariant?)] = [
            (0x01, .rectangle, .spotlight), (0x0F, .rectangle, .outline), (0x1F, .ellipse, .outline), (0x01, .ellipse, .spotlight), (0x00, .line, .arrow),
            (0x02, .line, .dimension), (0x25, .line, .line), (0x23, .pen, nil), (0x04, .highlighter, nil), (0x11, .text, nil), (0x2D, .counter, nil),
            (0x2E, .redact, .mosaic), (0x0E, .eraser, nil),
        ]
        for (code, tool, variant) in letters {
            #expect(try fixture.key(code, "，") && fixture.model.tool == tool && fixture.model.variant == variant && fixture.model.selection == nil, "\(tool)")
            #expect(try fixture.key(code, held: true) && fixture.model.tool == tool, "A held key must not put the tool down")
        }
        #expect(try fixture.key(0x0E) && !fixture.editor.hasTool && !fixture.key(0x08, "c"), "C copies the colour under the pointer")
        for flags in [NSEvent.ModifierFlags.option, .command, .shift, .control] { #expect(try !fixture.key(0x00, "a", flags) && !fixture.editor.hasTool) }
        #expect(fixture.nodes.count == 2, "Letters pick tools and leave finished shapes alone")
    }

    // WHY: Editor and renderer both know the marker is translucent. If both applied it, or neither did, text would vanish.
    @Test func highlighterInkFadesExactlyOnce() async throws {
        let fixture = try Fixture(), context = try #require(CGContext.bitmap(width: 720, height: 340, space: nil))
        context.setFillColor(gray: 1, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: 720, height: 340))
        let page = try #require(context.makeImage())
        fixture.model.arm(.highlighter); fixture.drag(CGPoint(x: -300, y: 200), CGPoint(x: -100, y: 200))
        let marked = try #require(await Canvas.renderer.flatten(fixture.editor.history.current, over: page, frame: Fixture.area))
        let ink = try #require(PixelSample(marked, x: 200, y: 100)).sRGB
        #expect(abs(ink.blue - (1 - 0.45 * 0.8)) < 0.02 && ink.red > 0.99)
    }

    @Test func undoFreesTheStepNumber() throws {
        let fixture = try Fixture()
        fixture.model.arm(.counter); fixture.click(CGPoint(x: -300, y: 150)); fixture.click(CGPoint(x: -200, y: 150))
        #expect(fixture.counters == [1, 2])
        #expect(try fixture.key(Self.z, "z", .command) && fixture.counters == [1])
        fixture.click(CGPoint(x: -100, y: 150))
        #expect(fixture.counters == [1, 2] && !fixture.editor.history.canRedo)
        try fixture.key(Self.z, "z", .command); try fixture.key(Self.z, "z", [.command, .shift])
        #expect(fixture.counters == [1, 2])
        try fixture.key(Self.z, "z", .command)
        #expect(try fixture.key(0x10, "y", .command) && fixture.counters == [1, 2])
        #expect(fixture.changes.map(\.nodes.count) == [1, 2, 1, 2, 1, 2, 1, 2])
    }

    @Test(arguments: [(CGPoint(x: 30, y: -80), CGPoint(x: 80, y: -80), CGPoint(x: 0, y: -80)),
                      (CGPoint(x: -50, y: 40), CGPoint(x: -50, y: 50), CGPoint(x: -45, y: 45)),
                      (CGPoint(x: 90, y: 10), CGPoint(x: 90, y: 90), CGPoint(x: 90, y: 0))])
    func shiftDrawsSquaresAndStraightAngles(offset: CGPoint, square: CGPoint, angle: CGPoint) throws {
        let fixture = try Fixture(), start = CGPoint(x: 10, y: 250)
        func at(_ offset: CGPoint) -> CGPoint { CGPoint(x: start.x + offset.x, y: start.y + offset.y) }
        for tool in [AnnotateTool.rectangle, .ellipse, .line] {
            fixture.model.arm(tool); fixture.drag(start, at(offset), shift: true)
        }
        let box = AnnotateGeometry.rect(start, at(square))
        #expect(fixture.nodes.map(\.shape) == [.rectangle(box, cornerRadius: Theme.Radius.sm), .ellipse(box),
                                               .line(from: start, to: at(angle), heads: .end)])
    }

    @Test func existingShapesMoveResizeRecolorAndDisappear() throws {
        let box = CGRect(x: 0, y: 200, width: 100, height: 50), style = AnnotationStyle(color: Theme.Ink.standard, lineWidth: 4)
        let fixture = try Fixture(nodes: [AnnotationNode(shape: .ellipse(box), style: style)])
        #expect(!fixture.editor.history.canUndo)
        fixture.drag(CGPoint(x: 250, y: 400), CGPoint(x: 260, y: 400))
        #expect(fixture.changes.isEmpty)
        #expect(try !fixture.key(0x33) && !fixture.key(Self.left))
        let view = fixture.editor.view
        #expect(view.hitTest(NSPoint(x: 650, y: 40)) == nil && view.hitTest(NSPoint(x: 450, y: 340 - 125)) === view)

        // WHY: A pin zooms by enlarging the frame around fixed bounds. The reach of a click must not grow with the picture.
        view.setFrameSize(CGSize(width: 1440, height: 680)); view.setBoundsSize(Fixture.area.size)
        #expect(view.hitTest(NSPoint(x: 800 - 8, y: 680 - 250)) == nil && view.hitTest(NSPoint(x: 800 - 4, y: 680 - 250)) === view)
        #expect(!view.acceptsFirstResponder)

        fixture.click(CGPoint(x: 50, y: 225))
        #expect(fixture.model.selection != nil && fixture.changes.isEmpty)
        fixture.drag(CGPoint(x: 50, y: 225), CGPoint(x: 70, y: 235))
        #expect(fixture.nodes[0].annotateBox == box.offsetBy(dx: 20, dy: 10))
        // WHY: One source pixel is half a point on this 2x picture, and a held key is one undo step.
        for held in [false, true, true] { try fixture.key(Self.left, held: held) }
        #expect(fixture.nodes[0].annotateBox == box.offsetBy(dx: 18.5, dy: 10) && fixture.changes.count == 4)
        try fixture.key(Self.z, "z", .command)
        #expect(fixture.nodes[0].annotateBox == box.offsetBy(dx: 20, dy: 10))
        fixture.drag(CGPoint(x: 120, y: 260), CGPoint(x: 220, y: 270), shift: true)
        #expect(fixture.nodes[0].annotateBox == CGRect(x: 20, y: 210, width: 200, height: 100))
        fixture.model.setColor(Theme.Ink.colors[4])
        #expect(fixture.nodes[0].style.color == Theme.Ink.colors[4])
        #expect(try fixture.key(0x33) && fixture.nodes.isEmpty && fixture.model.selection == nil)
        for _ in 0..<4 { fixture.model.undo() }
        #expect(fixture.nodes[0].annotateBox == box && !fixture.editor.history.canUndo)
        #expect(fixture.model.selection == nil)

        // WHY: These kinds carry more than two points or a source scale, which a plain resize or a change of kind would lose.
        do {
            let fixture = try Fixture(), model = fixture.model
            func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
            model.arm(.line, as: .curve); fixture.drag(at(0, 300), at(100, 300))
            #expect(fixture.nodes[0].shape == .curve(from: at(0, 300), control: at(50, 260), to: at(100, 300), heads: .end))
            // WHY: The middle handle lies on the ink. Dropping it at a point must put the curve through that point.
            fixture.drag(at(50, 280), at(60, 350))
            #expect(fixture.nodes[0].shape == .curve(from: at(0, 300), control: at(70, 400), to: at(100, 300), heads: .end))
            fixture.drag(at(100, 300), at(120, 320))
            #expect(fixture.nodes[0].shape == .curve(from: at(0, 300), control: at(80, 410), to: at(120, 320), heads: .end))
            fixture.inner.perform(.choose(.dimension))
            #expect(fixture.nodes[0].shape == .dimension(from: at(0, 300), to: at(120, 320), pixelScale: 2) && !model.usesSize)

            model.arm(nil)
            for (code, end, shift, snapped) in [(UInt16(0x02), at(100, 210), false, at(100, 200)), (0x02, at(100, 212), false, at(100, 212)),
                                                (0x02, at(-9, 300), false, at(0, 300)), (0x02, at(100, 212), true, at(100, 200))] {
                try fixture.key(code); fixture.drag(at(0, 200), end, shift: shift); model.arm(nil)
                #expect(fixture.nodes.last?.shape == .dimension(from: at(0, 200), to: snapped, pixelScale: 2))
            }

            let box = CGRect(x: -300, y: 150, width: 80, height: 40)
            try fixture.key(0x01); fixture.drag(box.origin, at(box.maxX, box.maxY))
            func dim() -> Double? { fixture.nodes.last?.annotateDim }
            #expect(fixture.nodes.last?.shape == .spotlight(.rectangle(box, cornerRadius: Theme.Radius.sm), dimAlpha: 0.52) && !model.usesColor)
            for _ in 0..<2 { try fixture.key(Self.bracket) }
            for _ in 0..<2 { try fixture.key(0x21) }
            #expect(dim() == 0.52)
            for _ in 0..<9 { try fixture.key(Self.bracket, held: true) }
            #expect(dim() == 0.8)
            for _ in 0..<20 { try fixture.key(0x21, held: true) }
            #expect(dim() == 0.25)
            fixture.inner.perform(.choose(.filled))
            #expect(fixture.nodes.last?.shape == .rectangle(box, cornerRadius: Theme.Radius.sm) && fixture.nodes.last?.style.filled == true)

            model.arm(.redact); fixture.inner.perform(.area(.brush)); fixture.inner.perform(.choose(.smartFill))
            #expect(model.usesSize && !model.usesColor)
            let count = fixture.nodes.count
            fixture.drag(at(-300, 400), at(-200, 400))
            #expect(fixture.nodes.count == count + 1 && model.selection == nil, "A level stroke has a box without height")
            #expect(fixture.nodes.last?.shape == .redact(.brush(points: [at(-300, 400), at(-200, 400)], width: 16), .smartFill))
            model.arm(nil); fixture.click(at(-250, 400)); model.setSize(32); fixture.inner.perform(.choose(.mosaic))
            #expect(fixture.nodes.last?.shape == .redact(.brush(points: [at(-300, 400), at(-200, 400)], width: 32), .mosaic(block: 32)))
        }
    }

    @Test func typingOwnsEveryKeyAndEscapeLeavesOneLevelAtATime() throws {
        let fixture = try Fixture(), editor = fixture.editor
        try fixture.key(Self.digits[6]); fixture.click(CGPoint(x: -300, y: 200))
        #expect(editor.isEditingText)
        fixture.compose("ni")
        #expect(fixture.inner.textView?.hasMarkedText() == true)
        try fixture.key(Self.digits[0], "1")
        // WHY: No input method runs here, so AppKit accepts the letters and then types the digit.
        #expect(fixture.model.tool == .text && editor.isEditingText && fixture.inner.textView?.string == "ni1")
        fixture.compose("ni hao")
        #expect(editor.escape() && editor.isEditingText && fixture.inner.textView?.hasMarkedText() == false)
        #expect(fixture.inner.textView?.string == "ni1" && fixture.changes.isEmpty)
        fixture.inner.textView?.string = ""; fixture.type("步骤 1")
        #expect(try fixture.key(Self.escape, "\u{1B}") && !editor.isEditingText && editor.hasTool)
        guard case .text("步骤 1", _, 20) = fixture.nodes.first?.shape else { Issue.record("The note was not kept"); return }
        #expect(editor.escape() && !editor.hasTool && fixture.model.selection == nil)
        #expect(!editor.escape())

        #expect(fixture.model.type(in: fixture.nodes[0].id) && fixture.model.shown.nodes.isEmpty)
        fixture.inner.textView?.string = " "; editor.commitText()
        #expect(fixture.nodes.isEmpty && fixture.changes.count == 2)
    }

    // WHY: The host owns the save error and the slow outputs, so the editor must hand over a finished picture and stay usable.
    @Test func outputsKeepTheWordsBeingTypedAndSourcesMayBeEmpty() throws {
        let fixture = try Fixture()
        #expect(!fixture.editor.history.canUndo && !fixture.editor.history.canRedo && fixture.editor.toolbar.fittingSize.width > 0)
        fixture.model.arm(.text); fixture.click(CGPoint(x: -300, y: 200)); fixture.type("Bug")
        fixture.inner.perform(.output(.copy))
        #expect(fixture.outputs == [.copy] && fixture.nodes.count == 1 && !fixture.editor.isEditingText)
        var moved = fixture.editor.history.current; moved.viewport.size.width = 300
        fixture.editor.apply(moved)
        #expect(fixture.editor.history.current.viewport.width == 300 && fixture.editor.history.canUndo)
        fixture.editor.source.frame = .zero; fixture.editor.view.display()
        #expect(fixture.editor.view.hitTest(NSPoint(x: 10, y: 10)) === fixture.editor.view)
    }

    // WHY: The owner found 29 controls on a fresh capture. Settings must wait for the tool or shape they belong to.
    @Test func theBarStaysSmallUntilAToolNeedsMore() async throws {
        let fixture = try Fixture(), model = fixture.model
        let offered: [SnipOutput] = [.copy, .save, .quickSave, .pin, .text(.selectText), .text(.translate)]
        func plan() -> AnnotateBarPlan { AnnotateBarPlan(model, outputs: offered) }
        fixture.inner.onClose = {}
        #expect(AnnotateTool.text.hudIcon == .text && AnnotateTool.redact.hudIcon == .redact && HUDStrokeWeightIcon.weights == [1.6, 3.2, 5.2])
        #expect(AnnotateVariant.outline.hudIcon(for: .ellipse) == .outlineCircle && AnnotateVariant.filled.hudIcon(for: .rectangle) == .filledSquare)
        #expect(AnnotateVariant.spotlight.hudIcon(for: .ellipse) == .spotlightCircle)
        #expect(SnipOutput.text(.translate).hudIcon == .translate && SnipOutput.copy.hudIcon == .confirm)
        #expect(Theme.HUD.isLightSwatch(InkColor(red: 0.86, green: 0.86, blue: 0.86)) && !Theme.HUD.isLightSwatch(InkColor(red: 0.75, green: 0.75, blue: 0.75)))
        for (hex, dark, ring, alpha) in [(0xFCFCFD, false, 0x0F172A, 0.26), (0x1C2024, false, 0x0F172A, 0.12), (0xE5484D, false, 0x0F172A, 0.10),
                                         (0xFCFCFD, true, 0xFFFFFF, 0.22), (0x1C2024, true, 0xFFFFFF, 0.40), (0xE5484D, true, 0xFFFFFF, 0.18)] as [(UInt32, Bool, UInt32, CGFloat)] {
            let border = Theme.HUD.nsSwatchBorder(for: InkColor(hex: hex), dark: dark, accessibility: .init()), want = InkColor(hex: ring)
            #expect(abs(border.alphaComponent - alpha) < 0.001 && abs(border.redComponent - want.red) < 0.01 && abs(border.blueComponent - want.blue) < 0.01, "\(hex) dark=\(dark)")
        }
        for (filledIcon, outlineIcon) in [(HUDIconView.Icon.filledSquare, HUDIconView.Icon.outlineSquare), (.filledCircle, .outlineCircle)] {
            func alpha(_ icon: HUDIconView.Icon, _ x: Int, _ y: Int) throws -> CGFloat {
                let ctx = try #require(CGContext.bitmap(width: 36, height: 36, space: CGColorSpace(name: CGColorSpace.sRGB)))
                HUDIconView.draw(icon, in: CGRect(x: 0, y: 0, width: 36, height: 36), color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1), context: ctx, flipped: true)
                let rendered = try #require(ctx.makeImage())
                return try #require(PixelSample(rendered, x: x, y: y)).sRGB.alpha
            }
            #expect(try alpha(filledIcon, 18, 18) > 0.98 && alpha(filledIcon, 9, 18) > 0.98 && alpha(outlineIcon, 18, 18) < 0.02)
        }
        #expect(plan().outputs == [.text(.translate), .save, .pin, .copy] && plan().canClose && plan().buttonCount == 12 && plan().options.isEmpty)
        model.canSelectText = true; model.canPickColor = true; #expect(plan().canSelectText && plan().canPickColor && plan().buttonCount == 14 && fixture.editor.toolbar.fittingSize == CGSize(width: 480, height: 52)); model.canSelectText = false; model.canPickColor = false
        let buttons = plan().buttonCount
        let size = fixture.editor.toolbar.fittingSize
        let expected: [(AnnotateTool, [AnnotateBarPlan.Option])] = [
            (.rectangle, [.variants([.outline, .filled, .spotlight]), .sizes, .colors]), (.ellipse, [.variants([.outline, .filled, .spotlight]), .sizes, .colors]),
            (.line, [.variants([.arrow, .curve, .line, .dimension]), .sizes, .colors]),
            (.pen, [.tools([.pen, .highlighter]), .sizes, .colors]), (.highlighter, [.tools([.pen, .highlighter]), .sizes, .colors]),
            (.text, [.sizes, .colors]), (.counter, [.colors]), (.redact, [.variants([.mosaic, .blur, .solid, .smartFill]), .areas, .sizes]),
        ]
        for (tool, options) in expected { model.arm(tool); #expect(plan().options == options, "\(tool)") }
        fixture.inner.perform(.choose(.solid))
        #expect(model.variant == .solid && plan().options == [.variants(AnnotateVariant.covers), .areas])
        fixture.inner.perform(.area(.brush))
        #expect(plan().options == [.variants(AnnotateVariant.covers), .areas, .sizes])
        model.arm(.line, as: .dimension)
        #expect(plan().options == [.variants(AnnotateVariant.lines), .colors])
        model.arm(.ellipse, as: .spotlight)
        #expect(plan().options == [.variants(AnnotateVariant.shapes), .dims])
        model.arm(.ellipse, as: .outline)
        model.arm(.pen); model.arm(nil)
        #expect(plan().options.isEmpty && model.brush == .pen)
        model.arm(.rectangle); fixture.drag(CGPoint(x: 0, y: 200), CGPoint(x: 60, y: 240)); model.arm(nil)
        #expect(model.history.canUndo && plan().buttonCount == buttons && plan().options.isEmpty)
        fixture.click(CGPoint(x: 30, y: 220))
        #expect(model.tool == nil && plan().options == [.variants(AnnotateVariant.shapes), .sizes, .colors], "A selected shape brings its settings back")
        for (choice, filled) in [(AnnotateVariant.filled, true), (.filled, true), (.outline, false)] {
            fixture.inner.perform(.choose(choice))
            #expect(model.variant == choice && fixture.nodes[0].style.filled == filled)
        }
        // WHY: Hosts place the bar once. If it grew, the tools would move away from under the pointer.
        let bar = try #require(fixture.editor.toolbar as? AnnotateToolbarHost), screen = NSView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        #expect(fixture.editor.toolbar.fittingSize == size && size == CGSize(width: 480, height: 52) && bar.rows[1].width == 390 && bar.rows[1].height == 34)
        model.setSize(3); model.setColor(InkColor(red: 0.2, green: 0.4, blue: 0.6))
        #expect(bar.rows[1].width == 442 && fixture.editor.toolbar.fittingSize == size)
        model.setSize(4); model.setColor(Theme.Ink.standard); screen.addSubview(bar)
        // WHY: At the bottom of a display the settings must open upward and still take clicks, and the room beside the rows must not.
        for (y, isUp) in [(CGFloat(0), true), (300, false)] {
            bar.frame = CGRect(origin: CGPoint(x: 0, y: y), size: size)
            let rows = bar.rows.map { bar.convert($0, to: screen) }
            #expect(rows.count == 2 && rows.allSatisfy(screen.bounds.contains) && (rows[1].minY > rows[0].minY) == isUp)
            #expect(rows.allSatisfy { screen.hitTest(CGPoint(x: $0.midX, y: $0.midY))?.isDescendant(of: bar) == true })
            #expect(screen.hitTest(CGPoint(x: 1, y: rows[1].midY)) === screen)
        }
        let narrow = NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        narrow.addSubview(bar); bar.frame = CGRect(origin: CGPoint(x: 4, y: 208), size: size)
        #expect(narrow.bounds.contains(bar.convert(bar.rows[1], to: narrow)))
        let previousTheme = Theme.current; defer { Theme.current = previousTheme }; Theme.current = .green
        fixture.window.backgroundColor = .white; fixture.window.contentView?.addSubview(bar)
        bar.frame = CGRect(origin: .zero, size: bar.fullSize); bar.layoutSubtreeIfNeeded()
        let row = bar.rows[0], samples = try [NSAppearance.Name.aqua, .darkAqua].map { name -> (surface: InkColor, keycap: InkColor) in
            fixture.window.appearance = NSAppearance(named: name)
            let rep = try #require(bar.bitmapImageRepForCachingDisplay(in: bar.bounds))
            bar.layoutSubtreeIfNeeded(); bar.displayIfNeeded(); bar.cacheDisplay(in: bar.bounds, to: rep)
            let image = try #require(rep.cgImage), scale = CGFloat(image.width) / bar.bounds.width
            return (try #require(PixelSample(image, x: Int((row.minX + 3) * scale), y: Int(row.midY * scale))).sRGB,
                    try #require(PixelSample(image, x: Int((row.maxX - 31) * scale), y: Int((row.midY - 9) * scale))).sRGB)
        }
        #expect(samples[0].surface.red > 0.80 && samples[1].surface.red < 0.30, "Light and Dark frosted trays resolve distinctly")
        #expect(samples.allSatisfy { $0.keycap.green > 0.50 && $0.keycap.red < 0.15 }, "Arc Emerald confirm keycap resolves emerald green in Light and Dark")
        // WHY: Both modes look alike in a bitmap, yet the wrong one blurs the desktop behind a frozen capture or nothing behind a pin.
        func blending(_ view: NSView) -> [NSVisualEffectView.BlendingMode] {
            ((view as? NSVisualEffectView).map { [$0.blendingMode] } ?? []) + view.subviews.flatMap(blending)
        }
        let blurs = !Theme.Accessibility.current(for: bar.effectiveAppearance).increasesContrast && !Theme.Accessibility.current().reducesTransparency
        #expect(bar.vibrancy == .withinWindow && blending(bar).allSatisfy { $0 == .withinWindow } && blending(bar).isEmpty != blurs)
        let board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() }
        let services = SnipServices(detector: DetectionLane.makeDetector(), text: TextLane.makeText(reader: CountedImageReader([])) { _, _ in fatalError() }, renderer: BoxRenderer(),
                                    makeEditor: { _, _, _ in fixture.editor }, exporter: SnipExporter(clipboard: ImageClipboard(board), pasteboard: board, folder: { .temporaryDirectory }) { _, _, _ in }, pasteboard: board,
                                    preferences: { CapturePreferences() }, translateText: { _, _ in })
        let pin = PinModel(PinnedItem(content: .image(try StubImages.sample(size: CGSize(width: 320, height: 120))), document: AnnotationDocument(viewport: Fixture.area),
                                      placement: .init(center: Fixture.area.origin)), services: services)
        pin.perform(.annotate)
        let panel = PinBarPanel(pin: pin, role: .tools); defer { panel.leave() }
        #expect(pin.isEditing && panel.stage(below: fixture.window) && panel.contentView === bar && bar.vibrancy == .behindWindow)
        bar.layoutSubtreeIfNeeded()
        #expect(blending(bar).allSatisfy { $0 == .behindWindow } && blending(bar).isEmpty != blurs)
    }

    @Test func aSampledColorReachesTheToolInHandOnly() throws {
        let styles = Styles(), fixture = try Fixture(styles: styles), editor = fixture.editor, color = InkColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 0.3)
        #expect(editor.activeTool == nil && editor.activePenColor == nil && !editor.setActivePenColor(color))
        try fixture.key(Self.digits[0])
        #expect(editor.setActivePenColor(color) && editor.activePenColor?.hexText == color.hexText && editor.activePenColor?.alpha == 1)
        fixture.drag(CGPoint(x: 0, y: 200), CGPoint(x: 60, y: 240))
        #expect(fixture.nodes.first?.style.color.hexText == color.hexText)
        // WHY: A right-click leaves the shape first and the tool after it.
        #expect(editor.stepBack() && editor.activeTool == .rectangle && fixture.model.selection == nil)
        #expect(editor.stepBack() && editor.activeTool == nil && !editor.stepBack())
        try fixture.key(Self.digits[7])
        #expect(!editor.setActivePenColor(color), "A mosaic has no colour")

        // WHY: A colour from the screen is capture content and must never reach the settings file, not even with a later change of size.
        try fixture.key(Self.digits[0]); fixture.inner.perform(.color(color)); fixture.inner.perform(.size(8))
        #expect(styles.stored.inkColorHex == nil && styles.stored.inkWidth == 8 && fixture.model.color.hexText == color.hexText)
        fixture.inner.perform(.color(Theme.Ink.colors[4])); fixture.inner.perform(.choose(.spotlight)); fixture.inner.perform(.dim(0.68))
        // WHY: Another editor stored its own change meanwhile, and a pin that stays open must not put the old value back.
        styles.stored.textSize = 32
        fixture.model.arm(.highlighter); fixture.model.setColor(Theme.Ink.colors[0]); fixture.model.setColor(Theme.Ink.highlighter)
        #expect(styles.stored.textSize == 32 && styles.stored.highlighterColorHex == nil && styles.stored.brush == .highlighter)
        let saves = styles.saves, next = try Fixture(styles: styles)
        #expect(!next.editor.hasTool && next.model.brush == .highlighter && !next.editor.history.canUndo && styles.saves == saves)
        next.model.arm(.highlighter)
        #expect(next.model.color == Theme.Ink.highlighter)
        next.model.arm(.rectangle)
        #expect(next.model.variant == .spotlight && next.model.dimAlpha == 0.68)
        next.model.arm(.line)
        #expect(next.model.color == Theme.Ink.colors[4] && next.model.size == 8)
    }
}
