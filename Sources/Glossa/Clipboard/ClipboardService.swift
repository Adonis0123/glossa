import AppKit
import GlossaCapture
import GlossaClipboard
import GlossaCore

// WHY: Joins the recorder to the windows. Panel, library and settings only see `ClipStoring`, `ClipStatus` and closures.
@MainActor
final class ClipboardService {
    struct Links {
        var pins: @MainActor () -> any PinBoarding
        var translator: @MainActor () -> Translator
        var openSettings: @MainActor (SettingsTab) -> Void
        var confirm: @MainActor (_ title: String, _ detail: String, _ succeeded: Bool) -> Void
    }

    static var folder: URL { URL.applicationSupportDirectory.appending(path: "Glossa/Clipboard", directoryHint: .isDirectory) }

    let status = ClipStatus()
    let recorder: ClipRecorder
    private let environment: AppEnvironment
    private let settings: SettingsStore
    private let links: Links
    private let delivery: ClipDelivery
    private let gate = ClipGate()
    private var hasLibrary = false
    private var hasWarned = false
    private var wasProtecting = false
    private var wasShowingPictures: Bool?
    // WHY: Where the user was when the panel opened. A paste goes there or nowhere.
    private var target: pid_t?

    private var history: ClipStore { recorder.history }
    private var preferences: ClipboardPreferences { settings.settings.clipboard }

    private lazy var queue = PasteQueue(paster: delivery.paster, load: { [weak self] in await self?.payload(of: $0) })
    private lazy var panel = ClipPanel(store: history, status: status, actions: panelActions)
    private lazy var pill = ClipQueuePill(store: history, status: status, skip: { [weak self] in self?.queue.skip() }, stop: { [weak self] in self?.queue.stop() },
                                               isFinished: { [weak self] in self?.queue.isFinished == true })
    private lazy var library = ClipLibraryWindow(store: history, actions: panelActions,
                                                 importFile: { [weak self] in self?.importFile() }, exportFile: { [weak self] in self?.exportFile() })

    init(environment: AppEnvironment, settings: SettingsStore, history: ClipStore, links: Links,
         pasteboard: NSPasteboard) {
        self.environment = environment
        self.settings = settings
        self.links = links
        recorder = ClipRecorder(status: status, history: history, watcher: ClipboardWatcher(pasteboard), reader: environment.imageText)
        delivery = ClipDelivery(history: history, paster: ClipPaster(pasteboard))
    }

    func start() {
        queue.onChange = { [weak self] in self?.status.queue = $0 }
        // WHY: The unlock ends with the lock, and the rest of the queue may be private.
        gate.onClose = { [weak self] in if self?.preferences.protectsPrivateItems == true { self?.queue.stop() } }
        panel.preferences = { [weak self] in self?.preferences ?? ClipboardPreferences() }
        preferencesChanged()
    }

    func preferencesChanged() {
        recorder.apply(preferences)
        // WHY: What was revealed before Touch ID was asked for must be covered now.
        if preferences.protectsPrivateItems, !wasProtecting {
            gate.close()
            if hasLibrary { library.model.cover() }
        }
        wasProtecting = preferences.protectsPrivateItems
        ClipPanelImages.readsFolders = preferences.showsFilePictures
        // WHY: The questions come now, right after the user's own click, and not later in the middle of a paste.
        if preferences.showsFilePictures, wasShowingPictures == false { ClipPanelImages.requestFolders() }
        wasShowingPictures = preferences.showsFilePictures
        guard preferences.isOn else {
            queue.stop()
            panel.hide()
            return
        }
        panel.prepare()
        pill.prepare()
    }

    // WHY: The queue goes on without a clip it cannot load. A missing file is worth a word, or the user believes it was pasted.
    private func payload(of id: Clip.ID) async -> [PasteboardItemSnapshot]? {
        do { return try await delivery.payload(of: id) } catch {
            // WHY: A queue may outlive the unlock. Neither a stopped one nor a private item may put a file name on the screen.
            guard !Task.isCancelled else { return nil }
            failed(await isPrivate(id) ? nil : error)
            return nil
        }
    }

    // WHY: False keeps Glossa open once, with the text that could not be saved on screen. On a full disk the second try must still quit.
    func finish() async -> Bool {
        queue.stop()
        panel.hide()
        await panel.model.finish()
        await recorder.settle()
        let isSaved = hasLibrary ? await library.finish() : true
        guard isSaved || hasWarned else {
            hasWarned = true
            openLibrary()
            return false
        }
        _ = await recorder.settleFiles()
        await history.finishRemovals()
        recorder.stop()
        return true
    }

