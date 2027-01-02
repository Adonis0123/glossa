import AppKit
import GlossaCore
import SwiftUI

struct ClipPanelList: View {
    let model: ClipPanelModel
    private static let margin: CGFloat = 6
    // WHY: Not observed. It changes with every scrolled point, while the rows on screen change far less often.
    private final class Place { var rect = CGRect(x: 0, y: 0, width: 0, height: 440) }
    @ViewState private var place = Place()
    @ViewState private var shown = 0..<0
    @ViewState private var position = ScrollPosition(edge: .top)

    var body: some View {
        if model.clips.isEmpty {
            if model.isLoaded { empty.frame(maxWidth: .infinity, maxHeight: .infinity) } else { Color.clear }
        } else {
            // WHY: Reading `shown` is what brings this body back while the wheel scrolls. `place` alone is not observed.
            let _ = shown
            let clips = model.clips, rows = rows(in: place.rect)
            // WHY: Only the rows in view exist. A LazyVStack builds every row on the way when it jumps to the end.
            ScrollView {
                ZStack(alignment: .topLeading) {
                    Color.clear.frame(height: top(clips.count) + Self.margin)
                    ForEach(clips[rows]) { clip in
                        if let index = clips[rows].firstIndex(where: { $0.id == clip.id }) {
                            ClipPanelListRow(model: model, clip: clip, isDrafting: index == drafted)
                                .frame(height: height(index))
                                .offset(y: top(index))
                        }
                    }
                }
            }
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGRect.self, of: \.visibleRect) { _, rect in
                let shrank = rect.height < place.rect.height
                place.rect = rect
                // WHY: The strip for blanks and the banners take their height from the list, and may cover the selected row.
                if shrank { reveal() }
                let rows = self.rows(in: rect)
                if rows != shown { shown = rows }
            }
            .onChange(of: model.selected) { reveal() }
            .onChange(of: model.draft == nil) { reveal() }
            .onChange(of: model.restarts) { scroll(to: 0) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(UIStrings.text("\(clips.count) items", "\(clips.count) 条内容"))
        }
    }

    private var drafted: Int? {
        guard let draft = model.draft, draft.purpose.clip != nil else { return nil }
        return model.clips.firstIndex { $0.id == model.selected }
    }

    private func height(_ index: Int) -> CGFloat {
        if index == drafted, let draft = model.draft { return draft.height }
        return model.tops[index + 1] - model.tops[index]
    }

    private func top(_ index: Int) -> CGFloat {
        let top = model.tops[index] + Self.margin
        guard let drafted, index > drafted, let draft = model.draft else { return top }
        return top + draft.height - (model.tops[drafted + 1] - model.tops[drafted])
    }

    private func rows(in rect: CGRect) -> Range<Int> {
        let tops = model.tops, spare: CGFloat = 150
        func first(after y: CGFloat) -> Int {
            var (low, high) = (0, tops.count - 1)
            while low < high {
                let middle = (low + high) / 2
                if tops[middle + 1] > y { high = middle } else { low = middle + 1 }
            }
            return low
        }
        // WHY: A shorter list can arrive before the scroll position catches up.
        let y = min(max(rect.minY, 0), max(0, tops[tops.count - 1] - rect.height))
        let start = first(after: y - spare)
        return start..<max(start, min(first(after: y + rect.height + spare) + 1, tops.count - 1))
    }

    private func reveal() {
        guard let index = model.clips.firstIndex(where: { $0.id == model.selected }) else { return }
        let start = index == 0 ? 0 : top(index), end = top(index) + height(index) + (index == model.clips.count - 1 ? Self.margin : 0)
        if start < place.rect.minY { scroll(to: start) } else if end > place.rect.maxY { scroll(to: end - place.rect.height) }
    }

    private func scroll(to y: CGFloat) {
        place.rect.origin.y = y
        shown = rows(in: place.rect)
        position.scrollTo(y: y)
    }

