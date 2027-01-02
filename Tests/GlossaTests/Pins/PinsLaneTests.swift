import AppKit
import GlossaCanvas
import GlossaCore
import Testing
@testable import GlossaCapture
@testable import Glossa

@MainActor
private final class Probe {
    var point = CGPoint.zero, warps: [CGPoint] = [], onTop = true
    init(_ point: CGPoint = .zero, onTop: Bool = true) { self.point = point; self.onTop = onTop }
    var input: PinInput { PinInput(pointer: { self.point }, flags: { .option }, isOnTop: { _ in self.onTop }, warp: { self.warps.append($0) }) }
    var plainInput: PinInput { PinInput(pointer: { self.point }, flags: { [] }, isOnTop: { _ in self.onTop }, warp: { self.warps.append($0) }) }
}

@MainActor
private final class FakeSurface: PinSurface {
    static var nextID: CGWindowID = 100
    let id: CGWindowID
    var isShown = false, tookKeys = false
    init() { Self.nextID += 1; id = Self.nextID }
    var windowID: CGWindowID? { isShown ? id : nil }
    func present(takingKeys: Bool) { isShown = true; tookKeys = takingKeys }
    func conceal() { isShown = false }
    func dismiss() { isShown = false }
    func reflect() {}
}

@MainActor
private final class FakeText: SnipTextServing {
    var read: @MainActor (CGImage) async throws -> [RecognizedLine] = { _ in [] }
    var documents = 0
    var make: @MainActor (SnipTextCrop) -> ImageTranslation
    init(_ make: @escaping @MainActor (SnipTextCrop) -> ImageTranslation) { self.make = make }
    func lines(in image: CGImage) async throws -> [RecognizedLine] { try await read(image) }
    func document(for crop: SnipTextCrop, purpose: ImagePurpose) -> ImageTranslation { documents += 1; return make(crop) }
}

@MainActor
private final class FakeEditor: AnnotationEditing {
    let views = [NSView()], toolbar = NSView()
    var sources: [EditorSource], history: EditHistory<AnnotationDocument>, levels = 0, commits = 0
    var onChange: ((AnnotationDocument) -> Void)?, onOutput: ((SnipOutput) -> Void)?
    var hasTool: Bool { levels > 0 }
    var isEditingText: Bool { levels > 1 }
    init(_ source: EditorSource, _ document: AnnotationDocument) { sources = [source]; history = EditHistory(document) }
    func apply(_ document: AnnotationDocument) { history.commit(document); onChange?(document) }
    func handleKey(_ event: NSEvent) -> Bool { false }
    func escape() -> Bool { guard levels > 0 else { return false }; levels -= 1; return true }
    func commitText() { commits += 1 }
    var pen: InkColor?
    var activePenColor: InkColor? { hasTool ? pen : nil }
    func setActivePenColor(_ color: InkColor) -> Bool { if hasTool { pen = color }; return hasTool }
    // WHY: What a finished drag would add. It joins the document only through this call.
    var dragged: AnnotationNode?
    func commitForOutput() {
        commitText()
        guard let node = dragged else { return }
        dragged = nil; var document = history.current; document.nodes.append(node); apply(document)
    }
}

private struct MaskRenderer: AnnotationRendering {
    func draw(_ document: AnnotationDocument, over source: CGImage, frame: CGRect, in context: CGContext) {
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        for case .redact(.rect(let rect), _) in document.nodes.map(\.shape) { context.fill([rect]) }
    }
    func node(at point: CGPoint, in document: AnnotationDocument, tolerance: CGFloat) -> AnnotationNode.ID? { nil }
}

@MainActor
@Suite struct PinsLaneTests {
    init() { keepWindowsOffScreen() }

    @MainActor
    private final class Fixture {
        let paste = NSPasteboard.withUniqueName(), world = EchoWorld(), text: FakeText, cleanUp: () -> Void
        var board: PinBoard!, surfaces: [FakeSurface] = [], editors: [FakeEditor] = [], warnings = 0, changes = 0, confirmed: [String] = []
        var translated: [(text: String, point: CGPoint)] = []
        var screens = [PinScreen(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visible: CGRect(x: 0, y: 25, width: 1440, height: 800))]

        init(reader: (any ImageTextReading)? = nil) throws {
            let (store, _, cleanUp) = try temporaryStore(.apple)
            self.cleanUp = cleanUp
            var environment = AppEnvironment.stubbed()
            environment.engines = EchoProvider(world: world)
            if let reader { environment.imageText = reader }
            let workspace = ImageWorkspace(environment: environment, store: store, pasteboard: paste)
            text = FakeText { workspace.document(for: $0.image, cover: $0.cover, purpose: .translate) }
            let services = SnipServices(detector: DetectionLane.makeDetector(), text: text, renderer: MaskRenderer(),
                makeEditor: { [weak self] source, document, _ in let editor = FakeEditor(source, document); self?.editors.append(editor); return editor },
                exporter: SnipExporter(clipboard: workspace.clipboard, pasteboard: paste, folder: { .temporaryDirectory }, confirm: { [weak self] _, detail, _ in self?.confirmed.append(detail) }),
                pasteboard: paste, preferences: { CapturePreferences() }, translateText: { [weak self] in self?.translated.append(($0, $1)) })
            board = PinBoard(services, environment: .init(
                makeSurface: { [weak self] _ in let surface = FakeSurface(); self?.surfaces.append(surface); return surface },
                screens: { [weak self] in self?.screens ?? [] }, warn: { [weak self] _, _, _ in self?.warnings += 1 }))
            board.onChange = { [weak self] in self?.changes += 1 }
        }

        isolated deinit { board.closeAll(); paste.releaseGlobally(); cleanUp() }

        func copy(_ text: String) { paste.clearContents(); paste.setString(text, forType: .string) }

        func pin(at center: CGPoint = CGPoint(x: 400, y: 400)) throws -> PinModel {
            let home = CGRect(x: 100, y: 100, width: 6, height: 4)
            board.add(PinnedItem(content: .image(try PinsLaneTests.mosaic()), document: AnnotationDocument(viewport: home), placement: .init(center: center)))
            return try #require(board.pins.last)
        }
    }

    // WHY: Every pixel differs, so any mix-up of turns, mirrors or axes changes a colour.
    private static func mosaic(width: Int = 6, height: Int = 4) throws -> CGImage {
        let context = try #require(CGContext.bitmap(width: width, height: height, space: CGColorSpace(name: CGColorSpace.sRGB)))
        for y in 0..<height {
            for x in 0..<width {
                context.setFillColor(CGColor(srgbRed: CGFloat(x * 40) / 255, green: CGFloat(y * 60) / 255, blue: 1, alpha: 1))
                context.fill([CGRect(x: x, y: height - 1 - y, width: 1, height: 1)])
            }
        }
        return try #require(context.makeImage())
    }

    // WHY: The cover is turned with the picture. Left in place, it would hide the wrong words and show the covered ones.
    @Test func aFilledShapeStillHidesItsWordsOnASidewaysPin() async throws {
        let fixture = try Fixture(), home = CGRect(x: 100, y: 100, width: 60, height: 40)
        var style = AnnotationStyle(color: Theme.Ink.colors[0], lineWidth: 1), document = AnnotationDocument(viewport: home)
        style.filled = true; document.nodes = [AnnotationNode(shape: .rectangle(CGRect(x: 100, y: 100, width: 20, height: 40), cornerRadius: 0), style: style)]
        fixture.board.add(PinnedItem(content: .image(try Self.mosaic(width: 60, height: 40)), document: document, placement: .init(center: CGPoint(x: 400, y: 400))))
        let pin = try #require(fixture.board.pins.last); pin.perform(.turn(1)); var read: CGImage?
        fixture.text.read = { read = $0; return [RecognizedLine(text: "covered", box: CGRect(x: 2, y: 4, width: 30, height: 8)), RecognizedLine(text: "open", box: CGRect(x: 2, y: 44, width: 30, height: 8))] }
        pin.perform(.selectText); await waitUntil { pin.reading == .text }; #expect(pin.pieces.map(\.text) == ["open"])
        // WHY: The picture is already inked. Painting the fill again would bury a number drawn on top of it.
        let shown = try #require(await pin.visibleImage()), again = try #require(read)
        #expect(PixelSample(again, x: 5, y: 5)?.sRGB.hexText == PixelSample(shown, x: 5, y: 5)?.sRGB.hexText)
    }

