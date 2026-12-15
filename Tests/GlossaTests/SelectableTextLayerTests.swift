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

// WHY: A private pasteboard keeps the user’s clipboard intact.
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
@Test func copyingTheRightPaneGivesTheTranslationsInReadingOrder() throws {
    let layer = makeLayer()
    let all = threeBlocks.map(\.text).joined(separator: "\n\n")
    #expect(layer.text == all)

    layer.textViews[2].selectAll(nil)
    #expect(try copied(from: layer.textViews[0]) == all)

    let start = (layer.text as NSString).range(of: "sentence").location
    let end = (layer.text as NSString).range(of: "截图").location + 2
    layer.textViews[1].setSelectedRange(NSRange(location: start, length: end - start))
    #expect(try copied(from: layer.textViews[2]) == "sentence and press the Trigger Key to translate it.\n\n图片也可以：复制一张截图")

    let inside = (layer.text as NSString).range(of: "Trigger").location + 2
    let word = layer.textViews[1].selectionRange(forProposedRange: NSRange(location: inside, length: 0), granularity: .selectByWord)
    layer.textViews[1].setSelectedRange(word)
    #expect(try copied(from: layer.textViews[1]) == "Trigger")
}

// MARK: - Dragging from anywhere in a pane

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
