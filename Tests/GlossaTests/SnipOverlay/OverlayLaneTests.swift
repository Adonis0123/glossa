import AppKit
import GlossaCanvas
import GlossaCore
import Testing
@testable import Glossa

@MainActor private final class FakeEditor: AnnotationEditing {
    let views = [NSView()], toolbar = NSView()
    var sources: [EditorSource]
    var history: EditHistory<AnnotationDocument>
    var onChange: ((AnnotationDocument) -> Void)?, onOutput: ((SnipOutput) -> Void)?
    var hasTool = false, isEditingText = false, isDrawing = false, committed = 0, takesColor = true
    var activePenColor: InkColor?

    init(_ source: EditorSource, _ document: AnnotationDocument) { (sources, history) = ([source], EditHistory(document)) }
    func apply(_ document: AnnotationDocument) { history.commit(document); onChange?(document) }
    func handleKey(_ event: NSEvent) -> Bool { false }
    func escape() -> Bool {
        if isEditingText { isEditingText = false } else if hasTool { hasTool = false } else { return false }
        return true
    }
    func commitForOutput() { commitText() }
    func setActivePenColor(_ color: InkColor) -> Bool { if takesColor { activePenColor = color }; return takesColor }
    // WHY: Text being typed is not in the document until it is committed, which is what makes it easy to lose.
    func commitText() {
        committed += 1; guard isEditingText else { return }; isEditingText = false
        var document = history.current
        document.nodes.append(AnnotationNode(shape: .text("note", origin: .zero, fontSize: 14), style: .init(color: Theme.Ink.standard, lineWidth: 2)))
        apply(document)
    }
}

private struct TextReader: ImageTextReading {
    var lines: [RecognizedLine] = [], fails = false
    var gate: AsyncStream<Void>?
    func lines(in image: CGImage) async throws -> [RecognizedLine] {
        if let gate { for await _ in gate { break } }
        if fails { throw URLError(.unknown) }
        return lines
    }
}

private actor CountingDetector: RegionDetecting {
    let answer: @Sendable (CGPoint) -> [CGRect]
    init(_ answer: @escaping @Sendable (CGPoint) -> [CGRect]) { self.answer = answer }
    private(set) var points: [CGPoint] = []
    private var mostOpen = 0, open = 0
    var overlapped: Bool { mostOpen > 1 }
    func regions(showing visible: Set<CGWindowID>) async -> RegionIndex { RegionIndex() }
    func elements(at point: CGPoint, in window: DetectedRegion) async -> [DetectedRegion] {
        points.append(point); open += 1; mostOpen = max(mostOpen, open)
        try? await Task.sleep(for: .milliseconds(30))
        open -= 1
        return answer(point).map { DetectedRegion(kind: .element, frame: $0, windowID: window.windowID) }
    }
}

private struct SlowDetector: RegionDetecting {
    var found: [DetectedRegion]
    func regions(showing visible: Set<CGWindowID>) async -> RegionIndex { RegionIndex() }
    func elements(at point: CGPoint, in window: DetectedRegion) async -> [DetectedRegion] { found }
}

@MainActor
private final class NoText: SnipTextServing {
    func lines(in image: CGImage) async throws -> [RecognizedLine] { [] }
    func document(for crop: SnipTextCrop, purpose: ImagePurpose) -> ImageTranslation { fatalError("The overlay never opens text itself") }
}

