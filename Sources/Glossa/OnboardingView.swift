import GlossaCore
import SwiftUI
import Translation

@MainActor
@Observable
final class OnboardingRequest {
    var pair: LanguagePair = .englishChinese
}

struct OnboardingView: View {
    let environment: AppEnvironment
    let request: OnboardingRequest
    let store: SettingsStore
    var openEngineSettings: () -> Void
    let permissionGuide: PermissionGuide
    var trySample: () -> Bool
    var tryTranslation: () -> Void
    var installed: (LanguagePair) -> Void
    var done: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @ViewState private var refreshID = 0
    @ViewState private var packStatus: LanguageAvailability.Status?
    @ViewState private var packConfiguration: TranslationSession.Configuration?
    @ViewState private var packError: String?
    @ViewState private var readyAIEngines: [EngineKind]?
    @ViewState private var downloading = false
    @ViewState private var sampleFailed = false
    @ViewState private var finderFailed = false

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
                    Text(LaunchContext.needsInstallation ? UIStrings.text("Install Keyling", "安装 Keyling") : UIStrings.Onboarding.heading)
                        .font(.system(size: Theme.FontSize.xl, weight: .semibold))
                    Label(LaunchContext.needsInstallation
                          ? UIStrings.text("Install before setting up permissions and updates.", "安装后再设置权限和软件更新。")
                          : UIStrings.text("Find Keyling in the menu bar.", "在顶部菜单栏中找到 Keyling。"),
                          systemImage: LaunchContext.needsInstallation ? "externaldrive" : "menubar.rectangle")
                        .font(.system(size: Theme.FontSize.base)).foregroundStyle(Theme.mutedForeground)
                }
                Spacer()
                let language = UIStrings.text("Display language", "界面语言")
                ThemedPopUp(language, value: store.interfaceLanguage.title, selection: Binding(get: { store.interfaceLanguage }, set: { store.interfaceLanguage = $0 })) {
                    ForEach(InterfaceLanguage.allCases, id: \.self) { Text($0.title).tag($0) }
                }.fixedSize()
            }
            if let source = LaunchContext.installationSource {
                installation(source)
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
        .frame(width: 644, height: LaunchContext.needsInstallation ? nil :
            min(664, (NSScreen.main?.visibleFrame.height ?? 720) - 48))
        .background(Theme.background)
        .foregroundStyle(Theme.foreground)
        .tint(Theme.link)
        .translationTask(packConfiguration) { session in
            // WHY: TranslationSession is non-Sendable. Keep it confined to this operation.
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
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            guard !(notification.object is FloatingPanel) else { return }
            refreshID += 1
        }
        .task(id: refreshID) {
            guard !LaunchContext.needsInstallation else { return }
            async let engines = EngineSetup(environment: environment, store: store).refresh()
            permissionGuide.refresh()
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
    }

    private func installation(_ source: LaunchContext.InstallationSource) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    installStep("1", UIStrings.text("Drag Keyling to Applications", "把 Keyling 拖进「应用程序」"),
                                source == .readOnly
                                ? UIStrings.text("Drag the icon on the left to the folder on the right.",
                                                 "把安装盘左边的 Keyling 图标拖到右边的文件夹。")
                                : UIStrings.text("Reopen Glossa.dmg in Finder. Already copied the app? Go to step 2.",
                                                 "在访达重新打开 Glossa.dmg。已拖好可直接看下一步。"))
                    Spacer(minLength: 0)
                    if source == .readOnly {
                        Button(UIStrings.text("Show in Finder", "在访达中显示")) {
                            let shown = NSWorkspace.shared.selectFile(Bundle.main.bundlePath, inFileViewerRootedAtPath: "")
                            if shown { done() } else { finderFailed = true }
                        }.buttonStyle(PrimaryButtonStyle())
                    }
                }
                Divider().overlay(Theme.border)
                HStack(spacing: 12) {
                    installStep("2", UIStrings.text("Open Keyling from Applications", "从「应用程序」打开 Keyling"),
                                UIStrings.text("In the menu bar, choose Settings → Setup Guide → Try It.",
                                               "点菜单栏的 Keyling 图标，选择「设置 → 使用指南 → 试试选词」。"))
                    Spacer(minLength: 0)
                    Button(UIStrings.text("Open Applications", "打开「应用程序」"), action: openApplications)
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
            .padding(18).background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))

            HStack(spacing: 10) {
                if finderFailed {
                    Label(UIStrings.text("Couldn’t open Finder. Quit and reopen Glossa.dmg, or press ⇧⌘A in Finder if you already copied the app.",
                                         "无法打开访达。请先退出，再打开 Glossa.dmg。已复制的话，在访达按 ⇧⌘A。"),
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.warningText)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(Theme.Motion.reveal(reducedMotion: reducedMotion))
                } else {
                    Label(UIStrings.text("This copy of Keyling quits when Finder opens.",
                                         "打开访达后，当前这份 Keyling 会自动退出。"),
                          systemImage: "info.circle").foregroundStyle(Theme.mutedForeground)
                }
                Spacer()
                Button(UIStrings.text("Quit", "退出"), action: done)
                    .buttonStyle(SecondaryButtonStyle()).keyboardShortcut(.cancelAction)
            }.font(.system(size: Theme.FontSize.base))
        }
    }

    private func installStep(_ number: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number).font(.system(size: Theme.FontSize.md, weight: .semibold))
                .foregroundStyle(Theme.accentForeground).frame(width: 28, height: 28)
                .background(Theme.selected, in: Circle())
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: Theme.FontSize.md, weight: .semibold))
                Text(detail).font(.system(size: Theme.FontSize.base)).foregroundStyle(Theme.mutedForeground)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.accessibilityElement(children: .combine)
    }

    private func openApplications() {
        guard let url = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask).first,
              NSWorkspace.shared.open(url) else {
            finderFailed = true
            return
        }
        done()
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
            .buttonStyle(ToolButtonStyle()).focusable(false).accessibilityHidden(true)
            .help(UIStrings.text("Open the sample ticket", "打开示例车票"))
            VStack(alignment: .leading, spacing: 6) {
                Text(UIStrings.text("Copy a word from an image", "从图片中复制一个词"))
                    .font(.system(size: Theme.FontSize.md, weight: .semibold))
                Text(sampleFailed ? UIStrings.text("Couldn’t open the example. Try again.", "无法打开示例，请重试。")
                     : UIStrings.text("Choose Try It. No permission needed.\nClick MAPLE42 and press ⌘C to copy.",
                                      "先点「试试选词」，无需授权。\n再点 MAPLE42，按 ⌘C 复制。"))
                    .foregroundStyle(sampleFailed ? Theme.dangerText : Theme.mutedForeground)
                    .font(.system(size: Theme.FontSize.sm)).fixedSize(horizontal: false, vertical: true)
                    .contentTransition(reducedMotion ? .identity : .opacity)
                    .animation(reducedMotion ? nil : Theme.Motion.feedback, value: sampleFailed)
            }
            Spacer(minLength: 0)
            VStack(spacing: 6) {
                Button(UIStrings.text("Try It", "试试选词")) { sampleFailed = !trySample() }
                    .buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction).fixedSize()
                CopyButton(title: UIStrings.text("Copy MAPLE42", "复制 MAPLE42"), text: SampleTicket.reference)
            }
        }
        .padding(.horizontal, 15).padding(.vertical, 10)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
    }

    private var shortcuts: some View {
        let keys = store.listeningKeys
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                if let key = keys[.primary] ?? keys[.anywhere] { shortcut(key, UIStrings.text("Look up", "取词翻译")) }
                if let key = keys[.input] { shortcut(key, UIStrings.text("Type", "输入翻译")) }
                if let key = keys[.image] { shortcut(key, UIStrings.text("Translate image", "截图翻译")) }
                if let key = keys[.selectText] { shortcut(key, UIStrings.text("Select text", "截图选词")) }
                if let key = keys[.reopen] { shortcut(key, UIStrings.text("Reopen", "上次截图")) }
                if keys.isEmpty { menuHint }
            }
            .fixedSize()
            menuHint
        }
        .padding(.leading, 3)
    }

    private var menuHint: some View {
        Label(UIStrings.text("You can also translate and capture from the menu bar.", "也可以从菜单栏翻译和截图。"),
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
            if packStatus == .installed, pair == .englishChinese {
                EngineTrialView(kind: .apple, provider: environment.engines, settings: store.settings.engines)
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .animation(reducedMotion ? nil : Theme.Motion.feedback, value: permissionGuide.granted)
        .animation(reducedMotion ? nil : Theme.Motion.feedback, value: permissionGuide.requested)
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
        let granted = permissionGuide.granted.contains(permission)
        let requested = permissionGuide.requested.contains(permission)
        let pane = PermissionPane(permission)
        return row(permission == .accessibility ? "cursorarrow.click" : "viewfinder",
            title: UIStrings.Errors.name(of: permission), detail: requested && !granted ? pane.instructions : detail) {
            if granted {
                ready(UIStrings.Onboarding.granted)
            } else {
                Button(requested ? UIStrings.Onboarding.openSettings : UIStrings.Onboarding.grant) {
                    permissionGuide.start(permission)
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

    private func refreshPacks() async {
        let requested = pair
        let status = await LanguageAvailability().status(from: source, to: target)
        guard requested == pair, !Task.isCancelled else { return }
        packStatus = status
        if status == .installed { installed(requested) }
    }

}

enum AIEngineReadiness {
    static func ready(in statuses: [EngineKind: EngineStatus]) -> [EngineKind] {
        EngineKind.allCases.filter { $0.isAI && statuses[$0] == .ready }
    }

    static func title(_ engines: [EngineKind]) -> String {
        UIStrings.Onboarding.aiEngineReady(engines.map(UIStrings.Engines.name))
    }
}
