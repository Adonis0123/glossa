import AppKit
import GlossaCore

// WHY: The words of a pinned picture, ready to select in place. This is not the text mode of the menu: it has no banner and never blocks the pin.
@MainActor
final class PinWords {
    enum State: Equatable { case unread, reading, ready, failed }

    static let dragSlop: CGFloat = 3
    // WHY: Screen points. Vision's boxes end close to the letters, and a hand is not that exact.
    private static let reach: CGFloat = 2
    private static let mostTries = 3

    private(set) var state = State.unread
    private(set) var selection: TextSelectionMap.Selection?
    private(set) var isSelecting = false
    private(set) var job: Task<Void, Never>?
    // WHY: Only the highlight, the buttons and the cursor depend on this. Redrawing the picture for them would make a drag lag.
    var changed: @MainActor () -> Void = {}

    private weak var pin: PinModel?
    private var tries = 0
    private var press: (start: CGPoint, hadSelection: Bool)?
    private var cache: (nodes: [AnnotationNode], placement: [Int], map: TextSelectionMap)?

    init(_ pin: PinModel) {
        self.pin = pin
        if pin.item.ambientText != nil { state = .ready }
    }

    // WHY: Asked on every pointer move, so masks and turns are applied only when one of them changed.
    var map: TextSelectionMap? {
        guard let pin, pin.offersWords, pin.item.ambientText != nil else { return nil }
        let nodes = pin.item.document.nodes, place = pin.geometry.placement
        let placement = [place.quarterTurns, place.flippedHorizontally ? 1 : 0, place.flippedVertically ? 1 : 0]
        if let cache, cache.placement == placement, cache.nodes == nodes { return cache.map }
        guard let map = pin.item.selectableText else { return nil }
        cache = (nodes, placement, map)
        return map
    }

    // WHY: A failed reading may work the next time the pointer comes back. A picture that never can must not be read forever.
    func readIfNeeded() {
        guard let pin, state == .unread || state == .failed, tries < Self.mostTries, pin.offersWords, let base = pin.base else { return }
        tries += 1
        state = .reading
        job = Task { [weak self, services = pin.services] in
            let lines: [RecognizedLine]
            do {
                lines = try await services.text.lines(in: base)
            } catch CaptureError.noText {
                lines = []
            } catch {
                guard !Task.isCancelled else { return }
                self?.state = .failed
                return
            }
            let map = await LiveText.build(lines, size: CGSize(width: base.width, height: base.height))
            guard !Task.isCancelled, let self, let pin = self.pin else { return }
            pin.remember(map)
            state = .ready
            changed()
        }
    }

    func cancelReading() {
        job?.cancel()
        job = nil
        guard state == .reading else { return }
        state = .unread
        tries -= 1
    }

    func covers(_ point: CGPoint) -> Bool {
        guard let map, let spot = spot(point, in: map) else { return false }
        return map.character(at: spot.pixel, reach: spot.reach) != nil
    }

    private func spot(_ point: CGPoint, in map: TextSelectionMap) -> (pixel: CGPoint, reach: CGFloat)? {
        guard let frame = pin?.geometry.fullFrame else { return nil }
        return (map.pixel(point, shownIn: frame), Self.reach * map.shownSize.width / max(frame.width, 1))
    }

    // WHY: True even on the blank between two words. A double-click aimed at text must not close the pin.
    func selectWord(at point: CGPoint) -> Bool {
        guard covers(point), let map, let spot = spot(point, in: map) else { return false }
        select(map.word(at: spot.pixel, reach: spot.reach))
        return true
    }

    // WHY: False means the press moves the pin. The answer holds for the whole drag, even when it leaves the words.
    func press(at point: CGPoint, flags: NSEvent.ModifierFlags) -> Bool {
        press = nil
        guard flags.isDisjoint(with: [.command, .option, .shift]), covers(point) else { return false }
        press = (point, selection != nil)
        return true
    }

    func drag(to point: CGPoint) {
        guard let press, let pin, let map, isSelecting || hypot(point.x - press.start.x, point.y - press.start.y) > Self.dragSlop else { return }
        isSelecting = true
        let frame = pin.geometry.fullFrame
        let next = map.selection(from: map.pixel(press.start, shownIn: frame), to: map.pixel(point, shownIn: frame))
        guard next != selection else { return }
        selection = next
        changed()
    }

    // WHY: True means the click belonged to the words, so it must not close the pin.
    func release(at point: CGPoint) -> Bool {
        guard let press else { return false }
        self.press = nil
        if isSelecting {
            isSelecting = false
            if selectedText.isEmpty { selection = nil }
            changed()
            return true
        }
        guard press.hadSelection else { return false }
        if !selectWord(at: point) { select(nil) }
        return true
    }

    func selectAll() { if let map { select(map.all) } }

    func clear() {
        press = nil
        isSelecting = false
        select(nil)
    }

    private func select(_ next: TextSelectionMap.Selection?) {
        guard selection != next else { return }
        selection = next
        changed()
    }

    var selectedText: String {
        guard let selection, let map else { return "" }
        return map.text(of: selection)
    }

    func rects(in frame: CGRect) -> [CGRect] {
        guard let selection, let map else { return [] }
        return map.rects(of: selection).map { map.rect($0, shownIn: frame) }
    }

    func textRects(in frame: CGRect) -> [CGRect] {
        guard let map, let all = map.all else { return [] }
        return map.rects(of: all).map { map.rect($0, shownIn: frame) }
    }

    // WHY: Positions count the visible words, so new ink makes an old selection mean other words, possibly ones just covered.
    func documentChanged() {
        clear()
        changed()
    }
}
