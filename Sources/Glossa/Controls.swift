import GlossaCore
import SwiftUI

struct IconAction: View {
    let title: String
    let symbol: String
    var size: CGFloat = 28
    var selected = false
    var feedback: Bool?
    let action: () -> Void

    init(_ title: String, _ symbol: String, size: CGFloat = 28, selected: Bool = false, feedback: Bool? = nil, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.size = size
        self.selected = selected
        self.feedback = feedback
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: Theme.FontSize.md, weight: .medium))
                .frame(width: size, height: size)
                .contentShape(Rectangle())
        }
        .buttonStyle(ToolButtonStyle(selected: selected, feedback: feedback, capsule: true))
        .contentShape(Rectangle())
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// WHY: The gray that marks a choice has to stand out from whatever it lies on.
@MainActor
enum NeutralSelection {
    case control, page, panel, row

    var fill: Color {
        switch self {
        case .control, .page: Theme.neutralSelectionOnPage
        case .panel: Theme.neutralSelection
        case .row: Theme.neutralRaised
        }
    }

    // WHY: Beside a gray choice a full hover would look more chosen than the choice itself.
    var hover: Color { self == .control ? Theme.hover : Theme.hover.opacity(0.5) }
}

struct ToolButtonStyle: ButtonStyle {
    var selected = false
    var feedback: Bool?
    var drawsSelection = true
    var capsule = false
    var selection = NeutralSelection.control
    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration, selected: selected, feedback: feedback, drawsSelection: drawsSelection, capsule: capsule, selection: selection)
    }

    private struct Surface: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        let feedback: Bool?
        let drawsSelection: Bool
        let capsule: Bool
        let selection: NeutralSelection
        @Environment(\.accessibilityReduceMotion) private var reducedMotion
        @Environment(\.accessibilityDifferentiateWithoutColor) private var distinguish
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.isEnabled) private var enabled
        @ViewState private var hovering = false

        private var foreground: Color {
            if let feedback { return feedback ? Theme.successText : Theme.dangerText }
            if selected { return drawsSelection ? Theme.foreground : Theme.accentForeground }
            return hovering && enabled ? Theme.foreground : Theme.mutedForeground
        }

        private var fill: Color {
            if configuration.isPressed { return Theme.input }
            if let feedback { return feedback ? Theme.successSoft : Theme.dangerSoft }
            if selected { return drawsSelection ? selection.fill : .clear }
            return hovering && enabled ? selection.hover : .clear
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
                    if selected && drawsSelection && (contrast == .increased || distinguish) { shape.strokeBorder(Theme.foreground) }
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

struct EngineModels: Equatable {
    let presets: [ModelPreset]
    let current: String
    let saved: String

    func isCurrent(_ id: String) -> Bool { id.caseInsensitiveCompare(current) == .orderedSame }
    func isSaved(_ id: String) -> Bool { id.caseInsensitiveCompare(saved) == .orderedSame }
    var usesSaved: Bool { isSaved(current) }
    var name: String { presets.first { isCurrent($0.id) }?.name ?? current }

    func title(_ preset: ModelPreset) -> String {
        if preset.id.isEmpty { return UIStrings.Settings.modelAutoFastest }
        let tier: String? = switch preset.tier {
        case "fastest": UIStrings.Settings.modelTierFastest
        case "balanced": UIStrings.Settings.modelTierBalanced
        case "accurate": UIStrings.Settings.modelTierAccurate
        case "lightweight": UIStrings.Settings.modelTierLightweight
        default: nil
        }
        return ([preset.name, tier, isSaved(preset.id) ? UIStrings.Image.defaultBadge : nil] as [String?]).compactMap(\.self).joined(separator: " · ")
    }
}

struct MenuChevron: View {
    var body: some View {
        Image(systemName: "chevron.down")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(Theme.mutedForeground)
            .accessibilityHidden(true)
    }
}

extension View {
    // WHY: A borderless menu paints its text and arrow in the tint. Drawn as a button, the label keeps its own colours and brings a `MenuChevron`.
    func neutralMenu() -> some View { menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden) }
}

struct EngineMenu: View {
    let active: EngineKind
    let choices: [EngineKind]
    let preferred: EngineKind
    let choose: (EngineKind) -> Void
    let makeDefault: (EngineKind) -> Void
    let settings: () -> Void
    var models: EngineModels?
    var chooseModel: (String) -> Void = { _ in }
    var compact = false
    @ViewState private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    // WHY: A model picked for this window must be visible, or two answers cannot be told apart.
    private var title: String { models.flatMap { $0.usesSaved ? nil : $0.name } ?? UIStrings.Engines.name(active) }

    var body: some View {
        HStack(spacing: 4) {
            if !compact { EngineMarkView(kind: active) }
            Menu {
                ForEach(choices, id: \.self) { engine in
                    EngineMenuRow(kind: engine, title: UIStrings.Engines.chipTitle(engine, isDefault: engine == preferred), isSelected: engine == active) {
                        choose(engine)
                    }
                }
                if let models, models.presets.count > 1 {
                    Section(UIStrings.Image.switchModel) {
                        ForEach(models.presets, id: \.id) { preset in
                            Toggle(models.title(preset), isOn: Binding(get: { models.isCurrent(preset.id) }, set: { _ in chooseModel(preset.id) }))
                        }
                    }
                }
                Divider()
                if active != preferred || models?.usesSaved == false {
                    Button(UIStrings.Popover.makeDefault) { makeDefault(active) }
                }
                Button(UIStrings.Onboarding.engineSettings, action: settings)
            } label: {
                HStack(spacing: 5) {
                    if compact {
                        EngineMarkView(kind: active)
                    } else {
                        Text(title)
                    }
                    MenuChevron()
                }
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.PopoverChrome.primaryInk)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .neutralMenu()
            .fixedSize()
            .help(UIStrings.Popover.using(title))
            .accessibilityLabel(UIStrings.Popover.currentEngine)
            .accessibilityValue(title)
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .frame(height: 28)
        .background(hovering ? Theme.hover : .clear, in: Capsule(style: .circular))
        .onHover { hovering = $0 }
        .animation(reducedMotion ? nil : Theme.Motion.touch, value: hovering)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ActionSurface(configuration: configuration, prominent: true)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        ActionSurface(configuration: configuration, prominent: false, compact: compact)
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
    var compact = false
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
        let radius = compact ? Theme.Radius.lg : prominent ? Theme.PopoverChrome.ctaRadius : Theme.PopoverChrome.secondaryRadius
        let height: CGFloat = compact ? 26 : prominent ? Theme.PopoverChrome.ctaHeight : Theme.PopoverChrome.secondaryHeight
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        configuration.label
            .font(.system(size: compact ? Theme.FontSize.sm : Theme.FontSize.base, weight: .medium))
            .labelStyle(.titleAndIcon)
            .lineLimit(1)
            .padding(.horizontal, compact ? 9 : prominent ? 14 : 13)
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