    @Test func onlyAWholeColorBecomesASwatch() {
        let expected = ["#3e63dd": "#3E63DD", " #FFF\n": "#FFFFFF", "rgb(62, 99, 221)": "#3E63DD", "rgb(100% 0% 0%)": "#FF0000",
                        "#3E63DD80": "rgba(62, 99, 221, 0.5)", "rgba(62,99,221,.5)": "rgba(62, 99, 221, 0.5)",
                        "234, 198, 72": "#EAC648", "#36d": "#3366DD", "color(display-p3 1 1 1)": "#FFFFFF"]
        for (text, color) in expected { #expect(PinColorText.parse(text).map(PinColorText.string) == color, "\(text)") }
        for text in ["#12345", "#GGGGGG", "123456", " 582731\n", "facade", "234, 198, 720", "rgb(300,0,0)", "rgb(1,2)", "rgb(nan,0,0)", "Use #3E63DD here", "#"] {
            #expect(PinColorText.parse(text) == nil, "\(text)")
        }
    }

    @Test func aPrivatePinLeavesNoTraceWhenCopiedOrClosed() async throws {
        let fixture = try Fixture(), source = NSPasteboard.withUniqueName(), point = CGPoint(x: 400, y: 400)
        defer { source.releaseGlobally() }
        source.setString("E00000042", forType: .string)
        for isPrivate in [false, true] {
            #expect(await fixture.board.pin(from: source, at: point, annotating: false, isPrivate: isPrivate))
            let pin = try #require(fixture.board.pins.last)
            pin.perform(.copy)
            #expect(fixture.paste.string(forType: .string) == "E00000042")
            #expect(ClipboardLoan.isSettled(fixture.paste.changeCount, on: fixture.paste.name) == isPrivate)
            await pin.perform(.copyImage)?.value
            #expect(ClipboardLoan.isSettled(fixture.paste.changeCount, on: fixture.paste.name) == isPrivate)
            #expect(fixture.confirmed.contains("E00000042") != isPrivate)
            fixture.confirmed = []
            fixture.paste.clearContents()
            pin.perform(.close)
            #expect(await fixture.board.pinClipboard(at: point) != isPrivate, "Only an ordinary pin comes back")
            fixture.board.closeAll()
        }
    }

    @Test func theClipboardPinsAsWhatTheUserCopied() async throws {
        let fixture = try Fixture(), paste = fixture.paste, png = try await ImageClipboard.png(Self.mosaic())
        let file = FileManager.default.temporaryDirectory.appending(path: "pin-\(UUID()).png")
        try png.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        func read(_ types: [NSPasteboard.PasteboardType: Data]) async -> String {
            let item = NSPasteboardItem()
            for (type, data) in types { item.setData(data, forType: type) }
            paste.clearContents(); paste.writeObjects([item])
            return switch await PinClipboard.read(paste) {
            case .nothing: "nothing"
            case .unreadable: "unreadable"
            case .image(let image): "image \(image.width)"
            case .color(let color): color.hexText
            case .text(let text, let styled): text + (styled == nil ? "" : " styled")
            }
        }
        let words = Data("Hello".utf8), icon = try await ImageClipboard.png(Self.mosaic(width: 2, height: 2))
        #expect(await read([.png: png, .string: words]) == "image 6")
        #expect(await read([.fileURL: Data(file.absoluteString.utf8), .png: icon, .string: words]) == "image 6")
        #expect(await read([.png: Data("broken".utf8)]) == "unreadable")
        #expect(await read([.string: Data("#3E63DD".utf8)]) == "#3E63DD")
        // WHY: F1, C, F3 is how a colour card is made, so the loupe's own text must come back as a card. A login code must not.
        #expect(await read([.string: Data("234, 198, 72".utf8)]) == "#EAC648")
        #expect(await read([.string: Data("123456".utf8)]) == "123456")
        #expect(await read([.string: words, .html: Data("<img src='x'>".utf8)]) == "Hello")
        let rich = NSAttributedString(string: "Hello", attributes: [.font: NSFont.boldSystemFont(ofSize: 14)])
        #expect(await read([.string: words, .rtf: try #require(rich.rtf(from: NSRange(location: 0, length: 5)))]) == "Hello styled")
        #expect(await read([.string: words, .init("org.nspasteboard.ConcealedType"): Data()]) == "nothing")
        #expect(await read([.string: Data(" \n".utf8)]) == "nothing")
    }

    @Test func thePixelUnderThePointerStaysThereWhileZooming() throws {
        let pin = try Fixture().pin(), pixels = CGSize(width: 6, height: 4)
        pin.change { $0.zoom(by: 5, around: $0.placement.center) }; pin.perform(.turn(1)); pin.perform(.flip(horizontally: true))
        let anchor = CGPoint(x: 407, y: 409), before = pin.geometry.contentPoint(at: anchor)
        for factor in [1.1, 1.3, 0.7, 2, 0.6] {
            pin.change { $0.zoom(by: factor, around: anchor) }
            let now = pin.geometry.contentPoint(at: anchor)
            #expect(abs(now.x - before.x) < 1e-6 && abs(now.y - before.y) < 1e-6)
        }
        #expect(pin.geometry.pixel(at: anchor, in: pixels) != nil)
        pin.change { $0.zoom(by: 1000, around: anchor) }; #expect(pin.geometry.placement.zoom == 8)
        var huge = PinGeometry(content: CGSize(width: 4000, height: 2000), placement: .init(center: .zero))
        huge.zoom(by: 8, around: .zero); #expect(huge.fullSize.width * huge.fullSize.height <= PinGeometry.largestArea + 1)
        // WHY: A thumbnail shows the whole picture in small, around the point the user pressed.
        var small = PinGeometry(content: CGSize(width: 1000, height: 500), placement: .init(center: CGPoint(x: 700, y: 400)))
        small.turn(by: 1)
        let press = CGPoint(x: 600, y: 200), under = small.contentPoint(at: press), size = CGSize(width: 1000, height: 500)
        small.toggleThumbnail(at: press)
        #expect(small.frame.size == CGSize(width: 48, height: 96) && small.frame.contains(press))
        #expect(abs(small.contentPoint(at: press).x - under.x) < 1e-6 && abs(small.contentPoint(at: press).y - under.y) < 1e-6)
        let corners = [CGPoint(x: small.frame.minX, y: small.frame.minY), CGPoint(x: small.frame.maxX, y: small.frame.maxY)].map(small.contentPoint)
        #expect(abs(corners[0].x) < 1e-6 && abs(corners[0].y - 500) < 1e-6 && abs(corners[1].x - 1000) < 1e-6 && abs(corners[1].y) < 1e-6)
        #expect(small.pixel(at: CGPoint(x: small.frame.minX + 0.1, y: small.frame.minY + 0.1), in: size)?.x == 1)
        var strip = PinGeometry(content: CGSize(width: 2000, height: 40), placement: .init(center: .zero))
        strip.toggleThumbnail(at: .zero); #expect(strip.frame.size == CGSize(width: 96, height: 24), "A long strip stays large enough to grab")

        let cornerFixture = try Fixture(), boxHome = CGRect(x: 200, y: 200, width: 100, height: 80), cursor = Probe()
        cornerFixture.board.add(PinnedItem(content: .image(try Self.mosaic(width: 100, height: 80)), document: AnnotationDocument(viewport: boxHome),
                                           placement: .init(center: CGPoint(x: boxHome.midX, y: boxHome.midY))), inPlace: true)
        let box = try #require(cornerFixture.board.pins.last), boxView = PinView(pin: box, input: cursor.plainInput)
        for corner in PinCorner.allCases {
            let vertex = corner.point(on: box.geometry.frame)
            let inside = CGPoint(x: vertex.x - CGFloat(corner.x) * 5.5, y: vertex.y - CGFloat(corner.y) * 5.5)
            let outside = CGPoint(x: vertex.x - CGFloat(corner.x) * 6.5, y: vertex.y - CGFloat(corner.y) * 2)
            #expect(boxView.pointing(at: inside, []) == .resize(corner) && boxView.pointing(at: outside, []) == .arrow)
            let fixed = corner.anchor(on: box.geometry.fullFrame), ratio = box.geometry.fullSize.width / box.geometry.fullSize.height
            cursor.point = inside; boxView.mouseDown(with: try Self.mouse(.leftMouseDown))
            cursor.point = CGPoint(x: inside.x + CGFloat(corner.x) * 50, y: inside.y + CGFloat(corner.y) * 40)
            boxView.mouseDragged(with: try Self.mouse(.leftMouseDragged)); boxView.mouseUp(with: try Self.mouse(.leftMouseUp))
            let afterAnchor = corner.anchor(on: box.geometry.fullFrame)
            #expect(hypot(afterAnchor.x - fixed.x, afterAnchor.y - fixed.y) < 1e-6)
            #expect(abs(box.geometry.fullSize.width / box.geometry.fullSize.height - ratio) < 1e-6 && box.geometry.placement.zoom > 1.4)
            box.perform(.reset, at: fixed)
        }
        let topLeftHit = CGPoint(x: box.geometry.frame.minX + 2, y: box.geometry.frame.minY + 2)
        box.perform(.lock); #expect(boxView.pointing(at: topLeftHit, []) == .arrow); box.perform(.lock)
        box.perform(.thumbnail); #expect(boxView.pointing(at: CGPoint(x: box.geometry.frame.minX + 2, y: box.geometry.frame.minY + 2), []) == .arrow); box.perform(.thumbnail)
        cornerFixture.board.setClickThrough(true, for: box); #expect(boxView.pointing(at: topLeftHit, []) == .arrow); cornerFixture.board.setClickThrough(false, for: box)
        box.perform(.annotate); #expect(boxView.pointing(at: topLeftHit, []) == .arrow); box.endEditing()
    }

    @Test func turnsAndMirrorsMatchTheExportedPictureAndUndoThemselves() async throws {
        let pin = try Fixture().pin(), start = pin.geometry, base = try #require(pin.base)
        for command in [PinCommand.turn(1), .flip(horizontally: true), .turn(1), .flip(horizontally: false), .turn(-1)] {
            pin.perform(command)
            let shown = try #require(await pin.visibleImage()), frame = pin.geometry.frame
            #expect(CGSize(width: shown.width, height: shown.height) == frame.size)
            // WHY: On a turned pin this corner is the far edge of the picture, one past its last pixel.
            #expect(pin.geometry.pixel(at: frame.origin, in: CGSize(width: base.width, height: base.height)) != nil)
            for y in 0..<shown.height {
                for x in 0..<shown.width {
                    let point = CGPoint(x: frame.minX + CGFloat(x) + 0.5, y: frame.minY + CGFloat(y) + 0.5)
                    let pixel = try #require(pin.geometry.pixel(at: point, in: CGSize(width: base.width, height: base.height)))
                    #expect(PixelSample(base, x: pixel.x, y: pixel.y)?.sRGB.hexText == PixelSample(shown, x: x, y: y)?.sRGB.hexText)
                }
            }
        }
        // WHY: On a sideways pin, "horizontal" must still mean left and right as seen.
        let sideways = try Fixture().pin()
        sideways.perform(.turn(1)); let before = try #require(await sideways.visibleImage())
        sideways.perform(.flip(horizontally: true)); let after = try #require(await sideways.visibleImage())
        #expect(PixelSample(before, x: 0, y: 1)?.sRGB == PixelSample(after, x: before.width - 1, y: 1)?.sRGB)
        sideways.perform(.flip(horizontally: true))
        for _ in 0..<3 { sideways.perform(.turn(1)) }
        #expect(sideways.geometry.orientation == start.orientation)
        sideways.perform(.thumbnail, at: CGPoint(x: 401, y: 401)); sideways.perform(.thumbnail)
        #expect(sideways.geometry.frame == start.frame)
    }

    @Test func pinsComeBackFromAScreenThatWasUnplugged() async throws {
        let fixture = try Fixture()
        let first = fixture.screens[0]
        fixture.screens.append(PinScreen(frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), visible: CGRect(x: 1440, y: 25, width: 1920, height: 1055)))
        let far = try fixture.pin(at: CGPoint(x: 2800, y: 1000)), near = try fixture.pin(at: CGPoint(x: 700, y: 300))
        fixture.screens = [first]
        fixture.board.rescuePins()
        #expect(first.visible.contains(far.geometry.frame))
        #expect(near.geometry.placement.center == CGPoint(x: 700, y: 300))
        var edge = PinGeometry(content: CGSize(width: 100, height: 100), placement: .init(center: CGPoint(x: 62, y: 400)))
        #expect(edge.snap(to: [first]) == CGVector(dx: -12, dy: 0))
        edge.move(dx: 40, dy: 0)
        #expect(edge.snap(to: [first]) == .zero)
        // WHY: Edge is now at x 52...152 and y 350...450. Pins side by side touch, pins in line share an edge, and 13 points is too far.
        #expect(edge.snap(to: [], siblings: [CGRect(x: 160, y: 361, width: 50, height: 300)]) == CGVector(dx: 8, dy: 11))
        #expect(edge.snap(to: [], siblings: [CGRect(x: 45, y: 700, width: 300, height: 50)]) == CGVector(dx: -7, dy: 0))
        #expect(edge.snap(to: [], siblings: [CGRect(x: 160, y: 700, width: 50, height: 50), CGRect(x: 165, y: 363, width: 50, height: 300)]) == .zero)
        for scale in [CGFloat(2), 1] { try expectCapturesPinOverTheirOwnPixels(scale: scale) }
        try await expectMixedScaleSeamPinKeepsEveryEdgeAndFinalRow()
    }

