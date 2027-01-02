import SwiftUI

struct ThemedSection<Content: View>: View {
    let title: String?
    @ViewBuilder let content: Content

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title).font(.system(size: Theme.FontSize.sm, weight: .semibold)).foregroundStyle(Theme.mutedForeground)
            }
            VStack(alignment: .leading, spacing: 14) { content }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    let shape = RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous)
                    shape.fill(Theme.card.shadow(.drop(color: Theme.cardShadow, radius: 1, y: 1)))
                        .overlay { shape.strokeBorder(Theme.cardRim, lineWidth: 0.5) }
                }
        }
    }
}

struct ThemedRow<Control: View>: View {
    let label: String
    var help: String?
    let helpColor: Color
    @ViewBuilder let control: Control

    init(_ label: String, help: String? = nil, helpColor: Color = Theme.mutedForeground, @ViewBuilder control: () -> Control) {
        self.label = label
        self.help = help
        self.helpColor = helpColor
        self.control = control()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.system(size: Theme.FontSize.base))
                if let help {
                    Text(help).font(.system(size: Theme.FontSize.sm)).foregroundStyle(helpColor).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            control
        }
    }
}

struct AppMark: View {
    let size: CGFloat
    private static let icon: NSImage = {
        #if DEBUG
        if ProcessInfo.processInfo.environment["GLOSSA_STUBS"] == "1",
           let image = NSImage(contentsOfFile: "Resources/AppIcon.icns") { return image }
        #endif
        return NSApp.applicationIconImage
    }()

    var body: some View {
        Image(nsImage: Self.icon).resizable().interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
