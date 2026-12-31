import CoreGraphics
import GlossaCore
import Testing
@testable import GlossaCapture

private func line(_ text: String, words: [Range<Int>], y: CGFloat = 0) -> OCRLine {
    OCRLine(text: text, box: CGRect(x: 0, y: y, width: CGFloat(text.count) * 10, height: 20),
            segments: words.map { .init(range: $0, box: CGRect(x: $0.lowerBound * 10, y: Int(y), width: $0.count * 10, height: 20)) })
}

@Test func aRegionKeepsWholeWordsAndRefusesToGuess() throws {
    let text = line("Open file(now), then quit", words: [0..<4, 5..<9, 10..<13, 16..<20, 21..<25])
    let screen = ScreenText(lines: [text, line("Next", words: [], y: 40)], unreadable: [CGRect(x: 0, y: 90, width: 50, height: 20)])
    func read(_ x: CGFloat, _ width: CGFloat, y: CGFloat = 0, height: CGFloat = 30) -> [OCRLine]? {
        screen.lines(in: CGRect(x: x, y: y, width: width, height: height))
    }
    #expect(read(0, 250) == [text])
    let part = try #require(read(60, 100)?.first)
    #expect(part.text == "file(now),")
    #expect(part.segments.map(\.range) == [0..<4, 5..<8])
    #expect(part.segments.first?.box.minX == 0 && part.box.minX == 0)
    var spaced = text
    spaced.segments.insert(.init(range: 4..<5, box: .zero), at: 1)
    #expect(ScreenText(lines: [spaced]).lines(in: CGRect(x: 20, y: 0, width: 80, height: 30))?.map(\.text) == ["Open file"])
    #expect(read(40, 55)?.first?.text == "file")
    #expect(read(0, 250, y: 12, height: 10) == nil)
    let joined = OCRLine(text: "call(value", box: CGRect(x: 0, y: 0, width: 100, height: 20), segments: [0..<4, 5..<10].map {
        .init(range: $0, box: CGRect(x: 0, y: 0, width: 100, height: 20))
    })
    #expect(ScreenText(lines: [joined]).lines(in: CGRect(x: 45, y: 0, width: 80, height: 30))?.map(\.text) == ["value"])
    let partlyBoxed = ScreenText(lines: [line("private hello", words: [8..<13])])
    #expect(partlyBoxed.lines(in: CGRect(x: 75, y: 0, width: 60, height: 30)) == nil)
    #expect(read(10, 20, y: 35) == nil)
    #expect(read(0, 250, y: 80) == nil)
}

@Test func anEmptyReadIsRetriedInTwoPartsWithoutCuttingOrRepeatingWords() async throws {
    let context = CGContext(data: nil, width: 2000, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
    let image = try #require(context?.makeImage())
    let left = line("aaaaaaaaaa bbbbbbbbbb cccccccccc ddddddd", words: [0..<10, 11..<21, 22..<32, 33..<40])
    var right = line("cccccccccc dddddddddd eeeeeeeeee", words: [0..<10, 11..<21, 22..<32])
    right.box.origin.x += 220
    right.segments = right.segments.map { .init(range: $0.range, box: $0.box.offsetBy(dx: 220, dy: 0)) }
    let merged = try #require(ScreenTextReader.merge(left: [left], right: [right], width: 600).first)
    #expect(merged.text == "aaaaaaaaaa bbbbbbbbbb cccccccccc dddddddddd eeeeeeeeee")
    #expect(merged.segments.last == .init(range: 44..<54, box: CGRect(x: 440, y: 0, width: 100, height: 20)))
    let column = line("aaaaaaaaaa bbbbbbbbbb", words: [0..<10, 11..<21])
    var joined = line("bb cccccccccc", words: [0..<2, 3..<13])
    joined.box.origin.x += 200
    joined.segments = joined.segments.map { .init(range: $0.range, box: $0.box.offsetBy(dx: 200, dy: 0)) }
    #expect(ScreenTextReader.merge(left: [column], right: [joined], width: 600).map(\.text) == ["aaaaaaaaaa bbbbbbbbbb cccccccccc"])
    let letters = (0..<6).map { $0..<($0 + 1) }
    let prefix = line("abcdef", words: letters)
    var suffix = line("defghi", words: letters)
    suffix.box.origin.x += 30
    suffix.segments = suffix.segments.map { .init(range: $0.range, box: $0.box.offsetBy(dx: 30, dy: 0)) }
    let combined = try #require(ScreenTextReader.merge(left: [prefix], right: [suffix], width: 90).first)
    #expect(combined.text == "abcdefghi" && combined.segments.last?.range == 8..<9)
    let found = try await ScreenTextReader.lines(in: image) { $0.width == 2000 ? [] : [line("only", words: [0..<4])] }
    #expect(found.map(\.box.minX) == [0, 666])
}
