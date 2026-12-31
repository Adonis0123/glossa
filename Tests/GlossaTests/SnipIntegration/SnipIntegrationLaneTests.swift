import AppKit
import CoreGraphics
import Foundation
import GlossaCanvas
import GlossaCore
import ImageIO
import Synchronization
import Testing
@testable import Glossa
@testable import GlossaCapture

private final class BufferReleaseBox: @unchecked Sendable {
    let released = Mutex(false)
    let pointer: UnsafeMutableRawPointer
    init(byteCount: Int) {
        pointer = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 16)
        pointer.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
    }
    func markReleased() {
        pointer.deallocate()
        released.withLock { $0 = true }
    }
}

private func encodedDisplayImage(width: Int, height: Int, tag: UInt8, spaceName: CFString) throws -> CGImage {
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let offset = (y * width + x) * 4
            (bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3]) = (tag, UInt8(min(x * 2, 255)), UInt8(min(y * 3, 255)), 255)
        }
    }
    let space = try #require(CGColorSpace(name: spaceName)), provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                space: space, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
}

private func tracked4KImage(
    width: Int, height: Int, fillRect: CGRect, fillRGBA: (UInt8, UInt8, UInt8, UInt8), spaceName: CFString = CGColorSpace.displayP3
) throws -> (image: CGImage, box: BufferReleaseBox) {
    let byteCount = width * height * 4, box = BufferReleaseBox(byteCount: byteCount)
    let pixels = box.pointer.assumingMemoryBound(to: UInt8.self)
    for y in max(0, Int(fillRect.minY))..<min(height, Int(fillRect.maxY)) {
        for x in max(0, Int(fillRect.minX))..<min(width, Int(fillRect.maxX)) {
            let offset = (y * width + x) * 4
            (pixels[offset], pixels[offset + 1], pixels[offset + 2], pixels[offset + 3]) = fillRGBA
        }
    }
    let space = try #require(CGColorSpace(name: spaceName)), unmanaged = Unmanaged.passRetained(box)
    guard let provider = CGDataProvider(dataInfo: unmanaged.toOpaque(), data: box.pointer, size: byteCount, releaseData: { info, _, _ in
        guard let info else { return }
        Unmanaged<BufferReleaseBox>.fromOpaque(info).takeRetainedValue().markReleased()
    }) else {
        unmanaged.release()
        box.markReleased()
        throw CocoaError(.fileReadUnknown)
    }
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                     space: space, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    return (image, box)
}

private func floatDisplayP3Image(red: Float, green: Float, blue: Float, alpha: Float) throws -> CGImage {
    let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
    let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGImageByteOrderInfo.order32Little.rawValue
    let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 32, bytesPerRow: 64, space: space, bitmapInfo: info))
    let data = try #require(context.data?.assumingMemoryBound(to: Float.self))
    for i in 0..<16 {
        (data[i * 4], data[i * 4 + 1], data[i * 4 + 2], data[i * 4 + 3]) = (red * alpha, green * alpha, blue * alpha, alpha)
    }
    return try #require(context.makeImage())
}

private func solidBitmap(width: Int, height: Int, color: CGColor, spaceName: CFString = CGColorSpace.displayP3) throws -> CGImage {
    let context = try #require(CGContext.bitmap(width: width, height: height, space: CGColorSpace(name: spaceName)))
    context.setFillColor(color)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return try #require(context.makeImage())
}

private func pixelRow(_ colors: [UInt32]) throws -> CGImage {
    let bytes: [UInt8] = colors.flatMap { hex -> [UInt8] in [UInt8(hex >> 16 & 0xFF), UInt8(hex >> 8 & 0xFF), UInt8(hex & 0xFF), 255] }
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB)), provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
    return try #require(CGImage(width: colors.count, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytes.count, space: space,
                                bitmapInfo: .init(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil,
                                shouldInterpolate: false, intent: .defaultIntent))
}

// WHY: What Vision returns: a box per Chinese character, one shared box for every letter of a Latin word, and `.zero` for a space.
private func visionLine(_ parts: [(text: String, x: ClosedRange<CGFloat>?)], y: CGFloat, height: CGFloat = 20) -> RecognizedLine {
    var segments: [RecognizedLine.Segment] = [], offset = 0
    for part in parts {
        let box = part.x.map { CGRect(x: $0.lowerBound, y: y, width: $0.upperBound - $0.lowerBound, height: height) } ?? .zero
        for _ in part.text { segments.append(.init(range: offset..<(offset + 1), box: box)); offset += 1 }
    }
    let spans = parts.compactMap(\.x), left = spans.map(\.lowerBound).min() ?? 0, right = spans.map(\.upperBound).max() ?? 0
    return RecognizedLine(text: parts.map(\.text).joined(), box: CGRect(x: left, y: y, width: right - left, height: height), segments: segments)
}

private func liveTextMap() -> TextSelectionMap {
    TextSelectionMap([
        visionLine([("截", 100...120), ("图", 120...140), (" ", nil), ("Glossa", 150...210), (" ", nil), ("预", 220...240), ("览", 240...260)], y: 40),
        visionLine([("复", 100...120), ("制", 120...140), (" ", nil), ("Text", 150...190)], y: 80),
        visionLine([("末", 100...120), ("尾", 120...140), (" ", nil)], y: 120),
    ], size: CGSize(width: 400, height: 200)) { $0.map { _ in 1 } }
}

private struct P3ColorVector: Sendable { let red, green, blue, alpha: Double; let expectsGamutShift: Bool }

@MainActor
final class LaneOverlaySpy: SnipOverlayPresenting {
    var sessions: [SnipSession] = [], received: [HotkeyAction] = []
    var tookKeyboard: (@MainActor () -> Void)?
    var finish: CheckedContinuation<SnipResult, Never>?
    var dismissals = 0
    var rememberDraft: (@MainActor (CaptureHistoryRing.Entry) -> Void)?
    func run(_ session: SnipSession, tookKeyboard: @escaping @MainActor () -> Void) async -> SnipResult {
        sessions.append(session)
        self.tookKeyboard = tookKeyboard
        return await withCheckedContinuation { finish = $0 }
    }
    func receive(_ action: HotkeyAction) { received.append(action) }
    func dismiss() { dismissals += 1 }
    func resume(_ result: SnipResult) { finish.take()?.resume(returning: result) }
    func preview(_ scene: String) -> NSWindow? { nil }
}

// WHY: Models W5's PinBoarding contract (on-screen windowIDs, visibility toggle, click-through recovery) to enforce coordinator invariants.
@MainActor
final class StatefulPinBoardSpy: PinBoarding {
    var items: [PinnedItem] = [], colors: [InkColor] = [], areHidden = false, clickThroughIDs: Set<UUID> = [], committedEdits = 0
    var onChange: (() -> Void)?
    var onAdd: ((Bool) -> Void)?
    var windowIDs: Set<CGWindowID> { areHidden ? [] : Set(items.indices.map { CGWindowID(100 + $0) }) }
    var isEmpty: Bool { items.isEmpty }
    var hasClickThroughPins: Bool { !clickThroughIDs.isEmpty }
    func add(_ item: PinnedItem) { items.append(item); onChange?() }
    func add(_ item: PinnedItem, inPlace: Bool) { add(item); onAdd?(inPlace) }
    func pinColor(_ color: InkColor, at point: CGPoint) { colors.append(color) }
    func pinClipboard(at point: CGPoint) async -> Bool { false }
    func toggleVisibility() { areHidden.toggle(); onChange?() }
    func toggleClickThrough(at point: CGPoint) {
        guard let target = items.last, let idx = items.firstIndex(where: { $0.id == target.id }) else { return }
        if clickThroughIDs.remove(target.id) != nil { items[idx].placement.passesClicksThrough = false }
        else { clickThroughIDs.insert(target.id); items[idx].placement.passesClicksThrough = true }
        onChange?()
    }
    func makeAllClickable() {
        clickThroughIDs.removeAll()
        for idx in items.indices { items[idx].placement.passesClicksThrough = false }
        onChange?()
    }
    func commitEditing() { committedEdits += 1 }
    func refresh() {}
    func closeAll() { items.removeAll(); clickThroughIDs.removeAll(); areHidden = false; onChange?() }
    func preview(_ scene: String) -> NSWindow? { nil }
}

// WHY: The real detector asks other apps through Accessibility. A timing test must not depend on what is open.
private struct SilentDetector: RegionDetecting {
    func regions() async -> RegionIndex { RegionIndex() }
    func elements(at point: CGPoint, in window: DetectedRegion) async -> [DetectedRegion] { [] }
}

// WHY: The services exactly as the app wires them, so an overlay built from them saves styles and makes editors the real way.
@MainActor
private func wiredServices(_ store: SettingsStore, _ board: NSPasteboard) throws -> SnipServices {
    var wired: SnipServices?
    _ = SnipCoordinator(environment: .stubbed(), store: store, workspace: ImageWorkspace(environment: .stubbed(), store: store, pasteboard: board),
                        pasteboard: board, actions: .init(askForScreenRecording: {}, openText: { _, _, _ in }, showFailure: {}, confirm: { _, _, _ in }),
                        overlay: { wired = $0; return LaneOverlaySpy() }, pins: { _ in StatefulPinBoardSpy() })
    var services = try #require(wired)
    services.detector = SilentDetector()
    return services
}