    // WHY: A large picture takes a moment to store. The panel does not wait for it, and shows it when it arrives.
    private static let patience: Duration = .milliseconds(150)

    func toggle() {
        guard !panel.isShown else { return panel.hide() }
        target = NSWorkspace.shared.frontmostApplication?.processIdentifier
        Task {
            await recorder.settle(within: Self.patience)
            panel.show()
        }
    }

    func openLibrary(item: Clip.ID? = nil, category: ClipCategory.ID? = nil) { openLibrary { $0.open(item: item, category: category) } }

    private func openLibrary(_ choose: (ClipLibraryModel) -> Void) {
        panel.hide()
        recorder.open()
        hasLibrary = true
        library.protectsPrivateItems = { [weak self] in self?.preferences.protectsPrivateItems ?? true }
        library.open(choose)
    }

    private func importFile() {
        recorder.open()
        ClipTransferWindow.importFile(store: history)
    }

    private func exportFile() {
        recorder.open()
        Task {
            // WHY: A backup made now must hold what was typed last. If that cannot be stored, the library says so.
            if hasLibrary, await !library.finish() { return openLibrary() }
            ClipTransferWindow.exportFile(store: history, unlock: { [weak self] in await self?.unlock() ?? false })
        }
    }

    private var panelActions: ClipPanelActions {
        ClipPanelActions(
            paste: { [weak self] ids, style in self?.deliver { delivery throws(ClipFilesGone) in try await delivery.write(ids, style) } used: { ids } },
            pasteText: { [weak self] text in self?.deliver { $0.paster.write(text) } used: { [] } },
            startQueue: { [weak self] in self?.startQueue($0) },
            annotate: { [weak self] in self?.pin($0, annotating: true) },
            pinToScreen: { [weak self] in self?.pin($0, annotating: false) },
            openSettings: { [weak self] in
                self?.panel.hide()
                self?.links.openSettings(.engines)
            },
            openLibrary: { [weak self] in self?.openLibrary(item: $0, category: $1) },
            editCategory: { [weak self] category, deleting in self?.openLibrary { $0.open(page: category, deleting: deleting) } },
            copy: { [weak self] ids, style in
                guard let self else { return false }
                do throws(ClipFilesGone) {
                    guard try await delivery.write(ids, style) != nil else { return failed(copying: true) }
                } catch { return failed(error, copying: true) }
                Task { await self.recorder.change { try await $0.markUsed(ids, at: .now) } }
                return true
            },
            copyText: { [weak self] in self?.delivery.paster.write($0) },
            translate: { [weak self] in self?.translate($0) ?? .init { $0.finish() } },
            assistant: { [weak self] in self.flatMap { $0.assistant($0.settings.settings.engines.preferred) ?? $0.settings.readyAI.flatMap($0.assistant) } },
            suggester: { [weak self] in self.flatMap { $0.assistant($0.settings.settings.engines.preferred) } },
            unlock: { [weak self] in await self?.unlock() ?? false },
            recognizeText: { [weak self] in await self?.recorder.recognize($0) },
            showFilePictures: { [weak self] in self?.settings.settings.clipboard.showsFilePictures = true },
            turnOn: { [weak self] in self?.settings.settings.clipboard.isOn = true },
            shortcutConflict: { [weak self] in
                guard let settings = self?.settings, let chord = settings.settings.triggers[.clipboard] else { return nil }
                return settings.shortcutConflicts()[chord].map { "\(KeyChordFormatter.string(for: chord)): \($0.message)" }
            },
            setPaused: { [weak self] in self?.recorder.setPaused($0) },
            openAccessSettings: { Self.openAccessSettings() }
        )
    }

    var settingsActions: ClipSettingsActions {
        ClipSettingsActions(
            setPaused: { [weak self] in self?.recorder.setPaused($0) },
            openAccessSettings: { Self.openAccessSettings() },
            openShortcuts: { [weak self] in self?.links.openSettings(.shortcuts) },
            expiring: { [weak self] in await self?.recorder.expiring(under: $0) },
            clearHistory: { [weak self] in await self?.recorder.clear() ?? false },
            openLibrary: { [weak self] in self?.openLibrary() },
            importFile: { [weak self] in self?.importFile() },
            exportFile: { [weak self] in self?.exportFile() },
            refreshUsage: { [weak self] in self?.recorder.refreshUsage() }
        )
    }

