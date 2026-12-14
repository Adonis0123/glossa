import CoreGraphics
import Testing
@testable import GlossaCapture

// MARK: Region

private let main = CGRect(x: 0, y: 0, width: 1512, height: 982)
private let left = CGRect(x: -1920, y: -98, width: 1920, height: 1080)
private let above = CGRect(x: 200, y: -1440, width: 2560, height: 1440)

@Test func regionIsCentredOnThePointer() {
    let region = OCRGeometry.region(around: CGPoint(x: 700, y: 500), display: main)
    #expect(region == CGRect(x: 250, y: 420, width: 900, height: 160))
}

@Test func regionIsClampedToTheDisplayEdges() {
    #expect(OCRGeometry.region(around: CGPoint(x: 10, y: 5), display: main).origin == .zero)
    let bottomRight = OCRGeometry.region(around: CGPoint(x: 1510, y: 980), display: main)
    #expect(bottomRight.maxX == main.maxX)
    #expect(bottomRight.maxY == main.maxY)
}

@Test func regionStaysOnASecondaryDisplayWithNegativeOrigin() {
    let region = OCRGeometry.region(around: CGPoint(x: -5, y: -90), display: left)
    #expect(region == CGRect(x: -900, y: -98, width: 900, height: 160))
}

@Test func regionShrinksOnADisplaySmallerThanIt() {
    let tiny = CGRect(x: 0, y: 0, width: 600, height: 100)
    #expect(OCRGeometry.region(around: CGPoint(x: 300, y: 50), display: tiny) == tiny)
}

@Test func displayIsPickedByContainmentThenNearest() {
    let displays = [main, left, above]
    #expect(OCRGeometry.display(containing: CGPoint(x: -100, y: 300), in: displays) == left)
    #expect(OCRGeometry.display(containing: CGPoint(x: 500, y: -10), in: displays) == above)
    #expect(OCRGeometry.display(containing: CGPoint(x: 1600, y: 500), in: displays) == main)
    #expect(OCRGeometry.display(containing: .zero, in: []) == nil)
}

// MARK: Point to pixel

@Test func imagePointOnANonRetinaDisplay() {
    let region = CGRect(x: 250, y: 420, width: 900, height: 160)
    #expect(OCRGeometry.imagePoint(CGPoint(x: 700, y: 500), region: region, imageSize: CGSize(width: 900, height: 160)) == CGPoint(x: 450, y: 80))
}

@Test func imagePointScalesForRetina() {
    let region = CGRect(x: 250, y: 420, width: 900, height: 160)
    #expect(OCRGeometry.imagePoint(CGPoint(x: 700, y: 500), region: region, imageSize: CGSize(width: 1800, height: 320)) == CGPoint(x: 900, y: 160))
}

@Test func imagePointOnADisplayWithNegativeOrigin() {
    let region = CGRect(x: -900, y: -98, width: 900, height: 160)
    #expect(OCRGeometry.imagePoint(CGPoint(x: -5, y: -90), region: region, imageSize: CGSize(width: 1800, height: 320)) == CGPoint(x: 1790, y: 16))
}

// MARK: Line and character

/// Two lines 20 px tall with an 10 px gap: y 10–30 and y 40–60.
private let lineBoxes = [CGRect(x: 10, y: 10, width: 400, height: 20), CGRect(x: 10, y: 40, width: 300, height: 20)]

@Test func pointInsideALinePicksIt() {
    #expect(OCRGeometry.lineIndex(at: CGPoint(x: 50, y: 20), boxes: lineBoxes) == 0)
    #expect(OCRGeometry.lineIndex(at: CGPoint(x: 50, y: 55), boxes: lineBoxes) == 1)
}

@Test func pointBetweenLinesPicksTheNearerOne() {
    #expect(OCRGeometry.lineIndex(at: CGPoint(x: 50, y: 32), boxes: lineBoxes) == 0)
    #expect(OCRGeometry.lineIndex(at: CGPoint(x: 50, y: 38), boxes: lineBoxes) == 1)
}