    @ViewBuilder private var empty: some View {
        if !model.text.isEmpty {
            ClipPanelMessage(symbol: "magnifyingglass",
                             title: UIStrings.text("No matches for “\(model.text)”", "没有找到「\(model.text)」"),
                             text: model.kind == nil && model.scope == .everything
                                ? UIStrings.text("Try fewer words. Esc clears the search.", "换个更短的词试试，按 Esc 清空搜索。")
                                : UIStrings.text("Only part of your clipboard was searched.", "只搜索了一部分内容。"),
                             button: model.kind == nil && model.scope == .everything ? nil : UIStrings.text("Search everything", "搜索全部")) {
                model.choose(kind: nil)
                model.choose(.everything)
            }
        } else if case .category(let id) = model.scope, let category = model.categories.first(where: { $0.id == id }) {
            ClipPanelMessage(symbol: category.symbol,
                             title: UIStrings.text("Nothing in \(category.name) yet", "「\(category.name)」里还没有内容"),
                             text: UIStrings.text("Press ⌘S on anything you copied to keep it here.", "在复制过的内容上按 ⌘S，就能存到这里。"),
                             button: UIStrings.text("New item", "新建一条")) { model.perform(.newItem) }
        } else if let kind = model.kind {
            ClipPanelMessage(symbol: kind.panelSymbol, title: UIStrings.text("No \(kind.panelName.lowercased()) here", "没有\(kind.panelName)"),
                             text: UIStrings.text("Press ⌘F for the next kind, or Esc to see everything.", "按 ⌘F 换下一种类型，按 Esc 查看全部。"))
        } else {
            ClipPanelMessage(symbol: "list.clipboard", title: UIStrings.text("Nothing copied yet", "还没有复制过内容"),
                             text: UIStrings.text("Copy text, an image or a file in any app. It shows up here.", "在任意应用里复制文字、图片或文件，就会出现在这里。"))
        }
    }
}

struct ClipPanelMessage: View {
    let symbol: String
    let title: String
    let text: String
    var button: String?
    var keys: String?
    var action: () -> Void = {}

    var body: some View {
        VStack(spacing: 6) {
            Group {
                Image(systemName: symbol).font(.system(size: 26, weight: .light)).foregroundStyle(Theme.mutedForeground).padding(.bottom, 6)
                Text(title).font(.system(size: Theme.FontSize.md, weight: .semibold)).lineLimit(2)
                Text(text).font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground)
            }
            .allowsHitTesting(false)
            if let button {
                HStack(spacing: 6) {
                    Button(button, action: action).buttonStyle(SecondaryButtonStyle())
                    if let keys { ClipPanelKeycap(keys).accessibilityHidden(true) }
                }
                .padding(.top, 8)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 48)
        .padding(.bottom, 20)
        .accessibilityElement(children: .contain)
    }
}

private struct ClipPanelListRow: View {
    let model: ClipPanelModel
    let clip: Clip
    let isDrafting: Bool
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        let row = model.row(clip)
        Group {
            if isDrafting {
                ClipPanelDraft(model: model)
                    .padding(.horizontal, 10)
                    .background(Theme.neutralSelection, in: RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
            } else {
                ClipPanelRowContent(row: row, isMatch: model.isSearching, showsCategory: model.scope != row.category.map { .category($0.id) }, words: model.words, isSelected: model.selected == clip.id,
                                    order: model.picked[clip.id] == nil ? nil : model.chosen.firstIndex { $0.id == clip.id }.map { $0 + 1 },
                                    shortcut: model.shortcut(of: clip.id), store: model.store, openings: model.openings)
                    .onTapGesture(count: 2) { model.activate(clip.id) }
                    .simultaneousGesture(TapGesture().onEnded {
                        let flags = NSEvent.modifierFlags
                        model.click(clip.id, toggling: flags.contains(.command), extending: flags.contains(.shift))
                    })
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(row.spoken)
                    .accessibilityAddTraits(model.selected == clip.id ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { model.activate(clip.id) }
                    .accessibilityAction(named: UIStrings.text("Actions", "操作")) { model.activate(clip.id, .menu) }
            }
        }
        .padding(.horizontal, 6)
        .animation(reducedMotion ? nil : ClipPanelStyle.expansion, value: isDrafting)
    }
}

struct ClipPanelRowContent: View {
    let row: ClipPanelRow
    let isMatch: Bool
    // WHY: Inside one category its name on every row only takes room from the text.
    let showsCategory: Bool
    let words: [String]
    let isSelected: Bool
    let order: Int?
    let shortcut: Int?
    let store: any ClipStoring
    let openings: Int
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var distinguish
    @ViewState private var hovering = false
    @ViewState private var thumbnail: CGImage?
    @ViewState private var look: ClipPanelImages.FileLook?

