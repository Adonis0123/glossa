import CoreGraphics
import Foundation
import GlossaCore

struct OverlayDisplay: Equatable, Sendable {
    var id: CGDirectDisplayID
    var frame: CGRect
    var scale: CGFloat

    init(_ snapshot: ScreenSnapshot) {
        (id, frame, scale) = (snapshot.displayID, snapshot.frame, snapshot.scale)
    }

    init(id: CGDirectDisplayID, frame: CGRect, scale: CGFloat) {
        (self.id, self.frame, self.scale) = (id, frame, scale)
    }
}

enum OverlayCommand: Equatable, Sendable {
    case escape, confirm, selectDisplay, repeatLast, copyColor, toggleDetection, toggleSelectText, toggleEyedropper
    // WHY: With a tool armed, the colour goes into the pen. Otherwise this is a plain colour copy.
    case sampleColor
    // WHY: Command-C copies the selected words first. The toolbar button always means the picture.
    case copy, copyText, translateText
    case output(SnipOutput)
    case history(CaptureHistoryRing.Step)
    // WHY: Steps are source pixels. Each display turns them into its own points.
    case nudgePointer(dx: Int, dy: Int)
    case move(dx: Int, dy: Int)
    case grow(dx: Int, dy: Int)
    case shrink(dx: Int, dy: Int)
}

enum OverlayKeys {
    static let space: UInt16 = 49
    static let coarse = 10

    // WHY: Key codes name physical keys. A Chinese input method changes the characters a key types, never its code.
    static func command(keyCode: UInt16, modifiers: KeyChord.Modifiers) -> OverlayCommand? {
        if keyCode == 8, modifiers == .option { return .sampleColor }
        if keyCode == 34, modifiers.isEmpty { return .toggleEyedropper }
        // WHY: Option only holds the loupe open, so C and WASD must still work while it is down.
        let held = modifiers.subtracting(.option)
        let arrow: (dx: Int, dy: Int)? = switch keyCode {
        case 123: (-1, 0)
        case 124: (1, 0)
        case 125: (0, 1)
        case 126: (0, -1)
        default: nil
        }
        if let arrow {
            switch held {
            case []: return .move(dx: arrow.dx, dy: arrow.dy)
            case .command: return .grow(dx: arrow.dx, dy: arrow.dy)
            case .shift: return .shrink(dx: arrow.dx, dy: arrow.dy)
            case .control: return .move(dx: arrow.dx * coarse, dy: arrow.dy * coarse)
            case [.control, .command]: return .grow(dx: arrow.dx * coarse, dy: arrow.dy * coarse)
            case [.control, .shift]: return .shrink(dx: arrow.dx * coarse, dy: arrow.dy * coarse)
            default: return nil
            }
        }
        switch (keyCode, held) {
        case (53, []): return .escape
        case (48, []): return .toggleDetection
        case (36, []), (76, []), (36, .command), (76, .command): return .confirm
        case (36, .shift), (76, .shift): return .output(.agent)
        case (13, []): return .nudgePointer(dx: 0, dy: -1)
        case (0, []): return .nudgePointer(dx: -1, dy: 0)
        case (1, []): return .nudgePointer(dx: 0, dy: 1)
        case (2, []): return .nudgePointer(dx: 1, dy: 0)
        case (8, []): return .copyColor
        case (15, []), (15, .shift): return .repeatLast
        case (43, []): return .history(.older)
        case (47, []): return .history(.newer)
        case (8, .command): return .copy
        case (1, .command): return .output(.save)
        case (1, [.command, .shift]): return .output(.quickSave)
        case (17, .command): return .output(.pin)
        case (0, .command): return .selectDisplay
        default: return nil
        }
    }
}

// WHY: The editor can change without the overlay hearing of it, so these facts are read again before every event.
struct OverlayEditing: Equatable, Sendable {
    var isArmed = false, isTyping = false, isDrawing = false
}

