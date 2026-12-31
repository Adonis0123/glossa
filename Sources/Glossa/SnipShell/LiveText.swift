import AppKit
import GlossaCore

// WHY: The words of one frozen screen, for as many readers as want them. `FrozenText` hands its reading over once,
// but the overlay, a new pin and the text window can all need the same words.
@MainActor
final class LiveText {
    // WHY: Long enough that the frozen picture is on screen first and a mistaken shortcut costs nothing.
    static let warmUpDelay: Duration = .milliseconds(150)

    private let frame: CaptureFrame
    private let frozen: FrozenText?
    private let reader: any ImageTextReading
    private var screens: [CGDirectDisplayID: ScreenText] = [:]
    private var waiting: [CGDirectDisplayID: [AsyncStream<ScreenText>.Continuation]] = [:]
    private var warmUpTask: Task<Void, Never>?
    private var isCancelled = false

    init(frame: CaptureFrame, frozen: FrozenText?, reader: any ImageTextReading) {
        self.frame = frame
        self.frozen = frozen
        self.reader = reader
        for display in frame.displays {
            frozen?.whenReady(display.displayID) { [weak self] in self?.finish(display.displayID, $0) }
        }
    }

    private func finish(_ display: CGDirectDisplayID, _ text: ScreenText) {
        screens[display] = text
        waiting.removeValue(forKey: display)?.forEach { $0.yield(text); $0.finish() }
    }

    func warmUp(after delay: Duration = LiveText.warmUpDelay) {
        guard warmUpTask == nil, !isCancelled else { return }
        warmUpTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.frozen?.startIfNeeded()
        }
    }

    func cancel() {
        isCancelled = true
        warmUpTask?.cancel()
        frozen?.cancel()
        waiting.values.joined().forEach { $0.finish() }
        waiting = [:]
    }

    // WHY: Lays out every line on the main actor, so it suits one answer at a time, never each pointer move.
    func ready(in rect: CGRect, of frame: CaptureFrame) -> TextSelectionMap? {
        guard let crop = ScreenCrop(rect, on: frame.displays), let lines = known(crop, frame) else { return nil }
        return Self.map(lines, size: crop.size)
    }

    // WHY: The whole display and the area alone race, so an early release never waits longer than reading the area.
    // An empty map means there is no text. Nil means nobody could tell, or the caller was cancelled.
    // The map holds masked words too. Pass it through `hiding` before anyone can select them.
    func read(_ rect: CGRect, of frame: CaptureFrame) async -> TextSelectionMap? {
        guard !isCancelled, let crop = ScreenCrop(rect, on: frame.displays) else { return nil }
        if let lines = known(crop, frame) { return await Self.build(lines, size: crop.size) }
        guard let image = await crop.image(), !Task.isCancelled else { return nil }
        let pending = pixels(of: crop, frame).map { display, region in
            Task { [weak self] in await self?.screen(display)?.lines(in: region) }
        }
        do {
            let lines = try await RegionReader(ready: nil, pending: pending, direct: reader).read(image, proofreads: false).lines
            return Task.isCancelled ? nil : await Self.build(lines, size: crop.size)
        } catch CaptureError.noText {
            return Task.isCancelled ? nil : TextSelectionMap([], size: crop.size, advances: Self.advances)
        } catch {
            return nil
        }
    }

    // WHY: Cancel the task when the area changes. A late answer would lay old words over a new area.
    func whenReady(_ rect: CGRect, of frame: CaptureFrame, _ body: @escaping @MainActor (TextSelectionMap) -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            guard let map = await self?.read(rect, of: frame), !Task.isCancelled else { return }
            body(map)
        }
    }

    // WHY: Only an area on one display of today's screen can use the early reading. An earlier capture shows other words.
    private func pixels(of crop: ScreenCrop, _ frame: CaptureFrame) -> (CGDirectDisplayID, CGRect)? {
        guard frame.id == self.frame.id, let screen = crop.singleScreen, let pixels = screen.pixelRect(for: crop.frame) else { return nil }
        return (screen.displayID, pixels)
    }

    private func known(_ crop: ScreenCrop, _ frame: CaptureFrame) -> [RecognizedLine]? {
        pixels(of: crop, frame).flatMap { display, region in screens[display]?.lines(in: region) }
    }

    private func screen(_ display: CGDirectDisplayID) async -> ScreenText? {
        if let text = screens[display] { return text }
        guard frozen != nil, !isCancelled else { return nil }
        let (texts, output) = AsyncStream<ScreenText>.makeStream()
        waiting[display, default: []].append(output)
        for await text in texts { return text }
        return nil
    }

    @concurrent
    nonisolated static func build(_ lines: [RecognizedLine], size: CGSize) async -> TextSelectionMap { map(lines, size: size) }

    nonisolated static func map(_ lines: [RecognizedLine], size: CGSize) -> TextSelectionMap {
        TextSelectionMap(lines, size: size, advances: advances)
    }

    // WHY: Vision gives a Latin word one box. The system font's proportions place its letters within a point or two in most fonts.
    nonisolated static func advances(_ text: String) -> [CGFloat] {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 14)]))
        var places = text.indices.map { CTLineGetOffsetForStringIndex(line, $0.utf16Offset(in: text), nil) }
        places.append(CTLineGetTypographicBounds(line, nil, nil, nil))
        return zip(places, places.dropFirst()).map { max($1 - $0, 0) }
    }
}