// WHY: Real mouse events on a window that is never shown, so hit testing and layout run as they do for the user.
@MainActor
private final class OverlayDriver {
    let window: NSWindow, view: OverlayView, controller: OverlayController
    var flags: NSEvent.ModifierFlags = []

    init(_ snapshot: ScreenSnapshot, regions: RegionIndex = RegionIndex(), services: SnipServices) throws {
        let frame = try #require(CaptureFrame(displays: [snapshot]))
        controller = OverlayController(session: SnipSession(frame: frame, regions: regions, history: CaptureHistoryRing()), services: services, environment: .headless)
        view = controller.attach(snapshot)
        window = NSWindow(contentRect: snapshot.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
    }

    func send(_ type: NSEvent.EventType, _ point: CGPoint) throws {
        let place = view.convert(CGPoint(x: point.x - view.display.frame.minX, y: point.y - view.display.frame.minY), to: nil)
        let event = try #require(NSEvent.mouseEvent(with: type, location: place, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        switch type {
        case .leftMouseDown: view.mouseDown(with: event)
        case .leftMouseDragged: view.mouseDragged(with: event)
        case .leftMouseUp: view.mouseUp(with: event)
        default: view.mouseMoved(with: event)
        }
    }

    func hold(_ next: NSEvent.ModifierFlags) throws {
        flags = next
        view.flagsChanged(with: try #require(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: next, timestamp: 0, windowNumber: 0,
                                                              context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 0)))
    }

    func drag(_ from: CGPoint, _ to: CGPoint) throws {
        try send(.leftMouseDown, from)
        try send(.leftMouseDragged, to)
        try send(.leftMouseUp, to)
    }
}

@Suite struct SnipIntegrationLaneTests {
    @Test(arguments: [false, true])
    func negativeOriginMixedScaleSeamAndSpace(wideRight: Bool) async throws {
        let rightSpace: CFString = wideRight ? CGColorSpace.displayP3 : CGColorSpace.sRGB
        let left = ScreenSnapshot(displayID: 1, frame: CGRect(x: -120, y: -40, width: 120, height: 80),
                                  image: try encodedDisplayImage(width: 120, height: 80, tag: 40, spaceName: CGColorSpace.sRGB))
        let right = ScreenSnapshot(displayID: 2, frame: CGRect(x: 0, y: 0, width: 100, height: 80),
                                   image: try encodedDisplayImage(width: 200, height: 160, tag: 220, spaceName: rightSpace))
        let frame = try #require(CaptureFrame(displays: [left, right]))
        #expect(frame.desktop == CGRect(x: -120, y: -40, width: 220, height: 120))
        #expect(frame.display(at: CGPoint(x: -1, y: 10))?.displayID == 1 && frame.display(at: CGPoint(x: 0, y: 10))?.displayID == 2)

        let seamRect = CGRect(x: -10, y: 5, width: 20, height: 15)
        let seamCrop = try #require(ScreenCrop(seamRect, on: frame.displays))
        #expect(seamCrop.size == CGSize(width: 40, height: 30) && seamCrop.frame == seamRect && seamCrop.singleScreen == nil)
        let seamImage = try #require(await seamCrop.image())
        #expect(seamImage.width == 40 && seamImage.height == 30 && seamImage.colorSpace?.name == rightSpace)

        // WHY: Seam boundary pixels prove zero off-by-one horizontal drift and upright top-row-first Y orientation.
        let leftTop = try #require(PixelSample(seamImage, x: 19, y: 0)), leftBottom = try #require(PixelSample(seamImage, x: 19, y: 29))
        let rightTop = try #require(PixelSample(seamImage, x: 20, y: 0)), rightBottom = try #require(PixelSample(seamImage, x: 20, y: 29))
        let farLeft = try #require(PixelSample(seamImage, x: 0, y: 0)), farRight = try #require(PixelSample(seamImage, x: 39, y: 29))
        #expect(abs(leftTop.sRGB.bytes.red - 40) <= 3 && abs(leftBottom.sRGB.bytes.red - 40) <= 3)
        #expect(leftTop.sRGB.bytes.green > farLeft.sRGB.bytes.green && leftBottom.sRGB.bytes.blue > leftTop.sRGB.bytes.blue + 25)
        let rTop = wideRight ? rightTop.displayP3.bytes : rightTop.sRGB.bytes
        let rBot = wideRight ? rightBottom.displayP3.bytes : rightBottom.sRGB.bytes
        let rFar = wideRight ? farRight.displayP3.bytes : farRight.sRGB.bytes
        #expect(abs(rTop.red - 220) <= 3 && rTop.green <= 2 && abs(rTop.blue - 30) <= 2 && abs(rBot.blue - 117) <= 3 && rFar.green > rTop.green + 30)

        // WHY: Removing half a point on all four sides must trim exactly one output pixel without stretching the 1x tile.
        let inset = try #require(await ScreenCrop(seamRect.insetBy(dx: 0.5, dy: 0.5), on: frame.displays)?.image())
        try #require(inset.width == 38 && inset.height == 28)
        let reference = try #require(seamImage.dataProvider?.data) as Data, actual = try #require(inset.dataProvider?.data) as Data
        let mismatched = (0..<inset.height).filter { y in
            let source = (y + 1) * seamImage.bytesPerRow + 4, target = y * inset.bytesPerRow, length = inset.width * 4
            return !reference[source..<(source + length)].elementsEqual(actual[target..<(target + length)])
        }
        #expect(mismatched.isEmpty)

        let singleNeg = try #require(ScreenCrop(CGRect(x: -80, y: -30, width: 20, height: 10), on: frame.displays))
        let negImage = try #require(await singleNeg.image())
        #expect(singleNeg.singleScreen?.displayID == 1 && singleNeg.size == CGSize(width: 20, height: 10) && negImage.colorSpace?.name == CGColorSpace.sRGB)
        #expect(try #require(PixelSample(negImage, x: 0, y: 0)).sRGB.bytes == (40, 80, 30))
        #expect(try #require(PixelSample(negImage, x: 19, y: 9)).sRGB.bytes == (40, 118, 57))

        // WHY: Fractional 2x selection rounds outward so crop.frame aligns with exact pixel bounds.
        let fractional = try #require(ScreenCrop(CGRect(x: 10.25, y: 10.25, width: 10, height: 10), on: frame.displays))
        #expect(fractional.size == CGSize(width: 21, height: 21) && fractional.frame == CGRect(x: 10, y: 10, width: 10.5, height: 10.5))
        #expect(try #require(await fractional.image()).colorSpace?.name == rightSpace)

        let sparse = [left, ScreenSnapshot(displayID: 3, frame: CGRect(x: 100_000, y: 0, width: 100, height: 400), image: right.image)]
        #expect(await (try #require(ScreenCrop(CGRect(x: -10, y: 0, width: 100_020, height: 400), on: sparse))).image() == nil)
    }

    @Test func detachedCropDeallocatesParent4KBuffers() async throws {
        var singleBox: BufferReleaseBox?
        let detachedSingle: CGImage = try await {
            let created = try tracked4KImage(width: 3840, height: 2160, fillRect: CGRect(x: 200, y: 200, width: 128, height: 96), fillRGBA: (30, 180, 90, 255))
            singleBox = created.box
            let snap = ScreenSnapshot(displayID: 10, frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080), image: created.image)
            return try #require(await ScreenCrop(CGRect(x: -1820, y: 100, width: 64, height: 48), on: [snap])?.image())
        }()

        // WHY: Dropping the 4K ScreenSnapshot must immediately release its 33 MiB backing buffer while the detached crop stays readable.
        #expect(try #require(singleBox).released.withLock { $0 } && detachedSingle.width == 128 && detachedSingle.height == 96)
        #expect(detachedSingle.colorSpace?.name == CGColorSpace.displayP3)
        let singlePixel = try #require(PixelSample(detachedSingle, x: 10, y: 10))
        #expect(abs(singlePixel.displayP3.bytes.red - 30) <= 1 && abs(singlePixel.displayP3.bytes.green - 180) <= 1)

