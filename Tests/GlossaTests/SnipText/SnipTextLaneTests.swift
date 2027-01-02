import AppKit
import GlossaCanvas
import GlossaCapture
import GlossaCore
import Testing
@testable import Glossa

@MainActor
@Suite struct SnipTextLaneTests {
    private let viewport = CGRect(x: -80, y: 20, width: 120, height: 50)
    private let visible = RecognizedLine(text: "Visible words here", box: CGRect(x: 12, y: 60, width: 176, height: 24))

    private func image() throws -> CGImage {
        let context = try #require(CGContext.bitmap(width: 240, height: 100, space: nil))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 240, height: 100))
        return try #require(context.makeImage())
    }

    private func masked(_ area: AnnotationNode.Area) -> AnnotationDocument {
        var document = AnnotationDocument(viewport: viewport)
        document.nodes = [AnnotationNode(shape: .redact(area, .solidMask), style: .init(color: InkColor(hex: 0), lineWidth: 2))]
        return document
    }

    private struct MaskReader: ImageTextReading {
        let result: [RecognizedLine]
        func lines(in image: CGImage) async throws -> [RecognizedLine] {
            #expect(PixelSample(image, x: 120, y: 20)?.sRGB.hexText == "#000000" && PixelSample(image, x: 120, y: 80)?.sRGB.hexText == "#FFFFFF")
            return result
        }
    }

    @Test(arguments: [
        AnnotationNode.Area.rect(CGRect(x: -34, y: 27, width: 27, height: 8)),
        .brush(points: [CGPoint(x: -30, y: 29), CGPoint(x: -10, y: 31)], width: 4), .brush(points: [CGPoint(x: -20, y: 30)], width: 5),
    ])
    func masksProtectPixelsAndRemoveOnlyKnownHiddenWords(_ area: AnnotationNode.Area) async throws {
        let box = CGRect(x: 10, y: 10, width: 220, height: 20)
        let mixed = RecognizedLine(text: "left secret right side", box: box, segments: [
            .init(range: 0..<4, box: CGRect(x: 10, y: 10, width: 54, height: 20)), .init(range: 5..<11, box: CGRect(x: 85, y: 10, width: 64, height: 20)),
            .init(range: 12..<17, box: CGRect(x: 164, y: 10, width: 31, height: 20)), .init(range: 18..<22, box: CGRect(x: 200, y: 10, width: 30, height: 20)),
        ])
        let reader = MaskReader(result: [mixed, RecognizedLine(text: "unboxed secret", box: box), visible])
        let service = TextLane.makeText(reader: reader) { _, _ in fatalError("Unexpected document") }
        let lines = try await service.lines(in: image(), annotations: masked(area))
        #expect(lines.map(\.text) == ["left", "right side", visible.text] && lines.flatMap(\.segments).map(\.range) == [0..<4, 0..<5, 6..<10])
    }

    @Test func partialCharacterCoversHideEntireWordsInTheMapAndTheSealedReading() async throws {
        let text = "left secret right"
        let segments = text.enumerated().compactMap { index, letter in
            letter.isWhitespace ? nil : RecognizedLine.Segment(range: index..<(index + 1), box: CGRect(x: 20 + index * 12, y: 10, width: 12, height: 20))
        }
        let line = RecognizedLine(text: text, box: CGRect(x: 20, y: 10, width: 204, height: 20), segments: segments)
        let map = await LiveText.build([line], size: CGSize(width: 240, height: 100))
        let area = AnnotationNode.Area.rect(CGRect(x: -21, y: 28, width: 2, height: 4))
        let adjacent = RecognizedLine(text: "nearby", box: CGRect(x: 118, y: 28.5, width: 8, height: 3))
        let box = CGRect(x: -21, y: 28, width: 2, height: 4), covers = [AnnotationNode.Redaction.solidMask, .smartFill, .mosaic(block: 4), .blur(radius: 6)]
        for shape in covers.map({ AnnotationNode.Shape.redact(area, $0) }) + [.rectangle(box, cornerRadius: 0), .ellipse(box)] {
            var document = masked(area)
            document.nodes[0].shape = shape
            document.nodes[0].style.filled = true
            let filtered = map.hiding(document)
            #expect(filtered.text(of: try #require(filtered.all)) == "left right" && filtered.character(at: CGPoint(x: 120, y: 20)) == nil)
            let result = try await SnipTextCrop.read(image(), annotations: document, reader: MaskReader(result: [line, adjacent]))
            #expect(result.map(\.text) == ["left", "right", "nearby"])
        }
    }

