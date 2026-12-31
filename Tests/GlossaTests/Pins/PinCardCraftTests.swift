import AppKit
import GlossaCanvas
import GlossaCapture
import GlossaCore
import ImageIO
import SwiftUI
import Testing
@testable import Glossa

@MainActor
private final class NoText: SnipTextServing {
    func lines(in image: CGImage) async throws -> [RecognizedLine] { [] }
    func document(for crop: SnipTextCrop, purpose: ImagePurpose) -> ImageTranslation { fatalError("No test here translates") }
}

@MainActor
@Suite struct PinCardCraftTests {
    private func pin(_ content: PinnedItem.Content, size: CGSize, folder: URL = .temporaryDirectory, redacted: Bool = false) -> PinModel {
        let board = NSPasteboard.withUniqueName()
        let services = SnipServices(detector: DetectionLane.makeDetector(), text: NoText(), renderer: Canvas.renderer,
            makeEditor: { _, _, _ in fatalError("No test here annotates") },
            exporter: SnipExporter(clipboard: ImageClipboard(board), pasteboard: board, folder: { folder }, confirm: { _, _, _ in }),
            pasteboard: board, preferences: { CapturePreferences() })
        let home = CGRect(origin: CGPoint(x: 40, y: 60), size: size)
        var document = AnnotationDocument(viewport: home)
        if redacted {
            document.nodes = [AnnotationNode(shape: .redact(.rect(home.insetBy(dx: 8, dy: 8)), .solidMask),
                                             style: AnnotationStyle(color: Theme.Ink.standard, lineWidth: 1))]
        }
        return PinModel(PinnedItem(content: content, document: document, placement: .init(center: CGPoint(x: home.midX, y: home.midY))), services: services)
    }

