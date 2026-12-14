import SwiftUI

struct UpdateSettings: View {
    let updater: Updater
    let version: String
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    private var status: String {
        switch updater.channel {
        case .local:
            return UIStrings.text("Local build · manual installation", "本地构建 · 手动安装")
        case .invalid:
            return UIStrings.text("Update verification is unavailable.", "无法验证软件更新。")
        case .release:
            if let available = updater.availableVersion {
                return UIStrings.text("New version ", "发现新版 ") + available
            }
            guard updater.canCheck else { return updater.actionTitle }
            if let date = updater.lastCheck {
                return UIStrings.text("Last checked ", "上次检查 ") + date.formatted(date: .abbreviated, time: .shortened)
            }
            return UIStrings.text("No update checks yet.", "还没有检查过更新。")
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
                    }
                }
            }
            if updater.channel == .release {
                ThemedSection {
                    let check = UIStrings.text("Check automatically", "自动检查更新")
                    ThemedRow(check, help: UIStrings.text("Check GitHub about once a day. Available updates appear in the menu bar.",
                                                          "大约每天检查一次 GitHub。有新版时会在菜单栏提醒。")) {
                        Toggle(check, isOn: Binding(get: { updater.automatic }, set: { updater.setAutomatic($0) }))
                            .labelsHidden().toggleStyle(.switch)
                    }
                    Divider().overlay(Theme.border)
                    let download = UIStrings.text("Download and install on quit", "自动下载，退出时安装")
                    ThemedRow(download, help: UIStrings.text("Download verified updates in the background. macOS may ask for approval.",
                                                             "后台下载并验证更新。macOS 可能要求你确认安装。")) {
                        Toggle(download, isOn: Binding(get: { updater.downloads }, set: { updater.setDownloads($0) }))
                            .labelsHidden().toggleStyle(.switch).disabled(!updater.allowsDownloads)
                    }
                }
                note(UIStrings.text("Update checks never include your text or screenshots.", "检查更新不会发送你的文字或截图。"),
                     symbol: "lock.shield")
            } else {
                ThemedSection {
                    VStack(alignment: .leading, spacing: 9) {
                        Label(UIStrings.text("How to update this copy", "如何更新当前版本"), systemImage: "shippingbox")
                            .font(.system(size: Theme.FontSize.md, weight: .medium))
                        Text(updater.channel == .local
                             ? UIStrings.text("This build has no release key, so it won’t check for updates. For in-app updates, install a signed release with an update key once it’s available.",
                                              "此版本未配置更新公钥，不会联网检查更新。正式版发布后，安装一次带更新公钥的版本，即可在应用内更新。")
                             : UIStrings.text("This copy can’t verify the release source. Install a trusted release again to restore updates.",
                                              "此版本无法验证更新来源。请重新安装可信的正式版。"))
                            .font(.system(size: Theme.FontSize.base))
                            .foregroundStyle(Theme.mutedForeground)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(UIStrings.text("Quit Glossa, open the disk image, then drag Glossa to Applications and choose Replace.",
                                            "先退出 Glossa，打开安装包，将 Glossa 拖入“应用程序”并选择“替换”。"))
                            .font(.system(size: Theme.FontSize.base))
                            .fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                note(UIStrings.text("If the signer changes, macOS may ask for permissions again.",
                                    "如果签名变更，macOS 可能会要求重新授权。"), symbol: "info.circle")
            }
        }
        .animation(reducedMotion ? nil : Theme.Motion.feedback, value: updater.canCheck)
    }

    private func note(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.system(size: Theme.FontSize.sm))
            .foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
    }
}