enum OverlayEvent: Sendable {
    case pointer(CGPoint)
    case mouseDown(CGPoint, clicks: Int)
    case mouseDragged(CGPoint)
    case mouseUp(CGPoint)
    case rightClick
    case middleClick(CGPoint)
    case scroll(outward: Bool)
    case command(OverlayCommand)
    case option(Bool)
    case commandKey(Bool)
    case shift(Bool)
    case shiftUsed
    // WHY: A mouse event also tells whether Shift is down. That keeps the lock right, but it is never a tap.
    case shiftSeen(Bool)
    case space(Bool)
    case hotkey(HotkeyAction)
    case pinColor
    case elements([DetectedRegion], window: CGWindowID)
    case inked(Bool)
    case editing(OverlayEditing)
    // WHY: Words arrive after masked ones were removed. Nil means nobody knows them yet.
    case words(TextSelectionMap?, in: CGRect)
    // WHY: The app has answered for the pointer's place, or took too long.
    case elementsSettled
    case penColor(String?)
    case noticeEnded
    case lostFocus

    // WHY: News from elsewhere is not something the user did, so it must not end a key tap or a notice.
    fileprivate var isNews: Bool {
        switch self {
        case .elements, .elementsSettled, .inked, .editing, .words, .noticeEnded, .pointer, .shiftUsed, .shiftSeen: true
        default: false
        }
    }
}

enum OverlayOutcome: Equatable, Sendable {
    case cancel
    case color
    case pinColor
    case translateText
    // WHY: The next picture must show this overlay as the user sees it, so ending this way hides nothing.
    case resnip
    case image(SnipOutput, CGRect)
}

enum OverlayEffect: Equatable, Sendable {
    case finish(OverlayOutcome)
    // WHY: The model never moves the real pointer. The window does, and tests only read the request.
    case warp(CGPoint)
    case takePenColor
    case copyPickedText
    case copyPickedColor
}

enum OverlayNotice: Equatable, Sendable {
    case noEarlierCaptures, windowsOnly, windowsAndControls
    case penColor(String?)
}

enum OverlaySpot: Equatable, Sendable { case handle(OverlayHandle), words, inside, outside }

enum OverlayCursor: Equatable, Sendable { case crosshair, arrow, iBeam, openHand, closedHand, resize(OverlayHandle) }

// WHY: Every input has one answer in every state, so the whole table is checked without a window.
struct OverlayState: Sendable {
    enum Phase: Equatable, Sendable { case hover, dragging, ready }
    enum Gesture: Equatable, Sendable {
        case move(from: CGPoint, origin: CGRect)
        // WHY: `slip` is where the edge lies relative to the pointer, so grabbing an edge a few points off never makes it jump.
        case resize(OverlayHandle, origin: CGRect, slip: CGVector, last: CGPoint)
        case words(from: CGPoint, isActive: Bool)
    }

    let displays: [OverlayDisplay]
    let desktop: CGRect
    private(set) var regions: RegionIndex
    private(set) var history: CaptureHistoryRing
    let offersDisplayP3: Bool

    private(set) var phase = Phase.hover
    private(set) var drag: RegionDrag?
    private(set) var selection = CGRect.zero
    private(set) var gesture: Gesture?
    private(set) var pointer: CGPoint
    private(set) var depth = 0
    // WHY: Between two controls the only known region is the whole window. Showing it until the app answers would flash the screen.
    private(set) var held: DetectedRegion?
    // WHY: `nil` is the live capture. Otherwise the overlay shows this earlier one.
    private(set) var cursor: UUID?
    // WHY: Names the work on the current area. A new value tells the controller that the area was replaced, not just put back.
    private(set) var draftID: UUID
    private(set) var format = ColorFormat.rgb
    private(set) var inked = false
    private(set) var editing = OverlayEditing()
    private(set) var windowsOnly = false
    private(set) var words: TextSelectionMap?
    private(set) var wordsFrame = CGRect.zero
    // WHY: Comparing two maps walks every letter. A number tells a view cheaply that the words are new.
    private(set) var wordsRevision = 0
    private(set) var picked: TextSelectionMap.Selection?
    private(set) var selectingText = false
    private(set) var pickingColor = false
    private(set) var toolbarHidden = false
    private(set) var notice: OverlayNotice?
    private(set) var finished = false
    private(set) var optionHeld = false, commandHeld = false, shiftHeld = false
    private var spaceHeld = false, shiftArmed = false, spaceArmed = false
    // WHY: Outward scroll locks the chosen ancestor inside its frontmost window while breaking immediately on overlapping foreground windows.
    private var scrolledLock: (region: DetectedRegion, windowID: CGWindowID?)?
    // WHY: The first press of a double-click already clears the words, but the second one must still know they were selected.
    private var hadPicked = false
    // WHY: Controls can arrive while the button is down. A click means what was highlighted when it began.
    private var latched: CGRect?
    // WHY: A stray click outside a finished area must not cost the area. It is replaced only by a new one that is large enough.
    private var fallback: (area: CGRect, cursor: UUID?)?