    private func deliver(_ write: @escaping @MainActor (ClipDelivery) async throws(ClipFilesGone) -> Int?, used ids: () -> [Clip.ID]) {
        panel.hide()
        // WHY: Taken now. Finding a file may take a while, and the panel may be opened from another app meanwhile.
        let ids = ids(), target = target
        Task {
            let written: Int
            do throws(ClipFilesGone) {
                guard let count = try await write(delivery) else { failed(); return }
                written = count
            } catch { failed(error); return }
            if !ids.isEmpty { Task { await recorder.change { try await $0.markUsed(ids, at: .now) } } }
            await finishPaste(written, into: target)
        }
    }

    private func finishPaste(_ written: Int, into target: pid_t?) async {
        let copied = UIStrings.text("Copied", "已复制"), press = UIStrings.text("Press ⌘V to paste.", "按 ⌘V 粘贴。")
        guard preferences.pastesOnReturn else { return links.confirm(copied, press, true) }
        switch await delivery.paster.paste(written, isStillThere: { target == nil || NSWorkspace.shared.frontmostApplication?.processIdentifier == target }) {
        case .pasted: break
        case .copiedOnly:
            links.confirm(copied, environment.permissions.isGranted(.accessibility) ? press
                : UIStrings.text("Press ⌘V. Allow Accessibility to paste directly.", "按 ⌘V 粘贴。开启辅助功能后可直接粘贴。"), true)
        case .failed: failed()
        }
    }

    @discardableResult private func failed(_ missing: ClipFilesGone? = nil, copying: Bool = false) -> Bool {
        let detail = missing.flatMap { missing in
            missing.names.first.map { name in
                missing.isRefused ? UIStrings.text("macOS keeps Keyling from reading “\(name)”. Allow it in System Settings → Privacy & Security → Files & Folders.",
                                                   "macOS 未允许 Keyling 读取「\(name)」。请到系统设置 → 隐私与安全性 → 文件与文件夹里开启。")
                    : missing.names.count == 1 ? UIStrings.text("“\(name)” is gone or in the Trash.", "「\(name)」已删除或在废纸篓里。")
                    : UIStrings.text("“\(name)” and \(missing.names.count - 1) more are gone.", "「\(name)」等 \(missing.names.count) 个文件已经不在了。")
            }
        }
        links.confirm(copying ? UIStrings.text("Couldn’t copy", "没能复制") : UIStrings.text("Couldn’t paste", "没能粘贴"),
                      detail ?? UIStrings.text("Open the clipboard and try again.", "请打开剪贴板再试一次。"), false)
        return false
    }

    private func startQueue(_ ids: [Clip.ID]) {
        panel.hide()
        // WHY: Only Accessibility lets Glossa notice Command-V. Without it the queue would stay on its first clip.
        guard environment.permissions.isGranted(.accessibility) else {
            return links.confirm(UIStrings.text("Accessibility is off", "辅助功能未开启"),
                                 UIStrings.text("Pasting one by one needs it. Turn it on in System Settings.", "逐条粘贴需要它，请在系统设置中开启。"), false)
        }
        queue.start(ids)
        Task { await recorder.change { try await $0.markUsed(ids, at: .now) } }
    }

    // WHY: A pin reads a pasteboard. A private one keeps the user's clipboard as it is.
    private func pin(_ id: Clip.ID, annotating: Bool) {
        panel.hide()
        let point = PopoverPlacement.topLeftPoint(fromAppKit: NSEvent.mouseLocation, mainScreenHeight: NSScreen.screens.first?.frame.height ?? 0)
        Task {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let isPrivate = await isPrivate(id)
            guard let items = try? await history.payload(of: id), ClipPaster(board).write(items) != nil,
                  await links.pins().pin(from: board, at: point, annotating: annotating, isPrivate: isPrivate) else {
                return links.confirm(UIStrings.text("Couldn’t pin this", "这条内容贴不上"), UIStrings.text("The original may be gone.", "原文件可能已经不在。"), false)
            }
        }
    }

    private func isPrivate(_ id: Clip.ID) async -> Bool {
        let category = await history.clip(id)?.categoryID, folders = await history.categories()
        return category.map { id in folders.first { $0.id == id }?.isPrivate != false } ?? false
    }

    private func translate(_ text: String) -> AsyncThrowingStream<TranslationEvent, Error> {
        links.translator().translate(TranslationRequest(text: text, target: TargetLanguageRule.target(for: text)))
    }

    private func assistant(_ kind: EngineKind) -> ClipAssistant? {
        kind.isAI ? ClipAssistant(engine: environment.engines.engine(kind, settings: settings.settings.engines)) : nil
    }

    private func unlock() async -> Bool { preferences.protectsPrivateItems ? await gate.open() : true }

    private static func openAccessSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard") else { return }
        NSWorkspace.shared.open(url)
    }
}
