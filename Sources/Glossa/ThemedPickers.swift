import GlossaCore
import SwiftUI

// WHY: A native pop-up takes its text and fill from the tint and ignores button styles. A menu can wear the bordered button next to it.
struct ThemedPopUp<Value: Hashable, Options: View>: View {
    let title: String
    let value: String
    var engine: EngineKind?
    @Binding var selection: Value
    @ViewBuilder let options: Options

    init(_ title: String, value: String, engine: EngineKind? = nil, selection: Binding<Value>, @ViewBuilder options: () -> Options) {
        self.title = title
        self.value = value
        self.engine = engine
        _selection = selection
        self.options = options()
    }

    var body: some View {
        Menu {
            Picker(title, selection: $selection) { options }.pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 7) {
                if let engine { EngineLabel(kind: engine, title: value) } else { Text(value).truncationMode(.middle) }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.mutedForeground)
                    .accessibilityHidden(true)
            }
        }
        .menuStyle(.button)
        .buttonStyle(SecondaryButtonStyle())
        .menuIndicator(.hidden)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }
}

struct ThemedSegments<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, name: String)]
    @FocusState private var focused: Bool
    @Namespace private var pill
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var distinguish
    @Environment(\.layoutDirection) private var layoutDirection

    init(_ title: String, selection: Binding<Value>, options: [(value: Value, name: String)]) {
        self.title = title
        _selection = selection
        self.options = options
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.value) { option in
                let selected = option.value == selection
                Button {
                    selection = option.value
                    // WHY: Otherwise the next arrow still belongs to the group that had focus and changes a setting nobody is looking at.
                    if NSApp.isFullKeyboardAccessEnabled { focused = true }
                } label: {
                    Text(option.name)
                        .font(.system(size: Theme.FontSize.base, weight: .medium).monospacedDigit())
                        .lineLimit(1)
                        .foregroundStyle(selected ? Theme.segmentForeground : Theme.mutedForeground)
                        .padding(.horizontal, 13)
                        .frame(minWidth: 38, minHeight: 24)
                        .background { if selected { raised.matchedGeometryEffect(id: 0, in: pill) } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
            }
        }
        .padding(2)
        .background(Theme.segmentTrack, in: RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
        .fixedSize()
        .animation(reducedMotion ? nil : Theme.Motion.selection, value: selection)
        // WHY: One Tab stop for the whole choice. With a stop per segment, an arrow could start from one that is not chosen and jump the value.
        .focusable(interactions: .activate)
        .focusEffectDisabled()
        .focused($focused)
        .onMoveCommand { direction in
            if let next = Self.step(from: selection, in: options.map(\.value), direction, rightToLeft: layoutDirection == .rightToLeft) { selection = next }
        }
        .accessibilityRepresentation {
            Picker(title, selection: $selection) {
                ForEach(options, id: \.value) { Text($0.name).tag($0.value) }
            }.pickerStyle(.segmented).labelsHidden().accessibilityValue(options.first { $0.value == selection }?.name ?? "")
        }
    }

    static func step(from selection: Value, in values: [Value], _ direction: MoveCommandDirection, rightToLeft: Bool) -> Value? {
        guard direction == .left || direction == .right, let index = values.firstIndex(of: selection) else { return nil }
        let next = (direction == .right) != rightToLeft ? index + 1 : index - 1
        return values.indices.contains(next) ? values[next] : nil
    }

    private var raised: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
        return shape.fill(Theme.segmentSelected.shadow(.drop(color: Theme.segmentShadow, radius: 1.25, y: 1)))
            .overlay {
                if distinguish { shape.strokeBorder(Theme.foreground) } else { shape.strokeBorder(Theme.segmentRim, lineWidth: 0.5) }
            }
            .overlay {
                if focused { RoundedRectangle(cornerRadius: Theme.Radius.md + 2, style: .continuous).strokeBorder(Theme.ring, lineWidth: 1.5).padding(-2) }
            }
    }
}
