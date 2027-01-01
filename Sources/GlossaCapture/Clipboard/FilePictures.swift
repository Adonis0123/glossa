import AVFoundation
import QuickLookThumbnailing

// WHY: Opening a file in a guarded folder makes macOS ask the user. Callers decide whether that is welcome before they call this.
public enum FilePictures {
    public static func picture(of url: URL, longest: CGFloat) async -> CGImage? {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: longest, height: longest), scale: 2, representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
    }

    public static func seconds(of url: URL) async -> Double? {
        guard let time = try? await AVURLAsset(url: url).load(.duration).seconds, time.isFinite, time > 0 else { return nil }
        return time
    }

#if DEBUG
    // WHY: Previews need a real video, and the repository should not carry one.
    public static func film(_ image: CGImage, to url: URL) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov), width = image.width / 2 * 2, height = image.height / 2 * 2
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32ARGB, nil, &buffer)
        guard let buffer else { return }
        CVPixelBufferLockBaseAddress(buffer, [])
        CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)?
            .draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for second in [0, 41] {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            frames.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(second), timescale: 1))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 42, timescale: 1))
        await writer.finishWriting()
    }
#endif
}
