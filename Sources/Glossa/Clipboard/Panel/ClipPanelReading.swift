import GlossaCore
import SwiftUI

// WHY: The list finds an item, this confirms it. It always shows the selected one, so no key is needed to see what will be pasted.
struct ClipPanelReading: View {
    let model: ClipPanelModel

    var body: some View {
        if let reading = model.reading {
            VStack(spacing: 0) {
                header(reading)
                content(reading).frame(maxWidth: .infinity, maxHeight: .infinity)
                if let note = note(reading) { strip(note, retries: reading.state == .failed) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(UIStrings.text("Selected item", "选中的内容"))
        } else {
            Color.clear
        }
    }

    // WHY: Always there and always one line, so the text below starts at the same height for every item.
    private func header(_ reading: ClipPanelModel.Reading) -> some View {
        let title = reading.clip.title.flatMap { $0.isEmpty ? nil : $0 }
        return HStack(spacing: 8) {
            Group {
                if let title {
                    ClipReadingTitle(text: title, isSelectable: reading.state != .locked, copy: model.copySelection)
                } else {
                    Text(reading.clip.kind.panelTitle).font(.system(size: Theme.FontSize.md, weight: .semibold)).foregroundStyle(Theme.mutedForeground).lineLimit(1)
                }
            }
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let category = model.category(of: reading.clip) {
                HStack(spacing: 4) {
                    Image(systemName: category.symbol).foregroundStyle(category.tint.color)
                    Text(category.name).foregroundStyle(Theme.mutedForeground).lineLimit(1)
                }
                .font(.system(size: Theme.FontSize.sm, weight: .medium))
                .fixedSize()
            }
        }
        .padding(.horizontal, ClipPanelStyle.inset)
        .frame(height: 38)
    }

    @ViewBuilder private func content(_ reading: ClipPanelModel.Reading) -> some View {
        if reading.state == .locked {
            ClipPanelMessage(symbol: "lock", title: UIStrings.text("This item is private", "这是私密内容"), text: ClipPanelText.masked(reading.clip),
                             button: UIStrings.text("Show", "显示"), keys: "⌘Y") { model.perform(.reveal) }
        } else {
            switch reading.clip.kind {
            case .image: image(reading)
            case .file: ClipFileList(clip: reading.clip, store: model.store, showPictures: model.actions.showFilePictures).id(reading.clip.id).padding(ClipPanelStyle.inset)
            case .color: color(reading)
            case .text, .link: text(reading)
            }
        }
    }

    private func text(_ reading: ClipPanelModel.Reading) -> some View {
        ClipReadingText(id: [reading.clip.contentID, Data("\(reading.clip.id)".utf8)], text: reading.text, words: reading.isPrivate ? [] : model.words,
                        marksBlanks: reading.clip.isInLibrary, scroll: model.scroll, copy: model.copySelection) { model.edges = $0 }
            .overlay(alignment: .bottom) { fade(.bottom, isShown: model.edges.hasMoreBelow) }
            .overlay(alignment: .top) { fade(.top, isShown: model.edges.hasMoreAbove) }
            .onDisappear { model.edges = ClipTextEdges() }
    }

    // WHY: A line cut in half at the edge looks like an error. The fade says that the text goes on.
    private func fade(_ edge: UnitPoint, isShown: Bool) -> some View {
        LinearGradient(colors: [Theme.card, Theme.card.opacity(0)], startPoint: edge, endPoint: edge == .top ? .bottom : .top)
            .frame(height: edge == .top ? 14 : 26)
            .opacity(isShown ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    @ViewBuilder private func image(_ reading: ClipPanelModel.Reading) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous), size = reading.clip.pixelSize
        if reading.state == .failed {
            ClipPanelMessage(symbol: "photo", title: UIStrings.text("Can’t show this image", "无法显示这张图片"), text: UIStrings.text("You can still paste it.", "仍然可以粘贴。"))
        } else {
            // WHY: The frame comes from the recorded size, so the picture takes its place without moving anything when it arrives.
            let width = CGFloat(size?.width ?? reading.image?.width ?? 480), height = CGFloat(size?.height ?? reading.image?.height ?? 300)
            shape.fill(Theme.muted)
                .overlay { if let image = reading.image { Image(decorative: image, scale: 2).resizable().interpolation(.high) } }
                .clipShape(shape)
                .overlay { shape.strokeBorder(Theme.border) }
                .aspectRatio(max(width, 1) / max(height, 1), contentMode: .fit)
                .frame(maxWidth: width, maxHeight: height)
                .padding(ClipPanelStyle.inset)
        }
    }

    private func color(_ reading: ClipPanelModel.Reading) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous)
        return VStack(spacing: 14) {
            shape.fill(ColorText.parse(reading.text).map { Color(cgColor: $0.annotateCGColor) } ?? Theme.muted)
                .overlay { shape.strokeBorder(Theme.swatchRing, lineWidth: 0.5) }
                .frame(maxWidth: 320, maxHeight: 200)
            Text(reading.text).font(.system(size: Theme.FontSize.xl, weight: .medium, design: .monospaced))
            if let detail = model.row(reading.clip).detail { Text(detail).font(.system(size: Theme.FontSize.base)).foregroundStyle(Theme.mutedForeground) }
        }
        .padding(ClipPanelStyle.inset)
    }

    private func note(_ reading: ClipPanelModel.Reading) -> String? {
        guard reading.clip.kind == .text || reading.clip.kind == .link, reading.state != .locked else { return nil }
        if reading.state == .failed { return UIStrings.text("The rest couldn’t be read.", "后面的内容没能读出来。") }
        guard reading.clip.characterCount > ClipPanelModel.readingLimit else { return nil }
        return UIStrings.text("Only the beginning is shown. Pasting uses all of it.", "这里只显示开头，粘贴时是完整内容。")
    }

    private func strip(_ text: String, retries: Bool) -> some View {
        HStack(spacing: 8) {
            Text(text).foregroundStyle(retries ? Theme.warningText : Theme.mutedForeground)
            Spacer(minLength: 4)
            if retries { Button(UIStrings.Popover.retry, action: model.readAgain).buttonStyle(SecondaryButtonStyle()) }
        }
        .font(.system(size: Theme.FontSize.sm))
        .padding(.horizontal, ClipPanelStyle.inset)
        .frame(height: 36)
    }
}