    @Test func curvedBrushSealsItsPeakAndSafetyMarginBeforeAnyReading() async throws {
        let brush = AnnotationNode.Area.brush(points: [CGPoint(x: -70, y: 24), CGPoint(x: -20, y: 72), CGPoint(x: 30, y: 24)], width: 2)
        let near = RecognizedLine(text: "hidden", box: CGRect(x: 117, y: 87, width: 6, height: 3))
        let far = RecognizedLine(text: "safe", box: CGRect(x: 117, y: 95, width: 6, height: 3))
        let map = await LiveText.build([near, far], size: CGSize(width: 240, height: 100))
        for kind in [AnnotationNode.Redaction.smartFill, .solidMask, .blur(radius: 3), .mosaic(block: 4)] {
            var document = masked(brush)
            document.nodes[0].shape = .redact(brush, kind)
            let crop = try await SnipTextCrop.sealed(image(), annotations: document)
            #expect(PixelSample(crop.image, x: 120, y: 80)?.sRGB.hexText == "#000000")
            #expect(PixelSample(crop.image, x: 120, y: 84)?.sRGB.hexText == "#000000")
            #expect(PixelSample(crop.image, x: 120, y: 96)?.sRGB.hexText == "#FFFFFF")
            #expect(crop.cover.visible([near, far]) == [far])
            let filtered = map.hiding(document)
            #expect(filtered.text(of: try #require(filtered.all)) == far.text)
        }
    }

    @Test func copyPublishesTextImmediatelyAndKeepsTheCornerOnTheOriginatingDisplay() async throws {
        let left = CGRect(x: -800, y: 0, width: 800, height: 600), right = left.offsetBy(dx: 800, dy: 0), screens = [(frame: right, visible: right), (frame: left, visible: left)]
        #expect(CopyToast.placement(near: .zero, screens: screens) == left && CopyToast.placement(near: CGPoint(x: 20, y: 20), screens: screens) == right)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var results: [Bool] = []
        let exporter = SnipExporter(clipboard: ImageClipboard(board), pasteboard: board, folder: { .temporaryDirectory }) { _, _, ok in results.append(ok) }
        for text in ["234, 198, 72", "#EAC648", "中文 Wi e\u{301}"] {
            exporter.copy(text)
            #expect(board.string(forType: .string) == text && results.last == true)
            let before = board.changeCount
            exporter.copy("")
            #expect(board.changeCount == before && board.string(forType: .string) == text && results.last == false)
        }
        let toast = CopyToast()
        toast.show("#EAC648", succeeded: true, at: CGPoint(x: 20, y: 20))
        #expect(toast.panel?.level == CopyToast.windowLevel && CopyToast.windowLevel.rawValue == NSWindow.Level.screenSaver.rawValue + 1 && toast.pill.swatch == InkColor(hex: 0xEAC648) && toast.pill.bounds.height == 32)
        for (heading, detail, toastState) in [
            ("Copied", "MAPLE42", CopyToastPill.State.success),
            ("已复制", "MAPLE42", .success),
            ("Reading...", "", .reading),
            ("Nothing to pin", "Copy an image, text or a color first.", .failure),
        ] {
            let pill = CopyToastPill()
            let pillSize = pill.configure(heading, detail, state: toastState, maximumWidth: 480)
            pill.frame = CGRect(origin: .zero, size: pillSize)
            let labels = pill.subviews.compactMap { $0 as? NSTextField }
            let titleField = try #require(labels.first { $0 !== pill.detail })
            #expect(titleField.frame.width >= ceil(titleField.attributedStringValue.size().width + 6), "\(heading)")
            if !detail.isEmpty {
                #expect(pill.detail.frame.minX >= titleField.frame.maxX + 4, "\(heading)")
                #expect(pill.detail.frame.width >= ceil(pill.detail.attributedStringValue.size().width + 6), "\(heading)")
            }
            let host = NSWindow(contentRect: pill.bounds, styleMask: .borderless, backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            host.contentView = pill
            // WHY: Ink on the last column means a cut glyph. It is light on the dark pill and dark on the light one.
            for (name, isDark) in [(NSAppearance.Name.darkAqua, true), (.aqua, false)] {
                host.appearance = NSAppearance(named: name)
                pill.layoutSubtreeIfNeeded()
                let rep = try #require(NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(pillSize.width * 2), pixelsHigh: Int(pillSize.height * 2),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0
                ))
                rep.size = pillSize
                pill.cacheDisplay(in: pill.bounds, to: rep)
                let rightEdgeX = Int(titleField.frame.maxX * 2) - 1
                let edge = (6..<(Int(pillSize.height * 2) - 6)).compactMap { rep.colorAt(x: rightEdgeX, y: $0)?.usingColorSpace(.sRGB)?.redComponent }
                #expect(!edge.isEmpty && edge.allSatisfy { isDark ? $0 < 0.25 : $0 > 0.75 }, "\(heading) \(name.rawValue) right edge clipped")
            }
            host.close()
        }
        toast.dismiss()
        #expect(toast.panel?.isVisible != true)

