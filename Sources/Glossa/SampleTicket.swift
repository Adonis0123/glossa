import AppKit
import SwiftUI

/// The offline exercise uses the same Vision and selection path as a real screenshot.
@MainActor
struct SampleTicket: View {
    static let reference = "MAPLE42"
    static let width: CGFloat = 552

    static func image() -> CGImage? {
        let renderer = ImageRenderer(content: Self().environment(\.colorScheme, .light))
        renderer.scale = 2
        return renderer.cgImage
    }

    private static let photo = Bundle.main.url(forResource: "RockyRail", withExtension: "jpg")
        .flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        VStack(spacing: 0) {
            if let photo = Self.photo {
                Image(nsImage: photo).resizable().interpolation(.high)
                    .frame(width: Self.width, height: Self.width / 3)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: "Vancouver to Jasper")
                    .font(.system(size: Theme.FontSize.xl * 1.4, weight: .bold, design: .serif))
                Spacer()
                Text(verbatim: "MOUNTAIN RAIL")
                    .font(.system(size: Theme.FontSize.sm, weight: .semibold))
                    .tracking(1.5)
                    .foregroundStyle(Theme.accentForeground)
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 12)
            Rectangle().fill(Theme.border).frame(height: 1)
            HStack(spacing: 0) {
                field("Departure time", "09:24")
                Spacer()
                field("Train platform", "12")
                Spacer()
                field("Seat", "8A")
                Spacer()
                Rectangle().fill(Theme.input).frame(width: 1, height: 40)
                Spacer()
                field("Booking code", Self.reference)
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 17)
            Rectangle().fill(Theme.border).frame(height: 1)
            Text(verbatim: "Enjoy Rocky Mountain views along the way.")
                .font(.system(size: Theme.FontSize.md))
                .foregroundStyle(Theme.mutedForeground)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 26).padding(.vertical, 13)
        }
        .frame(width: Self.width)
        .background(Theme.card)
        .foregroundStyle(Theme.foreground)
    }

    private func field(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: label)
                .foregroundStyle(Theme.mutedForeground)
                .font(.system(size: Theme.FontSize.sm, weight: .medium))
            Text(verbatim: value)
                .font(.system(size: Theme.FontSize.xl, weight: .semibold, design: .monospaced))
        }
    }
}
