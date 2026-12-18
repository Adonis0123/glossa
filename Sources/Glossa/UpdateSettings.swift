import SwiftUI

struct UpdateSettings: View {
    let updater: Updater
    let version: String
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.openURL) private var openURL
    @ViewState private var failedLink: String?
    @ViewState private var openingLink = false
    @ViewState private var confirmingRestart = false

    private var locale: Locale { Locale(identifier: UIStrings.text("en", "zh-Hans")) }

    private func fileSize(_ bytes: UInt64) -> String {
        Int64(clamping: bytes).formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale))
    }

    private var status: String {
        switch updater.channel {
        case .local:
            return UIStrings.text("Local build · manual installation", "本地构建 · 手动安装")
        case .invalid:
            return UIStrings.text("Update verification is unavailable.", "无法验证更新。")
        case .release:
            if updater.progress?.installOnQuit == true {
                return UIStrings.text("Ready to install when you quit Glossa.", "更新已就绪，退出 Glossa 时安装。")
            }
            if updater.progress?.isDelta != nil {
                return UIStrings.text("Preparing an update in the background…", "正在后台准备更新…")
            }
            if let available = updater.availableVersion {
                return UIStrings.text("New version ", "发现新版 ") + available
            }
            guard updater.canCheck else { return updater.actionTitle }
            if updater.inSession { return UIStrings.text("Update in progress", "正在更新") }
            if let date = updater.lastCheck {
                let formatted = date.formatted(.dateTime.year().month().day().hour().minute().locale(locale))
                return UIStrings.text("Last checked ", "上次检查 ") + formatted
            }
            return UIStrings.text("Not checked for updates yet.", "还没检查过更新。")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ThemedSection {
                HStack(spacing: 12) {
                    AppMark(size: 52)
                    if let progress = updater.progress, progress.isActive {
                        transfer(progress)
                    } else {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Glossa · " + version)
                                .font(.system(size: Theme.FontSize.md, weight: .semibold))
                                .textSelection(.enabled)
                            Text(status)
                                .font(.system(size: Theme.FontSize.sm))
                                .foregroundStyle(updater.channel == .invalid ? Theme.dangerText : Theme.mutedForeground)
                        }
                        Spacer(minLength: 0)
                        updateButton
                    }
                }
                if let failedLink {
                    note(UIStrings.text("Couldn’t open your browser. Copy the link below instead.", "没能打开浏览器，请复制下面的链接。"),
                         symbol: "exclamationmark.triangle")
                        .transition(Theme.Motion.reveal(reducedMotion: reducedMotion))
                    Text(verbatim: failedLink).font(.system(size: Theme.FontSize.base)).textSelection(.enabled)
                } else if openingLink {
                    ProgressView(UIStrings.text("Opening browser…", "正在打开浏览器…")).controlSize(.small)
                        .transition(Theme.Motion.reveal(reducedMotion: reducedMotion))
                }
            }
            if updater.channel == .release {
                ThemedSection {
                    let check = UIStrings.text("Check for updates automatically", "自动检查更新")
                    ThemedRow(check, help: UIStrings.text("Checks GitHub about once a day and shows available updates in the menu bar.",
                                                          "大约每天检查一次 GitHub。有更新时在菜单栏提示。")) {
                        Toggle(check, isOn: Binding(get: { updater.automatic }, set: { updater.setAutomatic($0) }))
                            .labelsHidden().toggleStyle(.switch)
                    }
                    Divider().overlay(Theme.border)
                    let download = UIStrings.text("Download in the background and install on quit", "后台下载，退出时安装")
                    let help = updater.automatic
                        ? UIStrings.text("Glossa verifies updates before installation. macOS may ask for approval.",
                                         "安装前会验证更新。macOS 可能会要求确认。")
                        : UIStrings.text("Turn on automatic checks first.", "先打开「自动检查更新」即可使用。")
                    ThemedRow(download, help: help) {
                        Toggle(download, isOn: Binding(get: { updater.downloads }, set: { updater.setDownloads($0) }))
                            .labelsHidden().toggleStyle(.switch).disabled(!updater.allowsDownloads)
                    }
                }
                note(UIStrings.text("Update checks never send your text or screenshots.", "检查更新不会发送你的文字或截图。"),
                     symbol: "lock.shield")
            } else {
                ThemedSection {
                    VStack(alignment: .leading, spacing: 9) {
                        Label(UIStrings.text("How to get in-app updates", "如何使用应用内更新"), systemImage: "shippingbox")
                            .font(.system(size: Theme.FontSize.md, weight: .medium))
                        Text(updater.channel == .local
                             ? UIStrings.text("Install the latest release once to get future updates here. If it’s a community build without Apple notarization, macOS may block the first launch.",
                                              "手动安装一次发布版，以后就能在这里更新。如果下载的是未经 Apple 公证的社区版，首次打开时系统可能会拦截。")
                             : UIStrings.text("This copy can’t verify the update source. Reinstall a trusted release to turn updates back on.",
                                              "无法验证更新来源。请重新安装可信的发布版，再检查更新。"))
                            .font(.system(size: Theme.FontSize.base))
                            .foregroundStyle(Theme.mutedForeground)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(UIStrings.text("Quit Glossa, open Glossa.dmg, drag Glossa to Applications and choose Replace, then open it from there.",
                                            "先退出 Glossa，再打开 Glossa.dmg。把 Glossa 拖进「应用程序」，选「替换」后从那里打开。"))
                            .font(.system(size: Theme.FontSize.base))
                            .fixedSize(horizontal: false, vertical: true)
                        if updater.channel == .local { releasesButton }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                note(UIStrings.text("If the app’s signature changes, macOS may ask for permissions again.",
                                    "如果应用签名有变化，macOS 可能会让你重新授权。"), symbol: "info.circle")
            }
        }
    }

    @ViewBuilder private var updateButton: some View {
        if updater.channel == .release {
            if updater.canCheck {
                Button(updater.actionTitle, action: updater.check)
                    .buttonStyle(PrimaryButtonStyle()).fixedSize()
            } else {
                ProgressView().controlSize(.small).accessibilityLabel(status)
            }
        } else if let installer = updater.channel.manualInstaller {
            Button { open(installer.absoluteString) } label: {
                Label(UIStrings.text("Download Glossa.dmg", "下载 Glossa.dmg"), systemImage: "arrow.down.circle")
            }.buttonStyle(PrimaryButtonStyle()).disabled(openingLink).fixedSize()
        } else {
            releasesButton
        }
    }

    @ViewBuilder private func transfer(_ progress: UpdateProgress) -> some View {
        if progress.stage == .ready {
            VStack(alignment: .leading, spacing: 5) {
                Label(UIStrings.text("Update ready", "更新已就绪"), systemImage: "checkmark.circle.fill")
                    .font(.system(size: Theme.FontSize.md, weight: .semibold)).foregroundStyle(Theme.successText)
                Text(UIStrings.text("You can keep translating.", "可以继续使用 Glossa。"))
                    .font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground)
            }
            Spacer(minLength: 0)
            Button(UIStrings.text("Install on Quit", "退出时安装")) { progress.finish(onQuit: true) }
                .buttonStyle(SecondaryButtonStyle()).fixedSize()
            let restart = UIStrings.text("Restart Glossa", "重启并安装")
            Button(restart) {
                if updater.hasOpenDraft() { confirmingRestart = true }
                else { progress.finish(onQuit: false) }
            }
            .buttonStyle(PrimaryButtonStyle()).fixedSize()
            .confirmationDialog(UIStrings.text("Restart and discard your open draft?", "重启会丢弃正在编辑的草稿，仍要继续吗？"),
                                isPresented: $confirmingRestart, titleVisibility: .visible) {
                Button(restart, role: .destructive) { progress.finish(onQuit: false) }
                Button(UIStrings.Popover.cancel, role: .cancel) {}
            }
        } else {
            let downloading = progress.stage == .downloading
            let title = downloading
                ? (progress.isDelta == true ? UIStrings.text("Downloading changes", "正在下载增量更新")
                                           : UIStrings.text("Downloading full update", "正在下载完整更新"))
                : UIStrings.text("Preparing update", "正在准备更新")
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title).font(.system(size: Theme.FontSize.md, weight: .semibold))
                    Spacer(minLength: 0)
                    if let fraction = progress.fraction {
                        Text(fraction, format: .percent.precision(.fractionLength(0)))
                            .font(.system(size: Theme.FontSize.sm)).monospacedDigit()
                    }
                }
                ProgressView(value: progress.fraction).progressViewStyle(.linear).controlSize(.small)
                    .tint(Theme.primary).frame(height: 8).accessibilityLabel(title)
                if downloading {
                    let bytes = fileSize(progress.received)
                    Text(progress.fraction == nil ? bytes : bytes + " / " + fileSize(progress.total))
                        .font(.system(size: Theme.FontSize.sm)).monospacedDigit().foregroundStyle(Theme.mutedForeground)
                }
            }
            if downloading {
                Button(UIStrings.Popover.cancel, action: progress.cancel)
                    .buttonStyle(SecondaryButtonStyle()).fixedSize()
            }
        }
    }

    private var releasesButton: some View {
        Button { open(Updater.Channel.releases) } label: {
            Label(UIStrings.text("GitHub Releases", "GitHub 发布页"), systemImage: "arrow.up.right")
        }
        .buttonStyle(SecondaryButtonStyle()).disabled(openingLink).fixedSize()
        .help(UIStrings.text("View installation instructions and checksums", "查看安装说明和校验值"))
    }

    private func open(_ link: String) {
        guard !openingLink else { return }
        guard let url = URL(string: link) else { failedLink = link; return }
        failedLink = nil
        openingLink = true
        openURL(url) { opened in
            openingLink = false
            if !opened { failedLink = link }
        }
    }

    private func note(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.system(size: Theme.FontSize.sm))
            .foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
    }
}