        let canvas = try StubImages.sample(size: CGSize(width: 640, height: 340))
        let display = OverlayDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 640, height: 340), scale: 2), area = CGRect(x: 36, y: 84, width: 320, height: 120)
        var state = OverlayState(displays: [display], pointer: area.origin)
        _ = state.handle(.mouseDown(area.origin, clicks: 1))
        _ = state.handle(.mouseDragged(CGPoint(x: area.maxX, y: area.maxY)))
        _ = state.handle(.mouseUp(CGPoint(x: area.maxX, y: area.maxY)))
        let line = RecognizedLine(text: "Hello", box: CGRect(x: 24, y: 40, width: 90, height: 24), segments: [.init(range: 0..<5, box: CGRect(x: 24, y: 40, width: 90, height: 24))])
        _ = state.handle(.words(await LiveText.build([line], size: CGSize(width: 640, height: 240)), in: area))
        _ = state.handle(.command(.toggleSelectText)); _ = state.handle(.mouseDown(CGPoint(x: 52, y: 110), clicks: 1))
        _ = state.handle(.mouseDragged(CGPoint(x: 90, y: 110)))
        _ = state.handle(.mouseUp(CGPoint(x: 90, y: 110)))
        _ = state.handle(.option(true))
        let view = OverlayView(display: display)
        view.load(display, image: canvas)
        view.render(state, image: canvas, sizeLabel: "320 × 120 px", notice: nil)
        #expect(view.hasHandles && !view.wordsBar.isHidden && !view.sizeLabel.isHidden && !view.loupe.isHidden)
        _ = state.handle(.command(.output(.pin)))
        view.render(state, image: canvas, sizeLabel: "320 × 120 px", notice: "Pinned")
        #expect(state.finished && !view.hasHandles && view.wordsBar.isHidden && view.sizeLabel.isHidden && view.noticeLabel.isHidden && view.loupe.isHidden)
        let services = SnipServices(detector: DetectionLane.makeDetector(), text: TextLane.makeText(reader: CountedImageReader([line])) { _, _ in fatalError() }, renderer: Canvas.renderer,
                                    makeEditor: { _, _, _ in fatalError() }, exporter: exporter, pasteboard: board, preferences: { CapturePreferences() }, translateText: { _, _ in })
        let pin = PinModel(PinnedItem(content: .image(canvas), document: AnnotationDocument(viewport: area), placement: .init(center: area.origin)), services: services)
        #expect(PinBarPanel(pin: pin, role: .tools).allowsToolTipsWhenApplicationIsInactive)
        if let screen = NSScreen.screens.first { #expect(OverlayWindow(screen: screen, id: 1).allowsToolTipsWhenApplicationIsInactive) }
    }

    @Test func onlyAnUneditedSingleDisplayCropCanReuseFrozenWords() async throws {
        let snapshot = ScreenSnapshot(displayID: 7, frame: viewport, image: try image())
        let crop = try #require(ScreenCrop(viewport.insetBy(dx: 2, dy: 2), on: [snapshot]))
        let reader = CountedImageReader([visible])
        let service = TextLane.makeText(reader: reader) { _, _ in fatalError("Unexpected document") }
        func ready() async -> FrozenText {
            let text = FrozenText([snapshot], pointer: viewport.origin) { _ in ScreenText(lines: [RecognizedLine(text: "frozen", box: CGRect(x: 20, y: 10, width: 60, height: 16))]) }
            text.startIfNeeded()
            await withCheckedContinuation { reply in text.whenReady(7) { _ in reply.resume() } }
            return text
        }
        let head = try #require(service.head(for: crop, annotations: .init(viewport: crop.frame), frozen: await ready()))
        let lines = try await head.reader.read(snapshot.image, proofreads: false).lines
        #expect(lines.first?.text == "frozen" && lines.first?.box.origin == CGPoint(x: 16, y: 6) && reader.reads.withLock { $0 } == 0)
        let edited = masked(.rect(CGRect(x: -80, y: 20, width: 60, height: 20)))
        #expect(service.head(for: crop, annotations: edited, frozen: await ready()) == nil)
        let other = ScreenSnapshot(displayID: 8, frame: viewport.offsetBy(dx: viewport.width, dy: 0), image: snapshot.image)
        let both = try #require(ScreenCrop(viewport.union(other.frame), on: [snapshot, other]))
        #expect(service.head(for: both, annotations: .init(viewport: both.frame), frozen: await ready()) == nil)
    }

    @Test func anInvalidMaskCannotFallBackToRawPixelsOrOpenATranslation() async throws {
        let reader = CountedImageReader([visible]), service = TextLane.makeText(reader: reader) { _, _ in fatalError("Unexpected document") }
        let annotations = masked(.brush(points: [], width: 8)), source = try image()
        for purpose in [ImagePurpose.selectText, .translate] {
            await #expect(throws: CaptureError.noText) { _ = try await service.perform(purpose, on: source, annotations: annotations) }
        }
        #expect(reader.reads.withLock { $0 } == 0)
    }

    @Test func onlyStartingAnExplicitTranslationCanReachAnEngine() async throws {
        let (store, _, cleanUp) = try temporaryStore(.apple), board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); cleanUp() }
        let world = EchoWorld(), reader = CountedImageReader([visible])
        var environment = AppEnvironment.stubbed(), purposes: [ImagePurpose] = []
        environment.imageText = reader
        environment.engines = EchoProvider(world: world)
        let service = TextLane.makeText(reader: reader) { crop, purpose in
            purposes.append(purpose)
            return ImageTranslation(image: crop.image, cover: crop.cover, environment: environment, store: store, clipboard: ImageClipboard(board), purpose: purpose)
        }
        let source = try image(), annotations = masked(.rect(.init(x: -35, y: 24, width: 30, height: 14)))
        #expect(try await service.lines(in: source) == [visible] && purposes.isEmpty && world.requests.withLock { $0.isEmpty })
        guard case .lines(let lines) = try await service.perform(.selectText, on: source, annotations: annotations) else { Issue.record("Selecting text created a translation"); return }
        #expect(lines == [visible] && purposes.isEmpty && world.requests.withLock { $0.isEmpty })
        guard case .translation(let document) = try await service.perform(.translate, on: source, annotations: annotations) else { Issue.record("An explicit translation did not produce a document"); return }
        defer { document.close() }
        #expect(purposes == [.translate] && world.requests.withLock { $0.isEmpty } && PixelSample(document.image, x: 120, y: 20)?.sRGB.hexText == "#000000")
        document.startIfNeeded()
        await waitUntil { document.phase == .done }
        #expect(world.requests.withLock { $0.map(\.text) } == [visible.text])
    }
}
