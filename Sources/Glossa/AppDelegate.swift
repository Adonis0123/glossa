import AppKit
import GlossaCapture
import GlossaClipboard
import GlossaCore
import SwiftUI
import UniformTypeIdentifiers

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
    private lazy var permissionGuide = PermissionGuide(
        permissions: environment.permissions,
        onAccessibilityGranted: { [weak self] in self?.restoreShortcutsIfNeeded() },
        back: { [weak self] in self?.showOnboarding() },
        onDismiss: { [weak self] in
            #if DEBUG
            self?.scheduleLivePreviewTerminationCheck()
            #endif
        }
    )
    private static let selectionFloatFeatureEnabled = false
    private var statusItem: NSStatusItem?
    private var presenter: PopoverPresenter?
    private lazy var selectionFloat = SelectionFloatCoordinator()
    private lazy var browserHost = BrowserExtensionHost()
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private(set) var imageWindow: ImageWindowController?
    private var setupTask: Task<Void, Never>?
    private var pendingRequest: LaunchContext.Request?
    private var imageFileTask: Task<Void, Never>?
    private var imagePicker: NSOpenPanel?
    #if DEBUG
    private var debugTasks: [Task<Void, Never>] = []
    #endif
    private let pasteboard: NSPasteboard
    private(set) lazy var workspace = ImageWorkspace(environment: environment, store: store, pasteboard: pasteboard)
    private let copyToast = CopyToast()
    private(set) lazy var imageCapture = ImageCaptureFlow(
        environment: environment,
        pasteboard: pasteboard,
        actions: .init(
            showOnboarding: { [weak self] in
                self?.showOnboarding()
                self?.permissionGuide.followCaptureRequest()
            },
            deliver: { [weak self] image, origin, purpose, head in
                self?.showImageWindow(image, origin: origin, purpose: purpose, head: head)
            },
            showFailure: { [weak self] request in self?.showImageFailure(request) },
            snip: { [weak self] in self?.startSnip() },
            visiblePins: { [weak self] in self?.snip.pins.windowIDs ?? [] },
            confirmCopy: { [weak self] text, succeeded in self?.copyToast.show(text, succeeded: succeeded, at: NSEvent.mouseLocation) }
        )
    )

    private(set) lazy var snip = SnipCoordinator(
        environment: environment, store: store, workspace: workspace, pasteboard: pasteboard,
        actions: .init(
            askForScreenRecording: { [weak self] in
                guard let self else { return }
                showOnboarding()
                permissionGuide.followCaptureRequest()
                environment.permissions.request(.screenRecording)
            },
            openText: { [weak self] crop, purpose, head in
                self?.showImageWindow(crop.image, cover: crop.cover, origin: .capture, purpose: purpose, head: head)
            },
            showFailure: { [weak self] in self?.showImageFailure(.snip) },
            confirm: { [weak self] title, detail, succeeded in
                self?.copyToast.show(title, detail, succeeded: succeeded, at: SnipToast.corner(near: NSEvent.mouseLocation))
            },
            translateText: { [weak self] text, point in
                self?.controller.translate(SourceText(text: text, origin: .selection), at: point)
            },
            contentWindows: { ContentWindows.ids }
        )
    )
    private(set) lazy var clipboard = ClipboardService(
        environment: environment, settings: store, history: clipHistory(),
        links: .init(
            pins: { [snip] in snip.pins },
            translator: { [controller] in controller.makeTranslator(controller.defaultEngine) },
            openSettings: { [weak self] in self?.showSettings(tab: $0) },
            confirm: { [weak self] title, detail, succeeded in
                self?.copyToast.show(title, detail, succeeded: succeeded, at: SnipToast.corner(near: NSEvent.mouseLocation))
            }
        ),
        pasteboard: pasteboard
    )

    private func clipHistory() -> ClipStore {
        #if DEBUG
        // WHY: A preview or a test must never open the history of whoever runs it.
        if environment.trigger is StubTriggerMonitor {
            return ClipStore(inMemory: PreviewSnapshots.activeScene?.hasPrefix("clipboard") == true ? SampleClips.archive : ClipArchive())
        }
        #endif
        return ClipStore(folder: ClipboardService.folder, retention: store.settings.clipboard.retention)
    }

    // WHY: Both flows freeze every display. Starting one over the other would capture its overlay state.
    private var isCapturing: Bool { imageCapture.isBusy || snip.isBusy }

    private lazy var inlineWriter = InlineWriter(
        controller: controller, shortcuts: environment.captureShortcuts,
        reveal: { [weak self] in self?.presenter?.hide() }, showAgain: { [weak self] in self?.presenter?.showAgain() },
        openEngines: { [weak self] in self?.showSettings(tab: .engines) })

    init(environment: AppEnvironment, store: SettingsStore = SettingsStore(), pasteboard: NSPasteboard = .general) {
        self.environment = environment
        self.store = store
        self.pasteboard = pasteboard
        controller = TranslationController(environment: environment, store: store)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureLaunch(scheduleSnapshots: true)
    }

    private func configureLaunch(scheduleSnapshots: Bool) {
        Theme.current = store.colorTheme
        store.onThemeChange = { [weak self] in self?.setColorTheme($0) }
        InterfaceLocale.shared.language = store.interfaceLanguage
        store.onResetRecognition = { [recognition = environment.hoverRecognition] in recognition?.reset(enabled: $0) }
        store.onLanguageChange = { [weak self] in self?.setInterfaceLanguage($0) }
        if LaunchContext.needsInstallation {
            #if DEBUG
            if PreviewSnapshots.isAutomated {
                PreviewSnapshots.watchLeaseIfRequested()
                runDebugScene()
                if scheduleSnapshots { PreviewSnapshots.scheduleIfRequested() }
                return
            }
            #endif
            showOnboarding()
            return
        }
        NSApp.mainMenu = MainMenu.make(settingsTarget: self, settingsAction: #selector(showSettingsFromMenu))
        NotificationCenter.default.addObserver(self, selector: #selector(windowClosed(_:)), name: NSWindow.willCloseNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)
        updater.onChange = { [weak self] in self?.refreshUpdateItem() }
        updater.showProgress = { [weak self] in self?.showSettings(tab: .updates) }
        updater.hasOpenDraft = { [weak self] in
            guard let self else { return false }
            return controller.draft?.isEmpty == false || imageWindow?.translation.draft != nil ||
                imageWindow?.translation.controller.draft?.isEmpty == false
        }
        updater.start()
        let presenter = PopoverPresenter(controller: controller, actions: popoverActions) { [weak self] in self?.snip.isBusy == true }
        self.presenter = presenter
        controller.present = { [weak presenter] point in presenter?.show(at: point) }
        controller.dismiss = { [weak self, weak presenter] in
            presenter?.hide()
            #if DEBUG
            self?.scheduleLivePreviewTerminationCheck()
            #endif
        }

        #if DEBUG
        if PreviewSnapshots.shouldShowMenuBarIcon(isPreview: PreviewSnapshots.isPreviewProcess) {
            statusItem = makeStatusItem()
            snip.prewarm()
        }
        #else
        statusItem = makeStatusItem()
        snip.prewarm()
        #endif
        startTrigger()
        configureSelectionFloat()
        if let recognition = environment.hoverRecognition {
            Task.detached(priority: .utility) { await recognition.prepare() }
        }
        let login = NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == keyAELaunchedAsLogInItem
        let request = pendingRequest ?? LaunchContext.Request(arguments: Array(CommandLine.arguments.dropFirst()), login: login)
        pendingRequest = nil
        let setup = EngineSetup(environment: environment, store: store)
        let checkPacks = request == .standard && store.hasShownOnboarding && controller.defaultEngine == .apple
        setupTask = Task { [weak self] in
            let statuses = await setup.refresh()
            guard checkPacks, case .needsSetup = statuses[.apple], let self, controller.defaultEngine == .apple,
                  canOpenDefaultWindow else { return }
            #if DEBUG
            if PreviewSnapshots.isPreviewProcess { return }
            #endif
            showOnboarding()
        }
        store.onShortcutChange = { [weak self] in self?.startTrigger() }
        store.onSpeechChange = { [weak self] in self?.environment.speech.retireCache() }
        store.onChange = { [weak self] old, new in
            if old.triggers != new.triggers { self?.startTrigger() }
            if old.clipboard != new.clipboard { self?.clipboard.preferencesChanged() }
            if old.clipboard.isOn != new.clipboard.isOn { self?.startTrigger() }
            if old.showSelectionFloat != new.showSelectionFloat { self?.updateSelectionFloat() }
            var oldCapture = old.capture
            oldCapture.annotateStyles = new.capture.annotateStyles
            if oldCapture != new.capture { self?.snip.pins.refresh() }
            if old.engines != new.engines { self?.imageWindow?.translation.refreshReadyEngines(force: true) }
        }
        handleLaunch(request)
        presenter.prepare()
        clipboard.start()
        configureBrowserHost()
        #if DEBUG
        runDebugScene()
        if scheduleSnapshots {
            PreviewSnapshots.scheduleIfRequested { [weak self] in self?.debugSceneReady ?? false }
        }
        #endif
    }

    private var canOpenDefaultWindow: Bool {
        settingsWindow == nil && onboardingWindow == nil && imageWindow == nil && imageFileTask == nil &&
            imagePicker == nil && presenter?.isShown != true && !isCapturing
    }

    private func handleLaunch(_ request: LaunchContext.Request) {
        switch request {
        case .settings: showSettings(tab: .general)
        case .engines: showSettings(tab: .engines)
        case .composer: translateTextFromMenu()
        case .image(let url):
            if let url { openImageFile(url) } else { chooseImage() }
        case .standard where !store.hasShownOnboarding:
            store.hasShownOnboarding = true
            showOnboarding()
        case .silent, .standard: break
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        #if DEBUG
        let shouldQuit = PreviewSnapshots.shouldTerminateAfterWindowDismiss(
            isLivePreview: PreviewSnapshots.isLivePreview,
            isRendering: PreviewSnapshots.isRendering,
            hasVisiblePreviewWindow: hasVisiblePreviewWindow(excluding: nil),
            needsInstallation: LaunchContext.needsInstallation
        )
        if shouldQuit, PreviewSnapshots.isLivePreview {
            PreviewSnapshots.markClosedByUserIfLeased()
        }
        return shouldQuit
        #else
        return LaunchContext.needsInstallation
        #endif
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag else { return true }
        if LaunchContext.needsInstallation || !store.hasShownOnboarding {
            showOnboarding()
        } else if controller.defaultEngine == .apple {
            Task { [weak self, environment, store] in
                let status = await environment.engines.status(of: .apple, settings: store.settings.engines)
                guard let self, canOpenDefaultWindow else { return }
                if controller.defaultEngine == .apple, case .needsSetup = status { showOnboarding() }
                else { showSettingsFromMenu() }
            }
        } else {
            showSettingsFromMenu()
        }
        return false
    }

    // MARK: Trigger

    private var triggerRetry: Timer?
    private var recordingShortcut = false
    private var waitingForTrigger = false
    private let triggerWarning = NSMenuItem(title: UIStrings.Menu.triggerOff, action: nil, keyEquivalent: "")

    // WHY: An event tap can itself cause a permission prompt. Wait for a user-initiated grant.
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
            // WHY: The event tap can lag behind a newly granted Accessibility permission.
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

    func applicationDidBecomeActive(_ notification: Notification) {
        restoreShortcutsIfNeeded()
        imageWindow?.translation.refreshReadyEngines(force: true)
    }

    @objc private func windowBecameKey(_ note: Notification) {
        if let window = note.object as? NSWindow, window === imageWindow?.window {
            imageWindow?.translation.refreshReadyEngines(force: true)
        }
    }

    // WHY: A copy made a moment ago and text typed in the library must be on disk first. An update restarts Glossa through here too.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !LaunchContext.needsInstallation else { return .terminateNow }
        Task { sender.reply(toApplicationShouldTerminate: await clipboard.finish()) }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        selectionFloat.stop()
        browserHost.stop()
        #if DEBUG
        if environment.trigger is StubTriggerMonitor { PreviewSandbox.cleanUp() }
        #endif
    }

    private func configureBrowserHost() {
        browserHost.onTranslateText = { [weak self] text in
            self?.handleBrowserTranslateText(text) ?? .failure("Glossa is not ready.")
        }
        browserHost.onTranslateImage = { [weak self] url, deleteAfterLoad in
            self?.handleBrowserTranslateImage(url, deleteAfterLoad: deleteAfterLoad) ?? .failure("Glossa is not ready.")
        }
        browserHost.start()
    }

    private func handleBrowserTranslateText(_ text: String) -> BrowserIPCResponse {
        // WHY: Never discard an uncommitted Translate Text draft when a browser context-menu request arrives.
        guard controller.draft?.isEmpty != false && !controller.isEditing else {
            return .failure("Finish your open Glossa draft before translating from the browser.")
        }
        selectionFloat.dismiss()
        let height = NSScreen.screens.first?.frame.height ?? 0
        let point = PopoverPlacement.topLeftPoint(fromAppKit: NSEvent.mouseLocation, mainScreenHeight: height)
        controller.translate(SourceText(text: text, origin: .selection), at: point)
        return .ok
    }

    private func handleBrowserTranslateImage(_ url: URL, deleteAfterLoad: Bool) -> BrowserIPCResponse {
        guard !isCapturing, imageWindow?.translation.draft == nil,
              imageWindow?.translation.controller.draft?.isEmpty != false else {
            if deleteAfterLoad { BrowserNativeMessaging.tryDeleteTempImageIfSafe(url) }
            return .failure("Finish editing or capturing in Glossa before opening a browser image.")
        }
        openImageFile(url, purpose: .translate, deleteAfterLoad: deleteAfterLoad)
        return .ok
    }

    private func configureSelectionFloat() {
        guard Self.selectionFloatFeatureEnabled else { return }
        selectionFloat.isSuppressed = { [weak self] in
            guard let self else { return true }
            return isCapturing || recordingShortcut || presenter?.isShown == true
                || imageWindow?.window?.isKeyWindow == true
                || settingsWindow?.isKeyWindow == true
                || onboardingWindow?.isKeyWindow == true
        }
        selectionFloat.shortcutKeycap = { [weak self] in
            self?.store.listeningKeys[.primary].map(KeyChordFormatter.string(for:))
        }
        selectionFloat.onTranslate = { [weak self] text, point in
            self?.controller.translate(SourceText(text: text, origin: .selection), at: point)
        }
        updateSelectionFloat()
    }

    private func updateSelectionFloat() {
        guard Self.selectionFloatFeatureEnabled else {
            selectionFloat.update(enabled: false)
            return
        }
        #if DEBUG
        if PreviewSnapshots.isPreviewProcess || environment.trigger is StubTriggerMonitor {
            selectionFloat.update(enabled: false)
            return
        }
        #endif
        selectionFloat.update(enabled: store.settings.showSelectionFloat)
    }

    func handle(_ event: HotkeyEvent) {
        let action = event.action, point = event.location
        selectionFloat.dismiss()
        Diagnostics.log.notice("trigger: \(action.rawValue, privacy: .public)")
        switch action {
        case .input, .replace: break
        default: inlineWriter.cancelReplacement()
        }
        if snip.isBusy { return snip.receive(action) }
        if imageCapture.isBusy {
            if action == .image || action == .selectText { imageCapture.cancel() }
            return
        }
        switch action {
        case .input: inlineWriter.compose(at: point)
        case .replace: inlineWriter.replace(at: point)
        case .primary, .anywhere:
            if let imageWindow, imageWindow.window?.isKeyWindow == true {
                imageWindow.handleTriggerKey()
                return
            }
            controller.translate(at: point)
        case .selectText:
            imageCapture.capture(.selectText)
        case .reopen:
            reopenLastCapture()
        case .image:
            imageCapture.capture()
        case .snip: snip.start()
        case .pin: snip.pinClipboard(at: point)
        case .togglePins: snip.pins.toggleVisibility()
        case .clickThrough: snip.pins.toggleClickThrough(at: point)
        case .clipboard: clipboard.toggle()
        }
    }

    // MARK: Image Translate

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !LaunchContext.needsInstallation, let url = urls.first, let request = LaunchContext.Request(url: url) else { return }
        #if DEBUG
        guard !PreviewSnapshots.isPreviewProcess else { return }
        #endif
        // WHY: Finder can deliver the opening event before applicationDidFinishLaunching.
        if presenter == nil { pendingRequest = request }
        else { handleLaunch(request) }
    }

    @objc func chooseImage() {
        guard !isCapturing else { return }
        if let imagePicker { imagePicker.makeKeyAndOrderFront(nil); return }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.image]
        picker.message = UIStrings.text("Recognize text on this Mac. Choose Translate to use your engine.",
                                        "先在本机识别文字，点击翻译后才使用所选引擎。")
        imagePicker = picker
        NSApp.activate()
        Task { [weak self] in
            let response = await picker.begin()
            guard let self else { return }
            let url = picker.url
            imagePicker = nil
            if response == .OK, let url { openImageFile(url) }
        }
    }

    private func openImageFile(_ url: URL, purpose: ImagePurpose = .selectText, deleteAfterLoad: Bool = false) {
        imageFileTask?.cancel()
        imageFileTask = Task { [weak self] in
            var deleted = false
            let cleanupTemp = {
                guard deleteAfterLoad, !deleted else { return }
                deleted = true
                BrowserNativeMessaging.tryDeleteTempImageIfSafe(url)
            }
            defer { cleanupTemp() }
            let image = await ImageFile.read(url)
            // WHY: Delete staged browser temp files immediately after decoding, never while a modal dialog waits.
            cleanupTemp()
            guard !Task.isCancelled, let self else { return }
            imageFileTask = nil
            guard let image else {
                if deleteAfterLoad {
                    showNotice(UIStrings.text("Couldn’t open the image from the browser.",
                                              "无法打开浏览器发来的图片。"))
                    return
                }
                let alert = NSAlert()
                alert.messageText = UIStrings.text("Couldn’t open the image", "无法打开图片")
                alert.informativeText = UIStrings.text("Choose a readable image up to 256 MB and 64 megapixels.",
                                                       "请选择可读取的图片，文件不超过 256 MB，像素不超过 6400 万。")
                alert.addButton(withTitle: UIStrings.Menu.openImage)
                alert.addButton(withTitle: UIStrings.Popover.cancel)
                if alert.runModal() == .alertFirstButtonReturn { chooseImage() }
                return
            }
            guard !isCapturing, imageWindow?.translation.draft == nil,
                  imageWindow?.translation.controller.draft?.isEmpty != false else {
                showNotice(UIStrings.text("Finish editing or capturing before opening an image.",
                                          "请先完成编辑或截图，再打开图片。"))
                return
            }
            showImageWindow(image, origin: .file, purpose: purpose)
        }
    }

    private func showNotice(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.runModal()
    }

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

    @objc private func startSnip() {
        guard !isCapturing else { return }
        snip.start()
    }

    @objc private func pinClipboardFromMenu() {
        guard !isCapturing else { return }
        let height = NSScreen.screens.first?.frame.height ?? 0
        snip.pinClipboard(at: PopoverPlacement.topLeftPoint(fromAppKit: NSEvent.mouseLocation, mainScreenHeight: height))
    }

    @objc private func togglePins() { snip.pins.toggleVisibility() }
    @objc private func makePinsClickable() { snip.pins.makeAllClickable() }

    @objc private func translateImageFromMenu() {
        guard !isCapturing else { return }
        imageCapture.capture()
    }

    @objc private func selectImageTextFromMenu() {
        guard !isCapturing else { return }
        imageCapture.capture(.selectText)
    }

    @objc private func selectClipboardTextFromMenu() {
        imageCapture.open(.clipboard(.selectText))
    }

    @objc private func translateClipboardImageFromMenu() {
        imageCapture.open(.clipboard(.translate))
    }

    @objc private func reopenLastCapture() {
        guard !isCapturing else { return }
        guard let document = workspace.lastCapture else {
            if controller.draft != nil { showNotice(UIStrings.Image.firstCapture); return }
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
    private let snipItem = NSMenuItem(title: UIStrings.Menu.snip, action: nil, keyEquivalent: "")
    private let pinItem = NSMenuItem(title: UIStrings.Menu.pinClipboard, action: nil, keyEquivalent: "")
    private let pinsItem = NSMenuItem(title: UIStrings.Menu.hidePins, action: nil, keyEquivalent: "")
    private let clickableItem = NSMenuItem(title: UIStrings.Menu.makePinsClickable, action: nil, keyEquivalent: "")
    private let forgetItem = NSMenuItem(title: UIStrings.Menu.forget, action: nil, keyEquivalent: "")

    // WHY: The status menu disables autoenablesItems, so AppKit never asks validateMenuItem.
    private let historyItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let clipboardTextItem = NSMenuItem(title: UIStrings.Menu.selectClipboardText, action: nil, keyEquivalent: "")
    let clipboardImageItem = NSMenuItem(title: UIStrings.Menu.translateClipboardImage, action: nil, keyEquivalent: "")

    func menuNeedsUpdate(_ menu: NSMenu) {
        restoreShortcutsIfNeeded()
        refreshUpdateItem()
        if let item = menu.items.first(where: { $0.action == #selector(chooseImage) }) {
            item.title = imageFileTask == nil ? UIStrings.Menu.openImage : UIStrings.text("Opening Image…", "正在打开图片…")
            item.isEnabled = !isCapturing && imageFileTask == nil
        }
        let clipboardHelp = imageCapture.clipboardHasImage ? nil : UIStrings.Image.clipboardEmpty
        for item in [clipboardImageItem, clipboardTextItem] {
            item.isEnabled = clipboardHelp == nil
            item.toolTip = clipboardHelp
            item.setAccessibilityHelp(clipboardHelp)
        }
        if let item = menu.items.first(where: { $0.action == #selector(translateTextFromMenu) }) {
            item.title = UIStrings.Menu.translateText + (store.listeningKeys[.input].map { "  " + KeyChordFormatter.string(for: $0) } ?? "")
        }
        if let item = menu.items.first(where: { $0.action == #selector(selectImageTextFromMenu) }) {
            item.title = UIStrings.Menu.selectImageText + (store.listeningKeys[.selectText].map { "  " + KeyChordFormatter.string(for: $0) } ?? "")
        }
        if let item = menu.items.first(where: { $0.action == #selector(translateSelectionFromMenu) }) {
            let image = imageWindow.flatMap { $0.window?.isKeyWindow == true ? $0 : nil }
            item.isEnabled = image.map { !$0.translatedPaneHasFocus && $0.translation.hasSelection } ?? true
            item.title = item.isEnabled ? UIStrings.Image.translateSelection : UIStrings.text("Select original text first", "请先选中截图原文")
        }
        let captureHelp = store.keepsLastCapture ? UIStrings.Image.firstCapture :
            UIStrings.text("Turn on Keep recent captures in Settings → Capture & Pins.", "请在「设置 → 截图与贴图」中开启保留最近截图。")
        for (item, isEnabled) in [(reopenItem, workspace.lastCapture != nil), (forgetItem, workspace.hasCaptures)] {
            item.isEnabled = isEnabled
            item.toolTip = item.isEnabled ? nil : captureHelp
            item.setAccessibilityHelp(item.toolTip)
        }
        historyItem.title = UIStrings.text("Clipboard History", "剪贴板历史") + (store.listeningKeys[.clipboard].map { "  " + KeyChordFormatter.string(for: $0) } ?? "")
        reopenItem.title = UIStrings.Menu.reopen + (store.listeningKeys[.reopen].map { "  " + KeyChordFormatter.string(for: $0) } ?? "")
        for (item, title, action) in [(snipItem, UIStrings.Menu.snip, HotkeyAction.snip), (pinItem, UIStrings.Menu.pinClipboard, .pin),
                                      (pinsItem, snip.pins.areHidden ? UIStrings.Menu.showPins : UIStrings.Menu.hidePins, .togglePins)] {
            item.title = title + (store.listeningKeys[action].map { "  " + KeyChordFormatter.string(for: $0) } ?? "")
        }
        pinsItem.isEnabled = !snip.pins.isEmpty
        clickableItem.isHidden = !snip.pins.hasClickThroughPins
        if let capture = menu.items.first(where: { $0.action == #selector(translateImageFromMenu) }) {
            capture.title = UIStrings.Menu.translateImage + (store.listeningKeys[.image].map { "  " + KeyChordFormatter.string(for: $0) } ?? "")
        }
    }

    private func showImageFailure(_ request: ImageRequest) {
        if controller.draft != nil {
            switch request {
            case .screen, .snip: showNotice(UIStrings.Image.captureFailed)
            case .clipboard: showNotice(UIStrings.Image.clipboardEmpty)
            }
            return
        }
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        controller.send(.capturing)
        controller.present(PopoverPlacement.topLeftPoint(fromAppKit: NSEvent.mouseLocation, mainScreenHeight: mainHeight))
        controller.send(.failed(.imageUnavailable(request), generation: controller.model.generation))
    }

    func showImageWindow(_ image: CGImage, cover: TextCover = .none, origin: ImageOrigin = .sample, purpose: ImagePurpose = .translate,
                         head: CaptureHead? = nil) {
        show(workspace.open(image, cover: cover, origin: origin, purpose: purpose, head: head))
    }

    private func show(_ translation: ImageTranslation) {
        imageFileTask?.cancel()
        imageFileTask = nil
        if controller.draft?.isEmpty != false && !controller.isEditing { controller.close() }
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
        // WHY: SwiftUI can move the window during the next layout pass.
        DispatchQueue.main.async { place(); panel.makeKeyAndOrderFront(nil) }
    }

    // WHY: Accessory apps can fail to activate. Use regular activation while a window needs keyboard commands.
    func bringToFront(_ window: NSWindow) {
        #if DEBUG
        if PreviewSnapshots.stage(window) { return }
        #endif
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        // WHY: A busy foreground app can refuse cooperative activation after the user presses our shortcut.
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
        if let closing {
            if closing === settingsWindow {
                environment.speech.stop(for: store)
                KeyRecorder.cancelRecording()
                settingsWindow = nil
            }
            if closing === onboardingWindow {
                permissionGuide.dismiss()
                onboardingWindow = nil
            }
            if closing === imageWindow?.window {
                imageWindow?.translation.close()
                imageWindow = nil
            }
        }
        DispatchQueue.main.async { [weak self] in
            #if DEBUG
            if let self, PreviewSnapshots.isLivePreview {
                self.terminateLivePreviewIfIdle(excluding: closing)
                return
            }
            #endif
            let stillOpen = NSApp.windows.contains { $0 !== closing && $0.isVisible && $0.styleMask.contains(.titled) }
            if !stillOpen { NSApp.setActivationPolicy(.accessory) }
        }
    }

    #if DEBUG
    private func hasVisiblePreviewWindow(excluding closing: NSWindow?) -> Bool {
        NSApp.windows.contains { window in
            window !== closing
                && window.isVisible
                && (window is FloatingPanel || window is SelectionFloatWindow || window is any PreviewCapturable || window.styleMask.contains(.titled) || window === examplePicker)
        }
    }

    private func scheduleLivePreviewTerminationCheck(excluding closing: NSWindow? = nil) {
        guard PreviewSnapshots.isLivePreview else { return }
        DispatchQueue.main.async { [weak self] in
            self?.terminateLivePreviewIfIdle(excluding: closing)
        }
    }

    private func terminateLivePreviewIfIdle(excluding closing: NSWindow? = nil) {
        guard PreviewSnapshots.isLivePreview, !hasVisiblePreviewWindow(excluding: closing) else { return }
        PreviewSnapshots.markClosedByUserIfLeased()
        NSApp.terminate(nil)
    }
    #endif

    // WHY: macOS may otherwise reopen the window on the display where it last closed.
    static func frame(for size: CGSize, onScreenWith point: CGPoint,
                      screens: [(frame: CGRect, visible: CGRect)] = NSScreen.screens.map { ($0.frame, $0.visibleFrame) }) -> CGRect {
        // WHY: The pointer can be over the Dock or menu bar, outside the visible frame.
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
                self?.permissionGuide.start(permission, openSettings: true)
            },
            openLanguagePackOnboarding: { [weak self] pair in self?.showOnboarding(pair: pair) },
            openEngineSettings: { [weak self] engine in
                self?.settingsNavigation.engine = engine
                self?.showSettings(tab: .engines)
            },
            openImage: { [weak self] request in
                guard let self, !isCapturing else { return }
                imageCapture.open(request)
            }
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
                                  clipboard: clipboard.status, clipboardActions: clipboard.settingsActions,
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
                permissionGuide: permissionGuide,
                trySample: { [weak self] in
                    guard let image = SampleTicket.image() else { return false }
                    self?.showImageWindow(image, origin: .sample, purpose: .selectText)
                    return true
                },
                tryTranslation: { [weak self] in
                    self?.onboardingWindow?.close()
                    self?.translateTextFromMenu()
                },
                installed: { [weak self] pair in
                    guard let self else { return }
                    if presenter?.isShown == true { controller.resumeAfterInstalling(pair) }
                    if let imageWindow, imageWindow.window?.isVisible == true {
                        imageWindow.translation.controller.resumeAfterInstalling(pair)
                    }
                },
                done: { [weak self] in self?.onboardingWindow?.close() }
            ), sizesToContent: true
        )
        onboardingWindow = window
        window.center()
        bringToFront(window)
    }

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

    private func makeStatusItem() -> NSStatusItem? {
        #if DEBUG
        guard PreviewSnapshots.shouldShowMenuBarIcon(isPreview: PreviewSnapshots.isPreviewProcess) else { return nil }
        #endif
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
        selectionFloat.refreshAppearance()
        snip.pins.refresh()
    }

    private func setInterfaceLanguage(_ language: InterfaceLanguage) {
        InterfaceLocale.shared.language = language
        selectionFloat.refreshAppearance()
        snip.pins.refresh()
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

    @objc private func showClipboardFromMenu() { clipboard.toggle() }

    @objc private func showUpdate() {
        if updater.channel == .release { updater.check() }
        else { showSettings(tab: .updates) }
    }

    private func refreshUpdateItem() {
        let reminder = updater.availableVersion != nil || updater.progress?.stage == .ready
        updateItem.title = updater.actionTitle
        updateItem.isEnabled = updater.channel != .release || updater.canOpen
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
        for (item, action, icon) in [(snipItem, #selector(startSnip), "crop"), (pinItem, #selector(pinClipboardFromMenu), "pin"),
                                     (pinsItem, #selector(togglePins), "eye"), (clickableItem, #selector(makePinsClickable), "cursorarrow.click")] {
            item.target = self
            item.action = action
            item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        }
        clickableItem.title = UIStrings.Menu.makePinsClickable
        menu.addItem(snipItem)
        menu.addItem(menuItem(UIStrings.Menu.translateImage, #selector(translateImageFromMenu), icon: "viewfinder"))
        menu.addItem(menuItem(UIStrings.Menu.selectImageText, #selector(selectImageTextFromMenu), icon: "text.viewfinder"))
        menu.addItem(menuItem(UIStrings.Menu.openImage, #selector(chooseImage), key: "o", icon: "photo"))
        clipboardTextItem.title = UIStrings.Menu.selectClipboardText
        clipboardTextItem.target = self
        clipboardTextItem.action = #selector(selectClipboardTextFromMenu)
        clipboardTextItem.image = NSImage(systemSymbolName: "text.below.photo", accessibilityDescription: nil)
        clipboardImageItem.image = NSImage(systemSymbolName: "clipboard", accessibilityDescription: nil)
        reopenItem.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
        forgetItem.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        clipboardImageItem.target = self
        clipboardImageItem.action = #selector(translateClipboardImageFromMenu)
        historyItem.target = self
        historyItem.action = #selector(showClipboardFromMenu)
        historyItem.image = NSImage(systemSymbolName: "list.clipboard", accessibilityDescription: nil)
        menu.addItem(historyItem)
        menu.addItem(pinItem)
        menu.addItem(clipboardImageItem)
        menu.addItem(clipboardTextItem)
        reopenItem.target = self
        reopenItem.action = #selector(reopenLastCapture)
        menu.addItem(reopenItem)
        forgetItem.target = self
        forgetItem.action = #selector(forgetLastCapture)
        menu.addItem(forgetItem)
        menu.addItem(pinsItem)
        menu.addItem(clickableItem)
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

    @objc private func debugHover() {
        if let trigger = environment.trigger as? StubTriggerMonitor, let handler = trigger.handler {
            handler(HotkeyEvent(.primary, at: debugPoint))
        } else {
            controller.translate(at: debugPoint)
        }
    }

    @objc private func debugFallback() {
        if environment.trigger is StubTriggerMonitor, PreviewSnapshots.activeScene == "fallback" {
            controller.translate(SourceText(text: LookupSample.sentence, origin: .selection), at: debugPoint, engine: .googleCloud)
            return
        }
        controller.translate(SourceText(text: LookupSample.sentence, origin: .selection), at: debugPoint, engine: .apple)
        controller.send(.event(.fellBack(from: .googleCloud, to: .apple, reason: .timeout), generation: controller.model.generation))
    }

    @objc private func debugError() {
        controller.translate(SourceText(text: LookupSample.sentence, origin: .selection), at: debugPoint, target: "ja", engine: .apple)
        controller.send(.failed(.languagePackMissing(LanguagePair(source: "en", target: "ja")), generation: controller.model.generation))
    }

    @objc private func debugNoText() {
        controller.send(.capturing)
        controller.present(debugPoint)
        controller.send(.captureFailed(.noText))
    }

    @objc private func debugImage() {
        let path = PreviewSnapshots.activeImage
        let file = path.flatMap { NSImage(contentsOfFile: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        guard let image = file ?? (try? StubImages.sample()) else { return }
        let capture = PreviewSnapshots.activeScene == "captured" && PreviewSnapshots.hasOutput
        showImageWindow(image, origin: capture ? .capture : .sample)
        if PreviewSnapshots.activeCompact {
            imageWindow?.window?.setContentSize(NSSize(width: 640, height: 400))
        }
    }

    private var examplePicker: NSWindow?
    private let debugToast = WritingToast()

    fileprivate var debugSceneReady: Bool {
        let doc = imageWindow?.translation
        switch PreviewSnapshots.activeScene {
        case "pick", "pickText": return doc?.phase == .selectable
        case "pickSelected": return doc?.selection?.text == SampleTicket.reference
        case "pickCopied": return doc?.selection?.text == SampleTicket.reference && doc?.selectionFeedback.success == true
        case "ticket": return doc?.canSave == true && doc?.failedCount == 0
        case "hover", "inputResult":
            return !PreviewSnapshots.activeRealTranslation || controller.displayed.phase == .done
        default: return true
        }
    }

    static func makePreview(automatic: Bool) -> AppDelegate {
        var environment: AppEnvironment = .stubbed()
        if PreviewSnapshots.activeRealOCR { environment.imageText = VisionImageTextReader() }
        guard let defaults = UserDefaults(suiteName: PreviewSandbox.name) else { exit(70) }
        let store = SettingsStore(defaults: defaults)
        if automatic {
            let scene = PreviewSnapshots.activeScene
            if let theme = PreviewSnapshots.activeTheme.flatMap(ColorTheme.init(rawValue:)) {
                store.colorTheme = theme
            }
            let kind = PreviewSnapshots.activeEngine.flatMap(EngineKind.init(rawValue:))
                ?? (scene == "hover" || scene?.hasPrefix("pick") == true ? .apple : .claudeCode)
            store.chooseEngine(PreviewSnapshots.activeRealTranslation ? .apple : kind)
            switch scene {
            case "imageText", "imageEdit": store.imageViewMode = .text
            case "imageSingle": store.imageViewMode = .translated
            case "apiKey":
                store.settings.engines.apiKey.baseURL = "https://api.openai.com/v1"
                store.settings.engines.apiKey.model = "gpt-6-luna"
            default: break
            }
            store.hasShownOnboarding = true
        }
        Theme.current = store.colorTheme
        InterfaceLocale.shared.language = store.interfaceLanguage
        return AppDelegate(environment: environment, store: store, pasteboard: PreviewSandbox.board)
    }

    fileprivate func startPreviewSession() {
        configureLaunch(scheduleSnapshots: false)
    }

    fileprivate func tearDownPreviewSession() {
        HUDTooltipController.shared.dismissImmediately()
        permissionGuide.dismiss()
        NotificationCenter.default.removeObserver(self)
        setupTask?.cancel()
        setupTask = nil
        debugTasks.forEach { $0.cancel() }
        debugTasks.removeAll()
        triggerRetry?.invalidate()
        triggerRetry = nil
        environment.trigger.stop()
        KeyRecorder.cancelRecording()
        store.onThemeChange = nil
        store.onResetRecognition = nil
        store.onLanguageChange = nil
        store.onShortcutChange = nil
        store.onSpeechChange = nil
        store.onChange = nil
        store.onRetentionChange = nil
        clipboard.recorder.stop()
        workspace.forget()
        snip.pins.closeAll()
        updater.onChange = nil
        updater.showProgress = nil
        controller.close()
        selectionFloat.stop()
        presenter?.invalidate()
        presenter = nil
        imageWindow?.cancelPreviewTasks()
        imageWindow?.translation.close()
        closePreviewWindow(imageWindow?.window)
        imageWindow = nil
        closePreviewWindow(settingsWindow)
        settingsWindow = nil
        closePreviewWindow(onboardingWindow)
        onboardingWindow = nil
        examplePicker?.orderOut(nil)
        examplePicker?.close()
        examplePicker?.contentView = nil
        examplePicker = nil
        for window in NSApp.windows where window is SelectionFloatWindow { window.orderOut(nil) }
        for window in NSApp.windows where window.isVisible && (window is FloatingPanel || window is any PreviewCapturable || window.styleMask.contains(.titled)) {
            closePreviewWindow(window)
        }
    }

    private func closePreviewWindow(_ window: NSWindow?) {
        guard let window else { return }
        window.orderOut(nil)
        window.close()
        window.contentViewController = nil
    }

    private func runDebugScene() {
        let scene = PreviewSnapshots.activeScene
        if PreviewSnapshots.activeCompact {
            PopoverSize.shared.width = 320
            PopoverSize.input.width = 380
        }
        if let dark = PreviewSnapshots.activeDark {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        }
        switch scene {
        case "region", "regionSelection", "regionText", "regionWord", "regionTextSelection":
            guard self.environment.trigger is StubTriggerMonitor else { return }
            let name = scene ?? ""
            examplePicker = RegionPicker.preview(withSelection: name.hasSuffix("Selection"),
                                                 purpose: name.hasPrefix("regionText") || name == "regionWord" ? .selectText : .translate,
                                                 word: name == "regionWord" ? "Trigger" : nil)
            examplePicker?.center()
            if !PreviewSnapshots.stage(examplePicker) { examplePicker?.makeKeyAndOrderFront(nil) }
        case "regionCopied" where self.environment.trigger is StubTriggerMonitor:
            copyToast.show(SampleTicket.reference, succeeded: true, at: NSPoint(x: NSScreen.main?.frame.midX ?? 400, y: NSScreen.main?.frame.midY ?? 300))
        case "regionPicked":
            guard self.environment.trigger is StubTriggerMonitor, let image = try? StubImages.sample() else { return }
            let region = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            let lines = StubImages.screenText(width: region.width).lines(in: region)
            showImageWindow(image, purpose: .selectText, head: CaptureHead(
                reader: RegionReader(ready: lines, pending: nil, direct: self.environment.imageText), word: CGPoint(x: 70, y: 147)
            ))
        case "snipHover", "snipDetect", "snipLoupe", "snipSelection", "snipArmed",
             "annotate", "annotateText", "annotateRedact", "annotateSpotlight", "annotateMeasure",
             "annotateTooltip", "annotateTooltipBelow",
             "pin", "pinText", "pinColor", "pinThumbnail", "pinClickThrough", "pinReading", "pinError":
            guard self.environment.trigger is StubTriggerMonitor, let name = scene else { return }
            examplePicker = snip.preview(name)
            examplePicker?.center()
            if !PreviewSnapshots.stage(examplePicker) { examplePicker?.makeKeyAndOrderFront(nil) }
        case "clips", "clipsSearch", "clipsCategory", "clipsPrivate", "clipsActions", "clipsSelection", "clipsPreview", "clipsSave", "clipsBlanks",
             "clipsAI", "clipsAIError", "clipsTranslate", "clipsOff", "clipsEmpty", "clipsNoMatch", "clipsPaused", "clipsDenied", "clipsDeleted", "clipsQueue",
             "library", "libraryEmpty", "libraryEdit", "libraryCategory", "libraryPrivate",
             "clipImport", "clipImportError", "clipExport", "clipExportPlain":
            guard self.environment.trigger is StubTriggerMonitor, let name = scene else { return }
            examplePicker = if name.hasPrefix("library") { ClipLibraryPreview.window(for: name) }
                else if name.hasPrefix("clipImport") || name.hasPrefix("clipExport") { ClipTransferPreview.window(for: name) }
                else { ClipPanelPreview.window(for: name) }
            examplePicker?.center()
            if !PreviewSnapshots.stage(examplePicker) { examplePicker?.makeKeyAndOrderFront(nil) }
        case "clipboard", "clipboardEnd", "clipboardOff":
            guard self.environment.trigger is StubTriggerMonitor else { return }
            store.settings.clipboard.isOn = scene != "clipboardOff"
            showSettings(tab: .clipboard)
        case "pinEmpty" where self.environment.trigger is StubTriggerMonitor:
            snip.pinClipboard(at: debugPoint)
        case "hover": debugHover()
        case "selectionFloat" where self.environment.trigger is StubTriggerMonitor:
            selectionFloat.showPreview()
        case "command" where self.environment.trigger is StubTriggerMonitor:
            controller.translate(SourceText(text: "Open", origin: .selection), at: debugPoint,
                                 source: "en", target: "zh-Hans", engine: .apple)
        case "emptyCapture": reopenLastCapture()
        case "edit":
            debugHover()
            debugTasks.append(Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
                self?.controller.editOriginal()
            })
        case "term", "chatGPTSlow", "chatGPTError":
            guard self.environment.trigger is StubTriggerMonitor else { return }
            PopoverSize.shared.heightIsFixed = true
            controller.translate(SourceText(text: scene == "term" ? "Glossa" : LookupSample.word, origin: .selection),
                                 at: debugPoint, source: "en", target: "zh-Hans", engine: .chatGPT)
        case "slow" where self.environment.trigger is StubTriggerMonitor:
            controller.translate(SourceText(text: LookupSample.sentence, origin: .selection),
                                 at: debugPoint, engine: .googleCloud)
        case "input": translateTextFromMenu()
        case "inputRetained":
            guard environment.trigger is StubTriggerMonitor else { return }
            controller.enterText(at: debugPoint)
            controller.updateDraft(TranslationDraft(text: LookupSample.sentence, engine: .chatGPT))
            controller.translate(at: debugPoint, selectionOnly: true)
        case "inputNarrow", "inputResult", "inputSlow", "inputError":
            guard self.environment.trigger is StubTriggerMonitor else { return }
            if scene == "inputNarrow" { PopoverSize.input.width = 380 }
            controller.enterText(at: debugPoint)
            if scene == "inputResult" || scene == "inputNarrow" {
                controller.updateDraft(TranslationDraft(text: "苹果", engine: .apple))
            } else {
                controller.submitDraft(LookupSample.word, source: nil, target: nil, engine: .chatGPT)
            }
        case "inputPaste", "inputPasteFailed":
            guard self.environment.trigger is StubTriggerMonitor else { return }
            controller.enterText(at: debugPoint, pastingInto: PasteTarget(appName: "Orca") { _ in .refused })
            controller.updateDraft(TranslationDraft(text: "苹果", engine: .apple))
            if scene == "inputPasteFailed" { controller.translateDraft() }
        case "writing", "written", "writeKept", "writeBack", "writeHint":
            let state: WritingToast.State = switch scene {
            case "writing": .working
            case "written": .replaced(.gemini, choices: [.apple, .gemini])
            case "writeBack": .restored
            case "writeHint": .hint(UIStrings.Writing.needsSelection)
            default: .kept(UIStrings.Writing.fieldChanged, copy: .translation("Apple"))
            }
            debugToast.show(state, at: CGRect(origin: debugPoint, size: .zero))
        case "wideHover":
            guard self.environment.trigger is StubTriggerMonitor else { return }
            PopoverSize.shared.width = 820
            debugHover()
        case "shortcuts", "shortcutsConflict", "shortcutsConflictEnd", "shortcutsEnd": showSettings(tab: .shortcuts)
        case "noShortcuts" where self.environment.trigger is StubTriggerMonitor:
            store.settings.triggers = .unassigned
            showSettings(tab: .shortcuts)
        case "screenshots", "screenshotsEnd": showSettings(tab: .capture)
        case "speech": showSettings(tab: .speech)
        case "speechInstalled":
            guard self.environment.trigger is StubTriggerMonitor else { return }
            store.settings.speech.preferredPackId = SpeechCatalog.highFidelityPackId
            store.settings.speech.rate = .slow
            showSettings(tab: .speech)
        case "privacy": showSettings(tab: .privacy)
        case "updates": showSettings(tab: .updates)
        case "updateIdle", "updateDownload", "updateReady":
            updater.previewUpdate(scene)
            showSettings(tab: .updates)
        case "long":
            controller.translate(SourceText(text: LookupSample.passage, origin: .selection),
                                 at: debugPoint, engine: .apple)
        case "fallback": debugFallback()
        case "languagePack": debugError()
        case "noText": debugNoText()
        case "imageEdit" where self.environment.trigger is StubTriggerMonitor:
            debugImage()
            debugTasks.append(Task { [weak document = imageWindow?.translation] in
                do { try await Task.sleep(for: .milliseconds(950)) } catch { return }
                guard let document, document.canCorrect, document.blocks.indices.contains(1) else { return }
                document.draft = .init(index: 1, side: .translated, text: "指向一句话，按 F5 查看译文。")
            })
        case "pick", "pickText", "pickEdit", "pickSelected", "pickCopied", "pickSlow", "pickEmpty", "pickError", "ticket":
            guard self.environment.trigger is StubTriggerMonitor, let image = SampleTicket.image() else { return }
            showImageWindow(image, purpose: scene == "ticket" ? .translate : .selectText)
            if PreviewSnapshots.activeCompact {
                imageWindow?.window?.setContentSize(NSSize(width: 640, height: 400))
            }
            if scene == "pickText" || scene == "pickEdit" { imageWindow?.translation.setViewMode(.text) }
            if scene == "pickEdit" {
                debugTasks.append(Task { [weak document = imageWindow?.translation] in
                    document?.startIfNeeded()
                    await document?.task?.value
                    guard let document, document.canCorrect, let first = document.blocks.first else { return }
                    document.draft = .init(index: 0, side: .original, text: first.originalText)
                })
            }
            if scene == "pickSelected" || scene == "pickCopied" {
                imageWindow?.previewWord(copy: scene == "pickCopied")
            }
        case "image", "imageText", "imageSingle", "captured", "imageEmpty", "imageError", "imageSlow": debugImage()
        case "settings": showSettings(tab: .general)
        case "engines": showSettings(tab: .engines)
        case "chatGPT":
            guard self.environment.trigger is StubTriggerMonitor else { return }
            settingsNavigation.engine = .chatGPT
            showSettings(tab: .engines)
        case "apiKey":
            guard self.environment.trigger is StubTriggerMonitor else { return }
            settingsNavigation.engine = .apiKey
            showSettings(tab: .engines)
        case "claudeCode":
            guard self.environment.trigger is StubTriggerMonitor else { return }
            settingsNavigation.engine = .claudeCode
            showSettings(tab: .engines)
        case "googleCloud":
            settingsNavigation.engine = .googleCloud
            showSettings(tab: .engines)
        case "gemini", "trialSlow", "trialError", "trialResult":
            guard self.environment.trigger is StubTriggerMonitor else { return }
            settingsNavigation.engine = .gemini
            showSettings(tab: .engines)
        case "onboarding", "onboardingReady", "onboardingDisk", "onboardingRelocated": showOnboarding()
        case "accessibilityGuide", "accessibilityPicker", "screenGuide":
            guard environment.trigger is StubTriggerMonitor else { return }
            permissionGuide.preview(scene: scene)
        default: break
        }
    }

    @objc private func debugAppearance() {
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        NSApp.appearance = NSAppearance(named: isDark ? .aqua : .darkAqua)
    }
    #endif
}

#if DEBUG
@MainActor
final class PreviewBatchRunner: NSObject, NSApplicationDelegate {
    private var activeDelegate: AppDelegate?
    private var batchTask: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        PreviewSnapshots.printLaunchBanner()
        guard let manifest = ProcessInfo.processInfo.environment["GLOSSA_PREVIEW_BATCH"], !manifest.isEmpty else {
            FileHandle.standardError.write(Data("Missing GLOSSA_PREVIEW_BATCH manifest.\n".utf8))
            NSApp.terminate(nil)
            return
        }
        let jobs: [PreviewSnapshots.Job]
        do {
            jobs = try PreviewSnapshots.loadBatch(from: manifest)
        } catch {
            FileHandle.standardError.write(Data("Invalid preview batch manifest: \(error)\n".utf8))
            NSApp.terminate(nil)
            return
        }
        batchTask = Task { [weak self] in
            guard let self else { return }
            await self.run(jobs)
            PreviewSnapshots.setActiveConfiguration(nil)
            NSApp.terminate(nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        batchTask?.cancel()
        batchTask = nil
        activeDelegate?.tearDownPreviewSession()
        activeDelegate = nil
        PreviewSnapshots.setActiveConfiguration(nil)
        PreviewSandbox.cleanUp()
    }

    private func run(_ jobs: [PreviewSnapshots.Job]) async {
        for job in jobs {
            guard !Task.isCancelled else { break }
            let configuration = PreviewSnapshots.Configuration.resolve(job)
            PreviewSnapshots.setActiveConfiguration(configuration)
            PopoverSize.shared.resetToDefaults()
            PopoverSize.input.resetToDefaults()
            PreviewSandbox.reset()
            NSApp.appearance = configuration.dark.flatMap { NSAppearance(named: $0 ? .darkAqua : .aqua) }

            let delegate = AppDelegate.makePreview(automatic: true)
            activeDelegate = delegate
            delegate.startPreviewSession()

            let appearanceLabel = configuration.dark == true ? "dark" : (configuration.dark == false ? "light" : "auto")
            await PreviewSnapshots.captureFrames(
                output: job.output,
                times: configuration.times,
                label: "\(job.scene)-\(appearanceLabel)"
            ) { [weak delegate] in
                delegate?.debugSceneReady ?? false
            }

            delegate.tearDownPreviewSession()
            activeDelegate = nil
            // WHY: Drain any queued main-thread teardown before the next appearance/window starts.
            try? await Task.sleep(for: .milliseconds(30))
        }
        PopoverSize.shared.resetToDefaults()
        PopoverSize.input.resetToDefaults()
    }
}
#endif
