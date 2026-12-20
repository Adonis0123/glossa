import AppKit
import GlossaCore
import Synchronization
import Testing
@testable import Glossa

private func line(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat = 200, height: CGFloat = 20) -> RecognizedLine {
    RecognizedLine(text: text, box: CGRect(x: x, y: y, width: width, height: height))
}

// MARK: - Lines → paragraphs

@Test func adjacentLinesFormOneParagraphAndRejoinHyphenatedWords() {
    let blocks = ImageTextBlocks.blocks(from: [
        line("I left my book on the", x: 20, y: 100, width: 380),
        line("train. The conduc-", x: 20, y: 126, width: 300),
        line("tor found it.", x: 22, y: 152, width: 260),
    ])
    #expect(blocks.count == 1)
    #expect(blocks[0].text == "I left my book on the train. The conductor found it.")
    #expect(blocks[0].box == CGRect(x: 20, y: 100, width: 380, height: 72))
    let labels = [line("今天天气", x: 0, y: 0), line("很好。", x: 0, y: 24)]
    #expect(ImageTextBlocks.blocks(from: labels).first?.text == "今天天气很好。")
}

// MARK: - Rendering

@Test func translatedBlocksGrowWithinTheSourceParagraphAndMatchTheBackground() throws {
    let context = try #require(CGContext(data: nil, width: 400, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(PixelColor.white.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: 400, height: 100))
    context.setFillColor(PixelColor.black.cgColor)
    context.fill(CGRect(x: 19, y: 100 - 30 - 40, width: 301, height: 40))
    let image = try #require(context.makeImage())
    let bitmap = try #require(PixelBitmap(image))
    let block = ImageTextBlock(lines: [line("Welcome", x: 20, y: 30, width: 300, height: 18),
                                       line("back", x: 20, y: 52, width: 300, height: 18)])
    #expect(bitmap.samples(inside: block.box).allSatisfy { $0 == .black })

    let failed = try #require(TranslatedImageRenderer.render(image, bitmap: bitmap, blocks: [(block, .failed)])?.image)
    #expect(PixelBitmap(failed)?.samples(inside: block.box).allSatisfy { $0 == .black } == true)

    let pending = try #require(PixelBitmap(TranslatedImageRenderer.render(image, bitmap: bitmap, blocks: [(block, .pending)])!.image))
    let dimmed = pending.color(x: 100, y: 50)
    #expect(dimmed.luminance > 0.2 && dimmed.luminance < 0.9)

    let next = ImageTextBlock(lines: [line("42", x: 20, y: 71)])
    let translated = try #require(TranslatedImageRenderer.render(image, bitmap: bitmap, blocks: [(block, .translated("你好")), (next, .failed)]))
    let placement = try #require(translated.texts.first?.placement)
    #expect(placement.fontSize > TextLayout.originalSize(lineHeight: block.lineHeight) && !placement.overflows)
    let after = try #require(PixelBitmap(translated.image))
    #expect(after.color(x: 19, y: 45) == .white && placement.rect.maxY <= next.box.minY)
    #expect(after.samples(inside: CGRect(x: 200, y: 32, width: 110, height: 36)).allSatisfy { $0 == .white })
    #expect(after.samples(inside: CGRect(x: 20, y: 30, width: 60, height: 40)).contains { $0.luminance < 0.2 })
    let paleGrey = PixelColor(red: 235, green: 235, blue: 235)
    #expect(ImageColors.foreground(on: .white, inside: [.white, paleGrey]) == .black)
    #expect(ImageColors.foreground(on: .black, inside: []) == .white)
}

// MARK: - Translating an image

final class EchoWorld: Sendable {
    let running = Mutex(0)
    let maxRunning = Mutex(0)
    let requests = Mutex<[TranslationRequest]>([])
    let engines = Mutex<[EngineKind]>([])
    let delay: Duration
    let failing: Set<EngineKind>
    let failOnce = Mutex<Set<String>>([])
    let beforeReply: @Sendable (String) async -> Void

    init(delay: Duration = .milliseconds(20), failing: Set<EngineKind> = [],
         beforeReply: @escaping @Sendable (String) async -> Void = { _ in }) {
        self.beforeReply = beforeReply
        self.delay = delay
        self.failing = failing
    }
}

