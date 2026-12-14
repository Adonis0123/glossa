import GlossaCore
import SwiftUI
import Translation

/// Which language pair onboarding offers to download. Set by the Result Popover's
/// "Download Language Packs" button; first-launch onboarding uses English ↔ Chinese (Simplified).
@MainActor
@Observable
final class OnboardingRequest {
    var pair: LanguagePair = .englishChinese
}

/// First-launch setup: permissions, Apple language packs and a hint to set up an AI Engine.
struct OnboardingView: View {
    let environment: AppEnvironment
    let request: OnboardingRequest
    let store: SettingsStore
    var openEngineSettings: () -> Void
    var permissionChanged: () -> Void
    var trySample: () -> Bool
    var tryTranslation: () -> Void
    var done: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @ViewState private var requested: Set<Permission> = []
    @ViewState private var refreshID = 0
    @ViewState private var granted: Set<Permission> = []
    @ViewState private var packStatus: LanguageAvailability.Status?
    @ViewState private var packConfiguration: TranslationSession.Configuration?
    @ViewState private var packError: String?
    @ViewState private var readyAIEngines: [EngineKind]?
    @ViewState private var downloading = false
    @ViewState private var sampleFailed = false
    @ViewState private var cannotOpenApplications = false

    private var packDetail: String {
        if packStatus == .installed { return UIStrings.Onboarding.packReady }
        if packStatus == .unsupported { return UIStrings.Onboarding.packUnsupported }
        if downloading { return UIStrings.Onboarding.installing }
        return packError ?? UIStrings.Onboarding.languagePacksDetail(pair.title)
    }

    private var pair: LanguagePair { request.pair }
    private var source: Locale.Language { Locale.Language(identifier: pair.source) }
    private var target: Locale.Language { Locale.Language(identifier: pair.target) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                AppMark(size: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text(LaunchContext.needsInstallation ? UIStrings.text("Install Glossa", "安装 Glossa") : UIStrings.Onboarding.heading)
                        .font(.system(size: Theme.FontSize.xl, weight: .semibold))
                    Label(LaunchContext.needsInstallation
                          ? UIStrings.text("Open Glossa from Applications to finish setup.", "从「应用程序」打开 Glossa，完成设置。")
                          : UIStrings.text("Find Glossa in the menu bar.", "在顶部菜单栏中找到 Glossa。"),
                          systemImage: LaunchContext.needsInstallation ? "externaldrive" : "menubar.rectangle")
                        .font(.system(size: Theme.FontSize.base)).foregroundStyle(Theme.mutedForeground)
                }
                Spacer()
                let language = UIStrings.text("Display language", "界面语言")
                Picker(language, selection: Binding(get: { store.interfaceLanguage }, set: { store.interfaceLanguage = $0 })) {
                    ForEach(InterfaceLanguage.allCases, id: \.self) { Text($0.title).tag($0) }
                }.labelsHidden().controlSize(.small).fixedSize()
            }
            if LaunchContext.needsInstallation {
                installation
            } else {
                practice
                shortcuts
                setup
                HStack(spacing: 10) {
                    Button(UIStrings.Onboarding.engineSettings, action: openEngineSettings)
                        .buttonStyle(SecondaryButtonStyle())
                        .help(readyAIEngines.map { $0.isEmpty ? UIStrings.Onboarding.aiEngineDetail :
                            AIEngineReadiness.title($0) } ?? UIStrings.Settings.checking)
                    Spacer(minLength: 0)
                    Button(UIStrings.text("Type to Translate", "输入翻译"), action: tryTranslation)
                        .buttonStyle(SecondaryButtonStyle())
                    Button(UIStrings.Onboarding.done, action: done)
                        .buttonStyle(SecondaryButtonStyle()).keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .frame(width: 644, height: LaunchContext.needsInstallation ? 300 : 550)
        .background(Theme.background)
        .foregroundStyle(Theme.foreground)
        .tint(Theme.link)
        .translationTask(packConfiguration) { session in
            // TranslationSession is not Sendable; it is used only here, once.
            nonisolated(unsafe) let session = session
            let requested = pair
            do {
                try await session.prepareTranslation()
            } catch {
                guard !Task.isCancelled, requested == pair else { return }
                packError = UIStrings.Onboarding.packFailed
            }
            guard !Task.isCancelled, requested == pair else { return }
            downloading = false
            await refreshPacks()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refreshID += 1
        }
        .task(id: refreshID) {
            guard !LaunchContext.needsInstallation else { return }
            async let engines = EngineSetup(environment: environment, store: store).refresh()
            refreshPermissions()
            await refreshPacks()
            let statuses = await engines
            guard !Task.isCancelled, !statuses.isEmpty else { return }
            readyAIEngines = AIEngineReadiness.ready(in: statuses)
        }
        .task(id: pair) {
            guard !LaunchContext.needsInstallation else { return }
            packConfiguration = nil
            downloading = false
            packStatus = nil
            packError = nil
            await refreshPacks()
        }
        .task(id: requested) {
            // Only poll while a system permission is pending, at most once a second for one minute.
            guard !requested.isEmpty else { return }
            for _ in 0..<60 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                refreshPermissions()
                if requested.isSubset(of: granted) { return }
            }
        }
    }

