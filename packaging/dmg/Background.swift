import AppKit
import SwiftUI

/// Finder draws the real application and destination on top of this background.
@main
struct Background {
    @MainActor static func main() throws {
        let output = URL(fileURLWithPath: CommandLine.arguments[1])
        for scale in [1, 2] {
            let view = ZStack {
                Theme.background
                VStack(spacing: 7) {
                    Text(verbatim: "Drag Glossa to Applications")
                        .font(.system(size: Theme.FontSize.xl, weight: .semibold))
                    Text(verbatim: "将 Glossa 拖入“应用程序”")
                        .font(.system(size: Theme.FontSize.md)).foregroundStyle(Theme.mutedForeground)
                }
                .position(x: 300, y: 57)
                Path { path in
                    path.move(to: CGPoint(x: 265, y: 168))
                    path.addLine(to: CGPoint(x: 335, y: 168))
                    path.move(to: CGPoint(x: 318, y: 151))
                    path.addLine(to: CGPoint(x: 335, y: 168))
                    path.addLine(to: CGPoint(x: 318, y: 185))
                }
                .stroke(Theme.primary, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                Text(verbatim: "Open Glossa from Applications   ·   从“应用程序”打开 Glossa")
                    .font(.system(size: Theme.FontSize.base)).foregroundStyle(Theme.mutedForeground)
                    .position(x: 300, y: 294)
            }
            .frame(width: 600, height: 400)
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
