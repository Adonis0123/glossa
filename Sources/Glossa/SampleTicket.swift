import SwiftUI

/// Rendered locally so the first exercise works before the user shares any screen pixels.
/// It follows the same Vision and text selection path as an actual screenshot.
@MainActor
struct SampleTicket: View {
    static let reference = "MAPLE42"

    static func image() -> CGImage? {
        let renderer = ImageRenderer(content: Self().environment(\.colorScheme, .light))
        renderer.scale = 2
        return renderer.cgImage
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .leading) {
                landscape
                VStack(alignment: .leading, spacing: 10) {
                    Text(verbatim: "Rail pass")
                        .font(.system(size: Theme.FontSize.base, weight: .semibold)).tracking(1)
                    Text(verbatim: "Kyoto to Tokyo")
                        .font(.system(size: Theme.FontSize.xl * 1.6, weight: .bold, design: .serif))
                }
                .foregroundStyle(Theme.successText)
                .padding(.leading, 30)
            }
            .frame(height: 118)
            .background(Theme.successSoft)
            HStack(spacing: 0) {
                field("Train departure", "09:24")
                Spacer()
                field("Train platform", "12")
                Spacer()
                field("Seat", "8A")
                Spacer()
                field("Booking code", Self.reference)
            }
            .padding(.horizontal, 30)
            .padding(.vertical, 22)
            Rectangle().fill(Theme.input).frame(height: 1)
            Text(verbatim: "Please show this ticket to the train conductor.")
                .font(.system(size: Theme.FontSize.md))
                .foregroundStyle(Theme.mutedForeground)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 30).padding(.vertical, 16)
        }
        .frame(width: 536)
        .background(Theme.card)
        .foregroundStyle(Theme.foreground)
    }

    private func field(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: label)
                .foregroundStyle(Theme.mutedForeground)
                .font(.system(size: Theme.FontSize.sm, weight: .medium))
            Text(verbatim: value)
                .font(.system(size: Theme.FontSize.xl, weight: .semibold, design: .monospaced))
        }
    }

    private var landscape: some View {
        Canvas { context, _ in
            func shape(_ points: [CGPoint], _ color: Color) {
                var path = Path()
                path.addLines(points)
                path.closeSubpath()
                context.fill(path, with: .color(color))
            }
            context.fill(Path(ellipseIn: CGRect(x: 446, y: 16, width: 49, height: 49)), with: .color(Theme.primary))
            shape([.init(x: 248, y: 118), .init(x: 320, y: 92), .init(x: 379, y: 34),
                   .init(x: 405, y: 34), .init(x: 464, y: 87), .init(x: 536, y: 108), .init(x: 536, y: 118)],
                  Theme.successText.opacity(0.56))
            shape([.init(x: 350, y: 63), .init(x: 379, y: 34), .init(x: 405, y: 34),
                   .init(x: 437, y: 63), .init(x: 404, y: 52), .init(x: 391, y: 65), .init(x: 380, y: 54)],
                  Theme.card)
            shape([.init(x: 290, y: 118), .init(x: 350, y: 95), .init(x: 412, y: 101),
                   .init(x: 496, y: 75), .init(x: 536, y: 72), .init(x: 536, y: 118)], Theme.successText)
        }
    }
}
