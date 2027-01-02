import AppKit
import GlossaCore
import SwiftUI
import UniformTypeIdentifiers

enum ClipLibraryDragged: Equatable { case category(ClipCategory.ID), item(Clip.ID) }

struct ClipLibraryView: View {
    let model: ClipLibraryModel
    let importFile: () -> Void
    var layout = ClipLayout.shared
    @ViewState private var space = ClipLayout.standard(.libraryWidth)
    @ViewState private var dragged: ClipLibraryDragged?
    @FocusState private var focus: ClipLibraryModel.Focus?

    var body: some View {
        let sidebar = layout.sidebar(in: space), list = layout.libraryList(in: space)
        HStack(spacing: 0) {
            ClipLibrarySidebar(model: model, dragged: $dragged).frame(width: sidebar)
            ClipDivider(width: sidebar, range: layout.sidebars(in: space)) { layout[.librarySidebar] = $0 } reset: { layout.reset([.librarySidebar]) }
            if let category = model.editedCategory {
                ClipLibraryCategoryPage(model: model, category: category, focus: $focus)
            } else if model.isLoaded, model.total == 0, model.draft == nil {
                ClipLibraryEmpty(model: model, importFile: importFile)
            } else {
                ClipLibraryList(model: model, dragged: $dragged, focus: $focus).frame(width: list)
                ClipDivider(width: list, range: layout.libraryLists(in: space)) { layout[.libraryList] = $0 } reset: { layout.reset([.libraryList]) }
                ClipLibraryItemPage(model: model, focus: $focus)
            }
        }
        .frame(minWidth: ClipLayout.smallestLibrary.width, maxWidth: .infinity, minHeight: ClipLayout.smallestLibrary.height, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { space = $0 }
        .background(Theme.background)
        .foregroundStyle(Theme.foreground)
        .tint(Theme.link)
        .background {
            Group {
                Button("") { model.newItem() }.keyboardShortcut("n")
                Button("") { model.ask(for: .search) }.keyboardShortcut("f")
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
        // WHY: The field to focus often appears in the same update that asks for it.
        .onChange(of: model.focusRequest) { DispatchQueue.main.async { focus = model.focus } }
    }
}

private struct ClipLibrarySidebar: View {
    let model: ClipLibraryModel
    @Binding var dragged: ClipLibraryDragged?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(spacing: 3) {
                    ClipLibrarySidebarRow(title: UIStrings.text("All items", "全部"), symbol: "square.stack", count: model.total, showsCount: false,
                                          isSelected: model.scope == nil && model.editedCategory == nil) { model.choose(nil) }
                    Text(UIStrings.text("Categories", "分类"))
                        .font(.system(size: Theme.FontSize.sm, weight: .semibold))
                        .foregroundStyle(Theme.mutedForeground)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.top, 14)
                        .padding(.bottom, 3)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(model.categories) { row($0) }
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
            }
            .scrollBounceBehavior(.basedOnSize)
            Button { model.addCategory() } label: {
                Label(UIStrings.text("New Category", "新建分类"), systemImage: "plus")
                    .font(.system(size: Theme.FontSize.base))
                    .padding(.horizontal, 10)
                    .frame(height: 32)
            }
            .buttonStyle(ToolButtonStyle())
            .padding(12)
        }
    }