@Test func pointFarAboveOrBelowHitsNothing() {
    #expect(OCRGeometry.lineIndex(at: CGPoint(x: 50, y: -5), boxes: lineBoxes) == nil)
    #expect(OCRGeometry.lineIndex(at: CGPoint(x: 50, y: 75), boxes: lineBoxes) == nil)
}

@Test func pointBeyondTheEndOfAShortLineHitsNothing() {
    #expect(OCRGeometry.lineIndex(at: CGPoint(x: 330, y: 50), boxes: lineBoxes) == 1)
    #expect(OCRGeometry.lineIndex(at: CGPoint(x: 360, y: 50), boxes: lineBoxes) == nil)
}

/// "Hello brave world" with word boxes 10 px per character.
private let segments: [OCRLine.Segment] = [
    .init(range: 0..<5, box: CGRect(x: 100, y: 0, width: 50, height: 20)),
    .init(range: 6..<11, box: CGRect(x: 160, y: 0, width: 50, height: 20)),
    .init(range: 12..<17, box: CGRect(x: 220, y: 0, width: 50, height: 20)),
]

@Test func characterIsInterpolatedInsideAWord() {
    #expect(OCRGeometry.characterOffset(atX: 100, segments: segments, reach: 20) == 0)
    #expect(OCRGeometry.characterOffset(atX: 135, segments: segments, reach: 20) == 3)
    #expect(OCRGeometry.characterOffset(atX: 150, segments: segments, reach: 20) == 4)
    #expect(OCRGeometry.characterOffset(atX: 245, segments: segments, reach: 20) == 14)
}

@Test func gapBetweenWordsSnapsToTheNearerWord() {
    #expect(OCRGeometry.characterOffset(atX: 153, segments: segments, reach: 20) == 4)
    #expect(OCRGeometry.characterOffset(atX: 157, segments: segments, reach: 20) == 6)
}

@Test func beyondLineEndsSnapsWithinReachAndMissesBeyond() {
    #expect(OCRGeometry.characterOffset(atX: 85, segments: segments, reach: 20) == 0)
    #expect(OCRGeometry.characterOffset(atX: 285, segments: segments, reach: 20) == 16)
    #expect(OCRGeometry.characterOffset(atX: 70, segments: segments, reach: 20) == nil)
    #expect(OCRGeometry.characterOffset(atX: 300, segments: segments, reach: 20) == nil)
    #expect(OCRGeometry.characterOffset(atX: 120, segments: [], reach: 20) == nil)
}

// MARK: Reading order and paragraphs

@Test func readingOrderIsTopToBottomThenLeftToRight() {
    let boxes = [
        CGRect(x: 300, y: 12, width: 100, height: 20),
        CGRect(x: 10, y: 50, width: 100, height: 20),
        CGRect(x: 10, y: 10, width: 100, height: 20),
    ]
    #expect(OCRGeometry.readingOrder(boxes) == [2, 0, 1])
}

private func line(_ text: String, y: CGFloat, x: CGFloat = 10, height: CGFloat = 20) -> OCRLine {
    OCRLine(text: text, box: CGRect(x: x, y: y, width: 10 * CGFloat(text.count), height: height), segments: [])
}

@Test func wrappedLinesJoinIntoOneParagraph() {
    let lines = [line("Title", y: 0, height: 40), line("The quick brown fox", y: 60), line("jumps over the dog.", y: 85), line("Footer", y: 200)]
    let paragraph = OCRGeometry.paragraph(around: 2, in: lines)
    #expect(paragraph.text == "The quick brown fox jumps over the dog.")
    #expect(paragraph.lineStart == 20)
}

@Test func chineseLinesJoinWithoutASpace() {
    let lines = [line("今天天气", y: 0), line("很好。", y: 25)]
    #expect(OCRGeometry.paragraph(around: 0, in: lines) == ("今天天气很好。", 0))
}

