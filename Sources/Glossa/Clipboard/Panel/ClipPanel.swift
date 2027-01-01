import AppKit
import GlossaCapture
import GlossaCore
import SwiftUI

final class ClipPanelWindow: NSPanel, PreviewCapturable, ContentPanel {
    var onKey: ((NSEvent) -> Bool)?

    init(content: NSViewController) {
        super.init(contentRect: NSRect(origin: .zero, size: ClipPanelStyle.size),
                   styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .popUpMenu
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        contentViewController = content
        setContentSize(ClipPanelStyle.size)
    }

    // WHY: Key but never main or active. The app behind stays in front, so Return pastes there.
    override var canBecomeKey: Bool { !ignoresMouseEvents }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKey?(event) == true { return }
        // WHY: A page without a text field has no use for letters, and AppKit would beep at each one.
        if event.type == .keyDown, firstResponder === self { return }
        if event.type == .leftMouseDown, !isKeyWindow { makeKey() }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isKeyWindow else { return super.performKeyEquivalent(with: event) }
        return onKey?(event) == true || edit(event) || super.performKeyEquivalent(with: event)
    }

    // WHY: Glossa is not the active app here, so its Edit menu does not serve the text fields.
    private func edit(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, let editor = firstResponder as? NSTextView, !editor.hasMarkedText() else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch (event.charactersIgnoringModifiers?.lowercased(), flags) {
        case ("a", .command): editor.selectAll(nil)
        case ("c", .command): editor.copy(nil)
        case ("x", .command) where editor.isEditable: editor.cut(nil)
        case ("v", .command) where editor.isEditable: editor.pasteAsPlainText(nil)
        case ("z", .command): editor.undoManager?.undo()
        case ("z", [.command, .shift]): editor.undoManager?.redo()
        default: return false
        }
        return true
    }
}

@MainActor
final class ClipPanel {
    let model: ClipPanelModel
    // WHY: The panel only words itself after these. It never changes them.
    var preferences: () -> ClipboardPreferences {
        get { model.preferences }
        set { model.preferences = newValue }
    }
    private(set) var window: ClipPanelWindow?
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []

    init(store: any ClipStoring, status: ClipStatus, actions: ClipPanelActions) {
        model = ClipPanelModel(store: store, status: status, actions: actions)
        model.close = { [weak self] in self?.hide() }
        model.takeKeyboard = { [weak self] in if self?.isShown == true { self?.window?.makeKey() } }
    }

    var isShown: Bool { window?.isVisible ?? false }

    // WHY: Built and filled ahead of time, so the shortcut only has to order a window in.
    func prepare() {
        model.listen()
        guard window == nil else { return }
        let hosting = NSHostingController(rootView: ClipPanelView(model: model))
        hosting.sizingOptions = []
        let window = ClipPanelWindow(content: hosting)
        window.onKey = { [weak self] in self?.handle($0) == true }
        self.window = window
    }

    func show() {
        prepare()
        guard let window, !window.isVisible else { return }
        model.begin()
        place(window)
        #if DEBUG
        if PreviewSnapshots.stage(window) { return }
        #endif
        window.orderFrontRegardless()
        window.makeKey()
        watch(window)
    }

    func hide() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers = []
        guard isShown else { return }
        window?.orderOut(nil)
        model.end()
    }

    func handle(_ event: NSEvent) -> Bool {
        let editor = window?.firstResponder as? NSTextView
        guard let command = ClipPanelKeystroke(event).command(isComposing: editor?.hasMarkedText() == true) else { return model.isUnlocking }
        let selection = editor?.selectedRange() ?? NSRange()
        if command == .copy, selection.length > 0, let editor {
            guard let clip = model.preview?.clip, model.isPrivate(clip) else { return false }
            // WHY: AppKit's own copy would put a passport number into the history a second time, unmasked.
            model.actions.copyText((editor.string as NSString).substring(with: selection))
            return true
        }
        if command == .complete {
            // WHY: Right Arrow still moves through a title. It takes the suggestion only where it has nowhere left to go.
            let isAtEnd = editor.map { NSMaxRange(selection) == $0.string.utf16.count } ?? false
            return isAtEnd && model.acceptSuggestion()
        }
        return model.perform(command)
    }

    static func frame(on screen: NSRect, visible: NSRect) -> NSRect {
        let size = ClipPanelStyle.size
        let top = min(screen.maxY - screen.height * 0.18, visible.maxY)
        return NSRect(x: (screen.midX - size.width / 2).rounded(), y: max(visible.minY, (top - size.height).rounded()), width: size.width, height: size.height)
    }

    private func place(_ window: NSWindow) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        window.setFrame(Self.frame(on: screen.frame, visible: screen.visibleFrame), display: true)
    }

    private func watch(_ window: NSWindow) {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }) { monitors.append(monitor) }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self, weak window] event in
            // WHY: Choosing an area on the frozen screen is not a click away from the panel.
            MainActor.assumeIsolated { if event.window !== window, event.window.map({ $0.level < .screenSaver }) ?? true { self?.dismiss() } }
            return event
        }) { monitors.append(monitor) }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app != .current else { return }
            MainActor.assumeIsolated { self?.dismiss() }
        })
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.hide() } })
        }
    }

    // WHY: The Touch ID prompt belongs to another process. Clicking in it is not a click away from the panel.
    private func dismiss() { if !model.isUnlocking { hide() } }
}
