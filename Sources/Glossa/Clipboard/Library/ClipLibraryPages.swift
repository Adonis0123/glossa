import AppKit
import GlossaCore
import SwiftUI

struct ClipLibraryItemPage: View {
    let model: ClipLibraryModel
    var focus: FocusState<ClipLibraryModel.Focus?>.Binding

    var body: some View {
        Group {
            if let draft = model.draft {
                VStack(alignment: .leading, spacing: 0) {
                    header(draft).padding(.leading, 14).padding(.trailing, 12).padding(.top, 10)
                    if model.isCovered(draft) { cover(draft) }
                    else if draft.loading == .failed { failure }
                    else { page(draft) }
                }
                .id(draft.id)
            } else {
                Text(model.items.isEmpty ? "" : UIStrings.text("Choose an item to see it here.", "选一条内容，在这里查看和编辑。"))
                    .font(.system(size: Theme.FontSize.base))
                    .foregroundStyle(Theme.mutedForeground)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.card)
    }

    private func header(_ draft: ClipLibraryDraft) -> some View {
        HStack(spacing: 4) {
            let current = model.category(draft.category)
            Menu {
                ForEach(model.categories) { category in
                    Button { model.move(draft, to: category.id) } label: {
                        Label(category.name, systemImage: category.id == draft.category ? "checkmark" : category.symbol)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: current?.symbol ?? "folder").foregroundStyle(current.map { $0.tint.color } ?? Theme.mutedForeground)
                    Text(current?.name ?? "")
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.mutedForeground)
                }
                .font(.system(size: Theme.FontSize.sm, weight: .medium))
                .padding(.horizontal, 6)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(ToolButtonStyle())
            .menuIndicator(.hidden)
            .fixedSize()
            .help(UIStrings.text("Move to another category", "移到其他分类"))
            .accessibilityLabel(UIStrings.text("Category", "分类"))
            .accessibilityValue(current?.name ?? "")
            Spacer(minLength: 0)
            if draft.isText, !model.isPrivate(draft.category) {
                Button(action: model.revise) {
                    Label(UIStrings.text("Edit with AI", "AI 修改"), systemImage: "sparkles")
                        .font(.system(size: Theme.FontSize.sm, weight: .medium)).padding(.horizontal, 8).frame(height: 28)
                }
                .buttonStyle(ToolButtonStyle(selected: model.reviser.draft === draft))
                .disabled(!model.mayRevise(draft))
            }
            if !model.isCovered(draft), !draft.isNew || draft.isDirty {
                Button(action: model.copyOpenItem) {
                    Label(model.copied.success == true ? UIStrings.Popover.copied : UIStrings.text("Copy", "复制"), systemImage: model.copied.success == true ? "checkmark" : "doc.on.doc")
                        .font(.system(size: Theme.FontSize.sm, weight: .medium)).padding(.horizontal, 8).frame(height: 28)
                }
                .buttonStyle(ToolButtonStyle(feedback: model.copied.success))
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .help(UIStrings.text("Copy the whole item (⇧⌘C)", "复制整条内容（⇧⌘C）"))
            }
            IconAction(UIStrings.text("Delete Item", "删除条目"), "trash", action: model.deleteOpenItem)
        }
        .frame(height: 28)
    }

    @ViewBuilder private func page(_ draft: ClipLibraryDraft) -> some View {
        TextField(UIStrings.text("Title", "标题"), text: Binding(get: { draft.title }, set: { model.type(title: $0, in: draft) }))
            .textFieldStyle(.plain)
            .font(.system(size: Theme.FontSize.xl, weight: .semibold))
            .focused(focus, equals: .title)
            .onSubmit { model.ask(for: .text) }
            .disabled(draft.loading != .done)
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 10)
        if draft.loading != .done {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity).modifier(ClipLibraryLate())
        } else if draft.isText {
            ClipLibraryEditor(text: draft.text, focusRequest: model.focus == .text ? model.focusRequest : 0,
                              copyPrivately: model.isPrivate(draft.category) ? model.actions.copyText : nil) { [weak draft] text, composing in
                if let draft { model.type(text, composing: composing, in: draft) }
            }
            .overlay(alignment: .topLeading) {
                if draft.text.isEmpty {
                    Text(UIStrings.text("Write or paste text. Use {{name}} for a blank to fill in when pasting.", "写下或粘贴文字。用 {{名称}} 留空，粘贴时再填。"))
                        .font(.system(size: Theme.FontSize.md))
                        .foregroundStyle(Theme.mutedForeground)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(.leading, 20)
            .padding(.trailing, 12)
        } else if let clip = draft.clip {
            ClipLibraryAttachment(clip: clip, store: model.store).padding(.horizontal, 20)
        }
        if model.reviser.draft === draft, !model.isPrivate(draft.category) {
            ClipLibraryRevision(model: model, reviser: model.reviser, draft: draft, focus: focus)
        }
        footer(draft)
    }

    private func footer(_ draft: ClipLibraryDraft) -> some View {
        HStack(spacing: 8) {
            if draft.isText, !draft.text.isEmpty {
                let count = draft.text.count
                Text(UIStrings.text(count == 1 ? "1 character" : "\(count.formatted()) characters", "\(count.formatted()) 字"))
            }
            Spacer(minLength: 8)
            if draft.hasFailed {
                Label(UIStrings.text("Not saved", "未保存"), systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warningText)
            } else if draft.isDirty {
                Text(UIStrings.text("Saving…", "正在保存…"))
            } else if !draft.isNew {
                Text(UIStrings.text("Saved", "已保存"))
            }
        }
        .font(.system(size: Theme.FontSize.xs).monospacedDigit())
        .foregroundStyle(Theme.mutedForeground)
        .padding(.horizontal, 20)
        .frame(height: 34)
    }

    private func cover(_ draft: ClipLibraryDraft) -> some View {
        VStack(spacing: 0) {
            Image(systemName: "lock.fill")
                .font(.system(size: Theme.FontSize.xl))
                .foregroundStyle(Theme.accentForeground)
                .frame(width: 48, height: 48)
                .background(Theme.selected, in: Circle())
                .padding(.bottom, 14)
                .accessibilityHidden(true)
            Text(draft.clip.map(ClipLibraryText.hiddenName) ?? UIStrings.text("New item", "新条目"))
                .font(.system(size: Theme.FontSize.lg, weight: .semibold)).lineLimit(1).padding(.bottom, 4)
            Text(model.protectsPrivateItems()
                ? UIStrings.text("Touch ID or your password shows it for one minute.", "用触控 ID 或密码查看，一分钟后重新遮住。")
                : UIStrings.text("Hidden so nobody reads it over your shoulder.", "先遮住，免得被旁人看到。"))
                .font(.system(size: Theme.FontSize.base))
                .foregroundStyle(Theme.mutedForeground)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 230)
                .padding(.bottom, 18)
            Button { model.reveal() } label: { Label(UIStrings.text("Show", "显示"), systemImage: model.protectsPrivateItems() ? "touchid" : "eye") }.buttonStyle(PrimaryButtonStyle())
        }
        .padding(.bottom, 38)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var failure: some View {
        VStack(spacing: 12) {
            Text(UIStrings.text("This item couldn’t be opened.", "这条内容没能打开。")).foregroundStyle(Theme.mutedForeground)
            Button(UIStrings.text("Try Again", "重试"), action: model.reopen).buttonStyle(SecondaryButtonStyle())
        }
        .font(.system(size: Theme.FontSize.base))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// WHY: Most items open at once. A spinner for one frame would only flicker.
private struct ClipLibraryLate: ViewModifier {
    @ViewState private var isLate = false
    func body(content: Content) -> some View {
        content.opacity(isLate ? 1 : 0).task {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            isLate = true
        }
    }
}

private struct ClipLibraryAttachment: View {
    let clip: Clip
    let store: any ClipStoring
    @ViewState private var picture: NSImage?

    var body: some View {
        Group {
            if clip.kind == .image {
                ZStack {
                    RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).fill(Theme.muted)
                    if let picture { Image(nsImage: picture).resizable().scaledToFit().padding(10) }
                    else { Image(systemName: "photo").font(.system(size: 28)).foregroundStyle(Theme.mutedForeground) }
                }
                .accessibilityElement()
                .accessibilityLabel(ClipLibraryText.name(clip) + ", " + ClipLibraryText.detail(clip))
            } else {
                ClipFileList(clip: clip, store: store)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: clip.contentID) {
            guard clip.kind == .image else { return }
            let data = await store.thumbnail(of: clip.id)
            if !Task.isCancelled { picture = data.flatMap(NSImage.init(data:)) }
        }
    }
}

struct ClipLibraryCategoryPage: View {
    @Bindable var model: ClipLibraryModel
    let category: ClipCategory
    var focus: FocusState<ClipLibraryModel.Focus?>.Binding
    @ViewState private var target: ClipCategory.ID?
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    private static let end = "end"
    private var others: [ClipCategory] { model.categories.filter { $0.id != category.id } }
    private var count: Int { model.counts[category.id] ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: category.symbol).foregroundStyle(category.tint.color)
                Text(category.name.isEmpty ? UIStrings.text("Category", "分类") : category.name).lineLimit(1).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                Button(UIStrings.text("Done", "完成"), action: model.closeCategory).buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.cancelAction)
            }
            .font(.system(size: Theme.FontSize.xl, weight: .semibold))
            .padding(.horizontal, 24)
            .padding(.top, 10)
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        ThemedSection {
                            ThemedRow(UIStrings.text("Name", "名称"), help: model.categoryIssue, helpColor: Theme.warningText) {
                                TextField(UIStrings.text("Name", "名称"), text: field(\.name))
                                    .textFieldStyle(.roundedBorder).labelsHidden().frame(width: 220).focused(focus, equals: .categoryName)
                            }
                            Divider().overlay(Theme.border)
                            ThemedRow(UIStrings.text("Color", "颜色")) { tints }
                            Divider().overlay(Theme.border)
                            HStack(alignment: .top, spacing: 12) {
                                Text(UIStrings.text("Symbol", "图标")).font(.system(size: Theme.FontSize.base)).frame(height: 32)
                                Spacer(minLength: 12)
                                symbols
                            }
                        }
                        ThemedSection {
                            let title = UIStrings.text("Private", "私密")
                            ThemedRow(title, help: privacyHelp) {
                                Toggle(title, isOn: field(\.isPrivate)).labelsHidden().toggleStyle(.switch).tint(Theme.control)
                            }
                        }
                        ThemedSection { deletion }.id(Self.end)
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 18)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: model.isDeletingCategory) { _, asks in if asks { reader.scrollTo(Self.end, anchor: .bottom) } }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func field<Value>(_ path: WritableKeyPath<ClipCategory, Value>) -> Binding<Value> {
        Binding(get: { category[keyPath: path] }, set: { value in
            var changed = category
            changed[keyPath: path] = value
            if changed != category { model.update(changed) }
        })
    }

    private var privacyHelp: String {
        let always = UIStrings.text("Hides the text in lists and never sends it to an AI engine.", "列表里遮住文字，也不会发给 AI 引擎。")
        guard model.protectsPrivateItems() else { return always }
        return always + UIStrings.text(" Asks for Touch ID or your password to read, paste or export it.", "查看、粘贴或导出时需要触控 ID 或密码。")
    }

    private var tints: some View {
        HStack(spacing: 6) {
            ForEach(ClipCategory.Tint.allCases, id: \.self) { tint in
                let isChosen = category.tint == tint
                Button { field(\.tint).wrappedValue = tint } label: {
                    Circle().fill(tint.color).frame(width: 18, height: 18)
                        .padding(4)
                        .overlay { if isChosen { Circle().strokeBorder(Theme.foreground, lineWidth: 1.5) } }
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(ClipLibraryStyle.name(tint))
                .accessibilityLabel(ClipLibraryStyle.name(tint))
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
    }

    private var symbols: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: 6), count: 6), spacing: 6) {
            ForEach(Array(ClipLibraryStyle.symbols.enumerated()), id: \.element) { index, symbol in
                Button { field(\.symbol).wrappedValue = symbol } label: {
                    Image(systemName: symbol).font(.system(size: Theme.FontSize.md)).frame(width: 32, height: 32)
                }
                .buttonStyle(ToolButtonStyle(selected: category.symbol == symbol, selection: .page))
                .accessibilityLabel(UIStrings.text("Symbol \(index + 1)", "图标 \(index + 1)"))
                .accessibilityAddTraits(category.symbol == symbol ? .isSelected : [])
            }
        }
        .fixedSize()
    }

    // WHY: The choice takes the place of the button. Growing the card would push the answer below the edge of the window.
    @ViewBuilder private var deletion: some View {
        if model.isDeletingCategory, let first = others.first {
            let chosen = Binding(get: { others.first { $0.id == target }?.id ?? first.id }, set: { target = $0 })
            let name = others.first { $0.id == chosen.wrappedValue }?.name ?? first.name
            VStack(alignment: .leading, spacing: 12) {
                if count == 0 {
                    Text(UIStrings.text("This category is empty.", "这个分类是空的。"))
                } else {
                    HStack(spacing: 8) {
                        Text(count == 1 ? UIStrings.text("Move its 1 item to", "把里面的 1 条移到") : UIStrings.text("Move its \(count) items to", "把里面的 \(count) 条移到")).fixedSize()
                        ThemedPopUp(UIStrings.text("Category", "分类"), value: name, selection: chosen) {
                            ForEach(others) { Text($0.name).tag($0.id) }
                        }.help(name)
                    }
                }
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button(UIStrings.Popover.cancel) { model.isDeletingCategory = false }.buttonStyle(SecondaryButtonStyle())
                    Button(role: .destructive) { model.deleteCategory(category.id, movingItemsTo: chosen.wrappedValue) } label: {
                        Text(UIStrings.text("Delete Category", "删除分类")).foregroundStyle(Theme.dangerText)
                    }.buttonStyle(SecondaryButtonStyle())
                }
            }
            .font(.system(size: Theme.FontSize.base))
            .transition(Theme.Motion.reveal(reducedMotion: reducedMotion))
        } else {
            ThemedRow(UIStrings.text("Delete category", "删除分类"),
                      help: others.isEmpty ? UIStrings.text("The library needs at least one category.", "资料库至少要有一个分类。")
                          : UIStrings.text("Its items are kept and move to another category.", "里面的内容会保留，移到另一个分类。")) {
                Button(UIStrings.text("Delete…", "删除…")) { model.isDeletingCategory = true }.buttonStyle(SecondaryButtonStyle()).disabled(others.isEmpty)
            }
        }
    }
}
