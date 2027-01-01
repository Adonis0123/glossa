import AppKit
import GlossaCore

// WHY: The board decides, a surface shows. Tests use the real board without putting windows on the desktop.
@MainActor
protocol PinSurface: AnyObject {
    var windowID: CGWindowID? { get }
    func present(takingKeys: Bool)
    func conceal()
    func dismiss()
    func reflect()
}

@MainActor
final class PinBoard: NSObject, PinBoarding, PinHosting {
    struct Environment {
        var makeSurface: @MainActor (PinModel) -> any PinSurface
        var screens: @MainActor () -> [PinScreen]
        var warn: @MainActor (_ title: String, _ detail: String, _ point: CGPoint) -> Void
    }

    private struct State: Equatable {
        var windowIDs: Set<CGWindowID> = []
        var isEmpty = true, areHidden = false, hasClickThroughPins = false
    }

    private let services: SnipServices
    private let environment: Environment
    // WHY: Back to front, so the last pin under the pointer is the one the user sees.
    private(set) var pins: [PinModel] = []
    private var surfaces: [UUID: any PinSurface] = [:]
    private var closed: (pin: PinModel, change: Int)?
    private var lastPinnedChange: Int?
    private var loadingChange: Int?
    private var reported = State()
    var onChange: (() -> Void)?

