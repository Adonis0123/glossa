import GlossaCore
import SwiftUI

struct IconAction: View {
    let title: String
    let symbol: String
    var selected = false
    var feedback: Bool?
    let action: () -> Void

    init(_ title: String, _ symbol: String, selected: Bool = false, feedback: Bool? = nil, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.selected = selected
        self.feedback = feedback
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: Theme.FontSize.md, weight: .medium))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(ToolButtonStyle(selected: selected, feedback: feedback, capsule: true))
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct ToolButtonStyle: ButtonStyle {
    var selected = false
    var feedback: Bool?
    var drawsSelection = true
    var capsule = false
    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration, selected: selected, feedback: feedback, drawsSelection: drawsSelection, capsule: capsule)
    }

    private struct Surface: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        let feedback: Bool?
        let drawsSelection: Bool
        let capsule: Bool
        @Environment(\.accessibilityReduceMotion) private var reducedMotion
        @Environment(\.accessibilityDifferentiateWithoutColor) private var distinguish
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.isEnabled) private var enabled
        @ViewState private var hovering = false

        private var foreground: Color {
            if let feedback { return feedback ? Theme.successText : Theme.dangerText }
            if selected { return Theme.accentForeground }
            return hovering && enabled ? Theme.foreground : Theme.mutedForeground
        }

        private var fill: Color {
            if configuration.isPressed { return Theme.input }
            if let feedback { return feedback ? Theme.successSoft : Theme.dangerSoft }
            if selected { return drawsSelection ? Theme.selected : .clear }
            return hovering && enabled ? Theme.hover : .clear
        }

        var body: some View {
            if capsule {
                let shape = Capsule(style: .circular)
                styled(shape: shape)
            } else {
                let shape = RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                styled(shape: shape)
            }
        }

        private func styled<S: InsettableShape>(shape: S) -> some View {
            configuration.label
                .foregroundStyle(foreground)
                .background(fill, in: shape)
                .overlay {
                    if selected && drawsSelection {
                        shape.strokeBorder(contrast == .increased || distinguish ? Theme.ring : Theme.tintBorder)
                    }
                }
                .contentShape(Rectangle())
                .opacity(enabled ? 1 : 0.48)
                .scaleEffect(configuration.isPressed && !reducedMotion ? 0.97 : 1)
                .onHover { hovering = $0 }
                .animation(reducedMotion ? nil : Theme.Motion.touch, value: hovering)
                .animation(reducedMotion ? nil : Theme.Motion.touch, value: configuration.isPressed)
                .animation(reducedMotion || !drawsSelection ? nil : Theme.Motion.feedback, value: selected)
                .animation(reducedMotion ? nil : Theme.Motion.feedback, value: feedback)
        }
    }
}

struct LookupChipButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Chip(configuration: configuration)
    }

    private struct Chip: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.accessibilityReduceMotion) private var reducedMotion
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.isEnabled) private var enabled
        @ViewState private var hovering = false

        var body: some View {
            let shape = Capsule(style: .circular)
            configuration.label
                .foregroundStyle(Theme.accentForeground)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(Theme.PopoverChrome.lookupChipFill(hovering: hovering || configuration.isPressed), in: shape)
                .overlay {
                    shape.strokeBorder(contrast == .increased ? Theme.ring : Theme.PopoverChrome.lookupChipRim,
                                       lineWidth: contrast == .increased ? 1 : 0.5)
                }
                .contentShape(shape)
                .opacity(enabled ? 1 : 0.48)
                .scaleEffect(configuration.isPressed && !reducedMotion ? 0.97 : 1)
                .onHover { hovering = $0 }
                .animation(reducedMotion ? nil : Theme.Motion.touch, value: hovering)
                .animation(reducedMotion ? nil : Theme.Motion.touch, value: configuration.isPressed)
        }
    }
}

struct EngineMenu: View {
    let active: EngineKind
    let choices: [EngineKind]
    let preferred: EngineKind
    let choose: (EngineKind) -> Void
    let makeDefault: (EngineKind) -> Void
    let settings: () -> Void
    var compact = false
    @ViewState private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(Theme.activeSwatchDot)
                .overlay { Circle().strokeBorder(Theme.swatchRing, lineWidth: Theme.current == .neutral ? 0.75 : 0) }
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Menu {
                ForEach(choices, id: \.self) { engine in
                    Button { choose(engine) } label: {
                        let name = UIStrings.Engines.chipTitle(engine, isDefault: engine == preferred)
                        if engine == active { Label(name, systemImage: "checkmark") } else { Text(name) }
                    }
                }
                Divider()
                if active != preferred {
                    Button(UIStrings.Popover.makeDefault) { makeDefault(active) }
                }
                Button(UIStrings.Onboarding.engineSettings, action: settings)
            } label: {
                Group {
                    if compact {
                        Image(systemName: active == .apple ? "laptopcomputer" : "globe")
                    } else {
                        Text(UIStrings.Engines.name(active))
                    }
                }
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(hovering ? Theme.PopoverChrome.primaryInk : Theme.PopoverChrome.secondaryInk)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .tint(Theme.link)
            .fixedSize()
            .help(UIStrings.Popover.using(UIStrings.Engines.name(active)))
            .accessibilityLabel(UIStrings.Popover.currentEngine)
            .accessibilityValue(UIStrings.Engines.name(active))
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .frame(height: 28)
        .background(hovering ? Theme.hover : .clear, in: Capsule(style: .circular))
        .onHover { hovering = $0 }
        .animation(reducedMotion ? nil : Theme.Motion.touch, value: hovering)
    }
}

