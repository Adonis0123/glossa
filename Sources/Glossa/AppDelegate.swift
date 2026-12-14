import AppKit
import GlossaCore
import SwiftUI

@MainActor
private final class UpdateIndicator: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let environment: AppEnvironment
    private let store: SettingsStore
    private let updater = Updater()
    private let updateItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let updateDot = UpdateIndicator(frame: .zero)
    private let controller: TranslationController
    private let settingsNavigation = SettingsNavigation()
    private let onboardingRequest = OnboardingRequest()
    private var statusItem: NSStatusItem?
    private var presenter: PopoverPresenter?
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private(set) var imageWindow: ImageWindowController?
    private let pasteboard: NSPasteboard
    private(set) lazy var workspace = ImageWorkspace(environment: environment, store: store, pasteboard: pasteboard)
    private(set) lazy var imageCapture = ImageCaptureFlow(
        environment: environment,
        pasteboard: pasteboard,
        actions: .init(
            showOnboarding: { [weak self] in self?.showOnboarding() },
            deliver: { [weak self] image, origin, purpose in self?.showImageWindow(image, origin: origin, purpose: purpose) },
            showFailure: { [weak self] request in self?.showImageFailure(request) }
        )
    )

    init(environment: AppEnvironment, store: SettingsStore = SettingsStore(), pasteboard: NSPasteboard = .general) {
        self.environment = environment
        self.store = store
        self.pasteboard = pasteboard
        controller = TranslationController(environment: environment, store: store)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Theme.current = store.colorTheme
        store.onThemeChange = { [weak self] in self?.setColorTheme($0) }
        InterfaceLocale.shared.language = store.interfaceLanguage
        store.onResetRecognition = { [recognition = environment.hoverRecognition] in recognition?.reset(enabled: $0) }
        store.onLanguageChange = { [weak self] in self?.setInterfaceLanguage($0) }
        if LaunchContext.needsInstallation {
            #if DEBUG
            if PreviewSnapshots.isRendering {
                runDebugScene()
                PreviewSnapshots.scheduleIfRequested()
                return
            }
            #endif
            showOnboarding()
            return
        }
        NSApp.mainMenu = MainMenu.make(settingsTarget: self, settingsAction: #selector(showSettingsFromMenu))
        NotificationCenter.default.addObserver(self, selector: #selector(windowClosed(_:)), name: NSWindow.willCloseNotification, object: nil)
        updater.onChange = { [weak self] in self?.refreshUpdateItem() }
        updater.start()
        let presenter = PopoverPresenter(controller: controller, actions: popoverActions)
        self.presenter = presenter
        controller.present = { [weak presenter] point in presenter?.show(at: point) }
        controller.dismiss = { [weak presenter] in presenter?.hide() }

        #if DEBUG
        if !PreviewSnapshots.isRendering { statusItem = makeStatusItem() }
        #else
        statusItem = makeStatusItem()
        #endif
        startTrigger()
        if let recognition = environment.hoverRecognition {
            Task.detached(priority: .background) { await recognition.prepare() }
        }
        let setup = EngineSetup(environment: environment, store: store)
        Task { await setup.refresh() }
        store.onShortcutChange = { [weak self] in self?.startTrigger() }
        store.onChange = { [weak self] old, new in
            if old.triggers != new.triggers { self?.startTrigger() }
        }
        if !store.hasShownOnboarding {
            store.hasShownOnboarding = true
            showOnboarding()
        }
        presenter.prepare()
        #if DEBUG
        runDebugScene()
        PreviewSnapshots.scheduleIfRequested { [weak self] in self?.debugSceneReady ?? false }
        #endif
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        LaunchContext.needsInstallation
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            if LaunchContext.needsInstallation || !store.hasShownOnboarding { showOnboarding() }
            else { showSettingsFromMenu() }
        }
        return true
    }

    // MARK: Trigger

    private var triggerRetry: Timer?
    private var recordingShortcut = false
    private var waitingForTrigger = false
    /// Shown at the top of the status menu while the Trigger Key cannot listen (usually: no Accessibility).
    private let triggerWarning = NSMenuItem(title: UIStrings.Menu.triggerOff, action: nil, keyEquivalent: "")

    /// An event tap can itself cause a permission prompt. Wait for a user-initiated grant.
    func startTrigger(retries: Int = 3) {
        triggerRetry?.invalidate()
        triggerRetry = nil
        environment.trigger.stop()
        let keys = store.listeningKeys
        waitingForTrigger = false
        triggerWarning.isHidden = true
        guard !recordingShortcut, !keys.isEmpty else { return }
        guard environment.permissions.isGranted(.accessibility) else {
            waitingForTrigger = true
            triggerWarning.isHidden = false
            return
        }
        do {
            try environment.trigger.start(keys: keys) { [weak self] action in
                self?.handle(action)
            }
        } catch {
            Diagnostics.log.error("trigger key not listening: \(String(describing: type(of: error)), privacy: .public)")
            waitingForTrigger = true
            triggerWarning.isHidden = false
            // A freshly granted event tap can lag behind AX. Bound the retry window to six seconds.
            guard retries > 0 else { return }
            triggerRetry = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.startTrigger(retries: retries - 1) }
            }
        }
    }

    func restoreShortcutsIfNeeded() {
        if waitingForTrigger, triggerRetry == nil, environment.permissions.isGranted(.accessibility) {
            startTrigger()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) { restoreShortcutsIfNeeded() }

    func handle(_ action: TriggerAction) {
        Diagnostics.log.notice("trigger: \(String(describing: action), privacy: .public)")
        if imageCapture.isBusy {
            if action == .translateImage || action == .selectImageText { imageCapture.cancel() }
            return
        }
        switch action {
        case .enterText(let point):
            controller.enterText(at: point)
        case .translate(let point):
            // While the image window is in front, it decides what the Trigger Key does; it never falls through to Hover Translate.
            if let imageWindow, imageWindow.window?.isKeyWindow == true {
                imageWindow.handleTriggerKey()
                return
            }
            controller.translate(at: point)
        case .selectImageText:
            imageCapture.capture(.selectText)
        case .reopenLastCapture:
            reopenLastCapture()
        case .translateImage:
            // The Image Shortcut always captures a region; clipboard images have their own menu item.
            imageCapture.capture()
        }
    }

    // MARK: Image Translate

    @objc private func translateTextFromMenu() {
        let height = NSScreen.screens.first?.frame.height ?? 0
        controller.enterText(at: PopoverPlacement.topLeftPoint(fromAppKit: NSEvent.mouseLocation, mainScreenHeight: height))
    }

    @objc private func translateSelectionFromMenu() {
        if let imageWindow, imageWindow.window?.isKeyWindow == true {
            imageWindow.handleTriggerKey()
            return
        }
        let height = NSScreen.screens.first?.frame.height ?? 0
        let point = PopoverPlacement.topLeftPoint(fromAppKit: NSEvent.mouseLocation, mainScreenHeight: height)
        controller.translate(at: point, selectionOnly: true)
    }

    @objc private func translateImageFromMenu() {
        imageCapture.capture()
    }

    @objc private func selectImageTextFromMenu() {
        imageCapture.capture(.selectText)
    }

    @objc private func selectClipboardTextFromMenu() {
        imageCapture.open(.clipboard(.selectText))
    }

    @objc private func translateClipboardImageFromMenu() {
        imageCapture.open(.clipboard(.translate))
    }

    @objc private func reopenLastCapture() {
        guard !imageCapture.isBusy else { return }
        guard let document = workspace.lastCapture else {
            let height = NSScreen.screens.first?.frame.height ?? 0
            controller.send(.noCapture)
            controller.present(PopoverPlacement.topLeftPoint(fromAppKit: NSEvent.mouseLocation, mainScreenHeight: height))
            return
        }
        document.reopen()
        show(document)
    }

    @objc private func forgetLastCapture() { workspace.forget() }

    private let reopenItem = NSMenuItem(title: UIStrings.Menu.reopen, action: nil, keyEquivalent: "")
    private let forgetItem = NSMenuItem(title: UIStrings.Menu.forget, action: nil, keyEquivalent: "")

    /// Enabled only while the clipboard holds an image. The status menu turns off `autoenablesItems`,
    /// so `validateMenuItem` is never asked; the state is set here each time the menu opens.
    private let clipboardTextItem = NSMenuItem(title: UIStrings.Menu.selectClipboardText, action: nil, keyEquivalent: "")
    let clipboardImageItem = NSMenuItem(title: UIStrings.Menu.translateClipboardImage, action: nil, keyEquivalent: "")

    func menuNeedsUpdate(_ menu: NSMenu) {
        restoreShortcutsIfNeeded()
        refreshUpdateItem()
        clipboardImageItem.isEnabled = imageCapture.clipboardHasImage
        clipboardTextItem.isEnabled = clipboardImageItem.isEnabled
        if let item = menu.items.first(where: { $0.action == #selector(translateTextFromMenu) }) {
            item.title = UIStrings.Menu.translateText + (store.listeningKeys.input.map { "  " + KeyChordFormatter.string(for: $0) } ?? "")
        }
        if let item = menu.items.first(where: { $0.action == #selector(selectImageTextFromMenu) }) {
            item.title = UIStrings.Menu.selectImageText + (store.listeningKeys.selectText.map { "  " + KeyChordFormatter.string(for: $0) } ?? "")
        }
        if let item = menu.items.first(where: { $0.action == #selector(translateSelectionFromMenu) }) {
            let image = imageWindow.flatMap { $0.window?.isKeyWindow == true ? $0 : nil }
            item.isEnabled = image.map { !$0.translatedPaneHasFocus && $0.translation.hasSelection } ?? true
            item.title = item.isEnabled ? UIStrings.Image.translateSelection : UIStrings.text("Select original text first", "请先选中截图原文")
        }
        reopenItem.isHidden = !store.keepsLastCapture
        reopenItem.title = UIStrings.Menu.reopen + (store.listeningKeys.reopen.map { "  " + KeyChordFormatter.string(for: $0) } ?? "")
        forgetItem.isHidden = workspace.lastCapture == nil
        if let capture = menu.items.first(where: { $0.action == #selector(translateImageFromMenu) }) {
            capture.title = UIStrings.Menu.translateImage + (store.listeningKeys.image.map { "  " + KeyChordFormatter.string(for: $0) } ?? "")
        }
    }

    /// A failed capture shows in the Result Popover by the pointer, so the shortcut never fails silently.
    private func showImageFailure(_ request: ImageRequest) {
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        controller.send(.capturing)
        controller.present(PopoverPlacement.topLeftPoint(fromAppKit: NSEvent.mouseLocation, mainScreenHeight: mainHeight))
        controller.send(.failed(.imageUnavailable(request), generation: controller.model.generation))
    }

    func showImageWindow(_ image: CGImage, origin: ImageOrigin = .sample, purpose: ImagePurpose = .translate) {
        show(workspace.open(image, origin: origin, purpose: purpose))
    }

    private func show(_ translation: ImageTranslation) {
        controller.close()
        if let imageWindow, imageWindow.translation === translation, let panel = imageWindow.window {
            panel.deminiaturize(nil)
            bringToFront(panel)
            return
        }
        let window: ImageWindowController
        if let imageWindow {
            imageWindow.load(translation)
            window = imageWindow
        } else {
            window = ImageWindowController(translation: translation, actions: popoverActions)
            window.pasteboard = pasteboard
            window.onPasteImage = { [weak self] image in
                guard let self else { return }
                showImageWindow(image, origin: .clipboard, purpose: imageWindow?.translation.purpose ?? .translate)
            }
            imageWindow = window
        }
        #if DEBUG
        if PreviewSnapshots.stage(window.window) { return }
        #endif
        window.showWindow(nil)
        guard let panel = window.window else { return }
        bringToFront(panel)
        let pointer = NSEvent.mouseLocation
        let place = { panel.setFrame(Self.frame(for: panel.frame.size, onScreenWith: pointer), display: true) }
        place()
        panel.orderFrontRegardless()
        // SwiftUI sizes the hosted content on the next layout pass and can move the window back; place it again then.
        DispatchQueue.main.async { place(); panel.makeKeyAndOrderFront(nil) }
    }

    /// Puts a Glossa window in front *and* makes Glossa the active app, so ⌘W, ⌘C and ⌘V reach it
    /// instead of the app that was in front. macOS 14+ will not activate an accessory (menu-bar-only)
    /// app on request, so Glossa is a regular app while one of its windows is open and goes back to
    /// menu-bar-only when the last one closes (see `windowClosed`).
    func bringToFront(_ window: NSWindow) {
        #if DEBUG
        if PreviewSnapshots.stage(window) { return }
        #endif
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        // Cooperative activation is refused while another app (e.g. Feishu) is busy in front. The user
        // just pressed our shortcut, so take focus the way hot-key launchers do.
        DispatchQueue.main.async {
            guard !NSApp.isActive else { return }
            Self.forceActivate()
            window.makeKeyAndOrderFront(nil)
        }
    }

    @available(macOS, deprecated: 14.0, message: "Kept for shortcut-driven activation, which cooperative activate() may refuse.")
    private static func forceActivate() {
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func windowClosed(_ note: Notification) {
        let closing = note.object as? NSWindow
        // Discard pending secret edits and end onboarding's permission checks when its window closes.
        if let closing {
            if closing === settingsWindow {
                KeyRecorder.cancelRecording()
                settingsWindow = nil
            }
            if closing === onboardingWindow { onboardingWindow = nil }
            if closing === imageWindow?.window {
                imageWindow?.translation.close()
                imageWindow = nil
            }
        }
        DispatchQueue.main.async {
            let stillOpen = NSApp.windows.contains { $0 !== closing && $0.isVisible && $0.styleMask.contains(.titled) }
            if !stillOpen { NSApp.setActivationPolicy(.accessory) }
        }
    }

    /// Centres a window on the screen under the pointer, where the user is looking, shrunk to fit
    /// 90% of that screen. Without this macOS reopens it where it was last, possibly on another display.
    static func frame(for size: CGSize, onScreenWith point: CGPoint,
                      screens: [(frame: CGRect, visible: CGRect)] = NSScreen.screens.map { ($0.frame, $0.visibleFrame) }) -> CGRect {
        // Find the screen by its full frame (the pointer may be over the Dock or menu bar), place within its visible part.
        guard let visible = (screens.first(where: { $0.frame.contains(point) }) ?? screens.first)?.visible else {
            return CGRect(origin: .zero, size: size)
        }
        let scale = min(1, visible.width * 0.9 / max(size.width, 1), visible.height * 0.9 / max(size.height, 1))
        let fitted = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        return CGRect(x: (visible.midX - fitted.width / 2).rounded(), y: (visible.midY - fitted.height / 2).rounded(),
                      width: fitted.width, height: fitted.height)
    }

    // MARK: Windows

    private var popoverActions: PopoverActions {
        PopoverActions(
            openPermissionSettings: { [weak self] permission in
                // Asking first makes macOS add Glossa to that permission's list, so the user only flips the switch.
                self?.environment.permissions.request(permission)
                self?.environment.permissions.openSettings(permission)
            },
            openLanguagePackOnboarding: { [weak self] pair in self?.showOnboarding(pair: pair) },
            openEngineSettings: { [weak self] in self?.showSettings(tab: .engines) },
            openImage: { [weak self] request in self?.imageCapture.open(request) }
        )
    }

    @objc private func showSettingsFromMenu() {
        showSettings(tab: settingsNavigation.tab)
    }

    func showSettings(tab: SettingsTab) {
        settingsNavigation.tab = tab
        let window = settingsWindow ?? makeWindow(
            title: UIStrings.Settings.windowTitle,
            content: SettingsView(store: store, environment: environment, workspace: workspace, updater: updater,
                                  navigation: settingsNavigation, recordingChanged: { [weak self] recording in
                self?.recordingShortcut = recording
                self?.startTrigger()
            }) { [weak self] in
                self?.showOnboarding()
            },
            sizesToContent: true
        )
        settingsWindow = window
        bringToFront(window)
    }

    @objc func showOnboarding() {
        showOnboarding(pair: .englishChinese)
    }

    func showOnboarding(pair: LanguagePair) {
        onboardingRequest.pair = pair
        let window = onboardingWindow ?? makeWindow(
            title: UIStrings.Onboarding.windowTitle,
            content: OnboardingView(
                environment: environment,
                request: onboardingRequest,
                store: store,
                openEngineSettings: { [weak self] in self?.showSettings(tab: .engines) },
                permissionChanged: { [weak self] in self?.restoreShortcutsIfNeeded() },
                trySample: { [weak self] in
                    guard let image = SampleTicket.image() else { return false }
                    self?.showImageWindow(image, origin: .sample, purpose: .selectText)
                    return true
                },
                tryTranslation: { [weak self] in
                    self?.onboardingWindow?.close()
                    self?.translateTextFromMenu()
                },
                done: { [weak self] in self?.onboardingWindow?.close() }
            ), sizesToContent: true
        )
        onboardingWindow = window
        window.center()
        bringToFront(window)
    }

    /// A visible window is reused until the user closes it.
    private func makeWindow(title: String, content: some View, sizesToContent: Bool = false) -> NSWindow {
        let hosting = NSHostingController(rootView: content)
        if sizesToContent { hosting.sizingOptions = [.preferredContentSize] }
        let window = NSWindow(contentViewController: hosting)
        window.title = title
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.titlebarAppearsTransparent = true
        window.backgroundColor = Theme.windowBackground
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }

    // MARK: Status item

    private func makeStatusItem() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(named: "MenuBarIcon")
            ?? NSImage(systemSymbolName: "character.bubble", accessibilityDescription: UIStrings.appName)
        image?.isTemplate = true
        image?.accessibilityDescription = UIStrings.appName
        item.button?.image = image
        item.button?.toolTip = UIStrings.appName

        if let button = item.button {
            updateDot.wantsLayer = true
            updateDot.layer?.cornerRadius = 3
            updateDot.layer?.backgroundColor = NSColor(Theme.primary).cgColor
            updateDot.frame = NSRect(x: button.bounds.maxX - 7, y: 2, width: 6, height: 6)
            updateDot.autoresizingMask = [.minXMargin, .maxYMargin]
            updateDot.isHidden = true
            button.addSubview(updateDot)
        }
        configureMenu(for: item)
        return item
    }

    private func setColorTheme(_ theme: ColorTheme) {
        Theme.current = theme
        for window in [settingsWindow, onboardingWindow, imageWindow?.window] {
            window?.backgroundColor = Theme.windowBackground
        }
        updateDot.layer?.backgroundColor = NSColor(Theme.primary).cgColor
    }

    private func setInterfaceLanguage(_ language: InterfaceLanguage) {
        InterfaceLocale.shared.language = language
        if LaunchContext.needsInstallation {
            onboardingWindow?.title = UIStrings.Onboarding.windowTitle
            return
        }
        NSApp.mainMenu = MainMenu.make(settingsTarget: self, settingsAction: #selector(showSettingsFromMenu))
        if let statusItem { configureMenu(for: statusItem) }
        settingsWindow?.title = UIStrings.Settings.windowTitle
        onboardingWindow?.title = UIStrings.Onboarding.windowTitle
        imageWindow?.window?.title = imageWindow?.translation.purpose.title ?? UIStrings.Image.windowTitle
        imageWindow?.imageToolbar?.refresh()
    }

    @objc private func showUpdate() {
        if updater.channel == .release { updater.check() }
        else { showSettings(tab: .updates) }
    }

    private func refreshUpdateItem() {
        let reminder = updater.availableVersion != nil
        updateItem.title = updater.actionTitle
        updateItem.isEnabled = updater.channel != .release || updater.canCheck
        updateDot.isHidden = !reminder
        statusItem?.button?.toolTip = reminder ? updater.actionTitle : UIStrings.appName
    }

    private func configureMenu(for item: NSStatusItem) {
        item.menu?.removeAllItems()
        let menu = NSMenu()
        triggerWarning.title = UIStrings.Menu.triggerOff
        clipboardImageItem.title = UIStrings.Menu.translateClipboardImage
        reopenItem.title = UIStrings.Menu.reopen
        forgetItem.title = UIStrings.Menu.forget
        triggerWarning.target = self
        triggerWarning.action = #selector(showOnboarding as () -> Void)
        triggerWarning.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
        triggerWarning.isHidden = !waitingForTrigger
        menu.addItem(triggerWarning)
        menu.addItem(menuItem(UIStrings.Image.translateSelection, #selector(translateSelectionFromMenu), icon: "text.cursor"))
        menu.addItem(menuItem(UIStrings.Menu.translateText, #selector(translateTextFromMenu), icon: "square.and.pencil"))
        menu.addItem(menuItem(UIStrings.Menu.translateImage, #selector(translateImageFromMenu), icon: "viewfinder"))
        menu.addItem(menuItem(UIStrings.Menu.selectImageText, #selector(selectImageTextFromMenu), icon: "text.viewfinder"))
        clipboardTextItem.title = UIStrings.Menu.selectClipboardText
        clipboardTextItem.target = self
        clipboardTextItem.action = #selector(selectClipboardTextFromMenu)
        clipboardTextItem.image = NSImage(systemSymbolName: "text.below.photo", accessibilityDescription: nil)
        clipboardImageItem.image = NSImage(systemSymbolName: "clipboard", accessibilityDescription: nil)
        reopenItem.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
        forgetItem.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        clipboardImageItem.target = self
        clipboardImageItem.action = #selector(translateClipboardImageFromMenu)
        menu.addItem(clipboardImageItem)
        menu.addItem(clipboardTextItem)
        reopenItem.target = self
        reopenItem.action = #selector(reopenLastCapture)
        menu.addItem(reopenItem)
        forgetItem.target = self
        forgetItem.action = #selector(forgetLastCapture)
        menu.addItem(forgetItem)
        menu.addItem(.separator())
        menu.addItem(menuItem(UIStrings.Menu.settings, #selector(showSettingsFromMenu), key: ",", icon: "gearshape"))
        menu.addItem(menuItem(UIStrings.Menu.setUp, #selector(showOnboarding as () -> Void), icon: "checklist"))
        updateItem.target = self
        updateItem.action = #selector(showUpdate)
        updateItem.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
        refreshUpdateItem()
        menu.addItem(updateItem)
        #if DEBUG
        menu.addItem(.separator())
        menu.addItem(debugMenu())
        #endif
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: UIStrings.Menu.quit, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
    }

    private func menuItem(_ title: String, _ action: Selector, key: String = "", icon: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if let icon { item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
        item.target = self
        return item
    }

    // MARK: Debug

    #if DEBUG
    private func debugMenu() -> NSMenuItem {
        let submenu = NSMenu()
        submenu.addItem(menuItem(UIStrings.Menu.debugHover, #selector(debugHover)))
        submenu.addItem(menuItem(UIStrings.Menu.debugFallback, #selector(debugFallback)))
        submenu.addItem(menuItem(UIStrings.Menu.debugError, #selector(debugError)))
        submenu.addItem(menuItem(UIStrings.Menu.debugNoText, #selector(debugNoText)))
        submenu.addItem(menuItem(UIStrings.Menu.debugImage, #selector(debugImage)))
        submenu.addItem(menuItem(UIStrings.Menu.debugAppearance, #selector(debugAppearance)))
        let item = NSMenuItem(title: UIStrings.Menu.debug, action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    private var debugPoint: CGPoint {
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        return PopoverPlacement.topLeftPoint(fromAppKit: NSEvent.mouseLocation, mainScreenHeight: mainHeight)
    }

    /// Fires the stubbed Trigger Key, as if the user pressed it over text.
    @objc private func debugHover() {
        if let trigger = environment.trigger as? StubTriggerMonitor, let handler = trigger.handler {
            handler(.translate(at: debugPoint))
        } else {
            controller.translate(at: debugPoint)
        }
    }

    @objc private func debugFallback() {
        if environment.trigger is StubTriggerMonitor, ProcessInfo.processInfo.environment["GLOSSA_DEBUG_SCENE"] == "fallback" {
            controller.translate(SourceText(text: StubPointerTextReader.sample, origin: .selection), at: debugPoint, engine: .claudeCode)
            return
        }
        controller.translate(SourceText(text: StubPointerTextReader.sample, origin: .selection), at: debugPoint, engine: .apple)
        controller.send(.event(.fellBack(from: .claudeCode, to: .apple, reason: .timeout), generation: controller.model.generation))
    }

    @objc private func debugError() {
        controller.translate(SourceText(text: StubPointerTextReader.sample, origin: .selection), at: debugPoint, target: "ja", engine: .apple)
        controller.send(.failed(.languagePackMissing(LanguagePair(source: "en", target: "ja")), generation: controller.model.generation))
    }

    @objc private func debugNoText() {
        controller.send(.capturing)
        controller.present(debugPoint)
        controller.send(.captureFailed(.noText))
    }

    /// GLOSSA_DEBUG_IMAGE=<png path> shows that file instead of the sample image.
    @objc private func debugImage() {
        let path = ProcessInfo.processInfo.environment["GLOSSA_DEBUG_IMAGE"]
        let file = path.flatMap { NSImage(contentsOfFile: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        guard let image = file ?? (try? StubImages.sample()) else { return }
        let variables = ProcessInfo.processInfo.environment
        let capture = variables["GLOSSA_DEBUG_SCENE"] == "captured" && variables["GLOSSA_PREVIEW_OUTPUT"] != nil
        showImageWindow(image, origin: capture ? .capture : .sample)
        if variables["GLOSSA_DEBUG_COMPACT"] == "1" {
            imageWindow?.window?.setContentSize(NSSize(width: 640, height: 400))
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if environment.trigger is StubTriggerMonitor { PreviewSandbox.cleanUp() }
    }

    private var examplePicker: NSWindow?

    private var debugSceneReady: Bool {
        let environment = ProcessInfo.processInfo.environment
        let doc = imageWindow?.translation
        switch environment["GLOSSA_DEBUG_SCENE"] {
        case "pick", "pickText": return doc?.phase == .selectable
        case "pickSelected": return doc?.selection?.text == SampleTicket.reference
        case "pickCopied": return doc?.selection?.text == SampleTicket.reference && doc?.selectionFeedback.success == true
        case "ticket": return doc?.canSave == true && doc?.failedCount == 0
        case "hover", "inputResult":
            return environment["GLOSSA_DEBUG_REAL_TRANSLATION"] != "1" || controller.displayed.phase == .done
        default: return true
        }
    }

    /// GLOSSA_DEBUG_SCENE opens one screen at launch for screenshots.
    private func runDebugScene() {
        let environment = ProcessInfo.processInfo.environment
        if environment["GLOSSA_DEBUG_COMPACT"] == "1" {
            PopoverSize.shared.width = 320
            PopoverSize.input.width = PopoverSize.splitThreshold
        }
        if let dark = environment["GLOSSA_DEBUG_DARK"] {
            NSApp.appearance = NSAppearance(named: dark == "1" ? .darkAqua : .aqua)
        }
        switch environment["GLOSSA_DEBUG_SCENE"] {
        case "region", "regionSelection", "regionText", "regionTextSelection":
            guard self.environment.trigger is StubTriggerMonitor else { return }
            let scene = environment["GLOSSA_DEBUG_SCENE"] ?? ""
            examplePicker = RegionPicker.preview(withSelection: scene.hasSuffix("Selection"),
                                                 purpose: scene.hasPrefix("regionText") ? .selectText : .translate)
            examplePicker?.center()
            if !PreviewSnapshots.stage(examplePicker) { examplePicker?.makeKeyAndOrderFront(nil) }
        case "hover": debugHover()
        case "emptyCapture": reopenLastCapture()
        case "edit":
            debugHover()
            Task {
                try? await Task.sleep(for: .milliseconds(1200))
                controller.editOriginal()
            }
        case "term", "chatGPTSlow", "chatGPTError":
            guard self.environment.trigger is StubTriggerMonitor else { return }
            let scene = environment["GLOSSA_DEBUG_SCENE"]
            PopoverSize.shared.heightIsFixed = true
            controller.translate(SourceText(text: scene == "term" ? "Glossa" : "jumps", origin: .selection),
                                 at: debugPoint, source: "en", target: "zh-Hans", engine: .chatGPT)
        case "slow" where self.environment.trigger is StubTriggerMonitor:
            controller.translate(SourceText(text: StubPointerTextReader.sample, origin: .selection),
                                 at: debugPoint, engine: .claudeCode)
        case "input": translateTextFromMenu()
        case "inputResult", "inputSlow", "inputError":
            guard self.environment.trigger is StubTriggerMonitor else { return }
            let live = environment["GLOSSA_DEBUG_SCENE"] == "inputResult"
            controller.enterText(at: debugPoint)
            if live {
                controller.updateDraft(TranslationDraft(text: "苹果", engine: .apple))
            } else {
                controller.submitDraft("jumps", source: nil, target: nil, engine: .chatGPT)
            }
        case "wideHover":
            guard self.environment.trigger is StubTriggerMonitor else { return }
            PopoverSize.shared.width = 820
            debugHover()
        case "shortcuts": showSettings(tab: .shortcuts)
        case "noShortcuts" where self.environment.trigger is StubTriggerMonitor:
            store.settings.triggers = .unassigned
            showSettings(tab: .shortcuts)
        case "screenshots": showSettings(tab: .capture)
        case "privacy": showSettings(tab: .privacy)
        case "updates": showSettings(tab: .updates)
        case "long":
            controller.translate(SourceText(text: String(repeating: StubPointerTextReader.sample + " ", count: 16), origin: .selection),
                                 at: debugPoint, engine: .apple)
        case "fallback": debugFallback()
        case "languagePack": debugError()
        case "noText": debugNoText()
        case "imageEdit" where self.environment.trigger is StubTriggerMonitor:
            debugImage()
            Task { [weak document = imageWindow?.translation] in
                try? await Task.sleep(for: .milliseconds(950))
                guard let document, document.canCorrect, document.blocks.indices.contains(1) else { return }
                document.draft = .init(index: 1, side: .translated, text: "指向一句话，按 F5 查看译文。")
            }
        case "pick", "pickText", "pickSelected", "pickCopied", "pickSlow", "pickEmpty", "pickError", "ticket":
            guard self.environment.trigger is StubTriggerMonitor, let image = SampleTicket.image() else { return }
            let scene = environment["GLOSSA_DEBUG_SCENE"]
            showImageWindow(image, purpose: scene == "ticket" ? .translate : .selectText)
            if environment["GLOSSA_DEBUG_COMPACT"] == "1" {
                imageWindow?.window?.setContentSize(NSSize(width: 640, height: 400))
            }
            if scene == "pickText" { imageWindow?.translation.setViewMode(.text) }
            if scene == "pickSelected" || scene == "pickCopied" {
                imageWindow?.previewWord(copy: scene == "pickCopied")
            }
        case "image", "imageText", "imageSingle", "captured", "imageEmpty", "imageError", "imageSlow": debugImage()
        case "settings": showSettings(tab: .general)
        case "engines": showSettings(tab: .engines)
        case "onboarding", "onboardingReady", "onboardingDisk": showOnboarding()
        default: break
        }
    }

    @objc private func debugAppearance() {
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        NSApp.appearance = NSAppearance(named: isDark ? .aqua : .darkAqua)
    }
    #endif
}
