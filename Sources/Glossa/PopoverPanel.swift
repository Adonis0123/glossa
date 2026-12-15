import AppKit
import SwiftUI

final class FloatingPanel: NSPanel {
    var onCancel: (() -> Void)?
    var onCopyTranslation: (() -> Bool)?

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            // WHY: AppKit resize edges can drift on a borderless panel and lack cursors while inactive. SwiftUI owns the edges.
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .popUpMenu
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    }

    // WHY: A staged preview remains visible to AppKit. Reopening it must not take keyboard input.
    override var canBecomeKey: Bool { !ignoresMouseEvents }
    override var canBecomeMain: Bool { false }

    // WHY: Making the panel key lets SwiftUI see the first edge drag without activating Glossa.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !isKeyWindow { makeKey() }
        super.sendEvent(event)
    }

    // WHY: The selected range takes precedence over the shortcut for the whole translation.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isKeyWindow, (firstResponder as? ReadOnlyTextView)?.handleTextCommand(event) == true { return true }
        if isKeyWindow, (firstResponder as? DraftTextView)?.handleTextCommand(event) == true { return true }
        if isKeyWindow, event.type == .keyDown, event.charactersIgnoringModifiers == "c",
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           (firstResponder as? NSTextView)?.isEditable != true,
           ((firstResponder as? NSTextView)?.selectedRange().length ?? 0) == 0,
           onCopyTranslation?() == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

// WHY: AppKit raises an exception if keyCode is read from a mouse event.
struct PopoverInput: Equatable {
    var type: NSEvent.EventType
    var keyCode: UInt16?
    var windowNumber: Int

    init(type: NSEvent.EventType, keyCode: UInt16?, windowNumber: Int) {
        self.type = type
        self.keyCode = keyCode
        self.windowNumber = windowNumber
    }

    init(_ event: NSEvent) {
        let type = event.type
        let isKey = type == .keyDown || type == .keyUp
        self.init(type: type, keyCode: isKey ? event.keyCode : nil, windowNumber: event.windowNumber)
    }
}

enum PopoverDismissal: Equatable {
    case ignore
    case close
    case closeAndSwallow

    static let escapeKeyCode: UInt16 = 53

    static func decide(_ input: PopoverInput, panelWindow: Int?, isLocal: Bool) -> PopoverDismissal {
        switch input.type {
        case .keyDown:
            guard input.keyCode == escapeKeyCode else { return .ignore }
            return isLocal ? .closeAndSwallow : .close
        case .leftMouseDown, .rightMouseDown:
            if isLocal, input.windowNumber == panelWindow { return .ignore }
            return .close
        default:
            return .ignore
        }
    }
}

@MainActor
final class PopoverPresenter {
    private let controller: TranslationController
    private let actions: PopoverActions
    private var panel: FloatingPanel?
    private var anchor: CGPoint = .zero
    private var monitors: [Any] = []
    private var resizeObserver: NSObjectProtocol?
    private var hosting: NSHostingController<PopoverView>?
    private var lastTopLeft: CGPoint?
    // WHY: Content changes must respect a manual placement until the next lookup.
    private var movedByUser = false
    private var isPlacing = false
    private var moveObserver: NSObjectProtocol?

    init(controller: TranslationController, actions: PopoverActions) {
        self.controller = controller
        self.actions = actions
    }

    var isShown: Bool { panel?.isVisible ?? false }

    // WHY: Warming up a hidden panel must not install monitors or request focus.
    func prepare() {
        if panel == nil { panel = makePanel() }
    }

    /// `point` is global, origin top-left of the main display.
    func show(at point: CGPoint) {
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        let position = PopoverPlacement.appKitPoint(fromTopLeft: point, mainScreenHeight: mainHeight)
        if let panel, panel.isVisible, !movedByUser, anchor == position {
            if controller.draft != nil, panel.canBecomeKey { panel.makeKey() }
            return
        }
        anchor = position
        movedByUser = false
        let panel = panel ?? makePanel()
        self.panel = panel
        reposition()
        #if DEBUG
        if PreviewSnapshots.stage(panel) { return }
        #endif
        panel.orderFrontRegardless()
        if controller.draft != nil { panel.makeKey() }
        installMonitors()
    }

