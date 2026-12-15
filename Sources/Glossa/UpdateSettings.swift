import SwiftUI

struct UpdateSettings: View {
    let updater: Updater
    let version: String
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.openURL) private var openURL
    @ViewState private var failedLink: String?
    @ViewState private var openingLink = false

    private var status: String {
        switch updater.channel {
        case .local:
            return UIStrings.text("Local build · manual installation", "本地构建 · 手动安装")
        case .invalid:
            return UIStrings.text("Update verification is unavailable.", "无法验证更新。")
        case .release:
            if let available = updater.availableVersion {
                return UIStrings.text("New version ", "发现新版 ") + available
            }
            guard updater.canCheck else { return updater.actionTitle }
            if let date = updater.lastCheck {
                return UIStrings.text("Last checked ", "上次检查 ") + date.formatted(date: .abbreviated, time: .shortened)
            }
            return UIStrings.text("Not checked for updates yet.", "还没检查过更新。")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ThemedSection {
                HStack(spacing: 12) {
                    AppMark(size: 52)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Glossa · " + version)
                            .font(.system(size: Theme.FontSize.md, weight: .semibold))
                            .textSelection(.enabled)
                        Text(status)
                            .font(.system(size: Theme.FontSize.sm))
                            .foregroundStyle(updater.channel == .invalid ? Theme.dangerText : Theme.mutedForeground)
                    }
                    Spacer(minLength: 0)
                    if updater.channel == .release {
                        if updater.canCheck {
                            Button(updater.actionTitle, action: updater.check)
                                .buttonStyle(PrimaryButtonStyle()).fixedSize()
                        } else {
                            ProgressView().controlSize(.small).accessibilityLabel(updater.actionTitle)
                        }
                    } else if let installer = updater.channel.manualInstaller {
                        Button { open(installer.absoluteString) } label: {
                            Label(UIStrings.text("Download Glossa.dmg", "下载 Glossa.dmg"), systemImage: "arrow.down.circle")
                        }.buttonStyle(PrimaryButtonStyle()).disabled(openingLink).fixedSize()
                    } else {
                        releasesButton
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
                    let download = UIStrings.text("Download and install on quit", "下载更新并在退出时安装")
                    ThemedRow(download, help: UIStrings.text("Downloads and verifies updates in the background. macOS may ask you to approve installation.",
                                                             "在后台下载并验证更新。安装时 macOS 可能会要求确认。")) {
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
        .animation(reducedMotion ? nil : Theme.Motion.feedback, value: updater.canCheck)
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