    private var installation: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: "externaldrive").foregroundStyle(Theme.mutedForeground)
                Image(systemName: "arrow.right").foregroundStyle(Theme.mutedForeground)
                Label(UIStrings.text("Applications", "应用程序"), systemImage: "folder.fill")
            }
            .font(.system(size: Theme.FontSize.lg, weight: .medium))
            Text(UIStrings.text("Quit Glossa. In Finder, drag Glossa into Applications, then open it there to set up permissions and updates.",
                                "先退出 Glossa。在访达中将 Glossa 拖入「应用程序」，再从那里打开，按需设置权限和更新。"))
                .font(.system(size: Theme.FontSize.base))
                .foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(UIStrings.text("Open Applications", "打开「应用程序」")) {
                    let url = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask).first
                    cannotOpenApplications = url.map { NSWorkspace.shared.open($0) } != true
                }.buttonStyle(SecondaryButtonStyle())
                if cannotOpenApplications {
                    Text(UIStrings.text("Press ⇧⌘A in Finder.", "请在访达按 ⇧⌘A。"))
                        .font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground)
                }
                Spacer()
                Button(UIStrings.text("Quit Glossa", "退出 Glossa")) { NSApp.terminate(nil) }
                    .buttonStyle(PrimaryButtonStyle())
            }
        }
        .padding(20).background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
    }

    private var practice: some View {
        HStack(spacing: 15) {
            Button {
                sampleFailed = !trySample()
            } label: {
                SampleTicket().environment(\.colorScheme, .light)
                    .scaleEffect(120 / SampleTicket.width)
                    .frame(width: 120, height: 80)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.border))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusable(false).accessibilityHidden(true)
            .help(UIStrings.text("Open the sample ticket", "打开示例车票"))
            VStack(alignment: .leading, spacing: 6) {
                Text(UIStrings.text("Copy a word from an image", "从图片中复制一个词"))
                    .font(.system(size: Theme.FontSize.md, weight: .semibold))
                Text(sampleFailed ? UIStrings.text("Couldn’t open the example. Try again.", "无法打开示例，请重试。")
                     : UIStrings.text("Choose Try It. No permission needed.\nClick MAPLE42 and press ⌘C to copy.",
                                      "先点「试试选词」，无需授权。\n再点 MAPLE42，按 ⌘C 复制。"))
                    .foregroundStyle(sampleFailed ? Theme.dangerText : Theme.mutedForeground)
                    .font(.system(size: Theme.FontSize.sm)).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(UIStrings.text("Try It", "试试选词")) { sampleFailed = !trySample() }
                .buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction).fixedSize()
        }
        .padding(.horizontal, 15).padding(.vertical, 10)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
    }

    private var shortcuts: some View {
        let keys = store.listeningKeys
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                if let key = keys.primary ?? keys.anywhere { shortcut(key, UIStrings.text("Look up", "取词翻译")) }
                if let key = keys.input { shortcut(key, UIStrings.text("Type", "输入翻译")) }
                if let key = keys.image { shortcut(key, UIStrings.text("Translate image", "截图翻译")) }
                if let key = keys.selectText { shortcut(key, UIStrings.text("Select text", "截图选词")) }
                if let key = keys.reopen { shortcut(key, UIStrings.text("Reopen", "上次截图")) }
                if keys.isEmpty { menuHint }
            }
            .fixedSize()
            menuHint
        }
        .padding(.leading, 3)
    }

    private var menuHint: some View {
        Label(UIStrings.text("Every action is also available from the menu bar.", "所有功能都能在菜单栏里找到。"),
              systemImage: "menubar.rectangle").font(.system(size: Theme.FontSize.base))
    }

    private var setup: some View {
        ScrollView {
            ThemedSection {
                permissionRow(.accessibility, detail: UIStrings.Onboarding.accessibilityDetail)
                Divider().overlay(Theme.border)
                permissionRow(.screenRecording, detail: UIStrings.Onboarding.screenRecordingDetail)
                Divider().overlay(Theme.border)
                row("arrow.down.circle", title: pair.title, detail: packDetail) {
                    if packStatus == .installed {
                        ready(UIStrings.Onboarding.installed)
                    } else if packStatus == nil || downloading {
                        ProgressView().controlSize(.small).accessibilityLabel(UIStrings.Settings.checking)
                    } else if packStatus == .unsupported {
                        Button(UIStrings.Onboarding.engineSettings, action: openEngineSettings).buttonStyle(SecondaryButtonStyle())
                    } else {
                        Button(UIStrings.Onboarding.download) { downloadPacks() }.buttonStyle(SecondaryButtonStyle())
                    }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .animation(reducedMotion ? nil : Theme.Motion.feedback, value: granted)
        .animation(reducedMotion ? nil : Theme.Motion.feedback, value: downloading)
        .animation(reducedMotion ? nil : Theme.Motion.feedback, value: packStatus == .installed)
    }

    private func shortcut(_ chord: KeyChord, _ name: String) -> some View {
        HStack(spacing: 7) {
            Text(KeyChordFormatter.string(for: chord))
                .font(.system(size: Theme.FontSize.sm, weight: .semibold, design: .rounded))
                .padding(.horizontal, 7).frame(minWidth: 34, minHeight: 24)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.border))
            Text(name).font(.system(size: Theme.FontSize.sm, weight: .medium))
        }.accessibilityElement(children: .combine)
    }

    private func permissionRow(_ permission: Permission, detail: String) -> some View {
        row(permission == .accessibility ? "cursorarrow.click" : "viewfinder",
            title: UIStrings.Errors.name(of: permission), detail: detail) {
            if granted.contains(permission) {
                ready(UIStrings.Onboarding.granted)
            } else if requested.contains(permission) {
                Button(UIStrings.Onboarding.openSettings) { environment.permissions.openSettings(permission) }
                    .buttonStyle(SecondaryButtonStyle())
            } else {
                Button(UIStrings.Onboarding.grant) {
                    requested.insert(permission)
                    environment.permissions.request(permission)
                    refreshPermissions()
                }.buttonStyle(SecondaryButtonStyle())
            }
        }
    }

    private func row(_ icon: String, title: String, detail: String, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: Theme.FontSize.lg))
                .frame(width: 22)
                .foregroundStyle(Theme.mutedForeground)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: Theme.FontSize.base, weight: .medium))
                Text(detail).font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground)
                    .fixedSize(horizontal: false, vertical: true)
            }.accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            trailing().fixedSize()
        }.frame(minHeight: 44)
    }

    private func ready(_ text: String) -> some View {
        Label(text, systemImage: "checkmark.circle.fill")
            .font(.system(size: Theme.FontSize.sm, weight: .medium))
            .foregroundStyle(Theme.successText)
    }

    private func downloadPacks() {
        guard packStatus == .supported, !downloading else { return }
        downloading = true
        packError = nil
        if let configuration = packConfiguration, configuration.source == source, configuration.target == target {
            packConfiguration?.invalidate()
        } else {
            packConfiguration = TranslationSession.Configuration(source: source, target: target)
        }
    }

    private func refreshPermissions() {
        let current = Set(Permission.allCases.filter { environment.permissions.isGranted($0) })
        if current.contains(.accessibility), !granted.contains(.accessibility) { permissionChanged() }
        granted = current
    }

    private func refreshPacks() async {
        let requested = pair
        let status = await LanguageAvailability().status(from: source, to: target)
        guard requested == pair, !Task.isCancelled else { return }
        packStatus = status
    }

}

/// Which AI Engines are ready, for the onboarding row.
enum AIEngineReadiness {
    static func ready(in statuses: [EngineKind: EngineStatus]) -> [EngineKind] {
        EngineKind.allCases.filter { $0.isAI && statuses[$0] == .ready }
    }

    /// "Claude Code is ready", "ChatGPT and Claude Code are ready".
    static func title(_ engines: [EngineKind]) -> String {
        UIStrings.Onboarding.aiEngineReady(engines.map(UIStrings.Engines.name))
    }
}