    func hide() {
        removeMonitors()
        panel?.orderOut(nil)
    }

    #if DEBUG
    func invalidate() {
        removeMonitors()
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        if let moveObserver { NotificationCenter.default.removeObserver(moveObserver) }
        resizeObserver = nil
        moveObserver = nil
        panel?.orderOut(nil)
        panel?.close()
        panel?.contentViewController = nil
        panel = nil
        hosting = nil
    }
    #endif

    private func makePanel() -> FloatingPanel {
        let panel = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: PopoverView.width, height: 160))
        let hosting = NSHostingController(rootView: PopoverView(controller: controller, actions: actions, size: .shared))
        hosting.sizingOptions = [.preferredContentSize]
        self.hosting = hosting
        panel.contentViewController = hosting
        panel.onCancel = { [weak self] in self?.controller.escape() }
        panel.onCopyTranslation = { [weak self] in
            guard let controller = self?.controller, !controller.isEditing else { return false }
            let model = controller.displayed
            guard let text = model.preview ?? (model.phase == .done ? model.translation : nil), !text.isEmpty else { return false }
            controller.resultFeedback.record(TextClipboard.write(text))
            return true
        }
        resizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.panelDidResize() }
        }
        moveObserver = NotificationCenter.default.addObserver(
            // WHY: Delivered synchronously (queue nil) so Glossa's own placement is still flagged by `isPlacing`.
            forName: NSWindow.didMoveNotification, object: panel, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isPlacing, let panel = self.panel else { return }
                self.movedByUser = true
                self.lastTopLeft = CGPoint(x: panel.frame.minX, y: panel.frame.maxY)
            }
        }
        return panel
    }

    private func panelDidResize() {
        guard let panel else { return }
        if PopoverSize.shared.isResizing || PopoverSize.input.isResizing || movedByUser, let top = lastTopLeft {
            isPlacing = true
            defer { isPlacing = false }
            panel.setFrameOrigin(NSPoint(x: top.x, y: top.y - panel.frame.height))
            return
        }
        reposition()
    }

    private func reposition() {
        guard let panel else { return }
        let size = panel.frame.size
        isPlacing = true
        defer {
            isPlacing = false
            lastTopLeft = CGPoint(x: panel.frame.minX, y: panel.frame.maxY)
        }
        let screen = NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        let origin = PopoverPlacement.origin(for: size, pointer: anchor, visibleFrame: visible)
        if panel.frame.origin != origin {
            panel.setFrameOrigin(origin)
        }
    }

    private func installMonitors() {
        guard monitors.isEmpty else { return }
        // WHY: Escape can go to another app while the panel is visible.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            let input = PopoverInput(event)
            MainActor.assumeIsolated { self?.apply(PopoverDismissal.decide(input, panelWindow: nil, isLocal: false), escape: input.keyCode == PopoverDismissal.escapeKeyCode) }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            let input = PopoverInput(event)
            let swallow = MainActor.assumeIsolated {
                guard let self else { return false }
                if input.keyCode == PopoverDismissal.escapeKeyCode,
                   let editor = self.panel?.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
                let dismissal = PopoverDismissal.decide(input, panelWindow: self.panel?.windowNumber, isLocal: true)
                self.apply(dismissal, escape: input.keyCode == PopoverDismissal.escapeKeyCode)
                return dismissal == .closeAndSwallow
            }
            return swallow ? nil : event
        }) {
            monitors.append(local)
        }
    }

    private func apply(_ dismissal: PopoverDismissal, escape: Bool) {
        guard isShown, dismissal != .ignore else { return }
        if escape { controller.escape() }
        else if !controller.isPinned { controller.close() }
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }
}
