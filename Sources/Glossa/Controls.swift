import GlossaCore
import SwiftUI

/// Small toolbar actions keep a full click target even with compact SF Symbols.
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
        .buttonStyle(ToolButtonStyle(selected: selected, feedback: feedback))
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct ToolButtonStyle: ButtonStyle {
    var selected = false
    var feedback: Bool?
    var drawsSelection = true
    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration, selected: selected, feedback: feedback, drawsSelection: drawsSelection)
    }

    private struct Surface: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        let feedback: Bool?
        let drawsSelection: Bool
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
            let shape = RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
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

struct EngineMenu: View {
    let active: EngineKind
    let choices: [EngineKind]
    let preferred: EngineKind
    let choose: (EngineKind) -> Void
    let makeDefault: (EngineKind) -> Void
    let settings: () -> Void
    var compact = false

    var body: some View {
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
            HStack(spacing: 5) {
                Image(systemName: active == .apple ? "laptopcomputer" : "globe")
                if !compact { Text(UIStrings.Engines.name(active)) }
            }
            .font(.system(size: Theme.FontSize.sm, weight: .medium))
            .foregroundStyle(Theme.accentForeground)
            .padding(.horizontal, 3)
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

    private var fill: Color {
        if let feedback { return feedback ? Theme.successSoft : Theme.dangerSoft }
        if prominent {
            return configuration.isPressed ? Theme.primaryActive : hover && enabled ? Theme.primaryHover : Theme.primary
        }
        return configuration.isPressed ? Theme.input : hover && enabled ? Theme.hover : Theme.card
    }

    private var foreground: Color {
        if let feedback { return feedback ? Theme.successText : Theme.dangerText }
        return prominent ? Theme.primaryForeground : Theme.foreground
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
        configuration.label
            .font(.system(size: Theme.FontSize.base, weight: .medium))
            .labelStyle(.titleAndIcon)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .foregroundStyle(foreground)
            .background(fill, in: shape)
            .overlay {
                if feedback == nil && (!prominent || contrast == .increased) {
                    shape.strokeBorder(prominent ? Theme.foreground : Theme.input)
                }
            }
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed && !reducedMotion ? 0.97 : 1)
            .onHover { hover = $0 }
            .animation(reducedMotion ? nil : Theme.Motion.touch, value: hover)
            .animation(reducedMotion ? nil : Theme.Motion.touch, value: configuration.isPressed)
            // Change foreground and fill together. Between a dark action and
            // a light confirmation, interpolating both erases the contrast.
            .animation(nil, value: feedback)
    }
}