    private func row(_ category: ClipCategory) -> some View {
        ClipLibrarySidebarRow(title: category.name, symbol: category.symbol, tint: category.tint.color,
                              count: model.counts[category.id] ?? 0, isPrivate: category.isPrivate,
                              isSelected: model.scope == category.id) { model.choose(category.id) }
            .simultaneousGesture(TapGesture(count: 2).onEnded { model.edit(category) })
            .onDrag { dragged = .category(category.id); return ClipLibraryDrop.provider() }
            .modifier(ClipLibraryDropTarget(dragged: $dragged, line: { if case .category(let id) = $0 { id != category.id } else { false } }) { dropped in
                switch dropped {
                case .category(let id): model.moveCategory(id, before: category.id)
                case .item(let id): model.move(id, to: category.id)
                }
            })
            .contextMenu {
                Button(UIStrings.text("New Item", "新建条目")) { model.newItem(in: category.id) }
                Button(UIStrings.text("Edit Category…", "编辑分类…")) { model.edit(category) }
                Divider()
                let index = model.categories.firstIndex(of: category) ?? 0
                Button(UIStrings.text("Move Up", "上移")) { model.moveCategory(category.id, before: model.categories[index - 1].id) }.disabled(index == 0)
                Button(UIStrings.text("Move Down", "下移")) {
                    model.moveCategory(category.id, before: model.categories.indices.contains(index + 2) ? model.categories[index + 2].id : nil)
                }.disabled(index >= model.categories.count - 1)
                Divider()
                Button(UIStrings.text("Delete Category…", "删除分类…")) { model.open(page: category.id, deleting: true) }.disabled(model.categories.count < 2)
            }
            .accessibilityAction(named: UIStrings.text("Edit Category…", "编辑分类…")) { model.edit(category) }
    }
}

private struct ClipLibrarySidebarRow: View {
    let title: String
    let symbol: String
    var tint: Color?
    let count: Int
    // WHY: The total only repeats the numbers below it. With one filled category it is the same number twice.
    var showsCount = true
    var isPrivate = false
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).foregroundStyle(tint ?? (isSelected ? Theme.foreground : Theme.mutedForeground)).frame(width: 21)
                Text(title).lineLimit(1).truncationMode(.tail)
                if isPrivate { Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(Theme.mutedForeground) }
                Spacer(minLength: 4)
                if showsCount, count > 0 { Text("\(count)").font(.system(size: Theme.FontSize.sm).monospacedDigit()).foregroundStyle(Theme.mutedForeground) }
            }
            .font(.system(size: Theme.FontSize.base, weight: isSelected ? .semibold : .regular))
            .padding(.horizontal, 10)
            .frame(height: 34)
        }
        .buttonStyle(ToolButtonStyle(selected: isSelected, selection: .page))
        .accessibilityLabel([title, isPrivate ? UIStrings.text("Private", "私密") : nil, UIStrings.text("\(count) items", "\(count) 条")].compactMap(\.self).joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct ClipLibraryDropTarget: ViewModifier {
    @Binding var dragged: ClipLibraryDragged?
    let line: (ClipLibraryDragged) -> Bool
    var accepts: (ClipLibraryDragged) -> Bool = { _ in true }
    let drop: (ClipLibraryDragged) -> Void
    @ViewState private var isTargeted = false

    init(dragged: Binding<ClipLibraryDragged?>, line: @escaping (ClipLibraryDragged) -> Bool,
         accepts: @escaping (ClipLibraryDragged) -> Bool = { _ in true }, drop: @escaping (ClipLibraryDragged) -> Void) {
        _dragged = dragged
        self.line = line
        self.accepts = accepts
        self.drop = drop
    }

    func body(content: Content) -> some View {
        content
            // WHY: A line says "goes here". A frame says "goes into this".
            .overlay(alignment: .top) {
                if isTargeted, let dragged, line(dragged) { Capsule().fill(Theme.ring).frame(height: 2).offset(y: -2) }
            }
            .overlay {
                if isTargeted, case .item = dragged, let dragged, !line(dragged) {
                    RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).strokeBorder(Theme.ring, lineWidth: 1.5)
                }
            }
            .onDrop(of: [UTType.data], delegate: ClipLibraryDrop(dragged: $dragged, isTargeted: $isTargeted, accepts: accepts, drop: drop))
    }
}

struct ClipLibraryDrop: DropDelegate {
    @Binding var dragged: ClipLibraryDragged?
    @Binding var isTargeted: Bool
    let accepts: (ClipLibraryDragged) -> Bool
    let drop: (ClipLibraryDragged) -> Void