    // WHY: Red, grey, blue and green lie where neither black nor white ink reaches 7:1, so choosing between the two is not enough.
    @Test(arguments: [0xF76B15, 0xFFC53D, 0x0B1F4B, 0x000000, 0xFFFFFF, 0xFF0000, 0x808080, 0x3E63DD, 0x30A46C] as [UInt32], [1, 0.5, 0.05])
    func everySwatchCarriesReadableValues(hex: UInt32, alpha: Double) throws {
        var color = InkColor(hex: hex)
        color.alpha = alpha
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            try #require(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
                #expect(PinArtwork.caption(on: color).contrast >= 7, "\(name.rawValue)")
            }
        }
        guard alpha == 1 else { return }
        let artwork = PinArtwork(.color(color)), size = artwork.size()
        let bitmap = try #require(artwork.pixels(size: size).flatMap(PixelBitmap.init))
        func pixel(_ x: Int, _ y: Int) -> PixelColor {
            let start = (y * bitmap.width + x) * 4
            return PixelColor(red: bitmap.bytes[start], green: bitmap.bytes[start + 1], blue: bitmap.bytes[start + 2])
        }
        #expect(bitmap.width == Int(size.width) * 2 && bitmap.height == Int(size.height) * 2)
        #expect(pixel(bitmap.width / 2, 8) == PixelColor(red: UInt8(hex >> 16 & 0xFF), green: UInt8(hex >> 8 & 0xFF), blue: UInt8(hex & 0xFF)))
        // WHY: The two rows are found by their ink, and the empty space just before them is what that ink stands on.
        let back = pixel(22, bitmap.height - 40)
        let inked = (bitmap.height - 100..<bitmap.height).filter { y in (28..<bitmap.width - 28).contains { pixel($0, y).contrast(with: back) >= 7 } }
        #expect(inked.count > 24, "Both rows reach full contrast on the card itself")
        #expect((bitmap.height - 80..<bitmap.height - 24).allSatisfy { y in (bitmap.width - 28..<bitmap.width - 16).allSatisfy { pixel($0, y) == back } },
                "No value runs into the margin")
    }

    @Test func exportedPinsKeepTheirSizeInPoints() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "glossa-pin-dpi-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let size = CGSize(width: 60, height: 40)
        func image(_ scale: Int) throws -> CGImage {
            try #require(CGContext.bitmap(width: 60 * scale, height: 40 * scale, space: CGColorSpace(name: CGColorSpace.sRGB))?.makeImage())
        }
        let text = PinnedItem.Content.text("Seat 8A\n靠窗座位"), color = PinnedItem.Content.color(InkColor(hex: 0x3E63DD))
        let textSize = PinArtwork(text).size(), colorSize = PinArtwork(color).size()
        let cases: [(PinModel, PinCommand, Double)] = [
            (pin(.image(try image(1)), size: size, folder: folder), .copy, 72.0),
            (pin(.image(try image(2)), size: size, folder: folder), .copy, 144),
            (pin(.image(try image(3)), size: size, folder: folder), .copy, 216),
            (pin(text, size: textSize, folder: folder, redacted: true), .copy, 144),
            (pin(text, size: textSize, folder: folder), .copyImage, 144),
            (pin(color, size: colorSize, folder: folder), .copyImage, 144),
        ]
        defer { cases.forEach { $0.0.services.pasteboard.releaseGlobally() } }
        for (pin, copyCommand, density) in cases {
            for turned in [false, true] {
                if turned { pin.perform(.turn(1)); pin.perform(.zoomIn) }
                let shown = try #require(await pin.visibleImage())
                pin.services.pasteboard.clearContents()
                await pin.perform(copyCommand)?.value
                await waitUntil { pin.services.pasteboard.data(forType: .png) != nil }
                let copied = try #require(pin.services.pasteboard.data(forType: .png))
                await pin.perform(.quickSave)?.value
                let savedURL = try #require(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
                let saved = try Data(contentsOf: savedURL)
                try FileManager.default.removeItem(at: savedURL)
                for png in [copied, saved] {
                    let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
                    let info = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
                    for key in [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] { #expect(abs(try #require(info[key] as? Double) - density) < 0.1) }
                    let pasted = try #require(NSImage(data: png)).size, home = pin.home.size
                    #expect(abs(pasted.width - (turned ? home.height : home.width)) < 0.1 && abs(pasted.height - (turned ? home.width : home.height)) < 0.1)
                    let back = try #require(await PinClipboard.decode(png))
                    #expect(back.width == shown.width && back.height == shown.height, "Density never costs a pixel")
                }
            }
        }
    }

    // WHY: The interface language is shared by the whole process, so both languages are measured from their own words instead of switching it.
    @Test func theBarShowsWholeMessagesAndActionNamesInBothLanguages() {
        let pin = pin(.color(InkColor(hex: 0x3E63DD)), size: CGSize(width: 184, height: 112)), font = NSFont.systemFont(ofSize: Theme.FontSize.sm)
        func bar(_ reading: PinModel.Reading) -> CGSize {
            pin.preview(reading)
            return NSHostingView(rootView: PinStatusBar(pin: pin, theme: .indigo)).fittingSize
        }
        let long = ["Couldn’t create the translated image. You can still copy the translation. " + "Check the connection, then try again or choose another engine in Settings. ",
                    "没能生成译图，但你还可以复制译文。请检查网络连接，然后重试，或在设置中换一个翻译引擎。"].map { $0 + $0 }
        for message in long {
            let needed = (message as NSString).boundingRect(with: CGSize(width: 320, height: 1000), options: .usesLineFragmentOrigin, attributes: [.font: font]).height
            #expect(bar(.failed(message)).height >= needed + 18, "\(message)")
        }
        for reading in [PinModel.Reading.reading(isSlow: false), .reading(isSlow: true), .text, .empty, .translating(done: 1, total: 8), .translated, .failed("图片读取失败。")] {
            let size = bar(reading)
            #expect(size.height >= 42 && size.width > 80 && size.width < 640, "\(reading)")
        }
        #expect(bar(.translating(done: 11, total: 88)).width == bar(.translating(done: 48, total: 88)).width, "Counting must not make the bar shake")
        for title in ["Copy All Text", "Show Translation", "Try Again", "复制全部文字", "显示译图", "重试"] {
            let host = NSHostingView(rootView: PinBarLabel(title: title).frame(width: 10))
            let drawn = NSHostingView(rootView: PinBarLabel(title: title)).fittingSize
            let words = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: Theme.FontSize.sm, weight: .medium)])
            #expect(drawn.width >= words.width - 1 && drawn.height >= words.height - 1 && host.fittingSize.height == drawn.height, "\(title)")
        }
    }
}