    init(displays: [OverlayDisplay], regions: RegionIndex = RegionIndex(), history: CaptureHistoryRing = CaptureHistoryRing(),
         pointer: CGPoint? = nil, offersDisplayP3: Bool = false, draftID: UUID = UUID()) {
        self.displays = displays
        desktop = displays.reduce(.null) { $0.union($1.frame) }
        self.regions = regions
        self.history = history
        self.offersDisplayP3 = offersDisplayP3
        self.draftID = draftID
        self.pointer = pointer ?? CGPoint(x: desktop.midX, y: desktop.midY)
    }

    var loupe: Bool {
        guard !finished, !editing.isTyping else { return false }
        if optionHeld || pickingColor { return true }
        switch phase {
        case .hover:
            return false
        case .dragging:
            return !isClick
        case .ready:
            if case .resize = gesture { return true }
            return editing.isArmed && !editing.isDrawing && gesture == nil && OverlayGeometry.handle(at: pointer, of: selection) != nil
        }
    }

    // WHY: While an edge is dragged the loupe shows the pixel at the edge, which can lie a few points from the pointer.
    var aim: CGPoint {
        var offset = CGVector.zero
        if phase == .dragging, let drag {
            let snapped = OverlayGeometry.snap(pointer, on: displays)
            offset = CGVector(dx: drag.corner.x - snapped.x, dy: drag.corner.y - snapped.y)
        } else if case .resize(let handle, let origin, let slip, _) = gesture {
            offset = slip
            if shiftHeld || optionHeld {
                let free = RegionGeometry.clamp(CGPoint(x: pointer.x + slip.dx, y: pointer.y + slip.dy), to: desktop)
                return RegionGeometry.clamp(OverlayGeometry.pulled(origin, handle, to: free, aspectLocked: shiftHeld, centered: optionHeld, within: desktop),
                                            to: desktop)
            }
        }
        return RegionGeometry.clamp(CGPoint(x: pointer.x + offset.dx, y: pointer.y + offset.dy), to: desktop)
    }

    var candidates: [DetectedRegion] {
        guard phase == .hover else { return [] }
        let found = regions.candidates(at: pointer)
        return windowsOnly ? found.filter { $0.kind != .element } : found
    }

    var highlight: CGRect? {
        if phase == .dragging { return isClick ? latched : nil }
        return region.map { OverlayGeometry.align($0.frame, on: displays) }
    }

    private var region: DetectedRegion? {
        if phase == .hover, let scrolledLock, keepsScrollLock(scrolledLock, at: pointer) { return scrolledLock.region }
        if phase == .hover, let held { return held }
        let found = candidates
        return found.isEmpty ? nil : found[min(depth, found.count - 1)]
    }

    private func keepsScrollLock(_ lock: (region: DetectedRegion, windowID: CGWindowID?), at point: CGPoint) -> Bool {
        guard lock.region.frame.contains(point), !windowsOnly || lock.region.kind != .element else { return false }
        let frontWindowID = regions.windows.first { $0.frame.contains(point) }?.windowID
        if let lockedWindowID = lock.region.windowID {
            return frontWindowID == lockedWindowID
        }
        return frontWindowID == lock.windowID
    }

    private var actionableArea: CGRect? {
        let candidate: CGRect? = switch phase {
        case .hover: highlight
        case .dragging: drawn
        case .ready: selection
        }
        guard let candidate, RegionGeometry.isLargeEnough(candidate) else { return nil }
        return candidate
    }

    var isTextSelectionActive: Bool {
        (selectingText || commandHeld) && !editing.isArmed && !editing.isTyping && !pickingColor
    }

    // WHY: A hand moves a little during a click. The highlight stays until the drag is clearly one.
    private var isClick: Bool { drag.map { $0.travel < RegionGeometry.minimumSize } ?? false }

