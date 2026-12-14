import AppKit
import GlossaCore
import Testing
@testable import Glossa

// MARK: - Selectable text in the image panes

private func placed(_ block: Int, _ text: String, _ rect: CGRect, size: CGFloat = 20, bold: Bool = false) -> TextPiece {
    TextPiece(.init(block: block, text: text, placement: TextLayout.Placement(rect: rect, fontSize: size, bold: bold, overflows: false)))
}

private let title = placed(0, "Welcome to Glossa", CGRect(x: 20, y: 10, width: 400, height: 40), size: 30, bold: true)
private let english = placed(1, "Point at any sentence and press the Trigger Key to translate it.", CGRect(x: 20, y: 80, width: 260, height: 90))
private let chinese = placed(2, "图片也可以：复制一张截图，然后按下图片快捷键，就能在原处翻译。", CGRect(x: 20, y: 200, width: 220, height: 90))
private let threeBlocks = [title, english, chinese]

@MainActor
private func makeLayer(showing texts: [TextPiece] = threeBlocks, pane: SelectableTextLayer.Pane = .translated) -> SelectableTextLayer {
    let layer = SelectableTextLayer(frame: CGRect(x: 0, y: 0, width: 360, height: 170), pixelSize: CGSize(width: 720, height: 340), pane: pane)
    layer.show(texts)
    return layer
}

/// What ⌘C puts on the pasteboard, read from a private pasteboard so the user's clipboard is untouched.
@MainActor
private func copied(from view: NSTextView) throws -> String {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("glossa-tests-\(UUID().uuidString)"))
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    #expect(view.writablePasteboardTypes.count == 1)
    #expect(view.writeSelection(to: pasteboard, types: view.writablePasteboardTypes))
    return try #require(pasteboard.string(forType: .string))
}

@MainActor
private func select(_ text: String, in layer: SelectableTextLayer) throws {
    let range = (layer.text as NSString).range(of: text)
    try #require(range.location != NSNotFound)
    layer.textViews[0].setSelectedRange(range)
}

@MainActor
private func selectedString(_ layer: SelectableTextLayer) -> String {
    layer.selectedRanges.map { (layer.text as NSString).substring(with: $0) }.joined()
}

@MainActor
@Test func changingTheImageThemeKeepsBothSelectionsAndAppliesToNewText() throws {
    let size = CGSize(width: 720, height: 340)
    let canvas = SideBySideView(imageSize: size, pixelSize: size)
    for pane in [canvas.original, canvas.translated] {
        pane.textLayer.show([title, english])
        try select("Glossa\n\nPoint", in: pane.textLayer)
    }
    for theme in [ColorTheme.teal, .sky, .indigo] {
        canvas.applyTheme(theme)
        for pane in [canvas.original, canvas.translated] {
            let layer = pane.textLayer
            #expect(try copied(from: layer.textViews[0]) == "Glossa\n\nPoint")
            layer.show(threeBlocks)
            #expect(layer.selectedText == "Glossa\n\nPoint")
            for view in layer.textViews {
                #expect(view.selectedTextAttributes[.backgroundColor] as? NSColor == NSColor(theme.colors.primary))
                let manager = try #require(view.layoutManager as? SelectionLayoutManager)
                #expect(manager.inactiveFill == NSColor(theme.colors.primary))
            }
        }
    }
}

@MainActor
@Test func copyingTheRightPaneGivesTheTranslationsInReadingOrder() throws {
    let layer = makeLayer()
    let all = threeBlocks.map(\.text).joined(separator: "\n\n")
    #expect(layer.text == all)

    // ⌘A selects every paragraph, whichever paragraph's view has focus.
    layer.textViews[2].selectAll(nil)
    #expect(try copied(from: layer.textViews[0]) == all)

    // A drag from the middle of one paragraph into the next.
    let start = (layer.text as NSString).range(of: "sentence").location
    let end = (layer.text as NSString).range(of: "截图").location + 2
    layer.textViews[1].setSelectedRange(NSRange(location: start, length: end - start))
    #expect(try copied(from: layer.textViews[2]) == "sentence and press the Trigger Key to translate it.\n\n图片也可以：复制一张截图")

    // A double-click selects one word.
    let inside = (layer.text as NSString).range(of: "Trigger").location + 2
    let word = layer.textViews[1].selectionRange(forProposedRange: NSRange(location: inside, length: 0), granularity: .selectByWord)
    layer.textViews[1].setSelectedRange(word)
    #expect(try copied(from: layer.textViews[1]) == "Trigger")
}

