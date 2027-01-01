import AppKit
import GlossaCore
import Observation
import SwiftUI

// WHY: Shortening the history deletes clips at once, so the choice waits here until the user agrees.
@MainActor
@Observable
final class ClipRetentionChoice {
    struct Request: Equatable {
        let retention: ClipRetention
        // WHY: Nil when the store cannot tell yet. The question then names the rule without a number.
        let removes: Int?
    }

    private(set) var request: Request?
    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private let expiring: (ClipRetention) async -> Int?
    @ObservationIgnored private var latest: ClipRetention?

    init(store: SettingsStore, expiring: @escaping (ClipRetention) async -> Int?) {
        self.store = store
        self.expiring = expiring
    }

    var shown: ClipRetention { request?.retention ?? store.settings.clipboard.retention }

    func choose(_ retention: ClipRetention) async {
        latest = retention
        let current = store.settings.clipboard.retention
        guard retention != current else { return }
        // WHY: Raw values are days, and "until quit" is zero, so a smaller one always keeps less.
        guard retention.rawValue < current.rawValue else { return store.settings.clipboard.retention = retention }
        let count = await expiring(retention)
        guard latest == retention else { return }
        if count == 0 { store.settings.clipboard.retention = retention } else { request = Request(retention: retention, removes: count) }
    }

    func confirm(_ request: Request) {
        store.settings.clipboard.retention = request.retention
        self.request = nil
    }

    func cancel() { request = nil }
}

struct ClipboardSettings: View {
    @Bindable var store: SettingsStore
    let status: ClipStatus
    let actions: ClipSettingsActions
    @ViewState private var choice: ClipRetentionChoice
    @ViewState private var apps: [ClipIgnoredApp] = []
    @ViewState private var conflict: ShortcutConflict?
    @ViewState private var confirmsClearing = false
    @ViewState private var isClearing = false
    @ViewState private var cleared = false
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    init(store: SettingsStore, status: ClipStatus, actions: ClipSettingsActions) {
        self.store = store
        self.status = status
        self.actions = actions
        _choice = ViewState(initialValue: ClipRetentionChoice(store: store, expiring: actions.expiring))
    }