        var leftBox: BufferReleaseBox?, rightBox: BufferReleaseBox?
        let detachedCross: CGImage = try await {
            let left4K = try tracked4KImage(width: 3840, height: 2160, fillRect: CGRect(x: 3800, y: 0, width: 40, height: 100), fillRGBA: (20, 90, 200, 255))
            let right4K = try tracked4KImage(width: 3840, height: 2160, fillRect: CGRect(x: 0, y: 0, width: 40, height: 100), fillRGBA: (210, 60, 40, 255))
            (leftBox, rightBox) = (left4K.box, right4K.box)
            let snaps = [ScreenSnapshot(displayID: 11, frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080), image: left4K.image),
                         ScreenSnapshot(displayID: 12, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), image: right4K.image)]
            return try #require(await ScreenCrop(CGRect(x: -10, y: 0, width: 20, height: 20), on: snaps)?.image())
        }()
        #expect(try #require(leftBox).released.withLock { $0 } && (try #require(rightBox).released.withLock { $0 }))
        #expect(detachedCross.width == 40 && detachedCross.height == 40)
        #expect(abs((PixelSample(detachedCross, x: 19, y: 5)?.displayP3.bytes.blue ?? 0) - 200) <= 2)
        #expect(abs((PixelSample(detachedCross, x: 20, y: 5)?.displayP3.bytes.red ?? 0) - 210) <= 2)
    }

    @Test(arguments: [
        P3ColorVector(red: 0.20, green: 0.80, blue: 0.40, alpha: 0.50, expectsGamutShift: true),
        P3ColorVector(red: 0.90, green: 0.20, blue: 0.10, alpha: 0.25, expectsGamutShift: true),
        P3ColorVector(red: 0.15, green: 0.90, blue: 0.25, alpha: 1.00, expectsGamutShift: true),
        P3ColorVector(red: 0.50, green: 0.50, blue: 0.50, alpha: 0.80, expectsGamutShift: false),
        P3ColorVector(red: 0.70, green: 0.30, blue: 0.90, alpha: 0.00, expectsGamutShift: false),
    ])
    private func pixelSampleUnpremultipliesDisplayP3ToSRGBAccurately(vector: P3ColorVector) throws {
        let image = try floatDisplayP3Image(red: Float(vector.red), green: Float(vector.green), blue: Float(vector.blue), alpha: Float(vector.alpha))
        let sample = try #require(PixelSample(image, x: 2, y: 2))
        #expect(PixelSample(image, x: -1, y: 0) == nil && PixelSample(image, x: 4, y: 0) == nil && PixelSample(image, x: 0, y: 4) == nil)
        if vector.alpha == 0 {
            #expect(sample.displayP3 == InkColor(red: 0, green: 0, blue: 0, alpha: 0) && sample.sRGB == InkColor(red: 0, green: 0, blue: 0, alpha: 0))
            return
        }
        #expect(abs(sample.displayP3.red - vector.red) < 0.002 && abs(sample.displayP3.green - vector.green) < 0.002)
        #expect(abs(sample.displayP3.blue - vector.blue) < 0.002 && abs(sample.displayP3.alpha - vector.alpha) < 0.002)

        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3)), sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let ref = try #require(CGColor(colorSpace: p3, components: [vector.red, vector.green, vector.blue, vector.alpha]))
        let c = try #require(ref.converted(to: sRGB, intent: .defaultIntent, options: nil)?.components)
        let expected = (min(max(Double(c[0]), 0), 1), min(max(Double(c[1]), 0), 1), min(max(Double(c[2]), 0), 1))
        #expect(abs(sample.sRGB.red - expected.0) < 0.005 && abs(sample.sRGB.green - expected.1) < 0.005)
        #expect(abs(sample.sRGB.blue - expected.2) < 0.005 && abs(sample.sRGB.alpha - vector.alpha) < 0.002)
        let delta = abs(sample.sRGB.red - sample.displayP3.red) + abs(sample.sRGB.green - sample.displayP3.green) + abs(sample.sRGB.blue - sample.displayP3.blue)
        #expect(vector.expectsGamutShift ? delta > 0.05 : delta < 0.015)
    }

    @Test func redactionFlattenZeroLeakagePreservesColorSpaceAndCoordinateAlignment() async throws {
        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let frame = CGRect(x: -200, y: -100, width: 100, height: 60), secretRect = CGRect(x: -170, y: -80, width: 20, height: 10)
        let context = try #require(CGContext.bitmap(width: 200, height: 120, space: p3))
        context.setFillColor(CGColor(srgbRed: 0, green: 0.2, blue: 0.67, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 120))
        // WHY: CGContext y=0 is bottom-left; secretRect is 20pt from top of frame, so pixel y sits at 120 - 60 = 60.
        // WHY: Mosaic and blur average colours. Only a fine pattern, like real letters, shows whether single pixels survive.
        for x in stride(from: 60, to: 100, by: 2) {
            context.setFillColor(CGColor(srgbRed: 1, green: x % 4 == 0 ? 0 : 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: x, y: 60, width: 2, height: 20))
        }
        let source = try #require(context.makeImage()), style = AnnotationStyle(color: .init(hex: 0x000000), lineWidth: 1)
        let renderer = Canvas.renderer

        for mode in [AnnotationNode.Redaction.solidMask, .mosaic(block: 6), .blur(radius: 8)] {
            var doc = AnnotationDocument(viewport: CGRect(x: -180, y: -90, width: 40, height: 30))
            doc.nodes = [.init(shape: .redact(.rect(secretRect), mode), style: style)]
            let flattened = try #require(await renderer.flatten(doc, over: source, frame: frame))
            #expect(flattened.width == 80 && flattened.height == 60 && flattened.colorSpace?.name == CGColorSpace.displayP3)
            // WHY: Every pixel inside the masked secret region must be overwritten with zero magenta leakage.
            for py in stride(from: 20, to: 40, by: 2) {
                for px in stride(from: 20, to: 60, by: 2) {
                    let s = try #require(PixelSample(flattened, x: px, y: py)).sRGB
                    #expect(!(s.red > 0.85 && s.green < 0.15 && s.blue > 0.85))
                    if mode == .solidMask { #expect(s.hexText == "#000000") }
                }
            }
            for (ox, oy) in [(10, 10), (70, 10), (10, 50), (70, 50)] {
                let bg = try #require(PixelSample(flattened, x: ox, y: oy)).sRGB
                #expect(bg.blue > 0.60 && bg.red < 0.10)
            }
            // WHY: Recropping shifts only viewport; desktop-coordinate redaction must still seal the secret after recrop.
            doc.viewport = CGRect(x: -175, y: -85, width: 30, height: 20)
            let recropped = try #require(await renderer.flatten(doc, over: source, frame: frame))
            let masked = try #require(PixelSample(recropped, x: 30, y: 20)).sRGB, corner = try #require(PixelSample(recropped, x: 4, y: 4)).sRGB
            #expect(recropped.width == 60 && recropped.height == 40 && !(masked.red > 0.85 && masked.green < 0.15 && masked.blue > 0.85))
            #expect(corner.blue > 0.60 && corner.red < 0.10)
        }
    }

    @MainActor
    @Test func coordinatorEndToEndFlowAndZeroNetworkPrivacyGate() async throws {
        let reader = CountedImageReader([RecognizedLine(text: "Hello world.", box: CGRect(x: 4, y: 4, width: 100, height: 16))])
        let p3Snapshot = ScreenSnapshot(displayID: 1, frame: CGRect(x: -100, y: 0, width: 100, height: 80),
                                        image: try solidBitmap(width: 200, height: 160, color: CGColor(srgbRed: 0.1, green: 0.5, blue: 0.8, alpha: 1)))
        let fixture = try SnipCoordinatorTests.Fixture(reader: reader, snapshot: p3Snapshot)
        let board = fixture.board, pins = fixture.pins, workspace = fixture.workspace, world = fixture.world
        let folder = FileManager.default.temporaryDirectory.appending(path: "glossa-w6-e2e-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        fixture.store.settings.capture.saveFolder = folder.path
        var openedDocs: [ImageTranslation] = []
        fixture.onOpen = { crop, purpose, head in
            let doc = workspace.open(crop.image, cover: crop.cover, origin: .capture, purpose: purpose, head: head)
            doc.startIfNeeded()
            openedDocs.append(doc)
        }

        let viewport = CGRect(x: -90, y: 10, width: 40, height: 30)
        try await fixture.finish { _ in .color("#1A2B3C") }
        #expect(board.string(forType: .string) == "#1A2B3C" && workspace.history.entries.isEmpty)

        try await fixture.finish { .image(.copy, .init(frame: $0.frame, document: .init(viewport: viewport))) }
        await waitUntil { board.data(forType: .png) != nil }
        #expect(board.string(forType: .init("org.nspasteboard.source")) == AppIdentity.bundleID)

        try await fixture.finish { .image(.quickSave, .init(frame: $0.frame, document: .init(viewport: viewport))) }
        try await fixture.finish { .image(.quickSave, .init(frame: $0.frame, document: .init(viewport: viewport))) }
        let savedFiles = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        #expect(savedFiles.count == 2 && savedFiles.allSatisfy { $0.pathExtension == "png" })
        for file in savedFiles {
            let img = try #require(CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
            #expect(img.width == 80 && img.height == 60 && img.colorSpace?.name == CGColorSpace.displayP3)
        }

        let redactNode = AnnotationNode(shape: .redact(.rect(CGRect(x: -80, y: 15, width: 10, height: 10)), .solidMask),
                                        style: .init(color: .init(hex: 0x000000), lineWidth: 1))
        try await fixture.finish(.pin, nodes: [redactNode])
        #expect(pins.items.count == 1 && pins.items[0].document.nodes == [redactNode] && pins.items[0].placement.center == CGPoint(x: viewport.midX, y: viewport.midY))
        #expect(fixture.shortcuts.context.contains(.hasPins) && pins.windowIDs == [100])
        #expect(fixture.overlay.dismissals == 1 && fixture.options.allSatisfy { !$0.allowsUnfilteredRect })

        try await fixture.finish { .cancelled(keeping: .init(frame: $0.frame, document: .init(viewport: viewport))) }
        #expect(fixture.options.last?.visibleWindows == [100])

        // WHY: Hidden pins must drop out of SnapshotOptions.visibleWindows; restoring visibility brings them back.
        pins.toggleVisibility()
        #expect(pins.areHidden && pins.windowIDs.isEmpty)
        try await fixture.finish { _ in .cancelled(keeping: nil) }
        #expect(fixture.options.last?.visibleWindows.isEmpty == true)
        pins.toggleVisibility()
        #expect(!pins.areHidden && pins.windowIDs == [100])

        pins.toggleClickThrough(at: CGPoint(x: -70, y: 25))
        #expect(pins.hasClickThroughPins && pins.items[0].placement.passesClicksThrough)
        pins.makeAllClickable()
        #expect(!pins.hasClickThroughPins && !pins.items[0].placement.passesClicksThrough)

        await fixture.snip.pinClipboard(at: .zero).value
        #expect(fixture.messages.last?.2 == false)

        try await fixture.finish { .image(.text(.selectText), .init(frame: $0.frame, document: .init(viewport: viewport))) }
        let selectDoc = try #require(openedDocs.last)
        await waitUntil { selectDoc.phase == .selectable }
        #expect(selectDoc.phase == .selectable && reader.reads.withLock { $0 } == 1)
        // WHY: Every non-translate path (color, copy, quickSave, pin, togglePins, clickThrough, selectText) must make zero engine calls.
        #expect(world.requests.withLock { $0.isEmpty } && fixture.failures == 0 && pins.committedEdits > 0)

        // WHY: Positive control proves the spy engine is wired and fires only on explicit .translate.
        try await fixture.finish { .image(.text(.translate), .init(frame: $0.frame, document: .init(viewport: viewport))) }
        let translateDoc = try #require(openedDocs.last)
        await waitUntil { translateDoc.phase == .done }
        #expect(translateDoc.phase == .done && world.requests.withLock { $0.count } == 1)
    }

    @MainActor
    @Test func imageClipboardChangeCountSafetyAndSupersession() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let img1 = try solidBitmap(width: 12, height: 12, color: CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        let img2 = try solidBitmap(width: 24, height: 18, color: CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))

        let gate = Mutex<CheckedContinuation<Void, Never>?>(nil), started = Mutex(false)
        let slowClipboard = ImageClipboard(board) { image in
            await withCheckedContinuation { c in gate.withLock { $0 = c }; started.withLock { $0 = true } }
            return try await ImageClipboard.png(image, forClipboard: true)
        }
        var externalResult: ImageClipboard.Result?
        let externalTask = slowClipboard.copy(img1) { externalResult = $0 }
        await waitUntil { started.withLock { $0 } }
        board.clearContents()
        board.setString("user-text", forType: .string)
        gate.withLock { $0.take() }?.resume()
        await externalTask.value
        #expect(externalResult == .superseded && board.string(forType: .string) == "user-text" && board.data(forType: .png) == nil)

        let callCount = Mutex(0), secondGate = Mutex<CheckedContinuation<Void, Never>?>(nil), firstEntered = Mutex(false)
        let raceClipboard = ImageClipboard(board) { image in
            if callCount.withLock({ $0 += 1; return $0 }) == 1 {
                await withCheckedContinuation { c in secondGate.withLock { $0 = c }; firstEntered.withLock { $0 = true } }
            }
            return try await ImageClipboard.png(image, forClipboard: true)
        }
        var results: [ImageClipboard.Result] = []
        let firstTask = raceClipboard.copy(img1) { results.append($0) }
        await waitUntil { firstEntered.withLock { $0 } }
        let secondTask = raceClipboard.copy(img2) { results.append($0) }
        secondGate.withLock { $0.take() }?.resume()
        await firstTask.value; await secondTask.value
        #expect(results.contains(.superseded) && results.contains(.copied))
        let pngData = try #require(board.data(forType: .png))
        let decoded = try #require(CGImageSourceCreateWithData(pngData as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        #expect(decoded.width == 24 && decoded.height == 18 && board.string(forType: .init("org.nspasteboard.source")) == AppIdentity.bundleID)

        var failResult: ImageClipboard.Result?
        await ImageClipboard(board) { _ in Data() }.copy(img1) { failResult = $0 }.value
        #expect(failResult == .failed && board.data(forType: .png) == pngData)
    }

    @MainActor
    @Test func historyRingEvictionZeroDiskWritesAndEditHistoryBranching() throws {
        let tile = try solidBitmap(width: 1024, height: 1024, color: CGColor(srgbRed: 0.3, green: 0.4, blue: 0.5, alpha: 1))
        #expect(tile.bytesPerRow * tile.height == 4 * 1024 * 1024)
        func makeEntry(tiles: Int) throws -> CaptureHistoryRing.Entry {
            let displays = (0..<tiles).map { ScreenSnapshot(displayID: CGDirectDisplayID($0 + 1), frame: CGRect(x: CGFloat($0) * 10, y: 0, width: 10, height: 10), image: tile) }
            return .init(frame: try #require(CaptureFrame(displays: displays)), document: .init(viewport: CGRect(x: 0, y: 0, width: 10, height: 10)))
        }

        var countRing = CaptureHistoryRing()
        #expect(countRing.maxEntries == 10 && countRing.maxBytes == 512 * 1024 * 1024)
        let fifteen = try (0..<15).map { _ in try makeEntry(tiles: 1) }
        for entry in fifteen { countRing.record(entry) }
        #expect(countRing.entries.map(\.id) == fifteen.suffix(10).map(\.id))

        var cursor: UUID? = nil, walked: [UUID] = []
        while let older = countRing.entry(.older, from: cursor) { walked.append(older.id); cursor = older.id }
        #expect(walked == fifteen.suffix(10).reversed().map(\.id) && countRing.entry(.newer, from: walked.first) == nil)
        #expect(countRing.entry(.newer, from: walked.last)?.id == walked[walked.count - 2])
        countRing.record(fifteen[5])
        #expect(countRing.entries.count == 10 && countRing.entries.last?.id == fifteen[5].id)

        // WHY: 64 shared refs to one 4 MiB tile simulate exact 256 MiB frames without allocating 512+ MiB of physical RAM.
        var byteRing = CaptureHistoryRing()
        let first256 = try makeEntry(tiles: 64), second256 = try makeEntry(tiles: 64), third256 = try makeEntry(tiles: 64)
        byteRing.record(first256); byteRing.record(second256)
        #expect(byteRing.entries.count == 2 && byteRing.byteCount == 512 * 1024 * 1024)
        byteRing.record(third256)
        #expect(byteRing.entries.map(\.id) == [second256.id, third256.id] && byteRing.byteCount == 512 * 1024 * 1024)
        let oversized520 = try makeEntry(tiles: 130)
        byteRing.record(oversized520)
        #expect(byteRing.entries.map(\.id) == [oversized520.id])
        byteRing.limit(to: 0); byteRing.record(first256)
        #expect(byteRing.entries.isEmpty)

        // WHY: AGENTS.md forbids screenshot history on disk; verify zero disk writes across recording, retention changes, and Settings encoding.
        let (store, _, cleanUp) = try temporaryStore(.apple), board = NSPasteboard.withUniqueName()
        let folder = FileManager.default.temporaryDirectory.appending(path: "glossa-w6-nodisk-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { board.releaseGlobally(); cleanUp(); try? FileManager.default.removeItem(at: folder) }
        store.settings.capture.saveFolder = folder.path
        let workspace = ImageWorkspace(environment: .stubbed(), store: store, pasteboard: board)
        for entry in fifteen { workspace.remember(entry) }
        #expect(workspace.history.entries.count == 10)
        store.recentCaptures = .last; #expect(workspace.history.entries.count == 1)
        store.recentCaptures = .off; #expect(!workspace.hasCaptures)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty && (try JSONEncoder().encode(store.settings)).count < 8192)

        let style = AnnotationStyle(color: .init(hex: 0xE53935), lineWidth: 2)
        var doc = AnnotationDocument(viewport: CGRect(x: 10, y: 10, width: 200, height: 150))
        var history = EditHistory(doc, limit: 6)
        #expect(history.current.nextCounter == 1)
        for i in 1...3 {
            doc.nodes.append(.init(shape: .counter(doc.nextCounter, center: CGPoint(x: CGFloat(i * 20), y: 40)), style: style))
            history.commit(doc)
        }
        #expect(history.current.nextCounter == 4)
        history.undo(); history.undo(); #expect(history.current.nextCounter == 2 && history.canRedo)
        history.redo(); #expect(history.current.nextCounter == 3)
        history.undo(); #expect(history.current.nextCounter == 2)

        // WHY: Committing on an undone branch must discard redo history and resume counter numbering cleanly without gaps or duplicates.
        var branched = history.current
        branched.nodes.append(.init(shape: .counter(branched.nextCounter, center: CGPoint(x: 90, y: 90)), style: style))
        history.commit(branched)
        #expect(!history.canRedo && history.current.nextCounter == 3)
        #expect(history.current.nodes.compactMap { if case .counter(let n, _) = $0.shape { n } else { nil } } == [1, 2])

        var mixed = history.current
        mixed.nodes.append(.init(shape: .rectangle(CGRect(x: 20, y: 20, width: 50, height: 30), cornerRadius: 4), style: style))
        mixed.viewport = CGRect(x: 15, y: 15, width: 180, height: 130)
        history.commit(mixed)
        #expect(history.current.nextCounter == 3 && history.current.nodes.first == branched.nodes.first)

        // WHY: Deleting a middle counter must yield 1 + max(remaining), never colliding with an existing counter number.
        var gapped = history.current
        gapped.nodes.append(.init(shape: .counter(gapped.nextCounter, center: CGPoint(x: 110, y: 90)), style: style))
        gapped.nodes.removeAll { if case .counter(2, _) = $0.shape { true } else { false } }
        history.commit(gapped)
        #expect(history.current.nextCounter == 4)

        history.undo(); history.commit(history.current); #expect(history.canRedo)
        for step in 0..<10 { var next = history.current; next.viewport = CGRect(x: CGFloat(step), y: 0, width: 100, height: 100); history.commit(next) }
        var undoSteps = 0
        while history.canUndo { history.undo(); undoSteps += 1 }
        #expect(undoSteps == 6)
    }

    @MainActor
    @Test func hotkeyContextGatingBusyForwardingAndUXInvariants() async throws {
        var map = HotkeyMap()
        let optF3 = KeyChord(keyCode: KeyChord.f3.keyCode, modifiers: .option)
        #expect(map[.clickThrough] == nil && map[.snip] == .f1 && map[.pin] == .f3 && map[.togglePins] == .shiftF3)
        map[.clickThrough] = optF3

        let gatedCases: [(KeyChord, HotkeyContext, TriggerDecision)] = [
            (.shiftF3, [], .pass), (.shiftF3, .hasPins, .fire(.togglePins)),
            (optF3, [], .pass), (optF3, .hasPins, .fire(.clickThrough)),
            (.f7, [], .pass), (.f7, .canReopen, .fire(.reopen)),
            (.f1, [], .fire(.snip)), (.f3, [], .fire(.pin)),
        ]
        for (chord, context, expected) in gatedCases {
            #expect(TriggerDecision.decide(keyCode: chord.keyCode, flags: chord.modifiers.rawValue, isAutorepeat: false,
                                           repeatOfSwallowed: false, keys: map, context: context, isEditable: { false }) == expected)
        }

        let upgradeJSON = #"{"primary":{"keyCode":96,"modifiers":0},"image":{"keyCode":97,"modifiers":0},"snip":null,"pin":{"keyCode":99,"modifiers":0}}"#
        let upgraded = try JSONDecoder().decode(HotkeyMap.self, from: Data(upgradeJSON.utf8))
        #expect(upgraded[.snip] == nil && upgraded[.pin] == .f3 && upgraded[.togglePins] == .shiftF3 && upgraded[.clickThrough] == nil)

        var regionIndex = RegionIndex(
            windows: [.init(kind: .window, frame: CGRect(x: -500, y: -200, width: 400, height: 300), windowID: 21),
                      .init(kind: .window, frame: CGRect(x: -600, y: -300, width: 700, height: 500), windowID: 22)],
            displays: [.init(kind: .display, frame: CGRect(x: -1000, y: -500, width: 1000, height: 800))]
        )
        let smallBtn = DetectedRegion(kind: .element, frame: CGRect(x: -300, y: -100, width: 40, height: 24))
        let panel = DetectedRegion(kind: .element, frame: CGRect(x: -320, y: -120, width: 180, height: 120))
        regionIndex.add([panel, smallBtn], in: 21)
        regionIndex.add([smallBtn], in: 21)
        let hits = regionIndex.candidates(at: CGPoint(x: -290, y: -90))
        #expect(hits.map(\.kind) == [.element, .element, .window, .display] && hits[0] == smallBtn && hits[1] == panel && hits[2].windowID == 21)

        let anchor = CGPoint(x: -120, y: 40)
        var placement = PinnedItem.Placement(center: CGPoint(x: -100, y: 80))
        placement.zoom(by: 3, around: anchor)
        #expect(placement.center == CGPoint(x: -60, y: 160) && placement.zoom == 3)
        placement.zoom(by: 1 / 3, around: anchor)
        #expect(abs(placement.center.x + 100) < 0.001 && abs(placement.center.y - 80) < 0.001)
        placement.zoom(by: 0.001, around: anchor); #expect(placement.zoom == PinnedItem.Placement.zoomRange.lowerBound)
        placement.zoom(by: 1000, around: anchor); #expect(placement.zoom == PinnedItem.Placement.zoomRange.upperBound)

        let fixture = try SnipCoordinatorTests.Fixture()
        let coordinator = try #require(fixture.snip), overlay = fixture.overlay, shortcuts = fixture.shortcuts
        let task = try #require(coordinator.start())
        await waitUntil { overlay.finish != nil }
        let tap = TapContext(keys: map, isEditable: { false }, handler: { _ in }, capture: shortcuts)
        let esc = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true))
        esc.flags = []
        overlay.tookKeyboard?()
        #expect(!tap.handle(esc) && !task.isCancelled)
        for action in [HotkeyAction.snip, .pin, .image, .selectText, .togglePins, .clickThrough, .primary, .reopen] { coordinator.receive(action) }
        #expect(overlay.received == [.snip, .pin, .image, .selectText] && coordinator.isBusy)
        overlay.resume(.cancelled(keeping: nil))
        await task.value
        #expect(!coordinator.isBusy)
    }

    @MainActor
    @Test func pickedColorsClampToTheLastPixelCycleAndParseBackByteForByte() throws {
        let levels: [UInt32] = [0, 1, 72, 127, 198, 234, 255]
        var colors = levels.flatMap { red in levels.flatMap { green in levels.map { red << 16 | green << 8 | $0 } } }
        colors.append(0xEAC648)
        let image = try pixelRow(colors), last = colors.count - 1
        var drifted: [ColorFormat: [String]] = [:]
        for (x, hex) in colors.enumerated() {
            let sample = try #require(PixelSample(image, x: x, y: 0)), want = InkColor(hex: hex).bytes
            #expect(sample.sRGB.bytes == want)
            for format in ColorFormat.allCases {
                let copied = format.text(sample)
                let back = try #require(ColorText.parse(copied), "\(copied)").bytes
                guard back != want else { continue }
                drifted[format, default: []].append("\(sample.sRGB.hexText) \(copied)")
            }
        }
        #expect(drifted.isEmpty, "\(drifted.mapValues { $0.prefix(5) })")

        // WHY: The last pixel differs from its neighbour, so stopping one short reads another colour.
        let display = ScreenSnapshot(displayID: 1, frame: CGRect(x: -172, y: -1, width: 172, height: 0.5), image: image)
        let edge = display.pixel(at: CGPoint(x: display.frame.maxX, y: display.frame.maxY)), corner = try #require(PixelSample(image, x: last, y: 0))
        #expect(edge == (last, 0) && PixelSample.nearest(in: image, x: image.width, y: image.height) == corner)
        #expect(PixelSample.nearest(in: image, x: -9, y: -9)?.sRGB.hexText == "#000000" && PixelSample(image, x: image.width, y: 0) == nil)

        let loupe = SharedLoupeView()
        func shown(_ format: ColorFormat) -> String? { loupe.show(.init(image: image, x: edge.x, y: edge.y, format: format)); return loupe.colorText }
        for offersDisplayP3 in [CapturePreferences().offersDisplayP3, true] {
            var format = ColorFormat.rgb, seen: [String] = []
            repeat { seen.append(try #require(shown(format))); format = format.next(displayP3: offersDisplayP3) } while format != .rgb && seen.count < 9
            #expect(seen.prefix(2) == ["234, 198, 72", "#EAC648"] && seen.count == (offersDisplayP3 ? 3 : 2))
            #expect(seen.dropFirst(2).allSatisfy { $0.hasPrefix("color(display-p3 ") })
        }
    }

    @MainActor
    @Test func snipRoutesKeepColorsImagesAndWordsApartWithoutAnyRequest() async throws {
        let snapshot = ScreenSnapshot(displayID: 1, frame: CGRect(x: -100, y: 0, width: 100, height: 80),
                                      image: try solidBitmap(width: 200, height: 160, color: CGColor(srgbRed: 234 / 255, green: 198 / 255, blue: 72 / 255, alpha: 1), spaceName: CGColorSpace.sRGB))
        let fixture = try SnipCoordinatorTests.Fixture(snapshot: snapshot) { _ in
            ScreenText(lines: [visionLine([("公", 30...40), ("开", 40...50), (" ", nil), ("SECRET", 60...90)], y: 30, height: 10)])
        }
        let board = fixture.board, pins = fixture.pins, workspace = fixture.workspace
        let viewport = CGRect(x: -90, y: 10, width: 40, height: 30), sample = try #require(PixelSample(snapshot.image, x: 199, y: 159))

        // WHY: F1 then F3 pins the picture. A colour card here was the reported bug.
        let mask = AnnotationNode(shape: .redact(.rect(CGRect(x: -70, y: 15, width: 15, height: 5)), .solidMask), style: .init(color: .init(hex: 0), lineWidth: 1))
        try await fixture.finish { session in
            let live = try #require(session.liveText)
            session.text?.startIfNeeded()
            await waitUntil { live.ready(in: viewport, of: session.frame) != nil }
            var document = AnnotationDocument(viewport: viewport)
            document.nodes = [mask]
            return .image(.pin, .init(frame: session.frame, document: document))
        }
        var pin = try #require(pins.items.first)
        guard case .image(let picture) = pin.content else { Issue.record("F3 must pin a picture"); return }
        #expect(picture.width == 80 && picture.height == 60 && pins.items.count == 1 && pins.colors.isEmpty && board.string(forType: .string) == nil)
        func words(_ map: TextSelectionMap?) -> String? { map.flatMap { map in map.all.map { map.text(of: $0) } } }
        #expect(words(pin.selectableText) == "公开")
        pin.document.nodes = []
        #expect(words(pin.selectableText) == "公开 SECRET")

        let entries = workspace.history.entries.count
        for (format, text) in [(ColorFormat.rgb, "234, 198, 72"), (.hex, "#EAC648")] {
            try await fixture.finish { _ in .color(format.text(sample)) }
            let copied = try #require(board.string(forType: .string)), color = try #require(ColorText.parse(copied))
            #expect(copied == text && color.bytes == (234, 198, 72))
        }
        #expect(pins.items.count == 1 && pins.colors.isEmpty && workspace.history.entries.count == entries)

        try await fixture.finish { _ in .pinColor(sample, at: .zero) }
        #expect(pins.colors == [sample.sRGB] && pins.items.count == 1 && board.string(forType: .string) == "#EAC648")

        try await fixture.finish { _ in .copyText("截图 Glossa\n复制", keeping: nil) }
        #expect(board.string(forType: .string) == "截图 Glossa\n复制" && fixture.translated.isEmpty)
        try await fixture.finish { _ in .translateText("Glossa", at: .zero, keeping: nil) }
        #expect(fixture.translated == ["Glossa"] && board.string(forType: .string) == "截图 Glossa\n复制")
        #expect(fixture.world.requests.withLock { $0.isEmpty } && fixture.opened.isEmpty && fixture.failures == 0)
    }

    @Test func emptySpaceBoxesNeverStretchTextAndADragCrossesScriptsAndLines() throws {
        let map = liveTextMap()
        func rects(_ line: Int, _ range: Range<Int>) -> [CGRect] {
            map.rects(of: .init(anchor: .init(line: line, offset: range.lowerBound), head: .init(line: line, offset: range.upperBound)))
        }
        // WHY: The copied words stay right even when a line reaches the corner. Only the rectangles show the stretch.
        #expect(rects(0, 0..<12) == [CGRect(x: 100, y: 40, width: 160, height: 20)] && rects(0, 1..<2) == [CGRect(x: 120, y: 40, width: 20, height: 20)])
        #expect(rects(0, 3..<9) == [CGRect(x: 150, y: 40, width: 60, height: 20)] && rects(1, 3..<5) == [CGRect(x: 150, y: 80, width: 20, height: 20)])
        #expect(rects(2, 0..<3) == [CGRect(x: 100, y: 120, width: 40, height: 20)] && rects(2, 0..<1) == [CGRect(x: 100, y: 120, width: 20, height: 20)])
        for point in [CGPoint.zero, CGPoint(x: 50, y: 50), CGPoint(x: 90, y: 90), CGPoint(x: 50, y: 130)] { #expect(map.character(at: point) == nil, "\(point)") }

        let start = CGPoint(x: 121, y: 50), end = CGPoint(x: 171, y: 90)
        for drag in [map.selection(from: start, to: end), map.selection(from: end, to: start)] {
            let selection = try #require(drag)
            #expect(map.text(of: selection) == "图 Glossa 预览\n复制 Te")
            #expect(map.rects(of: selection) == [CGRect(x: 120, y: 40, width: 140, height: 20), CGRect(x: 100, y: 80, width: 70, height: 20)])
        }
        #expect(map.text(of: try #require(map.word(at: CGPoint(x: 180, y: 50)))) == "Glossa")
    }

    // WHY: Placed by hand from the 400 by 200 picture. A round trip alone would also pass with every turn reversed.
    @Test func turnedAndMirroredPinsSelectWhatTheUserSees() throws {
        typealias Case = (turns: Int, across: Bool, down: Bool, word: CGRect, start: CGPoint, end: CGPoint)
        let cases: [Case] = [
            (1, false, false, CGRect(x: 140, y: 150, width: 20, height: 60), CGPoint(x: 150, y: 121), CGPoint(x: 110, y: 171)),
            (-1, false, false, CGRect(x: 40, y: 190, width: 20, height: 60), CGPoint(x: 50, y: 279), CGPoint(x: 90, y: 229)),
            (2, false, false, CGRect(x: 190, y: 140, width: 60, height: 20), CGPoint(x: 279, y: 150), CGPoint(x: 229, y: 110)),
            (0, true, false, CGRect(x: 190, y: 40, width: 60, height: 20), CGPoint(x: 279, y: 50), CGPoint(x: 229, y: 90)),
            (0, false, true, CGRect(x: 150, y: 140, width: 60, height: 20), CGPoint(x: 121, y: 150), CGPoint(x: 171, y: 110)),
            (1, true, false, CGRect(x: 140, y: 190, width: 20, height: 60), CGPoint(x: 150, y: 279), CGPoint(x: 110, y: 229)),
            (1, false, true, CGRect(x: 40, y: 150, width: 20, height: 60), CGPoint(x: 50, y: 121), CGPoint(x: 90, y: 171)),
        ]
        let raw = liveTextMap(), viewport = CGRect(x: -180, y: -90, width: 200, height: 100), image = try pixelRow([0])
        var mask = AnnotationDocument(viewport: viewport)
        mask.nodes = [.init(shape: .redact(.rect(CGRect(x: -104, y: -69, width: 28, height: 8)), .solidMask), style: .init(color: .init(hex: 0), lineWidth: 1))]
        for item in cases {
            var pin = PinnedItem(content: .image(image), document: .init(viewport: viewport), placement: .init(center: .zero), ambientText: raw)
            (pin.placement.quarterTurns, pin.placement.flippedHorizontally, pin.placement.flippedVertically) = (item.turns, item.across, item.down)
            let shown = try #require(pin.selectableText), center = CGPoint(x: item.word.midX, y: item.word.midY)
            #expect(shown == raw.oriented(.init(quarterTurns: item.turns, flippedHorizontally: item.across, flippedVertically: item.down)))
            #expect(shown.shownSize == (item.turns % 2 == 0 ? CGSize(width: 400, height: 200) : CGSize(width: 200, height: 400)))
            let word = try #require(shown.word(at: center)), drag = try #require(shown.selection(from: item.start, to: item.end))
            #expect(shown.text(of: word) == "Glossa" && shown.rects(of: word) == [item.word], "\(item)")
            #expect(shown.text(of: drag) == "图 Glossa 预览\n复制 Te", "\(item)")
            pin.document = mask
            let sealed = try #require(pin.selectableText), rest = sealed.rects(of: try #require(sealed.all))
            #expect(sealed.character(at: center) == nil && !rest.isEmpty && rest.allSatisfy { !$0.intersects(item.word) }, "\(item)")
        }
    }

    @Test func aCoveredWordOnAPinIsSealedUntilTheCoverIsUndone() throws {
        let raw = liveTextMap(), viewport = CGRect(x: -180, y: -90, width: 200, height: 100)
        let whole = CGRect(x: -104, y: -69, width: 28, height: 8), sliver = CGRect(x: -91, y: -66, width: 2, height: 2), secret = CGRect(x: 150, y: 40, width: 60, height: 20)
        var pin = PinnedItem(content: .image(try pixelRow([0])), document: .init(viewport: viewport), placement: .init(center: .zero), ambientText: raw)
        func node(_ shape: AnnotationNode.Shape, filled: Bool = false) -> AnnotationNode {
            var style = AnnotationStyle(color: .init(hex: 0), lineWidth: 1)
            style.filled = filled
            return .init(shape: shape, style: style)
        }
        let everything = try #require(raw.all), word = try #require(raw.word(at: CGPoint(x: 180, y: 50)))
        let covers = [node(.redact(.rect(whole), .solidMask)), node(.redact(.rect(whole), .mosaic(block: 6))), node(.redact(.rect(whole), .blur(radius: 8))),
                      node(.rectangle(whole, cornerRadius: 0), filled: true), node(.ellipse(whole), filled: true), node(.redact(.rect(sliver), .solidMask))]
        for cover in covers {
            var history = EditHistory(pin.document), document = history.current
            document.nodes = [cover]
            history.commit(document)
            pin.document = history.current
            let shown = try #require(pin.selectableText), all = try #require(shown.all)
            #expect(shown.text(of: all) == "截图 预览\n复制 Text\n末尾 ", "\(cover.shape)")
            #expect(shown.rects(of: all).allSatisfy { !$0.intersects(secret) }, "\(cover.shape)")
            for x in stride(from: secret.minX + 1, to: secret.maxX, by: 4) { #expect(shown.character(at: CGPoint(x: x, y: 50)) == nil, "\(cover.shape) \(x)") }
            let drag = try #require(shown.selection(from: CGPoint(x: 101, y: 50), to: CGPoint(x: 259, y: 50)))
            #expect(shown.text(of: drag) == "截图 预览", "\(cover.shape)")
            // WHY: A selection made before the cover was drawn must not reach the words under it.
            for stale in [everything, word] { #expect(!shown.text(of: stale).contains("Glossa"), "\(cover.shape)") }
            history.undo()
            pin.document = history.current
            #expect(pin.selectableText == raw && pin.ambientText == raw, "\(cover.shape)")
        }
        pin.document.nodes = [node(.rectangle(whole, cornerRadius: 0)), node(.ellipse(whole))]
        #expect(pin.selectableText == raw, "An outline covers nothing")
        pin.document.nodes = [node(.redact(.rect(viewport), .solidMask))]
        #expect(pin.selectableText?.isEmpty == true)
    }

    // WHY: One frame at 120 Hz lasts 8.3 ms. A hidden window never draws its loupe, so each sample draws it by hand.
    // WHY: The event is timed by the clock, which also counts blocking. The drawing is counted in CPU time, so other builds on the machine cannot fail it.
    @MainActor
    @Test func everyPointerFrameOnA5KDisplayFitsThe120HzBudget() async throws {
        let (store, _, cleanUp) = try temporaryStore(.apple), board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); cleanUp() }
        let area = CGRect(x: -2560, y: 0, width: 2560, height: 1440)
        let snapshot = ScreenSnapshot(displayID: 5, frame: area, image: try solidBitmap(width: 5120, height: 2880, color: CGColor(srgbRed: 0.9, green: 0.9, blue: 0.95, alpha: 1)))
        let windows = (0..<40).map { DetectedRegion(kind: .window, frame: CGRect(x: -2550 + CGFloat($0) * 30, y: 10 + CGFloat($0) * 15, width: 900, height: 600), windowID: CGWindowID($0 + 1)) }
        let driver = try OverlayDriver(snapshot, regions: RegionIndex(windows: windows, displays: [.init(kind: .display, frame: area)]), services: try wiredServices(store, board))
        let view = driver.view, controller = driver.controller
        let canvas = try #require(view.loupe.bitmapImageRepForCachingDisplay(in: view.loupe.bounds))
        #expect(snapshot.scale == 2)

        // WHY: Unoptimized debug loupe rasterization and shared CI runners carry scheduling headroom while still catching 5K full-image redraws.
        let budget = Duration.milliseconds(ProcessInfo.processInfo.environment["CI"] == nil ? 16 : 40)

        func measure(_ name: String, _ type: NSEvent.EventType, from start: CGPoint, by step: CGVector) throws {
            var waits: [Duration] = [], times: [Duration] = []
            for index in 1...60 {
                let point = CGPoint(x: start.x + step.dx * CGFloat(index), y: start.y + step.dy * CGFloat(index))
                let began = ContinuousClock.now, worked = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                try driver.send(type, point)
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
                CATransaction.flush()
                waits.append(ContinuousClock.now - began)
                if !view.loupe.isHidden { view.loupe.cacheDisplay(in: view.loupe.bounds, to: canvas) }
                times.append(.nanoseconds(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - worked))
            }
            func median(_ part: ArraySlice<Duration>) -> Duration { part.sorted()[part.count / 2] }
            let wait = median(waits[...]), all = median(times[...]), early = median(times[..<20]), late = median(times[40...])
            print("5K frame budget, \(name): event and layout \(wait), with the loupe drawn \(all) of CPU, first 20 \(early), last 20 \(late)")
            #expect(wait < budget && all < budget, "\(name)")
            #expect(late < early * 3 + .milliseconds(2), "\(name) must not slow down as frames add up")
        }

        try measure("hover", .mouseMoved, from: CGPoint(x: -1900, y: 300), by: CGVector(dx: 7, dy: 5))
        #expect(!view.loupe.isHidden && view.loupe.redraws >= 60 && view.updates.picture == 1)

        let start = CGPoint(x: -1500, y: 600), step = CGVector(dx: 9, dy: 5)
        for (name, flags) in [("Shift drag", NSEvent.ModifierFlags.shift), ("Option drag", .option), ("Shift and Option drag", [.shift, .option])] {
            await Task.yield()
            // WHY: The last area has a handle where this drag starts. Leaving it first makes the press start a new area.
            if controller.state.phase == .ready { controller.rightClick() }
            let before = view.updates, redraws = view.loupe.redraws
            try driver.send(.leftMouseDown, start)
            try driver.hold(flags)
            try measure(name, .leftMouseDragged, from: start, by: step)
            let marquee = try #require(controller.state.marquee)
            #expect((marquee.width == marquee.height) == flags.contains(.shift), "\(name)")
            #expect((marquee.midX == start.x && marquee.midY == start.y) == flags.contains(.option), "\(name)")
            #expect(view.loupe.redraws - redraws >= 60 && view.updates.picture == 1 && view.updates.frame - before.frame <= 63, "\(name)")
            try driver.hold([])
            try driver.send(.leftMouseUp, CGPoint(x: start.x + step.dx * 60, y: start.y + step.dy * 60))
        }

        await Task.yield()
        let editor = try #require(controller.editor), selection = controller.state.selection, style = AnnotationStyle(color: Theme.Ink.standard, lineWidth: 4)
        var document = editor.history.current
        document.nodes = (0..<24).map { .init(shape: .rectangle(CGRect(x: selection.minX + CGFloat($0) * 8, y: selection.minY + 20, width: 60, height: 40), cornerRadius: 4), style: style) }
        editor.apply(document)
        let corner = CGPoint(x: selection.maxX, y: selection.maxY)
        try driver.send(.leftMouseDown, corner)
        try driver.hold([.shift, .option])
        try measure("resize over ink", .leftMouseDragged, from: corner, by: CGVector(dx: 5, dy: 3))
        #expect(controller.isAdjusting && controller.state.selection.width > selection.width && view.updates.picture == 1)
        try driver.hold([])
        controller.send(.lostFocus)
    }

    // WHY: The secret lies inside the light, where nothing else dims it, and is as large as its covers. A cover that loses one edge shows it.
    @MainActor
    @Test func aBusyCanvasLeaksNoSecretThroughCopySaveOrPin() async throws {
        let display = CGRect(x: -320, y: 0, width: 320, height: 200), viewport = CGRect(x: -300, y: 20, width: 240, height: 150)
        let boxed = CGRect(x: -280, y: 40, width: 50, height: 16), brushed = CGRect(x: -180, y: 87, width: 50, height: 16), visible = CGRect(x: -280, y: 66, width: 50, height: 12)
        func snapshot(secret: Bool) throws -> ScreenSnapshot {
            let context = try #require(CGContext.bitmap(width: 640, height: 400, space: CGColorSpace(name: CGColorSpace.displayP3)))
            context.setFillColor(CGColor(srgbRed: 0.8, green: 0.85, blue: 0.9, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 640, height: 400))
            context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 1, alpha: 1))
            for word in secret ? [boxed, brushed] : [] {
                for x in stride(from: word.minX, to: word.maxX, by: 2) { context.fill(CGRect(x: (x + 320) * 2, y: 400 - word.maxY * 2, width: 2, height: word.height * 2)) }
            }
            return ScreenSnapshot(displayID: 1, frame: display, image: try #require(context.makeImage()))
        }
        func bytes(_ image: CGImage?) throws -> Data { try #require(image?.dataProvider?.data) as Data }
        func decoded(_ data: Data) throws -> CGImage { try #require(CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }) }
        func lines(from origin: CGPoint) -> [RecognizedLine] {
            [("BOXSECRET", boxed), ("BRUSHSECRET", brushed), ("VISIBLE", visible)].map { text, box in
                visionLine([(text, (box.minX - origin.x) * 2 ... (box.maxX - origin.x) * 2)], y: (box.minY - origin.y) * 2, height: box.height * 2)
            }
        }

        let ink = AnnotationStyle(color: Theme.Ink.standard, lineWidth: 4), from = CGPoint(x: -280, y: 135), to = CGPoint(x: -160, y: 145), peak = CGPoint(x: -220, y: 122)
        let control = CGPoint(x: 2 * peak.x - (from.x + to.x) / 2, y: 2 * peak.y - (from.y + to.y) / 2)
        func ruler(_ scale: CGFloat) -> AnnotationNode { .init(shape: .dimension(from: CGPoint(x: -286, y: 96), to: CGPoint(x: -222, y: 96), pixelScale: scale), style: ink) }
        let covers = [AnnotationNode(shape: .redact(.rect(boxed), .smartFill), style: ink),
                      AnnotationNode(shape: .redact(.brush(points: [CGPoint(x: -180, y: 95), CGPoint(x: -130, y: 95)], width: 16), .smartFill), style: ink)]
        var document = AnnotationDocument(viewport: viewport)
        document.nodes = [.init(shape: .spotlight(.rectangle(CGRect(x: -290, y: 30, width: 120, height: 80), cornerRadius: 0), dimAlpha: 0.52), style: ink),
                          .init(shape: .spotlight(.ellipse(CGRect(x: -210, y: 55, width: 110, height: 80)), dimAlpha: 0.68), style: ink)]
            + covers + [.init(shape: .curve(from: from, control: control, to: to, heads: .end), style: ink), ruler(2)]

        let hidden = try snapshot(secret: true), plainFrame = try #require(CaptureFrame(displays: [try snapshot(secret: false)]))
        let secretFrame = try #require(CaptureFrame(displays: [hidden]))
        func flat(_ document: AnnotationDocument, _ frame: CaptureFrame) async throws -> CGImage {
            try #require(await Canvas.renderer.flatten(document, over: frame.displays[0].image, frame: display))
        }
        let shown = try await flat(document, secretFrame)
        #expect(try await bytes(flat(document, plainFrame)) == bytes(shown))
        for cover in covers {
            var bare = document
            bare.nodes.removeAll { $0.id == cover.id }
            #expect(try await bytes(flat(bare, plainFrame)) != bytes(flat(bare, secretFrame)), "Without this cover the comparison must see the secret")
        }
        func color(_ x: CGFloat, _ y: CGFloat) throws -> InkColor { try #require(PixelSample(shown, x: Int((x - viewport.minX) * 2), y: Int((y - viewport.minY) * 2))).sRGB }
        // WHY: The two lights overlap at the first point. Drawn one by one, each would darken the other.
        for (x, y) in [(-190.0, 75.0), (-250, 60), (-120, 85)] { #expect(abs(try color(x, y).red - 0.8) < 0.02, "\(x), \(y)") }
        #expect(abs(try color(-70, 30).red - 0.8 * 0.32) < 0.02)
        #expect(try color(peak.x, peak.y).hexText == Theme.Ink.standard.hexText && color((from.x + to.x) / 2, (from.y + to.y) / 2).hexText != Theme.Ink.standard.hexText)
        // WHY: Only the number depends on the scale. The same picture for 128.1 pixels and another for 64 prove that it counts source pixels.
        for (scale, isSame) in [(CGFloat(2.002), true), (1, false)] {
            var other = document
            other.nodes[other.nodes.count - 1] = ruler(scale)
            #expect(try await (bytes(flat(other, secretFrame)) == bytes(shown)) == isSame, "\(scale)")
        }

        let reader = CountedImageReader(lines(from: viewport.origin)), folder = FileManager.default.temporaryDirectory.appending(path: "glossa-v5-\(UUID())")
        let onScreen = lines(from: display.origin), fixture = try SnipCoordinatorTests.Fixture(reader: reader, snapshot: hidden) { _ in ScreenText(lines: onScreen) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        fixture.store.settings.capture.saveFolder = folder.path
        var copied: [CGImage] = [], saved: [CGImage] = []
        for frame in [plainFrame, secretFrame] {
            fixture.board.clearContents()
            try await fixture.finish { _ in .image(.copy, .init(frame: frame, document: document)) }
            await waitUntil { fixture.board.data(forType: .png) != nil }
            copied.append(try decoded(try #require(fixture.board.data(forType: .png))))
            // WHY: `.save` waits for a save panel. Quick save sends the same picture through the same writer.
            try await fixture.finish { _ in .image(.quickSave, .init(frame: frame, document: document)) }
            let file = try #require(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
            saved.append(try decoded(try Data(contentsOf: file)))
            try FileManager.default.removeItem(at: file)
        }
        #expect(try bytes(copied[0]) == bytes(copied[1]) && bytes(saved[0]) == bytes(saved[1]))
        #expect((copied + saved).allSatisfy { $0.width == 480 && $0.height == 300 })

        try await fixture.finish { session in
            let live = try #require(session.liveText)
            session.text?.startIfNeeded()
            await waitUntil { live.ready(in: viewport, of: session.frame) != nil }
            return .image(.pin, .init(frame: session.frame, document: document))
        }
        // WHY: A pin keeps its covers editable, so it holds the bare picture. What it shows and what it lets the user select must both be sealed.
        let pin = try #require(fixture.pins.items.first), words = try #require(pin.selectableText)
        guard case .image(let picture) = pin.content else { Issue.record("F3 must pin a picture"); return }
        let pinned = try #require(await Canvas.renderer.flatten(pin.document, over: picture, frame: viewport))
        #expect(try pin.document.nodes == document.nodes && bytes(pinned) == bytes(shown))
        #expect(words.all.map { words.text(of: $0) } == "VISIBLE" && pin.ambientText?.all.map { pin.ambientText?.text(of: $0) } != "VISIBLE")
        #expect(fixture.world.requests.withLock { $0.isEmpty } && fixture.opened.isEmpty && fixture.translated.isEmpty && reader.reads.withLock { $0 } == 0 && fixture.failures == 0)

        // WHY: Proves that the engine double is connected, and that even an explicit Translate sends only the uncovered word.
        var opened: ImageTranslation?
        fixture.onOpen = { crop, purpose, head in
            opened = fixture.workspace.open(crop.image, cover: crop.cover, origin: .capture, purpose: purpose, head: head)
            opened?.startIfNeeded()
        }
        try await fixture.finish { .image(.text(.translate), .init(frame: $0.frame, document: document)) }
        let translation = try #require(opened)
        await waitUntil { translation.phase == .done }
        #expect(fixture.world.requests.withLock { $0.map(\.text) } == ["VISIBLE"])
    }

    @MainActor
    @Test func presetStylesSurviveARelaunchButASampledColorNeverReachesTheDefaults() throws {
        let (store, defaults, cleanUp) = try temporaryStore(.apple), board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); cleanUp() }
        let preset = Theme.Ink.colors[3], free = InkColor(hex: 0x12AB34), chosen = Theme.Ink.colors[4]
        let context = try #require(CGContext.bitmap(width: 800, height: 600, space: CGColorSpace(name: CGColorSpace.sRGB)))
        for (color, x) in [(preset, 0), (free, 400)] {
            context.setFillColor(CGColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1))
            context.fill(CGRect(x: x, y: 0, width: 400, height: 600))
        }
        let snapshot = ScreenSnapshot(displayID: 1, frame: CGRect(x: 0, y: 0, width: 400, height: 300), image: try #require(context.makeImage()))
        let driver = try OverlayDriver(snapshot, services: try wiredServices(store, board))
        try driver.drag(CGPoint(x: 50, y: 50), CGPoint(x: 350, y: 250))
        let editor = try #require(driver.controller.editor as? AnnotateEditor), highlight = AnnotateFamily.highlighter.palette[0]

        var expected = AnnotateStylePreferences()
        let steps: [(actions: [AnnotateAction], change: (inout AnnotateStylePreferences) -> Void)] = [
            ([.tool(.highlighter), .size(32), .color(highlight)], { ($0.brush, $0.highlighterWidth, $0.highlighterColorHex) = (.highlighter, 32, highlight.hexText) }),
            ([.tool(.text), .size(32)], { $0.textSize = 32 }),
            ([.tool(.eraser), .size(8)], { $0.eraserWidth = 8 }),
            ([.tool(.redact), .choose(.solid), .color(Theme.Ink.colors[1])], { ($0.redactStyle, $0.redactColorHex) = (.solid, Theme.Ink.colors[1].hexText) }),
            ([.choose(.smartFill), .area(.brush), .size(32)], { ($0.redactStyle, $0.redactArea, $0.redactSize) = (.smartFill, .brush, 32) }),
            ([.tool(.rectangle), .choose(.spotlight), .dim(0.38)], { ($0.shapeStyle, $0.spotlightDimAlpha) = (.spotlight, 0.38) }),
            ([.tool(.line), .choose(.curve), .size(8), .color(chosen)], { ($0.lineStyle, $0.inkWidth, $0.inkColorHex) = (.curve, 8, chosen.hexText) }),
            ([.choose(.dimension)], { $0.lineStyle = .dimension }),
        ]
        for step in steps {
            step.actions.forEach(editor.perform)
            step.change(&expected)
            #expect(SettingsStore(defaults: defaults).settings.capture.annotateStyles == expected, "\(step.actions)")
        }

        let relaunched = SettingsStore(defaults: defaults), source = EditorSource(image: snapshot.image, frame: snapshot.frame)
        let next = try #require(try wiredServices(relaunched, board).makeEditor(source, .init(viewport: snapshot.frame), [.copy]) as? AnnotateEditor)
        #expect(next.activeTool == nil)
        for (tool, variant, size) in [(AnnotateTool.line, AnnotateVariant?.some(.dimension), CGFloat(8)), (.ellipse, .spotlight, 8), (.redact, .smartFill, 32),
                                      (.highlighter, nil, 32), (.text, nil, 32), (.eraser, nil, 8)] {
            next.perform(.tool(tool))
            #expect(next.model.variant == variant && next.model.size == size, "\(tool)")
        }
        next.perform(.tool(.pen))
        #expect(next.activePenColor == chosen)

        func stored() -> String { defaults.dictionaryRepresentation().values.map { ($0 as? Data).map { String(decoding: $0, as: UTF8.self) } ?? "\($0)" }.joined() }
        editor.perform(.tool(.pen))
        expected.brush = .pen
        for (color, x) in [(preset, 100.0), (free, 300)] {
            try driver.send(.mouseMoved, CGPoint(x: x, y: 150))
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .option, timestamp: 0, windowNumber: 0, context: nil,
                                                    characters: "ç", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8))
            let before = store.settings
            driver.view.keyDown(with: key)
            #expect(editor.activePenColor?.hexText == color.hexText)
            // WHY: Reading a pixel can miss a preset by a rounding error. An exact match must stay off the disk too, only because it was sampled.
            #expect(editor.setActivePenColor(color) && editor.activePenColor == color && store.settings == before)
            // WHY: The next preset the user picks saves everything again. The colour must not travel along with it.
            for width in [2.0, 4] {
                editor.perform(.size(width))
                expected.inkWidth = width
                #expect(SettingsStore(defaults: defaults).settings.capture.annotateStyles == expected && !stored().contains(color.hexText), "\(color.hexText)")
            }
        }
        editor.perform(.color(preset))
        #expect(stored().contains(preset.hexText), "The same colour picked from the palette is a preset and is kept")
        driver.controller.send(.lostFocus)
    }
}
