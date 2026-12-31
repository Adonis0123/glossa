import CoreGraphics
import Testing
@testable import GlossaCore

private let main1x = CGRect(x: 0, y: 0, width: 1920, height: 1080)

private func pixels(_ display: CGRect, scale: CGFloat) -> CGSize {
    CGSize(width: display.width * scale, height: display.height * scale)
}

@Test func tinyAndEmptySelectionsDoNotCount() {
    #expect(!RegionGeometry.isLargeEnough(.zero))
    #expect(!RegionGeometry.isLargeEnough(CGRect(x: 0, y: 0, width: 3.9, height: 100)))
    #expect(!RegionGeometry.isLargeEnough(CGRect(x: 0, y: 0, width: 100, height: 3.5)))
    #expect(RegionGeometry.isLargeEnough(CGRect(x: 0, y: 0, width: 4, height: 4)))
    #expect(RegionGeometry.pixelRect(for: CGRect(x: 10, y: 10, width: 0, height: 0), display: main1x, pixelSize: pixels(main1x, scale: 1)) == nil)
    let label = RegionGeometry.pixelSize(of: CGRect(x: 10, y: 10, width: 0, height: 20), display: main1x, pixelSize: pixels(main1x, scale: 1))
    #expect(label == (0, 0))
    let outside = CGRect(x: 3000, y: 0, width: 10, height: 10)
    #expect(RegionGeometry.pixelRect(for: outside, display: main1x, pixelSize: main1x.size) == nil)
}

@Test func halfPointEdgesRoundOutwardsToWholePixels() {
    let display = CGRect(x: 0, y: 0, width: 100, height: 100)
    #expect(RegionGeometry.pixelRect(for: CGRect(x: 10.5, y: 10.5, width: 0.5, height: 0.5), display: display, pixelSize: pixels(display, scale: 2))
        == CGRect(x: 21, y: 21, width: 1, height: 1))
    #expect(RegionGeometry.pixelRect(for: CGRect(x: 10.5, y: 10.5, width: 0.5, height: 0.5), display: display, pixelSize: pixels(display, scale: 3))
        == CGRect(x: 31, y: 31, width: 2, height: 2))
    #expect(RegionGeometry.pixelRect(for: CGRect(x: 0, y: 0, width: 10.5, height: 7), display: display, pixelSize: pixels(display, scale: 3))
        == CGRect(x: 0, y: 0, width: 32, height: 21))
    // WHY: Floating-point noise on a whole pixel does not add a pixel.
    #expect(RegionGeometry.pixelRect(for: CGRect(x: 10.0000001, y: 0, width: 9.9999998, height: 10), display: display, pixelSize: pixels(display, scale: 2))
        == CGRect(x: 20, y: 0, width: 20, height: 20))
}

@Test func cropComesFromTheFrozenPixelsUnderTheSelection() throws {
    let snapshot = ScreenSnapshot(displayID: 7, frame: CGRect(x: -20, y: -10, width: 20, height: 10), image: try halves(width: 40, height: 20))
    let crop = try #require(snapshot.crop(CGRect(x: -10, y: -10, width: 10, height: 10)))
    #expect(crop.width == 20 && crop.height == 20)
    let colours = try rgb(of: crop)
    #expect(colours.allSatisfy { $0 == [0, 0, 255] })
    let label = RegionGeometry.pixelSize(of: CGRect(x: -10, y: -10, width: 10, height: 10),
                                          display: snapshot.frame, pixelSize: snapshot.pixelSize)
    #expect(label == (crop.width, crop.height))
}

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
    drag.update(to: CGPoint(x: 100, y: 2000), moving: false)
    #expect(display.contains(drag.rect))

    let desktop = CGRect(x: 0, y: 0, width: 400, height: 300)
    var shaped = RegionDrag(start: CGPoint(x: 100, y: 100), display: desktop)
    shaped.update(to: CGPoint(x: 60, y: 110), moving: false, aspectLocked: true)
    #expect(shaped.rect == CGRect(x: 60, y: 100, width: 40, height: 40) && shaped.corner == CGPoint(x: 60, y: 140))
    shaped.update(to: CGPoint(x: 70, y: 120), moving: true, aspectLocked: false)
    #expect(shaped.rect == CGRect(x: 70, y: 110, width: 40, height: 40), "A move keeps the shape, whatever keys change meanwhile")
    shaped.update(to: CGPoint(x: 70, y: 120), moving: false)
    #expect(shaped.rect == CGRect(x: 70, y: 110, width: 40, height: 10), "Without Shift the corner is back at the hand")
    shaped.update(to: CGPoint(x: 70, y: 130), moving: false, centered: true)
    #expect(shaped.rect == CGRect(x: 70, y: 90, width: 80, height: 40))
    shaped.update(to: CGPoint(x: 400, y: 130), moving: false, centered: true)
    #expect(shaped.rect == CGRect(x: 0, y: 90, width: 220, height: 40), "The centre holds at the edge of the desktop")
    shaped.update(to: CGPoint(x: 400, y: 130), moving: false, aspectLocked: true, centered: true)
    #expect(shaped.rect == CGRect(x: 0, y: 0, width: 220, height: 220))
    shaped.update(to: CGPoint(x: 400, y: 130), moving: false, aspectLocked: true)
    #expect(shaped.rect == CGRect(x: 110, y: 110, width: 190, height: 190), "The square stops growing where the desktop ends")
}
