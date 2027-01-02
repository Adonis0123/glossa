import GlossaCore
import SwiftUI

// WHY: Title and category sit in the row being saved, so the eye never leaves the item.
struct ClipPanelDraft: View {
    @Bindable var model: ClipPanelModel
    var surface = NeutralSelection.row

    private var keycap: ClipPanelKeycap.Place { surface == .row ? .selection : .panel }

    var body: some View {
        if let draft = model.draft {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if draft.hasTitle {
                        ClipPanelField(label: UIStrings.text("Title", "标题"), placeholder: model.draftIsPrivate
                                           ? UIStrings.text("Title, always readable in the list", "标题，在列表里始终可见") : UIStrings.text("Title", "标题"), text: title,
                                       weight: .semibold, focus: model.focus, selectsAll: true)
                            .padding(.horizontal, 8)
                            .frame(height: 28)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
                            .overlay { RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).strokeBorder(Theme.ring) }
                    } else if case .save(let clips) = draft.purpose {
                        Text(UIStrings.text("Save \(clips.count) items to", "把 \(clips.count) 条存入")).font(.system(size: Theme.FontSize.base, weight: .semibold)).frame(height: 28)
                    }
                }
                if draft.hasCategories { categories(draft) }
                if let suggestion = draft.suggestion { line(suggestion) }
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var title: Binding<String> { Binding { model.draft?.title ?? "" } set: { model.draft?.title = $0 } }

    @ViewBuilder private func categories(_ draft: ClipPanelModel.Draft) -> some View {
        if model.categories.isEmpty {
            Button(UIStrings.text("Create a category in the library…", "先在资料库里新建分类…")) { model.actions.editCategory(nil, false) }
                .buttonStyle(SecondaryButtonStyle())
        } else {
            HStack(spacing: 6) {
                ClipPanelChipRow(selected: draft.category) {
                    ForEach(model.categories) { category in
                        ClipPanelChip(title: category.name, symbol: category.symbol, tint: category.tint.color,
                                      isPrivate: category.isPrivate, isSelected: draft.category == category.id, surface: surface) { model.chooseDraftCategory(category.id) }
                            .id(category.id)
                    }
                }
                if model.categories.count > 1 { ClipPanelKeycap("tab", on: keycap).accessibilityHidden(true) }
            }
            .frame(height: 26)
        }
    }

    private func line(_ suggestion: ClipSuggestion) -> some View {
        let category = suggestion.category.flatMap { id in model.categories.first { $0.id == id }?.name }
        return Button { model.acceptSuggestion() } label: {
            HStack(spacing: 5) {
                Image(systemName: "sparkles")
                Text(UIStrings.text("Suggestion: ", "建议：") + [suggestion.title, category].compactMap { $0 }.joined(separator: " · ")).lineLimit(1)
                Spacer(minLength: 4)
                ClipPanelKeycap("→", on: keycap)
            }
            .font(.system(size: Theme.FontSize.sm))
            .foregroundStyle(Theme.accentForeground)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(height: 20)
    }
}

struct ClipPanelBlanks: View {
    @Bindable var model: ClipPanelModel