    // WHY: A square or centred corner can fall between two pixels of another display. The frame must show what the crop will take.
    private var drawn: CGRect? { isClick ? nil : drag.map { OverlayGeometry.align($0.rect, on: displays).intersection(desktop) } }

    var marquee: CGRect? {
        switch phase {
        case .hover: nil
        case .dragging: drawn
        case .ready: selection
        }
    }

    var pickedRects: [CGRect] {
        guard let words, let picked else { return [] }
        return words.rects(of: picked).map { words.rect($0, shownIn: wordsFrame) }
    }

    func spot(at point: CGPoint) -> OverlaySpot {
        guard phase == .ready else { return .outside }
        if pickingColor { return selection.contains(point) ? .inside : .outside }
        // WHY: Armed tools and active text selection suppress the 5pt inner border strip so strokes and single-line text edges never fight resize.
        let suppressesBorder = editing.isArmed || isTextSelectionActive
        if let handle = OverlayGeometry.handle(at: point, of: selection) ?? (suppressesBorder ? nil : OverlayGeometry.border(at: point, of: selection)) {
            return .handle(handle)
        }
        guard selection.contains(point) else { return .outside }
        guard isTextSelectionActive, let words,
              words.character(at: words.pixel(point, shownIn: wordsFrame)) != nil else { return .inside }
        return .words
    }

    static let clickDriftLimit: CGFloat = 10
    static let pickSlop: CGFloat = 3

    func cursor(at point: CGPoint) -> OverlayCursor {
        switch gesture {
        case .move: return .closedHand
        case .resize(let handle, _, _, _): return .resize(handle)
        case .words: return .iBeam
        case nil: break
        }
        guard phase == .ready, !pickingColor else { return .crosshair }
        return switch spot(at: point) {
        case .handle(let handle): .resize(handle)
        case .words: .iBeam
        case .inside: .openHand
        case .outside: .crosshair
        }
    }

    mutating func handle(_ event: OverlayEvent) -> [OverlayEffect] {
        guard !finished else { return [] }
        if !event.isNews {
            if case .shift = event {} else { (shiftArmed, notice) = (false, nil) }
            if case .space = event {} else { spaceArmed = false }
        }
        switch event {
        case .pointer(let point): return movePointer(to: point)
        case .mouseDown(let point, let clicks): return mouseDown(point, clicks: clicks)
        case .mouseDragged(let point): mouseDragged(point)
        case .mouseUp(let point): mouseUp(point)
        case .rightClick: return rightClick()
        case .middleClick(let point):
            if phase == .ready, !pickingColor, selection.contains(point) { return finish(.image(.pin, selection)) }
        case .scroll(let outward):
            held = nil
            let list = candidates
            let currentIndex = scrolledLock.flatMap { list.firstIndex(of: $0.region) } ?? min(depth, max(list.count - 1, 0))
            depth = min(max(currentIndex + (outward ? 1 : -1), 0), max(list.count - 1, 0))
            let frontWindowID = regions.windows.first { $0.frame.contains(pointer) }?.windowID
            scrolledLock = depth > 0 && !list.isEmpty ? (list[depth], frontWindowID) : nil
        case .command(let command): return run(command)
        case .option(let held):
            optionHeld = held
            redraw()
        case .commandKey(let held): commandHeld = held
        case .shift(let held):
            if !held, shiftArmed, loupe || phase == .hover { format = format.next(displayP3: offersDisplayP3) }
            (shiftHeld, shiftArmed) = (held, held && phase != .dragging && gesture == nil && !editing.isDrawing)
            redraw()
        case .shiftUsed: shiftArmed = false
        case .shiftSeen(let held): shiftHeld = held
        case .space(let held):
            if !held, spaceArmed, phase == .ready, gesture == nil { toolbarHidden.toggle() }
            spaceHeld = held
            spaceArmed = held
            redraw()
        case .hotkey(let action): return receive(action)
        case .elements(let found, let window): regions.add(found, in: window)
            if candidates.first?.kind == .element { held = nil }
        case .elementsSettled: held = nil
        case .inked(let value): inked = value
        case .pinColor: return editing.isTyping ? [] : finish(.pinColor)
        case .editing(let value):
            editing = value
            if value.isDrawing { shiftArmed = false }
            if value != OverlayEditing() {
                selectingText = false
                pickingColor = false
                dropPicked()
            }
        case .words(let found, let frame):
            (words, wordsFrame, wordsRevision) = (found, frame, wordsRevision + 1)
            dropPicked()
        case .penColor(let text): notice = .penColor(text)
        case .noticeEnded: notice = nil
        case .lostFocus: return finish(.cancel)
        }
        return []
    }