struct ThemeQuickSwitcher: View {
    let select: (ColorTheme) -> Void
    @ViewState private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        let current = Theme.current
        let label = UIStrings.text("Color Theme", "主题颜色")
        Menu {
            ForEach(ColorTheme.allCases, id: \.self) { option in
                Button { select(option) } label: {
                    if option == current {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
        } label: {
            Color.clear.frame(width: 28, height: 28)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 28, height: 28)
        .background(hovering ? Theme.hover : .clear, in: Circle())
        .overlay {
            ZStack {
                Circle()
                    .strokeBorder(Theme.ringHalo, lineWidth: hovering ? 2.5 : 1.75)
                    .frame(width: 16, height: 16)
                Circle()
                    .fill(Theme.activeSwatchDot)
                    .overlay { Circle().strokeBorder(Theme.swatchRing, lineWidth: 0.75) }
                    .frame(width: 10.5, height: 10.5)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .contentShape(Circle())
        .onHover { hovering = $0 }
        .animation(reducedMotion ? nil : Theme.Motion.touch, value: hovering)
        .help(label + " · " + current.title)
        .accessibilityLabel(label)
        .accessibilityValue(current.title)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ActionSurface(configuration: configuration, prominent: true)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ActionSurface(configuration: configuration, prominent: false)
    }
}

struct CopyActionStyle: ButtonStyle {
    let prominent: Bool
    let feedback: Bool?

    func makeBody(configuration: Configuration) -> some View {
        ActionSurface(configuration: configuration, prominent: prominent, feedback: feedback)
    }
}

private struct ActionSurface: View {
    let configuration: ButtonStyleConfiguration
    let prominent: Bool
    var feedback: Bool? = nil
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var enabled
    @ViewState private var hover = false

    private var isProminentCopied: Bool { prominent && feedback == true }

    private var fill: Color {
        if isProminentCopied { return Theme.copiedButtonTopToken.color }
        if let feedback { return feedback ? Theme.successSoft : Theme.dangerSoft }
        if prominent {
            return configuration.isPressed ? Theme.primaryActive : hover && enabled ? Theme.primaryHover : Theme.primary
        }
        return configuration.isPressed
            ? Theme.PopoverChrome.secondaryPressedFill
            : hover && enabled ? Theme.PopoverChrome.secondaryHoverFill : Theme.PopoverChrome.secondaryFill
    }

    private var foreground: Color {
        if isProminentCopied { return Theme.copiedButtonForeground }
        if let feedback { return feedback ? Theme.successText : Theme.dangerText }
        return prominent ? Theme.primaryForeground : Theme.foreground
    }

    var body: some View {
        let radius = prominent ? Theme.PopoverChrome.ctaRadius : Theme.PopoverChrome.secondaryRadius
        let height = prominent ? Theme.PopoverChrome.ctaHeight : Theme.PopoverChrome.secondaryHeight
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        configuration.label
            .font(.system(size: Theme.FontSize.base, weight: .medium))
            .labelStyle(.titleAndIcon)
            .lineLimit(1)
            .padding(.horizontal, prominent ? 14 : 13)
            .frame(height: height)
            .foregroundStyle(foreground)
            .background(fill, in: shape)
            .overlay {
                if prominent {
                    if contrast == .increased {
                        shape.strokeBorder(Theme.foreground, lineWidth: 1)
                    }
                } else if feedback == nil {
                    let border = hover && enabled
                        ? Theme.PopoverChrome.secondaryHoverBorder
                        : Theme.PopoverChrome.secondaryBorder
                    shape.strokeBorder(border, lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.52)
            .scaleEffect(configuration.isPressed && !reducedMotion ? 0.97 : 1)
            .onHover { hover = $0 }
            .animation(reducedMotion ? nil : Theme.Motion.touch, value: hover)
            .animation(reducedMotion ? nil : Theme.Motion.touch, value: configuration.isPressed)
            .animation(prominent && !reducedMotion ? Theme.Motion.feedback : nil, value: feedback)
    }
}
