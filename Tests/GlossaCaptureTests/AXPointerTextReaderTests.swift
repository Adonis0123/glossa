import CoreGraphics
import Foundation
import Testing
@testable import GlossaCapture

private func box(_ index: Int) -> CGRect? {
    guard index >= 0, index < 20 else { return nil }
    return CGRect(x: 100 + CGFloat(index % 10) * 10, y: 50 + CGFloat(index / 10) * 20, width: 10, height: 20)
}

@Test func characterIndexFindsTheBoxUnderThePoint() {
    #expect(AXPointerTextReader.characterIndex(at: CGPoint(x: 105, y: 60), count: 20, bounds: box) == 0)
    #expect(AXPointerTextReader.characterIndex(at: CGPoint(x: 135, y: 60), count: 20, bounds: box) == 3)
    #expect(AXPointerTextReader.characterIndex(at: CGPoint(x: 195, y: 85), count: 20, bounds: box) == 19)
    #expect(AXPointerTextReader.characterIndex(at: CGPoint(x: 112, y: 75), count: 20, bounds: box) == 11)
    #expect(AXPointerTextReader.characterIndex(at: CGPoint(x: 250, y: 60), count: 20, bounds: box) == nil)
    #expect(AXPointerTextReader.characterIndex(at: CGPoint(x: 150, y: 200), count: 20, bounds: box) == nil)
    #expect(AXPointerTextReader.characterIndex(at: CGPoint(x: 150, y: 60), count: 20, bounds: { _ in nil }) == nil)
}

@Test func locateHandlesTheEndAndSurrogatePairs() {
    #expect(AXPointerTextReader.locate(in: "Hello world.", utf16Offset: 99)?.focusWord == nil)
    #expect(AXPointerTextReader.locate(in: "Hello world.", utf16Offset: 5)?.focusWord == "Hello")
    #expect(AXPointerTextReader.locate(in: "“Hello”", utf16Offset: 0)?.focusWord == "Hello")
    #expect(AXPointerTextReader.locate(in: "book, please", utf16Offset: 4)?.focusWord == "book")
    #expect(AXPointerTextReader.locate(in: "😀 ready", utf16Offset: 2)?.focusWord == "ready")
    #expect(AXPointerTextReader.locate(in: "a  b", utf16Offset: 1) == nil)
    #expect(AXPointerTextReader.locate(in: "a\nb", utf16Offset: 1) == nil)
    #expect(AXPointerTextReader.locate(in: "a\tb", utf16Offset: 1) == nil)
    #expect(AXPointerTextReader.locate(in: " — ", utf16Offset: 1) == nil)
    #expect(AXPointerTextReader.locate(in: "Hello world", utf16Offset: 99)?.focusWord == "world")
    // WHY: Offset 4 falls inside the emoji’s surrogate pair.
    #expect(AXPointerTextReader.locate(in: "Hi 😀 there", utf16Offset: 4)?.focusWord != "there")
    #expect(AXPointerTextReader.locate(in: "Hi 😀 there", utf16Offset: 7)?.focusWord == "there")
    #expect(AXPointerTextReader.locate(in: "", utf16Offset: 0) == nil)
    let window = AXPointerTextReader.textWindow(around: 10, total: 50, radius: 600)
    #expect(window.location == 0 && window.length == 50)
}

@Test func reportedSelectionRangeAvoidsAClipboardRoundTrip() {
    let sample = "A 👩🏽‍💻 detail" as NSString
    let bounds = sample.range(of: "👩🏽‍💻")
    for reportsText in [true, false] {
        let span = CFRange(location: bounds.location, length: bounds.length)
        let answer = SelectionReader.resolveEmptySelection(reportsText: reportsText, range: span, pid: 42) {
            sample.substring(with: NSRange(location: $0.location, length: $0.length))
        }
        #expect(answer == .text("👩🏽‍💻"))
        let caret = SelectionReader.resolveEmptySelection(reportsText: reportsText, range: CFRange(location: 2, length: 0), pid: 42) { _ in
            Issue.record("A caret has no text to read")
            return nil
        }
        #expect(caret == .empty(pid: 42))
    }
    for bad in [CFRange(location: -1, length: 2), CFRange(location: Int.max - 2, length: 4)] {
        let result = SelectionReader.resolveEmptySelection(reportsText: false, range: bad, pid: 42) { _ in
            Issue.record("Invalid ranges must not be sent to the focused application")
            return nil
        }
        #expect(result == .unavailable)
    }
}

@Test func webSelectionPrefersTheFocusedMarkerToSimulatedCopyOnlyWhenNeeded() {
    let span = CFRange(location: 20, length: 4)
    for fallback in [SelectionReader.AccessibilitySelection.unavailable, .empty(pid: 42)] {
        #expect(SelectionReader.resolveWebSelection(fallback, range: nil, pid: 42) { "selected" } == .text("selected"))
        #expect(SelectionReader.resolveWebSelection(fallback, range: nil, pid: 42) { nil } == fallback)
    }
    #expect(SelectionReader.resolveWebSelection(.unavailable, range: nil, pid: 42) { "" } == .empty(pid: 42))
    #expect(SelectionReader.resolveWebSelection(.unavailable, range: span, pid: 42) { "" } == .unavailable)
    let caret = CFRange(location: 3, length: 0)
    for direct in [SelectionReader.AccessibilitySelection.text("ok"), .empty(pid: 42)] {
        #expect(SelectionReader.resolveWebSelection(direct, range: caret, pid: 42) {
            Issue.record("Don't query a marker if a standard selection or caret was reported")
            return nil
        } == direct)
    }
}
