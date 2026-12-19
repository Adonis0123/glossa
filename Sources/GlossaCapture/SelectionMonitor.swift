import AppKit
import GlossaCore

@MainActor
public final class SelectionMonitor {
    public var isPointInsideOverlay: ((CGPoint) -> Bool)?
    public var onSelectionGesture: ((CGPoint) -> Void)?
    public var onDismiss: (() -> Void)?

    private var gesture = SelectionFloatGesture()
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var appObserver: NSObjectProtocol?

    public init() {}

    public var isRunning: Bool { globalMonitor != nil }

    public func start() {
        guard globalMonitor == nil else { return }
        gesture.reset()

        let globalMask: NSEvent.EventTypeMask = [
            .leftMouseDown, .leftMouseDragged, .leftMouseUp,
            .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown,
        ]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: globalMask) { [weak self] event in
            MainActor.assumeIsolated { self?.handleGlobal(event) }
        }

        let localMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: localMask) { [weak self] event in
            self?.handleLocal(event)
            return event
        }

        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.gesture.reset()
                self?.onDismiss?()
            }
        }
    }

    public func stop() {
        gesture.reset()
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor); self.globalMonitor = nil }
        if let localMonitor { NSEvent.removeMonitor(localMonitor); self.localMonitor = nil }
        if let appObserver { NSWorkspace.shared.notificationCenter.removeObserver(appObserver); self.appObserver = nil }
    }

    private func handleGlobal(_ event: NSEvent) {
        let point = NSEvent.mouseLocation
        let disqualifying = !event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        switch event.type {
        case .leftMouseDown:
            if isPointInsideOverlay?(point) == true { return }
            onDismiss?()
            gesture.mouseDown(at: point, timestamp: event.timestamp, hasDisqualifyingModifiers: disqualifying)
        case .leftMouseDragged:
            gesture.mouseDragged(to: point, hasDisqualifyingModifiers: disqualifying)
        case .leftMouseUp:
            if isPointInsideOverlay?(point) == true { gesture.reset(); return }
            let triggered = gesture.mouseUp(
                at: point,
                timestamp: event.timestamp,
                clickCount: event.clickCount,
                doubleClickInterval: NSEvent.doubleClickInterval,
                hasDisqualifyingModifiers: disqualifying
            )
            if triggered { onSelectionGesture?(point) }
        case .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown:
            gesture.reset()
            onDismiss?()
        default:
            break
        }
    }

    private func handleLocal(_ event: NSEvent) {
        let point = NSEvent.mouseLocation
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if isPointInsideOverlay?(point) == true { return }
            gesture.reset()
            onDismiss?()
        case .keyDown:
            gesture.reset()
            onDismiss?()
        default:
            break
        }
    }
}