    private var clip: Clip { row.clip }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
        HStack(spacing: 10) {
            leading
            words(in: row)
            Spacer(minLength: 6)
            trailing
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isSelected ? Theme.neutralSelection : order != nil || hovering ? NeutralSelection.panel.hover : .clear, in: shape)
        // WHY: Picked rows are gray too, so the one the keyboard is on needs an edge of its own.
        .overlay {
            if isSelected, contrast == .increased || distinguish { shape.strokeBorder(Theme.foreground) }
            else if isSelected, order != nil { shape.strokeBorder(Theme.mutedForeground.opacity(0.6)) }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .task(id: [clip.contentID, Data("\(clip.kind == .file ? openings : 0)".utf8)]) {
            guard !row.isPrivate else { return }
            if clip.kind == .image {
                let picture = await ClipPanelImages.thumbnail(of: clip, from: store)
                if !Task.isCancelled { thumbnail = picture }
            }
            if clip.kind == .file {
                let found = await ClipPanelImages.look(at: clip, from: store)
                if !Task.isCancelled { look = found }
            }
        }
    }

    @ViewBuilder private var leading: some View {
        switch clip.kind {
        case .text: EmptyView()
        case .image:
            let size = ClipPanelImages.row, shape = RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
            ZStack(alignment: thumbnail == nil || row.isPrivate ? .center : .topLeading) {
                shape.fill(Theme.muted)
                if let thumbnail, !row.isPrivate {
                    Image(decorative: thumbnail, scale: 2).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: row.isPrivate ? "lock.fill" : "photo").foregroundStyle(Theme.mutedForeground)
                }
            }
            // WHY: Screenshots start at the top left. Centring them cuts the first words off.
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Theme.border) }
        case .file:
            if let picture = look?.picture, !row.isPrivate {
                ClipFilePicture(image: picture, isVideo: look?.seconds != nil)
            } else {
                Image(nsImage: ClipPanelImages.file(row.isPrivate ? nil : clip.fileURLs.first)).resizable().frame(width: 28, height: 28)
                    .opacity(look.map { $0.missing > 0 } == true ? 0.45 : 1)
            }
        case .link: tile("link")
        case .color:
            let color = row.isPrivate ? nil : ColorText.parse(clip.preview)
            RoundedRectangle(cornerRadius: Theme.HUD.Radius.swatch, style: .continuous)
                .fill(color.map { Color(cgColor: $0.annotateCGColor) } ?? Theme.muted)
                .overlay { RoundedRectangle(cornerRadius: Theme.HUD.Radius.swatch, style: .continuous).strokeBorder(Theme.swatchRing, lineWidth: 0.5) }
                .frame(width: 20, height: 20)
                .frame(width: 28)
        }
    }

    private func tile(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: Theme.FontSize.base, weight: .medium))
            .foregroundStyle(Theme.mutedForeground)
            .frame(width: 28, height: 28)
            .background(Theme.muted, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
    }

    @ViewBuilder private func words(in row: ClipPanelRow) -> some View {
        let isTitled = row.title != nil || clip.isInLibrary
        VStack(alignment: .leading, spacing: isTitled || row.detail != nil ? 3 : 0) {
            if isTitled {
                HStack(spacing: 6) {
                    if row.isPrivate { Image(systemName: "lock.fill").font(.system(size: Theme.FontSize.xs)).foregroundStyle(Theme.mutedForeground) }
                    Text(marked(row.title ?? firstLine)).font(.system(size: Theme.FontSize.base, weight: .semibold)).lineLimit(1)
                    if let badge = row.badge { ClipPanelBadge(text: badge, symbol: "gift") }
                    if row.blanks > 0 {
                        ClipPanelBadge(text: UIStrings.text(row.blanks == 1 ? "1 blank" : "\(row.blanks) blanks", "\(row.blanks) 处待填"))
                    }
                }
                if row.title == nil ? row.isPrivate : isMatch {
                    Text(marked(row.body.replacing("\n", with: " "))).font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground)
                        .lineLimit(1)
                        .privacySensitive(row.isPrivate)
                }
            } else {
                Text(marked(row.body))
                    .font(clip.kind == .color ? .system(size: Theme.FontSize.base, design: .monospaced) : .system(size: Theme.FontSize.base))
                    .lineLimit(row.detail == nil ? 2 : 1)
                    .truncationMode(clip.kind == .file ? .middle : .tail)
                if let missing = look.flatMap(ClipPanelText.missing) {
                    Text(missing).font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.warningText).lineLimit(1)
                } else if let detail { Text(detail).font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground).lineLimit(1).truncationMode(.middle) }
            }
        }
    }

    private var firstLine: String { row.isPrivate ? clip.kind.panelName : String(row.body.prefix { $0 != "\n" }) }

    private var detail: String? {
        // WHY: The folder stands beside the list. Together with the size it would be cut in the middle here.
        let facts = [look?.bytes.map(ClipPanelText.bytes), look?.seconds.map(ClipPanelText.time)].compactMap { $0 }
        return facts.isEmpty ? row.detail : facts.joined(separator: " · ")
    }

    private var trailing: some View {
        HStack(spacing: 8) {
            if clip.isSensitive {
                Image(systemName: "timer").font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.warningText)
                    .help(UIStrings.text("Looks like a password or a code. It is deleted soon and never saved to disk.", "看起来是密码或验证码，稍后自动删除，不会写入磁盘。"))
            }
            if let category = row.category, showsCategory {
                // WHY: The name stands beside the text on the right. Here it would take the room of the title.
                Image(systemName: category.symbol).font(.system(size: Theme.FontSize.xs, weight: .medium)).foregroundStyle(category.tint.color)
                    .frame(width: 14).help(category.name)
            } else if !clip.isInLibrary, let source = clip.source, let icon = ClipPanelImages.app(source) {
                Image(nsImage: icon).resizable().frame(width: 14, height: 14).help(source.name)
            }
            Group {
                if let order {
                    Text("\(order)")
                        .font(.system(size: Theme.FontSize.xs, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.primaryForeground)
                        .frame(minWidth: 17, minHeight: 17)
                        .background(Theme.primary, in: Capsule())
                } else if let shortcut {
                    ClipPanelKeycap("⌘\(shortcut)", on: isSelected ? .selection : .panel)
                }
            }
            .frame(width: 27, alignment: .trailing)
        }
    }

    // WHY: Shows why a row matched. Masked text holds nothing to mark.
    private func marked(_ text: String) -> AttributedString {
        var marked = AttributedString(text)
        guard !row.isPrivate || text == row.title else { return marked }
        for word in words {
            var rest = marked.startIndex..<marked.endIndex
            while let found = marked[rest].range(of: word, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) {
                marked[found].foregroundColor = Theme.accentForeground
                marked[found].underlineStyle = .single
                rest = found.upperBound..<marked.endIndex
            }
        }
        return marked
    }
}
