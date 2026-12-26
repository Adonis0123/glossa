import GlossaCore
import ServiceManagement
import SwiftUI

enum SettingsTab: CaseIterable, Hashable {
    case general, shortcuts, capture, engines, speech, privacy, updates

    var title: String {
        switch self {
        case .general: UIStrings.Settings.general
        case .shortcuts: UIStrings.text("Shortcuts", "快捷键")
        case .capture: UIStrings.text("Screenshots", "截图")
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
                        Spacer(minLength: 0)
                    }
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
                .overlay(shape.strokeBorder(contrast == .increased || distinguish ? Theme.ring : Theme.tintBorder))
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

    @ViewBuilder private var page: some View {
        switch navigation.tab {
        case .general:
            GeneralSettings(store: store, engines: environment.engines, openOnboarding: openOnboarding) { engine in
                navigation.engine = engine
                navigation.tab = .engines
            }
        case .shortcuts: ShortcutSettings(store: store, recordingChanged: recordingChanged)
        case .capture: CaptureSettings(store: store, workspace: workspace)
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
                    Picker(title, selection: $store.interfaceLanguage) {
                        ForEach(InterfaceLanguage.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.labelsHidden().fixedSize()
                }
                Divider().overlay(Theme.border)
                ThemedRow(UIStrings.Settings.launchAtLogin, help: loginError) {
                    // WHY: Swift 6.3 can crash compiling direct method references as Binding setters (swiftlang/swift#82491).
                    Toggle(UIStrings.Settings.launchAtLogin, isOn: Binding(get: { launchAtLogin }, set: { setLaunchAtLogin($0) }))
                        .labelsHidden().toggleStyle(.switch)
                }
            }
            ThemedSection(UIStrings.text("Translation", "翻译")) {
                ThemedRow(UIStrings.Settings.preferredEngine) {
                    if pendingEngine != nil { ProgressView().controlSize(.small) }
                    Picker(UIStrings.Settings.preferredEngine, selection: Binding(
                        get: { store.settings.engines.preferred }, set: { pendingEngine = $0 })) {
                        ForEach(EngineKind.allCases, id: \.self) { kind in Text(UIStrings.Engines.name(kind)).tag(kind) }
                    }.labelsHidden().fixedSize()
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
                    Picker(writing, selection: Binding(get: { store.settings.engines.writing }, set: { store.settings.engines.writing = $0 })) {
                        Text(UIStrings.Settings.sameAsDefault).tag(EngineKind?.none)
                        ForEach(EngineKind.allCases, id: \.self) { kind in Text(UIStrings.Engines.name(kind)).tag(EngineKind?.some(kind)) }
                    }.labelsHidden().fixedSize()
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

private struct ShortcutSettings: View {
    @Bindable var store: SettingsStore
    let recordingChanged: (Bool) -> Void
    @ViewState private var confirmReset = false
    @ViewState private var previous: TriggerKeys?
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        let keys = store.settings.triggers
        VStack(alignment: .leading, spacing: 9) {
            ThemedSection {
                VStack(alignment: .leading, spacing: 5) {
                    shortcut(\.primary, UIStrings.Settings.triggerKey, UIStrings.Settings.triggerKeyHelp)
                    if keys.primary != nil || keys.anywhere != nil {
                        shortcut(\.anywhere, UIStrings.Settings.anywhereKey, nil)
                    }
                }
                Divider().overlay(Theme.border)
                shortcut(\.input, UIStrings.Settings.inputKey, UIStrings.Settings.inputKeyHelp)
                Divider().overlay(Theme.border)
                shortcut(\.replace, UIStrings.Settings.replaceKey, UIStrings.Settings.replaceKeyHelp)
                Divider().overlay(Theme.border)
                shortcut(\.image, UIStrings.Settings.imageKey, UIStrings.Settings.imageKeyHelp)
                Divider().overlay(Theme.border)
                shortcut(\.selectText, UIStrings.Image.selectText,
                         UIStrings.text("Select text on your Mac, then copy or translate it.", "只在本机识别文字。选中后再决定复制还是翻译。"))
                Divider().overlay(Theme.border)
                shortcut(\.reopen, UIStrings.Menu.reopen, reopenHelp, enabled: store.keepsLastCapture)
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
                    .disabled(keys == TriggerKeys())
                    .confirmationDialog(UIStrings.text("Restore default shortcuts?", "恢复默认快捷键？"),
                                        isPresented: $confirmReset, titleVisibility: .visible) {
                        Button(reset) {
                            KeyRecorder.cancelRecording()
                            store.settings.triggers = TriggerKeys()
                        }
                        Button(UIStrings.Popover.cancel, role: .cancel) {}
                    }
            }
            Label {
                Text(store.listeningKeys.isEmpty
                     ? UIStrings.text("Shortcuts are off. You can still reach everything from the menu bar.",
                                      "快捷键已关闭，所有功能仍可在菜单栏里打开。")
                     : UIStrings.text("Click a shortcut to change it. Hold Fn if your function keys control media.",
                                      "点一下快捷键就能改。如果功能键用来调音量或切歌，请同时按住 Fn。"))
            } icon: {
                Image(systemName: store.listeningKeys.isEmpty ? "menubar.rectangle" : "keyboard")
            }
            .font(.system(size: Theme.FontSize.sm))
            .foregroundStyle(Theme.mutedForeground)
            .fixedSize(horizontal: false, vertical: true)
        }
        .animation(reducedMotion ? nil : Theme.Motion.feedback, value: keys.isEmpty)
        .onChange(of: keys) { if !keys.isEmpty { previous = nil } }
    }

    private func shortcut(_ path: WritableKeyPath<TriggerKeys, KeyChord?>, _ title: String,
                          _ help: String?, enabled: Bool = true) -> some View {
        let keys = store.settings.triggers
        let chord = keys[keyPath: path]
        let taken = keys.assigned.filter { $0 != chord }
        return KeyRecorder(chord: Binding(get: { store.settings.triggers[keyPath: path] },
                                          set: { store.settings.triggers[keyPath: path] = $0 }),
                           title: title, help: enabled && chord?.typesCharacter == true ? UIStrings.Settings.printableKeyHelp : help,
                           addLabel: path == \.anywhere ? UIStrings.Settings.addLookupKey : nil,
                           canRecord: enabled, taken: taken, recordingChanged: recordingChanged)
    }

    private var reopenHelp: String {
        if !store.keepsLastCapture { return UIStrings.text("Turn on “Keep last screenshot” in Screenshots first.", "请先在「截图」中开启「保留上次截图」。") }
        if store.settings.triggers.reopen?.typesCharacter == true { return UIStrings.Settings.printableKeyHelp }
        return UIStrings.text("Reopen the last capture without scanning or translating it again.", "重新打开上次截图，不用再识字或翻译。")
    }
}

private struct CaptureSettings: View {
    @Bindable var store: SettingsStore
    let workspace: ImageWorkspace

    var body: some View {
        let auto = UIStrings.text("Copy image on Capture and Translate", "截图翻译时自动复制原图")
        let textCopy = UIStrings.text("Copy all text on Capture Text", "截图选词后自动复制全部文字")
        let keep = UIStrings.text("Keep last screenshot", "保留上次截图")
        let mode = UIStrings.text("Translate images in", "截图翻译视图")
        VStack(alignment: .leading, spacing: 18) {
            ThemedSection {
                ThemedRow(mode) {
                    Picker(mode, selection: $store.imageViewMode) {
                        ForEach(ImageViewMode.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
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
                Divider().overlay(Theme.border)
                ThemedRow(keep, help: UIStrings.text("Keeps one capture and its translation in memory until you quit or turn this off.", "只在内存里保留最近一张截图和译文。退出 Glossa 或关掉这个开关就会清除。")) {
                    Toggle(keep, isOn: $store.keepsLastCapture).labelsHidden()
                }
            }.toggleStyle(.switch)
            if store.keepsLastCapture {
                let empty = UIStrings.text("No screenshot yet", "暂无截图")
                let shortcut = store.listeningKeys.reopen.map(KeyChordFormatter.string(for:))
                let message = shortcut.map { UIStrings.text("Press \($0) to reopen it.", "按 \($0) 重新打开。") }
                    ?? UIStrings.text("Reopen from the menu bar.", "从菜单栏重新打开。")
                ThemedSection {
                    ThemedRow(workspace.lastCapture == nil ? empty : UIStrings.Menu.reopen,
                              help: workspace.lastCapture == nil ? UIStrings.text("Capture a region to get started.", "框选屏幕区域即可保留截图。") : message) {
                        Button(UIStrings.Menu.forget) { workspace.forget() }
                            .buttonStyle(SecondaryButtonStyle())
                            .disabled(workspace.lastCapture == nil)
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

private struct PrivacySettings: View {
    @Bindable var store: SettingsStore
    @ViewState private var cleared = false
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ThemedSection {
                ThemedRow(UIStrings.Settings.reuse, help: UIStrings.Settings.reuseDetail) {
                    Toggle(UIStrings.Settings.reuse, isOn: $store.reusesTranslations)
                        .labelsHidden().toggleStyle(.switch)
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
