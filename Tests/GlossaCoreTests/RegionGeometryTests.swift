import CoreGraphics
import Testing
@testable import GlossaCore

// Displays in global points, origin top-left of the main display.
private let main1x = CGRect(x: 0, y: 0, width: 1920, height: 1080)
private let right2x = CGRect(x: 1920, y: 0, width: 1512, height: 982)
private let left1x = CGRect(x: -1920, y: -98, width: 1920, height: 1080)
private let above2x = CGRect(x: 200, y: -1440, width: 2560, height: 1440)

private func pixels(_ display: CGRect, scale: CGFloat) -> CGSize {
    CGSize(width: display.width * scale, height: display.height * scale)
}

@Test func pixelRectFollowsEachDisplaysScale() {
    let onRetina = RegionGeometry.pixelRect(for: CGRect(x: 2000, y: 100, width: 100, height: 50), display: right2x, pixelSize: pixels(right2x, scale: 2))
    #expect(onRetina == CGRect(x: 160, y: 200, width: 200, height: 100))
    let onPlain = RegionGeometry.pixelRect(for: CGRect(x: 10, y: 20, width: 100, height: 50), display: main1x, pixelSize: pixels(main1x, scale: 1))
    #expect(onPlain == CGRect(x: 10, y: 20, width: 100, height: 50))
}

@Test func pixelRectOnDisplaysLeftOfAndAboveTheMainOne() {
    let left = RegionGeometry.pixelRect(for: CGRect(x: -1900, y: -90, width: 100, height: 40), display: left1x, pixelSize: pixels(left1x, scale: 1))
    #expect(left == CGRect(x: 20, y: 8, width: 100, height: 40))
    let above = RegionGeometry.pixelRect(for: CGRect(x: 300, y: -1400, width: 10, height: 10), display: above2x, pixelSize: pixels(above2x, scale: 2))
    #expect(above == CGRect(x: 200, y: 80, width: 20, height: 20))
}

@Test func selectionStaysOnTheDisplayWhereTheDragStarted() {
    // Dragging from the main display onto the Retina display to its right stops at the shared edge.
    let across = RegionGeometry.selection(from: CGPoint(x: 1800, y: 900), to: CGPoint(x: 2500, y: 1500), within: main1x)
    #expect(across == CGRect(x: 1800, y: 900, width: 120, height: 180))
    // Dragging up and left off the display above stops at its top-left corner.
    let corner = RegionGeometry.selection(from: CGPoint(x: 400, y: -1300), to: CGPoint(x: -50, y: -2000), within: above2x)
    #expect(corner == CGRect(x: 200, y: -1440, width: 200, height: 140))
    // On a negative-origin display the far edge is x = 0.
    let leftEdge = RegionGeometry.selection(from: CGPoint(x: -100, y: 0), to: CGPoint(x: 300, y: 50), within: left1x)
    #expect(leftEdge == CGRect(x: -100, y: 0, width: 100, height: 50))
}

@Test func pixelRectIsCutToTheDisplay() {
    let partly = RegionGeometry.pixelRect(for: CGRect(x: 1900, y: 1060, width: 100, height: 100), display: main1x, pixelSize: pixels(main1x, scale: 1))
    #expect(partly == CGRect(x: 1900, y: 1060, width: 20, height: 20))
    #expect(RegionGeometry.pixelRect(for: CGRect(x: 3000, y: 0, width: 10, height: 10), display: main1x, pixelSize: pixels(main1x, scale: 1)) == nil)
}

@Test func tinyAndEmptySelectionsDoNotCount() {
    #expect(!RegionGeometry.isLargeEnough(.zero))
    #expect(!RegionGeometry.isLargeEnough(CGRect(x: 0, y: 0, width: 3.9, height: 100)))
    #expect(!RegionGeometry.isLargeEnough(CGRect(x: 0, y: 0, width: 100, height: 3.5)))
    #expect(RegionGeometry.isLargeEnough(CGRect(x: 0, y: 0, width: 4, height: 4)))
    #expect(RegionGeometry.pixelRect(for: CGRect(x: 10, y: 10, width: 0, height: 0), display: main1x, pixelSize: pixels(main1x, scale: 1)) == nil)
    let label = RegionGeometry.pixelSize(of: CGRect(x: 10, y: 10, width: 0, height: 20), display: main1x, pixelSize: pixels(main1x, scale: 1))
    #expect(label == (0, 0))
}