// MARK: End to end, without I/O

@Test func locateReadsTheSentenceUnderARetinaPointer() {
    // Region of 900x160 pt at (100, 200), captured at 2x.
    let region = CGRect(x: 100, y: 200, width: 900, height: 160)
    let text = "Hello brave world. Bye now."
    let lines = [OCRLine(text: text, box: CGRect(x: 100, y: 100, width: 520, height: 40), segments: [
        .init(range: 0..<5, box: CGRect(x: 100, y: 100, width: 100, height: 40)),
        .init(range: 6..<11, box: CGRect(x: 120 + 100, y: 100, width: 100, height: 40)),
        .init(range: 12..<17, box: CGRect(x: 340, y: 100, width: 100, height: 40)),
        .init(range: 19..<22, box: CGRect(x: 480, y: 100, width: 60, height: 40)),
        .init(range: 23..<26, box: CGRect(x: 560, y: 100, width: 60, height: 40)),
    ])]
    // Pixel (250, 120) is in "brave"; in points that is (100 + 125, 200 + 60).
    let result = OCRPointerTextReader.locate(CGPoint(x: 225, y: 260), region: region, imageSize: CGSize(width: 1800, height: 320), lines: lines)
    #expect(result?.text == "Hello brave world.")
    #expect(result?.focusWord == "brave")
}

@Test func paragraphSkipsALineFromANeighbouringColumn() {
    // A sidebar line sits between the two wrapped lines in reading order.
    let lines = [
        line("The quick brown fox", y: 72, x: 455),
        line("Sidebar item", y: 80, x: 0),
        line("jumps over the dog.", y: 97, x: 457),
    ]
    let order = OCRGeometry.readingOrder(lines.map(\.box)).map { lines[$0] }
    let index = order.firstIndex { $0.text.hasPrefix("jumps") }!
    #expect(OCRGeometry.paragraph(around: index, in: order) == ("The quick brown fox jumps over the dog.", 20))
}

@Test func paragraphDoesNotJoinAnOffsetTitleAbove() {
    let lines = [line("sample.txt", y: 0, x: 200), line("The quick brown fox", y: 25, x: 10)]
    #expect(OCRGeometry.paragraph(around: 1, in: lines) == ("The quick brown fox", 0))
}

@Test func aSingleWordStillWorksWithoutVisionWordBoxes() {
    let region = CGRect(x: 0, y: 0, width: 320, height: 100)
    func locate(_ text: String, x: CGFloat = 20) -> String? {
        OCRPointerTextReader.locate(CGPoint(x: x, y: 22), region: region, imageSize: region.size,
                                    lines: [line(text, y: 10)])?.focusWord.map(String.init)
    }
    #expect(locate("hover") == "hover")
    #expect(locate("I") == "I")
    #expect(locate("hover", x: 240) == nil)
    #expect(locate("two words") == nil)
    #expect(locate("!!!") == nil)
}

@Test func pointerInsideAdjacentControlBeatsThePreviousLinesTolerance() {
    let boxes = [CGRect(x: 0, y: 0, width: 80, height: 20), CGRect(x: 85, y: 0, width: 65, height: 20)]
    #expect(OCRGeometry.lineIndex(at: CGPoint(x: 90, y: 8), boxes: boxes) == 1)
    #expect(OCRGeometry.lineIndex(at: CGPoint(x: 84, y: 8), boxes: boxes) == 1)
    #expect(OCRGeometry.lineIndex(at: CGPoint(x: 78, y: 8), boxes: boxes.reversed()) == 1)
}

@Test func pointerDoesNotJumpAcrossWideGapsInsideOneRecognitionLine() {
    let first = OCRLine.Segment(range: 0..<4, box: CGRect(x: 0, y: 0, width: 40, height: 16))
    let second = OCRLine.Segment(range: 5..<10, box: CGRect(x: 200, y: 0, width: 50, height: 16))
    #expect(OCRGeometry.characterOffset(atX: 100, segments: [first, second], reach: 16) == nil)
}

