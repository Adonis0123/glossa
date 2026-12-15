import AppKit
import CoreGraphics
import CoreText
import Foundation
import GlossaCore
import Synchronization
import Testing
@testable import Glossa

private func line(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat = 200, height: CGFloat = 20) -> RecognizedLine {
    RecognizedLine(text: text, box: CGRect(x: x, y: y, width: width, height: height))
}

// MARK: - Lines → paragraphs

@Test func noLinesMeansNoBlocks() {
    #expect(ImageTextBlocks.blocks(from: []).isEmpty)
    #expect(ImageTextBlocks.blocks(from: [line("   ", x: 0, y: 0), line("x", x: 0, y: 40, width: 0)]).isEmpty)
}

@Test func singleLineIsOneBlock() {
    let blocks = ImageTextBlocks.blocks(from: [line("Hello world", x: 10, y: 10, width: 300, height: 24)])
    #expect(blocks.count == 1)
    #expect(blocks[0].text == "Hello world")
    #expect(blocks[0].box == CGRect(x: 10, y: 10, width: 300, height: 24))
    #expect(blocks[0].lineHeight == 24)
}

@Test func adjacentLinesFormOneParagraphAndRejoinHyphenatedWords() {
    let blocks = ImageTextBlocks.blocks(from: [
        line("The quick brown fox jumps over the", x: 20, y: 100, width: 380),
        line("lazy dog. Machine transla-", x: 20, y: 126, width: 300),
        line("tion works line by line.", x: 22, y: 152, width: 260),
    ])
    #expect(blocks.count == 1)
    #expect(blocks[0].text == "The quick brown fox jumps over the lazy dog. Machine translation works line by line.")
    #expect(blocks[0].box == CGRect(x: 20, y: 100, width: 380, height: 72))
}

@Test func keepsHyphensThatAreNotLineBreaks() {
    let blocks = ImageTextBlocks.blocks(from: [line("Pages 10 -", x: 0, y: 0), line("20 are new", x: 0, y: 24)])
    #expect(blocks[0].text == "Pages 10 - 20 are new")
}

@Test func largeGapsAndHeadingsStartNewParagraphs() {
    let blocks = ImageTextBlocks.blocks(from: [
        line("A big heading", x: 20, y: 0, width: 400, height: 44),
        line("Body text right under it", x: 20, y: 50, width: 400, height: 18),
        line("Second paragraph far below", x: 20, y: 120, width: 400, height: 18),
    ])
    #expect(blocks.map(\.text) == ["A big heading", "Body text right under it", "Second paragraph far below"])
}

@Test func aShortTitleAboveALongerLineStaysSeparate() {
    let blocks = ImageTextBlocks.blocks(from: [
        line("Accessibility", x: 130, y: 350, width: 150, height: 26),
        line("Reads the text under the pointer and the selection.", x: 130, y: 380, width: 580, height: 24),
        line("It never leaves your Mac.", x: 130, y: 406, width: 300, height: 24),
    ])
    #expect(blocks.map(\.text) == ["Accessibility", "Reads the text under the pointer and the selection. It never leaves your Mac."])
}

@Test func twoColumnsStaySeparateAndReadLeftThenRight() {
    let blocks = ImageTextBlocks.blocks(from: [
        line("right one", x: 400, y: 10),
        line("left one", x: 10, y: 10),
        line("right two", x: 400, y: 34),
        line("left two", x: 10, y: 34),
    ])
    #expect(blocks.map(\.text) == ["left one left two", "right one right two"])
}

@Test func adjacentFieldsKeepValuesNextToTheirLabelsWithoutTranslatingCodes() {
    let lines = [
        line("Time", x: 2, y: 5, width: 50, height: 18), line("Code", x: 150, y: 7, width: 65, height: 20),
        line("09:24", x: 0, y: 40, width: 82, height: 30), line("GL82", x: 150, y: 39, width: 74, height: 25),
    ]
    for input in [lines, lines.reversed()] {
        let blocks = ImageTextBlocks.blocks(from: input)
        #expect(blocks.map(\.text) == ["Time", "09:24", "Code", "GL82"])
        #expect(blocks.filter { ImageLanguage.isLiteral($0.text) }.map(\.text) == ["09:24", "GL82"])
    }
}

@Test func cjkLinesJoinWithoutSpaces() {
    let blocks = ImageTextBlocks.blocks(from: [line("今天天气", x: 0, y: 0), line("很好。", x: 0, y: 24), line("Glossa 很好用", x: 0, y: 48)])
    #expect(blocks[0].text == "今天天气很好。Glossa 很好用")
}

@Test func tinyAndWideBoxesStillMakeBlocks() {
    let blocks = ImageTextBlocks.blocks(from: [
        line("tiny", x: 0, y: 0, width: 6, height: 2),
        line("a very long single line banner", x: 0, y: 100, width: 1200, height: 30),
    ])
    #expect(blocks.count == 2)
    #expect(blocks[1].box.width > blocks[1].box.height)
}

// MARK: - Colours

private let white = PixelColor.white
private let black = PixelColor.black

@Test func backgroundIsTheMedianOfTheRing() {
    let ring = Array(repeating: white, count: 9) + [black, PixelColor(red: 255, green: 0, blue: 0)]
    #expect(ImageColors.background(ring: ring) == white)
    #expect(ImageColors.background(ring: []) == white)
}

@Test func foregroundKeepsTheOriginalTextColourWhenItReads() {
    let grey = PixelColor(red: 40, green: 40, blue: 40)
    #expect(ImageColors.foreground(on: white, inside: [white, white, grey]) == grey)
    // Light text on a dark banner: the lightest pixel wins.
    let navy = PixelColor(red: 10, green: 20, blue: 60)
    let cream = PixelColor(red: 250, green: 240, blue: 220)
    #expect(ImageColors.foreground(on: navy, inside: [navy, cream, navy]) == cream)
}