    private func expectMixedScaleSeamPinKeepsEveryEdgeAndFinalRow() async throws {
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let leftContext = try #require(CGContext.bitmap(width: 1400, height: 1000, space: sRGB))
        leftContext.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); leftContext.fill(CGRect(x: 0, y: 0, width: 1400, height: 1000))
        leftContext.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); leftContext.fill(CGRect(x: 1380, y: 0, width: 1, height: 1000))
        leftContext.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)); leftContext.fill(CGRect(x: 0, y: 1000 - 201, width: 1400, height: 1))
        leftContext.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)); leftContext.fill(CGRect(x: 1360, y: 1000 - 340, width: 40, height: 1))
        let rightContext = try #require(CGContext.bitmap(width: 700, height: 500, space: sRGB))
        rightContext.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); rightContext.fill(CGRect(x: 0, y: 0, width: 700, height: 500))
        rightContext.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)); rightContext.fill(CGRect(x: 0, y: 500 - 101, width: 700, height: 1))

        let leftSnap = ScreenSnapshot(displayID: 1, frame: CGRect(x: 0, y: 0, width: 700, height: 500), image: try #require(leftContext.makeImage()))
        let rightSnap = ScreenSnapshot(displayID: 2, frame: CGRect(x: 700, y: 0, width: 700, height: 500), image: try #require(rightContext.makeImage()))
        let selection = CGRect(x: 675.5, y: 80.5, width: 144.5, height: 89.5)
        let crop = try #require(ScreenCrop(selection, on: [leftSnap, rightSnap])), cropped = try #require(await crop.image())
        #expect(cropped.width == 289 && cropped.height == 179 && crop.frame == selection)
        #expect(try #require(PixelSample(cropped, x: 33, y: 178)).sRGB.bytes == (0, 255, 0))

        let fixture = try Fixture()
        fixture.screens = [PinScreen(frame: leftSnap.frame, visible: leftSnap.frame, scale: 2), PinScreen(frame: rightSnap.frame, visible: rightSnap.frame, scale: 1)]
        fixture.board.add(PinnedItem(content: .image(cropped), document: AnnotationDocument(viewport: crop.frame),
                                     placement: .init(center: CGPoint(x: crop.frame.midX, y: crop.frame.midY))), inPlace: true)
        let pin = try #require(fixture.board.pins.last)
        #expect(pin.geometry.placement.center.x > 700 && fixture.board.scale(for: pin) == 2 && pin.contentScale == 2)
        let panel = PinPanel(pin: pin, input: Probe(onTop: false).plainInput) {}
        defer { panel.dismiss() }
        panel.reflect()
        let outer = PopoverPlacement.topLeftRect(fromAppKit: panel.frame, mainScreenHeight: PinScreen.mainHeight)
        let shown = panel.view.card.offsetBy(dx: outer.minX, dy: outer.minY)
        #expect(outer == outer.integral && shown == selection)

        func render() throws -> (CGImage, CGFloat) {
            let snap = try #require(panel.bitmapImageRep())
            panel.view.cacheDisplay(in: panel.view.bounds, to: snap)
            return (try #require(snap.cgImage), CGFloat(snap.pixelsWide) / panel.view.bounds.width)
        }
        var (snapshot, repScale) = try render()
        #expect(repScale == 2)
        func globalSample(_ gx: CGFloat, _ gy: CGFloat, in cg: CGImage = snapshot) throws -> InkColor {
            let px = Int(((gx - outer.minX) * repScale).rounded(.down)), py = Int(((gy - outer.minY) * repScale).rounded(.down))
            return try #require(PixelSample(cg, x: px, y: py)).sRGB
        }
        let red = try globalSample(690.0, 105.0), redNext = try globalSample(690.5, 105.0)
        let blue = try globalSample(695.0, 100.0), blueNext = try globalSample(695.0, 100.5)
        let green = try globalSample(692.0, 169.5), aboveGreen = try globalSample(692.0, 169.0)
        #expect(red.red > 0.85 && red.green < 0.25 && red.blue < 0.25 && redNext.green > 0.85)
        #expect(blue.blue > 0.85 && blue.red < 0.25 && blue.green < 0.25 && blueNext.red > 0.85)
        #expect(green.green > 0.85 && green.red < 0.25 && green.blue < 0.25 && aboveGreen.red > 0.85)

        let idleRim = try globalSample(selection.minX - 0.25, selection.midY)
        panel.view.isActive = true; (snapshot, _) = try render()
        let activeRim = try globalSample(selection.minX - 0.25, selection.midY)
        #expect(panel.hasShadow && idleRim == activeRim && idleRim.blue < 0.05 && idleRim.alpha > 0.20 && idleRim.alpha < 0.28)
        #expect(try panel.handle(Self.key(11)) && pin.isFlushRim)
        panel.reflect(); #expect(!panel.hasShadow)
        let flushOuter = PopoverPlacement.topLeftRect(fromAppKit: panel.frame, mainScreenHeight: PinScreen.mainHeight)
        #expect(flushOuter == outer && panel.view.card.offsetBy(dx: flushOuter.minX, dy: flushOuter.minY) == selection)
        (snapshot, _) = try render()
        let flushRim = try globalSample(selection.minX - 0.25, selection.midY), flushGreen = try globalSample(692.0, 169.5)
        #expect(flushRim.blue < 0.05 && flushRim.alpha > 0.14 && flushRim.alpha < idleRim.alpha && flushGreen.green > 0.85)
        let flushMenu = PinMenu.make(for: pin, at: .zero), flushIdx = try #require(flushMenu.items.firstIndex { $0.keyEquivalent == "b" })
        #expect(flushMenu.items[flushIdx].state == .on)
        flushMenu.performActionForItem(at: flushIdx); panel.reflect(); #expect(!pin.isFlushRim && panel.hasShadow)
        pin.perform(.annotate); panel.reflect()
        #expect(try !panel.handle(Self.key(11)) && !pin.isFlushRim)
        (snapshot, _) = try render()
        let editInner = try globalSample(selection.minX - 0.25, selection.midY), editOuter = try globalSample(selection.minX - 0.75, selection.midY)
        #expect(editInner.red > 0.85 && editInner.blue > 0.85 && editOuter.red < 0.08 && editOuter.alpha > 0.45)
        pin.endEditing(); panel.reflect()

        for scale in [CGFloat(1), 2] {
            let step = 1 / scale
            var checked = 0
            for x in [0, 1, 2, 5].map({ CGFloat($0) * step }) {
                for y in [0, 1, 3].map({ CGFloat($0) * step }) {
                    for w in [48, 49, 61].map({ CGFloat($0) * step }) where w >= 24 {
                        for h in [48, 49, 61].map({ CGFloat($0) * step }) where h >= 24 {
                            let rect = CGRect(x: 100 + x, y: 80 + y, width: w, height: h), mapped = PinGeometry.window(for: rect, scale: scale)
                            #expect(mapped.frame == mapped.frame.integral && mapped.insets.card(in: mapped.frame) == rect)
                            checked += 1
                        }
                    }
                }
            }
            #expect(checked > 0)
        }
    }

    private func expectCapturesPinOverTheirOwnPixels(scale: CGFloat) throws {
        let fixture = try Fixture(), board = try #require(fixture.board), image = try Self.mosaic()
        fixture.screens.append(PinScreen(frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), visible: CGRect(x: 1440, y: 25, width: 1920, height: 1055), scale: scale))
        func capture(_ home: CGRect, inPlace: Bool = true) throws -> (PinModel, FakeSurface) {
            board.add(PinnedItem(content: .image(image), document: AnnotationDocument(viewport: home), placement: .init(center: CGPoint(x: home.midX, y: home.midY))), inPlace: inPlace)
            return (try #require(board.pins.last), try #require(fixture.surfaces.last))
        }
        // WHY: An odd number of pixels, starting between two points, on the display that is not the main one.
        let step = 1 / scale, home = CGRect(x: 1500 + step, y: 2, width: 60, height: 20 + step), (pin, surface) = try capture(home)
        #expect(pin.geometry.frame == home && !surface.tookKeys, "It stays put and leaves the keyboard to the app below")
        let probe = Probe(onTop: false), panel = PinPanel(pin: pin, input: probe.plainInput) {}
        defer { panel.dismiss() }
        func shown() -> CGRect {
            let window = PopoverPlacement.topLeftRect(fromAppKit: panel.frame, mainScreenHeight: PinScreen.mainHeight)
            #expect(window == window.integral); return panel.view.card.offsetBy(dx: window.minX, dy: window.minY)
        }
        panel.reflect()
        #expect(shown() == home && panel.level.rawValue == 26 && panel.allowsToolTipsWhenApplicationIsInactive)
        pin.perform(.nudge(dx: 1, dy: 1)); panel.reflect(); #expect(shown() == home.offsetBy(dx: step, dy: step))
        board.setClickThrough(true, for: pin); panel.reflect()
        #expect(panel.level == .floating, "A pin that ignores the mouse must not cover the menu bar")
        board.setClickThrough(false, for: pin); board.rescuePins()
        #expect(pin.geometry.frame == home.offsetBy(dx: step, dy: step), "A changed Dock must not push it away")
        #expect(try capture(CGRect(x: 1500, y: 2, width: 60, height: 20), inPlace: false).0.geometry.frame.minY == 25)
        #expect(try capture(CGRect(x: 9000, y: 2, width: 60, height: 20)).0.geometry.frame.maxX == 3360, "No screen shows this place any more")

        // WHY: Only Shift snaps, and never to a pin the user cannot see.
        board.closeAll()
        let (still, stillSurface) = try capture(CGRect(x: 1600, y: 300, width: 100, height: 100)), (moving, _) = try capture(CGRect(x: 1800, y: 500, width: 100, height: 100))
        let view = PinView(pin: moving, input: probe.plainInput)
        func drag(_ flags: NSEvent.ModifierFlags) throws -> CGPoint {
            probe.point = CGPoint(x: moving.geometry.frame.midX, y: moving.geometry.frame.midY)
            let start = probe.point
            view.mouseDown(with: try Self.mouse(.leftMouseDown, flags))
            probe.point = CGPoint(x: start.x + 1709 - moving.geometry.frame.minX, y: start.y + 306 - moving.geometry.frame.minY)
            view.mouseDragged(with: try Self.mouse(.leftMouseDragged, flags)); view.mouseUp(with: try Self.mouse(.leftMouseUp, flags))
            return moving.geometry.frame.origin
        }
        #expect(try drag([]) == CGPoint(x: 1709, y: 306))
        moving.change { $0.move(dx: 100, dy: 100) }; #expect(try drag(.shift) == CGPoint(x: still.geometry.frame.maxX, y: still.geometry.frame.minY))
        stillSurface.conceal()
        moving.change { $0.move(dx: 100, dy: 100) }; #expect(try drag(.shift) == CGPoint(x: 1709, y: 306))
    }

    private static func mouse(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags = [], clicks: Int = 1) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                        eventNumber: 0, clickCount: clicks, pressure: 1))
    }

    @Test func aPassingScrollNeverZooms() {
        func wheel(_ delta: CGFloat, precise: Bool = false, inverted: Bool = false, coasting: Bool = false, _ flags: NSEvent.ModifierFlags = []) -> PinWheel {
            .decide(delta: delta, isPrecise: precise, isInverted: inverted, isCoasting: coasting, flags: flags)
        }
        #expect(wheel(-30, precise: true, coasting: true) == .ignore && wheel(1, .option) == .ignore && wheel(0) == .ignore)
        #expect(wheel(1) == .zoom(1.1) && wheel(-1, inverted: true) == .zoom(1.1))
        #expect(wheel(-1, .command) == .opacity(-0.05) && wheel(-1, .control) == .opacity(-0.05))
    }

    @Test func clickThroughPinsCanAlwaysBeReachedAgain() throws {
        let fixture = try Fixture(), board = try #require(fixture.board), below = try fixture.pin(), above = try fixture.pin()
        #expect(board.windowIDs.count == 2 && fixture.changes == 2)
        board.toggleClickThrough(at: CGPoint(x: 400, y: 400))
        #expect(above.passesClicksThrough && !below.passesClicksThrough && board.hasClickThroughPins && fixture.changes == 3)
        board.toggleClickThrough(at: CGPoint(x: 400, y: 400)); #expect(!board.hasClickThroughPins)
        for pin in [below, above] { board.setClickThrough(true, for: pin) }
        board.toggleClickThrough(at: CGPoint(x: 5, y: 5)); #expect(!board.hasClickThroughPins)
        board.setClickThrough(true, for: below); board.makeAllClickable(); #expect(!board.hasClickThroughPins)
        // WHY: A pin over the menu bar is drawn in front of every other pin, even of one that was pinned later.
        for (pin, y) in [(below, CGFloat(25)), (above, 27.5)] { pin.change { $0.placement.center.y = y } }
        board.toggleClickThrough(at: CGPoint(x: 400, y: 26)); #expect(below.passesClicksThrough && !above.passesClicksThrough)
        board.makeAllClickable(); let changes = fixture.changes; board.toggleVisibility()
        #expect(board.areHidden && !board.isEmpty && board.windowIDs.isEmpty && fixture.changes == changes + 1)
        board.toggleVisibility(); #expect(!board.areHidden && board.windowIDs.count == 2)
    }

    @Test func closingIsUndoneByTheNextPressUnlessSomethingNewWasCopied() async throws {
        let fixture = try Fixture(), board = try #require(fixture.board), point = CGPoint(x: 300, y: 300)
        func press() async -> Bool { await board.pinClipboard(at: point) }
        #expect(await !press())
        fixture.copy("first"); #expect(await press())
        let first = try #require(board.pins.last)
        #expect(await press()); #expect(board.pins.count == 1)
        first.perform(.zoomIn); first.perform(.escape); #expect(board.isEmpty)
        #expect(await press()); #expect(board.pins.last === first && first.geometry.placement.zoom == 1.25)
        first.perform(.close); fixture.copy("second"); #expect(await press())
        let second = try #require(board.pins.last)
        #expect(second !== first && board.pins.count == 1)
        #expect(await press()); #expect(board.pins.map(\.id) == [second.id, first.id])
        for pin in board.pins { pin.perform(.destroy) }
        #expect(await press()); #expect(![first.id, second.id].contains(try #require(board.pins.last).id))
        fixture.paste.clearContents(); fixture.paste.setData(Data("broken".utf8), forType: .png)
        #expect(await press()); #expect(fixture.warnings == 1 && board.pins.count == 1)
    }

    @Test func readingShowsEveryStateAndOnlyTranslateReachesAnEngine() async throws {
        let fixture = try Fixture(), pin = try fixture.pin(), text = fixture.text
        let line = RecognizedLine(text: "Hello there", box: CGRect(x: 0, y: 0, width: 5, height: 2))
        text.read = { _ in [] }; pin.perform(.selectText); #expect(pin.reading == .reading(isSlow: false))
        await waitUntil { pin.reading == .empty }; #expect(pin.reading == .empty)
        text.read = { _ in throw CocoaError(.fileReadCorruptFile) }; pin.perform(.selectText)
        await waitUntil { pin.reading == .failed(UIStrings.Image.readFailed) }; #expect(pin.reading == .failed(UIStrings.Image.readFailed))
        text.read = { _ in try await Task.sleep(for: .seconds(30)); return [] }; pin.retry()
        await waitUntil { pin.reading == .reading(isSlow: true) }; #expect(pin.reading == .reading(isSlow: true))
        pin.perform(.escape); #expect(pin.reading == .none && !fixture.board.isEmpty)
        text.read = { _ in [line] }; pin.perform(.selectText)
        await waitUntil { pin.reading == .text }; pin.perform(.copy)
        #expect(fixture.paste.string(forType: .string) == "Hello there" && text.documents == 0 && fixture.world.requests.withLock { $0.isEmpty })
        pin.perform(.translate); await waitUntil { pin.reading == .translated }
        #expect(pin.reading == .translated && pin.translatedImage != nil && text.documents == 1 && !fixture.world.requests.withLock { $0.isEmpty })
        pin.perform(.turn(1)); #expect(pin.reading == .none && pin.translatedImage == nil)
    }

    // WHY: The string behind a card is not a picture of it. Copying it would hand out the words the cover hides.
    @Test(arguments: [AnnotationNode.Redaction.solidMask, .blur(radius: 8)])
    func aCoveredTextCardIsCopiedOnlyAsAPicture(_ redaction: AnnotationNode.Redaction) async throws {
        let fixture = try Fixture(), paste = fixture.paste
        func titles(_ pin: PinModel) -> [String] { PinMenu.make(for: pin, at: .zero).items.map(\.title) }
        fixture.copy("SYNTHETIC CARD 582731")
        #expect(await fixture.board.pinClipboard(at: CGPoint(x: 400, y: 400)))
        let pin = try #require(fixture.board.pins.last)
        fixture.copy("CONTROL")
        pin.perform(.copy)
        #expect(paste.string(forType: .string) == "SYNTHETIC CARD 582731" && titles(pin).contains("Copy Text"))
        pin.perform(.annotate)
        // WHY: The cover is still being dragged when the first copy arrives. The second one comes after editing ended.
        try #require(fixture.editors.last).dragged = AnnotationNode(shape: .redact(.rect(pin.home), redaction),
                                                                    style: AnnotationStyle(color: Theme.Ink.standard, lineWidth: 1))
        for _ in 0..<2 {
            fixture.copy("CONTROL")
            await pin.perform(.copy)?.value
            await waitUntil { paste.data(forType: .png) != nil }
            let png = try #require(paste.data(forType: .png)), copied = try #require(await PinClipboard.decode(png))
            #expect(paste.string(forType: .string) == nil && PixelSample(copied, x: copied.width / 2, y: copied.height / 2)?.sRGB.hexText == "#000000")
            pin.endEditing()
        }
        #expect(!titles(pin).contains("Copy Text"))
        pin.perform(.annotate)
        try #require(fixture.editors.last).onOutput?(.copy)
        #expect(!pin.isEditing, "The check mark finishes the annotation")
    }

    @Test func copyAllIgnoresTheSelectionAndTheOriginalCopiesItself() async throws {
        let lines = [RecognizedLine(text: "PUBLIC", box: CGRect(x: 0, y: 0, width: 3, height: 1)),
                     RecognizedLine(text: "OPEN", box: CGRect(x: 0, y: 3, width: 3, height: 1))]
        let fixture = try Fixture(reader: CountedImageReader(lines)), pin = try fixture.pin(), paste = fixture.paste
        fixture.text.read = { _ in lines }; pin.perform(.selectText); await waitUntil { pin.reading == .text }
        pin.selectedText = { "PUBLIC" }; pin.perform(.copy); #expect(paste.string(forType: .string) == "PUBLIC")
        pin.perform(.copyAll); #expect(paste.string(forType: .string)?.contains("PUBLIC") == true && paste.string(forType: .string)?.contains("OPEN") == true)
        pin.selectedText = { "" }; pin.perform(.translate); await waitUntil { pin.reading == .translated }
        pin.perform(.copy); #expect(paste.string(forType: .string)?.contains("apple/zh-Hans") == true)
        pin.showsOriginal = true; pin.perform(.copy)
        let original = try #require(paste.string(forType: .string))
        #expect(original.contains("PUBLIC") && original.contains("OPEN") && !original.contains("apple/"))
    }

    @Test func aSlowPictureNeverReplacesANewerCopy() async throws {
        let fixture = try Fixture(), pin = try fixture.pin(), task = pin.perform(.copyImage)
        fixture.copy("newer"); await task?.value; try await Task.sleep(for: .milliseconds(60))
        #expect(fixture.paste.string(forType: .string) == "newer" && fixture.paste.data(forType: .png) == nil)
        // WHY: The older picture is finished last. It must neither win nor cancel the newer one.
        let clipboard = ImageClipboard(fixture.paste), older = clipboard.claim(), newer = clipboard.claim()
        var results: [ImageClipboard.Result] = []
        let second = clipboard.copy(try Self.mosaic(width: 2, height: 2), claim: newer) { results.append($0) }
        await clipboard.copy(try Self.mosaic(), claim: older) { results.append($0) }.value; await second.value
        #expect(results.contains(.copied) && results.contains(.superseded))
        let png = try #require(fixture.paste.data(forType: .png))
        #expect(await PinClipboard.decode(png)?.width == 2)
    }

    @Test(arguments: [AnnotationNode.Redaction.solidMask, .mosaic(block: 8), .blur(radius: 8)]) func escapeLeavesOneLevelAndMaskedPixelsNeverLeaveThePin(cover: AnnotationNode.Redaction) async throws {
        let lines = [RecognizedLine(text: "secret", box: CGRect(x: 1, y: 0, width: 4, height: 2)),
                     RecognizedLine(text: "shown", box: CGRect(x: 0, y: 5, width: 3, height: 1))]
        let fixture = try Fixture(reader: CountedImageReader(lines)), pin = try fixture.pin()
        pin.perform(.turn(1)); pin.perform(.annotate)
        let editor = try #require(fixture.editors.last)
        #expect(pin.isEditing && pin.geometry.orientation.isIdentity)
        var document = editor.history.current
        document.nodes = [AnnotationNode(shape: .redact(.rect(CGRect(x: 100, y: 100, width: 3, height: 4)), cover),
                                         style: AnnotationStyle(color: Theme.Ink.standard, lineWidth: 1))]
        editor.apply(document); editor.levels = 2
        for left in [1, 0] { pin.perform(.escape); #expect(editor.levels == left && pin.isEditing) }
        pin.perform(.escape)
        #expect(!pin.isEditing && editor.commits > 0 && pin.geometry.placement.quarterTurns == 1 && !fixture.board.isEmpty && pin.sampledImage == nil)
        var read: CGImage?
        // WHY: The mask turns with the pin. A word that only sticks out from under it must not come back as text.
        fixture.text.read = { read = $0; return lines }; pin.perform(.selectText); await waitUntil { pin.reading == .text }
        #expect(pin.pieces.map(\.text) == ["shown"])
        pin.perform(.translate); await waitUntil { pin.reading == .translated }
        #expect(fixture.world.requests.withLock { $0.map(\.text) } == ["shown"] && pin.translation?.originalText == "shown")
        let seen = try #require(read)
        #expect(PixelSample(seen, x: 0, y: 0)?.sRGB.hexText == "#000000" && PixelSample(seen, x: 0, y: 5)?.sRGB.hexText != "#000000")
        pin.perform(.annotate); #expect(fixture.editors.count == 1)
        fixture.board.commitEditing(); pin.perform(.close); #expect(fixture.board.isEmpty)
    }

    @Test func aSampledColorBecomesACardUnderThePointer() throws {
        let fixture = try Fixture()
        fixture.board.pinColor(InkColor(hex: 0x3E63DD), at: CGPoint(x: 700, y: 400))
        let pin = try #require(fixture.board.pins.last)
        guard case .color(let color) = pin.artwork.content else { Issue.record("Not a colour card"); return }
        #expect(color.hexText == "#3E63DD" && pin.geometry.frame.contains(CGPoint(x: 700, y: 400)) && pin.home.width > 20)
        let panel = PinPanel(pin: pin, input: PinInput(pointer: { .zero }, flags: { [] }, isOnTop: { _ in false }, warp: { _ in })) {}
        defer { panel.dismiss() }
        panel.reflect()
        let card = panel.view.card
        func sample(_ y: CGFloat) throws -> InkColor {
            let snap = try #require(panel.bitmapImageRep())
            let scale = CGFloat(snap.pixelsWide) / panel.view.bounds.width
            panel.view.cacheDisplay(in: panel.view.bounds, to: snap)
            let cg = try #require(snap.cgImage)
            return try #require(PixelSample(cg, x: Int((card.midX * scale).rounded(.down)), y: Int((y * scale).rounded(.down)))).sRGB
        }
        let topSpec = try sample(card.minY + 0.25), mid = try sample(card.minY + 20), botSpec = try sample(card.maxY - 0.25)
        #expect(topSpec.red > botSpec.red + 0.05 && botSpec.red > mid.red)
        pin.perform(.flushRim); panel.reflect()
        let flushTop = try sample(card.minY + 0.25)
        #expect(abs(flushTop.red - mid.red) < 0.02)
    }

    @Test func keysFollowTheTableAndColorCopyNeedsTheLoupe() {
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], lens: Bool = false) -> PinCommand? {
            PinCommand.decide(keyCode: code, flags: flags, isMagnifying: lens)
        }
        #expect([key(53), key(53, .shift), key(13, .command), key(49), key(11), key(37)] == [.escape, .destroy, .close, .annotate, .flushRim, .lock])
        #expect([key(18), key(19), key(20), key(21)] == [.turn(1), .turn(-1), .flip(horizontally: true), .flip(horizontally: false)])
        #expect([key(8, .command), key(1, .command), key(1, [.command, .shift]), key(29, .command)] == [.copy, .save, .quickSave, .reset])
        #expect([key(24, .command), key(27, .command), key(24), key(27)] == [.fade(0.05), .fade(-0.05), .zoomIn, .zoomOut])
        #expect([key(13), key(0), key(1), key(2)] == [nil, nil, nil, nil], "A letter typed over a pin never moves it")
        #expect([key(126), key(123), key(125, .shift), key(124, .shift)] == [.nudge(dx: 0, dy: -1), .nudge(dx: -1, dy: 0), .nudge(dx: 0, dy: 10), .nudge(dx: 10, dy: 0)])
        #expect(key(2, .option, lens: true) == .movePointer(dx: 1, dy: 0) && key(2, .option) == nil)
        #expect(key(8) == nil && key(8, .option) == nil && key(8, .option, lens: true) == .copyColor)
        #expect(key(11, lens: true) == nil && key(37, lens: true) == nil && !PinCommand.lock.repeats && !PinCommand.flushRim.repeats)
    }

    private static func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                      characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
    }

    // WHY: The panel is never shown here, so it is never key. That is the state of a pin the user only points at.
    @Test func optionShowsTheLoupeOverAPinThatHasNoKeyboard() async throws {
        let fixture = try Fixture(), pin = try fixture.pin(), format = PinLensPanel.format
        defer { PinLensPanel.format = format }
        PinLensPanel.format = .rgb
        let probe = Probe(CGPoint(x: pin.geometry.frame.minX + 2.25, y: pin.geometry.frame.minY + 1.25)), panel = PinPanel(pin: pin, input: probe.input) {}
        panel.reflect(); #expect(!panel.isKeyWindow && panel.lensText == nil)
        panel.flagsChanged(.option); #expect(panel.lensText == "80, 60, 255")
        for flags in [NSEvent.ModifierFlags.option.union(.shift), .option] { panel.flagsChanged(flags) }
        #expect(PinLensPanel.format == .hex)
        panel.updateLens(.option); #expect(panel.lensText == "#503CFF")
        #expect(try panel.handle(Self.key(8, .option)) && fixture.paste.string(forType: .string) == "#503CFF" && !fixture.board.isEmpty)
        #expect(try panel.handle(Self.key(2, .option)) && probe.warps.count == 1 && probe.warps[0].y == probe.point.y && probe.warps[0].x > probe.point.x)
        panel.pointerMoved(.option); probe.onTop = false; panel.updateLens(.option)
        #expect(panel.lensText == nil, "A pin under another one stays quiet")
        probe.onTop = true; probe.point = CGPoint(x: 5, y: 5); panel.updateLens(.option); #expect(panel.lensText == nil)

        // WHY: With a tool in hand the colour goes to the pen, and what the user copied before stays on the clipboard.
        probe.point = CGPoint(x: pin.geometry.frame.minX + 0.25, y: pin.geometry.frame.minY + 0.25)
        pin.perform(.annotate)
        let editor = try #require(fixture.editors.last)
        fixture.copy("kept"); editor.levels = 1; panel.updateLens(.option)
        #expect(try panel.handle(Self.key(8, .option)) && editor.pen?.hexText == "#0000FF" && fixture.paste.string(forType: .string) == "kept")
        editor.levels = 2; panel.updateLens(.option); #expect(panel.lensText == nil, "Option types a letter while a note is open")
        editor.levels = 0; panel.updateLens(.option)
        #expect(try panel.handle(Self.key(8, .option)) && fixture.paste.string(forType: .string) == "#0000FF")
        panel.flagsChanged([]); pin.endEditing(); pin.perform(.zoomIn); panel.reflect()
        #expect(try panel.handle(Self.key(37)) && pin.isLocked)
        let lockedGeo = pin.geometry
        panel.reflect(); #expect(panel.view.note == PinView.lockedText)
        for blocked in [PinCommand.zoomIn, .zoomOut, .fade(-0.2), .reset, .turn(1), .flip(horizontally: true), .nudge(dx: 4, dy: 4), .thumbnail] {
            pin.perform(blocked)
        }
        pin.setOpacity(0.5); #expect(pin.geometry == lockedGeo && !fixture.board.isEmpty)
        probe.point = CGPoint(x: pin.geometry.frame.minX + 0.25, y: pin.geometry.frame.minY + 0.25)
        panel.updateLens(.option); fixture.copy("clear")
        let copiedWhileLocked = try panel.handle(Self.key(8, .option))
        #expect(panel.lensText == "#0000FF" && copiedWhileLocked && fixture.paste.string(forType: .string) == "#0000FF")
        panel.flagsChanged([])
        let menu = PinMenu.make(for: pin, at: probe.point), lockIdx = try #require(menu.items.firstIndex { $0.keyEquivalent == "l" })
        #expect(menu.items[lockIdx].state == .on && menu.items.first { $0.keyEquivalent == "1" }?.isEnabled == false)
        #expect(menu.items.first { $0.keyEquivalent == "s" }?.isEnabled == true && menu.items.first { $0.keyEquivalent == "w" }?.isEnabled == true)
        await pin.perform(.copyImage)?.value
        fixture.text.read = { _ in [RecognizedLine(text: "Live", box: CGRect(x: 0, y: 0, width: 3, height: 1))] }
        pin.perform(.selectText); await waitUntil { pin.reading == .text }
        pin.perform(.escape); #expect(pin.reading == .none && !fixture.board.isEmpty)
        pin.perform(.escape); #expect(!fixture.board.isEmpty)
        menu.performActionForItem(at: lockIdx); panel.reflect(); #expect(!pin.isLocked && panel.view.note == nil)
        pin.perform(.lock); pin.perform(.close); #expect(fixture.board.isEmpty)
        #expect(await fixture.board.pinClipboard(at: probe.point))
        pin.perform(.destroy); #expect(fixture.board.isEmpty)
        panel.dismiss()
    }

    @Test func onlyALoneShiftSwitchesTheFormat() {
        func taps(_ steps: [NSEvent.ModifierFlags?], from start: NSEvent.ModifierFlags = .option) -> Bool {
            var shift = LoneShift(start)
            return steps.map { step in if let step { return shift.change(step) }; shift.interrupt(); return false }.contains(true)
        }
        let held: NSEvent.ModifierFlags = [.option, .shift]
        #expect(taps([held, .option]) && !taps([held, nil, .option]) && !taps([held]))
        #expect(!taps([held, held.union(.command), .option]) && !taps([.option], from: held))
    }

    private static let lines = [RecognizedLine(text: "Hello world", box: CGRect(x: 20, y: 20, width: 110, height: 20),
                                               segments: [.init(range: 0..<5, box: CGRect(x: 20, y: 20, width: 50, height: 20)),
                                                          .init(range: 6..<11, box: CGRect(x: 78, y: 20, width: 52, height: 20))]),
                                RecognizedLine(text: "Second", box: CGRect(x: 20, y: 60, width: 60, height: 20))]

    private func wordPin(_ fixture: Fixture, zoom: CGFloat = 1, ambient: Bool = true) throws -> PinModel {
        let image = try Self.mosaic(width: 200, height: 100), home = CGRect(x: 100, y: 100, width: 200, height: 100)
        fixture.board.add(PinnedItem(content: .image(image), document: AnnotationDocument(viewport: home), placement: .init(center: CGPoint(x: 500, y: 400)),
                                     ambientText: ambient ? LiveText.map(Self.lines, size: home.size) : nil))
        let pin = try #require(fixture.board.pins.last)
        pin.change { $0.zoom(by: zoom, around: $0.placement.center) }
        return pin
    }

    private func screen(_ x: CGFloat, _ y: CGFloat, on pin: PinModel) -> CGPoint {
        let point = CGPoint(x: x, y: y).applying(pin.geometry.contentToFull), frame = pin.geometry.fullFrame
        return CGPoint(x: frame.minX + point.x, y: frame.minY + point.y)
    }

    @Test(arguments: [[], [PinCommand.turn(1)], [.turn(-1), .flip(horizontally: true)], [.flip(horizontally: true)], [.turn(1), .turn(1), .flip(horizontally: false)]])
    func wordsAreSelectedRightOnATurnedPin(_ commands: [PinCommand]) throws {
        let fixture = try Fixture(), pin = try wordPin(fixture, zoom: 1.5), words = pin.words, probe = Probe(onTop: false)
        let view = PinView(pin: pin, input: probe.plainInput)
        func doubleClick(_ x: CGFloat, _ y: CGFloat, _ flags: NSEvent.ModifierFlags = []) throws {
            probe.point = screen(x, y, on: pin)
            for clicks in 1...2 {
                view.mouseDown(with: try Self.mouse(.leftMouseDown, flags, clicks: clicks))
                view.mouseUp(with: try Self.mouse(.leftMouseUp, flags, clicks: clicks))
            }
        }
        for command in commands { pin.perform(command) }
        let start = screen(22, 30, on: pin), end = screen(128, 30, on: pin), blank = screen(180, 90, on: pin)
        #expect(view.pointing(at: start, []) == .words && view.pointing(at: start, .command) == .move && view.pointing(at: blank, []) == .arrow)
        #expect(!words.press(at: start, flags: .command) && !words.press(at: blank, flags: []))
        #expect(words.press(at: start, flags: []))
        words.drag(to: CGPoint(x: start.x + 2, y: start.y)); #expect(words.selection == nil)
        words.drag(to: end)
        #expect(words.isSelecting && words.release(at: end) && words.selectedText == "Hello world")
        let marked = try #require(words.rects(in: pin.geometry.fullFrame).first)
        #expect(marked.insetBy(dx: -1, dy: -1).contains(start) && marked.insetBy(dx: -4, dy: -4).contains(end))
        pin.perform(.copy); #expect(fixture.paste.string(forType: .string) == "Hello world" && !fixture.board.isEmpty)
        pin.translateWords(); #expect(fixture.translated.map(\.text) == ["Hello world"] && fixture.text.documents == 0)
        // WHY: With words selected, the second half of a double-click takes the word. It must never close the pin.
        #expect(words.press(at: start, flags: []) && words.release(at: start) && words.selectedText == "Hello")
        pin.perform(.turn(1)); #expect(words.selectedText == "Hello", "Turning keeps the words selected")
        pin.perform(.selectAll); #expect(words.selectedText == "Hello world\nSecond")
        pin.perform(.escape); #expect(words.selection == nil && !fixture.board.isEmpty)
        #expect(words.press(at: screen(22, 30, on: pin), flags: []) && !words.release(at: start), "Without a selection a single click selects nothing")
        // WHY: Just above the letters still counts as the word, exactly as the text cursor promises.
        try doubleClick(100, 19); #expect(words.selectedText == "world" && !fixture.board.isEmpty)
        if commands.isEmpty {
            let lockedWord = screen(22, 30, on: pin), lockedBlank = screen(180, 90, on: pin)
            pin.perform(.lock); let locked = pin.geometry
            #expect(view.pointing(at: lockedWord, []) == .words && view.pointing(at: lockedWord, .command) == .arrow)
            probe.point = lockedBlank; view.mouseDown(with: try Self.mouse(.leftMouseDown))
            probe.point = CGPoint(x: lockedBlank.x + 30, y: lockedBlank.y + 20)
            view.mouseDragged(with: try Self.mouse(.leftMouseDragged)); view.mouseUp(with: try Self.mouse(.leftMouseUp))
            probe.point = CGPoint(x: pin.geometry.frame.maxX - 2, y: pin.geometry.frame.maxY - 2)
            view.mouseDown(with: try Self.mouse(.leftMouseDown))
            probe.point = CGPoint(x: probe.point.x + 40, y: probe.point.y + 40)
            view.mouseDragged(with: try Self.mouse(.leftMouseDragged)); view.mouseUp(with: try Self.mouse(.leftMouseUp))
            if let middle = CGEvent(mouseEventSource: nil, mouseType: .otherMouseDown, mouseCursorPosition: .zero, mouseButton: .center).flatMap(NSEvent.init(cgEvent:)) {
                view.otherMouseDown(with: middle)
            }
            if let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 2, wheel2: 0, wheel3: 0).flatMap(NSEvent.init(cgEvent:)) {
                view.scrollWheel(with: wheel)
            }
            try doubleClick(180, 90, .shift); try doubleClick(180, 90)
            #expect(pin.geometry == locked && !fixture.board.isEmpty && view.note == PinView.lockedText)
            words.clear(); try doubleClick(22, 30); fixture.copy("none"); pin.perform(.copy)
            #expect(words.selectedText == "Hello" && fixture.paste.string(forType: .string) == "Hello")
            pin.perform(.escape); #expect(words.selection == nil && !fixture.board.isEmpty)
            pin.perform(.lock)

            // WHY: Pressing L mid-move or mid-corner-drag must freeze the pin at once (keeping word drags), and corner-drag must preserve B/L flags.
            let r4Home = CGRect(x: 150, y: 160, width: 100, height: 80)
            fixture.board.add(PinnedItem(content: .image(try Self.mosaic(width: 100, height: 80)), document: AnnotationDocument(viewport: r4Home),
                                         placement: .init(center: CGPoint(x: 200, y: 200))), inPlace: true)
            let r4Pin = try #require(fixture.board.pins.last), r4Probe = Probe(onTop: false)
            let r4Panel = PinPanel(pin: r4Pin, input: r4Probe.plainInput) {}
            defer { r4Panel.dismiss() }
            r4Panel.reflect()
            r4Probe.point = CGPoint(x: 200, y: 200); r4Panel.view.mouseDown(with: try Self.mouse(.leftMouseDown))
            r4Probe.point = CGPoint(x: 210, y: 208); r4Panel.view.mouseDragged(with: try Self.mouse(.leftMouseDragged))
            #expect(r4Pin.geometry.placement.center == CGPoint(x: 210, y: 208))
            #expect(try r4Panel.handle(Self.key(37)) && r4Pin.isLocked); r4Panel.reflect()
            r4Probe.point = CGPoint(x: 230, y: 224); r4Panel.view.mouseDragged(with: try Self.mouse(.leftMouseDragged))
            r4Panel.view.mouseUp(with: try Self.mouse(.leftMouseUp))
            #expect(r4Pin.geometry.placement.center == CGPoint(x: 210, y: 208) && r4Pin.isLocked)

            r4Pin.perform(.lock); r4Pin.change { $0.placement.center = CGPoint(x: 200, y: 200) }; r4Panel.reflect()
            r4Probe.point = CGPoint(x: 248, y: 238); r4Panel.view.mouseDown(with: try Self.mouse(.leftMouseDown))
            r4Probe.point = CGPoint(x: 258, y: 246); r4Panel.view.mouseDragged(with: try Self.mouse(.leftMouseDragged))
            let lockedZoom = r4Pin.geometry.placement.zoom, lockedCenter = r4Pin.geometry.placement.center
            #expect(try lockedZoom > 1.05 && r4Panel.handle(Self.key(37)) && r4Pin.isLocked); r4Panel.reflect()
            r4Probe.point = CGPoint(x: 278, y: 262); r4Panel.view.mouseDragged(with: try Self.mouse(.leftMouseDragged))
            r4Panel.view.mouseUp(with: try Self.mouse(.leftMouseUp))
            #expect(r4Pin.isLocked && r4Pin.geometry.placement.zoom == lockedZoom && r4Pin.geometry.placement.center == lockedCenter)

            r4Pin.perform(.lock); r4Pin.perform(.reset); r4Pin.change { $0.placement.center = CGPoint(x: 200, y: 200) }; r4Pin.perform(.flushRim); r4Panel.reflect()
            #expect(r4Pin.isFlushRim)
            r4Probe.point = CGPoint(x: 248, y: 238); r4Panel.view.mouseDown(with: try Self.mouse(.leftMouseDown))
            r4Probe.point = CGPoint(x: 258, y: 246); r4Panel.view.mouseDragged(with: try Self.mouse(.leftMouseDragged))
            #expect(try r4Pin.isFlushRim && r4Panel.handle(Self.key(11)) && !r4Pin.isFlushRim); r4Panel.reflect()
            #expect(try r4Panel.handle(Self.key(11)) && r4Pin.isFlushRim); r4Panel.reflect()
            r4Probe.point = CGPoint(x: 268, y: 254); r4Panel.view.mouseDragged(with: try Self.mouse(.leftMouseDragged))
            r4Panel.view.mouseUp(with: try Self.mouse(.leftMouseUp))
            #expect(r4Pin.isFlushRim && r4Pin.geometry.placement.zoom > 1.1)
            r4Pin.perform(.destroy)

            words.clear()
            let wordStart = screen(22, 30, on: pin), wordEnd = screen(128, 30, on: pin)
            probe.point = wordStart; view.mouseDown(with: try Self.mouse(.leftMouseDown))
            probe.point = screen(60, 30, on: pin); view.mouseDragged(with: try Self.mouse(.leftMouseDragged))
            pin.perform(.lock); view.sync()
            probe.point = wordEnd; view.mouseDragged(with: try Self.mouse(.leftMouseDragged)); view.mouseUp(with: try Self.mouse(.leftMouseUp))
            #expect(pin.isLocked && words.selectedText == "Hello world")
            words.clear(); pin.perform(.lock)
        }
        try doubleClick(180, 90); #expect(fixture.board.isEmpty)
    }

    @Test(arguments: [AnnotationNode.Redaction.solidMask, .mosaic(block: 8), .blur(radius: 8)])
    func aCoverTakesTheSelectedWordsAwayAtOnce(_ redaction: AnnotationNode.Redaction) async throws {
        let fixture = try Fixture(), pin = try wordPin(fixture), words = pin.words
        pin.perform(.turn(1)); pin.perform(.selectAll); pin.perform(.annotate)
        #expect(words.selectedText == "Hello world\nSecond", "The bar opens without dropping the selection")
        let editor = try #require(fixture.editors.last)
        // WHY: The cover is still being dragged when Copy arrives.
        editor.dragged = AnnotationNode(shape: .redact(.rect(CGRect(x: 118, y: 118, width: 50, height: 24)), redaction),
                                        style: AnnotationStyle(color: Theme.Ink.standard, lineWidth: 1))
        fixture.copy("before"); await pin.perform(.copy)?.value
        #expect(words.selection == nil && fixture.paste.string(forType: .string)?.contains("Hello") != true)
        #expect(!words.covers(screen(25, 30, on: pin)) && words.covers(screen(120, 30, on: pin)))
        pin.perform(.selectAll); #expect(!words.selectedText.contains("Hello") && words.selectedText.contains("Second"))
        for left in ["words", "bar", "pin"] {
            pin.perform(.escape)
            #expect(words.selection == nil && pin.isEditing == (left == "words") && fixture.board.isEmpty == (left == "pin"))
        }
    }

    @Test func aPinReadsItsOwnWordsQuietlyWhenThePointerFirstComes() async throws {
        let fixture = try Fixture(), pin = try wordPin(fixture, ambient: false), words = pin.words, text = fixture.text, spot = screen(22, 30, on: pin)
        #expect(words.state == .unread && words.map == nil && !words.covers(spot))
        text.read = { _ in throw CocoaError(.fileReadCorruptFile) }; words.readIfNeeded(); await words.job?.value
        #expect(words.state == .failed && pin.reading == .none)
        // WHY: A slow reading must not hold the pin, and nothing may appear on it meanwhile.
        text.read = { _ in try await Task.sleep(for: .seconds(30)); return [] }; words.readIfNeeded(); pin.perform(.nudge(dx: 1, dy: 0))
        #expect(words.state == .reading && pin.reading == .none && pin.geometry.placement.center.x == 500.5)
        let slow = words.job; words.cancelReading(); await slow?.value; #expect(words.state == .unread)
        var reads = 0, updates = 0
        words.changed = { updates += 1 }; text.read = { _ in reads += 1; return Self.lines }
        for _ in 0..<3 { words.readIfNeeded() }
        await words.job?.value; #expect(words.state == .ready && reads == 1 && updates == 1 && words.covers(screen(22, 30, on: pin)))
        pin.perform(.thumbnail); #expect(!words.covers(spot))
        let blank = try wordPin(fixture, ambient: false)
        text.read = { _ in throw CaptureError.noText }; blank.words.readIfNeeded(); await blank.words.job?.value
        #expect(blank.words.state == .ready && !blank.words.covers(screen(22, 30, on: blank)) && fixture.world.requests.withLock { $0.isEmpty })
    }
}