    var body: some View {
        if let blanks = model.blanks {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(blanks.clip.title ?? UIStrings.text("Fill in the blanks", "填写空白")).font(.system(size: Theme.FontSize.base, weight: .semibold)).lineLimit(1)
                    Text(UIStrings.text("The saved item stays as it is.", "原来的内容不会改变。")).font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground)
                    Spacer(minLength: 0)
                }
                ScrollViewReader { reader in
                    ScrollView {
                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                            ForEach(Array(blanks.names.enumerated()), id: \.offset) { index, name in field(name, index, isActive: blanks.index == index) }
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .onChange(of: blanks.index) { _, index in reader.scrollTo(index) }
                }
                .frame(height: CGFloat(min(blanks.names.count, 4)) * 34 - 6)
            }
            .padding(.horizontal, ClipPanelStyle.inset)
            .padding(.vertical, 12)
            .background(Theme.card)
            .overlay(alignment: .top) { Divider().overlay(Theme.border) }
        }
    }

    private func field(_ name: String, _ index: Int, isActive: Bool) -> some View {
        GridRow {
            Text(name).font(.system(size: Theme.FontSize.sm, weight: .medium)).foregroundStyle(Theme.mutedForeground)
                .lineLimit(1).truncationMode(.middle).frame(maxWidth: 120, alignment: .leading).fixedSize(horizontal: name.count <= 12, vertical: false)
            ClipPanelField(label: name, placeholder: "", text: Binding { model.blanks?.values[name] ?? "" } set: { model.blanks?.values[name] = $0 },
                           focus: isActive ? model.focus : nil, selectsAll: true) {
                if model.blanks?.index != index { model.blanks?.index = index }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(Theme.background, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).strokeBorder(isActive ? Theme.ring : Theme.input) }
        }
        .id(index)
    }
}

struct ClipPanelMenu: View {
    @Bindable var model: ClipPanelModel
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var distinguish

    var body: some View {
        let items = model.menuItems, index = model.menu?.index ?? 0
        VStack(spacing: 0) {
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { position, item in
                            if position > 0, items[position - 1].group != item.group {
                                Divider().overlay(Theme.border).padding(.horizontal, 8).padding(.vertical, 4)
                            }
                            row(item, isSelected: position == index).id(position)
                        }
                        if items.isEmpty {
                            Text(UIStrings.text("No such action", "没有这个操作")).font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground).frame(height: 44)
                        }
                    }
                    .padding(6)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: index) { _, index in reader.scrollTo(index) }
            }
            .frame(maxHeight: min(height(items), 336))
            Divider().overlay(Theme.border)
            ClipPanelField(label: UIStrings.text("Search actions", "搜索操作"), placeholder: UIStrings.text("Search actions", "搜索操作"),
                           text: Binding { model.menu?.text ?? "" } set: { model.menu?.text = $0 }, focus: model.focus)
                .padding(.horizontal, 14)
                .frame(height: 34)
        }
        .frame(width: 286)
        .background(Color(nsColor: Theme.nsPopover.withAlphaComponent(1)))
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous).strokeBorder(Theme.border) }
        .shadow(color: Theme.HUD.Elevation.ambientColor, radius: 14, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(UIStrings.text("Actions", "操作"))
    }

    private func height(_ items: [ClipPanelMenuItem]) -> CGFloat {
        let breaks = zip(items, items.dropFirst()).count { $0.group != $1.group }
        return items.isEmpty ? 56 : CGFloat(items.count) * 28 + CGFloat(breaks) * 9 + 12
    }

    private func row(_ item: ClipPanelMenuItem, isSelected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
        return Button { model.run(item) } label: {
            HStack(spacing: 8) {
                Image(systemName: item.symbol)
                    .font(.system(size: Theme.FontSize.sm, weight: .medium))
                    .foregroundStyle(item.command == .delete ? Theme.dangerText : isSelected ? Theme.foreground : Theme.mutedForeground)
                    .frame(width: 18)
                Text(item.title).font(.system(size: Theme.FontSize.base)).foregroundStyle(item.command == .delete ? Theme.dangerText : Theme.foreground)
                Spacer(minLength: 6)
                if let note = item.note { Text(note).font(.system(size: Theme.FontSize.xs)).foregroundStyle(Theme.mutedForeground) }
                if let keys = item.keys { ClipPanelKeycap(keys, on: isSelected ? .selection : .panel) }
            }
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(isSelected ? Theme.neutralSelection : .clear, in: shape)
            .overlay { if isSelected, contrast == .increased || distinguish { shape.strokeBorder(Theme.foreground) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in if inside, let index = model.menuItems.firstIndex(where: { $0.id == item.id }) { model.menu?.index = index } }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