@Test func foregroundFallsBackToBlackOrWhiteWhenContrastIsLow() {
    let paleGrey = PixelColor(red: 235, green: 235, blue: 235)
    #expect(ImageColors.foreground(on: white, inside: [white, paleGrey]) == black)
    let charcoal = PixelColor(red: 30, green: 30, blue: 30)
    #expect(ImageColors.foreground(on: black, inside: [charcoal]) == white)
    #expect(ImageColors.foreground(on: black, inside: []) == white)
}

/// A white 10×10 bitmap with a black 4×4 square at (3, 3).
private func squareBitmap() -> PixelBitmap {
    var bytes = [UInt8](repeating: 255, count: 10 * 10 * 4)
    for y in 3..<7 {
        for x in 3..<7 {
            let i = (y * 10 + x) * 4
            bytes[i] = 0; bytes[i + 1] = 0; bytes[i + 2] = 0
        }
    }
    return PixelBitmap(width: 10, height: 10, bytes: bytes)
}

@Test func ringAndInsideSamplesComeFromTheRightPixels() {
    let bitmap = squareBitmap()
    let box = CGRect(x: 3, y: 3, width: 4, height: 4)
    let ring = bitmap.ring(around: box, thickness: 1)
    #expect(ring.count == 6 * 6 - 16)
    #expect(ring.allSatisfy { $0 == white })
    #expect(bitmap.samples(inside: box).allSatisfy { $0 == black })
    // Boxes at or beyond the edge are clipped instead of crashing.
    #expect(bitmap.ring(around: CGRect(x: 0, y: 0, width: 2, height: 2), thickness: 2).count == 4 * 4 - 4)
    #expect(bitmap.ring(around: CGRect(x: 50, y: 50, width: 4, height: 4)).isEmpty)
    #expect(bitmap.samples(inside: CGRect(x: 50, y: 50, width: 4, height: 4)).isEmpty)
}

@Test func bitmapReadsAnImageTopRowFirst() throws {
    let image = try StubImages.sample()
    let bitmap = try #require(PixelBitmap(image))
    #expect(bitmap.width == image.width)
    // A dark banner across the top, light paper below it.
    #expect(bitmap.color(x: 2, y: 2).luminance < 0.3)
    #expect(bitmap.color(x: 2, y: image.height - 2).luminance > 0.9)
}

// MARK: - Text layout

/// Text wraps at `0.5 × size` per character; each line is `1.2 × size` tall.
private func fakeMeasure(_ text: String, _ size: CGFloat, _ bold: Bool, _ width: CGFloat) -> CGSize {
    let natural = CGFloat(text.count) * size * 0.5
    let lines = max(1, (natural / max(width, 1)).rounded(.up))
    return CGSize(width: min(natural, width), height: lines * size * 1.2)
}

private func item(_ text: String, box: CGRect, lineHeight: CGFloat = 20, lines: Int = 1) -> TextLayout.Item {
    TextLayout.Item(box: box, lineHeight: lineHeight, text: text, bold: false, lineCount: lines)
}

@Test func keepsTheOriginalSizeInsideTheBox() {
    let box = CGRect(x: 10, y: 10, width: 200, height: 24)
    let placement = TextLayout.fit(item("Hello", box: box), free: box.insetBy(dx: 0, dy: 0), measure: fakeMeasure)
    #expect(placement == TextLayout.Placement(rect: box, fontSize: 16, bold: false, overflows: false))
}

@Test func aShortLabelGrowsToTheRightBeforeShrinking() {
    // "Granted" → a longer translation in a badge-sized box with free space to its right.
    let box = CGRect(x: 0, y: 0, width: 60, height: 24)
    let free = CGRect(x: 0, y: 0, width: 300, height: 24)
    let placement = TextLayout.fit(item(String(repeating: "x", count: 20), box: box), free: free, measure: fakeMeasure)
    #expect(placement.fontSize == 16)
    #expect(placement.rect == CGRect(x: 0, y: 0, width: 160, height: 24))
    #expect(!placement.overflows)
}

@Test func aParagraphGrowsDownwardInItsColumnFirst() {
    let box = CGRect(x: 0, y: 0, width: 200, height: 48)
    let free = CGRect(x: 0, y: 0, width: 400, height: 200)
    let text = String(repeating: "y", count: 60) // 3 lines of 25 characters at 16 px in 200 px
    let placement = TextLayout.fit(item(text, box: box, lines: 2), free: free, measure: fakeMeasure)
    #expect(placement.fontSize == 16)
    #expect(placement.rect.width == 200)
    #expect(abs(placement.rect.height - 3 * 16 * 1.2) < 0.01)
}

@Test func shrinksOnlyToTheMinimumThenOverflowsDownward() {
    let box = CGRect(x: 0, y: 0, width: 100, height: 24)
    let placement = TextLayout.fit(item(String(repeating: "z", count: 300), box: box), free: box, measure: fakeMeasure)
    // 70% of the 20 px line height, above the 11 px floor.
    #expect(placement.fontSize == 14)
    #expect(placement.overflows)
    #expect(placement.rect.minY == box.minY && placement.rect.height > box.height)

    // Large originals stop at 70% of their line height, not at 11 px.
    let big = CGRect(x: 0, y: 0, width: 100, height: 44)
    let title = TextLayout.fit(item(String(repeating: "z", count: 300), box: big, lineHeight: 40), free: big, measure: fakeMeasure)
    #expect(title.fontSize == 28)
    #expect(TextLayout.minimumSize(lineHeight: 40) == 28)
    #expect(TextLayout.minimumSize(lineHeight: 10) == 11)
}

@Test func tinyOriginalsAreDrawnAtTheMinimumSize() {
    let box = CGRect(x: 0, y: 0, width: 6, height: 2)
    let placement = TextLayout.fit(item("hi", box: box, lineHeight: 2), free: box, measure: fakeMeasure)
    #expect(placement.fontSize == 11)
}