    private var isOn: Bool { store.settings.clipboard.isOn }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ThemedSection { general }
            ThemedSection(UIStrings.text("Privacy", "隐私")) { privacy }
            ThemedSection(UIStrings.text("Storage", "存储")) { storage }
        }
        .toggleStyle(.switch)
        .tint(Theme.primary)
        .animation(reducedMotion ? nil : Theme.Motion.feedback, value: isOn)
        .animation(reducedMotion ? nil : Theme.Motion.touch, value: cleared)
        .onAppear(perform: refresh)
        .onChange(of: store.settings.clipboard.ignoredApps, initial: true) { _, ids in apps = ids.map(ClipIgnoredApp.init) }
    }

    // WHY: Looked up when the page opens and never on a timer.
    private func refresh() {
        conflict = store.settings.triggers[.clipboard].flatMap { store.shortcutConflicts()[$0] }
        actions.refreshUsage()
    }

    @ViewBuilder private var general: some View {
        let title = UIStrings.text("Clipboard history", "剪贴板历史")
        ThemedRow(title, help: isOn
                  ? UIStrings.text("Keeps what you copy, encrypted on this Mac. Copies of files from caches are not encrypted; see Storage.", "保存你复制过的内容，加密存在这台 Mac 上。缓存文件的副本不加密，可在下方「存储」里关掉。")
                  : UIStrings.text("Turn on to get back what you copied earlier. It is stored encrypted on this Mac, except copies of files from caches; see Storage. Nothing is recorded now.",
                                   "开启后可以找回之前复制的内容，加密存在这台 Mac 上；缓存文件的副本不加密，可在下方「存储」里关掉。现在不记录。")) {
            Toggle(title, isOn: $store.settings.clipboard.isOn).labelsHidden()
        }
        if isOn { recordingState }
        if let problem = status.problem {
            Divider().overlay(Theme.border)
            Label(problem, systemImage: "exclamationmark.triangle")
                .font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.dangerText).fixedSize(horizontal: false, vertical: true)
        }
        if isOn {
            Divider().overlay(Theme.border)
            shortcut
            Divider().overlay(Theme.border)
            let key = UIStrings.text("Return key", "回车键")
            ThemedRow(key, help: store.settings.clipboard.pastesOnReturn
                      ? UIStrings.text("Pastes into the app you were using.", "直接粘贴到刚才使用的 App。")
                      : UIStrings.text("Copies only. Press ⌘V yourself.", "只复制，由你自己按 ⌘V。")) {
                Picker(key, selection: $store.settings.clipboard.pastesOnReturn) {
                    Text(UIStrings.text("Paste", "粘贴")).tag(true)
                    Text(UIStrings.text("Copy", "复制")).tag(false)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
        }
        Divider().overlay(Theme.border)
        retention
        Divider().overlay(Theme.border)
        ThemedRow(UIStrings.text("Library", "资料库"), help: UIStrings.text("What you keep for good, by category.", "按分类长期保存的内容。")) {
            Button(UIStrings.text("Open Library…", "打开资料库…"), action: actions.openLibrary).buttonStyle(SecondaryButtonStyle())
        }
    }

    @ViewBuilder private var recordingState: some View {
        switch status.recording {
        case .paused:
            Divider().overlay(Theme.border)
            ThemedRow(UIStrings.text("Paused", "已暂停"), help: UIStrings.text("New copies are not recorded.", "暂时不记录新复制的内容。"), helpColor: Theme.warningText) {
                Button(UIStrings.text("Resume", "继续记录")) { actions.setPaused(false) }.buttonStyle(SecondaryButtonStyle())
            }
        case .needsAccess:
            Divider().overlay(Theme.border)
            ThemedRow(UIStrings.text("macOS blocks clipboard access", "macOS 拦住了剪贴板访问"),
                      help: UIStrings.text("Nothing is recorded until you allow Glossa to paste from other apps.", "请允许 Glossa 从其他 App 粘贴，否则无法记录。"),
                      helpColor: Theme.warningText) {
                Button(UIStrings.text("Open Settings…", "打开系统设置…"), action: actions.openAccessSettings).buttonStyle(SecondaryButtonStyle())
            }
        case .off, .on: EmptyView()
        }
    }

    private var shortcut: some View {
        let chord = store.settings.triggers[.clipboard]
        return ThemedRow(UIStrings.text("Shortcut", "快捷键"),
                         help: conflict?.message,
                         helpColor: Theme.warningText) {
            HStack(spacing: 10) {
                Text(chord.map(KeyChordFormatter.string(for:)) ?? UIStrings.text("Not set", "未设置"))
                    .font(.system(size: Theme.FontSize.base, weight: .medium, design: .rounded))
                    .foregroundStyle(chord == nil ? Theme.mutedForeground : Theme.foreground)
                Button(UIStrings.text("Change…", "更改…"), action: actions.openShortcuts).buttonStyle(SecondaryButtonStyle())
            }.fixedSize()
        }
    }

    private var retention: some View {
        let title = UIStrings.text("Keep history", "保留历史")
        return ThemedRow(title, help: choice.shown.isOnDisk
                         ? UIStrings.text("Older items go. The library stays.", "更早的会自动删除，资料库不变。")
                         : UIStrings.text("In memory only. The library is still saved.", "只放在内存里，资料库仍会保存。")) {
            Picker(title, selection: Binding(get: { choice.shown }, set: { value in Task { await choice.choose(value) } })) {
                ForEach([ClipRetention.week, .month, .quarter, .untilQuit], id: \.self) { Text(name($0)).tag($0) }
            }.labelsHidden().fixedSize()
        }
        .confirmationDialog(question, isPresented: Binding(get: { choice.request != nil }, set: { if !$0 { choice.cancel() } }),
                            titleVisibility: .visible, presenting: choice.request) { request in
            Button(request.retention.isOnDisk ? UIStrings.text("Delete Older Items", "删除更早的内容") : UIStrings.text("Keep Until I Quit", "只保留到退出"),
                   role: .destructive) { choice.confirm(request) }
            Button(UIStrings.Popover.cancel, role: .cancel) {}
        } message: { Text(consequence($0)) }
    }

    private func name(_ retention: ClipRetention) -> String {
        guard let days = retention.days else { return UIStrings.text("Until I quit Glossa", "到退出 Glossa 为止") }
        return UIStrings.text("\(days) days", "\(days) 天")
    }

    private var question: String {
        guard let days = choice.request?.retention.days else { return UIStrings.text("Keep the history only until you quit?", "历史只保留到退出 Glossa？") }
        return UIStrings.text("Keep the history for only \(days) days?", "历史只保留 \(days) 天？")
    }

    private func consequence(_ request: ClipRetentionChoice.Request) -> String {
        let library = UIStrings.text(" Your library stays.", "资料库不受影响。")
        guard let days = request.retention.days else {
            let count = request.removes.map(ClipTransferText.items)
            return UIStrings.text("\(count.map { "\($0) leave" } ?? "The history leaves") the disk now and will be gone when you quit Glossa.",
                                  "\(count.map { "\($0)历史" } ?? "全部历史")会立即从磁盘移除，退出 Glossa 后消失。") + library
        }
        guard let count = request.removes else {
            return UIStrings.text("Everything older than \(days) days is deleted now. This can’t be undone.", "超过 \(days) 天的内容会立即删除，无法恢复。") + library
        }
        return UIStrings.text("\(ClipTransferText.items(count)) older than that will be deleted now. This can’t be undone.",
                              "会立即删除更早的 \(ClipTransferText.items(count))内容，无法恢复。") + library
    }

    @ViewBuilder private var privacy: some View {
        let secrets = UIStrings.text("Clear likely keys and codes after 10 minutes", "10 分钟后清除疑似密钥和验证码")
        ThemedRow(secrets, help: UIStrings.text("Kept in memory only until then. Copies an app marks as secret are never recorded.",
                                                "清除前只放在内存里。App 标记为机密的内容从不记录。")) {
            Toggle(secrets, isOn: $store.settings.clipboard.expiresSecrets).labelsHidden()
        }
        Divider().overlay(Theme.border)
        let lock = UIStrings.text("Ask for Touch ID to show private items", "查看私密内容时验证触控 ID")
        ThemedRow(lock, help: UIStrings.text("Also before pasting or exporting them. Your login password works too.", "粘贴和导出前也会验证，也可以用登录密码。")) {
            Toggle(lock, isOn: $store.settings.clipboard.protectsPrivateItems).labelsHidden()
        }
        Divider().overlay(Theme.border)
        let pictures = UIStrings.text("Show pictures of copied files", "显示文件缩略图")
        ThemedRow(pictures, help: UIStrings.text("For images and videos. macOS asks whether Glossa may read your Desktop, Documents and Downloads.",
                                                 "用于图片和视频文件。macOS 会询问能否读取桌面、文稿和下载文件夹。")) {
            Toggle(pictures, isOn: $store.settings.clipboard.showsFilePictures).labelsHidden()
        }
        Divider().overlay(Theme.border)
        let suggestions = UIStrings.text("Suggest titles with AI", "用 AI 建议标题和分类")
        ThemedRow(suggestions, help: store.settings.engines.preferred.isAI
            ? UIStrings.text("Sends the text you are saving to \(UIStrings.Engines.name(store.settings.engines.preferred)). Private categories are left out.",
                             "把正在存入资料库的文字发给 \(UIStrings.Engines.name(store.settings.engines.preferred))，私密分类除外。")
            : UIStrings.text("Needs an AI engine as your default. Choose one in Engines.", "需要先在「引擎」里把默认引擎设为 AI。")) {
            Toggle(suggestions, isOn: $store.settings.clipboard.suggestsWithAI).labelsHidden()
        }
        Divider().overlay(Theme.border)
        ignoredApps
    }

    private var ignoredApps: some View {
        VStack(alignment: .leading, spacing: 6) {
            ThemedRow(UIStrings.text("Apps never recorded", "从不记录的 App"), help: UIStrings.text("Copies made in these apps are skipped.", "在这些 App 里复制的内容会跳过。")) {
                Button(UIStrings.text("Add App…", "添加 App…"), action: addApp).buttonStyle(SecondaryButtonStyle())
            }
            ForEach(apps.filter(\.isListed)) { app in
                HStack(spacing: 8) {
                    Image(nsImage: app.icon).resizable().frame(width: 20, height: 20).accessibilityHidden(true)
                    Text(app.name).font(.system(size: Theme.FontSize.base)).lineLimit(1)
                    Spacer(minLength: 8)
                    IconAction(UIStrings.text("Record \(app.name) again", "重新记录「\(app.name)」"), "minus.circle") {
                        store.settings.clipboard.ignoredApps.removeAll { $0 == app.id }
                    }
                }
                .frame(height: 28)
            }
            let others = apps.filter { !$0.isListed }.map(\.name)
            if !others.isEmpty {
                Text(UIStrings.text("Also skipped once installed: \(others.joined(separator: ", ")).", "安装后也会跳过：\(others.joined(separator: "、"))。"))
                    .font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = .applicationDirectory
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.prompt = UIStrings.text("Never Record", "不再记录")
        panel.begin { [store] response in
            guard response == .OK else { return }
            MainActor.assumeIsolated {
                let added = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }.filter { !store.settings.clipboard.ignoredApps.contains($0) }
                store.settings.clipboard.ignoredApps += added
            }
        }
    }

    @ViewBuilder private var storage: some View {
        let usage = status.usage
        // WHY: Nothing opens the store while the history is off, so zero then means "not counted" and not "empty".
        let isCounted = isOn || usage != ClipUsage()
        ThemedRow(UIStrings.text("History", "历史"), help: !isCounted ? UIStrings.text("Clearing never touches the library.", "清除时不会动资料库。")
                  : usage.history == 0 ? UIStrings.text("Empty. What you copy next appears here.", "还没有内容，之后复制的会出现在这里。")
                  : UIStrings.text("\(ClipTransferText.items(usage.history)). Clearing never touches the library.", "\(ClipTransferText.items(usage.history))。清除时不会动资料库。")) {
            if isClearing { ProgressView().controlSize(.small) }
            Button(cleared ? UIStrings.text("Cleared", "已清除") : UIStrings.text("Clear History…", "清除历史…")) { confirmsClearing = true }
                .buttonStyle(CopyActionStyle(prominent: false, feedback: cleared ? true : nil))
                .disabled(isClearing || (isCounted && usage.history == 0 && !cleared))
                .allowsHitTesting(!cleared)
                .confirmationDialog(UIStrings.text("Clear the whole history?", "清除全部历史？"), isPresented: $confirmsClearing, titleVisibility: .visible) {
                    Button(UIStrings.text("Clear History", "清除历史"), role: .destructive, action: clear)
                    Button(UIStrings.Popover.cancel, role: .cancel) {}
                } message: {
                    Text((usage.history > 0 ? UIStrings.text("\(ClipTransferText.items(usage.history)) will be deleted. ", "会删除 \(ClipTransferText.items(usage.history))内容，") : "")
                         + UIStrings.text("This can’t be undone. Your library stays.", "无法恢复。资料库不受影响。"))
                }
        }
        .task(id: cleared) {
            guard cleared else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            cleared = false
        }
        Divider().overlay(Theme.border)
        ThemedRow(UIStrings.text("Library", "资料库"), help: !isCounted ? UIStrings.text("Kept until you delete the items.", "会一直保留，直到你删除。")
                  : usage.library == 0 ? UIStrings.text("Empty. Import a list to start.", "还没有内容，可以先导入一份。")
                  : UIStrings.text("\(ClipTransferText.items(usage.library)). Kept until you delete them.", "\(ClipTransferText.items(usage.library))，会一直保留，直到你删除。")) {
            HStack(spacing: 8) {
                Button(UIStrings.text("Import…", "导入…"), action: actions.importFile)
                Button(UIStrings.text("Export…", "导出…"), action: actions.exportFile).disabled(isCounted && usage.library + usage.history == 0)
            }.buttonStyle(SecondaryButtonStyle())
        }
        Divider().overlay(Theme.border)
        let copies = UIStrings.text("Keep files from chat apps and caches", "留存聊天软件等缓存里的文件")
        ThemedRow(copies, help: UIStrings.text("These files are deleted by their apps after a while. Keeps an unencrypted copy, up to 200 MB each and 2 GB in all, as long as the item stays.",
                                               "这类文件会被自动清理，所以复制时另存一份，随这条内容一起删除。单个最多 200 MB，总共 2 GB，副本不加密。")) {
            Toggle(copies, isOn: $store.settings.clipboard.copiesPassingFiles).labelsHidden()
        }
        if isCounted {
            Divider().overlay(Theme.border)
            ThemedRow(UIStrings.text("Space used", "占用空间")) {
                Text(Int64(usage.bytes).formatted(.byteCount(style: .file, spellsOutZero: false).locale(Locale(identifier: UIStrings.text("en", "zh-Hans")))))
                    .font(.system(size: Theme.FontSize.base).monospacedDigit()).foregroundStyle(Theme.mutedForeground)
            }
        }
    }

    private func clear() {
        isClearing = true
        Task {
            cleared = await actions.clearHistory()
            isClearing = false
            actions.refreshUsage()
        }
    }
}

struct ClipIgnoredApp: Identifiable {
    let id: String
    let name: String
    let icon: NSImage
    // WHY: The defaults cover apps most people do not have. A row for each would bury the ones that matter.
    let isListed: Bool

    private static let names = [
        "com.apple.Passwords": UIStrings.text("Passwords", "密码"), "com.apple.keychainaccess": UIStrings.text("Keychain Access", "钥匙串访问"),
        "com.1password.1password": "1Password", "com.agilebits.onepassword7": "1Password 7", "com.bitwarden.desktop": "Bitwarden",
        "org.keepassxc.keepassxc": "KeePassXC", "com.dashlane.dashlanephonefinal": "Dashlane", "com.lastpass.LastPass": "LastPass",
    ]

    @MainActor init(_ id: String) {
        self.id = id
        let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
        name = app.map { FileManager.default.displayName(atPath: $0.path).replacing(/\.app$/, with: "") } ?? Self.names[id] ?? id
        icon = app.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .application)
        isListed = app != nil || !ClipboardPreferences.defaultIgnoredApps.contains(id)
    }
}