@MainActor
@Test func eachParagraphStaysInItsOwnBoxLaidOutLikeThePaintedText() throws {
    let layer = makeLayer()
    for (view, text) in zip(layer.textViews, threeBlocks) {
        let manager = try #require(view.layoutManager)
        let container = try #require(view.textContainer)
        let characters = manager.characterRange(forGlyphRange: manager.glyphRange(for: container), actualGlyphRange: nil)
        let shown = (layer.text as NSString).substring(with: characters).trimmingCharacters(in: .newlines)
        #expect(shown == text.text)
        #expect(view.frame.origin == text.rect.origin)
        #expect(view.frame.width == text.rect.width)

        // The same lines, at the same places, as the renderer's own layout of this paragraph.
        var lines: [CGRect] = []
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { rect, _, _, _, _ in lines.append(rect) }
        let painted = TextLayout.Typeset(TextLayout.attributed(text.text, size: text.fontSize, bold: text.bold, color: .black), width: text.rect.width)
        #expect(lines == painted.lineRects)
    }
    // The Chinese paragraph wraps over several lines.
    #expect(TextLayout.Typeset(TextLayout.attributed(chinese.text, size: 20, bold: false, color: .black), width: 220).lineRects.count > 1)
}

@MainActor
@Test func aParagraphFinishingKeepsTheSelection() throws {
    let layer = makeLayer(showing: [title, chinese])
    try select("截图", in: layer)
    layer.show(threeBlocks)
    #expect(layer.text == threeBlocks.map(\.text).joined(separator: "\n\n"))
    #expect(selectedString(layer) == "截图")

    // A paragraph before the first one, and a new size for a paragraph already shown.
    let earlier = placed(0, "Earlier", CGRect(x: 0, y: 0, width: 100, height: 20))
    let moved = [earlier] + threeBlocks.map { text in
        var text = text
        text.id += 1
        return text
    }
    let layer2 = makeLayer(showing: Array(moved.dropFirst()))
    try select("Glossa", in: layer2)
    var resized = moved
    resized[1].fontSize = 26
    layer2.show(resized)
    #expect(selectedString(layer2) == "Glossa")
    #expect(layer2.textViews.count == 4)
}

@MainActor
@Test func onlyReplacingSelectedTextOrRemovingItClearsTheSelection() throws {
    let layer = makeLayer()
    try select("Glossa", in: layer)
    layer.show([])
    #expect(layer.text.isEmpty)
    #expect(layer.textViews.isEmpty)
    #expect(layer.selectedRanges.allSatisfy { $0.length == 0 })

    let again = makeLayer()
    try select("Glossa", in: again)
    var retranslated = threeBlocks
    retranslated[2].text = "Images work too."
    again.show(retranslated)
    #expect(again.text == retranslated.map(\.text).joined(separator: "\n\n"))
    #expect(again.selectedText == "Glossa")
    retranslated[0].text = "Another document"
    again.show(retranslated)
    #expect(again.selectedRanges.allSatisfy { $0.length == 0 })
}

@MainActor
@Test func paneTextNeverTakesPaste() {
    let view = SelectableTextView(frame: .zero, textContainer: nil)
    #expect(!view.responds(to: #selector(NSText.paste(_:))))
    #expect(view.responds(to: #selector(NSText.copy(_:))))
    #expect(!view.isEditable && view.isSelectable)
}

// MARK: - Layout shared with the renderer