@Test func subpixelMotionKeepsTheCaptureSizeAndDisplayLocalOffset() throws {
    let rect = OCRGeometry.region(around: CGPoint(x: -1234.25, y: 301.5), display: left)
    #expect(rect.size == OCRGeometry.regionSize)
    #expect(left.contains(rect))
    let local = try #require(ScreenCapturer.localCrop(rect, on: left))
    #expect(local.origin.x == rect.minX - left.minX)
    #expect(local.origin.y == rect.minY - left.minY)
    #expect(local.size == rect.size)
    #expect(ScreenCapturer.localCrop(rect, on: main) == nil)
    #expect(ScreenCapturer.localCrop(.zero, on: main) == nil)
    #expect(ScreenCapturer.localCrop(CGRect(x: -2, y: 0, width: 5, height: 30), on: left) == nil)
    let top = OCRGeometry.region(around: CGPoint(x: 640.5, y: -1420.5), display: above)
    #expect(ScreenCapturer.localCrop(top, on: above)?.origin == .zero)
}

@Test func disambiguatingInitialsNeedsNearbyEvidenceAndPreservesHitBoxes() throws {
    let heading = OCRLine(text: "AI tools", box: .zero, segments: [])
    let original = OCRLine(text: "Work with an Al assistant. Al is here. An Al Gore film.",
                           box: CGRect(x: 8, y: 9, width: 120, height: 20),
                           segments: [.init(range: 13..<15, box: CGRect(x: 35, y: 9, width: 12, height: 20))])
    let other = OCRLine(text: "An Al assistant", box: .zero, segments: [])
    let result = VisionImageTextReader.resolvingInitials(in: [heading, original, other])
    #expect(result[1].text == "Work with an AI assistant. Al is here. An Al Gore film.")
    #expect(result[1].segments == original.segments && result[1].box == original.box)
    #expect(result[2].text == "An AI assistant")
    #expect(VisionImageTextReader.resolvingInitials(in: [original]) == [original])
    let acronym = OCRLine(text: "MAIL", box: .zero, segments: [])
    #expect(VisionImageTextReader.resolvingInitials(in: [acronym, other]).last == other)
    let distant = [heading, acronym, acronym, acronym, original]
    #expect(VisionImageTextReader.resolvingInitials(in: distant) == distant)
}

@Test func aSquareIconNeedsRepeatedMarksAndTwoIndependentLabelsBeforeTrimming() {
    let box = CGRect(x: 0, y: 0, width: 160, height: 30)
    let icon = CGRect(x: 0, y: 0, width: 27, height: 28)
    let name = CGRect(x: 30, y: 0, width: 61, height: 27)
    let end = CGRect(x: 95, y: 0, width: 65, height: 29)
    let label = OCRLine(text: "Light House", box: box, segments: [])
    let noisy = OCRLine(text: "ẠỊiẠạ Light House", box: box, segments: [
        .init(range: 0..<5, box: icon), .init(range: 6..<11, box: name), .init(range: 12..<17, box: end)
    ])
    let resolve = VisionImageTextReader.resolvingLeadingIcons(in:)
    let result = resolve([label, noisy, label])
    #expect(result[1].text == label.text)
    #expect(result[1].box == CGRect(x: 30, y: 0, width: 130, height: 30))
    #expect(result[1].segments == [.init(range: 0..<5, box: name), .init(range: 6..<11, box: end)])
    var other = label
    other.text = "Only one"
    #expect(resolve([label, noisy, other])[1] == noisy)
    var wide = noisy
    wide.segments[0].box.size.width = 74
    #expect(resolve([label, wide, label])[1] == wide)
    for prefix in ["Tiếng", "Étude", "آثار", "Entry", "ÉẠòÀi"] {
        var real = noisy
        real.text = "\(prefix) Light House"
        #expect(resolve([label, real, label])[1] == real)
    }
}