@Test func halfPointEdgesRoundOutwardsToWholePixels() {
    let display = CGRect(x: 0, y: 0, width: 100, height: 100)
    // 0.5 pt at 2x is exactly one pixel.
    #expect(RegionGeometry.pixelRect(for: CGRect(x: 10.5, y: 10.5, width: 0.5, height: 0.5), display: display, pixelSize: pixels(display, scale: 2))
        == CGRect(x: 21, y: 21, width: 1, height: 1))
    // At 3x the same edges fall mid-pixel (31.5 and 33); the half-covered pixel is kept.
    #expect(RegionGeometry.pixelRect(for: CGRect(x: 10.5, y: 10.5, width: 0.5, height: 0.5), display: display, pixelSize: pixels(display, scale: 3))
        == CGRect(x: 31, y: 31, width: 2, height: 2))
    #expect(RegionGeometry.pixelRect(for: CGRect(x: 0, y: 0, width: 10.5, height: 7), display: display, pixelSize: pixels(display, scale: 3))
        == CGRect(x: 0, y: 0, width: 32, height: 21))
    // Floating-point noise on a whole pixel does not add a pixel.
    #expect(RegionGeometry.pixelRect(for: CGRect(x: 10.0000001, y: 0, width: 9.9999998, height: 10), display: display, pixelSize: pixels(display, scale: 2))
        == CGRect(x: 20, y: 0, width: 20, height: 20))
}

@Test func sizeLabelMatchesTheCrop() throws {
    let snapshot = ScreenSnapshot(displayID: 7, frame: CGRect(x: -20, y: -10, width: 20, height: 10), image: try halves(width: 40, height: 20))
    #expect(snapshot.scale == 2)
    let selection = CGRect(x: -10.5, y: -10, width: 10.5, height: 5)
    let label = RegionGeometry.pixelSize(of: selection, display: snapshot.frame, pixelSize: snapshot.pixelSize)
    let crop = try #require(snapshot.crop(selection))
    #expect(label == (crop.width, crop.height))
    #expect(label == (21, 10))
}

@Test func cropComesFromTheFrozenPixelsUnderTheSelection() throws {
    // Left half red, right half blue; the display sits left of and above the main one, at 2x.
    let snapshot = ScreenSnapshot(displayID: 7, frame: CGRect(x: -20, y: -10, width: 20, height: 10), image: try halves(width: 40, height: 20))
    let crop = try #require(snapshot.crop(CGRect(x: -10, y: -10, width: 10, height: 10)))
    #expect(crop.width == 20 && crop.height == 20)
    let colours = try rgb(of: crop)
    #expect(colours.allSatisfy { $0 == [0, 0, 255] })
}

/// An RGBA image whose left half is red and right half blue.
private func halves(width: Int, height: Int) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
    context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
    context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
    return try #require(context.makeImage())
}

private func rgb(of image: CGImage) throws -> [[UInt8]] {
    let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    return (0..<(image.width * image.height)).map { [data[$0 * 4], data[$0 * 4 + 1], data[$0 * 4 + 2]] }
}

@Test func magnifierFollowsTheActualCornerAfterNudgingOnAnotherRetinaScreen() {
    let display = CGRect(x: -1700, y: -90, width: 1700, height: 950)
    var drag = RegionDrag(start: CGPoint(x: -480, y: 360), display: display)
    drag.update(to: CGPoint(x: -750, y: 300), moving: false)
    drag.nudge(dx: -0.5, dy: -5, moving: false)
    #expect(drag.corner == CGPoint(x: -750.5, y: 295))
    drag.update(to: CGPoint(x: -760, y: 320), moving: true)
    #expect(drag.corner == CGPoint(x: -760.5, y: 315))
    #expect(drag.rect.origin == drag.corner)
    drag.update(to: CGPoint(x: -760, y: 320), moving: false)
    #expect(drag.rect.size == CGSize(width: 270.5, height: 65))
}