    init(_ services: SnipServices, environment: Environment) {
        self.services = services
        self.environment = environment
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        // WHY: With pins kept to one Space, switching Spaces changes which pins a capture may show.
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(spaceChanged),
                                                          name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    var windowIDs: Set<CGWindowID> { Set(pins.filter { !$0.isHidden }.compactMap { surfaces[$0.id]?.windowID }) }
    var isEmpty: Bool { pins.isEmpty }
    // WHY: Hidden pins still count as pins, or the shortcut that shows them again would be off.
    var areHidden: Bool { !pins.isEmpty && pins.allSatisfy(\.isHidden) }
    var hasClickThroughPins: Bool { pins.contains(where: \.passesClicksThrough) }

    private func report() {
        let now = State(windowIDs: windowIDs, isEmpty: isEmpty, areHidden: areHidden, hasClickThroughPins: hasClickThroughPins)
        guard now != reported else { return }
        reported = now
        onChange?()
    }

    func add(_ item: PinnedItem) { add(item, inPlace: false) }

    func add(_ item: PinnedItem, inPlace: Bool) {
        let pin = PinModel(item, services: services)
        pin.isInPlace = inPlace
        insert(pin)
    }

    func pinColor(_ color: InkColor, at point: CGPoint) { add(item(.color(color), at: point)) }

    private func insert(_ pin: PinModel) {
        pin.host = self
        pin.isHidden = false
        if !pin.isInPlace || !pin.geometry.touches(screens) { rescue(pin) }
        let surface = environment.makeSurface(pin)
        pins.append(pin)
        surfaces[pin.id] = surface
        surface.reflect()
        // WHY: The user may be typing in the app below. A new pin gets the keyboard when it is clicked, not before.
        surface.present(takingKeys: false)
        report()
    }

    func pinClipboard(at point: CGPoint) async -> Bool {
        let change = services.pasteboard.changeCount
        guard loadingChange != change else { return true }
        // WHY: Closing by mistake must be undone by the next press, unless the user copied something new in between.
        if let closed, change == closed.change || change == lastPinnedChange { return reopen() }
        if change == lastPinnedChange, let pin = pins.last(where: { $0.clipboardChange == change }) {
            pin.isHidden = false
            raise(pin)
            surfaces[pin.id]?.present(takingKeys: !pin.passesClicksThrough)
            report()
            return true
        }
        loadingChange = change
        defer { loadingChange = nil }
        let content = await PinClipboard.read(services.pasteboard)
        switch content {
        case .nothing: return reopen()
        case .unreadable:
            environment.warn(UIStrings.text("Couldn’t pin this image", "这张图片贴不上"),
                             UIStrings.text("It’s damaged, or larger than 64 MP or 256 MB.", "文件已损坏，或超过 6400 万像素、256 MB。"), point)
            return true
        case .image(let image): insert(PinModel(item(.image(image), at: point), clipboardChange: change, services: services))
        case .color(let color): insert(PinModel(item(.color(color), at: point), clipboardChange: change, services: services))
        case .text(let text, let styled):
            insert(PinModel(item(.text(text), styled: styled, at: point), styled: styled, clipboardChange: change, services: services))
        }
        lastPinnedChange = change
        return true
    }

    func pin(from board: NSPasteboard, at point: CGPoint, annotating: Bool, isPrivate: Bool) async -> Bool {
        let pin: PinModel
        switch await PinClipboard.read(board) {
        case .nothing, .unreadable: return false
        case .image(let image): pin = PinModel(item(.image(image), at: point), services: services)
        case .color(let color): pin = PinModel(item(.color(color), at: point), services: services)
        case .text(let text, let styled): pin = PinModel(item(.text(text), styled: styled, at: point), styled: styled, services: services)
        }
        pin.isPrivate = isPrivate
        insert(pin)
        if annotating { pin.perform(.annotate) }
        return true
    }

    private func item(_ content: PinnedItem.Content, styled: NSAttributedString? = nil, at point: CGPoint) -> PinnedItem {
        let screen = PinScreen.nearest(to: point, in: environment.screens()), artwork = PinArtwork(content, styled: styled)
        var size = artwork.size()
        // WHY: One image pixel covers one display pixel, so a copied screenshot appears at its real size.
        if !artwork.isCard, let scale = screen?.scale { size = CGSize(width: size.width / scale, height: size.height / scale) }
        var placement = PinnedItem.Placement(center: point)
        if let visible = screen?.visible {
            placement.zoom = max(PinnedItem.Placement.zoomRange.lowerBound,
                                 min(1, visible.width * 0.9 / size.width, visible.height * 0.9 / size.height))
            let half = CGSize(width: size.width * placement.zoom / 2, height: size.height * placement.zoom / 2)
            placement.center = CGPoint(x: min(max(point.x, visible.minX + half.width), visible.maxX - half.width),
                                       y: min(max(point.y, visible.minY + half.height), visible.maxY - half.height))
        }
        let origin = CGPoint(x: placement.center.x - size.width / 2, y: placement.center.y - size.height / 2)
        return PinnedItem(content: content, document: AnnotationDocument(viewport: CGRect(origin: origin, size: size)), placement: placement)
    }

    private func reopen() -> Bool {
        guard let pin = closed?.pin else { return false }
        closed = nil
        insert(pin)
        return true
    }

    func close(_ pin: PinModel, keeping: Bool) {
        guard let index = pins.firstIndex(where: { $0 === pin }) else { return }
        pin.endEditing()
        pin.stopReading()
        pin.words.cancelReading()
        pin.words.clear()
        pins.remove(at: index)
        surfaces.removeValue(forKey: pin.id)?.dismiss()
        // WHY: Reopening asks for no unlock, so a closed private pin is gone and has to be pinned again.
        if keeping, !pin.isPrivate { closed = (pin, services.pasteboard.changeCount) }
        report()
    }

    func closeAll() {
        for pin in pins { close(pin, keeping: false) }
        closed = nil
        lastPinnedChange = nil
    }

    func toggleVisibility() {
        guard !pins.isEmpty else { return }
        let hides = !areHidden
        if hides { commitEditing() }
        for pin in pins {
            pin.isHidden = hides
            if hides { surfaces[pin.id]?.conceal() } else { surfaces[pin.id]?.present(takingKeys: false) }
        }
        report()
    }

    func raise(_ pin: PinModel) {
        guard let index = pins.firstIndex(where: { $0 === pin }), index != pins.count - 1 else { return }
        pins.append(pins.remove(at: index))
    }

    func pinChanged(_ pin: PinModel) {
        surfaces[pin.id]?.reflect()
        report()
    }

    func commitEditing() { pins.forEach { $0.endEditing() } }

    func refresh() {
        for pin in pins {
            pin.forgetCardPixels()
            surfaces[pin.id]?.reflect()
        }
        closed?.pin.forgetCardPixels()
        report()
    }

    func toggleClickThrough(at point: CGPoint) {
        // WHY: A click-through window receives no events, so the pin under the pointer is found by its frame.
        let under = pins.filter { !$0.isHidden && $0.geometry.frame.contains(point) }
        guard let pin = under.last(where: \.needsRaisedLevel) ?? under.last else { return makeAllClickable() }
        setClickThrough(!pin.passesClicksThrough, for: pin)
    }

    func setClickThrough(_ passes: Bool, for pin: PinModel) {
        guard !passes || !pin.isEditing else { return }
        pin.change { $0.placement.passesClicksThrough = passes }
    }

    var screens: [PinScreen] { environment.screens() }

    func scale(for pin: PinModel) -> CGFloat {
        // WHY: A pin straddling a 2x and a 1x display carries 0.5 pt edges from the 2x side even when its center lies on 1x.
        let touched = screens.filter {
            let shown = $0.frame.intersection(pin.geometry.frame)
            return shown.width > 0 && shown.height > 0
        }.map(\.scale).max()
        return max(touched ?? PinScreen.nearest(to: pin.geometry.placement.center, in: screens)?.scale ?? 1, 1)
    }

    func otherFrames(excluding pin: PinModel) -> [CGRect] {
        pins.filter { $0 !== pin && !$0.isHidden && surfaces[$0.id]?.windowID != nil }.map(\.geometry.frame)
    }

    func makeAllClickable() { pins.forEach { setClickThrough(false, for: $0) } }

    @objc private func screensChanged() { rescuePins() }
    @objc private func spaceChanged() { report() }

    func rescuePins() {
        for pin in pins {
            rescue(pin)
            // WHY: A pin that stays put may still need another level or pixel size on the changed display.
            surfaces[pin.id]?.reflect()
        }
    }

    private func rescue(_ pin: PinModel) {
        guard let shift = pin.geometry.rescue(in: screens, reachableIn: pin.isInPlace ? \.frame : \.visible) else { return }
        pin.change { $0.move(dx: shift.dx, dy: shift.dy) }
    }

    #if DEBUG
    // WHY: The preview harness shows the window itself, so the pin is on the board but not yet on screen.
    func showPreview(_ item: PinnedItem, prepare: (PinModel) -> Void) -> NSWindow? {
        let pin = PinModel(item, services: services)
        pin.host = self
        prepare(pin)
        guard let panel = environment.makeSurface(pin) as? PinPanel else { return nil }
        pins.append(pin)
        surfaces[pin.id] = panel
        panel.preparePreview(isActive: !pin.passesClicksThrough)
        return panel
    }
    #endif
}