    private mutating func finish(_ outcome: OverlayOutcome) -> [OverlayEffect] {
        finished = outcome != .resnip
        if case .image(.pin, _) = outcome { (picked, notice) = (nil, nil) }
        return [.finish(outcome)]
    }

    mutating func recordDraft(_ entry: CaptureHistoryRing.Entry) { history.record(entry) }

    // WHY: Work on the next area is a separate draft of the live capture. It must not replace the one just left.
    private mutating func leaveDraft() { (inked, selectingText, pickingColor, cursor, fallback, draftID) = (false, false, false, nil, nil, UUID()) }

    private mutating func dropPicked() {
        picked = nil
        if case .words = gesture { gesture = nil }
    }

    private mutating func forgetWords() {
        dropPicked()
        if words != nil { (words, wordsRevision) = (nil, wordsRevision + 1) }
    }

    private mutating func enterReady(_ rect: CGRect) {
        let aligned = OverlayGeometry.align(rect, on: displays).intersection(desktop)
        guard RegionGeometry.isLargeEnough(aligned) else { return }
        forgetWords()
        (selection, phase, drag, gesture, depth, scrolledLock, selectingText, pickingColor) = (aligned, .ready, nil, nil, 0, nil, false, false)
    }

    // WHY: Two displays can have different pixel sizes, so an area moved onto another one is put back on that display's grid.
    private mutating func select(_ rect: CGRect) {
        let next = OverlayGeometry.align(rect, on: displays).intersection(desktop)
        guard next != selection else { return }
        selection = next
        forgetWords()
    }

    // WHY: `select` puts both corners back on a grid. A key step must leave the edge it does not touch exactly where it was.
    private mutating func keep(_ next: CGRect) {
        guard next != selection else { return }
        selection = next
        forgetWords()
    }

    // WHY: A key that changes the shape acts at once, not only when the hand moves again.
    private mutating func redraw() {
        if case .words = gesture { return }
        if phase == .dragging || gesture != nil { mouseDragged(pointer) }
    }

    private mutating func movePointer(to point: CGPoint) -> [OverlayEffect] {
        let before = candidates.first, shown = region
        pointer = point
        if let locked = scrolledLock {
            if keepsScrollLock(locked, at: point) {
                depth = candidates.firstIndex(of: locked.region) ?? depth
            } else {
                (scrolledLock, depth) = (nil, 0)
            }
        } else if candidates.first != before {
            depth = 0
        }
        let now = candidates.first
        if scrolledLock == nil, let shown, shown.kind == .element, now?.kind == .window, now?.windowID == shown.windowID {
            held = shown
        } else {
            held = nil
        }
        return []
    }

    private mutating func mouseDown(_ point: CGPoint, clicks: Int) -> [OverlayEffect] {
        let snapped = OverlayGeometry.snap(point, on: displays)
        _ = movePointer(to: point)
        if phase == .ready {
            if pickingColor {
                pickingColor = false
                hadPicked = true
                return [.copyPickedColor]
            }
            if clicks < 2 { hadPicked = picked != nil }
            switch spot(at: point) {
            case .handle(let handle):
                let edge = handle.point(on: selection)
                gesture = .resize(handle, origin: selection, slip: CGVector(dx: handle.x == 0 ? 0 : edge.x - snapped.x, dy: handle.y == 0 ? 0 : edge.y - snapped.y),
                                  last: snapped)
                return []
            case .words:
                if clicks >= 2 { pickWord(at: point) }
                gesture = .words(from: point, isActive: false)
                return []
            case .inside:
                if clicks >= 2 { return hadPicked || isTextSelectionActive ? [] : finish(.image(.copy, selection)) }
                picked = nil
                gesture = .move(from: snapped, origin: selection)
                return []
            case .outside:
                break
            }
            forgetWords()
            if inked {
                fallback = (selection, cursor)
                latched = nil
            } else {
                // WHY: Un-annotated outside clicks immediately re-pick the target under the pointer or return to hover on blank space.
                leaveDraft()
                let hits = regions.candidates(at: point)
                let filtered = windowsOnly ? hits.filter { $0.kind != .element } : hits
                let target = filtered.first.flatMap { $0.kind == .display ? nil : $0 }
                latched = target.map { OverlayGeometry.align($0.frame, on: displays) }
            }
            (held, scrolledLock, depth) = (nil, nil, 0)
            (phase, drag) = (.dragging, RegionDrag(start: snapped, display: desktop))
            return []
        }
        guard phase != .dragging else { return [] }
        latched = highlight
        (held, scrolledLock) = (nil, nil)
        (phase, drag) = (.dragging, RegionDrag(start: snapped, display: desktop))
        return []
    }

