import AppKit
import GlossaCore

// WHY: The pin reads the pointer and keys through this, so a test can hold Option over a pin without touching the user's mouse.
@MainActor
struct PinInput {
    var pointer: @MainActor () -> CGPoint
    var flags: @MainActor () -> NSEvent.ModifierFlags
    // WHY: Pins overlap, and only the one the pointer really touches may answer.
    var isOnTop: @MainActor (NSWindow) -> Bool
    var warp: @MainActor (CGPoint) -> Void

    static let live = PinInput(
        pointer: { PopoverPlacement.topLeftPoint(fromAppKit: NSEvent.mouseLocation, mainScreenHeight: PinScreen.mainHeight) },
        flags: { NSEvent.modifierFlags },
        isOnTop: { NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == $0.windowNumber },
        warp: {
            CGWarpMouseCursorPosition($0)
            // WHY: After a warp the system ignores the mouse for a quarter of a second. This ends that at once.
            CGAssociateMouseAndMouseCursorPosition(1)
        }
    )
}

// WHY: Shift also straightens, snaps and types capitals. Only a press that did nothing else switches the format, and it does so on release.
struct LoneShift {
    private var isDown = false, isAlone = false

    init(_ flags: NSEvent.ModifierFlags = []) { isDown = flags.contains(.shift) }

    mutating func change(_ flags: NSEvent.ModifierFlags) -> Bool {
        let down = flags.contains(.shift), isPlain = flags.isDisjoint(with: [.command, .control])
        defer { isDown = down }
        if down { isAlone = isPlain && (isAlone || !isDown); return false }
        defer { isAlone = false }
        return isDown && isAlone && isPlain
    }

    mutating func interrupt() { isAlone = false }
}

// WHY: A separate window, because a loupe inside a small pin would be cut off at its edge.
final class PinLensPanel: NSPanel {
    // WHY: Someone who wants HEX wants it on every pin.
    static var format = ColorFormat.rgb

    private let loupe = SharedLoupeView()
    private(set) var isShown = false
    var sample: PixelSample? { isShown ? loupe.sample : nil }
    var colorText: String? { isShown ? loupe.colorText : nil }

    init() {
        super.init(contentRect: CGRect(origin: .zero, size: SharedLoupeView.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .popUpMenu
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        contentView = loupe
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(_ image: CGImage, geometry: PinGeometry, at point: CGPoint, over pin: NSWindow) {
        guard let pixel = geometry.pixel(at: point, in: CGSize(width: image.width, height: image.height)) else { return hide() }
        isShown = true
        loupe.show(LoupeContent(image: image, x: pixel.x, y: pixel.y, format: Self.format, orientation: geometry.orientation))
        let screen = PinScreen.nearest(to: point, in: PinScreen.current())
        let place = CGRect(origin: loupe.follow(point, in: screen?.frame ?? .infinite, scale: screen?.scale ?? 2), size: SharedLoupeView.size)
        let origin = PopoverPlacement.topLeftRect(fromAppKit: place, mainScreenHeight: PinScreen.mainHeight).origin
        if frame.origin != origin { setFrameOrigin(origin) }
        // WHY: A loupe without its pin on screen would float over something else.
        if pin.isVisible, !isVisible { orderFrontRegardless() }
    }

    func hide() {
        isShown = false
        orderOut(nil)
    }
}
