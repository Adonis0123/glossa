import GlossaCore
import SwiftUI

enum ClipTransferStyle {
    static let width: CGFloat = 480

    static func color(_ tint: ClipCategory.Tint) -> Color {
        switch tint {
        case .gray: .gray
        case .green: .green
        case .blue: .blue
        case .purple: .purple
        case .pink: .pink
        case .orange: .orange
        case .yellow: .yellow
        }
    }
}

struct ClipTransferPage<Content: View, Buttons: View>: View {
    var hint: String?
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            content
            HStack(spacing: 8) {
                if let hint {
                    Text(hint).font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground).lineLimit(2)
                }
                Spacer(minLength: 8)
                buttons.fixedSize()
            }
            .frame(minHeight: 30)
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 18)
        .frame(width: ClipTransferStyle.width)
        .background(Theme.background)
        .foregroundStyle(Theme.foreground)
        .tint(Theme.link)
        .textFieldStyle(.roundedBorder)
    }
}

// WHY: Waiting, success and failure share one shape, so the window does not rearrange itself between them.
struct ClipTransferNotice: View {
    enum Tone { case plain, success, danger }

    var symbol: String?
    var tone = Tone.plain
    let title: String
    var detail: String?

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Group {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: Theme.FontSize.lg, weight: .semibold)).foregroundStyle(ink)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: 36, height: 36)
            .background(fill, in: RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: Theme.FontSize.md, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail).font(.system(size: Theme.FontSize.base)).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(minHeight: 36, alignment: .center)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var ink: Color {
        switch tone {
        case .plain: Theme.accentForeground
        case .success: Theme.successText
        case .danger: Theme.dangerText
        }
    }

    private var fill: Color {
        switch tone {
        case .plain: Theme.selected
        case .success: Theme.successSoft
        case .danger: Theme.dangerSoft
        }
    }
}

struct ClipTransferWarning: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: Theme.FontSize.sm, weight: .medium))
            .foregroundStyle(Theme.warningText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.warningSoft, in: RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
    }
}

struct ClipTransferTag: View {
    let category: ClipCategory

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: category.symbol).foregroundStyle(ClipTransferStyle.color(category.tint))
            Text(category.name).lineLimit(1)
            if category.isPrivate { Image(systemName: "lock.fill").imageScale(.small).foregroundStyle(Theme.mutedForeground) }
        }
        .font(.system(size: Theme.FontSize.xs, weight: .medium))
        .foregroundStyle(Theme.foreground)
        .padding(.horizontal, 6)
        .frame(height: 20)
        .background(Theme.muted, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
    }
}