    private mutating func pickWord(at point: CGPoint) {
        picked = words.flatMap { $0.word(at: $0.pixel(point, shownIn: wordsFrame)) }
    }

    private mutating func mouseDragged(_ point: CGPoint) {
        let snapped = OverlayGeometry.snap(point, on: displays)
        pointer = point
        switch (phase, gesture) {
        case (.dragging, _):
            let moving = spaceHeld
            drag?.update(to: snapped, moving: moving, aspectLocked: shiftHeld, centered: optionHeld)
            // WHY: The new area belongs to the live capture, so its pixels must be on screen before the button is released.
            if !isClick { cursor = nil }
        case (.ready, .move(let from, let origin)):
            let offset = CGVector(dx: snapped.x - from.x, dy: snapped.y - from.y)
            select(OverlayGeometry.moved(origin, by: shiftHeld ? OverlayGeometry.along(offset) : offset, within: desktop))
        case (.ready, .resize(let handle, var origin, var slip, let last)):
            if spaceHeld {
                if shiftHeld || optionHeld {
                    let free = RegionGeometry.clamp(CGPoint(x: last.x + slip.dx, y: last.y + slip.dy), to: desktop)
                    let end = OverlayGeometry.pulled(origin, handle, to: free, aspectLocked: shiftHeld, centered: optionHeld, within: desktop)
                    let near = RegionDrag.rein(free, to: end, from: OverlayGeometry.pivot(of: origin, handle, centered: optionHeld))
                    if handle.x != 0 { slip.dx = near.x - last.x }
                    if handle.y != 0 { slip.dy = near.y - last.y }
                }
                let moved = OverlayGeometry.moved(selection, by: CGVector(dx: snapped.x - last.x, dy: snapped.y - last.y), within: desktop)
                let dx = moved.minX - selection.minX, dy = moved.minY - selection.minY
                origin = origin.offsetBy(dx: dx, dy: dy)
                // WHY: At the edge of the desktop the area stops while the pointer goes on. The edge keeps that distance after Space is released.
                if handle.x != 0 { slip.dx += dx - (snapped.x - last.x) }
                if handle.y != 0 { slip.dy += dy - (snapped.y - last.y) }
                select(moved)
            } else {
                let edge = RegionGeometry.clamp(CGPoint(x: snapped.x + slip.dx, y: snapped.y + slip.dy), to: desktop)
                select(OverlayGeometry.resized(origin, handle, to: edge, aspectLocked: shiftHeld, centered: optionHeld, within: desktop))
            }
            gesture = .resize(handle, origin: origin, slip: slip, last: snapped)
        case (.ready, .words(let from, let isActive)):
            guard isActive || hypot(point.x - from.x, point.y - from.y) > Self.pickSlop, let words else { break }
            let next = words.selection(from: words.pixel(from, shownIn: wordsFrame), to: words.pixel(point, shownIn: wordsFrame))
            picked = next?.isEmpty == false ? next : nil
            gesture = .words(from: from, isActive: true)
        default: break
        }
    }

