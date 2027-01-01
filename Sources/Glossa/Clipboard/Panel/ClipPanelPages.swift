import GlossaCore
import SwiftUI

private struct ClipPanelPage<Accessory: View, Content: View, Keys: View>: View {
    let title: String
    let back: () -> Void
    @ViewBuilder let accessory: Accessory
    @ViewBuilder let content: Content
    @ViewBuilder let keys: Keys

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                IconAction(UIStrings.text("Back", "返回"), "chevron.left", action: back)
                Text(title).font(.system(size: Theme.FontSize.md, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 8)
                accessory
            }
            .padding(.leading, 8)
            .padding(.trailing, ClipPanelStyle.inset)
            .frame(height: ClipPanelStyle.header)
            Divider().overlay(Theme.border)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider().overlay(Theme.border)
            HStack(spacing: 6) { keys }
                .padding(.leading, ClipPanelStyle.inset)
                .padding(.trailing, 8)
                .frame(height: ClipPanelStyle.footer)
        }
    }
}

struct ClipPanelPreviewPage: View {
    let model: ClipPanelModel

    var body: some View {
        if let preview = model.preview {
            let row = model.row(preview.clip)
            ClipPanelPage(title: row.title ?? preview.clip.kind.panelTitle, back: model.leavePage) {
                if let category = row.category {
                    HStack(spacing: 4) {
                        Image(systemName: category.symbol).foregroundStyle(category.tint.color)
                        Text(category.name).foregroundStyle(Theme.mutedForeground)
                    }.font(.system(size: Theme.FontSize.sm, weight: .medium))
                }
            } content: {
                content(preview, row)
            } keys: {
                Text(ClipPanelText.details(preview.clip)).font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground).lineLimit(1)
                Spacer(minLength: 8)
                ClipPanelKeyButton(keys: "⏎", title: model.returnVerb) { model.perform(.accept) }
                ClipPanelKeyButton(keys: "⌘K", title: UIStrings.text("Actions", "操作")) { model.perform(.menu) }
            }
        }
    }

    @ViewBuilder private func content(_ preview: ClipPanelModel.Preview, _ row: ClipPanelRow) -> some View {
        if preview.isLocked {
            ClipPanelMessage(symbol: "lock", title: UIStrings.text("This item is private", "这是私密内容"),
                             text: UIStrings.text("Unlock with Touch ID or your login password.", "用 Touch ID 或登录密码解锁后查看。"),
                             button: UIStrings.text("Unlock", "解锁")) { model.perform(.preview) }
        } else if preview.isLoading {
            ProgressView().controlSize(.small)
        } else {
            switch preview.clip.kind {
            case .image:
                if let image = preview.image {
                    Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).strokeBorder(Theme.border) }
                        .frame(maxWidth: CGFloat(image.width), maxHeight: CGFloat(image.height))
                        .padding(ClipPanelStyle.inset)
                } else {
                    ClipPanelMessage(symbol: "photo", title: UIStrings.text("Can’t show this image", "无法显示这张图片"),
                                     text: UIStrings.text("You can still paste it.", "仍然可以粘贴。"))
                }
            case .file:
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(preview.clip.fileURLs, id: \.self) { url in
                            HStack(spacing: 10) {
                                Image(nsImage: ClipPanelImages.file(url)).resizable().frame(width: 32, height: 32)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(url.lastPathComponent).font(.system(size: Theme.FontSize.base, weight: .medium))
                                    Text(ClipPanelText.folder(of: url)).font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(ClipPanelStyle.inset)
                }
            case .color:
                VStack(spacing: 14) {
                    RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous)
                        .fill(ColorText.parse(preview.text ?? "").map { Color(cgColor: $0.annotateCGColor) } ?? Theme.muted)
                        .overlay { RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous).strokeBorder(Theme.swatchRing, lineWidth: 0.5) }
                    Text(preview.text ?? "").font(.system(size: Theme.FontSize.xl, weight: .medium, design: .monospaced))
                    if let detail = row.detail { Text(detail).font(.system(size: Theme.FontSize.base)).foregroundStyle(Theme.mutedForeground) }
                }
                .padding(ClipPanelStyle.inset)
            case .text, .link:
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(preview.text ?? "").font(.system(size: Theme.FontSize.md)).lineSpacing(3).textSelection(.enabled)
                        if preview.clip.characterCount > ClipPanelModel.previewCharacters {
                            Text(UIStrings.text("Only the beginning is shown. Pasting uses all of it.", "这里只显示开头，粘贴时是完整内容。"))
                                .font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(ClipPanelStyle.inset)
                }
            }
        }
    }
}