@Test func freeSpaceStopsAtTheNextBlockOrTheEdge() {
    let bounds = CGRect(x: 0, y: 0, width: 500, height: 400)
    let box = CGRect(x: 10, y: 10, width: 100, height: 20)
    let beside = CGRect(x: 300, y: 12, width: 80, height: 20)
    let below = CGRect(x: 50, y: 100, width: 200, height: 20)
    let farBelowRight = CGRect(x: 400, y: 60, width: 50, height: 20)
    let free = TextLayout.freeSpace(for: box, obstacles: [box, beside, below, farBelowRight], bounds: bounds)
    #expect(free == CGRect(x: 10, y: 10, width: 300 - 4 - 10, height: 100 - 4 - 10))
    let alone = TextLayout.freeSpace(for: box, obstacles: [box], bounds: bounds)
    #expect(alone == CGRect(x: 10, y: 10, width: 500 - 4 - 10, height: 400 - 4 - 10))
}

@Test func blocksOfOneVisualGroupShareAFontSize() {
    #expect(TextLayout.groups([20, 21, 22.5, 40]) == [0, 0, 1, 2])
    // A bold badge and a regular paragraph of the same height do not share a size.
    #expect(TextLayout.groups([20, 20, 21], bold: [false, true, false]) == [0, 1, 0])
    let bounds = CGRect(x: 0, y: 0, width: 400, height: 400)
    let roomy = CGRect(x: 0, y: 0, width: 300, height: 24)
    let roomy2 = CGRect(x: 0, y: 40, width: 300, height: 24)
    let tight = CGRect(x: 0, y: 100, width: 100, height: 22)
    let title = CGRect(x: 0, y: 200, width: 300, height: 44)
    let long = String(repeating: "w", count: 60)
    // The tight block cannot grow: walls right of and below it.
    let walls = [CGRect(x: 104, y: 100, width: 10, height: 22), CGRect(x: 0, y: 126, width: 400, height: 10)]
    let alone = TextLayout.fit(item(long, box: tight, lineHeight: 21), free: tight, measure: fakeMeasure)
    #expect(alone.fontSize < 16)

    // Two roomy siblings and one cramped one: all three use the majority size; the cramped one extends downward.
    let items = [item("Short", box: roomy), item("Also short", box: roomy2), item(long, box: tight, lineHeight: 21), item("Title", box: title, lineHeight: 40)]
    let placements = TextLayout.plan(items, obstacles: [roomy, roomy2, tight, title] + walls, bounds: bounds, measure: fakeMeasure)
    #expect(placements[0].fontSize == 16 && placements[1].fontSize == 16 && placements[2].fontSize == 16)
    #expect(placements[2].overflows)
    #expect(placements[3].fontSize == 32)

    // When most siblings are cramped, the shared size is the smaller one.
    let cramped = [item(long, box: tight, lineHeight: 21), item(long, box: roomy, lineHeight: 20), item("Short", box: roomy2)]
    let tightRoomy = [CGRect(x: 104, y: 0, width: 10, height: 24), CGRect(x: 0, y: 30, width: 400, height: 4)]
    let shared = TextLayout.plan(cramped, obstacles: [tight, roomy, roomy2] + walls + tightRoomy, bounds: bounds, measure: fakeMeasure)
    #expect(Set(shared.map(\.fontSize)).count == 1)
    #expect(shared[2].fontSize < 16)

    // A taller member of a group never drops below 70% of its own line height for the group's sake.
    let mixed = [item(long, box: tight, lineHeight: 20), item(long, box: roomy, lineHeight: 20), item("Short", box: roomy2, lineHeight: 22)]
    let planned = TextLayout.plan(mixed, obstacles: [tight, roomy, roomy2] + walls + tightRoomy, bounds: bounds, measure: fakeMeasure)
    #expect(planned[2].fontSize >= TextLayout.minimumSize(lineHeight: 22))
}

@Test func textKitMeasuresLatinAndCJK() {
    let wrapped = TextLayout.textKitSize("The quick brown fox jumps over the lazy dog", size: 14, bold: false, width: 120)
    let oneLine = TextLayout.textKitSize("The quick brown fox jumps over the lazy dog", size: 14, bold: false, width: 2_000)
    #expect(wrapped.height > oneLine.height)
    #expect(wrapped.width <= 120)
    let cjk = TextLayout.textKitSize("敏捷的棕色狐狸跳过了那只懒狗，然后继续向前跑。", size: 14, bold: false, width: 80)
    #expect(cjk.height > TextLayout.textKitSize("敏捷的棕色狐狸", size: 14, bold: false, width: 2_000).height)
    #expect(TextLayout.textKitSize("Bold", size: 20, bold: true, width: 500).width
        > TextLayout.textKitSize("Bold", size: 20, bold: false, width: 500).width)
}

// MARK: - Weight

/// "Glossa Glossa" drawn at 30 px, regular or bold, black on white; returns the bitmap and the text box.
private func wordBitmap(bold: Bool) throws -> (PixelBitmap, CGRect) {
    let context = try #require(CGContext(
        data: nil, width: 300, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 300, height: 60))
    let string = TextLayout.attributed("Glossa Glossa", size: 30, bold: bold, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
    let line = CTLineCreateWithAttributedString(string)
    context.textPosition = CGPoint(x: 10, y: 18)
    CTLineDraw(line, context)
    let image = try #require(context.makeImage())
    let bitmap = try #require(PixelBitmap(image))
    return (bitmap, CGRect(x: 8, y: 8, width: 284, height: 40))
}

@Test func boldTextHasThickerStrokes() throws {
    let (regular, box) = try wordBitmap(bold: false)
    let (bold, _) = try wordBitmap(bold: true)
    let regularRatio = TextWeight.strokeRatio(in: regular, box: box, background: white, lineHeight: 36)
    let boldRatio = TextWeight.strokeRatio(in: bold, box: box, background: white, lineHeight: 36)
    #expect(boldRatio > regularRatio)
    #expect(TextWeight.isBold(strokeRatio: boldRatio, lineHeight: 36, typicalLineHeight: 36))
    #expect(!TextWeight.isBold(strokeRatio: regularRatio, lineHeight: 36, typicalLineHeight: 36))
    // No ink at all reads as regular.
    #expect(TextWeight.strokeRatio(in: squareBitmap(), box: CGRect(x: 0, y: 0, width: 2, height: 2), background: white, lineHeight: 10) == 0)
}

