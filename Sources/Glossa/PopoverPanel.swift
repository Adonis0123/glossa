import AppKit
import SwiftUI

final class FloatingPanel: NSPanel {
    var onCancel: (() -> Void)?
    var onCopyTranslation: (() -> Bool)?
    var onTextSize: ((Int) -> Bool)?
    var onSpeechShortcut: ((Bool) -> Bool)?
    var onSpeechRateToggle: (() -> Bool)?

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
        if isKeyWindow, event.type == .keyDown, (firstResponder as? NSTextView)?.hasMarkedText() != true,
           let key = event.charactersIgnoringModifiers {
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if key.lowercased() == "l" {
                if flags == .command, onSpeechShortcut?(false) == true { return true }
                if flags == [.command, .shift], onSpeechShortcut?(true) == true { return true }
                if flags == [.command, .option], onSpeechRateToggle?() == true { return true }
            }
            if flags == .command || (flags == [.command, .shift] && key == "+") {
                switch key {
                case "+", "=": if onTextSize?(10) == true { return true }
                case "-": if onTextSize?(-10) == true { return true }
                case "0": if onTextSize?(0) == true { return true }
                default: break
                }
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

enum PopoverDismissal: Equatable {
    case ignore
    case outside
    case escape
    case close
    case swallowRepeat

    // WHY: Global events belong to another app. Its window numbers are irrelevant and its keys must pass through.
    static func decide(_ event: NSEvent, panelWindow: Int?, isCovered: Bool = false) -> Self {
        switch event.type {
        case .keyDown:
            if let panelWindow, event.windowNumber != panelWindow { return .ignore }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if panelWindow != nil, flags == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
                return event.isARepeat ? .swallowRepeat : .close
            }
            guard event.keyCode == 53, flags.isEmpty else { return .ignore }
            if event.isARepeat { return panelWindow == nil ? .ignore : .swallowRepeat }
            return panelWindow == nil ? .outside : .escape
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            // WHY: A press on the snip overlay chooses part of the frozen screen. The lookup below must still be there afterwards.
            return event.windowNumber == panelWindow || isCovered ? .ignore : .outside
        default:
            return .ignore
        }
    }
}

@MainActor
final class PopoverPresenter {
    private let controller: TranslationController
    private let actions: PopoverActions
    private let isCovered: @MainActor () -> Bool
    private var panel: FloatingPanel?
    private var anchor: CGPoint = .zero
    private var monitors: [Any] = []
    private var activationObserver: NSObjectProtocol?
    private var resizeObserver: NSObjectProtocol?
    private var hosting: NSHostingController<PopoverView>?
    private var lastTopLeft: CGPoint?
    // WHY: Content changes must respect a manual placement until the next lookup.
    private var movedByUser = false
    private var isPlacing = false
    private var moveObserver: NSObjectProtocol?

    init(controller: TranslationController, actions: PopoverActions, isCovered: @escaping @MainActor () -> Bool = { false }) {
        self.controller = controller
        self.actions = actions
        self.isCovered = isCovered
    }

    var isShown: Bool { panel?.isVisible ?? false }
    var windowID: CGWindowID? {
        guard let panel, panel.isVisible, panel.windowNumber > 0 else { return nil }
        return CGWindowID(panel.windowNumber)
    }

    // WHY: Warming up a hidden panel must not install monitors or request focus.
    func prepare() {
        if panel == nil { panel = makePanel() }
    }

    /// `point` is global, origin top-left of the main display.
    func show(at point: CGPoint) {
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        let position = PopoverPlacement.appKitPoint(fromTopLeft: point, mainScreenHeight: mainHeight)
        if let panel, panel.isVisible, controller.isPinned || controller.draft != nil || (!movedByUser && anchor == position) {
            if controller.draft != nil, panel.canBecomeKey { panel.makeKey() }
            return
        }
        anchor = position
        movedByUser = false
        fit(to: anchorScreen)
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

    func showAgain() {
        guard let panel, !panel.isVisible, controller.model.isVisible else { return }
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
        panel.onTextSize = { [weak self] amount in
            guard let controller = self?.controller, controller.displayed.source != nil || controller.draft != nil else { return false }
            controller.textSize = amount == 0 ? .automatic : controller.textSize.stepped(by: amount)
            return true
        }
        panel.onCopyTranslation = { [weak self] in
            guard let controller = self?.controller, !controller.isEditing else { return false }
            let model = controller.displayed
            guard let text = model.preview ?? (model.phase == .done ? model.translation : nil), !text.isEmpty else { return false }
            controller.resultFeedback.record(TextClipboard.write(text))
            return true
        }
        panel.onSpeechShortcut = { [weak self] translationSide in
            self?.controller.handleSpeechShortcut(translationSide: translationSide) == true
        }
        panel.onSpeechRateToggle = { [weak self] in
            guard let controller = self?.controller else { return false }
            controller.toggleSpeechRate()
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
                self.fit(to: panel.screen)
            }
        }
        return panel
    }

    private func panelDidResize() {
        guard let panel else { return }
        if PopoverSize.shared.isResizing || PopoverSize.input.isResizing || movedByUser, let top = lastTopLeft {
            isPlacing = true
            defer { isPlacing = false }
            var origin = NSPoint(x: top.x, y: top.y - panel.frame.height)
            if let screen = panel.screen ?? anchorScreen {
                let bounds = screen.visibleFrame
                origin.x = max(bounds.minX, min(origin.x, bounds.maxX - panel.frame.width))
                origin.y = max(bounds.minY, min(origin.y, bounds.maxY - panel.frame.height))
            }
            panel.setFrameOrigin(origin)
            return
        }
        reposition()
    }

    private var anchorScreen: NSScreen? {
        NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func fit(to screen: NSScreen?) {
        guard let size = screen?.visibleFrame.size else { return }
        for layout in [PopoverSize.shared, .input] where layout.visibleSize != size {
            layout.visibleSize = size
        }
    }

    private func reposition() {
        guard let panel else { return }
        let size = panel.frame.size
        isPlacing = true
        defer {
            isPlacing = false
            lastTopLeft = CGPoint(x: panel.frame.minX, y: panel.frame.maxY)
        }
        guard let visible = anchorScreen?.visibleFrame else { return }
        let origin = PopoverPlacement.origin(for: size, pointer: anchor, visibleFrame: visible)
        if panel.frame.origin != origin {
            panel.setFrameOrigin(origin)
        }
    }

    private func installMonitors() {
        guard activationObserver == nil, let panel else { return }
        let number = panel.windowNumber
        let events: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] event in
            guard PopoverDismissal.decide(event, panelWindow: nil) == .outside else { return }
            MainActor.assumeIsolated { self?.dismissIfTransient() }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] event in
            let swallow = MainActor.assumeIsolated {
                guard let self else { return false }
                return self.handleLocal(PopoverDismissal.decide(event, panelWindow: number, isCovered: self.isCovered()))
            }
            return swallow ? nil : event
        }) {
            monitors.append(local)
        }
        // WHY: A lookup doesn't activate Glossa, so switching apps with Command-Tab need not resign our window.
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app != .current else { return }
            MainActor.assumeIsolated { self?.dismissIfTransient() }
        }
    }

    private func dismissIfTransient() {
        if isShown, !controller.keepsPopoverOpen { controller.close() }
    }

    private func handleLocal(_ decision: PopoverDismissal) -> Bool {
        guard let panel, panel.isVisible else { return false }
        switch decision {
        case .ignore: return false
        case .outside:
            dismissIfTransient()
            return false
        case .escape:
            if (panel.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
            controller.escape()
        case .close: controller.close()
        case .swallowRepeat: break
        }
        return true
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
    }
}
