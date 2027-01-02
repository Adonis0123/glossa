import CoreGraphics

// WHY: Two captures of an unchanged place are equal to the pixel. Small grey words differ by little when one letter changes, so no pixel may
// move by more than a window button does when its display is captured again.
package enum PictureMatch {
    private static let step = 4

    package static func isSame(_ a: CGImage, _ b: CGImage) -> Bool {
        guard a.width == b.width, a.height == b.height, let first = bytes(of: a), let second = bytes(of: b) else { return false }
        return first.indices.allSatisfy { abs(Int(first[$0]) - Int(second[$0])) <= step }
    }

    private static func bytes(of image: CGImage) -> [UInt8]? {
        let width = image.width, height = image.height
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let isDrawn = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return isDrawn ? bytes : nil
    }
}