@Test func muchTallerLinesAreTitles() {
    #expect(TextWeight.isBold(strokeRatio: 0.12, lineHeight: 40, typicalLineHeight: 26))
    #expect(!TextWeight.isBold(strokeRatio: 0.12, lineHeight: 30, typicalLineHeight: 26))
}

@Test func theSampleHeadingIsBoldAndItsParagraphsAreNot() async throws {
    let image = try StubImages.sample()
    let bitmap = try #require(PixelBitmap(image))
    let blocks = ImageTranslation.markBold(ImageTextBlocks.blocks(from: try await StubImageTextReader().lines(in: image)), in: bitmap)
    #expect(blocks.map(\.isBold) == [true, false, false])
}

// MARK: - Rendering

/// A white 400×100 image with a black bar standing in for a line of text at (20, 30, 300, 40), origin top-left.
private func textBarImage() throws -> CGImage {
    let context = try #require(CGContext(
        data: nil, width: 400, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 400, height: 100))
    context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 20, y: 100 - 30 - 40, width: 300, height: 40))
    return try #require(context.makeImage())
}

@Test func translatedBlocksArePaintedWithTheSurroundingBackground() throws {
    let image = try textBarImage()
    let bitmap = try #require(PixelBitmap(image))
    let block = ImageTextBlock(lines: [RecognizedLine(text: "Welcome", box: CGRect(x: 20, y: 30, width: 300, height: 40))])
    #expect(bitmap.samples(inside: block.box).allSatisfy { $0 == black })

    let failed = try #require(TranslatedImageRenderer.render(image, bitmap: bitmap, blocks: [(block, .failed)])?.image)
    #expect(PixelBitmap(failed)?.samples(inside: block.box).allSatisfy { $0 == black } == true)

    let pending = try #require(PixelBitmap(TranslatedImageRenderer.render(image, bitmap: bitmap, blocks: [(block, .pending)])!.image))
    let dimmed = pending.color(x: 100, y: 50)
    #expect(dimmed.luminance > 0.2 && dimmed.luminance < 0.9)

    let translated = try #require(TranslatedImageRenderer.render(image, bitmap: bitmap, blocks: [(block, .translated("Hi"))])?.image)
    let after = try #require(PixelBitmap(translated))
    // Past the short translation the box is plain white background now, and the text is dark.
    #expect(after.samples(inside: CGRect(x: 200, y: 32, width: 110, height: 36)).allSatisfy { $0 == white })
    #expect(after.samples(inside: CGRect(x: 20, y: 30, width: 60, height: 40)).contains { $0.luminance < 0.2 })
}

// MARK: - Window size

@Test func windowFitsTwoCopiesOfTheImageWithinTheScreen() {
    let screen = CGSize(width: 1440, height: 900)
    let small = ImageWindowLayout.contentSize(image: CGSize(width: 400, height: 300), screen: screen)
    #expect(small == CGSize(width: 848, height: 482))

    let big = ImageWindowLayout.contentSize(image: CGSize(width: 2000, height: 1500), screen: screen)
    #expect(big.width <= screen.width * 0.9 && big.height <= screen.height * 0.9)
    let pane = CGSize(width: (big.width - ImageWindowLayout.chromeWidth) / 2, height: big.height - ImageWindowLayout.chromeHeight)
    #expect(abs(pane.width / pane.height - 2000.0 / 1500.0) < 0.02)

    #expect(ImageWindowLayout.contentSize(image: .zero, screen: screen) == ImageWindowLayout.minimum)
}

// MARK: - Translating an image

private struct FixedOCR: ImageTextReading {
    let lines: [RecognizedLine]
    func lines(in image: CGImage) async throws -> [RecognizedLine] { lines }
}

