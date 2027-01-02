import GlossaCore
import SwiftUI

struct ClipPanelView: View {
    @Bindable var model: ClipPanelModel
    var layout = ClipLayout.shared
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        VStack(spacing: 0) {
            if model.status.recording == .off {
                ClipPanelOff(turnOn: model.actions.turnOn, conflict: model.actions.shortcutConflict, opening: model.restarts)
            } else {
                switch model.page {
                case .list: list
                case .instruct, .answer: ClipPanelAnswerPage(model: model)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomTrailing) {
            if model.menu != nil {
                ZStack(alignment: .bottomTrailing) {
                    // WHY: A click beside the menu only closes the menu.
                    Color.clear.contentShape(Rectangle()).onTapGesture(perform: model.closeMenu)
                    ClipPanelMenu(model: model).padding(.trailing, 8).padding(.bottom, ClipPanelStyle.footer + 6).padding(.top, ClipPanelStyle.header)
                }
            }
        }
        // WHY: One button over every page and the menu, so the way out never moves. Esc clears a search or leaves a page first, and not everyone knows it.
        .overlay(alignment: .topTrailing) {
            IconAction(UIStrings.Popover.close, "xmark", size: ClipPanelStyle.close, action: model.close)
                .focusable(false)
                .padding(.top, (ClipPanelStyle.header - ClipPanelStyle.close) / 2)
                .padding(.trailing, ClipPanelStyle.closeMargin)
        }
        // WHY: Not see-through. Words from the window behind would show between the lines of a text that is meant to be read.
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous).strokeBorder(Theme.PopoverChrome.outerRing).allowsHitTesting(false) }
        .foregroundStyle(Theme.foreground)
        .tint(Theme.link)
        .disabled(model.isUnlocking)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(UIStrings.text("Clipboard", "剪贴板"))
    }

    private var list: some View {
        VStack(spacing: 0) {
            header.frame(height: ClipPanelStyle.header)
            ClipPanelScopes(model: model).frame(height: ClipPanelStyle.chips, alignment: .top)
            Divider().overlay(Theme.border)
            banner
            if model.clips.isEmpty { ClipPanelList(model: model).frame(maxHeight: .infinity) } else { split }
            if model.blanks != nil {
                ClipPanelBlanks(model: model).transition(reducedMotion ? .identity : .move(edge: .bottom).combined(with: .opacity))
            }
            Divider().overlay(Theme.border)
            ClipPanelFooter(model: model).frame(height: ClipPanelStyle.footer)
        }
        .animation(reducedMotion ? nil : ClipPanelStyle.expansion, value: model.blanks != nil)
    }

    private var split: some View {
        GeometryReader { space in
            let width = layout.panelList(in: space.size.width)
            HStack(spacing: 0) {
                ClipPanelList(model: model).frame(width: width)
                ClipDivider(width: width, range: layout.panelLists(in: space.size.width)) { layout[.panelList] = $0 } reset: { layout.reset([.panelList]) }
                ClipPanelReading(model: model)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: Theme.FontSize.md, weight: .medium))
                .foregroundStyle(Theme.mutedForeground)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            ClipPanelField(label: UIStrings.text("Search clipboard", "搜索剪贴板"),
                           placeholder: UIStrings.text("Search what you copied or saved", "搜索复制过或保存过的内容"),
                           text: $model.text, size: Theme.FontSize.lg,
                           focus: model.draft == nil && model.blanks == nil && model.menu == nil ? model.focus : nil, hugsText: true)
            Spacer(minLength: 0)
            if let kind = model.kind {
                Button { model.choose(kind: nil) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: kind.panelSymbol)
                        Text(kind.panelName)
                        Image(systemName: "xmark").imageScale(.small)
                    }
                    .font(.system(size: Theme.FontSize.sm, weight: .medium))
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                }
                .buttonStyle(ToolButtonStyle(selected: true, selection: .panel))
                .accessibilityLabel(UIStrings.text("Stop filtering by \(kind.panelName)", "取消筛选：\(kind.panelName)"))
            }
            if model.status.recording == .paused {
                Button { model.perform(.setPaused(false)) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "pause.fill").imageScale(.small)
                        Text(UIStrings.text("Paused", "已暂停"))
                        Text(UIStrings.text("Resume", "继续")).fontWeight(.semibold).underline()
                    }
                    .font(.system(size: Theme.FontSize.sm, weight: .medium))
                    .foregroundStyle(Theme.warningText)
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(Theme.warningSoft, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(UIStrings.text("Recording is paused. Resume", "已暂停记录，点按继续"))
            }
        }
        .padding(.leading, ClipPanelStyle.inset)
        .padding(.trailing, ClipPanelStyle.besideClose)
        .frame(maxHeight: .infinity)
        .background { ClipGrip() }
    }

    @ViewBuilder private var banner: some View {
        if let problem = model.status.problem {
            ClipPanelBanner(symbol: "exclamationmark.triangle.fill", text: problem)
        }
        if model.status.recording == .needsAccess {
            ClipPanelBanner(symbol: "hand.raised.fill",
                            text: UIStrings.text("macOS is keeping Keyling from reading new copies.", "macOS 未允许 Keyling 读取新复制的内容。"),
                            button: UIStrings.text("Open Settings", "打开设置"), action: model.actions.openAccessSettings)
        }
    }
}

extension ClipKind {
    var panelName: String {
        switch self {
        case .text: UIStrings.text("Text", "文字")
        case .link: UIStrings.text("Links", "链接")
        case .color: UIStrings.text("Colors", "颜色")
        case .image: UIStrings.text("Images", "图片")
        case .file: UIStrings.text("Files", "文件")
        }
    }