private struct EchoEngine: TranslationEngine {
    let kind: EngineKind
    let world: EchoWorld
    var displayName: String { kind.rawValue }
    func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
        let world = world, kind = kind
        return AsyncThrowingStream { continuation in
            let task = Task {
                world.requests.withLock { $0.append(request) }
                world.engines.withLock { $0.append(kind) }
                let now = world.running.withLock { value -> Int in
                    value += 1
                    return value
                }
                world.maxRunning.withLock { $0 = max($0, now) }
                defer { world.running.withLock { $0 -= 1 } }
                if world.failing.contains(kind) || world.failOnce.withLock({ $0.remove(request.text) != nil }) {
                    continuation.finish(throwing: EngineError.network("offline"))
                    return
                }
                do {
                    await world.beforeReply(request.text)
                    try await Task.sleep(for: world.delay)
                    continuation.yield("\(kind.rawValue)/\(LanguageCatalog.id(for: request.target)): ")
                    continuation.yield(request.text)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

struct EchoProvider: EngineProviding {
    let world: EchoWorld
    func engine(_ kind: EngineKind, settings: EngineSettings) -> any TranslationEngine { EchoEngine(kind: kind, world: world) }
    func status(of kind: EngineKind, settings: EngineSettings) async -> EngineStatus { kind == .apple ? .ready : .needsSetup("no") }
}

// WHY: Wide gaps keep the seven paragraphs from merging.
private let sevenParagraphs = (0..<7).map { line("Paragraph number \($0) is here.", x: 20, y: CGFloat($0) * 40, width: 400, height: 18) }

@MainActor
private func imageWorkspace(_ lines: [RecognizedLine], world: EchoWorld, preferred: EngineKind) throws
    -> (workspace: ImageWorkspace, store: SettingsStore, board: NSPasteboard, reader: CountedImageReader,
        defaults: UserDefaults, cleanUp: () -> Void) {
    let (store, defaults, cleanUp) = try temporaryStore(preferred)
    let board = NSPasteboard.withUniqueName()
    let reader = CountedImageReader(lines)
    var environment = AppEnvironment.stubbed()
    environment.imageText = reader
    environment.engines = EchoProvider(world: world)
    let workspace = ImageWorkspace(environment: environment, store: store, pasteboard: board)
    return (workspace, store, board, reader, defaults, { board.releaseGlobally(); cleanUp() })
}

@MainActor
private func imageTranslation(lines: [RecognizedLine], world: EchoWorld, preferred: EngineKind = .apple)
    throws -> (ImageTranslation, () -> Void) {
    let image = try StubImages.sample(size: CGSize(width: 720, height: 300))
    let fixture = try imageWorkspace(lines, world: world, preferred: preferred)
    return (fixture.workspace.open(image, origin: .sample), fixture.cleanUp)
}

@MainActor
func waitUntil(timeout: Duration = .seconds(3), _ condition: () -> Bool) async {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !condition(), !Task.isCancelled, ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor @Test func translatesEveryParagraphAtMostThreeAtATime() async throws {
    let world = EchoWorld()
    let (translation, cleanUp) = try imageTranslation(lines: sevenParagraphs, world: world)
    defer { cleanUp() }
    translation.translateAll()
    // WHY: Painting can outlast the last translation.
    await waitUntil { translation.phase == .done && translation.placedTexts.count == 7 }

    #expect(translation.phase == .done && translation.blocks.count == 7)
    #expect(world.maxRunning.withLock { (2...ImageTranslation.maxConcurrentBlocks).contains($0) })
    #expect(translation.translatedText.components(separatedBy: "\n\n") == (0..<7).map { "apple/zh-Hans: Paragraph number \($0) is here." })
    #expect(translation.canSave)
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
    defer { try? FileManager.default.removeItem(at: file) }
    await #expect(throws: (any Error).self) {
        try await translation.save(to: file.appendingPathComponent("missing-directory.png"))
    }
    #expect(!translation.isSaving && translation.canSave)
    try await translation.save(to: file)
    let png = try #require(NSBitmapImageRep(data: Data(contentsOf: file)))
    #expect(png.pixelsWide == translation.image.width && png.pixelsHigh == translation.image.height)
    #expect(!translation.isSaving)
    translation.close()
    #expect(!translation.canSave)
}

@MainActor
@Test func aFailingGoogleCloudRequestFallsBackToAppleAndSaysSo() async throws {
    let world = EchoWorld(failing: [.googleCloud])
    let (translation, cleanUp) = try imageTranslation(lines: sevenParagraphs, world: world, preferred: .googleCloud)
    defer { cleanUp() }
    translation.translateAll()
    await waitUntil { translation.phase == .done }
    #expect(translation.fallbackNote?.hasPrefix("Switched to Apple Translation") == true)
    #expect(translation.translatedText.hasPrefix("apple/zh-Hans: "))
}

@MainActor
@Test func closingStopsAllWork() async throws {
    let world = EchoWorld(delay: .milliseconds(100))
    let (translation, cleanUp) = try imageTranslation(lines: sevenParagraphs, world: world)
    defer { cleanUp() }
    translation.translateAll()
    await waitUntil { translation.phase == .translating }
    translation.close()
    try await Task.sleep(for: .milliseconds(300))
    #expect(translation.states.allSatisfy { $0 == .pending })
    #expect(world.requests.withLock { $0.count } <= ImageTranslation.maxConcurrentBlocks)
    #expect(world.running.withLock { $0 } == 0)
}

// MARK: - Selecting and copying in the image window

@MainActor @Test func paragraphsReflowAsTheyArriveWithoutLosingTheRightPaneSelection() async throws {
    let (pause, release) = AsyncStream<Void>.makeStream()
    defer { release.finish() }
    let world = EchoWorld { text in
        guard text == sevenParagraphs.last?.text else { return }
        for await _ in pause { break }
    }
    let (translation, cleanUp) = try imageTranslation(lines: sevenParagraphs, world: world)
    defer { cleanUp() }
    translation.translateAll()
    await waitUntil { translation.phase == .translating && !translation.placedTexts.isEmpty }
    try #require(translation.phase == .translating && !translation.placedTexts.isEmpty)
    #expect(translation.pendingCount > 0 && translation.pendingCount < sevenParagraphs.count)
    #expect(!translation.translatedText.isEmpty && translation.speechRequest(.translation) == nil)
    #expect(translation.speechRequest(.original)?.text == sevenParagraphs.map(\.text).joined(separator: "\n\n"))
    let image = translation.image
    let view = SideBySideView(imageSize: SideBySideImages.pointSize(of: image), pixelSize: CGSize(width: image.width, height: image.height))
    let panes = SideBySideImages(translation: translation)
    panes.update(view)
    let word = "number \(translation.placedTexts[0].block)"
    let range = (view.translated.textLayer.text as NSString).range(of: word)
    try #require(range.location != NSNotFound)
    view.translated.textLayer.textViews[0].setSelectedRange(range)
    let initialSize = translation.placedTexts[0].placement.fontSize
    translation.setTextSize(.init(percent: 120))
    translation.setTextSize(.init(percent: 90))
    release.finish()
    await waitUntil { translation.phase == .done && translation.canSave }
    try #require(translation.phase == .done && translation.placedTexts.count == sevenParagraphs.count)
    #expect(translation.placedTexts[0].placement.fontSize == initialSize * 0.9)
    #expect(world.requests.withLock { $0.count } == sevenParagraphs.count)
    panes.update(view)
    #expect(view.translated.textLayer.text == translation.translatedText)
    #expect(translation.speechRequest(.translation) == SpeechRequest(translation.translatedText, language: "zh-CN"))
    #expect(view.translated.textLayer.selectedText == word)
}

@MainActor
private func imageWindow(_ translation: ImageTranslation) -> ImageWindowController {
    ImageWindowController(translation: translation, actions: PopoverActions(
        openPermissionSettings: { _ in }, openLanguagePackOnboarding: { _ in }, openEngineSettings: { _ in }
    ))
}

@MainActor
@Test func pastingAnImageLoadsItAndPastingNothingBeeps() throws {
    let (translation, cleanUp) = try imageTranslation(lines: [], world: EchoWorld())
    defer { cleanUp() }
    let controller = imageWindow(translation)
    defer { controller.close() }
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("glossa-tests-\(UUID().uuidString)"))
    defer { pasteboard.releaseGlobally() }
    controller.pasteboard = pasteboard
    var pasted: [CGImage] = []
    var beeps = 0
    controller.onPasteImage = { pasted.append($0) }
    controller.beep = { beeps += 1 }

    pasteboard.clearContents()
    pasteboard.setString("not an image", forType: .string)
    controller.paste(nil)
    #expect(pasted.isEmpty)
    #expect(beeps == 1)

    let image = try StubImages.sample()
    pasteboard.clearContents()
    pasteboard.writeObjects([NSImage(cgImage: image, size: .zero)])
    controller.paste(nil)
    #expect(pasted.count == 1)
    #expect(pasted.first?.width == image.width)
    #expect(beeps == 1)

    let window = try #require(controller.window)
    let layer = SelectableTextLayer(frame: CGRect(x: 0, y: 0, width: 100, height: 50), pixelSize: CGSize(width: 200, height: 100), pane: .translated)
    window.contentView?.addSubview(layer)
    layer.show([TextPiece(id: 0, text: "Hi", rect: CGRect(x: 0, y: 0, width: 80, height: 20), fontSize: 14, wrapWidth: 80)])
    #expect(window.makeFirstResponder(layer.textViews[0]))
    var responder: NSResponder? = window.firstResponder
    while let current = responder, !current.responds(to: #selector(NSText.paste(_:))) { responder = current.nextResponder }
    #expect(responder === controller)
}

@MainActor
private func drag(in pane: ImagePane, window: NSWindow, from: CGPoint, to: CGPoint) throws {
    func windowPoint(_ point: CGPoint) -> CGPoint {
        let local = pane.scrollView.isFlipped ? point : CGPoint(x: point.x, y: pane.scrollView.bounds.height - point.y)
        return pane.scrollView.convert(local, to: nil)
    }
    let down = try #require(NSEvent.mouseEvent(
        with: .leftMouseDown, location: windowPoint(from), modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
    ))
    let hit = try #require(window.contentView?.hitTest(window.contentView!.convert(down.locationInWindow, from: nil)))
    #expect(hit.acceptsFirstMouse(for: down))
    #expect(hit === pane.textLayer || hit.isDescendant(of: pane.textLayer) || hit === pane.scrollView.contentView)
    let layer = pane.textLayer
    let anchor = layer.characterIndex(at: layer.convert(windowPoint(from), from: nil))
    layer.textViews.first?.setSelectedRange(layer.selection(from: anchor, to: layer.convert(windowPoint(to), from: nil)))
}

@MainActor
@Test func aDragFromAnywhereInAPaneSelectsFromTheNearestText() async throws {
    let (translation, cleanUp) = try imageTranslation(lines: sevenParagraphs, world: EchoWorld())
    defer { cleanUp() }
    translation.translateAll()
    await waitUntil { translation.phase == .done && translation.placedTexts.count == 7 }
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
    let image = translation.image
    let view = SideBySideView(imageSize: CGSize(width: image.width / 4, height: image.height / 4), pixelSize: CGSize(width: image.width, height: image.height))
    view.frame = CGRect(x: 0, y: 0, width: 1000, height: 700)
    window.contentView = view
    view.layoutSubtreeIfNeeded()
    let panes = SideBySideImages(translation: translation)
    panes.connect(view)
    panes.update(view)
    let pane = view.original
    let text = pane.textLayer.text as NSString
    // WHY: The sample renderer may enlarge the requested image to fit its contents.
    let imageTop = (pane.scrollView.bounds.height - view.imageSize.height) / 2
    let imageLeft = (pane.scrollView.bounds.width - view.imageSize.width) / 2
    #expect(imageTop > 20)

    try drag(in: pane, window: window, from: CGPoint(x: imageLeft + 1, y: imageTop + 2), to: CGPoint(x: imageLeft + 60, y: imageTop + 12))
    let first = try #require(pane.textLayer.selectedRanges.first)
    #expect(first.location == 0)
    #expect(pane.textLayer.selectedText.hasPrefix("Paragraph number 0 is here.\n\nParagraph"))
    #expect(translation.hasSelection)
    #expect(translation.translateSelection())

    try drag(in: pane, window: window, from: CGPoint(x: 20, y: pane.scrollView.bounds.height - 10), to: CGPoint(x: imageLeft + 60, y: imageTop + 12))
    let fromBelow = try #require(pane.textLayer.selectedRanges.first)
    #expect(NSMaxRange(fromBelow) == text.length)
    #expect(fromBelow.length > 0)

    try drag(in: view.translated, window: window, from: CGPoint(x: imageLeft + 30, y: 5), to: CGPoint(x: imageLeft + 60, y: imageTop + 12))
    let right = try #require(view.translated.textLayer.selectedRanges.first)
    #expect(right.location == 0 && right.length > 0)
    #expect(!translation.hasSelection)
    #expect(!translation.translateSelection())
    #expect(pane.textLayer.selectedText.isEmpty)
    pane.textLayer.selectAll(nil)
    #expect(translation.hasSelection)
    #expect(view.translated.textLayer.selectedText.isEmpty)
}

@MainActor @Test func identicalParagraphsAreTranslatedOnceAndRetriedInPlace() async throws {
    let world = EchoWorld()
    world.failOnce.withLock { $0 = ["Second"] }
    let lines = ["First", "Second", "First", "Second"].enumerated().map {
        line($0.element, x: 20, y: CGFloat($0.offset * 60), width: 160)
    }
    let (translation, cleanUp) = try imageTranslation(lines: lines, world: world)
    defer { translation.close(); cleanUp() }
    translation.translateAll()
    await waitUntil { if case .problem = translation.phase { true } else { false } }
    #expect(translation.failedCount == 2 && translation.originalText == "First\n\nSecond\n\nFirst\n\nSecond")
    #expect(translation.translatedText == "apple/zh-Hans: First\n\napple/zh-Hans: First")
    #expect(world.requests.withLock { $0.map(\.text).sorted() } == ["First", "Second"])
    translation.toggleSpeech(.original)
    translation.retry()
    translation.retry()
    #expect(translation.speech.phase(for: translation, side: .original) == .preparing)
    translation.speech.stop(for: translation)
    #expect(translation.pendingCount == 2 && translation.translatedText.contains("First"))
    await waitUntil { translation.phase == .done && translation.placedTexts.count == 4 }
    #expect(translation.failedCount == 0 && translation.placedTexts.count == 4)
    #expect(translation.translatedText == lines.map { "apple/zh-Hans: " + $0.text }.joined(separator: "\n\n"))
    #expect(world.requests.withLock { $0.map(\.text).sorted() } == ["First", "Second", "Second"])
}

@MainActor @Test(arguments: [NSScroller.Style.overlay, .legacy], [400, 500])
func zoomControlsKeepBothPanesAlignedAndFitResetsThem(style: NSScroller.Style, height: Int) {
    let size = CGSize(width: 600, height: height)
    let view = SideBySideView(imageSize: size, pixelSize: size)
    for pane in [view.original, view.translated] { pane.scrollView.scrollerStyle = style }
    view.frame = CGRect(x: 0, y: 0, width: 860, height: 325)
    view.layoutSubtreeIfNeeded()
    let initial = view.original.scrollView.magnification
    view.zoom(.larger)
    #expect(view.original.scrollView.magnification > initial)
    #expect(view.translated.scrollView.magnification == view.original.scrollView.magnification)
    view.zoom(.fit)
    #expect(abs(view.original.scrollView.magnification - initial) < 0.01)
    #expect(view.translated.scrollView.magnification == view.original.scrollView.magnification)
}

@MainActor @Test func fitFollowsClipSizeChangesAfterTheParentLayoutPass() {
    let size = CGSize(width: 475, height: 210)
    let view = SideBySideView(imageSize: size, pixelSize: size)
    view.frame = CGRect(x: 0, y: 0, width: 966, height: 282)
    view.layoutSubtreeIfNeeded()
    let panes = [view.original, view.translated]
    for pane in panes { pane.scrollView.scrollerStyle = .legacy }
    // WHY: A hosting view can resize the scroll views after the container has finished its layout.
    view.original.scrollView.setFrameSize(CGSize(width: 296, height: 208))
    view.translated.scrollView.setFrameSize(CGSize(width: 296, height: 220))
    for pane in panes {
        let visible = pane.scrollView.contentView.bounds
        #expect(visible.width + 1 >= size.width)
        #expect(visible.height + 1 >= size.height)
        #expect(visible.maxX + 1 >= size.width)
        #expect(visible.maxY + 1 >= size.height)
        #expect(abs(visible.midY - size.height / 2) < 1)
    }
    view.zoom(.larger)
    let manual = view.original.scrollView.magnification
    for pane in panes { pane.scrollView.setFrameSize(CGSize(width: 330, height: 220)) }
    #expect(view.original.scrollView.magnification == manual)
    #expect(view.translated.scrollView.magnification == manual)
}

@MainActor
@Suite struct CaptureWorkspaceTests {
    @Test func capturePublishesOnlyItsOriginalAndRestoresWithoutWorkOrClipboardAccess() async throws {
        let world = EchoWorld()
        let (workspace, store, board, _, defaults, cleanUp) = try imageWorkspace(sevenParagraphs, world: world, preferred: .apple)
        defer { cleanUp() }
        let image = try StubImages.sample(size: CGSize(width: 720, height: 300))
        let capture = workspace.open(image, origin: .capture)
        #expect(workspace.lastCapture === capture)
        await capture.copyTask?.value
        let original = try #require(board.data(forType: .png))
        #expect(capture.phase == .reading)
        let writeCount = board.changeCount
        capture.startIfNeeded()
        await waitUntil { capture.phase == .done && capture.canSave }
        #expect(capture.canSave && board.changeCount == writeCount)
        #expect(board.data(forType: .png) == original)
        capture.copyImage(.translated)
        await capture.copyTask?.value
        #expect(try #require(board.data(forType: .png)) != original)
        let text = capture.translatedText
        let bitmap = try #require(capture.rendered)
        capture.close()
        let pasted = workspace.open(image, origin: .clipboard)
        #expect(pasted !== capture)
        let source = URL(fileURLWithPath: #filePath)
        let file = source.deletingLastPathComponent().appendingPathComponent("../../Resources/RockyRail.jpg")
        let photo = try #require(await ImageFile.read(file))
        let opened = workspace.open(photo, origin: .file, purpose: .selectText)
        #expect(opened.selectingText && opened.copyTask == nil && opened.phase == .reading)
        #expect(await ImageFile.read(source) == nil)
        #expect(workspace.lastCapture === capture)
        board.clearContents()
        board.setString("a new clipboard value", forType: .string)
        let after = board.changeCount
        capture.reopen()
        capture.startIfNeeded()
        #expect(capture.phase == .done)
        #expect(capture.rendered === bitmap)
        #expect(capture.translatedText == text)
        #expect(board.changeCount == after)
        #expect(world.requests.withLock { $0.count } == 7)
        capture.close()
        store.keepsLastCapture = false
        #expect(workspace.lastCapture == nil && store.listeningKeys.reopen == nil)
        store.copiesCaptures = false
        let privateImage = workspace.open(image, origin: .capture)
        #expect(privateImage.copyTask == nil && workspace.lastCapture == nil)
        #expect(board.changeCount == after)
        let loaded = SettingsStore(defaults: defaults)
        #expect(!loaded.keepsLastCapture && !loaded.copiesCaptures)
    }

    @Test func interruptedCaptureDoesNotRestartWithoutConsent() async throws {
        let world = EchoWorld(delay: .milliseconds(85))
        let (doc, clean) = try imageTranslation(lines: sevenParagraphs, world: world)
        defer { doc.close(); clean() }
        doc.startIfNeeded()
        await waitUntil { doc.pendingCount > 0 && doc.pendingCount < 7 }
        doc.close()
        let completed = doc.translatedText
        #expect(!completed.isEmpty)
        doc.reopen()
        doc.startIfNeeded()
        #expect(doc.phase == .paused && doc.task == nil)
        #expect(doc.translatedText == completed)
        doc.resume()
        await waitUntil { doc.phase == .done && doc.canSave }
        #expect(doc.phase == .done && doc.pendingCount == 0)
        let final = doc.translatedText.components(separatedBy: "\n\n")
        for paragraph in completed.components(separatedBy: "\n\n") {
            #expect(final.filter { $0 == paragraph }.count == 1)
        }
    }
}

@MainActor
@Test func bilingualScreenshotsKeepParagraphsAlreadyInTheTargetLanguageLocal() async throws {
    let world = EchoWorld()
    let original = "这句话已经是中文了，可以直接复制，不需要发给翻译引擎。"
    let english = "A glowing paper crane flies through a neon city and lands in a girl's hand."
    let (doc, clean) = try imageTranslation(lines: [
        line(original, x: 20, y: 20), line(english, x: 20, y: 120)
    ], world: world, preferred: .apiKey)
    defer { doc.close(); clean() }
    doc.pickTarget("en")
    doc.translateAll()
    await waitUntil { doc.phase == .done }
    #expect(doc.target == "en")
    #expect(doc.states.last == .translated(english))
    #expect(world.requests.withLock { $0.map(\.text) } == [original])
    doc.pickTarget("zh-Hans")
    await waitUntil { doc.phase == .done }
    #expect(doc.states.first == .translated(original))
    #expect(world.requests.withLock { $0.map(\.text) } == [original, english])
}

@MainActor
@Test func noisyScreenshotLabelsUseContextAndTimecodesStayIntact() async throws {
    let world = EchoWorld()
    let samples = ["A glowing paper crane flies through a neon city and lands in a girl's hand.",
                   "Start Directir", "16:9 ～", "1x |I 00:06:19/ 00:13:15", "♥ Task Proaress 3/3",
                   "Bonjour tout le monde, comment allez-vous ?", "これは日本語です"]
    let lines = samples.enumerated().map { line($0.element, x: 20, y: CGFloat($0.offset) * 40, width: 520, height: 18) }
    let (doc, clean) = try imageTranslation(lines: lines, world: world)
    defer { doc.close(); clean() }
    doc.translateAll()
    await waitUntil { doc.phase == .done }
    let calls = world.requests.withLock { $0 }
    for id in [1, 4] {
        #expect(calls.first { $0.text == samples[id] }?.source == TargetLanguageRule.english)
    }
    for id in [2, 3] {
        #expect(!calls.contains { $0.text == samples[id] })
        #expect(doc.states[id] == .translated(samples[id]))
    }
    for id in [5, 6] {
        #expect(calls.contains { $0.text == samples[id] && $0.source != TargetLanguageRule.english })
    }
    doc.pickSource("fr")
    await waitUntil { doc.phase == .done }
    #expect(world.requests.withLock { $0.last { $0.text == samples[1] }?.source } == Locale.Language(identifier: "fr"))
}

@MainActor
@Test func correctingAnImageDoesNotResendUnchangedParagraphsOrAlterCapturedPixels() async throws {
    let world = EchoWorld()
    let (doc, clean) = try imageTranslation(lines: sevenParagraphs, world: world)
    defer { doc.close(); clean() }
    let raw = try #require(doc.image.dataProvider?.data) as Data
    doc.startIfNeeded()
    #expect(!doc.correct(.original, at: 0, text: "Too early"))
    await waitUntil { doc.canSave }
    try #require(doc.canCorrect)
    let aligned = doc.blocks[3].lines
    let previous = try #require(doc.rendered)
    #expect(!doc.correct(.translated, at: 0, text: "   "))
    #expect(!doc.correct(.original, at: -1, text: "Invalid"))
    #expect(doc.correct(.translated, at: 2, text: "本地改写"))
    #expect(doc.editedTranslations == [2])
    #expect(doc.translatedText.contains("本地改写"))
    await waitUntil { doc.canSave }
    #expect(doc.rendered !== previous)
    #expect(world.requests.withLock { $0.count } == 7)
    #expect(doc.correct(.original, at: 3, text: "  This line is different.  "))
    #expect(!doc.correct(.original, at: 3, text: "Already working"))
    await waitUntil { doc.canSave }
    #expect(doc.blocks[3].lines == aligned)
    #expect(doc.originalText.contains("This line is different.") && doc.speechRequest(.original)?.text == doc.originalText)
    #expect(doc.translatedText.contains("This line is different."))
    #expect(doc.translatedText.contains("本地改写"))
    #expect(doc.editedTranslations == [2])
    #expect(world.requests.withLock { $0.dropFirst(7).map(\.text) } == ["This line is different."])
    #expect((doc.image.dataProvider?.data as Data?) == raw)
    doc.close()
    doc.reopen()
    doc.startIfNeeded()
    #expect(doc.translatedText.contains("本地改写"))
    #expect(doc.speechRequest(.translation)?.text == doc.translatedText)
    #expect(world.requests.withLock { $0.count } == 8)
    doc.retranslate(paragraph: nil)
    doc.retranslate(paragraph: 3)
    await doc.task?.value
    #expect(world.requests.withLock { $0.count } == 14 && doc.editedTranslations == [2])
    #expect(doc.translatedText.contains("本地改写") && doc.originalText.contains("This line is different."))
    doc.retranslate(paragraph: 2, replacingEdits: true)
    await doc.task?.value
    #expect(world.requests.withLock { $0.count } == 15 && doc.editedTranslations.isEmpty)
    #expect((doc.image.dataProvider?.data as Data?) == raw)
}

@MainActor
@Test func draftSurvivesViewChangesWithoutBecomingAnEngineRequestOrCopiedText() async throws {
    let world = EchoWorld()
    let (doc, clean) = try imageTranslation(lines: sevenParagraphs, world: world)
    defer { doc.close(); clean() }
    doc.startIfNeeded()
    await waitUntil { doc.canSave }
    doc.setViewMode(.text)
    let draft = ImageTranslation.Draft(index: 3, side: .original, text: "An unfinished local edit")
    doc.toggleSpeech(.original)
    #expect(doc.speech.phase(for: doc, side: .original) == .preparing)
    doc.draft = draft
    #expect(doc.speech.phase(for: doc, side: .original) == .idle && doc.speechRequest(.translation) == nil)
    doc.setViewMode(.compare)
    doc.close()
    doc.reopen()
    doc.startIfNeeded()
    doc.setViewMode(.text)
    #expect(doc.draft == draft)
    #expect(!doc.originalText.contains(draft.text))
    #expect(world.requests.withLock { $0.count } == 7)
    doc.pickSource("fr")
    #expect(doc.draft == nil)
    await waitUntil { doc.canSave }
    #expect(world.requests.withLock { !$0.contains { $0.text == draft.text } })
}

@Test func translatedImageRetainsBothEdgesOfASmoothGradient() throws {
    let width = 206, height = 76
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    for y in 0..<height {
        let left = PixelColor(red: UInt8(y + 5), green: 10, blue: 10)
        let right = PixelColor(red: UInt8(y + 65), green: 10, blue: 10)
        let gradient = try #require(CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                             colors: [left.cgColor, right.cgColor] as CFArray, locations: nil))
        context.saveGState()
        context.clip(to: CGRect(x: 0, y: y, width: width, height: 1))
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: 0), options: [])
        context.restoreGState()
    }
    context.setFillColor(PixelColor.white.cgColor)
    context.fill(CGRect(x: 25, y: 23, width: 30, height: 25))
    let source = try #require(context.makeImage())
    let pixels = try #require(PixelBitmap(source))
    let block = ImageTextBlock(lines: [line("Source", x: 10, y: 16, width: 186, height: 44)])
    let rendered = try #require(TranslatedImageRenderer.render(source, bitmap: pixels, blocks: [(block, .translated("字"))]))
    let translated = try #require(PixelBitmap(rendered.image))
    for x in [85, 130, 178] {
        for y in [16, 38, 59] {
            let error = abs(Int(pixels.color(x: x, y: y).red) - Int(translated.color(x: x, y: y).red))
            #expect(error <= 3)
        }
    }
    #expect(translated.color(x: 200, y: 38) == pixels.color(x: 200, y: 38))
}

@MainActor @Test func transcriptSelectAllIncludesOffscreenParagraphsAndKeepsColumnsSeparate() async throws {
    let (doc, cleanUp) = try imageTranslation(lines: sevenParagraphs, world: EchoWorld())
    defer { cleanUp() }
    doc.setViewMode(.text)
    doc.translateAll()
    await waitUntil { doc.phase == .done }
    try #require(doc.blocks.count == 7 && doc.phase == .done)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    func row(_ index: Int, side: ImageTranslation.ImageSide) throws -> ResultTextView {
        let text = try #require(doc.transcriptText(side, at: index))
        let view = ResultTextView(frame: CGRect(x: 0, y: 0, width: 300, height: 30))
        view.display(text, generation: index, original: side == .original, highlight: nil)
        view.copyDestination = board
        doc.transcriptSelection.attach(view, at: .init(side: side, index: index))
        return view
    }
    let left = try row(1, side: .original)
    let right = try row(2, side: .translated)
    left.selectAll(nil)
    let source = doc.blocks.map(\.text).joined(separator: "\n\n")
    #expect(doc.selection?.text == source)
    left.copy(nil)
    #expect(board.string(forType: .string) == source)
    let last = try row(6, side: .original)
    #expect(last.selectedRange().length == last.string.utf16.count)
    #expect(last.selectedText == source)
    #expect(right.selectedText == nil)
    right.selectAll(nil)
    right.copy(nil)
    #expect(doc.selection?.side == .translated)
    #expect(!doc.translateSelection())
    #expect(board.string(forType: .string) == doc.blocks.indices.compactMap { doc.transcriptText(.translated, at: $0) }.joined(separator: "\n\n"))
    #expect(left.selectedText == nil && last.selectedText == nil)
    left.setSelectedRange(NSRange(location: 0, length: 9))
    #expect(doc.selection?.text == "Paragraph")
    #expect(right.selectedText == nil)
    left.setSelectedRanges([NSValue(range: NSRange(location: 0, length: 3)), NSValue(range: NSRange(location: 4, length: 5))],
                           affinity: .downstream, stillSelecting: false)
    let reattached = try row(1, side: .original)
    #expect(reattached.selectedRanges == left.selectedRanges)
    #expect(doc.selection?.text == "Par\ngraph")
    reattached.copy(nil)
    #expect(board.string(forType: .string) == "Par\ngraph")
    doc.draft = .init(index: 1, side: .original, text: left.string)
    #expect(doc.selection == nil && left.selectedText == nil)
    doc.draft = nil
    doc.setViewMode(.compare)
    #expect(doc.selection == nil)
}