private extension ClipKind {
    var panelTitle: String {
        switch self {
        case .text: UIStrings.text("Text", "文字")
        case .link: UIStrings.text("Link", "链接")
        case .color: UIStrings.text("Color", "颜色")
        case .image: UIStrings.text("Image", "图片")
        case .file: UIStrings.text("Files", "文件")
        }
    }
}

struct ClipPanelAnswerPage: View {
    @Bindable var model: ClipPanelModel
    @ViewState private var showsWholeSource = false

    var body: some View {
        ClipPanelPage(title: title, back: model.leavePage) {
            if let engine = model.answer?.engine ?? model.actions.assistant()?.engine.kind {
                Label(UIStrings.Engines.name(engine), systemImage: engine == .apple ? "laptopcomputer" : "globe")
                    .font(.system(size: Theme.FontSize.sm, weight: .medium))
                    .foregroundStyle(Theme.mutedForeground)
            }
        } content: {
            VStack(spacing: 10) {
                source
                if model.page == .instruct { instruction } else if let answer = model.answer { result(answer) }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(12)
        } keys: {
            keys
        }
    }

    private var title: String {
        switch model.answer?.work {
        case .translate: UIStrings.text("Translate", "翻译")
        case .command(.improve): UIStrings.text("Improve prompt", "优化提示词")
        case .command(.shorten): UIStrings.text("Shorten", "精简")
        case .command(.custom), nil: UIStrings.text("Custom instruction", "自定义要求")
        }
    }

    private var source: some View {
        let text = model.answer.map(\.source) ?? model.chosen.first?.preview ?? ""
        return Button { showsWholeSource.toggle() } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    caption(UIStrings.Popover.original)
                    Spacer()
                    Image(systemName: showsWholeSource ? "chevron.up" : "chevron.down").font(.system(size: Theme.FontSize.xs, weight: .medium)).foregroundStyle(Theme.mutedForeground)
                }
                Text(showsWholeSource ? text : ClipPanelText.lines(text)).font(.system(size: Theme.FontSize.base)).foregroundStyle(Theme.mutedForeground)
                    .lineLimit(showsWholeSource ? 10 : 2).multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Theme.background, in: RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).strokeBorder(Theme.border) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(UIStrings.Popover.original)
        .accessibilityValue(text)
    }

    private var instruction: some View {
        VStack(alignment: .leading, spacing: 8) {
            caption(UIStrings.text("What should the engine do with this text?", "希望引擎怎么处理这段文字？"))
            ClipPanelField(label: UIStrings.text("Instruction", "要求"),
                           placeholder: UIStrings.text("For example: turn it into a checklist", "例如：改写成检查清单"),
                           text: $model.instruction, size: Theme.FontSize.md, focus: model.focus)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).strokeBorder(Theme.ring) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func result(_ answer: ClipPanelModel.Answer) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                caption(answer.work == .translate ? UIStrings.text("Translation", "译文") : UIStrings.text("Result", "结果"))
                Spacer()
                if answer.state == .running { ProgressView().controlSize(.small) }
            }
            if !answer.text.isEmpty {
                ScrollView {
                    Text(answer.text).font(.system(size: Theme.FontSize.md)).lineSpacing(3).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
            } else if answer.state == .running {
                Text(answer.work == .translate ? UIStrings.text("Translating…", "正在翻译…") : UIStrings.text("Writing…", "正在生成…"))
                    .font(.system(size: Theme.FontSize.md)).foregroundStyle(Theme.mutedForeground)
            }
            if case .failed(let reason) = answer.state {
                Text(reason).font(.system(size: Theme.FontSize.base)).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
            }
            if model.draft != nil { ClipPanelDraft(model: model) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).strokeBorder(Theme.border) }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: Theme.FontSize.sm, weight: .medium)).foregroundStyle(Theme.mutedForeground)
    }

    @ViewBuilder private var keys: some View {
        if let notice = model.notice { Text(notice.text).font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.successText) }
        Spacer(minLength: 0)
        if model.draft != nil {
            ClipPanelKeyButton(keys: "esc", title: UIStrings.text("Cancel", "取消"), action: model.closeDraft)
            ClipPanelKeyButton(keys: "⏎", title: UIStrings.text("Save", "保存"), action: model.commitDraft)
        } else if model.page == .instruct {
            ClipPanelKeyButton(keys: "esc", title: UIStrings.text("Back", "返回"), action: model.leavePage)
            ClipPanelKeyButton(keys: "⏎", title: UIStrings.text("Send", "发送")) { model.perform(.accept) }
        } else if let answer = model.answer {
            switch answer.state {
            case .running: ClipPanelKeyButton(keys: "esc", title: UIStrings.text("Stop", "停止"), action: model.leavePage)
            case .failed: ClipPanelKeyButton(keys: "⏎", title: UIStrings.Popover.retry, action: model.retry)
            case .done:
                ClipPanelKeyButton(keys: "⇧⌘S", title: UIStrings.text("Save as new", "另存为新条目")) { model.perform(.saveAsNew) }
                if model.canReplace(answer) { ClipPanelKeyButton(keys: "⌘⏎", title: UIStrings.text("Replace", "替换原文")) { model.perform(.acceptReplacing) } }
                ClipPanelKeyButton(keys: "⏎", title: model.returnVerb) { model.perform(.accept) }
            }
        }
    }
}

