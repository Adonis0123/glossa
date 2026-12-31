import CoreGraphics
import Foundation
import GlossaCore
import Testing

struct ScreenCropSeamTests {
    private func display(_ id: CGDirectDisplayID, at origin: CGPoint, scale: CGFloat, secret: Bool = false) throws -> ScreenSnapshot {
        let side = Int(100 * scale)
        let context = try #require(CGContext.bitmap(width: side, height: side, space: nil))
        context.translateBy(x: 0, y: CGFloat(side))
        context.scaleBy(x: scale, y: -scale)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 10, y: 10, width: 2, height: 2))
        if secret { context.fill(CGRect(x: 20, y: 20, width: 20, height: 20)) }
        let frame = CGRect(origin: origin, size: CGSize(width: 100, height: 100))
        return ScreenSnapshot(displayID: id, frame: frame, image: try #require(context.makeImage()))
    }

    // WHY: The renderer can replace the entire box and still leak if scaling has already changed its neighbours.
    @Test(arguments: [CGFloat(1), 1.5], [false, true])
    func aTightMaskContainsEveryChangedPixel(scale: CGFloat, vertical: Bool) async throws {
        let retina = try display(1, at: .zero, scale: 2)
        let origin = vertical ? CGPoint(x: 0, y: 100) : CGPoint(x: 100, y: 0)
        let selection = vertical ? CGRect(x: 8, y: 55, width: 80, height: 120) : CGRect(x: 55, y: 8, width: 120, height: 80)
        func crop(secret: Bool) async throws -> CGImage {
            let other = try display(2, at: origin, scale: scale, secret: secret)
            return try #require(await ScreenCrop(selection, on: [retina, other])?.image())
        }
        let plain = try await crop(secret: false), secret = try await crop(secret: true)
        let mask = CGRect(x: vertical ? 24 : 130, y: vertical ? 130 : 24, width: 40, height: 40)
        try #require(plain.width == Int(selection.width * 2) && plain.height == Int(selection.height * 2))
        try #require(plain.width == secret.width && plain.height == secret.height)
        let a = try #require(plain.dataProvider?.data) as Data, b = try #require(secret.dataProvider?.data) as Data
        var inside = 0, outside = 0
        for y in 0..<plain.height {
            for x in 0..<plain.width {
                let i = y * plain.bytesPerRow + 4 * x, j = y * secret.bytesPerRow + 4 * x
                guard a[i..<(i + 4)] != b[j..<(j + 4)] else { continue }
                if mask.contains(CGPoint(x: x, y: y)) { inside += 1 } else { outside += 1 }
            }
        }
        #expect(inside == 1600)
        #expect(outside == 0)
        let x = Int(mask.minX) - 20, y = Int(mask.minY) - 20
        #expect(PixelSample(secret, x: x - 1, y: y)?.sRGB.hexText == "#FFFFFF")
        #expect(PixelSample(secret, x: x, y: y)?.sRGB.hexText == "#000000")
        #expect(PixelSample(secret, x: x + 3, y: y + 3)?.sRGB.hexText == "#000000")
        #expect(PixelSample(secret, x: x + 4, y: y + 3)?.sRGB.hexText == "#FFFFFF")
    }

    @Test func invalidScalesCannotReachThePixelSizeLabel() throws {
        let left = try display(1, at: CGPoint(x: -100, y: 0), scale: 2)
        var right = try display(2, at: .zero, scale: 1)
        let selection = CGRect(x: -2, y: 0, width: 4, height: 40)
        for width in [CGFloat.leastNonzeroMagnitude, 1e-20, .infinity] {
            right.frame.size.width = width
            #expect(ScreenCrop(selection, on: [left, right]) == nil)
        }
    }
}
