import AppKit
import GlossaCore
import Testing
@testable import GlossaCapture

@MainActor
@Suite struct ImageClipboardTests {
    private func pixels() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 117, height: 83, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 117, height: 83))
        return try #require(context.makeImage())
    }

    @Test func rawPNGIsPasteableAndSurvivesSelectionCopy() async throws {
        let board = NSPasteboard(name: .init(UUID().uuidString))
        defer { board.releaseGlobally() }
        let manager = ImageClipboard(board)
        let access = SystemPasteboard(board)
        let before = board.changeCount
        let copied = manager.copy(try pixels()) { result in #expect(result == .copied) }
        #expect(board.types?.contains(.png) == true)
        #expect(board.data(forType: .png)?.isEmpty == false)
        await copied.value
        let png = try #require(board.data(forType: .png))
        #expect(board.string(forType: .string) == nil)
        #expect(!SimulatedCopy.isOurs(access, before: before, target: CopyTarget(bundleID: "other.editor", isStillFrontmost: { true })))
        let items = try #require(access.snapshot())
        board.clearContents()
        board.setString("selection", forType: .string)
        access.restore(items)
        #expect(board.data(forType: .png) == png)
        let pasted = try #require(board.readObjects(forClasses: [NSImage.self])?.first as? NSImage)
        let image = try #require(pasted.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #expect(image.width == 117 && image.height == 83)
        #expect(NSBitmapImageRep(cgImage: image).colorAt(x: 58, y: 40)?.redComponent == 1)
    }

    @Test func slowEncoderDoesNotOverwriteNewClipboardContent() async throws {
        let board = NSPasteboard(name: .init(UUID().uuidString))
        defer { board.releaseGlobally() }
        let manager = ImageClipboard(board)
        let task = manager.copy(try pixels()) { result in #expect(result == .superseded) }
        board.clearContents()
        board.setString("newer", forType: .string)
        await task.value
        #expect(board.string(forType: .string) == "newer")
        #expect(board.data(forType: .png) == nil)
    }

    @Test func failedEncodingDoesNotClearThePasteboard() async throws {
        let board = NSPasteboard(name: .init(UUID().uuidString))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("kept", forType: .string)
        let manager = ImageClipboard(board) { _ in throw CocoaError(.fileWriteUnknown) }
        await manager.copy(try pixels()) { result in #expect(result == .failed) }.value
        #expect(board.string(forType: .string) == "kept")
    }
}