/// Echoes "<engine>/<target>: <text>" after a delay and records how many translations run at once.
private final class EchoWorld: Sendable {
    let running = Mutex(0)
    let maxRunning = Mutex(0)
    let requests = Mutex<[TranslationRequest]>([])
    let engines = Mutex<[EngineKind]>([])
    let delay: Duration
    let failing: Set<EngineKind>
    let failOnce = Mutex<Set<String>>([])
    init(delay: Duration = .milliseconds(20), failing: Set<EngineKind> = []) {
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

private struct EchoProvider: EngineProviding {
    let world: EchoWorld
    func engine(_ kind: EngineKind, settings: EngineSettings) -> any TranslationEngine { EchoEngine(kind: kind, world: world) }
    func status(of kind: EngineKind, settings: EngineSettings) async -> EngineStatus { kind == .apple ? .ready : .needsSetup("no") }
}

/// Seven one-line paragraphs, far enough apart not to merge.
private let sevenParagraphs = (0..<7).map { line("Paragraph number \($0) is here.", x: 20, y: CGFloat($0) * 40, width: 400, height: 18) }

@MainActor
private func imageTranslation(lines: [RecognizedLine], world: EchoWorld, preferred: EngineKind = .apple)
    throws -> (ImageTranslation, () -> Void) {
    let suite = "glossa-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    var environment = AppEnvironment.stubbed()
    environment.imageText = FixedOCR(lines: lines)
    environment.engines = EchoProvider(world: world)
    let store = SettingsStore(defaults: defaults)
    store.settings.engines.preferred = preferred
    let board = NSPasteboard(name: .init(suite))
    let translation = ImageTranslation(image: try StubImages.sample(size: CGSize(width: 720, height: 300)),
                                       environment: environment, store: store, clipboard: .init(board))
    return (translation, { board.releaseGlobally(); defaults.removePersistentDomain(forName: suite) })
}

@MainActor
private func waitUntil(_ condition: () -> Bool) async {
    for _ in 0..<300 where !condition() {
        try? await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor
@Test func translatesEveryParagraphAtMostThreeAtATime() async throws {
    let world = EchoWorld()
    let (translation, cleanUp) = try imageTranslation(lines: sevenParagraphs, world: world)
    defer { cleanUp() }
    translation.translateAll()
    // The painted image follows a moment after the last paragraph, off the main thread.
    await waitUntil { translation.phase == .done && translation.placedTexts.count == 7 }

    #expect(translation.phase == .done)
    #expect(translation.blocks.count == 7)
    #expect(world.maxRunning.withLock { $0 } <= ImageTranslation.maxConcurrentBlocks)
    #expect(world.maxRunning.withLock { $0 } > 1)
    #expect(translation.translatedText.components(separatedBy: "\n\n") == (0..<7).map { "apple/zh-Hans: Paragraph number \($0) is here." })
    #expect(translation.rendered != nil)
    #expect(translation.canSave)
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
    defer { try? FileManager.default.removeItem(at: file) }
    await #expect(throws: (any Error).self) {
        try await translation.save(to: file.appendingPathComponent("missing-directory.png"))
    }
    #expect(!translation.isSaving)
    #expect(translation.canSave)
    try await translation.save(to: file)
    let png = try #require(NSBitmapImageRep(data: Data(contentsOf: file)))
    #expect(png.pixelsWide == translation.image.width)
    #expect(png.pixelsHigh == translation.image.height)
    #expect(!translation.isSaving)
    translation.close()
    #expect(!translation.canSave)
}

@MainActor
@Test func paragraphsAppearAsTheyFinish() async throws {
    let world = EchoWorld(delay: .milliseconds(80))
    let (translation, cleanUp) = try imageTranslation(lines: sevenParagraphs, world: world)
    defer { cleanUp() }
    translation.translateAll()
    await waitUntil { translation.phase == .translating && translation.pendingCount < 7 }
    #expect(translation.phase == .translating)
    #expect(translation.pendingCount > 0 && translation.pendingCount < 7)
    #expect(!translation.translatedText.isEmpty)
}

@MainActor
@Test func targetFollowsTheWholeImageAndCanBeChanged() async throws {
    let world = EchoWorld()
    let chinese = [line("今天天气很好。", x: 20, y: 20), line("我们去公园散步吧。", x: 20, y: 120)]
    let (translation, cleanUp) = try imageTranslation(lines: chinese, world: world)
    defer { cleanUp() }
    translation.translateAll()
    await waitUntil { translation.phase == .done }
    #expect(translation.target == "en")
    #expect(translation.translatedText.hasPrefix("apple/en: "))

    translation.pickTarget("ja")
    #expect(translation.phase == .translating)
    #expect(translation.translatedText.isEmpty)
    await waitUntil { translation.phase == .done }
    #expect(translation.translatedText.components(separatedBy: "\n\n").allSatisfy { $0.hasPrefix("apple/ja: ") })
    #expect(translation.recentTargets.first == "ja")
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
@Test func failingEverywhereShowsAProblem() async throws {
    let world = EchoWorld(failing: [.apple])
    let (translation, cleanUp) = try imageTranslation(lines: sevenParagraphs, world: world)
    defer { cleanUp() }
    translation.translateAll()
    await waitUntil { if case .problem = translation.phase { true } else { false } }
    #expect(translation.phase == .problem(PopoverProblem(EngineError.network("offline"))))
    #expect(translation.states.allSatisfy { $0 == .failed })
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

@MainActor
@Test func anImageWithoutTextSaysSo() async throws {
    let (translation, cleanUp) = try imageTranslation(lines: [], world: EchoWorld())
    defer { cleanUp() }
    translation.translateAll()
    await waitUntil { translation.phase == .noText }
    #expect(translation.phase == .noText)
    #expect(translation.translatedText.isEmpty)
}

// MARK: - Selecting and copying in the image window

@MainActor
@Test func showOriginalAndRetranslationClearTheRightPaneSelection() async throws {
    let world = EchoWorld(delay: .milliseconds(200))
    let (translation, cleanUp) = try imageTranslation(lines: sevenParagraphs, world: world)
    defer { cleanUp() }
    translation.translateAll()
    await waitUntil { translation.phase == .done && translation.placedTexts.count == 7 }
    let image = translation.image
    let view = SideBySideView(imageSize: SideBySideImages.pointSize(of: image), pixelSize: CGSize(width: image.width, height: image.height))
    let panes = SideBySideImages(translation: translation)
    panes.connect(view)
    panes.update(view)
    #expect(view.translated.textLayer.text == translation.translatedText)
    #expect(!view.translated.textLayer.isHidden)

    view.original.textLayer.textViews[0].selectAll(nil)
    #expect(translation.hasSelection)
    view.translated.textLayer.textViews[3].selectAll(nil)
    #expect(!translation.hasSelection)
    #expect(!view.original.textLayer.hasSelection)
    #expect(view.translated.textLayer.selectedRanges.first?.length == (translation.translatedText as NSString).length)
    view.original.textLayer.textViews[0].selectAll(nil)
    #expect(!view.translated.textLayer.hasSelection)
    view.translated.textLayer.textViews[3].selectAll(nil)
    translation.showsOriginal = true
    panes.update(view)
    #expect(view.translated.textLayer.isHidden)
    #expect(view.translated.textLayer.selectedRanges.allSatisfy { $0.length == 0 })
    translation.showsOriginal = false
    panes.update(view)
    #expect(view.translated.textLayer.text == translation.translatedText)
    #expect(view.translated.textLayer.selectedRanges.allSatisfy { $0.length == 0 })

    view.translated.textLayer.textViews[0].selectAll(nil)
    translation.pickTarget("ja")
    await waitUntil { translation.placedTexts.isEmpty }
    panes.update(view)
    #expect(view.translated.textLayer.text.isEmpty)
    #expect(view.translated.textLayer.selectedRanges.allSatisfy { $0.length == 0 })
    await waitUntil { translation.phase == .done && translation.placedTexts.count == 7 }
    panes.update(view)
    #expect(view.translated.textLayer.text == translation.translatedText)
    #expect(view.translated.textLayer.text.hasPrefix("apple/ja: "))
}

@MainActor
@Test func paragraphsFinishingKeepTheRightPaneSelection() async throws {
    let world = EchoWorld(delay: .milliseconds(150))
    let (translation, cleanUp) = try imageTranslation(lines: sevenParagraphs, world: world)
    defer { cleanUp() }
    translation.translateAll()
    await waitUntil { translation.phase == .translating && !translation.placedTexts.isEmpty }
    let image = translation.image
    let view = SideBySideView(imageSize: SideBySideImages.pointSize(of: image), pixelSize: CGSize(width: image.width, height: image.height))
    let panes = SideBySideImages(translation: translation)
    panes.update(view)
    let word = "number \(translation.placedTexts[0].block)"
    let range = (view.translated.textLayer.text as NSString).range(of: word)
    try #require(range.location != NSNotFound)
    view.translated.textLayer.textViews[0].setSelectedRange(range)
    await waitUntil { translation.phase == .done && translation.placedTexts.count == 7 }
    panes.update(view)
    #expect(view.translated.textLayer.text == translation.translatedText)
    let selected = view.translated.textLayer.selectedRanges.map { (view.translated.textLayer.text as NSString).substring(with: $0) }
    #expect(selected == [word])
}

@MainActor
private func imageWindow(_ translation: ImageTranslation) -> ImageWindowController {
    ImageWindowController(translation: translation, actions: PopoverActions(
        openPermissionSettings: { _ in }, openLanguagePackOnboarding: { _ in }, openEngineSettings: {}
    ))
}

@MainActor
@Test func theTriggerKeyTranslatesOnlyALeftPaneSelection() throws {
    let (translation, cleanUp) = try imageTranslation(lines: [], world: EchoWorld())
    defer { cleanUp() }
    let controller = imageWindow(translation)
    defer { controller.close() }
    let window = try #require(controller.window)
    let layer = SelectableTextLayer(frame: CGRect(x: 0, y: 0, width: 100, height: 50), pixelSize: CGSize(width: 200, height: 100), pane: .translated)
    window.contentView?.addSubview(layer)

    // Focus in the right pane: a selection still showing on the left is ignored, and nothing else happens.
    translation.selectedText = { "Hello there." }
    #expect(window.makeFirstResponder(layer))
    #expect(controller.translatedPaneHasFocus)
    controller.handleTriggerKey()
    #expect(!translation.controller.model.isVisible)

    // Nothing selected on the left: nothing happens either.
    window.makeFirstResponder(nil)
    translation.selectedText = { "  " }
    controller.handleTriggerKey()
    #expect(!translation.controller.model.isVisible)

    translation.selectedText = { "Hello there." }
    controller.handleTriggerKey()
    #expect(translation.controller.model.isVisible)
    #expect(translation.controller.model.source?.text == "Hello there.")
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

    // With the right pane's text focused, Paste still reaches the window's controller.
    let window = try #require(controller.window)
    let layer = SelectableTextLayer(frame: CGRect(x: 0, y: 0, width: 100, height: 50), pixelSize: CGSize(width: 200, height: 100), pane: .translated)
    window.contentView?.addSubview(layer)
    layer.show([TextPiece(id: 0, text: "Hi", rect: CGRect(x: 0, y: 0, width: 80, height: 20), fontSize: 14, wrapWidth: 80)])
    #expect(window.makeFirstResponder(layer.textViews[0]))
    var responder: NSResponder? = window.firstResponder
    while let current = responder, !current.responds(to: #selector(NSText.paste(_:))) { responder = current.nextResponder }
    #expect(responder === controller)
}

/// A drag in `pane` from `from` to `to` (pane points, top-left origin), as AppKit delivers it: the press goes to
/// whatever view is under it, which must take a first click and hand the drag to the pane's text.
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
    // The sample renderer may enlarge the requested image to fit its contents.
    let imageTop = (pane.scrollView.bounds.height - view.imageSize.height) / 2
    let imageLeft = (pane.scrollView.bounds.width - view.imageSize.width) / 2
    #expect(imageTop > 20)

    // From the image's own margin left of the first line, right and down across two paragraphs.
    try drag(in: pane, window: window, from: CGPoint(x: imageLeft + 1, y: imageTop + 2), to: CGPoint(x: imageLeft + 60, y: imageTop + 12))
    let first = try #require(pane.textLayer.selectedRanges.first)
    #expect(first.location == 0)
    #expect(pane.textLayer.selectedText.hasPrefix("Paragraph number 0 is here.\n\nParagraph"))
    #expect(translation.hasSelection)
    #expect(translation.translateSelection())

    // From the pane background below the image, up into the text: from the end of the text.
    try drag(in: pane, window: window, from: CGPoint(x: 20, y: pane.scrollView.bounds.height - 10), to: CGPoint(x: imageLeft + 60, y: imageTop + 12))
    let fromBelow = try #require(pane.textLayer.selectedRanges.first)
    #expect(NSMaxRange(fromBelow) == text.length)
    #expect(fromBelow.length > 0)

    // The same works in the right pane, above the image.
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
    #expect(translation.failedCount == 2)
    #expect(translation.originalText == "First\n\nSecond\n\nFirst\n\nSecond")
    #expect(translation.translatedText == "apple/zh-Hans: First\n\napple/zh-Hans: First")
    #expect(world.requests.withLock { $0.map(\.text).sorted() } == ["First", "Second"])
    translation.retry()
    translation.retry()
    #expect(translation.pendingCount == 2)
    #expect(translation.translatedText.contains("First"))
    await waitUntil { translation.phase == .done && translation.placedTexts.count == 4 }
    #expect(translation.failedCount == 0)
    #expect(translation.placedTexts.count == 4)
    #expect(translation.translatedText == lines.map { "apple/zh-Hans: " + $0.text }.joined(separator: "\n\n"))
    #expect(world.requests.withLock { $0.map(\.text).sorted() } == ["First", "Second", "Second"])
}

@MainActor @Test func selectedImageTextKeepsExplicitLanguageAndEngineChoices() async throws {
    let world = EchoWorld()
    let (translation, cleanUp) = try imageTranslation(lines: [line("Hello", x: 10, y: 10)], world: world)
    defer { translation.close(); cleanUp() }
    translation.pickSource("en")
    translation.pickTarget("ja")
    translation.pickEngine(.claudeCode)
    translation.selectedText = { "  Hello  " }
    #expect(translation.translateSelection())
    await waitUntil { translation.controller.model.phase == .done }
    #expect(translation.controller.model.translation == "claudeCode/ja: Hello")
    #expect(translation.controller.model.pickedSource == "en")
    #expect(world.requests.withLock { $0.first?.source } == Locale.Language(identifier: "en"))
}

@MainActor @Test func paneResizeDoesNotShiftTheOtherPanesSelectionCoordinates() {
    let size = CGSize(width: 180, height: 85)
    let view = SideBySideView(imageSize: size, pixelSize: CGSize(width: 720, height: 340))
    view.frame = CGRect(x: 0, y: 0, width: 1000, height: 700)
    view.layoutSubtreeIfNeeded()
    for pane in [view.original, view.translated] {
        // AppKit lays out the two scroll views separately while the window is resizing.
        pane.scrollView.setFrameSize(CGSize(width: 492, height: 696))
        let other = pane === view.original ? view.translated : view.original
        other.scrollView.setFrameSize(CGSize(width: 492, height: 684))
        for current in [pane, other] {
            let clip = current.scrollView.contentView
            #expect(abs(clip.bounds.midY - size.height / 2) < 1)
        }
    }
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
    // A hosting view can resize the scroll views after the container has finished its layout.
    for pane in panes { pane.scrollView.setFrameSize(CGSize(width: 296, height: 208)) }
    for pane in panes {
        let visible = pane.scrollView.contentView.bounds
        #expect(visible.width + 1 >= size.width)
        #expect(visible.height + 1 >= size.height)
        #expect(visible.maxX + 1 >= size.width)
        #expect(visible.maxY + 1 >= size.height)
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
        let suite = "glossa-tests-\(UUID().uuidString)"
        let board = NSPasteboard(name: .init(suite))
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults)
        let world = EchoWorld()
        var env = AppEnvironment.stubbed()
        env.imageText = FixedOCR(lines: sevenParagraphs)
        env.engines = EchoProvider(world: world)
        let workspace = ImageWorkspace(environment: env, store: store, pasteboard: board)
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

    @Test func noTextStillLeavesAPasteableScreenshot() async throws {
        let suite = "glossa-tests-\(UUID().uuidString)"
        let board = NSPasteboard(name: .init(suite))
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: suite) }
        var env = AppEnvironment.stubbed()
        env.imageText = FixedOCR(lines: [])
        let workspace = ImageWorkspace(environment: env, store: SettingsStore(defaults: defaults), pasteboard: board)
        let capture = workspace.open(try StubImages.sample(), origin: .capture)
        capture.startIfNeeded()
        await capture.task?.value
        await capture.copyTask?.value
        #expect(capture.phase == .noText)
        #expect(board.data(forType: .png) != nil)
        #expect(workspace.lastCapture === capture)
        workspace.forget()
        #expect(workspace.lastCapture == nil)
        #expect(board.data(forType: .png) != nil)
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
    #expect(doc.originalText.contains("This line is different."))
    #expect(doc.translatedText.contains("This line is different."))
    #expect(doc.translatedText.contains("本地改写"))
    #expect(doc.editedTranslations == [2])
    let requests = world.requests.withLock { $0 }
    #expect(requests.count == 8)
    #expect(requests.last?.text == "This line is different.")
    #expect((doc.image.dataProvider?.data as Data?) == raw)
    doc.close()
    doc.reopen()
    doc.startIfNeeded()
    #expect(doc.translatedText.contains("本地改写"))
    #expect(world.requests.withLock { $0.count } == 8)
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
    doc.draft = draft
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

@MainActor
@Test func transcriptSelectionTracksTheActivePaneAndParagraph() async throws {
    let (doc, clean) = try imageTranslation(lines: sevenParagraphs, world: EchoWorld())
    defer { doc.close(); clean() }
    doc.startIfNeeded()
    await waitUntil { doc.canSave }
    doc.setViewMode(.text)
    doc.selectTranscript("Paragraph 1", at: 0, side: .original)
    doc.selectTranscript("Paragraph 2", at: 1, side: .original)
    doc.selectTranscript("", at: 0, side: .original)
    #expect(doc.hasSelection)
    #expect(doc.translateSelection())
    doc.selectTranscript("右侧", at: 1, side: .translated)
    #expect(!doc.hasSelection)
    #expect(!doc.translateSelection())
    doc.selectTranscript("Paragraph 2", at: 1, side: .original)
    doc.selectTranscript("", at: 1, side: .original)
    #expect(!doc.hasSelection)
    doc.selectedText = { "A stale canvas selection" }
    doc.setViewMode(.translated)
    #expect(!doc.translateSelection())
}

@MainActor
@Test func manuallyFillingAFailedParagraphDoesNotResubmitAnyText() async throws {
    let world = EchoWorld()
    world.failOnce.withLock { $0 = [sevenParagraphs[2].text, sevenParagraphs[3].text] }
    let (doc, clean) = try imageTranslation(lines: sevenParagraphs, world: world)
    defer { doc.close(); clean() }
    doc.startIfNeeded()
    await waitUntil { doc.failedCount == 2 && doc.canCorrect }
    try #require(doc.failedCount == 2)
    #expect(doc.correct(.translated, at: 2, text: "二"))
    #expect(doc.failedCount == 1)
    #expect(doc.correct(.translated, at: 3, text: "三"))
    await waitUntil { doc.canSave }
    #expect(doc.failedCount == 0)
    #expect(doc.phase == .done)
    #expect(world.requests.withLock { $0.count } == 7)
}

@Test func unchangedImageLabelsAreSelectableWithoutRepaintingTheirPixels() throws {
    let image = try textBarImage()
    let bitmap = try #require(PixelBitmap(image))
    let label = "00:05 / 01:12"
    let block = ImageTextBlock(lines: [line(label, x: 20, y: 30, width: 300, height: 40)])
    let result = try #require(TranslatedImageRenderer.render(image, bitmap: bitmap, blocks: [(block, .translated(label))]))
    #expect(result.texts.map(\.text) == [label])
    #expect(PixelBitmap(result.image)?.bytes == bitmap.bytes)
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
    context.setFillColor(white.cgColor)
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

@Test func gradientSamplingRejectsSharpOrUnreadableTransitions() {
    let width = 190, height = 60
    let box = CGRect(x: 5, y: 10, width: 180, height: 40)
    func ink(sample: (Int) -> UInt8) -> ImageInk {
        var bytes: [UInt8] = []
        for y in 0..<height {
            for x in 0..<width {
                let value: UInt8 = (20..<40).contains(y) && (20..<100).contains(x) ? 255 : sample(x)
                bytes.append(contentsOf: [value, value, value, 255])
            }
        }
        return ImageInk(bitmap: PixelBitmap(width: width, height: height, bytes: bytes), text: box, box: box)
    }
    let gradient = ink { UInt8($0 / 3) }
    #expect(!gradient.ramp.isEmpty)
    #expect(gradient.ramp.allSatisfy { $0.contrast(with: gradient.foreground) >= ImageColors.minimumContrast })
    #expect(ink { $0 < 90 ? 0 : 80 }.ramp.isEmpty)
    #expect(ink { UInt8($0) }.ramp.isEmpty)
}

@Test func colourRingClipsOnAllFourSidesAndPreservesItsSampleOrder() {
    let pixels: [UInt8] = (0..<100).flatMap { [UInt8($0), 0, 0, 255] }
    let bitmap = PixelBitmap(width: 10, height: 10, bytes: pixels)
    for x in [-12, -4, 0, 3, 6, 10, 17] {
        for y in [-6, -2, 2, 8, 11] {
            let box = CGRect(x: x, y: y, width: 5, height: 4)
            let expanded = box.insetBy(dx: -2, dy: -2)
            let expected = (0..<100).filter { index in
                let point = CGPoint(x: index % 10, y: index / 10)
                return expanded.contains(point) && !box.contains(point)
            }.map { UInt8($0) }
            #expect(bitmap.ring(around: box).map(\.red) == expected)
        }
    }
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
        let suite = "glossa-tests-\(UUID().uuidString)"
        let board = NSPasteboard.withUniqueName()
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults)
        store.chooseEngine(.googleCloud)
        store.imageViewMode = .translated
        let world = EchoWorld(), reader = CountedImageReader(lines)
        var environment = AppEnvironment.stubbed()
        environment.imageText = reader
        environment.engines = EchoProvider(world: world)
        let workspace = ImageWorkspace(environment: environment, store: store, pasteboard: board)
        try await run(workspace, store, board, reader, world)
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
            doc.selectTranscript("number 1", at: 1, side: .original)
            #expect(doc.textToCopy == "number 1")
            doc.close()
            #expect(workspace.lastCapture === doc)
            doc.reopen()
            doc.startIfNeeded()
            #expect(doc.selection == nil && doc.selectingText && doc.viewMode == .text)
            #expect(board.changeCount == before && reader.reads.withLock { $0 } == 1)
            #expect(world.requests.withLock { $0.isEmpty })
            doc.selectTranscript("number 1", at: 1, side: .original)
            #expect(doc.translateSelection())
            await doc.controller.task?.value
            let submitted = world.requests.withLock { $0.map(\.text) }
            // A slow translation may also start one speculative local preview.
            let engines = world.engines.withLock { $0 }
            #expect(engines.filter { $0 == .googleCloud }.count == 1)
            #expect(engines.filter { $0 == .apple }.count <= 1)
            #expect(submitted == Array(repeating: "number 1", count: engines.count))
            #expect(doc.selectingText && doc.rendered == nil)
            doc.translateAll()
            await waitUntil { doc.phase == .done && doc.canSave }
            #expect(doc.canSave && !doc.selectingText && doc.viewMode == .translated)
            #expect(world.requests.withLock { $0.count } == submitted.count + sevenParagraphs.count)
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

    @Test func blankImagesDoNotWriteOrTranslateEvenWithAutomaticCopy() async throws {
        try await withWorkspace([]) { workspace, store, board, _, world in
            store.copiesCapturedText = true
            let initial = board.changeCount
            let doc = workspace.open(try StubImages.sample(), origin: .capture, purpose: .selectText)
            doc.startIfNeeded()
            await doc.task?.value
            #expect(doc.phase == .noText && doc.textToCopy.isEmpty)
            doc.retry()
            await doc.task?.value
            #expect(board.changeCount == initial && world.requests.withLock { $0.isEmpty })
            doc.close()
        }
    }
}

@MainActor @Test func selectionResultAvoidsWordsOnEitherSideOfASmallImage() {
    let canvas = CGSize(width: 640, height: 348)
    let platform = CGRect(x: 210, y: 207, width: 28, height: 28)
    let first = ImageResultPlacement(canvas: canvas, selection: platform)
    #expect(!first.left && first.top)
    #expect(first.width >= 320 && first.width + platform.maxX + 16 < canvas.width)
    let code = CGRect(x: 490, y: 210, width: 108, height: 30)
    let second = ImageResultPlacement(canvas: canvas, selection: code)
    #expect(second.left && second.top && second.width + 16 < code.minX)
    let title = CGRect(x: 45, y: 78, width: 108, height: 28)
    let third = ImageResultPlacement(canvas: canvas, selection: title)
    #expect(!third.left && !third.top && third.width == PopoverView.width)
    #expect(ImageResultPlacement(canvas: canvas, selection: nil).width == PopoverView.width)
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