@MainActor
@Suite struct OverlayLaneTests {
    // WHY: A Retina display beside a plain one, so every pixel rule is checked at both scales and across the seam.
    static let retina = OverlayDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 400, height: 300), scale: 2)
    static let plain = OverlayDisplay(id: 2, frame: CGRect(x: 400, y: 0, width: 300, height: 300), scale: 1)
    static let window = DetectedRegion(kind: .window, frame: CGRect(x: 40.2, y: 50.3, width: 200, height: 120), windowID: 9)
    static let regions = RegionIndex(windows: [window], displays: [DetectedRegion(kind: .display, frame: retina.frame)])

    private static func box(_ sides: [CGFloat]) -> CGRect { CGRect(x: sides[0], y: sides[1], width: sides[2], height: sides[3]) }
    private static func image(_ display: OverlayDisplay) throws -> CGImage {
        let width = Int(display.frame.width * display.scale), height = Int(display.frame.height * display.scale)
        let context = try #require(CGContext.bitmap(width: width, height: height, space: CGColorSpace(name: CGColorSpace.sRGB)))
        context.setFillColor(CGColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    private static func frame() throws -> CaptureFrame {
        try #require(CaptureFrame(displays: [retina, plain].map { ScreenSnapshot(displayID: $0.id, frame: $0.frame, image: try image($0)) }))
    }

    fileprivate static func key(_ code: UInt16, _ characters: String = "", _ flags: NSEvent.ModifierFlags = [],
                            type: NSEvent.EventType = .keyDown) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                      characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    private static func state(_ regions: RegionIndex = regions, history: CaptureHistoryRing = CaptureHistoryRing()) -> OverlayState {
        OverlayState(displays: [retina, plain], regions: regions, history: history, pointer: CGPoint(x: 550, y: 100))
    }

    private static func ready(_ rect: CGRect = CGRect(x: 100, y: 100, width: 80, height: 60)) -> OverlayState {
        var state = state()
        for event in [OverlayEvent.mouseDown(rect.origin, clicks: 1), .mouseDragged(CGPoint(x: rect.maxX, y: rect.maxY)),
                      .mouseUp(CGPoint(x: rect.maxX, y: rect.maxY))] { _ = state.handle(event) }
        return state
    }

    @MainActor private final class Fixture {
        let board = NSPasteboard.withUniqueName()
        var editors: [FakeEditor] = [], warps: [CGPoint] = [], drafts: [CaptureHistoryRing.Entry] = [], toasts: [(String, String, Bool)] = [], tookKeyboard = 0
        private(set) var presenter: OverlayPresenter!

        init(detector: any RegionDetecting = SlowDetector(found: []), screens: (@MainActor () -> [CGDirectDisplayID: NSScreen])? = nil) {
            var environment = OverlayEnvironment.headless; environment.screens = screens; environment.show = { _, _ in }
            environment.pointer = { CGPoint(x: 550, y: 100) }; environment.warp = { [weak self] in self?.warps.append($0) }
            let services = SnipServices(
                detector: detector, text: NoText(), renderer: Canvas.renderer,
                makeEditor: { [weak self] source, document, outputs in
                    if self?.usesRealEditor == true { return AnnotateLane.makeEditor(source, document, outputs, renderer: Canvas.renderer) }
                    let editor = FakeEditor(source, document); self?.editors.append(editor); return editor
                },
                exporter: SnipExporter(clipboard: .init(board), pasteboard: board, folder: { FileManager.default.temporaryDirectory }, confirm: { [weak self] in self?.toasts.append(($0, $1, $2)) }),
                pasteboard: board, preferences: { CapturePreferences() }, rememberDraft: { [weak self] in self?.drafts.append($0) })
            presenter = OverlayPresenter(services: services, environment: environment)
        }

        isolated deinit { board.releaseGlobally() }
        var usesRealEditor = false, reader: TextReader?

        func session(_ history: CaptureHistoryRing = CaptureHistoryRing()) throws -> SnipSession {
            let frame = try OverlayLaneTests.frame()
            return SnipSession(frame: frame, regions: OverlayLaneTests.regions, history: history, liveText: reader.map { LiveText(frame: frame, frozen: nil, reader: $0) })
        }

        func run(history: CaptureHistoryRing = CaptureHistoryRing()) async throws -> (Task<SnipResult, Never>, OverlayController) {
            let session = try session(history), task = Task { await presenter.run(session) { [weak self] in self?.tookKeyboard += 1 } }
            await waitUntil { presenter.controller != nil }; return (task, try #require(presenter.controller))
        }
    }

    // WHY: Real mouse events on a real window, so hit testing and the way from window to desktop points are part of the test.
    @MainActor private final class Host {
        let window: NSWindow, view: OverlayView; private var target: NSView?, flags: NSEvent.ModifierFlags = []; var clicks = 1

        init(_ controller: OverlayController, _ snapshot: ScreenSnapshot) {
            view = controller.attach(snapshot)
            window = NSWindow(contentRect: snapshot.frame, styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false; window.contentView = view
        }

        func press(_ point: CGPoint) throws { target = try #require(view.hitTest(place(point))); try send(.leftMouseDown, point) { target?.mouseDown(with: $0) } }
        func move(_ point: CGPoint) throws { try send(.leftMouseDragged, point) { target?.mouseDragged(with: $0) } }
        func release(_ point: CGPoint) throws { try send(.leftMouseUp, point) { target?.mouseUp(with: $0) } }
        func drag(_ from: CGPoint, _ to: CGPoint) throws { try press(from); try move(to); try release(to) }
        func hover(_ point: CGPoint) throws { try send(.mouseMoved, point) { view.mouseMoved(with: $0) } }
        func rightClick(_ point: CGPoint) throws { try send(.rightMouseDown, point) { view.rightMouseDown(with: $0) } }
        func flags(_ now: NSEvent.ModifierFlags) throws { flags = now; view.flagsChanged(with: try OverlayLaneTests.key(0, "", now, type: .flagsChanged)) }
        func tap(_ code: UInt16, _ characters: String = "") throws { view.keyDown(with: try OverlayLaneTests.key(code, characters, flags)) }

        private func place(_ point: CGPoint) -> CGPoint { view.convert(CGPoint(x: point.x - view.display.frame.minX, y: point.y - view.display.frame.minY), to: view.superview) }
        private func send(_ type: NSEvent.EventType, _ point: CGPoint, _ action: (NSEvent) -> Void) throws {
            action(try #require(NSEvent.mouseEvent(with: type, location: place(point), modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)))
        }
    }

    private static func masks(_ document: AnnotationDocument) -> [CGRect] {
        document.nodes.compactMap { if case .redact(.rect(let rect), .solidMask) = $0.shape { rect } else { nil } }
    }

    // WHY: The canvas already shows the cover while the button is down. An output that ignores it sends what the user believes is hidden.
    @Test func aMaskStillBeingDraggedCoversEveryOutput() async throws {
        let fixture = Fixture(), drawn = CGRect(x: 150, y: 150, width: 60, height: 40); fixture.usesRealEditor = true
        let outputs: [(SnipOutput, (OverlayController) throws -> Void)] = [
            (.copy, { _ = $0.key(try Self.key(8, "c", .command), modifiers: .command) }),
            (.save, { _ = $0.key(try Self.key(1, "s", .command), modifiers: .command) }),
            (.quickSave, { _ = $0.key(try Self.key(1, "s", [.command, .shift]), modifiers: [.command, .shift]) }),
            (.pin, { $0.receive(.pin) }), (.text(.selectText), { $0.receive(.selectText) }), (.text(.translate), { $0.receive(.image) }),
        ]
        for (index, (output, trigger)) in outputs.enumerated() {
            let (task, controller) = try await fixture.run(), snapshot = try Self.frame().displays[0], host = Host(controller, snapshot)
            try host.drag(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 250))
            let editor = try #require(controller.editor as? AnnotateEditor)
            editor.perform(.tool(.redact))
            while editor.model.variant != .solid { editor.perform(.variant) }
            // WHY: Half of the runs drag a finished mask to a new place, which must not go out at the old one.
            let isMove = !index.isMultiple(of: 2), origin = isMove ? drawn.offsetBy(dx: 20, dy: 10) : drawn
            if isMove { try host.drag(origin.origin, CGPoint(x: origin.maxX, y: origin.maxY)) }
            try host.press(isMove ? CGPoint(x: origin.midX, y: origin.midY) : drawn.origin)
            try host.move(isMove ? CGPoint(x: drawn.midX, y: drawn.midY) : CGPoint(x: drawn.maxX, y: drawn.maxY))
            #expect(editor.model.isDragging && Self.masks(editor.model.shown) == [drawn])
            try trigger(controller)
            controller.send(.lostFocus)
            guard case .image(output, let entry) = await task.value else { Issue.record("\(output) did not finish the capture"); continue }
            #expect(Self.masks(entry.document) == [drawn], "\(output) must keep the mask on screen")
            let crop = try #require(ScreenCrop(entry.document.viewport, on: entry.frame.displays)), image = try #require(await crop.image())
            let sent = try #require(await Canvas.renderer.flatten(entry.document, over: image, frame: crop.frame))
            #expect(PixelSample(sent, x: 120, y: 120)?.sRGB.hexText == Theme.Ink.colors[6].hexText && PixelSample(sent, x: 10, y: 10)?.sRGB.hexText == "#FF8000")
        }
    }

    @Test(arguments: [false, true]) func settingsOpenAwayFromTheAreaAndTheCloseButtonKeepsTheInk(isAbove: Bool) async throws {
        let fixture = Fixture()
        fixture.usesRealEditor = true
        let (task, controller) = try await fixture.run(), host = Host(controller, try Self.frame().displays[0]), top: CGFloat = isAbove ? 150 : 60
        try host.drag(CGPoint(x: 100, y: top), CGPoint(x: 390, y: top + 140))
        let editor = try #require(controller.editor as? AnnotateEditor), bar = try #require(editor.toolbar as? AnnotateToolbarHost)
        let area = controller.state.selection, frame = bar.frame
        func rows() -> [CGRect] { bar.rows.map { bar.convert($0, to: host.view) } }
        func hit(_ point: CGPoint) -> NSView? { host.view.hitTest(host.view.convert(point, to: host.view.superview)) }
        #expect(bar.superview === host.view && !bar.isHidden && rows().count == 1 && editor.model.canClose && (frame.maxY <= area.minY) == isAbove)
        editor.perform(.tool(.rectangle))
        try #require(rows().count == 2)
        let settings = rows()[1], middle = CGPoint(x: settings.midX, y: settings.midY)
        #expect(isAbove ? settings.maxY < frame.minY + 6 : settings.minY > frame.maxY - 6)
        #expect(!frame.contains(middle) && !settings.intersects(area) && host.view.bounds.contains(settings))
        #expect(hit(middle)?.isDescendant(of: bar) == true, "The settings take clicks although they lie outside the toolbar's frame")
        for view in [bar] + bar.subviews { #expect(!view.clipsToBounds && view.layer?.masksToBounds != true) }
        editor.perform(.tool(.rectangle))
        #expect(rows().count == 1 && bar.frame == frame && hit(middle) === host.view, "The empty room belongs to the screen again")
        editor.perform(.tool(.text))
        try host.drag(CGPoint(x: 200, y: top + 60), CGPoint(x: 200, y: top + 60))
        editor.textView?.insertText("note", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(editor.isEditingText)
        editor.perform(.close)
        guard case .cancelled(let kept?) = await task.value else { Issue.record("The close button must leave at once"); return }
        #expect(kept.document.nodes.count == 1 && fixture.presenter.controller == nil)

        // WHY: On a 240x12 top-edge crop, midpoint side grips suppress (<20pt), active ring lights only on grip hover, and sizeLabel clears grips and both bar rows.
        if !isAbove {
            let topScreen = ScreenSnapshot(displayID: 1, frame: CGRect(x: 0, y: 0, width: 1024, height: 400),
                                           image: try StubImages.sample(size: CGSize(width: 2048, height: 800)))
            let topFrame = try #require(CaptureFrame(displays: [topScreen]))
            let topSession = SnipSession(frame: topFrame, regions: RegionIndex(), history: CaptureHistoryRing())
            let topTask = Task { await fixture.presenter.run(topSession) {} }
            await waitUntil { fixture.presenter.controller != nil }
            let topController = try #require(fixture.presenter.controller), topHost = Host(topController, topScreen)
            let crop = CGRect(x: 120, y: 8, width: 240, height: 12)
            try topHost.drag(crop.origin, CGPoint(x: crop.maxX, y: crop.maxY))
            let topEditor = try #require(topController.editor as? AnnotateEditor), topBar = try #require(topEditor.toolbar as? AnnotateToolbarHost)
            let expectedGrips = OverlayHandle.allCases.filter { $0.x != 0 && $0.y != 0 }.map { CGRect(origin: $0.point(on: crop), size: .zero).insetBy(dx: -6, dy: -6) }
            #expect(OverlayGeometry.handle(at: CGPoint(x: 120, y: 14), of: crop) != .left && OverlayGeometry.handle(at: CGPoint(x: 120, y: 8), of: crop) == .topLeft)
            for armed in [false, true] {
                if armed { topEditor.perform(.tool(.redact)) }
                topController.render()
                let badge = topHost.view.sizeLabel.frame, barRows = topBar.rows.map { topBar.convert($0, to: topHost.view) }
                #expect(!topHost.view.sizeLabel.isHidden && !badge.isEmpty && !(expectedGrips + barRows + [crop]).contains(where: badge.intersects))
            }
            try topHost.hover(CGPoint(x: 500, y: 200))
            let idleUpdates = topHost.view.updates.frame
            try topHost.hover(crop.origin)
            #expect(topHost.view.updates.frame == idleUpdates && topHost.view.cursor == .resize(.topLeft))
            topController.send(.lostFocus)
            _ = await topTask.value
        }
    }

    // WHY: Only the exact chord is a shortcut. Option-F6 is nobody's, and Option+C picks colours in both hover and ready.
    @Test(arguments: [true, false]) func onlyOptionDecidesBetweenPinningAColorAndPinningThePicture(isReady: Bool) async throws {
        for usesOption in [true, false] {
            let fixture = Fixture(), (task, controller) = try await fixture.run()
            let host = Host(controller, try Self.frame().displays[0])
            if isReady { try host.drag(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 250)) }
            try host.hover(CGPoint(x: 60, y: 60))
            #expect(!controller.state.loupe)
            if usesOption {
                try host.flags([.option, .function])
                #expect(controller.state.loupe, "Option reveals the loupe in both hover and ready")
                try host.tap(KeyChord.f6.keyCode)
                #expect(fixture.presenter.controller === controller && !controller.state.finished)
                try host.tap(KeyChord.f3.keyCode)
            } else {
                controller.receive(.pin)
            }
            controller.send(.lostFocus)
            switch await task.value {
            case .pinColor(let sample, let point): #expect(usesOption && sample.sRGB.hexText == "#FF8000" && point == CGPoint(x: 60, y: 60))
            case .image(.pin, let entry): #expect(!usesOption && entry.document.viewport.width == 200)
            default: Issue.record("The pin key pinned nothing")
            }
        }
        let colorFixture = Fixture(), (colorTask, colorController) = try await colorFixture.run(), colorHost = Host(colorController, try Self.frame().displays[0])
        if isReady {
            try colorHost.drag(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 250)); try colorHost.hover(CGPoint(x: 150, y: 150)); try colorHost.flags(.option)
            #expect(colorController.state.loupe && !colorHost.view.loupe.isHidden)
            try colorHost.flags([.option, .shift]); try colorHost.flags(.option); try colorHost.tap(8, "ç")
        } else {
            try colorHost.hover(CGPoint(x: 60, y: 60)); try colorHost.flags(.shift); try colorHost.flags([]); try colorHost.tap(8, "c")
        }
        guard case .color("#FF8000") = await colorTask.value else { Issue.record("Color copy failed for isReady=\(isReady)"); return }
    }

    @Test func anAreaAcrossDisplaysIsDrawnOnFromEitherSide() async throws {
        let fixture = Fixture()
        fixture.usesRealEditor = true
        let (task, controller) = try await fixture.run(), hosts = try Self.frame().displays.map { Host(controller, $0) }
        let (left, right) = (hosts[0], hosts[1])
        try left.drag(CGPoint(x: 250, y: 50), CGPoint(x: 600, y: 250))
        let area = controller.state.selection, editor = try #require(controller.editor as? AnnotateEditor)
        #expect(area == CGRect(x: 250, y: 50, width: 350, height: 200) && editor.views.map(\.superview) == [left.view.ink, right.view.ink])
        editor.perform(.tool(.redact))
        while editor.model.variant != .solid { editor.perform(.variant) }
        try left.drag(CGPoint(x: 270, y: 70), CGPoint(x: 310, y: 100))
        try right.drag(CGPoint(x: 500, y: 70), CGPoint(x: 540, y: 100))
        // WHY: One drag through the seam. Its events keep going to the window where it began.
        try right.press(CGPoint(x: 450, y: 150))
        try right.move(CGPoint(x: 350, y: 200))
        let shown = try hosts.map { host -> CGImage in
            let bitmap = try #require(host.view.bitmapImageRepForCachingDisplay(in: host.view.bounds))
            host.view.layoutSubtreeIfNeeded()
            host.view.cacheDisplay(in: host.view.bounds, to: bitmap)
            return try #require(bitmap.cgImage)
        }
        for (image, host, point) in [(shown[0], left, CGPoint(x: 375, y: 175)), (shown[1], right, CGPoint(x: 425, y: 175))] {
            let scale = CGFloat(image.width) / host.view.bounds.width, x = point.x - host.view.display.frame.minX
            let pixel = try #require(PixelSample(image, x: Int(x * scale), y: Int(point.y * scale))).sRGB
            #expect(pixel.red < 0.2 && pixel.blue < 0.25, "Each display shows its share of the ink while it is being drawn")
        }
        try right.release(CGPoint(x: 350, y: 200))
        #expect(controller.state.selection == area, "Drawing never moves the area")
        #expect(Self.masks(editor.history.current) == [CGRect(x: 270, y: 70, width: 40, height: 30), CGRect(x: 500, y: 70, width: 40, height: 30),
                                                       CGRect(x: 350, y: 150, width: 100, height: 50)])
        editor.model.undo()
        #expect(editor.history.current.nodes.count == 2)
        // WHY: Words are typed on the display where they begin, and there is only one caret.
        editor.perform(.tool(.text))
        try right.drag(CGPoint(x: 460, y: 200), CGPoint(x: 460, y: 200))
        #expect(editor.textView?.superview === editor.views[1])
        editor.textView?.insertText("Seam", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.commitText()
        #expect(editor.history.current.nodes.count == 3)
        controller.send(.command(.output(.copy)))
        guard case .image(.copy, let entry) = await task.value else { Issue.record("The area was not copied"); return }
        let crop = try #require(ScreenCrop(entry.document.viewport, on: entry.frame.displays)), image = try #require(await crop.image())
        let sent = try #require(await Canvas.renderer.flatten(entry.document, over: image, frame: crop.frame))
        for x in [40, 270] {
            #expect(PixelSample(sent, x: x * 2, y: 35 * 2)?.sRGB.hexText == Theme.Ink.colors[6].hexText)
        }
    }

    @Test func shapesInTheSelectionAnswerWithoutAToolAndTheRestStillMovesIt() async throws {
        let fixture = try Fixture()
        fixture.usesRealEditor = true
        let (task, controller) = try await fixture.run()
        let host = Host(controller, try Self.frame().displays[0]), view = host.view
        func press(_ point: CGPoint, to end: CGPoint? = nil) throws { try host.drag(point, end ?? point) }
        try press(CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 250))
        let editor = try #require(controller.editor as? AnnotateEditor), area = controller.state.selection
        var document = editor.history.current
        document.nodes = [AnnotationNode(shape: .rectangle(CGRect(x: 150, y: 150, width: 60, height: 40), cornerRadius: 0),
                                         style: .init(color: Theme.Ink.standard, lineWidth: 4))]
        editor.apply(document)
        try press(CGPoint(x: 180, y: 150), to: CGPoint(x: 190, y: 160))
        #expect(editor.model.selected?.annotateBox.minX == 160 && controller.state.selection == area && !editor.hasTool)
        try press(CGPoint(x: 260, y: 230), to: CGPoint(x: 265, y: 230))
        #expect(editor.model.selection == nil && controller.state.selection == area.offsetBy(dx: 5, dy: 0))
        try press(CGPoint(x: 180, y: 160))
        view.keyDown(with: try Self.key(51))
        #expect(editor.history.current.nodes.isEmpty && editor.history.canUndo)
        controller.send(.lostFocus)
        _ = await task.value
    }

    @Test func pointerInputFollowsTheStatechart() {
        var state = Self.state(); #expect(state.phase == .hover && state.highlight == nil)
        _ = state.handle(.mouseDown(CGPoint(x: 550, y: 100), clicks: 1)); #expect(state.phase == .dragging)
        _ = state.handle(.mouseUp(CGPoint(x: 551, y: 100))); #expect(state.phase == .hover, "A click on bare desktop selects nothing")
        for event in [OverlayEvent.mouseDown(CGPoint(x: 60, y: 60), clicks: 1), .mouseDragged(CGPoint(x: 160, y: 62)), .mouseUp(CGPoint(x: 160, y: 62))] { _ = state.handle(event) }
        #expect(state.phase == .hover, "A long flat drag is a failed area, not a click on the window under it")
        _ = state.handle(.pointer(CGPoint(x: 60, y: 60))); #expect(state.highlight == CGRect(x: 40, y: 50.5, width: 200, height: 120))
        let childA = DetectedRegion(kind: .element, frame: CGRect(x: 50, y: 55, width: 40, height: 20), windowID: 9)
        let childB = DetectedRegion(kind: .element, frame: CGRect(x: 100, y: 55, width: 40, height: 20), windowID: 9)
        _ = state.handle(.elements([childA, childB], window: 9)); #expect(state.highlight == childA.frame)
        _ = state.handle(.scroll(outward: true)); #expect(state.highlight == CGRect(x: 40, y: 50.5, width: 200, height: 120))
        _ = state.handle(.pointer(CGPoint(x: 110, y: 60))); #expect(state.highlight == CGRect(x: 40, y: 50.5, width: 200, height: 120))
        let popover = DetectedRegion(kind: .window, frame: CGRect(x: 90, y: 95, width: 50, height: 30), windowID: 12)
        var stacked = Self.state(RegionIndex(windows: [popover, Self.window], displays: [DetectedRegion(kind: .display, frame: Self.retina.frame)]))
        _ = stacked.handle(.elements([childA, childB], window: 9)); _ = stacked.handle(.pointer(CGPoint(x: 60, y: 60))); _ = stacked.handle(.scroll(outward: true))
        _ = stacked.handle(.pointer(CGPoint(x: 110, y: 60))); #expect(stacked.highlight?.width == 200)
        _ = stacked.handle(.pointer(CGPoint(x: 105, y: 105))); #expect(stacked.highlight == popover.frame && stacked.handle(.command(.confirm)) == [.finish(.image(.copy, popover.frame))])
        _ = state.handle(.pointer(CGPoint(x: 300, y: 20))); _ = state.handle(.pointer(CGPoint(x: 60, y: 60))); #expect(state.highlight == childA.frame)
        _ = state.handle(.scroll(outward: true)); _ = state.handle(.scroll(outward: true)); #expect(state.highlight == Self.retina.frame)
        _ = state.handle(.scroll(outward: false)); #expect(state.highlight?.width == 200)
        _ = state.handle(.mouseDown(CGPoint(x: 60, y: 60), clicks: 1)); #expect(state.highlight?.width == 200 && state.marquee == nil)
        _ = state.handle(.mouseUp(CGPoint(x: 67, y: 61))); #expect(state.phase == .ready && state.selection == CGRect(x: 40, y: 50.5, width: 200, height: 120))
        _ = state.handle(.rightClick); #expect(state.phase == .hover && state.handle(.rightClick) == [.finish(.cancel)] && state.handle(.mouseDown(.zero, clicks: 1)).isEmpty)
    }

    @Test func selectionReadyMovesResizesAndCommits() {
        var state = Self.ready()
        _ = state.handle(.mouseDown(CGPoint(x: 300, y: 20), clicks: 1)); _ = state.handle(.mouseUp(CGPoint(x: 301, y: 20))); #expect(state.phase == .hover)
        for event in [OverlayEvent.mouseDown(CGPoint(x: 100, y: 100), clicks: 1), .mouseDragged(CGPoint(x: 180, y: 160)), .mouseUp(CGPoint(x: 180, y: 160))] { _ = state.handle(event) }
        _ = state.handle(.mouseDown(CGPoint(x: 60, y: 60), clicks: 1)); _ = state.handle(.mouseUp(CGPoint(x: 61, y: 60)))
        #expect(state.phase == .ready && state.selection == CGRect(x: 40, y: 50.5, width: 200, height: 120))
        #expect(state.handle(.command(.escape)).isEmpty && state.phase == .hover)
        var cancelling = state; #expect(cancelling.handle(.command(.escape)) == [.finish(.cancel)])
        state = Self.ready()
        for event in [OverlayEvent.mouseDown(CGPoint(x: 181, y: 161), clicks: 1), .mouseDragged(CGPoint(x: 450.4, y: 200)), .mouseUp(CGPoint(x: 450.4, y: 200))] { _ = state.handle(event) }
        #expect(state.selection == CGRect(x: 100, y: 100, width: 349, height: 99))
        for event in [OverlayEvent.mouseDown(CGPoint(x: 100, y: 100), clicks: 1), .mouseDragged(CGPoint(x: 500, y: 250)), .mouseUp(CGPoint(x: 500, y: 250))] { _ = state.handle(event) }
        #expect(state.selection == CGRect(x: 449, y: 199, width: 51, height: 51))
        for event in [OverlayEvent.mouseDown(CGPoint(x: 470, y: 220), clicks: 1), .mouseDragged(CGPoint(x: 900, y: 900)), .mouseUp(CGPoint(x: 900, y: 900))] { _ = state.handle(event) }
        #expect(state.selection == CGRect(x: 649, y: 249, width: 51, height: 51))
        _ = state.handle(.space(true)); _ = state.handle(.space(false)); #expect(state.toolbarHidden)
        #expect(state.handle(.middleClick(CGPoint(x: 10, y: 10))).isEmpty && state.handle(.mouseDown(CGPoint(x: 660, y: 260), clicks: 2)) == [.finish(.image(.copy, state.selection))])
        for (event, output) in [(OverlayEvent.command(.confirm), SnipOutput.copy), (.command(.copy), .copy),
                                (.command(.output(.quickSave)), .quickSave), (.middleClick(CGPoint(x: 120, y: 120)), .pin),
                                (.hotkey(.pin), .pin), (.hotkey(.image), .text(.translate)), (.hotkey(.selectText), .text(.selectText))] {
            var readyState = Self.ready(); #expect(readyState.handle(event) == [.finish(.image(output, readyState.selection))])
            if case .middleClick = event { continue }
            var hoverState = Self.state(); _ = hoverState.handle(.pointer(CGPoint(x: 60, y: 60)))
            #expect(hoverState.handle(event) == [.finish(.image(output, CGRect(x: 40, y: 50.5, width: 200, height: 120)))])
        }
    }

    @Test func repeatedShortcutsNeverDiscardWork() async throws {
        var hover = Self.state()
        #expect(hover.handle(.hotkey(.image)).isEmpty && hover.handle(.hotkey(.pin)).isEmpty, "Bare desktop offers nothing to pin or translate")
        _ = hover.handle(.pointer(CGPoint(x: 60, y: 60)))
        #expect(hover.handle(.hotkey(.pin)) == [.finish(.image(.pin, CGRect(x: 40, y: 50.5, width: 200, height: 120)))])
        var again = Self.state()
        #expect(again.handle(.hotkey(.snip)) == [.finish(.resnip)] && !again.finished, "The next picture shows the overlay, so nothing hides")
        var dragging = Self.state()
        _ = dragging.handle(.mouseDown(CGPoint(x: 10, y: 10), clicks: 1))
        _ = dragging.handle(.mouseDragged(CGPoint(x: 90, y: 70)))
        #expect(dragging.handle(.rightClick).isEmpty && dragging.handle(.hotkey(.snip)) == [.finish(.resnip)] && dragging.marquee?.width == 80)
        #expect(dragging.handle(.hotkey(.pin)) == [.finish(.image(.pin, CGRect(x: 10, y: 10, width: 80, height: 60)))])
        #expect(dragging.finished && !dragging.loupe, "A pin replaces the area, so the loupe goes")
        var ready = Self.ready()
        #expect(ready.handle(.hotkey(.snip)) == [.finish(.resnip)] && ready.phase == .ready && !ready.finished)
        _ = ready.handle(.inked(true))
        for event in [OverlayEvent.command(.selectDisplay), .command(.history(.older)), .command(.repeatLast)] {
            #expect(ready.handle(event).isEmpty && ready.phase == .ready && ready.selection.width == 80, "Ink survives \(event)")
        }
        let draft = ready.draftID, outside = CGPoint(x: 300, y: 20)
        #expect(ready.cursor(at: outside) == .crosshair)
        _ = ready.handle(.mouseDown(outside, clicks: 1))
        _ = ready.handle(.mouseUp(CGPoint(x: 302, y: 22)))
        #expect(ready.phase == .ready && ready.selection.width == 80 && ready.inked && ready.draftID == draft, "A stray click costs nothing")
        var stepped = ready
        #expect(stepped.handle(.rightClick).isEmpty && stepped.phase == .hover && !stepped.inked && stepped.draftID != draft)
        _ = ready.handle(.mouseDown(outside, clicks: 1))
        _ = ready.handle(.mouseUp(CGPoint(x: 304, y: 24)))
        #expect(ready.selection == CGRect(x: 300, y: 20, width: 4, height: 4) && !ready.inked && ready.draftID != draft)
        for exit in ["drag", "rightClick", "snip", "pin", "escape", "color"] { try await Self.leaveInk(by: exit) }
    }

    // WHY: Leaving inked work is now one drag away, so it must be in the history first, and a stray click must not cost an undo step.
    private static func leaveInk(by exit: String) async throws {
        let fixture = Fixture(), (task, controller) = try await fixture.run(), host = Host(controller, try Self.frame().displays[0])
        fixture.usesRealEditor = true
        try host.drag(CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 200))
        let editor = try #require(controller.editor as? AnnotateEditor), area = controller.state.selection
        for width in [20, 30] {
            var document = editor.history.current
            document.nodes.append(AnnotationNode(shape: .rectangle(CGRect(x: 120, y: 120, width: width, height: 20), cornerRadius: 0),
                                                 style: .init(color: Theme.Ink.standard, lineWidth: 2)))
            editor.apply(document)
        }
        editor.model.undo()
        editor.perform(.tool(.pen))
        let outside = CGPoint(x: 260, y: 40), end = CGPoint(x: 330, y: 90)
        try host.press(outside)
        #expect(editor.toolbar.isHidden && editor.views.allSatisfy(\.isHidden) && controller.editor == nil)
        try host.release(CGPoint(x: 262, y: 41))
        #expect(controller.editor === editor && !editor.toolbar.isHidden && !editor.views[0].isHidden && controller.state.inked && controller.state.editing.isArmed)
        #expect(editor.history.canUndo && editor.history.canRedo && controller.state.selection == area && fixture.drafts.isEmpty)
        if exit == "rightClick" {
            try host.rightClick(outside)
            #expect(controller.state.phase == .ready && fixture.drafts.isEmpty, "The tool goes first")
            try host.rightClick(outside)
            #expect(controller.state.phase == .hover && controller.editor == nil)
        } else {
            try host.press(outside)
            try host.move(end)
        }
        var kept: CaptureHistoryRing.Entry?
        switch exit {
        case "drag", "rightClick":
            if exit == "drag" {
                try host.release(end)
                #expect(controller.state.selection.width == 70 && controller.editor?.history.current.nodes.isEmpty == true && !controller.state.inked)
            }
            try #require(fixture.drafts.count == 1)
            controller.send(.command(.history(.older)))
            #expect(controller.state.cursor == fixture.drafts[0].id && controller.state.selection == area && controller.editor?.history.current.nodes.count == 1)
            controller.send(.lostFocus)
            guard case .cancelled(nil) = await task.value else { Issue.record("The history already holds the ink"); return }
            kept = fixture.drafts[0]
        case "snip":
            controller.receive(.snip)
            if case .resnip(let entry) = await task.value { kept = entry }
        case "escape":
            controller.escape()
            if case .cancelled(let entry) = await task.value { kept = entry }
        case "color":
            try host.tap(8, "c")
            if case .color = await task.value { kept = fixture.drafts.first }
        default:
            controller.receive(.pin)
            guard case .image(.pin, let pinned) = await task.value else { Issue.record("The dragged area was not pinned"); return }
            kept = fixture.drafts.first
            #expect(pinned.id != kept?.id && pinned.document.nodes.isEmpty && pinned.document.viewport.width == 70)
        }
        #expect(kept?.document.nodes.count == 1 && kept?.document.viewport == area, "\(exit)")
    }

    @Test func keyCodesMapToCommandsWhateverTheInputMethodTypes() {
        let expected: [(UInt16, KeyChord.Modifiers, OverlayCommand?)] = [
            (53, [], .escape), (36, [], .confirm), (76, [], .confirm), (36, .command, .confirm), (76, .command, .confirm),
            (43, [], .history(.older)), (47, [], .history(.newer)),
            (15, [], .repeatLast), (15, .shift, .repeatLast), (8, [], .copyColor), (8, .option, .sampleColor), (48, [], .toggleDetection), (13, .option, .nudgePointer(dx: 0, dy: -1)),
            (0, [], .nudgePointer(dx: -1, dy: 0)), (1, [], .nudgePointer(dx: 0, dy: 1)), (2, [], .nudgePointer(dx: 1, dy: 0)),
            (123, [], .move(dx: -1, dy: 0)), (126, [], .move(dx: 0, dy: -1)), (124, .command, .grow(dx: 1, dy: 0)),
            (125, .shift, .shrink(dx: 0, dy: 1)), (8, .command, .copy), (1, .command, .output(.save)),
            (1, [.command, .shift], .output(.quickSave)), (17, .command, .output(.pin)), (0, .command, .selectDisplay),
            (124, .control, .move(dx: 10, dy: 0)), (126, [.control, .option], .move(dx: 0, dy: -10)),
            (123, [.control, .shift], .shrink(dx: -10, dy: 0)), (125, [.control, .command], .grow(dx: 0, dy: 10)),
            (124, [.shift, .command], nil), (8, .shift, nil), (53, .command, nil), (34, [], .toggleEyedropper), (34, .option, nil), (122, [], nil), (99, [], nil), (49, [], nil),
        ]
        for (keyCode, modifiers, command) in expected {
            #expect(OverlayKeys.command(keyCode: keyCode, modifiers: modifiers) == command, "key \(keyCode) with \(modifiers.rawValue)")
        }
    }

    @Test func keysMoveByOneSourcePixelOnEachDisplay() throws {
        var state = Self.ready(CGRect(x: 100, y: 100, width: 80, height: 60))
        _ = state.handle(.command(.move(dx: 1, dy: 0)))
        _ = state.handle(.command(.grow(dx: 1, dy: 0)))
        _ = state.handle(.command(.grow(dx: 0, dy: -1)))
        _ = state.handle(.command(.shrink(dx: -1, dy: 0)))
        _ = state.handle(.command(.shrink(dx: 0, dy: 1)))
        #expect(state.selection == CGRect(x: 100.5, y: 100, width: 80, height: 60), "Half a point is one pixel on the Retina display")
        _ = state.handle(.pointer(CGPoint(x: 399.5, y: 10)))
        #expect(state.handle(.command(.nudgePointer(dx: 1, dy: 0))) == [.warp(CGPoint(x: 400, y: 10))])
        #expect(state.handle(.command(.nudgePointer(dx: 1, dy: 0))) == [.warp(CGPoint(x: 401, y: 10))], "One point is one pixel on the plain display")
        #expect(state.handle(.command(.nudgePointer(dx: 0, dy: -1))) == [.warp(CGPoint(x: 401, y: 9))])
        _ = state.handle(.command(.selectDisplay))
        #expect(state.selection == Self.plain.frame)
        _ = state.handle(.command(.move(dx: 1, dy: 1)))
        _ = state.handle(.command(.grow(dx: 1, dy: 0)))
        #expect(state.selection == Self.plain.frame, "Nothing leaves the desktop")
        // WHY: Marquee, size label and crop must name the same pixels, or the saved image differs from what was framed.
        var loose = Self.state()
        for event in [OverlayEvent.mouseDown(CGPoint(x: 350.26, y: 20.74), clicks: 1), .mouseDragged(CGPoint(x: 460.6, y: 90.3)),
                      .mouseUp(CGPoint(x: 460.6, y: 90.3))] { _ = loose.handle(event) }
        #expect(loose.selection == CGRect(x: 350.5, y: 20.5, width: 110.5, height: 69.5))
        let snapshots = try Self.frame().displays
        let single = Self.ready(CGRect(x: 10.3, y: 20.8, width: 90.9, height: 40.1)).selection
        #expect(ScreenCrop(single, on: snapshots)?.frame == single && ScreenCrop(single, on: snapshots)?.size == CGSize(width: 181, height: 80))
        #expect(ScreenCrop(loose.selection, on: snapshots)?.frame == loose.selection)
        for _ in 0..<3 { _ = loose.handle(.command(.move(dx: 1, dy: 0))) }
        #expect(loose.selection == CGRect(x: 353.5, y: 20.5, width: 110.5, height: 69.5), "A move steps where its middle lies and keeps the size")
        // WHY: One key press is one source pixel of the edge that moves. The other edge may lie on a display with a different scale.
        for (scales, expected) in [([2, 1], [440, 439, 438]), ([1, 2], [440, 439.5, 439]), ([2, 2], [440, 439.5, 439])] as [([CGFloat], [CGFloat])] {
            let displays = scales.enumerated().map { OverlayDisplay(id: UInt32($0), frame: CGRect(x: CGFloat($0) * 400, y: 0, width: 400, height: 400), scale: $1) }
            var seam = OverlayState(displays: displays)
            for event in [OverlayEvent.mouseDown(CGPoint(x: 360, y: 40), clicks: 1), .mouseUp(CGPoint(x: 440, y: 100))] { _ = seam.handle(event) }
            var edges = [seam.selection.maxX]
            for _ in 0..<2 { _ = seam.handle(.command(.shrink(dx: -1, dy: 0))); edges.append(seam.selection.maxX) }
            #expect(edges == expected && seam.selection.minX == 360, "\(scales)")
            for _ in 0..<2 { _ = seam.handle(.command(.grow(dx: 1, dy: 0))) }
            #expect(seam.selection == CGRect(x: 360, y: 40, width: 80, height: 60), "Growing undoes shrinking")
            _ = seam.handle(.command(.shrink(dx: 10, dy: 0)))
            #expect(seam.selection.minX == 360 + 10 / scales[0] && seam.selection.maxX == 440)
        }
        var crossing = Self.ready(CGRect(x: 350.5, y: 20, width: 48, height: 40))
        _ = crossing.handle(.command(.grow(dx: 10, dy: 0)))
        #expect(crossing.selection.minX == 350.5 && crossing.selection.maxX == 407, "Three pixels to the seam and seven beyond it")
        _ = crossing.handle(.command(.grow(dx: 10, dy: 0)))
        _ = crossing.handle(.command(.shrink(dx: -10, dy: 0)))
        _ = crossing.handle(.command(.shrink(dx: -10, dy: 0)))
        #expect(crossing.selection.maxX == 398.5)

        // WHY: Off-grid half-points on a 1x tile must step by 1 target-display pixel without a 3-pixel seam jump or 0-pixel stall.
        let r2Snaps = try [OverlayDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 400, height: 400), scale: 2),
                           OverlayDisplay(id: 2, frame: CGRect(x: 400, y: 0, width: 400, height: 400), scale: 1)]
            .map { ScreenSnapshot(displayID: $0.id, frame: $0.frame, image: try Self.image($0)) }
        var r2 = OverlayState(displays: r2Snaps.map(OverlayDisplay.init))
        for event in [OverlayEvent.mouseDown(CGPoint(x: 360, y: 40), clicks: 1), .mouseUp(CGPoint(x: 400, y: 100))] { _ = r2.handle(event) }
        var r2Edges = [r2.selection.maxX], r2Widths = [Int(try #require(ScreenCrop(r2.selection, on: r2Snaps)).size.width)]
        for cmd in [OverlayCommand.move(dx: 1, dy: 0), .shrink(dx: -1, dy: 0), .grow(dx: 1, dy: 0)] {
            _ = r2.handle(.command(cmd))
            r2Edges.append(r2.selection.maxX)
            r2Widths.append(Int(try #require(ScreenCrop(r2.selection, on: r2Snaps)).size.width))
        }
        #expect(r2Edges == [400, 400.5, 399.5, 400] && r2.selection.minX == 360.5 && r2Widths == [80, 80, 78, 79])

        let mirrorSnaps = try [OverlayDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 400, height: 400), scale: 1),
                               OverlayDisplay(id: 2, frame: CGRect(x: 400, y: 0, width: 400, height: 400), scale: 2)]
            .map { ScreenSnapshot(displayID: $0.id, frame: $0.frame, image: try Self.image($0)) }
        var mirror = OverlayState(displays: mirrorSnaps.map(OverlayDisplay.init))
        for event in [OverlayEvent.mouseDown(CGPoint(x: 400, y: 40), clicks: 1), .mouseUp(CGPoint(x: 440, y: 100))] { _ = mirror.handle(event) }
        var mirrorEdges = [mirror.selection.minX], mirrorWidths = [Int(try #require(ScreenCrop(mirror.selection, on: mirrorSnaps)).size.width)]
        for cmd in [OverlayCommand.move(dx: -1, dy: 0), .shrink(dx: 1, dy: 0), .grow(dx: -1, dy: 0)] {
            _ = mirror.handle(.command(cmd))
            mirrorEdges.append(mirror.selection.minX)
            mirrorWidths.append(Int(try #require(ScreenCrop(mirror.selection, on: mirrorSnaps)).size.width))
        }
        #expect(mirrorEdges == [400, 399.5, 400.5, 400] && mirror.selection.maxX == 439.5 && mirrorWidths == [80, 80, 78, 79])

        var far = OverlayState(displays: r2Snaps.map(OverlayDisplay.init))
        for event in [OverlayEvent.mouseDown(CGPoint(x: 360, y: 40), clicks: 1), .mouseUp(CGPoint(x: 420, y: 100)),
                      .command(.move(dx: 1, dy: 0))] { _ = far.handle(event) }
        #expect(far.selection.minX == 360.5 && far.selection.maxX == 420.5)
        _ = far.handle(.command(.shrink(dx: -1, dy: 0)))
        #expect(far.selection.maxX == 419.5 && ScreenCrop(far.selection, on: r2Snaps)?.size.width == 118)
        _ = far.handle(.command(.grow(dx: 1, dy: 0)))
        #expect(far.selection.maxX == 420.5 && ScreenCrop(far.selection, on: r2Snaps)?.size.width == 120)
    }

    @Test func theLoupeShowsWhereSnipasteShowsIt() {
        var state = Self.state()
        #expect(!state.loupe, "Bare hover hides the large loupe so element picking is unobstructed")
        _ = state.handle(.option(true))
        #expect(state.loupe)
        _ = state.handle(.option(false))
        _ = state.handle(.mouseDown(CGPoint(x: 100, y: 100), clicks: 1))
        #expect(!state.loupe, "A click press before dragging never flashes the loupe")
        _ = state.handle(.mouseDragged(CGPoint(x: 180, y: 160)))
        #expect(state.loupe && state.aim == CGPoint(x: 180, y: 160))
        _ = state.handle(.mouseUp(CGPoint(x: 180, y: 160)))
        #expect(!state.loupe, "Nothing covers the finished area")
        _ = state.handle(.option(true))
        #expect(state.loupe)
        _ = state.handle(.option(false))
        _ = state.handle(.mouseDown(CGPoint(x: 183, y: 163), clicks: 1))
        _ = state.handle(.mouseDragged(CGPoint(x: 193, y: 173)))
        #expect(state.loupe && state.aim == CGPoint(x: 190, y: 170) && state.selection.maxX == 190, "It shows the corner, not the hand beside it")
        _ = state.handle(.mouseUp(CGPoint(x: 193, y: 173)))
        _ = state.handle(.mouseDown(CGPoint(x: 140, y: 130), clicks: 1))
        _ = state.handle(.mouseDragged(CGPoint(x: 150, y: 130)))
        #expect(!state.loupe, "Moving the area needs no pixel")
        _ = state.handle(.mouseUp(CGPoint(x: 150, y: 130)))
        _ = state.handle(.editing(.init(isArmed: true)))
        #expect(!state.loupe)
        _ = state.handle(.pointer(state.selection.origin))
        #expect(state.loupe, "A handle still resizes while a tool is armed")
        _ = state.handle(.editing(.init(isArmed: true, isDrawing: true)))
        #expect(!state.loupe)
        _ = state.handle(.option(true))
        _ = state.handle(.editing(.init(isArmed: true, isTyping: true)))
        #expect(!state.loupe, "Never over words being typed, not even with Option")
        #expect(state.handle(.pinColor).isEmpty)
    }

    @Test func shiftAloneSwitchesTheFormatAndCCopiesIt() {
        var state = Self.state(), wide = OverlayState(displays: [Self.retina], offersDisplayP3: true)
        #expect(state.format == .rgb)
        for expected in [ColorFormat.hex, .rgb, .hex] {
            _ = state.handle(.shift(true))
            _ = state.handle(.pointer(CGPoint(x: 5, y: 5)))
            _ = state.handle(.shift(false))
            #expect(state.format == expected)
        }
        _ = state.handle(.shift(true))
        _ = state.handle(.command(.move(dx: 1, dy: 0)))
        _ = state.handle(.shift(false))
        #expect(state.format == .hex, "Shift used with another key is not a tap")
        var held = state
        _ = held.handle(.mouseDown(CGPoint(x: 300, y: 100), clicks: 1))
        _ = held.handle(.mouseDragged(CGPoint(x: 340, y: 120)))
        _ = held.handle(.shift(true))
        #expect(held.marquee == CGRect(x: 300, y: 100, width: 40, height: 40) && held.aim == CGPoint(x: 340, y: 140), "At once, and the loupe follows the corner")
        _ = held.handle(.option(true))
        #expect(held.marquee == CGRect(x: 260, y: 60, width: 80, height: 80))
        _ = held.handle(.option(false))
        _ = held.handle(.shift(false))
        #expect(held.marquee == CGRect(x: 300, y: 100, width: 40, height: 20) && held.format == .hex, "Shift that shaped the area is not a tap")
        for _ in 0..<2 { _ = wide.handle(.shift(true)); _ = wide.handle(.shift(false)) }
        #expect(wide.format == .displayP3)
        _ = state.handle(.mouseDown(CGPoint(x: 5, y: 5), clicks: 1))
        var small = state
        #expect(small.handle(.hotkey(.pin)).isEmpty, "The pin key never means a colour")
        #expect(state.handle(.command(.copyColor)) == [.finish(.color)])
        var ready = Self.ready()
        #expect(ready.handle(.command(.copyColor)).isEmpty)
        _ = ready.handle(.shift(true))
        _ = ready.handle(.shift(false))
        #expect(ready.format == .rgb, "Without the loupe nobody sees the format change")
        _ = ready.handle(.option(true))
        #expect(ready.handle(.command(.sampleColor)) == [.finish(.color)])
    }

    @Test func spaceMovesTheAreaWhileAnEdgeIsDragged() {
        var state = Self.ready()
        _ = state.handle(.mouseDown(CGPoint(x: 180, y: 160), clicks: 1))
        _ = state.handle(.mouseDragged(CGPoint(x: 200, y: 180)))
        _ = state.handle(.space(true))
        _ = state.handle(.mouseDragged(CGPoint(x: 230, y: 190)))
        #expect(state.selection == CGRect(x: 130, y: 110, width: 100, height: 80), "Space keeps the size")
        _ = state.handle(.mouseDragged(CGPoint(x: 90, y: 190)))
        #expect(state.selection.minX == 0)
        _ = state.handle(.space(false))
        #expect(!state.toolbarHidden)
        _ = state.handle(.mouseDragged(CGPoint(x: 100, y: 200)))
        #expect(state.selection == CGRect(x: 0, y: 110, width: 110, height: 90), "The opposite corner stays where Space left it")
        #expect(state.handle(.command(.nudgePointer(dx: 1, dy: 0))) == [.warp(CGPoint(x: 100.5, y: 200))])
        #expect(state.selection.maxX == 110.5, "W A S D drags the edge while the button is down")
        _ = state.handle(.mouseUp(CGPoint(x: 100.5, y: 200)))
        // WHY: Both keys change where the edge ends up, so each is checked with the hand still, moving and at the edge of the desktop.
        var shaped = Self.ready()
        _ = shaped.handle(.mouseDown(CGPoint(x: 180, y: 160), clicks: 1))
        _ = shaped.handle(.mouseDragged(CGPoint(x: 220, y: 165)))
        _ = shaped.handle(.shift(true))
        #expect(shaped.selection == CGRect(x: 100, y: 100, width: 120, height: 90) && shaped.aim == CGPoint(x: 220, y: 190), "Shift keeps four to three")
        _ = shaped.handle(.space(true))
        _ = shaped.handle(.mouseDragged(CGPoint(x: 230, y: 175)))
        _ = shaped.handle(.space(false))
        #expect(shaped.selection == CGRect(x: 110, y: 110, width: 120, height: 90), "Space wins, and letting it go changes nothing")
        _ = shaped.handle(.shift(false))
        #expect(shaped.selection == CGRect(x: 110, y: 110, width: 120, height: 65) && shaped.format == .rgb)
        _ = shaped.handle(.option(true))
        #expect(shaped.selection == CGRect(x: 70, y: 105, width: 160, height: 70), "Option mirrors the edge around the middle it started with")
        _ = shaped.handle(.mouseUp(CGPoint(x: 230, y: 175)))
        let origin = CGRect(x: 100, y: 100, width: 80, height: 60), desktop = CGRect(x: 0, y: 0, width: 700, height: 300)
        func resized(_ handle: OverlayHandle, _ x: CGFloat, _ y: CGFloat, locked: Bool = true, centered: Bool = false) -> CGRect {
            OverlayGeometry.resized(origin, handle, to: CGPoint(x: x, y: y), aspectLocked: locked, centered: centered, within: desktop)
        }
        #expect(resized(.bottomRight, 700, 200) == CGRect(x: 100, y: 100, width: 800.0 / 3, height: 200), "The ratio holds where the desktop ends")
        #expect(resized(.topLeft, 220, 170) == CGRect(x: 180, y: 160, width: 40, height: 30), "Past the far corner it flips")
        #expect(resized(.right, 200, 0) == CGRect(x: 100, y: 100, width: 100, height: 60) && resized(.right, 200, 0, centered: true).minX == 80)
        #expect(resized(.left, 600, 0, locked: false, centered: true) == CGRect(x: 0, y: 100, width: 280, height: 60))
        // WHY: The edge of the desktop held the area back. Space takes it away from there, and it must not grow into the new room.
        for key in [OverlayEvent.shift(true), .option(true)] {
            var stopped = Self.ready(), drawn = Self.state()
            _ = stopped.handle(.mouseDown(CGPoint(x: 180, y: 160), clicks: 1))
            _ = drawn.handle(.mouseDown(CGPoint(x: 100, y: 100), clicks: 1))
            for var state in [stopped, drawn] {
                _ = state.handle(key)
                _ = state.handle(.mouseDragged(CGPoint(x: 600, y: 170)))
                let size = state.marquee?.size
                _ = state.handle(.space(true))
                _ = state.handle(.mouseDragged(CGPoint(x: 630, y: 130)))
                _ = state.handle(.space(false))
                #expect(state.marquee?.size == size, "\(key)")
            }
        }
        var moving = Self.ready()
        _ = moving.handle(.mouseDown(CGPoint(x: 140, y: 130), clicks: 1))
        _ = moving.handle(.mouseDragged(CGPoint(x: 160, y: 135)))
        _ = moving.handle(.shift(true))
        #expect(moving.selection.origin == CGPoint(x: 120, y: 100))
        _ = moving.handle(.mouseDragged(CGPoint(x: 145, y: 170)))
        #expect(moving.selection.origin == CGPoint(x: 100, y: 140), "The longer way decides the axis")
        // WHY: Option widens a trembling click to twice its size. It must still take the window under it.
        var click = Self.state()
        _ = click.handle(.option(true))
        _ = click.handle(.mouseDown(CGPoint(x: 60, y: 60), clicks: 1))
        _ = click.handle(.mouseUp(CGPoint(x: 63, y: 63)))
        #expect(click.selection.width == 200)
        // WHY: Every point of the border resizes, and the strip never fills a small area.
        #expect(OverlayGeometry.border(at: CGPoint(x: 103, y: 130), of: CGRect(x: 100, y: 100, width: 80, height: 60)) == .left)
        #expect(OverlayGeometry.border(at: CGPoint(x: 104, y: 104), of: CGRect(x: 100, y: 100, width: 8, height: 8)) == nil)
    }

    private static let line = RecognizedLine(text: "Hello brave world", box: CGRect(x: 40, y: 40, width: 170, height: 20), segments: [0, 6, 12].map {
        .init(range: $0..<($0 + 5), box: CGRect(x: 40 + $0 * 10, y: 40, width: 50, height: 20))
    })

    // WHY: The area starts at 100, 100 on a display with two pixels a point, so the line lies at 120...205, 120...130.
    private static func reading(_ text: RecognizedLine = line) -> OverlayState {
        var state = ready(CGRect(x: 100, y: 100, width: 200, height: 100))
        _ = state.handle(.words(LiveText.map([text], size: CGSize(width: 400, height: 200)), in: state.selection))
        return state
    }

    private static func words(_ state: OverlayState) -> String? { state.picked.flatMap { state.words?.text(of: $0) } }

    @Test func wordsAnswerInsideTheAreaWithoutBreakingItsGestures() {
        var state = Self.reading()
        let onText = CGPoint(x: 125, y: 125), empty = CGPoint(x: 200, y: 170), end = CGPoint(x: 260, y: 125)
        #expect(state.cursor(at: onText) == .openHand && state.cursor(at: empty) == .openHand && state.cursor(at: CGPoint(x: 350, y: 20)) == .crosshair)
        #expect(state.cursor(at: CGPoint(x: 100, y: 130)) == .resize(.left))
        _ = state.handle(.mouseDown(onText, clicks: 1)); _ = state.handle(.mouseDragged(CGPoint(x: 135, y: 125)))
        #expect(state.selection.minX == 110 && state.cursor(at: onText) == .closedHand && state.words == nil)
        state = Self.reading(); #expect(state.handle(.mouseDown(onText, clicks: 2)) == [.finish(.image(.copy, state.selection))])
        state = Self.reading(); _ = state.handle(.commandKey(true)); #expect(state.cursor(at: onText) == .iBeam)
        _ = state.handle(.commandKey(false)); _ = state.handle(.command(.toggleSelectText)); #expect(state.selectingText && state.cursor(at: onText) == .iBeam)
        #expect(state.handle(.mouseDown(onText, clicks: 1)).isEmpty)
        _ = state.handle(.mouseDragged(CGPoint(x: 127, y: 125))); #expect(state.picked == nil)
        _ = state.handle(.mouseUp(CGPoint(x: 127, y: 125))); _ = state.handle(.mouseDown(CGPoint(x: 120.5, y: 125), clicks: 1))
        _ = state.handle(.mouseDragged(end)); #expect(state.cursor(at: end) == .iBeam); _ = state.handle(.mouseUp(end))
        #expect(Self.words(state) == "Hello brave world" && state.selection.minX == 100 && state.pickedRects.count == 1)
        var other = state
        #expect(other.handle(.command(.copy)) == [.copyPickedText] && other.handle(.command(.copyText)) == [.copyPickedText] && !other.finished && other.picked == state.picked)
        other = state; #expect(other.handle(.command(.output(.copy))) == [.finish(.image(.copy, state.selection))])
        other = state; #expect(other.handle(.mouseDown(onText, clicks: 1)).isEmpty); _ = other.handle(.mouseUp(onText)); #expect(Self.words(other) == "Hello")
        #expect(other.handle(.mouseDown(onText, clicks: 2)).isEmpty && Self.words(other) == "Hello"); _ = other.handle(.mouseUp(onText))
        _ = other.handle(.command(.selectDisplay)); #expect(Self.words(other) == "Hello brave world" && other.selection == state.selection)
        #expect(other.handle(.mouseDown(empty, clicks: 1)).isEmpty && other.picked == nil); _ = other.handle(.mouseUp(empty))
        _ = other.handle(.command(.toggleSelectText)); #expect(!other.selectingText && other.picked == nil && other.cursor(at: onText) == .openHand)
        #expect(other.handle(.mouseDown(onText, clicks: 2)) == [.finish(.image(.copy, other.selection))])
        for event in [OverlayEvent.command(.escape), .rightClick, .editing(.init(isArmed: true)), .words(state.words, in: state.wordsFrame), .command(.grow(dx: 1, dy: 0))] {
            other = state; #expect(other.handle(event).isEmpty && other.picked == nil && other.phase == .ready, "\(event) puts the words down first")
        }
        other = Self.reading(); #expect(other.handle(.command(.escape)).isEmpty && other.phase == .hover && other.handle(.command(.escape)) == [.finish(.cancel)])
    }

    @Test func historyStepsThroughEarlierCapturesAndBack() throws {
        var empty = Self.state()
        _ = empty.handle(.command(.history(.older)))
        #expect(empty.notice == .noEarlierCaptures && empty.phase == .hover)
        _ = empty.handle(.command(.repeatLast))
        #expect(empty.notice == .noEarlierCaptures)
        _ = empty.handle(.rightClick)
        var ring = CaptureHistoryRing()
        let first = CaptureHistoryRing.Entry(frame: try Self.frame(), document: .init(viewport: CGRect(x: 10, y: 10, width: 50, height: 40)))
        let second = CaptureHistoryRing.Entry(frame: try Self.frame(), document: .init(viewport: CGRect(x: 420, y: 30, width: 90, height: 70)))
        ring.record(first)
        ring.record(second)
        var state = Self.state(history: ring)
        _ = state.handle(.command(.repeatLast))
        #expect(state.selection == second.document.viewport && state.cursor == nil, "R reuses the last area on the live capture")
        let steps: [(CaptureHistoryRing.Step, UUID?, OverlayState.Phase)] = [
            (.older, second.id, .ready), (.older, first.id, .ready), (.older, first.id, .ready), (.newer, second.id, .ready), (.newer, nil, .hover),
            (.newer, nil, .hover),
        ]
        for (step, cursor, phase) in steps {
            _ = state.handle(.command(.history(step)))
            #expect(state.cursor == cursor && state.phase == phase)
        }
        _ = state.handle(.command(.history(.older)))
        #expect(state.selection == second.document.viewport)
        var replay = state
        _ = replay.handle(.command(.repeatLast))
        #expect(replay.cursor == nil && replay.phase == .ready && replay.selection == second.document.viewport, "R never keeps the old pixels")
        _ = state.handle(.rightClick)
        #expect(state.cursor == nil && state.phase == .hover, "Stepping back returns to the live capture")
    }

    // WHY: A reused overlay can retain the previous appearance in its layers even when the theme tokens resolve correctly.
    @Test func theOverlayChangesAppearanceWithoutTintingTheSample() throws {
        let view = OverlayView(display: Self.retina), image = try Self.image(Self.retina)
        let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        view.load(Self.retina, image: image)
        view.render(Self.ready(), image: image, sizeLabel: "1132 × 442 px", notice: nil)
        let shade = try #require(view.stillLayers.compactMap { $0 as? CAShapeLayer }.first { $0.fillRule == .evenOdd })
        let label = view.sizeLabel, badge = try #require(label.layer), loupe = view.loupe
        loupe.isHidden = false
        loupe.show(.init(image: image, x: 0, y: 0))
        for dark in [false, true] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            view.layoutSubtreeIfNeeded()
            let hc = Theme.isHighContrast(view.effectiveAppearance)
            let alpha: CGFloat = dark ? (hc ? 0.28 : 0.16) : (hc ? 0.24 : 0.145)
            #expect(abs(try #require(shade.fillColor).alpha - alpha) < 0.001)
            let radius = label.bounds.height / 2
            #expect(badge.shadowPath == CGPath(roundedRect: label.bounds, cornerWidth: radius, cornerHeight: radius, transform: nil))
            #expect(abs(badge.shadowOpacity - (dark ? 0.34 : 0.12)) < 0.001 && badge.shadowRadius == (dark ? 8 : 6))
            let rep = try #require(loupe.bitmapImageRepForCachingDisplay(in: loupe.bounds))
            loupe.cacheDisplay(in: loupe.bounds, to: rep)
            let pixels = try #require(rep.cgImage.flatMap(PixelBitmap.init)), scale = pixels.width / 152
            let footer = pixels.color(x: 140 * scale, y: 180 * scale)
            #expect(pixels.bytes[((180 * scale) * pixels.width + 140 * scale) * 4 + 3] == 255)
            #expect(dark ? footer.luminance < 0.02 : footer.luminance > 0.90)
            let ink = pixels.samples(inside: CGRect(x: 42 * scale, y: 158 * scale, width: 90 * scale, height: 14 * scale))
            #expect(ink.contains { $0.contrast(with: footer) >= 7 })
            let edge = pixels.color(x: 20 * scale, y: 20 * scale)
            #expect(abs(Int(edge.red) - (dark ? (hc ? 11 : 20) : (hc ? 226 : 234))) <= 1)
            #expect(pixels.color(x: 76 * scale, y: 76 * scale).red == 255 && loupe.redraws == 1)
        }
        let singleHeight = label.bounds.height
        #expect(singleHeight == 24 && Theme.Overlay.handleSize == 8.0 && Theme.Overlay.handleActiveSize == 9.5)
        let styled = OverlayLabel.attributedString(for: "1132 × 442 px")
        #expect((styled.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize == 11.5)
        #expect((styled.attribute(.font, at: 5, effectiveRange: nil) as? NSFont)?.pointSize == 11.0)
        label.text = "First line\nSecond line"
        label.setFrameSize(OverlayLabel.size(try #require(label.text)))
        label.layoutSubtreeIfNeeded()
        #expect(label.bounds.height > singleHeight)
        #expect(badge.shadowPath == CGPath(roundedRect: label.bounds, cornerWidth: 10, cornerHeight: 10, transform: nil))
    }

    @Test func labelsStayOnTheDisplay() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 300), size = CGSize(width: 90, height: 24)
        let frames = [CGRect(x: 50, y: 50, width: 100, height: 100), CGRect(x: 350, y: 180, width: 50, height: 120), CGRect(x: -20, y: 0, width: 440, height: 300)]
            .map { anchor in var side = OverlaySide(); return side.frame(size, beside: anchor, in: bounds, scale: 2) }
        #expect(frames == [CGRect(x: 50, y: 158, width: 90, height: 24), CGRect(x: 310, y: 148, width: 90, height: 24), CGRect(x: 0, y: 268, width: 90, height: 24)])
        // WHY: Notes hang below the area, above it at the lower edge or where a shorter display ends, and inside only when it fills the display.
        let areas = [CGRect(x: 300, y: 50, width: 60, height: 99), CGRect(x: 0, y: 200, width: 400, height: 90), bounds, CGRect(x: 100, y: 100, width: 400, height: 201)], taller = CGRect(x: 400, y: 0, width: 400, height: 500)
        #expect(areas.map { OverlayGeometry.strip(CGSize(width: max($0.width, 240), height: 40), below: $0, on: $0.maxX > 400 ? [bounds, taller] : [bounds]).origin } == [CGPoint(x: 160, y: 149), CGPoint(x: 0, y: 160), CGPoint(x: 0, y: 260), CGPoint(x: 100, y: 60)])
        // WHY: Displays of different size and place, where the notes or the settings row lost their room. One area enters its second display by 2 points.
        for (area, height, screens) in [([1400, 20, 600, 942], 44, [[0, 0, 1440, 900], [1440, 0, 1280, 1024]]), ([1100, 30, 182, 1870], 44, [[0, 0, 1280, 720], [1280, 0, 1080, 1920]]), ([1270, 700, 180, 420], 44, [[0, 0, 1440, 900], [1320, 900, 1440, 900]]), ([1370, 854, 930, 36], 44, [[0, 0, 1440, 900], [1440, 850, 1280, 1024]]), ([-100, 700, 1200, 420], 44, [[0, 0, 1440, 900], [-720, 900, 1440, 900]]), ([260, 662, 200, 40], 609, [[0, 0, 1280, 720]]), ([1300, 550, 2680, 100], 609, [[0, 0, 1440, 900], [4000, 900, 1280, 720], [1440, 500, 2560, 1440]])].map({ (Self.box($0.0), CGFloat($0.1), $0.2.map(Self.box)) }) {
            var side = OverlaySide(); let notes = OverlayGeometry.strip(CGSize(width: max(area.width, 240), height: height), below: area, on: screens), tools = side.tools(CGSize(width: 540, height: 42), withSettings: 86, beside: area, notes: notes, in: screens.last!)
            let rows = tools.frame.union(tools.frame.offsetBy(dx: 0, dy: tools.opensUp ? -44 : 44)), parts = screens.map { $0.intersection(notes) }.filter { !$0.isNull }; #expect(parts.reduce(0) { $0 + $1.width * $1.height } == notes.width * height && screens.last!.contains(rows) && !rows.intersects(notes), "\(area)") }
        var steady = OverlaySide(); let jumps = [246, 244, 229, 228].map { y in steady.tools(CGSize(width: 540, height: 42), withSettings: 86, beside: Self.box([400, y, 700, 514]), notes: Self.box([400, y + 514, 700, 44]), in: Self.box([0, 0, 1440, 900])).opensUp }; #expect(jumps == [true, true, true, false]); let left = [565, 564, 557].map { x in steady.tools(CGSize(width: 550, height: 42), withSettings: 86, beside: Self.box([x, 690, 200, 40]), notes: Self.box([x, 81, 240, 609]), in: Self.box([0, 0, 1366, 768])).frame.minX }; #expect(left == [7, 6, 805]); let area = CGRect(x: 100, y: 10, width: 60, height: 60); var side = OverlaySide(), other = OverlaySide()
        let tools = side.frame(CGSize(width: 340, height: 40), beside: area, in: bounds, scale: 2, trailing: true); #expect(tools == CGRect(x: 0, y: 78, width: 340, height: 40))
        #expect(!other.frame(size, beside: area, in: bounds, scale: 2, avoiding: [tools]).intersects(tools))
        // WHY: The size of a flat area at the top of the display used to lie on its handles and on the tools.
        let flat = CGRect(x: 120, y: 8, width: 240, height: 12), screen = CGRect(x: 4, y: 4, width: 1016, height: 392), badge = CGSize(width: 88, height: 23)
        let grips = OverlayHandle.allCases.filter { $0.y != 0 }.map { CGRect(origin: $0.point(on: flat), size: .zero).insetBy(dx: -6, dy: -6) }
        for row in [CGRect(x: 76, y: 28, width: 357, height: 38), CGRect(x: 4, y: 28, width: 356, height: 82), CGRect(x: 200, y: 28, width: 820, height: 38)] {
            var side = OverlaySide()
            let place = side.frame(badge, beside: flat.offsetBy(dx: 6, dy: 0), in: screen, scale: 2, gap: 12, above: true, avoiding: grips + [row])
            #expect(!(grips + [row, flat]).contains(where: place.intersects) && screen.contains(place), "\(row)")
        }
        // WHY: A hand resting near an edge moves a pixel or two. Nothing may jump to the other side and back.
        var slots: [Int?] = [], sides: [LoupePlacement] = [], loupe = LoupePlacement()
        for step in 0..<10 {
            let wobble: CGFloat = step.isMultiple(of: 2) ? 0 : 2
            _ = side.frame(size, beside: CGRect(x: 50, y: 100, width: 100, height: 167 + wobble), in: bounds, scale: 2)
            slots.append(side.slot)
            let origin = loupe.origin(for: CGSize(width: 152, height: 208), pointer: CGPoint(x: 227.3 + wobble, y: 71.3 + wobble), in: bounds, scale: 2)
            #expect(origin.x * 2 == (origin.x * 2).rounded() && origin.y * 2 == (origin.y * 2).rounded())
            sides.append(loupe)
        }
        #expect(Set(slots.dropFirst()).count == 1 && zip(sides.dropFirst(), sides.dropFirst(2)).allSatisfy(==))
        #expect(loupe.isLeft && loupe.isAbove == false)
        for scale in [CGFloat(1), 2, 3] {
            let line = OverlayGeometry.stroke(around: CGRect(x: 10, y: 10, width: 50, height: 50), scale: scale)
            let outer = (line.rect.minX - line.width / 2) * scale, inner = (line.rect.minX + line.width / 2) * scale
            #expect(abs(outer - outer.rounded()) < 1e-9 && abs(inner - 10 * scale) < 1e-9, "The line fills whole device pixels and stops at the selection")
        }
        let rect = CGRect(x: 100, y: 100, width: 80, height: 60)
        #expect(Set(OverlayHandle.allCases.map { "\($0.point(on: rect))" }).count == 8)
        #expect(OverlayGeometry.handle(at: CGPoint(x: 141, y: 99), of: rect) == .top && OverlayGeometry.handle(at: CGPoint(x: 140, y: 130), of: rect) == nil)
        let slim = CGRect(x: 100, y: 100, width: 19, height: 60), tiny = CGRect(x: 100, y: 100, width: 12, height: 12)
        let narrow = CGRect(x: 100, y: 100, width: 739, height: 30), tallThin = CGRect(x: 100, y: 100, width: 12, height: 100)
        #expect(OverlayGeometry.middleHandleRoom == 44 && OverlayHandle.allCases.filter { OverlayGeometry.isHandleVisible($0, for: narrow) }.count == 4)
        #expect(OverlayGeometry.border(at: CGPoint(x: 469, y: 100), of: narrow) == .top && OverlayGeometry.handle(at: CGPoint(x: 106, y: 110), of: tallThin) == nil)
        #expect(OverlayGeometry.handle(at: CGPoint(x: 109.5, y: 92), of: slim) == nil && OverlayGeometry.border(at: CGPoint(x: 119, y: 130), of: slim) == .right)
        #expect(OverlayGeometry.handle(at: CGPoint(x: 106, y: 106), of: tiny) == nil && OverlayGeometry.border(at: CGPoint(x: 106, y: 106), of: tiny) == nil,
                "The middle of a tiny area still moves it")
        #expect(OverlayGeometry.display(at: CGPoint(x: 700, y: 300), in: [Self.retina, Self.plain]) == Self.plain)
    }

    @Test func escapeLeavesOneLevelAtATime() async throws {
        let fixture = Fixture()
        let (task, controller) = try await fixture.run()
        controller.send(.pointer(CGPoint(x: 60, y: 60)))
        controller.send(.mouseDown(CGPoint(x: 60, y: 60), clicks: 1))
        controller.send(.mouseUp(CGPoint(x: 60, y: 60)))
        let editor = try #require(fixture.editors.last)
        #expect(editor.source.frame == controller.state.selection && editor.source.image.width == 400)
        (editor.hasTool, editor.isEditingText) = (true, true)
        controller.receive(.image)
        #expect(editor.isEditingText && !controller.state.finished, "Words being typed never go to an engine")
        controller.escape()
        #expect(!editor.isEditingText && editor.hasTool && controller.state.phase == .ready)
        #expect(controller.state.phase == .ready)
        controller.rightClick()
        #expect(!editor.hasTool && controller.state.phase == .ready, "A right-click puts the tool down and keeps the area")
        editor.isEditingText = true
        controller.press(.mouseDown(CGPoint(x: 300, y: 20), clicks: 1))
        #expect(controller.state.phase == .ready && controller.state.inked && editor.history.current.nodes.count == 1,
                "A click while typing only finishes the text")
        controller.send(.command(.move(dx: 2, dy: 0)))
        #expect(editor.source.frame.minX == 41 && fixture.editors.count == 1, "Moving the area keeps the editor and its ink")
        (editor.isEditingText, editor.hasTool) = (true, true)
        controller.escape()
        // WHY: Snipaste leaves on one Escape even with a tool in hand. The ink joins the history, so a comma brings it back.
        controller.escape()
        guard case .cancelled(let kept?) = await task.value else { Issue.record("An inked capture must be kept"); return }
        #expect(kept.document.nodes.count == 1 && kept.document.viewport.minX == 41 && fixture.presenter.controller == nil,
                "Ink is kept when the capture ends")
        for action in [HotkeyAction.snip, .pin] {
            let (task, controller) = try await fixture.run()
            controller.send(.mouseDown(CGPoint(x: 100, y: 100), clicks: 1))
            controller.send(.mouseUp(CGPoint(x: 180, y: 160)))
            let editor = try #require(fixture.editors.last)
            (editor.hasTool, editor.isEditingText) = (true, true)
            controller.receive(action)
            controller.send(.lostFocus)
            let entry: CaptureHistoryRing.Entry? = switch await task.value {
            case .resnip(let kept) where action == .snip: kept
            case .image(.pin, let pinned) where action == .pin: pinned
            default: nil
            }
            #expect(entry?.document.nodes.count == 1, "\(action) takes the words typed so far")
        }
    }

    @Test func runReturnsWhatTheUserChose() async throws {
        var ring = CaptureHistoryRing()
        let earlier = CaptureHistoryRing.Entry(frame: try Self.frame(), document: .init(viewport: CGRect(x: 10, y: 10, width: 50, height: 40)))
        ring.record(earlier)
        let fixture = Fixture()
        var (task, controller) = try await fixture.run(history: ring)
        #expect(controller.sizeLabel == nil)
        // WHY: With a Chinese input method the comma key types a full-width comma. The key code is still the comma key.
        controller.attach(try Self.frame().displays[0]).keyDown(with: try Self.key(43, "，"))
        #expect(controller.frame.id == earlier.id && controller.sizeLabel == "100 × 80 px")
        _ = controller.key(try Self.key(17, "t", .command), modifiers: .command)
        guard case .image(.pin, let pinned) = await task.value else { Issue.record("Cmd-T pins"); return }
        #expect(pinned.id == earlier.id && pinned.document.viewport == earlier.document.viewport && fixture.editors.last?.committed == 1)

        (task, controller) = try await fixture.run()
        let view = controller.attach(try Self.frame().displays[1])
        controller.send(.pointer(CGPoint(x: 500, y: 3)))
        view.flagsChanged(with: try Self.key(58, "", .option, type: .flagsChanged))
        controller.send(.command(.nudgePointer(dx: -1, dy: 0)))
        // WHY: Option stays down during the Shift tap, as it does on a real keyboard.
        view.flagsChanged(with: try Self.key(56, "", [.option, .shift], type: .flagsChanged))
        view.flagsChanged(with: try Self.key(56, "", .option, type: .flagsChanged))
        view.keyDown(with: try Self.key(8, "ç", .option))
        guard case .color("#FF8000") = await task.value else { Issue.record("C copies the pixel under the pointer"); return }
        #expect(fixture.warps == [CGPoint(x: 499, y: 3)] && fixture.tookKeyboard == 0)

        (task, controller) = try await fixture.run()
        fixture.presenter.receive(.snip)
        guard case .resnip(nil) = await task.value else { Issue.record("F1 takes the next picture at once"); return }

        // WHY: Bare R repeats in hover and arms Rectangle in ready, while Shift+R repeats in ready without flipping the loupe format.
        fixture.usesRealEditor = true
        (task, controller) = try await fixture.run(history: ring)
        let rHost = Host(controller, try Self.frame().displays[0])
        try rHost.tap(15, "r")
        #expect(controller.state.phase == .ready && controller.state.selection == earlier.document.viewport && controller.editor?.hasTool == false)
        try rHost.tap(15, "r")
        #expect((controller.editor as? AnnotateEditor)?.activeTool == .rectangle && controller.state.selection == earlier.document.viewport)
        try rHost.tap(15, "r")
        #expect(controller.editor?.hasTool == false)
        try rHost.drag(CGPoint(x: 120, y: 120), CGPoint(x: 220, y: 200))
        #expect(controller.state.selection == CGRect(x: 120, y: 120, width: 100, height: 80))
        try rHost.flags([.option, .shift])
        try rHost.tap(15, "R")
        try rHost.flags(.option)
        #expect(controller.state.selection == earlier.document.viewport && controller.state.format == .rgb)
        controller.send(.lostFocus)
        _ = await task.value
        fixture.usesRealEditor = false

        (task, controller) = try await fixture.run()
        task.cancel()
        guard case .cancelled(nil) = await task.value else { Issue.record("Cancelling the task returns"); return }
        #expect(fixture.presenter.controller == nil)
    }

    @Test func everyStateHasSomethingToShow() async throws {
        let button = DetectedRegion(kind: .element, frame: CGRect(x: 50, y: 55, width: 40, height: 20), windowID: 9)
        let fixture = Fixture(detector: SlowDetector(found: [button]))
        let (task, controller) = try await fixture.run()
        controller.send(.pointer(CGPoint(x: 60, y: 60)))
        #expect(controller.state.highlight?.width == 200, "The window answers before its controls are known")
        await waitUntil { controller.state.highlight == button.frame }
        #expect(controller.state.highlight == button.frame, "Controls refine the highlight when they arrive")
        controller.send(.command(.history(.older)))
        #expect(controller.noticeText == "No earlier captures")
        controller.send(.pointer(CGPoint(x: 61, y: 60)))
        #expect(controller.noticeText == "No earlier captures", "The notice stays until the next action")
        controller.send(.scroll(outward: true))
        #expect(controller.noticeText == nil && controller.state.highlight?.width == 200)
        controller.send(.command(.toggleDetection))
        controller.send(.scroll(outward: false))
        #expect(controller.state.highlight?.width == 200, "Tab leaves only windows")
        // WHY: A display was added or removed, so the frozen pictures no longer match the screens.
        controller.send(.lostFocus)
        guard case .cancelled(nil) = await task.value else { Issue.record("Losing the displays cancels"); return }

        let blind = Fixture(screens: { [:] })
        guard case .cancelled(nil) = await blind.presenter.run(try blind.session(), tookKeyboard: {}) else { Issue.record("No display to show on cancels"); return }
        #expect([OverlayController.leaves(activated: 5, own: 9, ownsOpenPanel: false), OverlayController.leaves(activated: 5, own: 9, ownsOpenPanel: true),
                 OverlayController.leaves(activated: 9, own: 9, ownsOpenPanel: false),
                 OverlayController.leaves(activated: 7, own: 9, front: 7, ownsOpenPanel: false)] == [true, false, false, false])
    }

    // WHY: Every reading must leave the picture usable. Words are an extra, and a slow or failed reader may not cost a gesture.
    @Test(arguments: ["normal", "masked", "empty", "error", "slow"]) func wordsOnTheFrozenScreen(_ kind: String) async throws {
        let fixture = Fixture(), (gate, open) = AsyncStream<Void>.makeStream()
        fixture.usesRealEditor = true
        fixture.reader = TextReader(lines: kind == "empty" ? [] : [Self.line], fails: kind == "error", gate: kind == "slow" ? gate : nil)
        let (task, controller) = try await fixture.run(), host = Host(controller, try Self.frame().displays[0])
        let onText = CGPoint(x: 125, y: 125)
        try host.drag(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 200))
        try host.hover(onText)
        if kind != "error", kind != "slow" { await waitUntil { controller.state.words != nil } } else { try await Task.sleep(for: .milliseconds(150)) }
        switch kind {
        case "normal":
            #expect(host.view.cursor == .openHand)
            try host.flags(.command)
            #expect(host.view.cursor == .iBeam, "Holding Command switches interior text cursor to I-beam")
            try host.drag(CGPoint(x: 120.5, y: 125), CGPoint(x: 260, y: 125))
            try host.flags([])
            try host.tap(8, "x")
            _ = host.view.performKeyEquivalent(with: try Self.key(8, "c", .command))
            _ = controller.key(try Self.key(8, "c", .command), modifiers: .command)
            #expect(fixture.board.string(forType: .string) == "Hello brave world" && controller.state.picked != nil && controller.state.phase == .ready)
            fixture.board.clearContents()
            controller.send(.command(.copyText))
            #expect(fixture.board.string(forType: .string) == "Hello brave world" && fixture.presenter.controller === controller)
            try host.drag(CGPoint(x: 200, y: 170), CGPoint(x: 200, y: 170))
            #expect(controller.state.words != nil && controller.state.picked == nil)
            controller.send(.command(.copy))
            guard case .image(.copy, _) = await task.value else { Issue.record("Without words Command-C copies the picture"); return }
            return
        case "masked":
            // WHY: The area moves first. A mask is placed in desktop points, so it must still find the words it covers.
            for _ in 0..<4 { controller.send(.command(.move(dx: 1, dy: 0))) }
            await waitUntil { controller.state.words != nil }
            controller.send(.command(.move(dx: -1, dy: 0)))
            await waitUntil { controller.state.words != nil }
            let frame = controller.state.wordsFrame
            (controller.editor as? AnnotateEditor)?.perform(.toggleSelectText)
            try host.drag(CGPoint(x: frame.minX + 20.5, y: 125), CGPoint(x: frame.minX + 160, y: 125))
            #expect(controller.state.picked != nil)
            let editor = try #require(controller.editor)
            var document = editor.history.current
            document.nodes = [AnnotationNode(shape: .redact(.rect(CGRect(x: frame.minX + 18, y: 115, width: 26, height: 20)), .solidMask),
                                             style: .init(color: Theme.Ink.standard, lineWidth: 2))]
            editor.apply(document)
            #expect(controller.state.picked == nil && controller.state.spot(at: CGPoint(x: frame.minX + 25, y: 125)) != .words)
            let rest = try #require(controller.state.words)
            #expect(rest.all.map(rest.text) == "brave world")
        case "empty": #expect(controller.state.words?.isEmpty == true && host.view.cursor == .openHand)
        default: #expect(controller.state.words == nil && host.view.cursor == .openHand)
        }
        if kind == "slow" {
            try host.press(onText)
            open.yield()
            await waitUntil { controller.state.words != nil }
            try host.move(CGPoint(x: 135, y: 125))
            #expect(controller.state.selection.minX == 110 && controller.state.picked == nil, "Words that arrive late do not change a drag that has begun")
            try host.release(CGPoint(x: 135, y: 125))
        }
        host.clicks = 2
        if kind != "masked" { try host.press(CGPoint(x: 200, y: 170)) }
        controller.send(.lostFocus)
        let result = await task.value
        if kind == "masked" { if case .cancelled(_?) = result {} else { Issue.record("The mask is kept") }; return }
        guard case .image(.copy, _) = result else { Issue.record("A double-click still copies the picture"); return }
    }

    @Test func optionCColorsThePenAndStays() async throws {
        let fixture = Fixture(), (task, controller) = try await fixture.run(), host = Host(controller, try Self.frame().displays[0])
        try host.drag(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 250))
        let editor = try #require(fixture.editors.last)
        editor.hasTool = true
        try host.hover(CGPoint(x: 150, y: 150))
        try host.tap(8, "c")
        #expect(!controller.state.finished && editor.activePenColor == nil, "C alone needs the loupe")
        try host.flags(.option)
        try host.tap(8, "ç")
        #expect(editor.activePenColor?.hexText == "#FF8000" && controller.noticeText == "Pen color 255, 128, 0" && !controller.state.finished)
        editor.takesColor = false
        try host.tap(8, "ç")
        #expect(controller.noticeText == "This tool has no color")
        editor.hasTool = false
        try host.hover(CGPoint(x: 700, y: 300))
        #expect(controller.colorText == "255, 128, 0", "The far edge of a display still has a colour")
        try host.tap(8, "ç")
        guard case .color("255, 128, 0") = await task.value else { Issue.record("Without a tool the colour is copied"); return }
        let eye = Fixture(); eye.usesRealEditor = true; let (eyeTask, eyeController) = try await eye.run(), eyeHost = Host(eyeController, try Self.frame().displays[0])
        try eyeHost.drag(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 250)); let eyeEditor = try #require(eyeController.editor as? AnnotateEditor), area = eyeController.state.selection
        eyeEditor.perform(.tool(.rectangle)); eyeEditor.perform(.toggleEyedropper); try eyeHost.hover(CGPoint(x: 150, y: 150))
        #expect(!eyeEditor.hasTool && eyeEditor.model.isPickingColor && eyeController.state.pickingColor && eyeController.state.loupe && !eyeHost.view.loupe.isHidden && eyeHost.view.cursor == .crosshair)
        eyeEditor.perform(.toggleSelectText); #expect(!eyeController.state.pickingColor && eyeController.state.selectingText && !eyeEditor.model.isPickingColor && eyeEditor.model.isSelectingText)
        try eyeHost.tap(34, "i"); #expect(eyeController.state.pickingColor && !eyeController.state.selectingText && eyeEditor.model.isPickingColor)
        eyeEditor.perform(.tool(.pen)); #expect(!eyeController.state.pickingColor && !eyeEditor.model.isPickingColor && eyeEditor.hasTool)
        try eyeHost.tap(34, "i"); #expect(eyeController.state.pickingColor && !eyeEditor.hasTool && eyeController.state.loupe)
        try eyeHost.flags(.shift); try eyeHost.flags([]); #expect(eyeController.state.format == .hex)
        eyeController.escape(); #expect(!eyeController.state.pickingColor && eyeController.state.phase == .ready && eyeController.state.selection == area && !eyeController.state.finished)
        try eyeHost.tap(34, "i"); try eyeHost.rightClick(CGPoint(x: 150, y: 150)); #expect(!eyeController.state.pickingColor && eyeController.state.phase == .ready && eyeController.state.selection == area)
        eyeEditor.perform(.toggleEyedropper); try eyeHost.drag(CGPoint(x: 150, y: 150), CGPoint(x: 150, y: 150))
        #expect(eye.board.string(forType: .string) == "#FF8000" && eye.toasts.last?.1 == "#FF8000" && !eyeController.state.pickingColor && eyeHost.view.loupe.isHidden && eyeController.state.phase == .ready)
        try eyeHost.tap(34, "i"); try eyeHost.flags(.shift); try eyeHost.flags([]); try eyeHost.tap(36, "\r")
        #expect(eye.board.string(forType: .string) == "255, 128, 0" && !eyeController.state.pickingColor && !eyeController.state.finished && eyeController.state.selection == area)
        eye.board.clearContents(); try eyeHost.tap(34, "i"); try eyeHost.tap(8, "c")
        #expect(eye.board.string(forType: .string) == "255, 128, 0" && !eyeController.state.pickingColor && !eyeController.state.finished)
        eyeController.send(.lostFocus); _ = await eyeTask.value
    }

    // WHY: This is what keeps a large display smooth: a moving pointer changes neither the picture, the shade nor the frame.
    @Test func aMovingPointerTouchesNoLargeLayer() async throws {
        let fixture = Fixture(), (task, controller) = try await fixture.run(), host = Host(controller, controller.frame.displays[0])
        fixture.usesRealEditor = true
        for x in stride(from: 45.0, to: 200, by: 3) { try host.hover(CGPoint(x: x, y: 60)) }
        #expect(host.view.updates == OverlayUpdates(picture: 1, shade: 1, frame: 1, words: 1) && host.view.loupe.isHidden)
        try host.drag(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 250))
        let before = host.view.updates, editor = try #require(controller.editor)
        for x in stride(from: 110.0, to: 290, by: 3) { try host.hover(CGPoint(x: x, y: 150)) }
        #expect(host.view.updates == before && before.picture == 1 && host.view.loupe.isHidden)
        try host.press(CGPoint(x: 200, y: 200))
        try host.move(CGPoint(x: 210, y: 200))
        let source = editor.source.image
        try host.move(CGPoint(x: 220, y: 200))
        #expect(editor.source.image === source && editor.toolbar.isHidden && host.view.updates.picture == 1, "Nothing is cropped or laid out during a drag")
        try host.release(CGPoint(x: 220, y: 200))
        #expect(editor.source.frame == CGRect(x: 120, y: 100, width: 200, height: 150) && !editor.toolbar.isHidden)
        controller.send(.lostFocus)
        _ = await task.value
    }

    @Test func inkKeepsItsPlaceWhileTheAreaMoves() async throws {
        let fixture = Fixture(), (task, controller) = try await fixture.run(), host = Host(controller, try Self.frame().displays[0])
        fixture.usesRealEditor = true
        try host.drag(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 250))
        let editor = try #require(controller.editor)
        var document = editor.history.current
        document.nodes = [AnnotationNode(shape: .redact(.rect(CGRect(x: 110, y: 110, width: 60, height: 40)), .solidMask),
                                         style: .init(color: InkColor(hex: 0x0000FF), lineWidth: 2))]
        editor.apply(document)
        try host.press(CGPoint(x: 250, y: 220))
        try host.move(CGPoint(x: 290, y: 220))
        let bitmap = try #require(host.view.bitmapImageRepForCachingDisplay(in: host.view.bounds))
        host.view.layoutSubtreeIfNeeded()
        host.view.cacheDisplay(in: host.view.bounds, to: bitmap)
        let image = try #require(bitmap.cgImage), scale = CGFloat(image.width) / host.view.bounds.width
        let blue = try [CGPoint(x: 155, y: 130), CGPoint(x: 125, y: 130)].map { try #require(PixelSample(image, x: Int($0.x * scale), y: Int($0.y * scale))).sRGB.blue }
        #expect(controller.state.selection.minX == 140 && blue[0] > 0.8 && blue[1] < 0.5, "Ink inside the area stays put, ink outside it is hidden")
        controller.send(.lostFocus)
        _ = await task.value
    }

    @Test func controlsAreAskedForOneAtATimeAndTheNewestPointWins() async throws {
        let detector = CountingDetector { _ in [CGRect(x: 50, y: 60, width: 60, height: 20)] }, fixture = Fixture(detector: detector), (task, controller) = try await fixture.run()
        controller.send(.pointer(CGPoint(x: 59, y: 60)))
        for _ in 0..<100 where await detector.points.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        for x in 0..<20 { controller.send(.pointer(CGPoint(x: 60 + CGFloat(x), y: 60))) }
        var points: [CGPoint] = []
        for _ in 0..<100 where points.count < 2 { try await Task.sleep(for: .milliseconds(10)); points = await detector.points }
        #expect(points == [CGPoint(x: 59, y: 60), CGPoint(x: 79, y: 60)])
        #expect(await !detector.overlapped)
        controller.send(.pointer(CGPoint(x: 79.5, y: 60.5)))
        try await Task.sleep(for: .milliseconds(80))
        #expect(await detector.points.count == 2, "A trembling hand asks nothing new")
        controller.send(.lostFocus)
        _ = await task.value
    }

    // WHY: Two controls can touch, or lie beside empty space. One point is then a different target, however little the hand moved.
    @Test func aStepOfOnePointAcrossAnEdgeFindsWhatIsThere() async throws {
        let left = CGRect(x: 60, y: 70, width: 40, height: 40), right = CGRect(x: 100, y: 70, width: 40, height: 40)
        let detector = CountingDetector { $0.x < 60 ? [] : [$0.x < 100 ? left : right] }
        let fixture = Fixture(detector: detector), (task, controller) = try await fixture.run()
        controller.send(.pointer(CGPoint(x: 59.5, y: 80)))
        for _ in 0..<100 where await detector.points.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(60))
        #expect(controller.state.highlight?.width == 200, "Beside a control only the window is there")
        controller.send(.pointer(CGPoint(x: 60.5, y: 80)))
        await waitUntil { controller.state.highlight == left }
        #expect(controller.state.highlight == left)
        controller.send(.pointer(CGPoint(x: 99.5, y: 80)))
        await waitUntil { controller.state.held == nil }
        var shown: Set<CGFloat> = []
        for x in [100.5, 99.5, 100.5] {
            controller.send(.pointer(CGPoint(x: x, y: 80)))
            shown.insert(controller.state.highlight?.width ?? 0)
            await waitUntil { controller.state.held == nil }
            shown.insert(controller.state.highlight?.width ?? 0)
        }
        #expect(shown == [40] && controller.state.highlight == right)
        controller.send(.lostFocus)
        _ = await task.value
    }

    // WHY: The canvas keeps the mouse during a stroke. The next colour must come from where the pointer is, not from where the stroke began.
    @Test func aColorTakenAfterAStrokeComesFromItsEnd() async throws {
        let fixture = Fixture()
        fixture.usesRealEditor = true
        let (task, controller) = try await fixture.run(), host = Host(controller, try Self.frame().displays[0])
        try host.drag(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 250))
        let editor = try #require(controller.editor as? AnnotateEditor), end = CGPoint(x: 260, y: 200)
        editor.perform(.tool(.pen))
        try host.hover(CGPoint(x: 150, y: 150))
        try host.press(CGPoint(x: 150, y: 150))
        try host.move(CGPoint(x: 200, y: 180))
        #expect(editor.isDrawing && controller.state.aim == CGPoint(x: 200, y: 180) && !controller.state.loupe)
        try host.release(end)
        #expect(editor.history.current.nodes.count == 1 && controller.state.aim == end && controller.state.phase == .ready)
        controller.send(.lostFocus)
        _ = await task.value
    }

    // WHY: Shift is part of many other gestures. Only a tap with nothing in between may switch the colour format.
    @Test func shiftSwitchesTheFormatOnlyWhenTappedAlone() async throws {
        let fixture = Fixture(), (task, controller) = try await fixture.run(), host = Host(controller, try Self.frame().displays[0])
        try host.hover(CGPoint(x: 60, y: 60))
        let others: [() throws -> Void] = [
            { try host.tap(8, "C") }, { try host.tap(0x23, "P") }, { _ = host.view.performKeyEquivalent(with: try Self.key(0x23, "p", [.shift, .command])) },
            { try host.flags([.shift, .control]) }, { controller.interruptShift() },
        ]
        for (index, other) in others.enumerated() {
            try host.flags(.shift)
            try other()
            try host.flags([])
            #expect(controller.state.format == .rgb, "\(index)")
        }
        try host.flags(.shift)
        try host.hover(CGPoint(x: 62, y: 60))
        try host.flags([])
        #expect(controller.state.format == .hex, "Moving the pointer is not another gesture")
        // WHY: The key went down before the overlay had the keyboard, so only the mouse events tell of it.
        #expect(!controller.state.shiftHeld)
        controller.modifiers(.shift, isKeyChange: false)
        controller.send(.mouseDown(CGPoint(x: 100, y: 100), clicks: 1))
        controller.send(.mouseDragged(CGPoint(x: 140, y: 110)))
        #expect(controller.state.marquee == CGRect(x: 100, y: 100, width: 40, height: 40))
        controller.modifiers([], isKeyChange: true)
        #expect(controller.state.marquee == CGRect(x: 100, y: 100, width: 40, height: 10), "Letting go is heard although the press was not")
        #expect(controller.state.format == .hex && !controller.state.shiftHeld)
        controller.send(.lostFocus)
        _ = await task.value

        // WHY: Constraining an ink stroke with Shift while Option holds the loupe open must not flip RGB to HEX, and resizing updates Spotlight viewport.
        let r3Fixture = Fixture()
        r3Fixture.usesRealEditor = true
        let r3Display = OverlayDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 500, height: 400), scale: 1)
        let r3Snap = ScreenSnapshot(displayID: 1, frame: r3Display.frame, image: try Self.image(r3Display))
        let r3Frame = try #require(CaptureFrame(displays: [r3Snap]))
        let r3Task = Task { await r3Fixture.presenter.run(SnipSession(frame: r3Frame, regions: RegionIndex(), history: CaptureHistoryRing())) {} }
        await waitUntil { r3Fixture.presenter.controller != nil }
        let r3Controller = try #require(r3Fixture.presenter.controller), r3Host = Host(r3Controller, r3Snap)
        try r3Host.drag(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 240))
        let r3Editor = try #require(r3Controller.editor as? AnnotateEditor)
        r3Editor.perform(.tool(.line))
        try r3Host.flags(.option)
        #expect(r3Controller.state.loupe && r3Controller.state.format == .rgb)
        try r3Host.press(CGPoint(x: 130, y: 130))
        try r3Host.flags([.option, .shift])
        try r3Host.move(CGPoint(x: 220, y: 180))
        try r3Host.flags(.option)
        try r3Host.release(CGPoint(x: 220, y: 180))
        #expect(r3Controller.state.format == .rgb)
        try r3Host.flags([])
        r3Editor.model.undo(); r3Editor.model.arm(nil)

        try r3Host.drag(CGPoint(x: 300, y: 170), CGPoint(x: 450, y: 170))
        #expect(r3Controller.state.selection == CGRect(x: 100, y: 100, width: 350, height: 140))
        try r3Host.tap(0x01, "s")
        try r3Host.drag(CGPoint(x: 150, y: 140), CGPoint(x: 240, y: 200))
        r3Editor.model.arm(nil)
        for step in ["grow", "shrink", "move"] {
            if step == "shrink" { try r3Host.drag(CGPoint(x: 450, y: 170), CGPoint(x: 380, y: 170)) }
            if step == "move" { try r3Host.drag(CGPoint(x: 260, y: 120), CGPoint(x: 280, y: 135)) }
            let crop = try #require(ScreenCrop(r3Controller.state.selection, on: [r3Snap])), base = try #require(await crop.image())
            let canvas = try #require(r3Editor.views.first as? AnnotateCanvas)
            let onScreen = try #require(await Canvas.renderer.flatten(r3Editor.shown(on: canvas), over: base, frame: crop.frame))
            var exportedDoc = r3Editor.history.current
            exportedDoc.viewport = r3Controller.state.selection
            let exported = try #require(await Canvas.renderer.flatten(exportedDoc, over: base, frame: crop.frame))
            #expect((onScreen.dataProvider?.data as Data?) == (exported.dataProvider?.data as Data?), "\(step)")
        }
        r3Controller.send(.lostFocus)
        _ = await r3Task.value
    }

    @Test func theWordActionsLeaveTheTextReadable() {
        let bounds = CGRect(x: 4, y: 4, width: 1016, height: 392), area = CGRect(x: 20, y: 92, width: 500, height: 116), size = CGSize(width: 142, height: 34)
        let lines = [105, 135, 165].map { CGRect(x: 32, y: $0, width: 440, height: 26) }
        let tools = CGRect(x: 86, y: 216, width: 434, height: 48), label = CGRect(x: 20, y: 61, width: 96, height: 23)
        func place(_ picked: [CGRect], text: [CGRect]? = nil, taken: [CGRect]? = nil) -> CGRect {
            WordsBarPlacement.frame(size, selected: picked, text: text ?? lines, area: area, in: bounds, avoiding: taken ?? [tools, label])
        }
        let start = CGRect(x: 162, y: 135, width: 308, height: 26), rest = CGRect(x: 32, y: 165, width: 170, height: 26)
        #expect(place([start, rest]) == CGRect(x: 162, y: 52, width: 142, height: 34), "Both near places cover a line or the tools, so it leaves the area")
        #expect(place([start], text: [start]).maxY == start.minY - 6 && place([rest], text: [lines[1], rest], taken: []).minY == rest.maxY + 6)
        let corner = CGRect(x: 960, y: 6, width: 50, height: 20)
        #expect(bounds.contains(place([corner], text: [corner], taken: [])))
        for picked in [[lines[0]], [lines[1]], [lines[2]], lines] {
            let bar = place(picked)
            #expect(!(lines + [tools]).contains(where: bar.intersects) && bounds.contains(bar))
        }
        let zhSize = CGSize(width: 121, height: 34), v4Tools = CGRect(x: 158, y: 221, width: 357, height: 38), v4Label = CGRect(x: 26, y: 57, width: 96, height: 23)
        let zhAbove = WordsBarPlacement.frame(zhSize, selected: [start, rest], text: lines, area: area, in: bounds,
                                              outsideGap: WordsBarPlacement.handleClearance, avoiding: [v4Tools, v4Label])
        #expect(zhAbove.maxY <= area.minY - WordsBarPlacement.handleClearance)
        let topArea = CGRect(x: 20, y: 20, width: 500, height: 116), topTools = CGRect(x: 158, y: 149, width: 357, height: 38)
        let topLines = [33, 63, 93].map { CGRect(x: 32, y: $0, width: 440, height: 26) }
        let zhBeside = WordsBarPlacement.frame(zhSize, selected: [CGRect(x: 162, y: 63, width: 308, height: 26), CGRect(x: 32, y: 93, width: 170, height: 26)],
                                               text: topLines, area: topArea, in: bounds, outsideGap: WordsBarPlacement.handleClearance, avoiding: [topTools])
        #expect(topTools.minX - zhBeside.maxX >= 8 && abs(zhBeside.midY - topTools.midY) < 0.5)
    }

    @Test func theHighlightWaitsForTheNextControlInsteadOfFlashingTheWindow() {
        var state = Self.state()
        let button = DetectedRegion(kind: .element, frame: CGRect(x: 50, y: 60, width: 40, height: 20), windowID: 9)
        _ = state.handle(.pointer(CGPoint(x: 60, y: 70)))
        _ = state.handle(.elements([button], window: 9))
        _ = state.handle(.pointer(CGPoint(x: 100, y: 70)))
        #expect(state.highlight == button.frame)
        var click = state
        _ = click.handle(.mouseDown(CGPoint(x: 100, y: 70), clicks: 1))
        _ = click.handle(.mouseUp(CGPoint(x: 100, y: 70)))
        #expect(click.selection == button.frame, "A click takes what is highlighted")
        let next = DetectedRegion(kind: .element, frame: CGRect(x: 95, y: 60, width: 40, height: 20), windowID: 9)
        var known = state
        _ = known.handle(.elements([next], window: 9))
        #expect(known.highlight == next.frame)
        _ = state.handle(.elementsSettled)
        #expect(state.highlight?.width == 200)
        _ = state.handle(.pointer(CGPoint(x: 60, y: 70)))
        _ = state.handle(.pointer(CGPoint(x: 550, y: 100)))
        #expect(state.highlight == nil, "Another window or the desktop never waits")
    }

    // WHY: Between two pictures, or before a pin appears, a gap in these windows shows as a flash of the desktop.
    @Test func windowsAreReusedAndDropThePicture() async throws {
        guard let screen = NSScreen.screens.first else { return }
        for action in [HotkeyAction.snip, .pin] {
            let fixture = Fixture(screens: { [1: screen, 2: screen] }), pool = fixture.presenter.pool
            fixture.usesRealEditor = true
            let (task, controller) = try await fixture.run()
            controller.send(.mouseDown(CGPoint(x: 100, y: 100), clicks: 1))
            controller.send(.mouseUp(CGPoint(x: 300, y: 250)))
            let editor = try #require(controller.editor as? AnnotateEditor)
            editor.perform(.tool(.rectangle))
            let view = try #require(editor.toolbar.superview as? OverlayView)
            controller.receive(action)
            _ = await task.value
            #expect(editor.toolbar.superview === view && editor.toolbar.isHidden == (action == .pin) && editor.hasTool == (action == .snip))
            #expect(controller.holdsWindows && pool.count == 0 && controller.state.finished == (action == .pin) && fixture.presenter.controller == nil)
            controller.send(.mouseDown(CGPoint(x: 20, y: 20), clicks: 1))
            controller.rightClick()
            #expect(controller.state.phase == .ready && view.hitTest(CGPoint(x: editor.toolbar.frame.midX, y: editor.toolbar.frame.midY)) === view, "Nothing answers any more")
            if action == .snip {
                let (next, _) = try await fixture.run()
                #expect(!controller.holdsWindows && pool.count == 2 && editor.toolbar.superview == nil, "The next capture takes over from the old windows")
                next.cancel()
                _ = await next.value
            }
            fixture.presenter.dismiss()
            fixture.presenter.dismiss()
            #expect(!controller.holdsWindows && pool.count == 2 && editor.toolbar.superview == nil)
        }
        let pool = OverlayWindowPool()
        pool.prewarm([1: screen])
        let window = pool.take(1, on: screen)
        #expect(pool.count == 0 && window.frame == screen.frame && !window.isVisible)
        // WHY: Each of these moves or grays something on screen at the moment the shortcut is pressed.
        #expect(window.constrainFrameRect(screen.frame, to: screen) == screen.frame && window.overlay.frame.size == screen.frame.size)
        #expect(window.styleMask.contains(.nonactivatingPanel) && window.animationBehavior == .none && !window.hasShadow && window.canBecomeKey && !window.canBecomeMain)
        let focusStealer = NSButton(frame: CGRect(x: 0, y: 0, width: 24, height: 24)); window.overlay.addSubview(focusStealer)
        defer { focusStealer.removeFromSuperview() }
        let (keyTask, keyController) = try await Fixture().run(); window.overlay.controller = keyController
        keyController.send(.pointer(CGPoint(x: 60, y: 60))); _ = window.makeFirstResponder(focusStealer); window.sendEvent(try Self.key(36, "\r"))
        guard case .image(.copy, let panelPicked) = await keyTask.value else { Issue.record("Panel must route Return past non-text subviews"); return }
        #expect(panelPicked.document.viewport == CGRect(x: 40, y: 50.5, width: 200, height: 120))
        for layer in window.overlay.stillLayers {
            for key in ["position", "bounds", "path", "contents", "opacity"] { #expect(layer.action(forKey: key) == nil || layer.action(forKey: key) is NSNull) }
        }
        weak var picture: CGImage?
        try autoreleasepool {
            let image = try Self.image(Self.plain)
            picture = image
            window.overlay.load(Self.plain, image: image)
        }
        pool.give(window)
        #expect(pool.count == 1 && picture == nil)
        pool.prewarm([:])
        #expect(pool.count == 0, "A display that is gone keeps no window")
    }
}