@MainActor
@Test func theTextLayerUsesTheRenderersPlacements() throws {
    let image = try StubImages.sample()
    let lines = [
        RecognizedLine(text: "Welcome to Glossa", box: CGRect(x: 32, y: 20, width: 260, height: 36)),
        RecognizedLine(text: "Point at any sentence on screen", box: CGRect(x: 32, y: 104, width: 420, height: 26)),
        RecognizedLine(text: "and press the Trigger Key.", box: CGRect(x: 32, y: 134, width: 330, height: 26)),
        RecognizedLine(text: "Still reading", box: CGRect(x: 32, y: 236, width: 200, height: 26)),
        RecognizedLine(text: "Broken", box: CGRect(x: 400, y: 236, width: 100, height: 26)),
    ]
    var blocks = ImageTextBlocks.blocks(from: lines)
    try #require(blocks.count == 4)
    blocks[0].isBold = true
    let states: [TranslatedImageRenderer.BlockState] = [
        .translated("欢迎使用 Glossa"),
        .translated("把指针指向屏幕上的任意句子，然后按下触发键，Glossa 会翻译它并把结果显示在指针旁边。"),
        .pending,
        .failed,
    ]
    let entries = zip(blocks, states).map { (block: $0.0, state: $0.1) }
    let size = CGSize(width: image.width, height: image.height)
    let planned = TranslatedImageRenderer.layout(size: size, blocks: entries)
    // Only translated blocks get text; pending and failed ones do not.
    #expect(planned.map(\.block) == [0, 1])
    #expect(planned[0].placement.bold)

    let rendering = try #require(TranslatedImageRenderer.render(image, bitmap: PixelBitmap(image), blocks: entries))
    #expect(rendering.texts == planned)

    let layer = SelectableTextLayer(frame: CGRect(origin: .zero, size: CGSize(width: size.width / 2, height: size.height / 2)), pixelSize: size, pane: .translated)
    layer.show(rendering.texts.map(TextPiece.init))
    #expect(layer.textViews.map(\.frame.origin) == planned.map(\.placement.rect.origin))
    #expect(layer.textViews.map(\.frame.width) == planned.map(\.placement.rect.width))
    // The Chinese paragraph wraps, and its lines are where the renderer drew them.
    let chineseView = layer.textViews[1]
    let manager = try #require(chineseView.layoutManager)
    var lineRects: [CGRect] = []
    manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: try #require(chineseView.textContainer))) { rect, _, _, _, _ in
        lineRects.append(rect)
    }
    let painted = TextLayout.Typeset(
        TextLayout.attributed(planned[1].text, size: planned[1].placement.fontSize, bold: false, color: .black), width: planned[1].placement.rect.width
    )
    #expect(lineRects.count > 1)
    #expect(lineRects == painted.lineRects)
}

// MARK: - Dragging from anywhere in a pane

/// Two short lines of one paragraph and a paragraph further down, as on the left pane.
@MainActor
private func originalLayer() throws -> SelectableTextLayer {
    let blocks = ImageTextBlocks.blocks(from: [
        RecognizedLine(text: "First line here", box: CGRect(x: 100, y: 40, width: 300, height: 30)),
        RecognizedLine(text: "second line", box: CGRect(x: 100, y: 74, width: 220, height: 30)),
        RecognizedLine(text: "Another paragraph", box: CGRect(x: 100, y: 220, width: 340, height: 30)),
    ])
    try #require(blocks.count == 2)
    let layer = SelectableTextLayer(frame: CGRect(x: 0, y: 0, width: 300, height: 170), pixelSize: CGSize(width: 600, height: 340), pane: .original)
    layer.show(TextPiece.lines(of: blocks))
    return layer
}

