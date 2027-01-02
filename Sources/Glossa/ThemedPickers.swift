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
    @FocusState private var focused: Value?
    @Namespace private var pill
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    init(_ title: String, selection: Binding<Value>, options: [(value: Value, name: String)]) {
        self.title = title
        _selection = selection
        self.options = options
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.value) { option in
                let selected = option.value == selection
                Button { selection = option.value } label: {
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
                .focused($focused, equals: option.value)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Theme.segmentTrack, in: RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
        .fixedSize()
        .animation(reducedMotion ? nil : Theme.Motion.selection, value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .onMoveCommand { direction in
            guard let focused, let index = options.firstIndex(where: { $0.value == focused }) else { return }
            let next = direction == .left ? index - 1 : direction == .right ? index + 1 : index
            guard next != index, options.indices.contains(next) else { return }
            selection = options[next].value
            self.focused = selection
        }
    }

    private var raised: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
        return shape.fill(Theme.segmentSelected.shadow(.drop(color: Theme.segmentShadow, radius: 1.25, y: 1)))
            .overlay { shape.strokeBorder(Theme.segmentRim, lineWidth: 0.5) }
    }
}