    private mutating func mouseUp(_ point: CGPoint) {
        if phase == .ready {
            switch gesture {
            case .resize(_, let origin, _, _): if !RegionGeometry.isLargeEnough(selection) { select(origin) }
            case .words(let from, false): if hadPicked { pickWord(at: from) }
            default: break
            }
            gesture = nil
            return
        }
        guard phase == .dragging, var released = drag else { return }
        released.update(to: OverlayGeometry.snap(point, on: displays), moving: spaceHeld, aspectLocked: shiftHeld, centered: optionHeld)
        let rect = released.rect, isTap = released.travel < RegionGeometry.minimumSize, previous = fallback, clicked = latched
        (phase, drag, pointer, fallback, latched) = (.hover, nil, point, nil, nil)
        if !isTap, RegionGeometry.isLargeEnough(rect) { leaveDraft(); return enterReady(rect) }
        if let previous { cursor = previous.cursor; return enterReady(previous.area) }
        // WHY: Trackpad clicks often drift 4-9pt on one axis; treat sub-10pt incomplete drags as clicks while rejecting long flat swipes.
        if released.travel < Self.clickDriftLimit, let clicked { leaveDraft(); enterReady(clicked) }
    }

    private mutating func rightClick() -> [OverlayEffect] {
        switch phase {
        case .hover: return finish(.cancel)
        case .dragging: return []
        case .ready:
            if picked != nil { dropPicked(); return [] }
            if selectingText { selectingText = false; return [] }
            if pickingColor { pickingColor = false; return [] }
            forgetWords()
            leaveDraft()
            (phase, gesture, scrolledLock, depth) = (.hover, nil, nil, 0)
            return []
        }
    }

    private mutating func receive(_ action: HotkeyAction) -> [OverlayEffect] {
        if action == .snip { return finish(.resnip) }
        guard let rect = actionableArea else { return [] }
        if phase == .dragging { leaveDraft() }
        return switch action {
        case .pin: finish(.image(.pin, rect))
        case .image: finish(.image(.text(.translate), rect))
        case .selectText: finish(.image(.text(.selectText), rect))
        default: []
        }
    }

    private func step(at point: CGPoint) -> CGFloat { 1 / OverlayGeometry.display(at: point, in: displays).scale }

    private mutating func run(_ command: OverlayCommand) -> [OverlayEffect] {
        switch command {
        case .escape:
            if picked != nil { dropPicked(); return [] }
            if selectingText { selectingText = false; return [] }
            if pickingColor { pickingColor = false; return [] }
            if phase == .ready, !inked {
                forgetWords()
                leaveDraft()
                (phase, gesture, scrolledLock, depth) = (.hover, nil, nil, 0)
                return []
            }
            return finish(.cancel)
        case .copyColor:
            if pickingColor {
                pickingColor = false
                return [.copyPickedColor]
            }
            // WHY: Snipaste copies the hovered pixel on bare C even while the large hover loupe stays tucked away until Option is held.
            return (loupe || phase == .hover || (phase == .dragging && isClick)) ? finish(.color) : []
        case .sampleColor:
            if phase == .ready, editing.isArmed { return [.takePenColor] }
            if pickingColor {
                pickingColor = false
                return [.copyPickedColor]
            }
            return loupe ? finish(.color) : []
        case .toggleDetection:
            guard phase == .hover else { break }
            (windowsOnly, depth, held, scrolledLock) = (!windowsOnly, 0, nil, nil)
            notice = windowsOnly ? .windowsOnly : .windowsAndControls
        case .toggleSelectText:
            guard phase == .ready, !editing.isTyping else { break }
            selectingText.toggle()
            if selectingText {
                pickingColor = false
            } else {
                hadPicked = false
                dropPicked()
            }
        case .toggleEyedropper:
            guard phase == .ready, !editing.isTyping else { break }
            pickingColor.toggle()
            if pickingColor {
                editing = OverlayEditing()
                selectingText = false
                hadPicked = false
                dropPicked()
            }
        case .copy:
            if picked != nil { return [.copyPickedText] }
            guard let rect = actionableArea else { break }
            if phase == .dragging { leaveDraft() }
            return finish(.image(.copy, rect))
        case .copyText: if picked != nil { return [.copyPickedText] }
        case .translateText: if picked != nil { return finish(.translateText) }
        case .confirm:
            guard !editing.isTyping else { break }
            if pickingColor {
                pickingColor = false
                return [.copyPickedColor]
            }
            guard let rect = actionableArea else { break }
            if phase == .dragging { leaveDraft() }
            return finish(.image(.copy, rect))
        case .output(let output):
            guard let rect = actionableArea else { break }
            if phase == .dragging { leaveDraft() }
            return finish(.image(output, rect))
        case .selectDisplay:
            if picked != nil { picked = words?.all } else if phase != .dragging, !inked { enterReady(OverlayGeometry.display(at: pointer, in: displays).frame) }
        case .repeatLast:
            guard phase != .dragging, !inked else { break }
            // WHY: R means the last area on the screen as it is now. An earlier capture's pixels must not stay behind it.
            if cursor != nil { (cursor, phase, gesture) = (nil, .hover, nil) }
            if let last = history.entries.last?.document.viewport { enterReady(last) } else { notice = .noEarlierCaptures }
        case .history(let step): stepHistory(step)
        case .nudgePointer(let dx, let dy):
            return nudgePointer(dx: dx, dy: dy)
        case .move(let dx, let dy):
            if phase == .hover { return nudgePointer(dx: dx, dy: dy) }
            if phase == .dragging, var nudged = drag {
                let size = step(at: nudged.corner)
                nudged.nudge(dx: CGFloat(dx) * size, dy: CGFloat(dy) * size, moving: spaceHeld)
                drag = nudged
            } else if phase == .ready, gesture == nil {
                let size = step(at: CGPoint(x: selection.midX, y: selection.midY))
                let next = OverlayGeometry.moved(selection, by: CGVector(dx: CGFloat(dx) * size, dy: CGFloat(dy) * size), within: desktop)
                // WHY: Across two displays no single grid fits both edges, and rounding each one would change the size on every step.
                keep(displays.contains { $0.frame.contains(next) } ? OverlayGeometry.align(next, on: displays) : next)
            }
        case .grow(let dx, let dy): adjust(dx: dx, dy: dy, growing: true)
        case .shrink(let dx, let dy): adjust(dx: dx, dy: dy, growing: false)
        }
        return []
    }

