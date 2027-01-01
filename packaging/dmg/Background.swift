import AppKit
import SwiftUI

// WHY: Finder draws the real application and destination on top of this background.
@main
struct Background {
    @MainActor static func main() throws {
        let output = URL(fileURLWithPath: CommandLine.arguments[1])
        let community = ProcessInfo.processInfo.environment["GLOSSA_NOTARIZE"] != "1"
        guard let menuIcon = NSImage(contentsOfFile: "Resources/MenuBarIcon@2x.png") else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        try InstallGuide.write(to: output.appendingPathComponent("Help 安装帮助.pdf"), community: community)
        for scale in [1, 2] {
            let view = ZStack {
                Theme.background
                VStack(spacing: 7) {
                    Text(verbatim: "Drag Keyling to Applications")
                        .font(.system(size: Theme.FontSize.xl, weight: .semibold))
                    Text(verbatim: "将 Keyling 拖入“应用程序”")
                        .font(.system(size: Theme.FontSize.md)).foregroundStyle(Theme.mutedForeground)
                }
                .position(x: 320, y: 49)
                Path { path in
                    path.move(to: CGPoint(x: 282, y: 146))
                    path.addLine(to: CGPoint(x: 358, y: 146))
                    path.move(to: CGPoint(x: 341, y: 129))
                    path.addLine(to: CGPoint(x: 358, y: 146))
                    path.addLine(to: CGPoint(x: 341, y: 163))
                }
                .stroke(Theme.foreground, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                VStack(spacing: 5) {
                    HStack(spacing: 5) {
                        Text(verbatim: "Open Keyling from Applications. Look for")
                        Image(nsImage: menuIcon).renderingMode(.template).resizable().frame(width: 22, height: 18)
                        Text(verbatim: "in the menu bar.")
                    }
                    Text(verbatim: "从“应用程序”打开 Keyling，在屏幕顶部的菜单栏找到它。")
                        .foregroundStyle(Theme.mutedForeground)
                }
                .font(.system(size: Theme.FontSize.md))
                .position(x: 320, y: 261)

                RoundedRectangle(cornerRadius: Theme.Radius.xl)
                    .fill(Theme.card).frame(width: 588, height: 152)
                    .position(x: 320, y: 384)
                VStack(alignment: .leading, spacing: 7) {
                    Text(verbatim: "First launch help   ·   首次打开帮助")
                        .font(.system(size: Theme.FontSize.lg, weight: .semibold)).foregroundStyle(Theme.foreground)
                    Text(verbatim: community
                         ? "This community build is not notarized by Apple.\nSelect the PDF and press Space to preview the guide."
                         : "Select the PDF and press Space to preview the guide.")
                    Text(verbatim: community
                         ? "社区版未经 Apple 公证。选中左侧文档，按空格键预览。"
                         : "选中左侧文档，按空格键预览安装帮助。")
                    Text(verbatim: "Stop if damaged or harmful.   若提示损坏或有害，请停止安装。")
                        .foregroundStyle(Theme.dangerText)
                }
                .font(.system(size: Theme.FontSize.base)).foregroundStyle(Theme.mutedForeground)
                .frame(width: 400, alignment: .leading).position(x: 398, y: 384)
            }
            .frame(width: 640, height: 544)
            .foregroundStyle(Theme.foreground)
            .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = CGFloat(scale)
            guard let image = renderer.cgImage,
                  let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: output.appendingPathComponent(scale == 1 ? "background.png" : "background@2x.png"))
        }
    }
}
