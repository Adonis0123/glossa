import SwiftUI

// WHY: Installation help must remain available offline even when Glossa cannot launch.
@MainActor
enum InstallGuide {
    static func write(to url: URL, community: Bool) throws {
        let guide = VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 10) {
                Text(verbatim: "Keyling 键灵").foregroundStyle(Theme.accentForeground)
                Text(verbatim: "First launch  /  首次打开")
                Spacer()
                Text(verbatim: "macOS 26+").font(.system(size: Theme.FontSize.base))
                    .foregroundStyle(Theme.mutedForeground)
            }.font(.system(size: Theme.FontSize.xl, weight: .semibold))
            if community {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: "This community build is self-signed and not notarized by Apple. On macOS 15+, approve Keyling at first launch (depending on macOS version, Glossa.dmg may also be blocked).")
                    Text(verbatim: "社区版使用项目自签证书，未经 Apple 公证。macOS 15 及以上首次启动需手动放行（视系统版本而定，安装包也可能被拦截）。")
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                .background(Theme.selected, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
            }
            section("If macOS blocks Keyling", [
                "Download Glossa.dmg directly from GitHub Releases in Safari or Chrome and verify SHA-256 against SHA256SUMS.txt. Avoid saving it in Mac App Store Feishu or WeChat, which may add quarantine flag 0x0004 and cause -10810 or Operation not permitted even after Open Anyway.",
                "Drag Keyling into Applications, eject the disk image, then open Keyling. If macOS can’t verify the app, click Done (not Move to Trash), then open System Settings → Privacy & Security → Security and click Open Anyway next to Keyling (repeat for Glossa.dmg if the image was blocked too).",
                "If macOS warns that Keyling is damaged, contains malware, or could harm your Mac, stop and don’t open it."
            ], warning: true)
            section("如果 macOS 阻止打开 Keyling", [
                "请用 Safari 或 Chrome 从 GitHub 发布页直接下载 Glossa.dmg，并对照 SHA256SUMS.txt 核对 SHA-256。避免在 Mac App Store 版飞书或微信内保存安装包，沙盒可能附加 0x0004 隔离标记，导致点「仍要打开」后仍报 -10810 或 Operation not permitted。",
                "先把 Keyling 拖进「应用程序」并推出磁盘映像，再从「应用程序」启动。若提示无法验证，点「完成」（不要点「移到废纸篓」），再去「系统设置 → 隐私与安全性 → 安全性」点 Keyling 旁的「仍要打开」并确认（若安装包也被拦截，按同样步骤放行 Glossa.dmg）。",
                "如果系统提示应用已损坏、含恶意软件或可能危害电脑，请停止安装，不要打开。"
            ], warning: true)
            Divider()
            section("Install and try it", [
                "Drag Keyling into Applications, eject the disk image, and open Keyling from Applications. In the menu bar, choose Settings → Setup Guide → Try It. Click MAPLE42 and press Return to copy it. No permissions required.",
                "To check for updates later, open Settings → Updates. Automatic checks and background downloads are optional."
            ])
            section("安装与试用", [
                "把 Keyling 拖进「应用程序」，推出磁盘映像后再从「应用程序」打开。点菜单栏的 Keyling 图标，选「设置 → 使用指南 → 试试选词」。点一下 MAPLE42，按回车就能复制。试用示例不用授权。",
                "以后可以在「设置 → 软件更新」里检查更新，自动检查和后台下载都可按需开启。"
            ])
            HStack {
                Text(verbatim: "Apple Support 102445  ↗")
                Spacer()
                Text(verbatim: "Apple 官方说明 102445  ↗")
            }.foregroundStyle(Theme.accentForeground).underline()
        }
        .foregroundStyle(Theme.foreground).font(.system(size: Theme.FontSize.md))
        .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        .padding(36).frame(width: 612).background(Theme.card)
        .environment(\.colorScheme, .light)

        let renderer = ImageRenderer(content: guide)
        var written = false
        renderer.render { size, draw in
            var bounds = CGRect(origin: .zero, size: size)
            guard let context = CGContext(url as CFURL, mediaBox: &bounds, nil) else { return }
            context.beginPDFPage(nil)
            draw(context)
            for (language, x) in [("en-us", 36.0), ("zh-cn", size.width - 236)] {
                let link = URL(string: "https://support.apple.com/\(language)/102445")!
                context.setURL(link as CFURL, for: CGRect(x: x, y: 30, width: 200, height: 32))
            }
            context.endPDFPage()
            context.closePDF()
            written = true
        }
        guard written else { throw CocoaError(.fileWriteUnknown) }
    }

    private static func section(_ title: String, _ paragraphs: [String], warning: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: Theme.FontSize.lg, weight: .semibold))
            ForEach(paragraphs, id: \.self) { paragraph in
                Text(paragraph).foregroundStyle(warning && paragraph == paragraphs.last ? Theme.dangerText : Theme.foreground)
            }
        }
    }
}