private struct HeldReader: ImageTextReading {
    let gate: AsyncStream<Void>
    func lines(in image: CGImage) async throws -> [RecognizedLine] {
        for await _ in gate {}
        return [line("macOS 26", x: 20, y: 10, width: 320, height: 20)]
    }
}

private final class CountedImageReader: ImageTextReading, Sendable {
    let reads = Mutex(0)
    let lines: [RecognizedLine]
    init(_ lines: [RecognizedLine]) { self.lines = lines }
    func lines(in image: CGImage) async throws -> [RecognizedLine] {
        reads.withLock { $0 += 1 }
        return lines
    }
}

@MainActor
@Suite struct LocalTextCaptureTests {
    private func withWorkspace(_ lines: [RecognizedLine] = sevenParagraphs,
                               run: @MainActor (ImageWorkspace, SettingsStore, NSPasteboard, CountedImageReader, EchoWorld) async throws -> Void) async throws {
        let world = EchoWorld()
        let (workspace, store, board, reader, _, cleanUp) = try imageWorkspace(lines, world: world, preferred: .googleCloud)
        defer { cleanUp() }
        store.imageViewMode = .translated
        try await run(workspace, store, board, reader, world)
    }

    private func openEarly(in workspace: ImageWorkspace, gate: AsyncStream<Void>, word: CGPoint? = nil) throws -> ImageTranslation {
        let early = RegionReader(ready: [line("macos 26", x: 20, y: 10, width: 320, height: 20)], pending: nil, direct: HeldReader(gate: gate))
        return workspace.open(try StubImages.sample(), origin: .capture, purpose: .selectText, head: CaptureHead(reader: early, word: word))
    }

