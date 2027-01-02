import GlossaCore
import ServiceManagement
import SwiftUI

enum SettingsTab: CaseIterable, Hashable {
    case general, shortcuts, capture, clipboard, engines, speech, privacy, updates

    var title: String {
        switch self {
        case .general: UIStrings.Settings.general
        case .shortcuts: UIStrings.text("Shortcuts", "快捷键")
        case .capture: UIStrings.text("Capture & Pins", "截图与贴图")
        case .clipboard: UIStrings.text("Clipboard", "剪贴板")
        case .engines: UIStrings.Settings.engines
        case .speech: UIStrings.text("Read Aloud", "朗读")
        case .privacy: UIStrings.Settings.privacy
        case .updates: UIStrings.text("Software Update", "软件更新")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .shortcuts: "keyboard"
        case .capture: "viewfinder"
        case .clipboard: "list.clipboard"
        case .engines: "character.bubble"
        case .speech: "speaker.wave.2"
        case .privacy: "hand.raised"
        case .updates: "arrow.down.circle"
        }
    }
}

@MainActor
@Observable
final class SettingsNavigation {
    var tab: SettingsTab = .general
    var engine: EngineKind?
}

private struct SettingsTabs: View {
    let navigation: SettingsNavigation
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var distinguish
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let tabs = SettingsTab.allCases
        let rowHeight: CGFloat = 34
        let spacing: CGFloat = 5
        let index = tabs.firstIndex(of: navigation.tab) ?? 0
        VStack(spacing: spacing) {
            ForEach(tabs, id: \.self) { tab in
                let selected = navigation.tab == tab
                Button {
                    guard navigation.tab != tab else { return }
                    navigation.engine = nil
                    navigation.tab = tab
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: tab.symbol).frame(width: 21)
                        Text(tab == .updates ? UIStrings.text("Updates", "软件更新") : tab.title).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .font(.system(size: Theme.FontSize.base, weight: selected ? .semibold : .regular))
                    .padding(.horizontal, 10)
                    .frame(height: rowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(ToolButtonStyle(selected: selected, drawsSelection: false))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .background(alignment: .top) {
            let shape = RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
            shape.fill(Theme.selected)
                .overlay(shape.strokeBorder(contrast == .increased || distinguish ? Theme.ring : .clear))
                .frame(height: rowHeight)
                .offset(y: CGFloat(index) * (rowHeight + spacing))
                .animation(reducedMotion ? nil : Theme.Motion.selection, value: index)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

struct SettingsView: View {
    let store: SettingsStore
    let environment: AppEnvironment
    let workspace: ImageWorkspace
    let updater: Updater
    var clipboard = ClipStatus()
    var clipboardActions = ClipSettingsActions()
    @Bindable var navigation: SettingsNavigation
    let recordingChanged: (Bool) -> Void
    var openOnboarding: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    AppMark(size: 38)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(UIStrings.appName).font(.system(size: Theme.FontSize.lg, weight: .semibold))
                        Text(Self.version)
                            .font(.system(size: Theme.FontSize.xs))
                            .foregroundStyle(Theme.mutedForeground)
                            .textSelection(.enabled)
                    }
                }
                .padding(.leading, 6)
                .padding(.bottom, 17)
                SettingsTabs(navigation: navigation)
                Spacer()
                Button(action: openOnboarding) {
                    Label(UIStrings.text("Setup Guide", "使用指南"), systemImage: "questionmark.circle")
                        .padding(.horizontal, 11)
                        .frame(height: 32)
                }.buttonStyle(ToolButtonStyle())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 16)
            .frame(width: 174)
            Divider().overlay(Theme.border)
            VStack(alignment: .leading, spacing: 0) {
                Text(navigation.tab.title)
                    .font(.system(size: Theme.FontSize.xl, weight: .semibold))
                    .padding(.horizontal, 24)
                    .padding(.top, 23)
                    .accessibilityAddTraits(.isHeader)
                    .id(navigation.tab)
                    .transition(Theme.Motion.reveal(reducedMotion: reducedMotion))
                ZStack(alignment: .topLeading) {
                    ScrollView {
                        page
                            .padding(.horizontal, 24)
                            .padding(.vertical, 18)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .defaultScrollAnchor(Self.scrollStart)
                    .id(navigation.tab)
                    .transition(.asymmetric(insertion: .offset(y: 4), removal: .identity))
                }
                .animation(reducedMotion ? nil : Theme.Motion.feedback, value: navigation.tab)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: Self.width, height: 566)
        .background(Theme.background)
        .foregroundStyle(Theme.foreground)
        .tint(Theme.link)
        .textFieldStyle(.roundedBorder)
    }

    // WHY: A snapshot cannot scroll. Scenes ending in End show the lower half of a long page.
    private static var scrollStart: UnitPoint {
        #if DEBUG
        if PreviewSnapshots.activeScene?.hasSuffix("End") == true { return .bottom }
        #endif
        return .top
    }

    @ViewBuilder private var page: some View {
        switch navigation.tab {
        case .general:
            GeneralSettings(store: store, engines: environment.engines, openOnboarding: openOnboarding) { engine in
                navigation.engine = engine
                navigation.tab = .engines
            }
        case .shortcuts: ShortcutSettings(store: store, recordingChanged: recordingChanged)
        case .capture: CaptureSettings(store: store, workspace: workspace)
        case .clipboard: ClipboardSettings(store: store, status: clipboard, actions: clipboardActions)
        case .engines:
            EngineSettingsView(store: store, environment: environment, openOnboarding: openOnboarding,
                               selection: $navigation.engine)
        case .speech:
            SpeechSettings(store: store, environment: environment) { engine in
                navigation.engine = engine
                navigation.tab = .engines
            }
        case .privacy: PrivacySettings(store: store)
        case .updates: UpdateSettings(updater: updater, version: Self.version)
        }
    }

    static let width: CGFloat = 724
    private static var version: String {
        guard Bundle.main.bundleIdentifier != LaunchContext.previewID,
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else {
            return UIStrings.text("Preview", "预览版")
        }
        let release = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let number = UIStrings.text("Build ", "构建 ") + build
        return release == nil || release == "0.0.0" ? number : "\(release ?? "") · \(number)"
    }
}

private struct GeneralSettings: View {
    @Bindable var store: SettingsStore
    let engines: any EngineProviding
    var openOnboarding: () -> Void
    var configure: (EngineKind) -> Void
    @ViewState private var pendingEngine: EngineKind?
    @ViewState private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @ViewState private var loginError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ThemePicker(selection: $store.colorTheme)
            ThemedSection {
                let title = UIStrings.text("Display language", "界面语言")
                ThemedRow(title, help: UIStrings.text("Changes menus and windows only. Your translation languages stay the same.", "只改菜单和窗口语言，不影响翻译语言。")) {
                    ThemedPopUp(title, value: store.interfaceLanguage.title, selection: $store.interfaceLanguage) {
                        ForEach(InterfaceLanguage.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.fixedSize()
                }
                Divider().overlay(Theme.border)
                ThemedRow(UIStrings.Settings.launchAtLogin, help: loginError) {
                    // WHY: Swift 6.3 can crash compiling direct method references as Binding setters (swiftlang/swift#82491).
                    Toggle(UIStrings.Settings.launchAtLogin, isOn: Binding(get: { launchAtLogin }, set: { setLaunchAtLogin($0) }))
                        .labelsHidden().toggleStyle(.switch).tint(Theme.control)
                }
            }
            ThemedSection(UIStrings.text("Translation", "翻译")) {
                ThemedRow(UIStrings.Settings.preferredEngine) {
                    if pendingEngine != nil { ProgressView().controlSize(.small) }
                    let preferred = store.settings.engines.preferred
                    ThemedPopUp(UIStrings.Settings.preferredEngine, value: UIStrings.Engines.name(preferred), engine: preferred, selection: Binding(
                        get: { store.settings.engines.preferred }, set: { pendingEngine = $0 })) {
                        ForEach(EngineKind.allCases, id: \.self) { kind in EngineLabel(kind: kind).tag(kind) }
                    }.fixedSize()
                }
                .task(id: pendingEngine) {
                    guard let kind = pendingEngine else { return }
                    let settings = store.settings.engines
                    let status = await engines.status(of: kind, settings: settings)
                    guard !Task.isCancelled, pendingEngine == kind else { return }
                    pendingEngine = nil
                    guard settings == store.settings.engines else { return }
                    if status == .ready { store.chooseEngine(kind) }
                    else { configure(kind) }
                }
                Divider().overlay(Theme.border)
                let writing = UIStrings.Settings.writingEngine
                ThemedRow(writing, help: UIStrings.Settings.writingEngineHelp) {
                    let engine = store.settings.engines.writing
                    ThemedPopUp(writing, value: engine.map(UIStrings.Engines.name) ?? UIStrings.Settings.sameAsDefault, engine: engine,
                                selection: Binding(get: { store.settings.engines.writing }, set: { store.settings.engines.writing = $0 })) {
                        Text(UIStrings.Settings.sameAsDefault).tag(EngineKind?.none)
                        ForEach(EngineKind.allCases, id: \.self) { kind in EngineLabel(kind: kind).tag(EngineKind?.some(kind)) }
                    }.fixedSize()
                }
                Divider().overlay(Theme.border)
                ThemedRow(UIStrings.text("Offline languages", "离线语言包")) {
                    Button(UIStrings.Engines.name(.apple)) { configure(.apple) }.buttonStyle(SecondaryButtonStyle())
                }
                Divider().overlay(Theme.border)
                ThemedRow(UIStrings.Settings.setUpRow, help: UIStrings.text("Manage text and screen access and download offline language packs.", "管理取词和截图权限，安装离线翻译语言包。")) {
                    Button(UIStrings.Settings.openSetUp, action: openOnboarding).buttonStyle(SecondaryButtonStyle())
                }
            }
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        #if DEBUG
        if Bundle.main.bundleIdentifier == LaunchContext.previewID {
            launchAtLogin = enabled
            return
        }
        #endif
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchAtLogin = enabled
            loginError = nil
        } catch {
            loginError = error.localizedDescription
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

struct ShortcutSection {
    let title: String
    let actions: [HotkeyAction]

    // WHY: The second lookup key sits under the first one, so it never opens a row of its own.
    var rows: [HotkeyAction] { actions.filter { $0 != .anywhere } }

    @MainActor static var all: [ShortcutSection] {
        [ShortcutSection(title: UIStrings.text("Translate", "翻译"),
                         actions: [.primary, .anywhere, .input, .replace, .image, .selectText, .reopen]),
         ShortcutSection(title: UIStrings.text("Capture and pins", "截图与贴图"),
                         actions: [.snip, .pin, .togglePins, .clickThrough]),
         ShortcutSection(title: UIStrings.text("Clipboard", "剪贴板"), actions: [.clipboard])]
    }
}

private struct ShortcutSettings: View {
    @Bindable var store: SettingsStore
    let recordingChanged: (Bool) -> Void
    @ViewState private var confirmReset = false
    @ViewState private var previous: HotkeyMap?
    @ViewState private var conflicts: [KeyChord: ShortcutConflict] = [:]
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        let keys = store.settings.triggers
        VStack(alignment: .leading, spacing: 18) {
            Label {
                Text(store.listeningKeys.isEmpty
                     ? UIStrings.text("Shortcuts are off. You can still translate and capture from the menu bar.",
                                      "快捷键已关闭，仍可从菜单栏翻译和截图。")
                     : UIStrings.text("Click a shortcut to change it. Hold Fn if your function keys control media.",
                                      "点一下快捷键就能改。如果功能键用来调音量或切歌，请同时按住 Fn。"))
            } icon: {
                Image(systemName: store.listeningKeys.isEmpty ? "menubar.rectangle" : "keyboard")
            }
            .font(.system(size: Theme.FontSize.sm))
            .foregroundStyle(Theme.mutedForeground)
            .fixedSize(horizontal: false, vertical: true)
            // WHY: The marked rows may be below the visible part of the page.
            if !conflicts.isEmpty {
                ShortcutWarning(text: conflicts.count == 1
                    ? UIStrings.text("One shortcut is also used elsewhere. It is marked below.", "1 个快捷键有冲突，已在下面标出。")
                    : UIStrings.text("\(conflicts.count) shortcuts are also used elsewhere. They are marked below.", "\(conflicts.count) 个快捷键有冲突，已在下面标出。"))
            }
            ForEach(ShortcutSection.all, id: \.title) { section in
                ThemedSection(section.title) {
                    ForEach(section.rows, id: \.self) { action in
                        if action != section.rows.first { Divider().overlay(Theme.border) }
                        row(action)
                    }
                }
            }
            HStack(spacing: 6) {
                if let previous, keys.isEmpty {
                    Button(UIStrings.text("Undo Clear", "撤销清除")) {
                        KeyRecorder.cancelRecording()
                        store.settings.triggers = previous
                        self.previous = nil
                    }.buttonStyle(SecondaryButtonStyle())
                } else {
                    Button(UIStrings.text("Clear All", "全部清除")) {
                        KeyRecorder.cancelRecording()
                        previous = keys
                        store.settings.triggers = .unassigned
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(keys.isEmpty)
                }
                Spacer(minLength: 0)
                let reset = UIStrings.text("Restore Defaults", "恢复默认快捷键")
                Button(reset) { confirmReset = true }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(keys == HotkeyMap())
                    .confirmationDialog(UIStrings.text("Restore default shortcuts?", "恢复默认快捷键？"),
                                        isPresented: $confirmReset, titleVisibility: .visible) {
                        Button(reset) {
                            KeyRecorder.cancelRecording()
                            store.settings.triggers = HotkeyMap()
                        }
                        Button(UIStrings.Popover.cancel, role: .cancel) {}
                    }
            }
        }
        .animation(reducedMotion ? nil : Theme.Motion.feedback, value: keys.isEmpty)
        .onChange(of: keys, initial: true) {
            if !keys.isEmpty { previous = nil }
            conflicts = store.shortcutConflicts()
        }
        // WHY: The other app may have been closed or changed meanwhile. Looked up on return to the window and never on a timer.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in conflicts = store.shortcutConflicts() }
    }

    @ViewBuilder private func row(_ action: HotkeyAction) -> some View {
        let keys = store.settings.triggers
        if action == .primary {
            VStack(alignment: .leading, spacing: 5) {
                shortcut(.primary)
                if keys[.primary] != nil || keys[.anywhere] != nil { shortcut(.anywhere) }
            }
        } else {
            shortcut(action, enabled: action != .reopen || store.keepsLastCapture)
        }
    }

    private func copy(for action: HotkeyAction) -> (title: String, help: String?) {
        switch action {
        case .primary: (UIStrings.Settings.triggerKey, UIStrings.Settings.triggerKeyHelp)
        case .anywhere: (UIStrings.Settings.anywhereKey, nil)
        case .input: (UIStrings.Settings.inputKey, UIStrings.Settings.inputKeyHelp)
        case .replace: (UIStrings.Settings.replaceKey, UIStrings.Settings.replaceKeyHelp)
        case .image: (UIStrings.Settings.imageKey, UIStrings.Settings.imageKeyHelp)
        case .selectText: (UIStrings.Image.selectText, UIStrings.text("Select text on your Mac, then copy or translate it.", "只在本机识别文字。选中后再决定复制还是翻译。"))
        case .reopen: (UIStrings.Menu.reopen, reopenHelp)
        case .snip: (UIStrings.text("Snip", "截图"), UIStrings.text("Freeze the screen, then copy, save, mark up or pin an area.", "定格屏幕，框选后复制、保存、标注或贴图。"))
        case .pin: (UIStrings.Menu.pinClipboard, UIStrings.text("Keep a copied image, text or color on screen. While snipping, pins the selected area.", "把复制的图片、文字或颜色贴在屏幕上。截图时按下会贴出选区。"))
        case .togglePins: (UIStrings.text("Hide or show pins", "隐藏或显示贴图"), nil)
        case .clipboard: (UIStrings.text("Clipboard history", "剪贴板历史"), UIStrings.text("Open what you copied earlier. Works once clipboard history is on.", "打开之前复制过的内容。开启剪贴板历史后才生效。"))
        case .clickThrough: (UIStrings.text("Click through a pin", "贴图鼠标穿透"), UIStrings.text("Lets clicks reach the app behind the pin under your pointer. Press again to undo.", "让点按穿过光标下的贴图，再按一次恢复。"))
        }
    }

    private func shortcut(_ action: HotkeyAction, enabled: Bool = true) -> some View {
        let (title, help) = copy(for: action)
        let keys = store.settings.triggers
        let chord = keys[action]
        let taken = keys.assigned.filter { $0 != chord }
        return KeyRecorder(chord: Binding(get: { store.settings.triggers[action] }, set: { store.settings.triggers[action] = $0 }),
                           title: title, help: enabled && chord?.typesCharacter == true ? UIStrings.Settings.printableKeyHelp : help,
                           addLabel: action == .anywhere ? UIStrings.Settings.addLookupKey : nil,
                           canRecord: enabled, taken: taken, conflict: chord.flatMap { conflicts[$0] }, ignoreConflict: {
                               guard let chord, let conflict = conflicts[chord] else { return }
                               store.ignoredConflicts.insert(conflict.id(on: chord))
                               conflicts[chord] = nil
                           }, recordingChanged: recordingChanged)
    }

    private var reopenHelp: String {
        if !store.keepsLastCapture { return UIStrings.text("Turn on “Keep recent captures” in Capture & Pins first.", "请先在「截图与贴图」中开启「保留最近截图」。") }
        if store.settings.triggers[.reopen]?.typesCharacter == true { return UIStrings.Settings.printableKeyHelp }
        return UIStrings.text("Reopen the last capture without scanning or translating it again.", "重新打开上次截图，不用再识字或翻译。")
    }
}

private struct CaptureSettings: View {
    @Bindable var store: SettingsStore
    let workspace: ImageWorkspace

    var body: some View {
        let auto = UIStrings.text("Copy image on Capture and Translate", "截图翻译时自动复制原图")
        let textCopy = UIStrings.text("Copy all text on Capture Text", "截图选词后自动复制全部文字")
        let keep = UIStrings.text("Keep recent captures", "保留最近截图")
        let detect = UIStrings.text("Detect windows under the pointer", "自动识别光标下的窗口")
        let pointer = UIStrings.text("Include the pointer when snipping", "截图时包含鼠标指针")
        let wide = UIStrings.text("Offer Display P3 colors", "取色时提供 Display P3")
        let spaces = UIStrings.text("Show pins on all Spaces", "在所有桌面显示贴图")
        let closes = UIStrings.text("Double-click closes a pin", "双击关闭贴图")
        let mode = UIStrings.text("Translate images in", "截图翻译视图")
        VStack(alignment: .leading, spacing: 18) {
            ThemedSection(UIStrings.text("Capture", "截图")) {
                ThemedRow(detect, help: UIStrings.text("Click once to select the highlighted window.", "点一下即可选中高亮的窗口。")) {
                    Toggle(detect, isOn: $store.settings.capture.detectsWindows).labelsHidden()
                }
                Divider().overlay(Theme.border)
                ThemedRow(wide, help: UIStrings.text("Shift in the magnifier then switches between RGB, HEX and Display P3.", "在放大镜里按 ⇧ 依次切换 RGB、HEX 和 Display P3。")) {
                    Toggle(wide, isOn: $store.settings.capture.offersDisplayP3).labelsHidden()
                }
                Divider().overlay(Theme.border)
                ThemedRow(pointer) { Toggle(pointer, isOn: $store.settings.capture.includesPointer).labelsHidden() }
                Divider().overlay(Theme.border)
                ThemedRow(UIStrings.text("Quick-save folder", "快速保存到"), help: (store.saveFolder.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath) {
                    Button(UIStrings.text("Choose…", "选择…"), action: chooseFolder).buttonStyle(SecondaryButtonStyle())
                }
                Divider().overlay(Theme.border)
                ThemedRow(keep, help: UIStrings.text("Kept in memory only. Quitting Keyling or choosing Off clears them.", "只保留在内存里。退出 Keyling 或选「关」就会清除。")) {
                    ThemedSegments(keep, selection: $store.recentCaptures,
                                   options: RecentCaptures.allCases.map { ($0, $0 == .off ? UIStrings.text("Off", "关") : "\($0.rawValue)") })
                }
            }.toggleStyle(.switch).tint(Theme.control)
            ThemedSection(UIStrings.text("Pins", "贴图")) {
                ThemedRow(spaces) { Toggle(spaces, isOn: $store.settings.capture.pinsFollowSpaces).labelsHidden() }
                Divider().overlay(Theme.border)
                ThemedRow(closes) { Toggle(closes, isOn: $store.settings.capture.doubleClickClosesPin).labelsHidden() }
            }.toggleStyle(.switch).tint(Theme.control)
            ThemedSection(UIStrings.text("Capture and Translate", "截图翻译")) {
                ThemedRow(mode) {
                    ThemedSegments(mode, selection: $store.imageViewMode, options: ImageViewMode.allCases.map { ($0, $0.title) })
                }
                Divider().overlay(Theme.border)
                ThemedRow(auto, help: UIStrings.text("Only replaces the clipboard on this Mac, even when no text is found.", "只替换这台 Mac 的剪贴板，没识别到文字也能粘贴原图。")) {
                    Toggle(auto, isOn: $store.copiesCaptures).labelsHidden()
                }
                Divider().overlay(Theme.border)
                ThemedRow(textCopy, help: UIStrings.text("Off by default. Only new captures replace this Mac’s clipboard, not pasted or reopened images.",
                                                         "默认关闭。开启后只有新截图会替换本机剪贴板，粘贴或重新打开的图片不会。")) {
                    Toggle(textCopy, isOn: $store.copiesCapturedText).labelsHidden()
                }
            }.toggleStyle(.switch).tint(Theme.control)
            if store.keepsLastCapture {
                let retention = workspace.retention
                ThemedSection {
                    ThemedRow(retention.title, help: retention.detail) {
                        Button(UIStrings.text("Forget Captures", "清除截图")) { workspace.forget() }
                            .buttonStyle(SecondaryButtonStyle())
                            .disabled(!workspace.hasCaptures)
                    }
                }
            }
            Label(UIStrings.text("Press Tab to switch between selecting text and translating. Hold Space to move, or Option to magnify.",
                                 "拖选时按 Tab 切换选词或翻译。按住空格移动选区，按住 ⌥ 放大边缘。"), systemImage: "viewfinder")
                .font(.system(size: Theme.FontSize.sm))
                .foregroundStyle(Theme.mutedForeground)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private extension CaptureSettings {
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = store.saveFolder
        panel.begin { [store] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { store.settings.capture.saveFolder = url.path(percentEncoded: false) }
        }
    }
}

private struct PrivacySettings: View {
    @Bindable var store: SettingsStore
    @ViewState private var cleared = false
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ThemedSection {
                ThemedRow(UIStrings.Settings.reuse, help: UIStrings.Settings.reuseDetail) {
                    Toggle(UIStrings.Settings.reuse, isOn: $store.reusesTranslations)
                        .labelsHidden().toggleStyle(.switch).tint(Theme.control)
                }
                if store.reusesTranslations {
                    Divider().overlay(Theme.border)
                    ThemedRow(UIStrings.text("In-memory translations", "临时译文")) {
                        Button(cleared ? UIStrings.text("Cleared", "已清除") : UIStrings.text("Clear Now", "立即清除")) {
                            store.invalidateTranslations()
                            cleared = true
                        }.buttonStyle(SecondaryButtonStyle()).disabled(cleared)
                    }
                }
            }
            .animation(reducedMotion ? nil : Theme.Motion.feedback, value: store.reusesTranslations)
            .animation(reducedMotion ? nil : Theme.Motion.touch, value: cleared)
            .task(id: cleared) {
                guard cleared else { return }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                cleared = false
            }
            ThemedSection(UIStrings.text("On this Mac", "本机数据")) {
                Label(UIStrings.Settings.privacyNote, systemImage: "lock")
                Divider().overlay(Theme.border)
                Label(UIStrings.Settings.secretNote, systemImage: "key")
                Divider().overlay(Theme.border)
                Label(UIStrings.text("Clearing this won’t affect your clipboard, open windows, or saved images.",
                                     "清除后不会影响剪贴板、已打开的窗口和已保存的图片。"), systemImage: "clipboard")
            }
            .font(.system(size: Theme.FontSize.sm))
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