@MainActor
@Test func theOriginalImagesLinesBecomeTextOverTheirBoxes() throws {
    let layer = try originalLayer()
    #expect(layer.text == "First line here\nsecond line\n\nAnother paragraph")
    #expect(layer.textViews.map(\.frame.origin) == [CGPoint(x: 100, y: 40), CGPoint(x: 100, y: 74), CGPoint(x: 100, y: 220)])
    // Each line's text spans its box: one line each, about as wide and as tall as the box.
    for (view, piece) in zip(layer.textViews, layer.pieces) {
        let manager = try #require(view.layoutManager)
        let used = manager.usedRect(for: try #require(view.textContainer))
        #expect(abs(used.width - piece.rect.width) < 2)
        #expect(abs(used.height - piece.rect.height) < 2)
    }
    layer.textViews[1].selectAll(nil)
    #expect(layer.selectedText == layer.text)
}

@MainActor
@Test func aPointBesideTheTextMapsToTheNearestTextPosition() throws {
    let layer = try originalLayer()
    let text = layer.text as NSString
    let firstLineEnd = text.range(of: "here").location + 4
    let secondLine = text.range(of: "second").location
    let secondLineEnd = secondLine + ("second line" as NSString).length
    let another = text.range(of: "Another").location

    // Left and right of a line: its start and its end.
    #expect(layer.characterIndex(at: CGPoint(x: 10, y: 55)) == 0)
    #expect(layer.characterIndex(at: CGPoint(x: 590, y: 55)) == firstLineEnd)
    #expect(layer.characterIndex(at: CGPoint(x: 5, y: 89)) == secondLine)
    #expect(layer.characterIndex(at: CGPoint(x: 590, y: 89)) == secondLineEnd)
    // Above all the text and below all of it: the text's start and end.
    #expect(layer.characterIndex(at: CGPoint(x: 300, y: 5)) == 0)
    #expect(layer.characterIndex(at: CGPoint(x: 300, y: 330)) == text.length)
    // In the gap between two paragraphs: the nearer one, at the pointer's position across it.
    let nearSecond = layer.characterIndex(at: CGPoint(x: 101, y: 120))
    #expect(nearSecond == secondLine)
    let nearAnother = layer.characterIndex(at: CGPoint(x: 101, y: 200))
    #expect(nearAnother == another)
    // Inside a line: a position within it.
    let inside = layer.characterIndex(at: CGPoint(x: 250, y: 55))
    #expect(inside > 0 && inside < firstLineEnd)

    // An image without text has nothing to select.
    let empty = SelectableTextLayer(frame: CGRect(x: 0, y: 0, width: 100, height: 100), pixelSize: CGSize(width: 200, height: 200), pane: .original)
    empty.show([])
    #expect(empty.characterIndex(at: CGPoint(x: 50, y: 50)) == 0)
    #expect(empty.text.isEmpty)
}

@MainActor
@Test func selectingOnTheLeftFeedsTranslateSelection() throws {
    let layer = try originalLayer()
    var changes = 0
    layer.onSelectionChange = { changes += 1 }
    let range = (layer.text as NSString).range(of: "here\nsecond")
    layer.textViews[0].setSelectedRange(range)
    #expect(layer.selectedText == "here\nsecond")
    #expect(changes > 0)
}

@MainActor @Test func extendingAFreshCaretOrReverseDragRetainsTheActualOrigin() {
    let caret = NSRange(location: 8, length: 0)
    let range = NSRange(location: 8, length: 12)
    #expect(SelectableTextLayer.origin(20, extending: true, anchor: 8, selection: caret) == 8)
    #expect(SelectableTextLayer.origin(5, extending: true, anchor: 20, selection: range) == 20)
    #expect(SelectableTextLayer.origin(24, extending: true, anchor: 8, selection: range) == 8)
    #expect(SelectableTextLayer.origin(15, extending: false, anchor: 8, selection: range) == 15)
    #expect(SelectableTextLayer.origin(5, extending: true, anchor: nil, selection: range) == 20)
}

@MainActor @Test func aLateTranslationNeverAddsUnselectedTextToAnExistingRange() throws {
    let layer = makeLayer(showing: [title, chinese])
    layer.selectAll(nil)
    layer.show(threeBlocks)
    #expect(!layer.selectedText.contains(english.text))
    #expect(layer.selectedText.contains(title.text))
    #expect(layer.selectedText.contains(chinese.text))
    let accent = placed(3, "A👩🏽‍💻e\u{301}Z", CGRect(x: 0, y: 0, width: 300, height: 40))
    layer.show([accent])
    let result = layer.selection(from: 2, to: CGPoint(x: 0, y: -1))
    #expect((layer.text as NSString).substring(with: result) == "A👩🏽‍💻")
}

@MainActor @Test func crossingBetweenSourceAndResultClearsThePreviousSelection() {
    let group = ResultSelectionGroup()
    let source = ResultTextView(frame: .zero)
    let result = ResultTextView(frame: .zero)
    source.group = group
    result.group = group
    source.display("A quick lookup", generation: 1, original: true, highlight: nil)
    result.display("快速查询", generation: 1, original: false, highlight: nil)
    source.selectAll(nil)
    result.setSelectedRange(NSRange(location: 2, length: 2))
    #expect(source.selectedText == nil)
    #expect(result.selectedText == "查询")
}

@MainActor @Test func wordBoxesUsePhysicalPositionsAndWholeComposedCharacters() throws {
    let line = RecognizedLine(text: "  🐋 café 视图 café  ", box: CGRect(x: 8, y: 10, width: 400, height: 50),
                              segments: [
                                .init(range: 4..<8, box: CGRect(x: 38, y: 14, width: 43, height: 46)),
                                .init(range: 9..<11, box: CGRect(x: 95, y: 12, width: 57, height: 45)),
                                .init(range: 12..<16, box: CGRect(x: 178, y: 12, width: 230, height: 45)),
                                .init(range: 500..<510, box: .zero)
                              ])
    let pieces = TextPiece.lines(of: [ImageTextBlock(lines: [line])])
    #expect(pieces.first?.words.count == 3)
    let layer = makeLayer(showing: pieces, pane: .original)
    #expect(layer.selectWord(at: CGPoint(x: 40, y: 32)))
    #expect(layer.selectedText == "café")
    let first = layer.selectedRanges
    #expect(layer.selectWord(at: CGPoint(x: 108, y: 32)))
    #expect(layer.selectedText == "视图")
    #expect(layer.selectWord(at: CGPoint(x: 181, y: 32)))
    #expect(layer.selectedText == "café")
    #expect(layer.selectedRanges != first)
    #expect(layer.selectedWord == line.segments[2].box)
    layer.clearSelection()
    #expect(layer.selectedWord == nil && !layer.hasSelection)
    #expect(layer.wordRange(at: .zero) == nil)
    #expect(layer.wordRange(at: CGPoint(x: CGFloat.infinity, y: 30)) == nil)
}

@MainActor @Test func nativeWordSelectionWorksWithoutVisionWordBoxes() throws {
    let layer = try originalLayer()
    #expect(layer.selectWord(at: CGPoint(x: 112, y: 84)))
    #expect(layer.selectedText == "second")
    #expect(!layer.selectWord(at: CGPoint(x: 116, y: 178)))
}

@MainActor @Test func singleClicksKeepCompleteValuesButDoNotJoinOrdinaryWords() throws {
    let text = "09:24 AX-941 team@example.org, well-known"
    let fields = [0..<2, 3..<5, 6..<8, 9..<12, 13..<17, 18..<29, 31..<35, 36..<41]
    let segments = fields.map { range in
        RecognizedLine.Segment(range: range, box: CGRect(x: 10 * range.lowerBound, y: 0,
                                                         width: 10 * range.count, height: 22))
    }
    let line = RecognizedLine(text: text, box: CGRect(x: 0, y: 0, width: 410, height: 22), segments: segments)
    let pieces = TextPiece.lines(of: [ImageTextBlock(lines: [line])])
    let layer = makeLayer(showing: pieces, pane: .original)
    for (x, value) in [(22, "09:24"), (100, "AX-941"), (145, "team@example.org"), (260, "team@example.org"),
                       (325, "well"), (382, "known")] {
        #expect(layer.selectWord(at: CGPoint(x: x, y: 10)))
        #expect(layer.selectedText == value)
    }
}

@MainActor @Test func secondClickExtendsOnlyConsecutiveHanWordsInPickMode() {
    let line = RecognizedLine(text: "🥲 选择文字，复制AI", box: CGRect(x: 0, y: 0, width: 255, height: 32),
                              segments: [2..<4, 4..<6, 7..<9, 9..<11].map {
                                  .init(range: $0, box: CGRect(x: 20 * $0.lowerBound, y: 0, width: 40, height: 32))
                              })
    let layer = makeLayer(showing: TextPiece.lines(of: [ImageTextBlock(lines: [line])]), pane: .original)
    let point = CGPoint(x: 95, y: 10)
    #expect(layer.selectWord(at: point, extendHan: true))
    #expect(layer.selectedText == "文字")
    layer.clickSelectsWord = true
    #expect(layer.selectWord(at: point))
    #expect(layer.selectedText == "文字")
    #expect(layer.selectWord(at: point, extendHan: true))
    #expect(layer.selectedText == "选择文字")
    #expect(layer.selectedWord == CGRect(x: 40, y: 0, width: 80, height: 32))
    #expect(layer.selectWord(at: CGPoint(x: 160, y: 14), extendHan: true))
    #expect(layer.selectedText == "复制")
    #expect(layer.selectWord(at: CGPoint(x: 201, y: 14), extendHan: true))
    #expect(layer.selectedText == "AI")
}

@MainActor @Test func oneClickSelectsTheWholeRatioEvenWhenVisionReusesTheSameBoxForBothDigits() {
    for text in ["16:9", "3/3", "01/12/26", "00:06:19"] {
        let box = CGRect(x: 10, y: 0, width: 90, height: 22)
        let ranges = text.indices.filter { text[$0].isNumber }.map { text.distance(from: text.startIndex, to: $0) }
        let line = RecognizedLine(text: text, box: box, segments: ranges.map { .init(range: $0..<($0 + 1), box: box) })
        let layer = makeLayer(showing: TextPiece.lines(of: [ImageTextBlock(lines: [line])]), pane: .original)
        for x in [24, 53, 86] {
            #expect(layer.selectWord(at: CGPoint(x: x, y: 10)))
            #expect(layer.selectedText == text)
        }
    }
}

@MainActor @Test func earlyPickFollowsTheLastImageLocationAndNeverCrossesAnErrorOrCancel() throws {
    let pieces = try originalLayer().pieces
    let layer = makeLayer(showing: [], pane: .original)
    layer.clickSelectsWord = true
    let hit = CGPoint(x: 112, y: 84)
    let start = CGPoint(x: 100, y: 47)
    layer.updateRecognition(reading: true, ready: false)
    layer.rememberPick(at: start)
    layer.rememberPick(at: hit)
    layer.show(pieces)
    layer.updateRecognition(reading: false, ready: true)
    layer.resolveEarlyPick()
    #expect(layer.selectedText == "second")
    layer.clearSelection()
    layer.resolveEarlyPick()
    #expect(!layer.hasSelection)

    for scenario in ["drag", "cancel", "failure", "margin", "blank"] {
        layer.show([])
        layer.updateRecognition(reading: true, ready: false)
        layer.rememberPick(at: start, to: CGPoint(x: 332, y: 84))
        if scenario == "cancel" { layer.clearSelection() }
        if scenario == "failure" { layer.updateRecognition(reading: false, ready: false) }
        if scenario == "margin" { layer.rememberPick(at: CGPoint(x: -10, y: 84)) }
        if scenario == "blank" { layer.rememberPick(at: CGPoint(x: 580, y: 155)) }
        layer.show(pieces)
        layer.updateRecognition(reading: false, ready: true)
        layer.resolveEarlyPick()
        #expect(layer.selectedText == (scenario == "drag" ? "First line here\nsecond line" : ""))
        layer.clearSelection()
    }

    let comparison = makeLayer(showing: [], pane: .original)
    comparison.updateRecognition(reading: true, ready: false)
    comparison.rememberPick(at: hit)
    comparison.show(pieces)
    comparison.resolveEarlyPick()
    #expect(!comparison.hasSelection)
}
