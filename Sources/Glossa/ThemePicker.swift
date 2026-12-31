import SwiftUI

private extension ColorTheme {
    var title: String {
        switch self {
        case .teal: UIStrings.text("Optical Jade", "翡翠青")
        case .amber: UIStrings.text("Solar Amber", "琥珀金")
        case .sky: UIStrings.text("Pacific Azure", "晴空蓝")
        }
    }
}

struct ThemePicker: View {
    @Binding var selection: ColorTheme
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewState private var hovered: ColorTheme?
    @FocusState private var focused: ColorTheme?

    var body: some View {
        let title = UIStrings.text("Color Theme", "主题颜色")
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: Theme.FontSize.sm, weight: .semibold))
                .foregroundStyle(Theme.mutedForeground)
            HStack(spacing: 8) {
                ForEach(ColorTheme.allCases, id: \.self) { option in
                    choice(option)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(title)
            .onMoveCommand { direction in
                guard let focused, let index = ColorTheme.allCases.firstIndex(of: focused),
                      direction == .left || direction == .right else { return }
                let next = index + (direction == .left ? -1 : 1)
                guard ColorTheme.allCases.indices.contains(next) else { return }
                selection = ColorTheme.allCases[next]
                self.focused = selection
            }
        }
    }

    private func choice(_ option: ColorTheme) -> some View {
        let active = selection == option
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous)
        let colors = option.colors
        return Button { selection = option } label: {
            HStack(spacing: 6) {
                Circle().fill(colors.primary)
                    .overlay {
                        Circle().fill(.white.opacity(0.5)).scaleEffect(1.65).offset(x: -11, y: -11)
                        Circle().fill(.black.opacity(0.22)).scaleEffect(1.55).offset(x: 17, y: 18)
                    }
                    .clipShape(Circle())
                    .frame(width: 28, height: 28)
                    .accessibilityHidden(true)
                Text(option.title)
                    .font(.system(size: Theme.FontSize.base, weight: .medium))
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(active ? colors.accentForeground : Theme.foreground)
                Spacer(minLength: 0)
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: Theme.FontSize.lg))
                    .foregroundStyle(colors.accentForeground)
                    .opacity(active ? 1 : 0)
                    .transaction { $0.animation = nil }
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 50)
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
}
