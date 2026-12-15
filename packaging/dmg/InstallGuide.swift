import SwiftUI

/// A local, searchable guide that is available even if the app cannot launch.
@MainActor
enum InstallGuide {
    static func write(to url: URL, community: Bool) throws {
        let guide = VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 10) {
                Text(verbatim: "Glossa").foregroundStyle(Theme.accentForeground)
                Text(verbatim: "First launch  /  首次打开")
                Spacer()
                Text(verbatim: "macOS 26+").font(.system(size: Theme.FontSize.base))
                    .foregroundStyle(Theme.mutedForeground)
            }.font(.system(size: Theme.FontSize.xl, weight: .semibold))
            if community {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: "This community build is signed by the project and is not notarized by Apple.")
                    Text(verbatim: "社区版使用项目自己的证书签名，未经 Apple 公证。")
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                .background(Theme.selected, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
            }
            section("If macOS blocks Glossa", [
                "If macOS can’t verify the developer, check where you downloaded Glossa. Follow Apple’s steps below only if you trust this copy.",
                "If macOS warns that Glossa is damaged, contains malware, or could harm your Mac, stop and don’t open it."
            ], warning: true)
            section("如果 macOS 阻止打开 Glossa", [
                "如果系统提示无法验证开发者，先核对下载来源。确认这份安装包可信，再按下方 Apple 官方说明操作。",
                "如果系统提示应用已损坏、含恶意软件或可能危害电脑，请停止安装，不要打开。"
            ], warning: true)
            Divider()
            section("Install and try it", [
                "Drag Glossa into Applications and open it from there. In the menu bar, choose Setup Guide → Try It. Click MAPLE42 and press Return to copy it. No permissions required.",
                "To check for updates later, open Settings → Updates. Automatic checks and background downloads are optional."
            ])
            section("安装与试用", [
                "把 Glossa 拖进「应用程序」，再从那里打开。点菜单栏的 Glossa 图标，选「使用指南 → 试试选词」。点一下 MAPLE42，按回车就能复制。试用示例不用授权。",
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
            // Keep the two footer links separate. No network requests when the guide opens.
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
