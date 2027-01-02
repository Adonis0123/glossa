import AppKit
import GlossaCapture
import GlossaCore
import SwiftUI

final class ClipPanelWindow: NSPanel, PreviewCapturable, ContentPanel {
    var onKey: ((NSEvent) -> Bool)?
    weak var field: ClipPanelTextField?
    let edges = ClipPanelEdges()

    init(content: NSViewController) {
        super.init(contentRect: NSRect(origin: .zero, size: ClipLayout.smallestPanel),
                   styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .popUpMenu
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let holder = NSViewController()
        holder.view = NSView(frame: NSRect(origin: .zero, size: ClipLayout.smallestPanel))
        holder.addChild(content)
        // WHY: Above everything else, so no row, text or button can take the edge away.
        for view in [content.view, edges] {
            view.frame = holder.view.bounds
            view.autoresizingMask = [.width, .height]
            holder.view.addSubview(view)
        }
        contentViewController = holder
    }

    // WHY: Key but never main or active. The app behind stays in front, so Return pastes there.
    override var canBecomeKey: Bool { !ignoresMouseEvents }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKey?(event) == true { return }
        // WHY: AppKit hands focus to the window when the selected text beside the list goes away, and letters still search.
        if event.type == .keyDown, firstResponder === self, field?.window === self { returnToField() }
        // WHY: A page without a text field has no use for letters, and AppKit would beep at each one.
        if event.type == .keyDown, firstResponder === self { return }
        // WHY: Letters always search, also right after text beside the list was selected with the mouse.
        if event.type == .keyDown, firstResponder is ClipReadingTextView { returnToField() }
        if event.type == .leftMouseDown, !isKeyWindow { makeKey() }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isKeyWindow else { return super.performKeyEquivalent(with: event) }
        return onKey?(event) == true || edit(event) || super.performKeyEquivalent(with: event)
    }

    func returnToField() { field?.takeFocus(atEnd: true) }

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
final class ClipPanel: NSObject {
    private let layout = ClipLayout.shared
    let model: ClipPanelModel
    // WHY: The panel only words itself after these. It never changes them.
    var preferences: () -> ClipboardPreferences {
        get { model.preferences }
        set { model.preferences = newValue }
    }
    private(set) var window: ClipPanelWindow?
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var screens: NSObjectProtocol?
    // WHY: A preview ends with its panel.
    var hidden: () -> Void = {}

    init(store: any ClipStoring, status: ClipStatus, actions: ClipPanelActions) {
        model = ClipPanelModel(store: store, status: status, actions: actions)
        super.init()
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
        window.edges.resized = { [weak self] old, new in
            self?.layout.remember(new, insteadOf: old, as: .panelWidth, .panelHeight)
            self?.window?.invalidateShadow()
        }
        self.window = window
        model.resetLayout = { [weak self] in
            self?.layout.reset(ClipLayout.Part.panel)
            if let window = self?.window { self?.place(window) }
        }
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
        screens.map(NotificationCenter.default.removeObserver)
        screens = nil
        guard isShown else { return }
        window?.orderOut(nil)
        model.end()
        hidden()
    }

    func handle(_ event: NSEvent) -> Bool {
        let editor = window?.firstResponder as? NSTextView
        guard let command = ClipPanelKeystroke(event).command(isComposing: editor?.hasMarkedText() == true, zooms: model.scale != nil) else { return model.isUnlocking }
        let selection = editor?.selectedRange() ?? NSRange()
        if command == .copy, selection.length > 0, let editor {
            guard let editor = editor as? ClipReadingTextView else { return false }
            editor.copy(nil)
            return true
        }
        if command == .complete {
            // WHY: Right Arrow still moves through a title. It takes the suggestion only where it has nowhere left to go.
            let isAtEnd = editor.map { NSMaxRange(selection) == $0.string.utf16.count } ?? false
            return isAtEnd && model.acceptSuggestion()
        }
        return model.perform(command)
    }

    static func frame(of size: CGSize, on screen: NSRect, visible: NSRect) -> NSRect {
        let top = min(screen.maxY - screen.height * 0.18, visible.maxY)
        // WHY: Centred on the whole screen, a wide panel would reach under a Dock at the side.
        let x = min(max(visible.minX, (screen.midX - size.width / 2).rounded()), visible.maxX - size.width)
        return NSRect(x: x, y: max(visible.minY, (top - size.height).rounded()), width: size.width, height: size.height)
    }

    // WHY: Opens in the same place on the screen in use every time. Where it was dragged to holds until it closes, so it can never be lost off a screen.
    private func place(_ window: NSWindow) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        window.setFrame(Self.frame(of: layout.panel(fitting: screen.visibleFrame.size), on: screen.frame, visible: screen.visibleFrame), display: true)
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
        screens = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self, weak window] _ in
            MainActor.assumeIsolated { if let window { self?.place(window) } }
        }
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
