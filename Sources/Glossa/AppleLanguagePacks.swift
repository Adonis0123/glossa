import AppKit
import GlossaCore
import SwiftUI

/// Apple checks the English–Simplified Chinese pair in both directions.
/// A pair needing setup doesn't tell us which individual language is missing.
enum ApplePackStatus: Equatable {
    case checking, installed, needsDownload, unavailable

    init(_ status: EngineStatus?, checking: Bool) {
        if checking {
            self = .checking
        } else {
            switch status {
            case .ready: self = .installed
            case .needsSetup: self = .needsDownload
            case nil: self = .unavailable
            }
        }
    }
}

enum AppleLanguageSettings {
    static func isSystemSettings(_ application: URL, in directories: [URL]) -> Bool {
        let handler = application.resolvingSymlinksInPath().standardizedFileURL.path
        return directories.contains {
            $0.appendingPathComponent("System Settings.app").resolvingSymlinksInPath().standardizedFileURL.path == handler
        }
    }
}

struct AppleLanguagePacks: View {
    let status: EngineStatus?
    let checking: Bool
    let openOnboarding: () -> Void
    let refresh: () -> Void
    @Environment(\.appearsActive) private var active
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @ViewState private var checkOnReturn = false
    @ViewState private var openingSettings = false
    @ViewState private var openFailed = false

    private var availability: ApplePackStatus { ApplePackStatus(status, checking: checking) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(LanguagePair.englishChinese.title)
                        .font(.system(size: Theme.FontSize.base, weight: .medium))
                    detail.font(.system(size: Theme.FontSize.sm))
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if availability == .needsDownload {
                    Button(UIStrings.text("Download Guide…", "下载引导…")) {
                        checkOnReturn = true
                        openOnboarding()
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .help(UIStrings.text("Open Setup Guide and click Download next to this language pair.",
                                         "打开使用指南，点这组语言旁边的「下载」。"))
                }
                IconAction(UIStrings.text("Check Offline Languages Again", "重新检查离线语言包"),
                           "arrow.clockwise", action: refresh)
                    .disabled(checking)
            }
            Divider().overlay(Theme.border)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(UIStrings.text("Download or Remove Languages", "下载或卸载语言包"))
                        .font(.system(size: Theme.FontSize.base, weight: .medium))
                        .foregroundStyle(Theme.foreground)
                    Spacer(minLength: 8)
                    Button(action: openLanguageSettings) {
                        Label {
                            Text(UIStrings.text("Manage Languages", "管理语言包"))
                        } icon: {
                            if openingSettings {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.up.right")
                            }
                        }
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(openingSettings)
                    .help(UIStrings.text("Open Translation Languages in System Settings", "在系统设置里打开「翻译语言」"))
                }
                if openFailed {
                    Text(UIStrings.text("Couldn’t open System Settings. Follow the path below.",
                                        "没能打开系统设置。你可以按下面的路径找到它。"))
                        .foregroundStyle(Theme.dangerText)
                }
                Text(UIStrings.text("System Settings → General → Language & Region → Translation Languages",
                                    "系统设置 → 通用 → 语言与地区 → 翻译语言"))
                    .textSelection(.enabled)
                Text(UIStrings.text("Click Download next to a language to install it, or Remove to uninstall it.",
                                    "点语言旁的「下载」安装，点「移除」就能卸载。"))
            }
            .font(.system(size: Theme.FontSize.sm))
            .foregroundStyle(Theme.mutedForeground)
            .fixedSize(horizontal: false, vertical: true)
        }
        .animation(reducedMotion ? nil : Theme.Motion.feedback, value: availability)
        .onChange(of: active) { _, active in
            if active { refreshAfterSetup() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshAfterSetup()
        }
    }

    private func refreshAfterSetup() {
        guard checkOnReturn else { return }
        checkOnReturn = false
        refresh()
    }

    @ViewBuilder private var detail: some View {
        switch availability {
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(UIStrings.text("Checking offline languages…", "正在检查离线语言包…"))
            }.foregroundStyle(Theme.mutedForeground)
        case .installed:
            Label(UIStrings.text("Installed for offline translation", "已安装，可离线翻译"), systemImage: "checkmark.circle.fill")
                .foregroundStyle(Theme.successText)
        case .needsDownload:
            Label(UIStrings.text("Download to translate offline", "下载后可离线翻译"), systemImage: "arrow.down.circle")
                .foregroundStyle(Theme.warningText)
        case .unavailable:
            Label(UIStrings.text("Couldn’t check installed languages. Try again.", "没能检查已安装的语言包，请重试。"),
                  systemImage: "exclamationmark.circle")
                .foregroundStyle(Theme.warningText)
        }
    }

    private func openLanguageSettings() {
        // macOS owns these shared downloads. Always display the manual path too,
        // as a system release can change which anchors Settings recognises.
        let workspace = NSWorkspace.shared
        let directories = FileManager.default.urls(for: .applicationDirectory, in: .systemDomainMask)
        checkOnReturn = true
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension?translation"),
              let handler = workspace.urlForApplication(toOpen: url)?.resolvingSymlinksInPath(),
              AppleLanguageSettings.isSystemSettings(handler, in: directories),
              Bundle(url: handler)?.bundleIdentifier == "com.apple.systempreferences" else {
            openFailed = true
            return
        }
        openFailed = false
        openingSettings = true
        Task {
            defer { openingSettings = false }
            do {
                _ = try await workspace.open([url], withApplicationAt: handler, configuration: .init())
            } catch {
                openFailed = true
            }
        }
    }
}