    // WHY: Empty and visible to this app only. What moves is known here, and no other app should receive a private item.
    static func provider() -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: UTType.data.identifier, visibility: .ownProcess) { done in done(Data(), nil); return nil }
        return provider
    }

    func validateDrop(info: DropInfo) -> Bool { dragged.map(accepts) ?? false }
    func dropEntered(info: DropInfo) { isTargeted = true }
    func dropExited(info: DropInfo) { isTargeted = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool {
        defer { dragged = nil; isTargeted = false }
        guard let dragged else { return false }
        drop(dragged)
        return true
    }
}

private struct ClipLibraryList: View {
    @Bindable var model: ClipLibraryModel
    @Binding var dragged: ClipLibraryDragged?
    var focus: FocusState<ClipLibraryModel.Focus?>.Binding
    // WHY: After a click the fill is enough. Only someone steering with keys needs to see that the list has them.
    @ViewState private var usesKeyboard = false
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                Text(model.category(model.scope)?.name ?? UIStrings.text("All items", "全部"))
                    .font(.system(size: Theme.FontSize.lg, weight: .semibold))
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if let category = model.category(model.scope) {
                    IconAction(UIStrings.text("Edit Category", "编辑分类"), "slider.horizontal.3") { model.edit(category) }
                }
                IconAction(UIStrings.text("New Item (⌘N)", "新建条目（⌘N）"), "square.and.pencil") { model.newItem() }
            }
            .frame(height: 28)
            .padding(.leading, 18)
            .padding(.trailing, 8)
            .padding(.top, 10)
            searchField.padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 8)
            rows
            if model.hasProblem { problem }
            if let title = model.removedTitle { removed(title) }
        }
        .animation(reducedMotion ? nil : ClipLibraryStyle.expansion, value: model.removedTitle)
    }

    private var searchField: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
        return HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.mutedForeground).accessibilityHidden(true)
            TextField(UIStrings.text("Search", "搜索"), text: $model.search)
                .textFieldStyle(.plain)
                .focused(focus, equals: .search)
                .onKeyPress(.downArrow) { model.step(model.draft == nil ? 0 : 1); focus.wrappedValue = .list; usesKeyboard = true; return .handled }
                .onKeyPress(.escape) { guard !model.search.isEmpty else { return .ignored }; model.search = ""; return .handled }
            if !model.search.isEmpty {
                Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.mutedForeground) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(UIStrings.text("Clear search", "清除搜索"))
            }
        }
        .font(.system(size: Theme.FontSize.base))
        .padding(.horizontal, 9)
        .frame(height: 30)
        .background(Theme.card, in: shape)
        .overlay { shape.strokeBorder(focus.wrappedValue == .search ? Theme.ring : Theme.input) }
    }

    @ViewBuilder private var rows: some View {
        if model.isLoaded, model.items.isEmpty, model.draft?.isNew != true {
            VStack(spacing: 10) {
                Text(model.search.isEmpty ? UIStrings.text("Nothing here yet", "这里还没有内容") : UIStrings.text("No matches", "没有匹配的内容"))
                    .foregroundStyle(Theme.mutedForeground)
                if model.search.isEmpty { Button(UIStrings.text("New Item", "新建条目")) { model.newItem() }.buttonStyle(SecondaryButtonStyle()) }
                else { Button(UIStrings.text("Clear Search", "清除搜索")) { model.search = "" }.buttonStyle(SecondaryButtonStyle()) }
            }
            .font(.system(size: Theme.FontSize.base))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        if let draft = model.draft, draft.isNew {
                            ClipLibraryRow(clip: nil, draft: draft, category: model.scope == nil ? model.category(draft.category) : nil, isPrivate: model.isPrivate(draft.category),
                                           isSelected: true, showsFocus: usesKeyboard && focus.wrappedValue == .list, store: model.store)
                        }
                        ForEach(model.items) { row($0) }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                    .animation(reducedMotion ? nil : ClipLibraryStyle.removal, value: model.removedTitle)
                }
                .onChange(of: model.draft?.clip?.id) { _, id in if let id { reader.scrollTo(id) } }
            }
            .focusable()
            .focusEffectDisabled()
            .focused(focus, equals: .list)
            .onChange(of: focus.wrappedValue) { _, now in if now == .list { usesKeyboard = NSApp.currentEvent?.type == .keyDown } }
            .onMoveCommand { direction in
                usesKeyboard = true
                if direction == .down { model.step(1) }
                if direction == .up { model.step(-1) }
            }
            .onDeleteCommand { model.deleteOpenItem() }
            .onKeyPress(.return) { model.ask(for: .title); return .handled }
        }
    }

    private func row(_ clip: Clip) -> some View {
        let draft = model.draft?.clip?.id == clip.id ? model.draft : nil
        return ClipLibraryRow(clip: clip, draft: draft, category: model.scope == nil ? model.category(clip.categoryID) : nil,
                              isPrivate: model.isPrivate(clip.categoryID), isSelected: draft != nil,
                              showsFocus: usesKeyboard && focus.wrappedValue == .list, store: model.store)
            .onTapGesture { model.select(clip); focus.wrappedValue = .list; usesKeyboard = false }
            .onDrag { dragged = .item(clip.id); return ClipLibraryDrop.provider() }
            .modifier(ClipLibraryDropTarget(dragged: $dragged, line: { _ in true }, accepts: { dropped in
                if case .item = dropped { model.isArrangeable } else { false }
            }) { if case .item(let id) = $0 { model.move(id, before: clip.id) } })
            .contextMenu {
                Menu(UIStrings.text("Move to", "移到")) {
                    ForEach(model.categories.filter { $0.id != clip.categoryID }) { category in
                        Button { model.move(clip.id, to: category.id) } label: { Label(category.name, systemImage: category.symbol) }
                    }
                }
                Divider()
                Button(UIStrings.text("Delete", "删除"), role: .destructive) { model.delete(clip.id) }
            }
            .accessibilityAction { model.select(clip) }
            .accessibilityAction(named: UIStrings.text("Delete", "删除")) { model.delete(clip.id) }
    }

    private var problem: some View {
        notice(UIStrings.text("Couldn’t save. Your text is still here.", "没能保存，文字还在。"), symbol: "exclamationmark.triangle", color: Theme.warningText,
               action: UIStrings.text("Retry", "重试"), model.saveNow)
    }

    private func removed(_ title: String) -> some View {
        notice(UIStrings.text("Deleted “\(title)”", "已删除「\(title)」"), symbol: nil, color: Theme.mutedForeground,
               action: UIStrings.text("Undo", "撤销")) { model.undo.undo() }
    }

    private func notice(_ text: String, symbol: String?, color: Color, action: String, _ run: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Divider().overlay(Theme.border)
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol) }
                Text(text).lineLimit(symbol == nil ? 1 : 2).truncationMode(.middle)
                Spacer(minLength: 4)
                Button(action, action: run).buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(Theme.accentForeground).fixedSize()
            }
            .font(.system(size: Theme.FontSize.sm))
            .foregroundStyle(color)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
        }
    }
}