    // WHY: No system event follows a warp, so a step made while the button is down has to act as a drag itself.
    private mutating func nudgePointer(dx: Int, dy: Int) -> [OverlayEffect] {
        let size = step(at: pointer)
        let next = RegionGeometry.clamp(CGPoint(x: pointer.x + CGFloat(dx) * size, y: pointer.y + CGFloat(dy) * size), to: desktop)
        if phase == .dragging || gesture != nil { mouseDragged(next) } else { _ = movePointer(to: next) }
        return [.warp(next)]
    }

    // WHY: Growing moves the edge on the arrow's side outward. Shrinking pulls the opposite edge the same way.
    private mutating func adjust(dx: Int, dy: Int, growing: Bool) {
        guard phase == .ready, gesture == nil else { return }
        var (minX, minY, maxX, maxY) = (selection.minX, selection.minY, selection.maxX, selection.maxY)
        func pushed(_ edge: CGFloat, _ count: Int, isX: Bool) -> CGFloat {
            let next = OverlayGeometry.step(edge, by: count, isX: isX, across: isX ? selection.midY : selection.midX, on: displays)
            return isX ? min(max(next, desktop.minX), desktop.maxX) : min(max(next, desktop.minY), desktop.maxY)
        }
        if dx != 0 { if (dx > 0) == growing { maxX = pushed(maxX, dx, isX: true) } else { minX = pushed(minX, dx, isX: true) } }
        if dy != 0 { if (dy > 0) == growing { maxY = pushed(maxY, dy, isX: false) } else { minY = pushed(minY, dy, isX: false) } }
        // WHY: Edges are compared, not the width. Past the other edge the width would turn positive again.
        guard maxX - minX >= RegionGeometry.minimumSize, maxY - minY >= RegionGeometry.minimumSize else { return }
        keep(CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
    }

    private mutating func stepHistory(_ step: CaptureHistoryRing.Step) {
        // WHY: An earlier capture replaces what is on screen, so it must not replace unsaved ink.
        guard phase != .dragging, !inked else { return }
        if let entry = history.entry(step, from: cursor) {
            cursor = entry.id
            enterReady(entry.document.viewport)
        } else if step == .older {
            notice = .noEarlierCaptures
        } else if cursor != nil {
            forgetWords()
            (cursor, phase, gesture) = (nil, .hover, nil)
        }
    }
}
