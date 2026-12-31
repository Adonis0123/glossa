import AppKit
import GlossaCore
import Testing
@testable import Glossa

@MainActor
private func makeLayer(showing texts: [TextPiece], pane: SelectableTextLayer.Pane = .translated) -> SelectableTextLayer {
    let layer = SelectableTextLayer(frame: CGRect(x: 0, y: 0, width: 360, height: 170), pixelSize: CGSize(width: 720, height: 340), pane: pane)
    layer.show(texts)
    return layer
}

@MainActor
private func copied(from view: NSTextView) throws -> String {
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    #expect(view.writablePasteboardTypes.count == 1)
    #expect(view.writeSelection(to: pasteboard, types: view.writablePasteboardTypes))
    return try #require(pasteboard.string(forType: .string))
}

@MainActor @Test func copyingTheRightPaneGivesTheTranslationsInReadingOrder() throws {
    let code = ImageTextBlock(lines: [.init(text: "MAPLE42", box: CGRect(x: 10, y: 10, width: 176, height: 34))])
    let image = try StubImages.sample()
    let times = ImageTextBlock(lines: ["09:24", "10:52"].enumerated().map { i, text in
        RecognizedLine(text: text, box: CGRect(x: 10, y: 80 + 40 * i, width: 125, height: 34))
    })
    let result = try #require(TranslatedImageRenderer.render(image, bitmap: nil, blocks: [code, times].map { ($0, .translated($0.text)) }))
    var english = TextPiece(id: 2, text: "Point at any sentence and press the Trigger Key to translate it.",
                            rect: CGRect(x: 230, y: 80, width: 260, height: 90), fontSize: 20, bold: true, wrapWidth: 260)
    english.lineSpacing = 4
    let chinese = TextPiece(id: 3, text: "图片也可以：复制一张截图，然后按下图片快捷键，就能在原处翻译。",
                            rect: CGRect(x: 20, y: 200, width: 220, height: 40), fontSize: 20, wrapWidth: 220)
    let layer = makeLayer(showing: result.texts.flatMap(\.pieces) + [english, chinese])
    try #require(layer.textViews.count == 5)
    #expect(layer.textViews[4].frame == chinese.rect)
    try #require(layer.text == [code.text, times.originalText, english.text, chinese.text].joined(separator: "\n\n"))
    let painted = TextLayout.Typeset(NSAttributedString(string: english.text, attributes: english.attributes), width: english.wrapWidth)
    let manager = try #require(layer.textViews[3].layoutManager)
    let last = manager.glyphIndexForCharacter(at: NSMaxRange((layer.text as NSString).range(of: english.text)) - 1)
    #expect(manager.lineFragmentRect(forGlyphAt: last, effectiveRange: nil).minY == painted.lineRects.last?.minY)
    layer.textViews[4].selectAll(nil)
    #expect(try copied(from: layer.textViews[0]) == [code.text, times.text, english.text, chinese.text].joined(separator: "\n\n"))

    let start = (layer.text as NSString).range(of: "sentence").location
    let end = (layer.text as NSString).range(of: "截图").location + 2
    layer.textViews[3].setSelectedRange(NSRange(location: start, length: end - start))
    #expect(try copied(from: layer.textViews[4]) == "sentence and press the Trigger Key to translate it.\n\n图片也可以：复制一张截图")

    let inside = (layer.text as NSString).range(of: "Trigger").location + 2
    let word = layer.textViews[3].selectionRange(forProposedRange: NSRange(location: inside, length: 0), granularity: .selectByWord)
    layer.textViews[3].setSelectedRange(word)
    #expect(try copied(from: layer.textViews[3]) == "Trigger")

    try #require(layer.selectWord(at: CGPoint(x: 178, y: 27)))
    #expect(layer.selectedWord == code.box)
    #expect(try copied(from: layer.textViews[0]) == "MAPLE42")
    try #require(layer.selectWord(at: CGPoint(x: 130, y: 137)))
    #expect(try copied(from: layer.textViews[0]) == "10:52")
}

// WHY: Real readings carry one box per character. A click must still pick the word, and a tight frame must not cut one in half.
@MainActor @Test func characterBoxesStillPickAndCutWholeWords() throws {
    let text = "ref AX-941, 截图翻译 now"
    let line = RecognizedLine(text: text, box: CGRect(x: 0, y: 10, width: text.count * 10, height: 20), segments: text.enumerated().compactMap { index, letter in
        letter.isWhitespace ? nil : .init(range: index..<(index + 1), box: CGRect(x: index * 10, y: 10, width: 10, height: 20))
    })
    let layer = makeLayer(showing: TextPiece.lines(of: [ImageTextBlock(lines: [line])]), pane: .original)
    for (x, word) in [(15, "ref"), (55, "AX-941"), (195, "now")] {
        #expect(layer.selectWord(at: CGPoint(x: x, y: 20)) && layer.selectedText == word)
    }
    let screen = ScreenText(lines: [line])
    for (width, kept) in [(12.0, nil), (22, "ref"), (65, "ref AX"), (180, "ref AX-941, 截图翻译")] {
        let part = try #require(screen.lines(in: CGRect(x: 0, y: 0, width: width, height: 40)) ?? [])
        #expect(part.first?.text == kept, "\(width)")
        #expect(part.first?.segments.allSatisfy { $0.range.count == 1 } != false, "Selecting on the picture still needs single characters")
    }
}

private func originalPieces() throws -> [TextPiece] {
    let blocks = ImageTextBlocks.blocks(from: [
        RecognizedLine(text: "First line here", box: CGRect(x: 100, y: 40, width: 300, height: 30)),
        RecognizedLine(text: "second line", box: CGRect(x: 100, y: 74, width: 220, height: 30)),
        RecognizedLine(text: "Another paragraph", box: CGRect(x: 100, y: 220, width: 340, height: 30)),
    ])
    try #require(blocks.count == 2)
    return TextPiece.lines(of: blocks)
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
                       (325, "well"), (382, "known"), (53, "09:24"), (57, "AX-941")] {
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

@MainActor @Test func earlyPickFollowsTheLastImageLocationAndNeverCrossesAnErrorOrCancel() throws {
    let pieces = try originalPieces()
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
