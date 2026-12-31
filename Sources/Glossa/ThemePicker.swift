import SwiftUI

extension ColorTheme {
    var title: String {
        switch self {
        case .blue: UIStrings.text("Arc Blue", "Arc 澄空蓝")
        case .green: UIStrings.text("Arc Emerald", "Arc 翡翠绿")
        case .neutral: UIStrings.text("Arc Charcoal", "Arc 极简炭墨")
        case .amber: UIStrings.text("Arc Amber", "Arc 暖琥珀")
        }
    }

    var subtitle: String {
        switch self {
        case .blue: UIStrings.text("Official uiarc.dev blue", "uiarc.dev 官方澄蓝")
        case .green: UIStrings.text("Ink capsule · Emerald accent", "黑胶囊 · 官方翡翠点缀")
        case .neutral: UIStrings.text("Pure zero-chroma monochrome", "纯零色偏极简黑白")
        case .amber: UIStrings.text("Warm gold capsule & ink", "暖金胶囊与深墨字")
        }
    }
}

struct ThemePicker: View {
    @Binding var selection: ColorTheme
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewState private var hovered: ColorTheme?
    @FocusState private var focused: ColorTheme?

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
    ]

    var body: some View {
        let title = UIStrings.text("Color Theme", "主题颜色")
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: Theme.FontSize.sm, weight: .semibold))
                .foregroundStyle(Theme.mutedForeground)
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(ColorTheme.allCases, id: \.self) { option in
                    choice(option)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(title)
            .onMoveCommand { direction in
                guard let focused, let index = ColorTheme.allCases.firstIndex(of: focused) else { return }
                let delta: Int? = switch direction {
                case .left: -1
                case .right: 1
                case .up: -2
                case .down: 2
                default: nil
                }
                guard let delta, ColorTheme.allCases.indices.contains(index + delta) else { return }
                selection = ColorTheme.allCases[index + delta]
                self.focused = selection
            }
        }
    }

    private func choice(_ option: ColorTheme) -> some View {
        let active = selection == option
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let colors = option.colors
        let swatch = Theme.swatchDot(for: option)
        return Button { selection = option } label: {
            HStack(spacing: 10) {
                miniPreview(option: option, colors: colors, swatch: swatch)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.title)
                        .font(.system(size: Theme.FontSize.base, weight: active ? .semibold : .medium))
                        .lineLimit(1)
                        .foregroundStyle(active ? colors.accentForeground : Theme.foreground)
                    Text(option.subtitle)
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .foregroundStyle(Theme.mutedForeground)
                }
                Spacer(minLength: 0)
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(option == .neutral ? colors.accentForeground : swatch)
                    .opacity(active ? 1 : 0)
                    .transaction { $0.animation = nil }
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(active ? colors.selected : hovered == option ? Theme.hover : Theme.card, in: shape)
            .overlay {
                shape.strokeBorder(active || hovered == option ? colors.ring : Theme.border,
                                   lineWidth: active ? (contrast == .increased ? 2 : 1.5) : 1)
            }
            .contentShape(shape)
            .animation(reducedMotion ? nil : Theme.Motion.feedback, value: active)
            .animation(reducedMotion ? nil : Theme.Motion.touch, value: hovered)
        }
        .buttonStyle(.plain)
        .focused($focused, equals: option)
        .onHover { inside in
            if inside { hovered = option } else if hovered == option { hovered = nil }
        }
        .accessibilityLabel(option.title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func miniPreview(option: ColorTheme, colors: Theme.Palette, swatch: Color) -> some View {
        let cardShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return ZStack {
            HStack(spacing: 0) {
                Theme.muted
                Theme.card
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(swatch)
                        .overlay { Circle().strokeBorder(Theme.swatchRing, lineWidth: option == .neutral ? 0.75 : 0) }
                        .frame(width: 7, height: 7)
                    Capsule(style: .circular)
                        .fill(colors.selected)
                        .frame(width: 16, height: 5)
                    Spacer(minLength: 0)
                }
                HStack(spacing: 4) {
                    Spacer(minLength: 0)
                    Capsule(style: .circular)
                        .fill(colors.primary)
                        .frame(width: 18, height: 7)
                }
            }
            .padding(6)
        }
        .frame(width: 42, height: 30)
        .clipShape(cardShape)
        .overlay { cardShape.strokeBorder(Theme.border, lineWidth: 1) }
    }
}