private struct ClipLibraryRow: View {
    let clip: Clip?
    // WHY: The open item shows what is being typed, not what was stored half a second ago.
    let draft: ClipLibraryDraft?
    let category: ClipCategory?
    let isPrivate: Bool
    let isSelected: Bool
    var showsFocus = false
    let store: any ClipStoring
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var distinguish
    @ViewState private var isHovering = false
    @ViewState private var picture: NSImage?

    private var title: String {
        if let typed = draft?.title, !typed.isEmpty { return typed }
        guard let clip else { return UIStrings.text("New item", "新条目") }
        return isPrivate ? ClipLibraryText.hiddenName(clip) : ClipLibraryText.name(clip)
    }

    private var detail: String {
        guard let clip else { return isPrivate ? "" : ClipLibraryText.line(draft?.text ?? "") }
        return isPrivate ? ClipPanelText.masked(clip) : ClipLibraryText.detail(clip)
    }

    private var badge: String? {
        guard let clip, !isPrivate, clip.kind == .text else { return nil }
        if let days = [clip.preview, clip.title].lazy.compactMap({ $0.flatMap { ClipLibraryText.countdown($0) } }).first { return days }
        let blanks = ClipTemplate(clip.preview).variables.count
        return blanks == 0 ? nil : UIStrings.text(blanks == 1 ? "1 blank" : "\(blanks) blanks", "\(blanks) 处待填")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
        HStack(spacing: 9) {
            if clip?.kind == .image || clip?.kind == .file { preview }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(title).font(.system(size: Theme.FontSize.base, weight: .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let badge {
                        Text(badge).font(.system(size: Theme.FontSize.xs, weight: .medium)).foregroundStyle(Theme.accentForeground)
                            .lineLimit(1).fixedSize()
                            .padding(.horizontal, 5).frame(height: 16)
                            .background(Theme.selected, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
                            .overlay { RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous).strokeBorder(Theme.tintBorder, lineWidth: 0.5) }
                    }
                    if isPrivate { Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(Theme.mutedForeground) }
                }
                if category != nil || !detail.isEmpty {
                    HStack(spacing: 5) {
                        if let category {
                            Image(systemName: category.symbol).font(.system(size: Theme.FontSize.xs))
                                .foregroundStyle(category.tint.color).help(category.name)
                        }
                        Text(detail).font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground)
                            .lineLimit(1).privacySensitive(isPrivate)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 9)
        .frame(minHeight: ClipLibraryStyle.row)
        .background(isSelected ? Theme.neutralSelectionOnPage : isHovering ? NeutralSelection.page.hover : .clear, in: shape)
        .overlay {
            if isSelected, showsFocus { shape.strokeBorder(Theme.ring, lineWidth: 1.5) }
            else if isSelected, contrast == .increased || distinguish { shape.strokeBorder(Theme.foreground) }
        }
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .task(id: clip?.contentID) {
            picture = nil
            guard let clip, clip.kind == .image, !isPrivate else { return }
            let data = await store.thumbnail(of: clip.id)
            if !Task.isCancelled { picture = data.flatMap(NSImage.init(data:)) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, detail, badge, category?.name, isPrivate ? UIStrings.text("Private", "私密") : nil].compactMap(\.self).joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var preview: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
        return ZStack {
            shape.fill(Theme.muted)
            if let picture, clip?.kind == .image, !isPrivate { Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill) }
            else { Image(systemName: clip?.kind == .file ? "doc" : "photo").foregroundStyle(Theme.mutedForeground) }
        }
        .frame(width: 34, height: 34)
        .clipShape(shape)
    }
}

private struct ClipLibraryEmpty: View {
    let model: ClipLibraryModel
    let importFile: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "tray.full").font(.system(size: 34, weight: .light)).foregroundStyle(Theme.accentForeground).padding(.bottom, 16)
                .accessibilityHidden(true)
            Text(UIStrings.text("Keep what you use again and again", "把反复要用的内容放在这里"))
                .font(.system(size: Theme.FontSize.lg, weight: .semibold))
                .padding(.bottom, 6)
            Text(UIStrings.text("Prompts, birthdays, ID numbers. Nothing here expires.",
                                "比如提示词、生日、证件号，存进来就不会过期。"))
                .font(.system(size: Theme.FontSize.base))
                .foregroundStyle(Theme.mutedForeground)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 330)
                .padding(.bottom, 20)
            HStack(spacing: 8) {
                Button(UIStrings.text("Import…", "导入…"), action: importFile).buttonStyle(SecondaryButtonStyle())
                Button(UIStrings.text("New Item", "新建条目")) { model.newItem() }.buttonStyle(PrimaryButtonStyle())
            }
        }
        .padding(.bottom, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