struct ClipPanelOff: View {
    let turnOn: () -> Void
    let close: () -> Void
    let conflict: () -> String?
    // WHY: The page stays built while the panel is hidden. This changes with every opening, so another app started since is noticed.
    let opening: Int
    @ViewState private var warning: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                IconAction(UIStrings.Popover.close, "xmark", action: close)
            }
            .padding(8)
            Spacer(minLength: 0)
            Image(systemName: "list.clipboard").font(.system(size: 34, weight: .light)).foregroundStyle(Theme.accentForeground).padding(.bottom, 14)
            Text(UIStrings.text("Find anything you copied", "找回复制过的每一条")).font(.system(size: Theme.FontSize.xl, weight: .semibold)).padding(.bottom, 20)
            VStack(alignment: .leading, spacing: 14) {
                point("doc.on.doc", UIStrings.text("Glossa keeps the text, images and files you copy for 30 days. You can change that in Settings.",
                                                   "Glossa 会保存你复制的文字、图片和文件，默认 30 天，可在设置里调整。"))
                point("lock", UIStrings.text("Everything stays on this Mac, encrypted. Text goes to an engine only when you ask.",
                                             "内容加密保存在这台 Mac 上。只有你主动使用翻译或 AI 时，文字才会发给引擎。"))
                point("key", UIStrings.text("What password managers mark as secret is never recorded.", "密码管理器标记为机密的内容不会被记录。"))
            }
            .padding(.horizontal, 52)
            Button(action: turnOn) {
                HStack(spacing: 8) {
                    Text(UIStrings.text("Turn on clipboard history", "开启剪贴板历史"))
                    Text(verbatim: "⏎").opacity(0.7)
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .padding(.top, 26)
            if let warning { ShortcutWarning(text: warning).padding(.horizontal, 52).padding(.top, 16) }
            Spacer(minLength: 0)
            Spacer(minLength: 0)
        }
        .onChange(of: opening, initial: true) { warning = conflict() }
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).font(.system(size: Theme.FontSize.base, weight: .medium)).foregroundStyle(Theme.mutedForeground).frame(width: 18)
            Text(text).font(.system(size: Theme.FontSize.base)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        }
    }
}