    @Test(arguments: [("none", "macOS 26"), ("selection", "macos 26"), ("drag", "macos 26"), ("view", "macos 26")])
    func aCloserReadingReplacesOnlyTextTheUserHasNotTouched(touch: String, expected: String) async throws {
        try await withWorkspace { workspace, _, _, _, _ in
            let (gate, hold) = AsyncStream<Void>.makeStream()
            let doc = try openEarly(in: workspace, gate: gate)
            defer { doc.close() }
            if touch == "drag" { doc.canvasIsTracking = { true } }
            doc.startIfNeeded()
            while doc.phase == .reading { await Task.yield() }
            if touch == "view" { doc.setViewMode(.text); doc.setViewMode(.compare) }
            if touch == "selection" { doc.selectCanvas("macos", side: .original, ranges: [NSRange(location: 0, length: 5)]) }
            hold.finish()
            await doc.task?.value
            #expect(doc.originalText == expected)
        }
    }

    @Test func aClickedWordCopiesOnlyItselfAndNothingWhenItIsMissed() async throws {
        try await withWorkspace { workspace, store, board, _, _ in
            store.copiesCapturedText = true
            let word = CGPoint(x: 60, y: 20)
            for (found, copied) in [(false, nil), (true, "macos")] as [(Bool, String?)] {
                let doc = try openEarly(in: workspace, gate: AsyncStream { $0.finish() }, word: word)
                defer { doc.close() }
                doc.startIfNeeded()
                await doc.task?.value
                #expect(board.string(forType: .string) == nil)
                doc.selectPickedWord {
                    #expect($0 == word)
                    if found { doc.selectCanvas("macos", side: .original) }
                    return found
                }
                #expect(board.string(forType: .string) == copied)
            }
        }
    }

