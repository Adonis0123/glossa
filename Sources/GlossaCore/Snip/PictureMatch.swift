import CoreGraphics

// WHY: Two captures of an unchanged place are equal to the pixel. A few stray ones come from dithering, while one changed letter moves many more.
package enum PictureMatch {
    private static let stray = 12, step = 24

    package static func isSame(_ a: CGImage, _ b: CGImage) -> Bool {
        guard a.width == b.width, a.height == b.height, let first = bytes(of: a), let second = bytes(of: b) else { return false }
        var changed = 0
        for pixel in stride(from: 0, to: first.count, by: 4) where (0..<3).contains(where: { abs(Int(first[pixel + $0]) - Int(second[pixel + $0])) > step }) {
            changed += 1
            if changed > stray { return false }
        }
        return true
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
