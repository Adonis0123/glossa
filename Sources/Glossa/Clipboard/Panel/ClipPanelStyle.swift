import GlossaCore
import SwiftUI

enum ClipPanelStyle {
    static let header: CGFloat = 44
    static let chips: CGFloat = 32
    static let footer: CGFloat = 30
    static let inset: CGFloat = 16
    static let close: CGFloat = 28
    // WHY: In line with the button for a new category below it.
    static let closeMargin: CGFloat = 6
    static let besideClose: CGFloat = close + closeMargin + 8
    static let expansion = Animation.easeOut(duration: 0.14)

    @MainActor static var removal: Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeOut(duration: 0.12)
    }
}

struct ClipPanelKeycap: View {
    enum Place { case panel, selection, hud }

    let keys: String
    var place = Place.panel
    @Environment(\.colorSchemeContrast) private var contrast

    init(_ keys: String, on place: Place = .panel) { (self.keys, self.place) = (keys, place) }

    private var glyph: Color {
        switch place {
        case .panel: Theme.mutedForeground
        case .selection: Theme.foreground
        case .hud: Theme.HUD.Tooltip.keycapGlyph
        }
    }

    private var fill: Color {
        switch place {
        case .panel: Theme.neutralKeycap
        case .selection: Theme.neutralRaised
        case .hud: Theme.HUD.Tooltip.keycapFill
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.HUD.Tooltip.keycapRadius, style: .continuous)
        Text(verbatim: keys)
            .font(.system(size: Theme.HUD.Tooltip.keycapFontSize, weight: .medium).monospacedDigit())
            .foregroundStyle(glyph)
            .fixedSize()
            .padding(.horizontal, Theme.HUD.Tooltip.keycapHorizontalPadding)
            .frame(minWidth: Theme.HUD.Tooltip.keycapMinWidth, minHeight: Theme.HUD.Tooltip.keycapHeight)
            .background(fill, in: shape)
            .overlay { shape.strokeBorder(Theme.HUD.Tooltip.keycapBorder, lineWidth: contrast == .increased ? 1 : 0.5) }
    }
}

struct ClipPanelBadge: View {
    let text: String
    var symbol: String?
    var isWarning = false

    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(text).monospacedDigit()
        }
        .font(.system(size: Theme.FontSize.xs, weight: .medium))
        .foregroundStyle(isWarning ? Theme.warningText : Theme.accentForeground)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 5)
        .frame(height: 16)
        .background(isWarning ? Theme.warningSoft : Theme.selected, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
        .overlay { if !isWarning { RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous).strokeBorder(Theme.tintBorder, lineWidth: 0.5) } }
    }
}

// WHY: One look for every choice of category, in the bar and while saving.
struct ClipPanelChip: View {
    let title: String
    let symbol: String
    var tint: Color?
    var isPrivate = false
    let isSelected: Bool
    var surface = NeutralSelection.panel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .foregroundStyle(tint ?? (isSelected ? Theme.foreground : Theme.mutedForeground))
                    .frame(width: 14)
                Text(title)
                if isPrivate { Image(systemName: "lock.fill").imageScale(.small).foregroundStyle(Theme.mutedForeground) }
            }
            .font(.system(size: Theme.FontSize.sm, weight: .medium))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 8)
            .frame(height: 24)
        }
        .buttonStyle(ToolButtonStyle(selected: isSelected, selection: surface))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// WHY: A row of chips cut hard at the edge reads as a mistake. The fade says that more follow, and only where they do.
struct ClipPanelChipRow<ID: Hashable, Content: View>: View {
    let selected: ID?
    // WHY: A scroll view takes the mouse over its whole width, also where it is empty.
    var hugsChips = false
    @ViewBuilder let content: Content
    @ViewState private var hidden = Hidden()
    @ViewState private var width = CGFloat.infinity

    private struct Hidden: Equatable {
        var before = false
        var after = false
    }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) { HStack(spacing: 2) { content } }
                .scrollIndicators(.never)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.width + $0.contentInsets.leading + $0.contentInsets.trailing } action: { _, now in if hugsChips { width = now } }
                .frame(maxWidth: width, alignment: .leading)
                .onScrollGeometryChange(for: Hidden.self) { place in
                    Hidden(before: place.visibleRect.minX > 1, after: place.visibleRect.maxX < place.contentSize.width - 1)
                } action: { _, now in hidden = now }
                .mask {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.black.opacity(hidden.before ? 0 : 1), .black], startPoint: .leading, endPoint: .trailing).frame(width: 28)
                        Rectangle()
                        LinearGradient(colors: [.black, .black.opacity(hidden.after ? 0 : 1)], startPoint: .leading, endPoint: .trailing).frame(width: 28)
                    }
                }
                // WHY: Centred, so the chip never stops under the fade.
                .onChange(of: selected, initial: true) { _, id in if let id { reader.scrollTo(id, anchor: .center) } }
        }
    }
}

// WHY: A label with its key, as in the footer. The key is what the user should learn, so it comes first.
struct ClipPanelKeyButton: View {
    let keys: String
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                ClipPanelKeycap(keys)
                Text(title).font(.system(size: Theme.FontSize.sm, weight: .medium)).lineLimit(1)
            }
            .fixedSize()
            .padding(.horizontal, 5)
            .frame(height: 24)
        }
        .buttonStyle(ToolButtonStyle())
        .accessibilityLabel(title)
    }
}