    @Test func noTextStillLeavesAPasteableScreenshot() async throws {
        try await withWorkspace([]) { workspace, store, board, _, _ in
            let capture = workspace.open(try StubImages.sample(), origin: .capture)
            capture.startIfNeeded()
            await capture.task?.value
            await capture.copyTask?.value
            #expect(capture.phase == .noText)
            #expect(capture.translatedText.isEmpty)
            #expect(board.data(forType: .png) != nil)
            #expect(workspace.lastCapture === capture)
            workspace.forget()
            #expect(workspace.lastCapture == nil)
            #expect(board.data(forType: .png) != nil)
            store.copiesCapturedText = true
            let before = board.changeCount
            let picked = workspace.open(try StubImages.sample(), origin: .capture, purpose: .selectText)
            picked.startIfNeeded()
            await picked.task?.value
            #expect(picked.phase == .noText && board.changeCount == before)
        }
    }

    @Test func returnCopiesTheRestoredSelectionWhenWindowHasFocusButNeverInAnEditor() async throws {
        let lines = [line("Maple 42", x: 20, y: 10, width: 320, height: 20)]
        try await withWorkspace(lines) { workspace, _, board, _, _ in
            let doc = workspace.open(try StubImages.sample(), origin: .capture, purpose: .selectText)
            defer { doc.close() }
            doc.startIfNeeded()
            await doc.task?.value
            let host = imageWindow(doc)
            host.pasteboard = board
            defer { host.close() }
            let win = try #require(host.window)
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
            ))
            let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 144, height: 32))
            win.contentView?.addSubview(editor)
            try #require(win.makeFirstResponder(editor))
            doc.selectCanvas("Maple", side: .original, ranges: [NSRange(location: 0, length: 5)])
            let change = board.changeCount
            _ = win.performKeyEquivalent(with: event)
            #expect(board.changeCount == change)
            try #require(win.makeFirstResponder(nil) && win.firstResponder === win)
            try #require(doc.selection?.text == "Maple")
            let handled = win.performKeyEquivalent(with: event)
            #expect(handled)
            #expect(board.string(forType: .string) == "Maple")
            doc.reopen()
            doc.dismissSelection()
            #expect(win.performKeyEquivalent(with: event))
            #expect(board.string(forType: .string) == "Maple 42")
        }
    }

    @Test func switchingBetweenTheImageAndTextPreservesTheExactOccurrenceAndMultipleLines() async throws {
        let lines = [
            line("🌲 Maple 42", x: 20, y: 10, width: 320, height: 20),
            line("Cafe\u{301} Maple 42", x: 20, y: 80, width: 320, height: 20),
            line("The last stop", x: 20, y: 150, width: 320, height: 20)
        ]
        try await withWorkspace(lines) { workspace, _, board, reader, world in
            let change = board.changeCount
            let doc = workspace.open(try StubImages.sample(), origin: .capture, purpose: .selectText)
            defer { doc.close() }
            doc.startIfNeeded()
            await doc.task?.value
            try #require(doc.blocks.count == 3)
            @MainActor func canvas() -> SideBySideView {
                let size = CGSize(width: 720, height: 320)
                let host = SideBySideView(imageSize: size, pixelSize: size)
                let panes = SideBySideImages(translation: doc)
                panes.connect(host)
                panes.update(host)
                return host
            }
            let pane = canvas()
            let text = doc.originalText as NSString
            let last = text.range(of: "Maple", options: .backwards)
            let source = try #require(pane.original.textLayer.textViews.first)
            source.setSelectedRange(last)
            #expect(doc.textToCopy == "Maple")
            doc.setViewMode(.text)
            try #require(doc.textToCopy == "Maple")
            @MainActor func row(_ index: Int) throws -> ResultTextView {
                let item = ResultTextView(frame: CGRect(x: 0, y: 0, width: 320, height: 30))
                let value = try #require(doc.transcriptText(.original, at: index))
                item.display(value, generation: index, original: true, highlight: nil)
                doc.transcriptSelection.attach(item, at: .init(side: .original, index: index))
                return item
            }
            let firstRow = try row(0)
            let secondRow = try row(1)
            #expect(firstRow.selectedRange().length == 0)
            #expect(secondRow.selectedRange() == (secondRow.string as NSString).range(of: "Maple"))
            #expect(doc.correct(.original, at: 0, text: "Long corrected title"))
            secondRow.setSelectedRange((secondRow.string as NSString).range(of: "42"))
            doc.setViewMode(.compare)
            let again = canvas()
            let view = try #require(again.original.textLayer.textViews.first)
            #expect(view.selectedRange() == text.range(of: "42", options: .backwards))
            let multi = NSRange(location: last.location, length: text.length - last.location - 2)
            view.setSelectedRange(multi)
            doc.setViewMode(.text)
            let finalRow = try row(2)
            #expect(finalRow.selectedText == text.substring(with: multi))
            doc.setViewMode(.compare)
            let restored = canvas()
            #expect(restored.original.textLayer.selectedRanges == [multi])
            doc.dismissSelection()
            doc.setViewMode(.text)
            #expect(doc.selection == nil && doc.textToCopy == doc.originalText)
            #expect(board.changeCount == change && reader.reads.withLock { $0 } == 1)
            #expect(world.requests.withLock { $0.isEmpty })
        }
    }

    @Test func autoDetectUsesTheTicketForANameButOnlySubmitsTheSelection() async throws {
        let ticket = [
            line("Vancouver to Jasper", x: 10, y: 10),
            line("Enjoy Rocky Mountain views along the way.", x: 10, y: 140)
        ]
        try await withWorkspace(ticket) { workspace, store, _, _, world in
            let doc = workspace.open(try StubImages.sample(), origin: .capture, purpose: .selectText)
            defer { doc.close() }
            doc.startIfNeeded()
            await doc.task?.value
            doc.selectCanvas("Jasper", side: .original)
            #expect(doc.translateSelection())
            await doc.controller.task?.value
            #expect(doc.controller.model.pickedSource == nil)
            #expect(doc.controller.model.detectedSource == "en")
            let requests = world.requests.withLock { $0 }
            #expect(!requests.isEmpty)
            #expect(requests.allSatisfy { $0.text == "Jasper" && $0.source == TargetLanguageRule.english })
            #expect(store.translations.analysis(for: "Jasper") == nil)
        }
    }

    @Test func copyAndReopenAreLocalUntilTheUserExplicitlyTranslates() async throws {
        try await withWorkspace { workspace, store, board, reader, world in
            board.setString("owner", forType: .string)
            let before = board.changeCount
            let doc = workspace.open(try StubImages.sample(), origin: .capture, purpose: .selectText)
            defer { doc.close() }
            #expect(!store.copiesCapturedText && doc.copyTask == nil && store.copiesCaptures)
            #expect(doc.viewMode == .compare && doc.selectingText)
            doc.startIfNeeded()
            await doc.task?.value
            #expect(doc.phase == .selectable && !doc.painting && doc.rendered == nil)
            #expect(doc.states.isEmpty && doc.translatedText.isEmpty && doc.readyEngines.isEmpty)
            #expect(!doc.canSave && !doc.canCorrect && !doc.translateSelection())
            doc.setViewMode(.translated)
            #expect(doc.viewMode == .compare)
            doc.setViewMode(.text)
            #expect(store.imageViewMode == .translated)
            #expect(doc.textToCopy == sevenParagraphs.map(\.text).joined(separator: "\n\n"))
            #expect(doc.speechRequest(.original) != nil && doc.speechRequest(.translation) == nil)
            #expect(doc.correct(.original, at: 0, text: "Corrected on device"))
            #expect(doc.textToCopy.hasPrefix("Corrected on device"))
            #expect(doc.phase == .selectable && !doc.correct(.translated, at: 0, text: "No translation"))
            doc.selectTranscript("number 1", at: 1, side: .original)
            #expect(doc.textToCopy == "number 1")
            doc.close()
            #expect(workspace.lastCapture === doc)
            doc.reopen()
            doc.startIfNeeded()
            #expect(doc.selection == nil && doc.selectingText && doc.viewMode == .text)
            #expect(doc.transcriptText(.original, at: 0) == "Corrected on device")
            #expect(board.changeCount == before && reader.reads.withLock { $0 } == 1)
            #expect(world.requests.withLock { $0.isEmpty })
            doc.selectTranscript("number 1", at: 1, side: .original)
            #expect(doc.translateSelection())
            await doc.controller.task?.value
            let submitted = world.requests.withLock { $0.map(\.text) }
            // WHY: A slow translation may also start one speculative local preview.
            let engines = world.engines.withLock { $0 }
            #expect(engines.filter { $0 == .googleCloud }.count == 1)
            #expect(engines.filter { $0 == .apple }.count <= 1)
            #expect(submitted == Array(repeating: "number 1", count: engines.count))
            #expect(doc.selectingText && doc.rendered == nil)
            doc.translateAll()
            await waitUntil { doc.phase == .done && doc.canSave }
            #expect(doc.canSave && !doc.selectingText && doc.viewMode == .translated)
            #expect(world.requests.withLock { $0.count } == submitted.count + sevenParagraphs.count)
            #expect(world.requests.withLock { $0.contains { $0.text == "Corrected on device" } })
            #expect(reader.reads.withLock { $0 } == 1 && board.changeCount == before)
        }
    }

    @Test func automaticCopyOnlyAppliesToAFreshUninterruptedScreenRead() async throws {
        let lines = [line("First line", x: 20, y: 15), line("second line", x: 20, y: 40)]
        try await withWorkspace(lines) { workspace, store, board, _, world in
            let image = try StubImages.sample()
            store.copiesCapturedText = true
            let doc = workspace.open(image, origin: .capture, purpose: .selectText)
            doc.startIfNeeded()
            await doc.task?.value
            #expect(board.string(forType: .string) == "First line\nsecond line")
            #expect(board.data(forType: .png) == nil)
            doc.close()
            board.clearContents()
            board.setString("newer", forType: .string)
            let before = board.changeCount
            doc.reopen()
            doc.startIfNeeded()
            doc.close()
            for origin in [ImageOrigin.sample, .clipboard] {
                let other = workspace.open(image, origin: origin, purpose: .selectText)
                other.startIfNeeded()
                await other.task?.value
                other.close()
            }
            #expect(board.changeCount == before && workspace.lastCapture === doc)
            let delayed = workspace.open(image, origin: .capture, purpose: .selectText)
            delayed.startIfNeeded()
            board.clearContents()
            board.setString("copied while recognizing", forType: .string)
            await delayed.task?.value
            #expect(delayed.copyState == .newerCopy && board.string(forType: .string) == "copied while recognizing")
            delayed.close()
            let interrupted = workspace.open(image, origin: .capture, purpose: .selectText)
            interrupted.startIfNeeded()
            var hasPendingClick = true
            interrupted.clearCanvasSelection = { hasPendingClick = false }
            interrupted.close()
            #expect(!hasPendingClick)
            interrupted.reopen()
            #expect(interrupted.phase == .paused)
            interrupted.resume()
            await interrupted.task?.value
            #expect(interrupted.phase == .selectable && board.string(forType: .string) == "copied while recognizing")
            interrupted.close()
            #expect(world.requests.withLock { $0.isEmpty })
        }
    }
}

@MainActor @Test(arguments: aiEngines)
func failedAIBlocksNeverMixInAppleAnswers(kind: EngineKind) async throws {
    let world = EchoWorld(failing: [kind])
    let (translation, cleanUp) = try imageTranslation(lines: sevenParagraphs, world: world, preferred: kind)
    defer { cleanUp() }
    translation.translateAll()
    await waitUntil { if case .problem = translation.phase { true } else { translation.phase == .done } }
    #expect(translation.phase == .problem(PopoverProblem(EngineError.network("offline"))))
    #expect(translation.states.allSatisfy { $0 == .failed })
    #expect(translation.translatedText.isEmpty)
    #expect(translation.fallbackNote == nil)
    #expect(world.engines.withLock { Set($0) } == [kind])
    #expect(world.requests.withLock { $0.allSatisfy { !$0.isTermLookup } })
    translation.pickEngine(.apple)
    await waitUntil { translation.phase == .done }
    #expect(translation.translatedText.hasPrefix("apple/zh-Hans: "))
}
