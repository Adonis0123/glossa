import SwiftUI

struct UpdateSettings: View {
    let updater: Updater
    let version: String
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.openURL) private var openURL
    @ViewState private var openFailed = false

    // Never derive a recovery link from a feed that failed verification.
    private static let releases = "https://github.com/Adonis0123/glossa/releases"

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
            return UIStrings.text("No update checks yet.", "尚未检查过更新。")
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
                    } else {
                        Button {
                            guard let page = URL(string: Self.releases) else { openFailed = true; return }
                            openURL(page) { opened in openFailed = !opened }
                        } label: {
                            Label(UIStrings.text("GitHub Releases", "GitHub 发布页"), systemImage: "arrow.up.right")
                        }
                        .buttonStyle(SecondaryButtonStyle()).fixedSize()
                        .help(UIStrings.text("Open GitHub Releases", "打开 GitHub 发布页"))
                    }
                }
                if openFailed {
                    note(UIStrings.text("Could not open your browser. Copy the link below.", "浏览器打开失败，请复制下方链接。"),
                         symbol: "exclamationmark.triangle")
                    Text(verbatim: Self.releases).font(.system(size: Theme.FontSize.base)).textSelection(.enabled)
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
                        Label(UIStrings.text("How to update this copy", "如何更新当前版本"), systemImage: "shippingbox")
                            .font(.system(size: Theme.FontSize.md, weight: .medium))
                        Text(updater.channel == .local
                             ? UIStrings.text("This local build needs manual updates. Once Glossa.dmg is available on GitHub, install it to get in-app updates.",
                                              "本地构建需要手动更新。GitHub 发布 Glossa.dmg 后，安装它就能在应用内更新。")
                             : UIStrings.text("This copy cannot verify the update source. Reinstall a trusted release to restore updates.",
                                              "此版本无法验证更新来源。请重新安装可信的正式版以恢复更新。"))
                            .font(.system(size: Theme.FontSize.base))
                            .foregroundStyle(Theme.mutedForeground)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(UIStrings.text("Quit Glossa, open Glossa.dmg, drag Glossa into Applications, and choose Replace.",
                                            "退出 Glossa，打开 Glossa.dmg，将 Glossa 拖入「应用程序」并选「替换」。"))
                            .font(.system(size: Theme.FontSize.base))
                            .fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                note(UIStrings.text("If the app’s signature changes, macOS may ask for permissions again.",
                                    "如果应用签名变更，macOS 可能会要求重新授权。"), symbol: "info.circle")
            }
        }
        .animation(reducedMotion ? nil : Theme.Motion.feedback, value: updater.canCheck)
    }

    private func note(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.system(size: Theme.FontSize.sm))
            .foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
    }
}
