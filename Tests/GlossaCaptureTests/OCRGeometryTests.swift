import CoreGraphics
import Testing
@testable import GlossaCapture

private let main = CGRect(x: 0, y: 0, width: 1512, height: 982)
private let left = CGRect(x: -1920, y: -98, width: 1920, height: 1080)
private let above = CGRect(x: 200, y: -1440, width: 2560, height: 1440)

@Test func displayIsPickedByContainmentThenNearest() {
    let displays = [main, left, above]
    #expect(OCRGeometry.display(containing: CGPoint(x: -100, y: 300), in: displays) == left)
    #expect(OCRGeometry.display(containing: CGPoint(x: 500, y: -10), in: displays) == above)
    #expect(OCRGeometry.display(containing: CGPoint(x: 1600, y: 500), in: displays) == main)
    #expect(OCRGeometry.display(containing: .zero, in: []) == nil)
}

@Test func clampedRegionOnASecondaryRetinaDisplayKeepsThePointerOffset() {
    let pointer = CGPoint(x: -5, y: -90)
    let region = OCRGeometry.region(around: pointer, display: left)
    #expect(region == CGRect(x: -900, y: -98, width: 900, height: 160))
    #expect(OCRGeometry.imagePoint(pointer, region: region, imageSize: CGSize(width: 1800, height: 320)) == CGPoint(x: 1790, y: 16))
    let small = CGRect(x: 0, y: 0, width: 600, height: 100)
    #expect(OCRGeometry.region(around: .zero, display: small) == small)
}

private func line(_ text: String, y: CGFloat, x: CGFloat = 10, height: CGFloat = 20) -> OCRLine {
    OCRLine(text: text, box: CGRect(x: x, y: y, width: 10 * CGFloat(text.count), height: height), segments: [])
}

@Test func locateReadsTheSentenceUnderARetinaPointer() {
    let region = CGRect(x: 100, y: 200, width: 900, height: 160)
    let text = "Hello brave world. Bye now."
    let segments = [0..<5, 6..<11, 12..<17, 19..<22, 23..<26].map { range in
        OCRLine.Segment(range: range, box: CGRect(x: 100 + 20 * range.lowerBound, y: 100, width: 20 * range.count, height: 40))
    }
    let lines = [OCRLine(text: text, box: CGRect(x: 100, y: 100, width: 520, height: 40), segments: segments)]
    // WHY: At 2×, pixel (250, 120) in “brave” is 125 points right and 60 down from the region origin.
    let result = OCRPointerTextReader.locate(CGPoint(x: 225, y: 260), region: region, imageSize: CGSize(width: 1800, height: 320), lines: lines)
    #expect(result?.text == "Hello brave world.")
    #expect(result?.focusWord == "brave")
}

@Test func paragraphSkipsALineFromANeighbouringColumn() {
    let lines = [
        line("I left my book", y: 72, x: 455),
        line("Sidebar item", y: 80, x: 0),
        line("on the train.", y: 97, x: 457),
    ]
    let order = OCRGeometry.readingOrder(lines.map(\.box)).map { lines[$0] }
    let index = order.firstIndex { $0.text.hasPrefix("on the") }!
    #expect(OCRGeometry.paragraph(around: index, in: order) == ("I left my book on the train.", 15))
    let chinese = [line("今天天气", y: 0), line("很好。", y: 25)]
    #expect(OCRGeometry.paragraph(around: 0, in: chinese) == ("今天天气很好。", 0))
    let split = [line("a well-known trans-", y: 0), line("lation tool", y: 25), line("far note", y: 24, x: 50)]
    #expect(OCRGeometry.paragraph(around: 1, in: [split[2], split[0], split[1]]).text.hasPrefix("a well-known translation tool"))
}

@Test func unboxedLabelsRespectThePointerAndRejectAmbiguousGaps() {
    let region = CGRect(x: 0, y: 0, width: 320, height: 100)
    func locate(_ text: String, x: CGFloat = 20) -> String? {
        OCRPointerTextReader.locate(CGPoint(x: x, y: 22), region: region, imageSize: region.size,
                                    lines: [line(text, y: 10)])?.focusWord.map(String.init)
    }
    #expect(locate("hover") == "hover")
    #expect(locate("I") == "I")
    #expect(locate("今天可以预订座位", x: 75) == "座位")
    #expect(locate("hover", x: 240) == nil)
    #expect(locate("two words") == nil)
    #expect(locate("Yes/No") == nil)
    #expect(locate("well-known") == "well-known")
    #expect(locate("!!!") == nil)
}

@Test func pointerInsideAdjacentControlBeatsThePreviousLinesTolerance() {
    let region = CGRect(x: 0, y: 0, width: 320, height: 100)
    let labels = [line("Previous", y: 0, x: 0), line("Cancel", y: 0, x: 85)]
    func focus(_ x: CGFloat, _ lines: [OCRLine], y: CGFloat = 8) -> Substring? {
        OCRPointerTextReader.locate(CGPoint(x: x, y: y), region: region, imageSize: region.size, lines: lines)?.focusWord
    }
    #expect(focus(84, labels) == "Cancel")
    #expect(focus(78, labels.reversed()) == "Previous")
    #expect(focus(90, labels, y: 80) == nil)
    let missing = OCRLine(text: "Cancel", box: labels[1].box, segments: [.init(range: 0..<6, box: .zero)])
    #expect(focus(95, [missing]) == "Cancel")
    let row = OCRLine(text: "One Two", box: CGRect(x: 0, y: 0, width: 290, height: 20), segments: [
        .init(range: 0..<3, box: line("One", y: 0).box), .init(range: 4..<7, box: line("Two", y: 0, x: 260).box)
    ])
    #expect(focus(90, [row] + labels) == "Cancel")
}

@Test func pointerDoesNotJumpAcrossWideGapsInsideOneRecognitionLine() {
    let first = OCRLine.Segment(range: 0..<4, box: CGRect(x: 0, y: 0, width: 40, height: 16))
    let second = OCRLine.Segment(range: 5..<10, box: CGRect(x: 200, y: 0, width: 50, height: 16))
    let row = OCRLine(text: "Text other", box: first.box.union(second.box), segments: [second, first])
    func offset(_ x: CGFloat) -> Int? { OCRGeometry.hit(at: CGPoint(x: x, y: 8), in: [row])?.offset }
    #expect(offset(100) == nil)
    #expect(offset(45) == 3)
    #expect(offset(240) == 9)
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