    var panelSymbol: String {
        switch self {
        case .text: "text.alignleft"
        case .link: "link"
        case .color: "paintpalette"
        case .image: "photo"
        case .file: "doc"
        }
    }
}

private struct ClipPanelBanner: View {
    let symbol: String
    let text: String
    var button: String?
    var action: () -> Void = {}

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(Theme.warningText)
            Text(text).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let button { Button(button, action: action).buttonStyle(SecondaryButtonStyle()) }
        }
        .font(.system(size: Theme.FontSize.sm))
        .padding(.horizontal, ClipPanelStyle.inset)
        .padding(.vertical, 8)
        .background(Theme.warningSoft.opacity(0.6))
        .accessibilityElement(children: .combine)
    }
}

private struct ClipPanelScopes: View {
    let model: ClipPanelModel

    var body: some View {
        HStack(spacing: 0) {
            ClipPanelChipRow(selected: Self.id(model.scope), hugsChips: true) {
                chip(.everything, UIStrings.text("All", "全部"), "square.stack")
                chip(.history, UIStrings.text("History", "历史"), "clock")
                ForEach(model.categories) { category in
                    chip(.category(category.id), category.name, category.symbol, tint: category.tint.color, isPrivate: category.isPrivate)
                        .contextMenu {
                            Button(UIStrings.text("New Item", "新建条目")) { model.actions.openLibrary(nil, category.id) }
                            Button(UIStrings.text("Edit Category…", "编辑分类…")) { model.actions.editCategory(category.id, false) }
                            Divider()
                            Button(UIStrings.text("Delete Category…", "删除分类…")) { model.actions.editCategory(category.id, true) }.disabled(model.categories.count < 2)
                        }
                }
            }
            .contentMargins(.horizontal, ClipPanelStyle.inset - 8, for: .scrollContent)
            Spacer(minLength: 0)
            // WHY: Outside the row that scrolls, so it is there however many categories come before it.
            IconAction(UIStrings.text("New Category", "新建分类"), "plus", size: 24) { model.perform(.newCategory) }.padding(.trailing, 8)
        }
        .background { ClipGrip() }
    }

    private func chip(_ scope: ClipQuery.Scope, _ title: String, _ symbol: String, tint: Color? = nil, isPrivate: Bool = false) -> some View {
        ClipPanelChip(title: title, symbol: symbol, tint: tint, isPrivate: isPrivate, isSelected: model.scope == scope) { model.choose(scope) }
            .id(Self.id(scope))
    }

    private static func id(_ scope: ClipQuery.Scope) -> String {
        if case .category(let id) = scope { id.uuidString } else { "\(scope)" }
    }
}

private struct ClipPanelFooter: View {
    let model: ClipPanelModel

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if let notice = model.notice { message(notice) } else { details.allowsHitTesting(false) }
            }
            .font(.system(size: Theme.FontSize.sm))
            .lineLimit(1)
            .truncationMode(.tail)
            Spacer(minLength: 8)
            if model.draft != nil {
                ClipPanelKeyButton(keys: "esc", title: UIStrings.text("Cancel", "取消"), action: model.closeDraft)
                ClipPanelKeyButton(keys: "⏎", title: UIStrings.text("Save", "保存"), action: model.commitDraft)
            } else if model.blanks != nil {
                ClipPanelKeyButton(keys: "tab", title: UIStrings.text("Next", "下一项")) { model.perform(.next) }
                ClipPanelKeyButton(keys: "⏎", title: model.returnVerb) { model.perform(.accept) }
            } else {
                if model.edges.scrolls { scrollKey }
                if model.current != nil || !model.picked.isEmpty {
                    ClipPanelKeyButton(keys: "⏎", title: pasteTitle) { model.perform(.accept) }
                }
                ClipPanelKeyButton(keys: "⌘K", title: UIStrings.text("Actions", "操作")) { model.perform(.menu) }
            }
        }
        .padding(.leading, ClipPanelStyle.inset)
        .padding(.trailing, 8)
        .frame(maxHeight: .infinity)
        .background { ClipGrip() }
    }

    private var scrollKey: some View {
        ClipPanelKeyButton(keys: "⌥↑↓", title: UIStrings.text("Scroll", "滚动")) { model.perform(.scroll(model.edges.hasMoreBelow ? 1 : -1)) }
    }

    // WHY: The text beside the list is the one under the cursor. With items picked, Return pastes those instead, so the button says which.
    private var pasteTitle: String {
        let verb = model.returnVerb
        let count = model.picked.count
        return count > 0 ? UIStrings.text("\(verb) \(count) selected", "\(verb)已选 \(count) 条") : verb
    }

    @ViewBuilder private var details: some View {
        if !model.picked.isEmpty {
            Text(UIStrings.text("\(model.picked.count) selected", "已选 \(model.picked.count) 条")).foregroundStyle(Theme.accentForeground).fontWeight(.medium)
        } else if let clip = model.current {
            Text(ClipPanelText.details(clip)).foregroundStyle(Theme.mutedForeground)
        }
    }

    private func message(_ notice: ClipPanelModel.Notice) -> some View {
        HStack(spacing: 5) {
            switch notice.tone {
            case .plain: EmptyView()
            case .success: Image(systemName: "checkmark").fontWeight(.semibold)
            case .failure: Image(systemName: "exclamationmark.circle")
            }
            Text(notice.text)
            if notice.undo { ClipPanelKeyButton(keys: "⌘Z", title: UIStrings.text("Undo", "撤销")) { model.perform(.undo) } }
        }
        .foregroundStyle(notice.tone == .success ? Theme.successText : notice.tone == .failure ? Theme.dangerText : Theme.foreground)
    }
}
