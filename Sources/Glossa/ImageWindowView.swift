import GlossaCore
import SwiftUI

/// A single document backs selection and comparison. Changing the layout never restarts OCR.
struct ImageWindowView: View {
    let translation: ImageTranslation
    let actions: PopoverActions
    @ViewState private var slowRead = false
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        VStack(spacing: 0) {
            if translation.selectingText {
                textCapture
            } else {
                comparison
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.background)
        .foregroundStyle(Theme.foreground)
        .tint(Theme.link)
        .overlay(alignment: .bottomTrailing) { selectionResult }
        .task { translation.startIfNeeded() }
        .task(id: translation.phase == .reading) {
            slowRead = false
            guard translation.phase == .reading else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            slowRead = translation.phase == .reading
        }
    }

    @ViewBuilder
    private var comparison: some View {
        HStack(spacing: 10) {
            LanguageMenus(source: translation.pickedSource, detected: translation.detectedSource,
                          target: translation.target, recents: translation.recentTargets,
                          pickSource: translation.pickSource, pickTarget: translation.pickTarget)
                .layoutPriority(1)
            Divider().frame(height: 16)
            EngineMenu(active: translation.requestedEngine, choices: engineChips, preferred: translation.controller.defaultEngine,
                       choose: translation.pickEngine, makeDefault: translation.controller.makeDefault,
                       settings: actions.openEngineSettings)
            Spacer(minLength: 0)
            copyNotice
        }
        .padding(.horizontal, 18)
        .frame(minHeight: 44)
        Divider().overlay(Theme.border)
        HStack(spacing: 16) {
            paneActions(.original)
            paneActions(.translated)
        }
        .padding(.horizontal, 18)
        .frame(height: 47)
        Group {
            if translation.viewMode == .text, !translation.blocks.isEmpty {
                ImageTranscript(document: translation)
            } else {
                SideBySideImages(translation: translation)
                    .overlay {
                        if translation.blocks.isEmpty, translation.viewMode != .translated {
                            HStack(spacing: 12) {
                                Color.clear
                                readingPane
                            }
                            .padding(.horizontal, 2)
                            .padding(.top, 2)
                            .padding(.bottom, 8)
                        }
                    }
            }
        }
        .padding(.horizontal, 14)
        HStack(spacing: 10) {
            status
            Spacer(minLength: 0)
            selectionActions
        }
        .frame(minHeight: 32)
        .padding(.horizontal, 18)
        .padding(.bottom, 9)
    }

    private var textCapture: some View {
        VStack(spacing: 0) {
            Group {
                if translation.viewMode == .text, !translation.blocks.isEmpty {
                    ImageTranscript(document: translation)
                } else {
                    SideBySideImages(translation: translation)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)
            HStack(spacing: 10) {
                if translation.phase == .selectable {
                    pickHint
                    Spacer(minLength: 4)
                    let action = translation.selection == nil ? UIStrings.Image.translateAll : UIStrings.Image.translateSelection
                    let engine = UIStrings.Engines.name(translation.requestedEngine)
                    Button {
                        if translation.selection != nil { translation.translateSelection() }
                        else { translation.translateAll() }
                    } label: {
                        ViewThatFits(in: .horizontal) {
                            Text(action + " · " + engine).fixedSize()
                            Text(action).fixedSize()
                        }
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(translation.selection?.text.allSatisfy(\.isWhitespace) == true)
                    .help(action + " · " + engine)
                    .accessibilityLabel(action + " · " + engine)
                    let title = translation.selection.map { UIStrings.Image.copySelection($0.text.count) } ?? UIStrings.Image.copyAll
                    CopyButton(title: title, text: translation.textToCopy, prominent: true,
                               confirmation: translation.selectionFeedback)
                        // The model clears feedback synchronously when the selection changes.
                        // A copy in the same input event belongs to the new button.
                        .id(translation.selection?.text)
                        .fixedSize()
                } else {
                    recognitionStatus
                }
            }
            .font(.system(size: Theme.FontSize.base, weight: .medium))
            .foregroundStyle(Theme.mutedForeground)
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
            .frame(minHeight: 52)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var pickHint: some View {
        if translation.copyState != nil || translation.pasteUnavailable {
            copyNotice
        } else if let selection = translation.selection {
            HStack(spacing: 8) {
                Label {
                    Text(verbatim: selection.text).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(Theme.foreground)
                } icon: { Image(systemName: "text.cursor") }
                .layoutPriority(1)
                .help(selection.text)
                ViewThatFits(in: .horizontal) {
                    Text(translation.controller.displayed.isVisible
                         ? UIStrings.text("Esc Close translation", "Esc 关闭译文")
                         : UIStrings.text("↩ Copy & close", "↩ 复制并关闭"))
                        .font(.system(size: Theme.FontSize.sm)).fixedSize()
                    EmptyView()
                }
            }
        } else {
            let canvas = translation.viewMode != .text
            Label(canvas ? UIStrings.text("Click a word or drag · ⌘C to copy", "点按选词，拖动选段，⌘C 复制")
                         : UIStrings.text("Drag across lines · ⌘C to copy", "拖选多行，⌘C 复制"),
                  systemImage: canvas ? "text.viewfinder" : "text.cursor")
                .lineLimit(1)
                .help(canvas ? UIStrings.text("Double-click to select consecutive Chinese characters up to punctuation, a space, or a line break.",
                                              "双击连续选中汉字，遇到标点、空格或换行停止。")
                             : UIStrings.text("Drag to select across lines.", "拖动可跨行选择。"))
        }
    }

    @ViewBuilder
    private var recognitionStatus: some View {
        switch translation.phase {
        case .reading:
            ProgressView().controlSize(.small)
            if translation.viewMode == .compare {
                Text(slowRead
                     ? UIStrings.text("Still reading. Click or drag now, and it’ll select once ready.", "还在识别。现在就能点词或拖选，识别完会自动选中。")
                     : UIStrings.text("Reading text… You can click a word or drag now.", "正在识别文字，你可以先点词或拖选。"))
            } else {
                Text(UIStrings.Image.analyzing)
            }
        case .problem, .noText:
            let empty = translation.phase == .noText
            Label(empty ? UIStrings.Image.noTextHint : UIStrings.Image.readFailed,
                  systemImage: empty ? "text.magnifyingglass" : "exclamationmark.triangle")
                .foregroundStyle(empty ? Theme.mutedForeground : Theme.dangerText)
            Spacer(minLength: 4)
            if !empty {
                Button(UIStrings.Popover.retry) { translation.retry() }.buttonStyle(SecondaryButtonStyle())
            }
            Button(UIStrings.text("Capture Again", "重新截图")) { actions.openImage(.screen(.selectText)) }
                .buttonStyle(PrimaryButtonStyle())
        case .paused:
            Button(UIStrings.text("Resume Recognition", "继续识别")) { translation.resume() }.buttonStyle(PrimaryButtonStyle())
        default: EmptyView()
        }
    }

    private var selectionActions: some View {
        HStack(spacing: 8) {
            if let selection = translation.selection {
                if selection.side == .original {
                    Button(UIStrings.Image.translateSelection) { translation.translateSelection() }
                        .buttonStyle(SecondaryButtonStyle())
                        .fixedSize()
                        .disabled(selection.text.allSatisfy(\.isWhitespace))
                }
                CopyButton(title: UIStrings.Image.copySelection(selection.text.count), text: selection.text,
                           prominent: true, confirmation: translation.selectionFeedback)
                    .fixedSize()
            } else if translation.phase == .done, translation.draft == nil {
                Text(UIStrings.text("Double-click a word or drag to select · ⌘C to copy", "双击选词，拖动选段，⌘C 复制"))
                    .font(.system(size: Theme.FontSize.sm))
                    .foregroundStyle(Theme.mutedForeground)
                    .lineLimit(1)
            }
        }
        .animation(reducedMotion ? nil : Theme.Motion.feedback, value: translation.selection?.side)
    }

    private var readingPane: some View {
        VStack(spacing: 11) {
            Group {
                switch translation.phase {
                case .reading:
                    ProgressView().controlSize(.small)
                    Text(slowRead ? UIStrings.Image.starting : UIStrings.Image.analyzing)
                        .contentTransition(reducedMotion ? .identity : .opacity)
                        .animation(reducedMotion ? nil : Theme.Motion.touch, value: slowRead)
                case .noText:
                    Image(systemName: "text.viewfinder").font(.system(size: Theme.FontSize.xl))
                    Text(UIStrings.text("No text found in this area", "这块区域里没找到文字"))
                    Button(UIStrings.Menu.translateImage) { actions.openImage(.screen(.translate)) }
                        .buttonStyle(PrimaryButtonStyle())
                case .problem:
                    Image(systemName: "photo.badge.exclamationmark").font(.system(size: Theme.FontSize.xl))
                    Text(UIStrings.text("Couldn’t read the image", "没能识别出图里的文字"))
                    Button(UIStrings.Popover.retry) { translation.retry() }.buttonStyle(PrimaryButtonStyle())
                case .paused:
                    Button(UIStrings.Image.resume) { translation.resume() }.buttonStyle(PrimaryButtonStyle())
                default: EmptyView()
                }
            }
        }
        .multilineTextAlignment(.center)
        .font(.system(size: Theme.FontSize.base, weight: .medium))
        .foregroundStyle(Theme.mutedForeground)
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.lg))
    }

    private func paneActions(_ side: ImageTranslation.ImageSide) -> some View {
        let original = side == .original
        let partial = translation.pendingCount > 0 || translation.failedCount > 0
        let contents = original ? translation.originalText : translation.translatedText
        let copy = original ? UIStrings.Popover.copyOriginal : partial ? UIStrings.Image.copyAvailable : UIStrings.Popover.copyTranslation
        let imageTitle = original ? UIStrings.text("Copy Image", "复制原图") : UIStrings.text("Copy Translation Image", "复制译图")
        let copying = translation.copyState == .writing(side)
        return HStack(spacing: 6) {
            Text(original ? UIStrings.Popover.original : UIStrings.Popover.translation)
                .font(.system(size: Theme.FontSize.base, weight: .semibold))
                .lineLimit(1)
            if !original, translation.viewMode != .text {
                IconAction(UIStrings.Image.showOriginal, translation.showsOriginal ? "eye.fill" : "eye",
                           selected: translation.showsOriginal) {
                    translation.showsOriginal.toggle()
                }
                .disabled(translation.rendered == nil)
            }
            Spacer(minLength: 0)
            CopyButton(title: copy, text: contents, shortTitle: UIStrings.text("Text", copy))
                .fixedSize()
            Button { translation.copyImage(side) } label: {
                Label(UIStrings.text("Image", imageTitle), systemImage: copying ? "clock" : "photo.on.rectangle")
                    .labelStyle(.titleAndIcon)
                    .font(.system(size: Theme.FontSize.sm, weight: .medium))
                    .padding(.horizontal, 5)
                    .frame(height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ToolButtonStyle())
            .fixedSize()
            .disabled(copying || (!original && !translation.canSave))
            .help(imageTitle)
            .accessibilityLabel(imageTitle)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var copyNotice: some View {
        Group {
            switch translation.copyState {
            case .writing:
                Label(UIStrings.text("Copying…", "正在复制…"), systemImage: "doc.on.doc")
            case .copied(let side):
                Label(side == .original ? UIStrings.text("Image copied", "原图已复制") : UIStrings.text("Translation copied", "译图已复制"),
                      systemImage: "checkmark.circle.fill").foregroundStyle(Theme.successText)
            case .newerCopy:
                Label(UIStrings.text("Kept newer copy", "已保留最新复制的内容"), systemImage: "clipboard")
            case .failed(let side):
                Button(UIStrings.text("Copy failed · Try Again", "复制失败，点此重试")) { translation.copyImage(side) }
                    .buttonStyle(.borderless).foregroundStyle(Theme.dangerText)
            case nil where translation.pasteUnavailable:
                Label(UIStrings.Image.clipboardEmpty, systemImage: "clipboard")
                    .foregroundStyle(Theme.warningText)
                    .help(UIStrings.Image.clipboardEmpty)
            case nil:
                Text(verbatim: "\(translation.image.width) × \(translation.image.height) px").monospacedDigit()
            }
        }
        .font(.system(size: Theme.FontSize.sm, weight: .medium))
        .foregroundStyle(Theme.mutedForeground)
        .lineLimit(1)
        .animation(reducedMotion ? nil : Theme.Motion.feedback, value: translation.copyState)
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                switch translation.phase {
                case .reading:
                    if translation.viewMode == .translated {
                        ProgressView().controlSize(.small)
                        Text(slowRead ? UIStrings.Image.starting : UIStrings.Image.analyzing)
                    } else {
                        Label(UIStrings.text("The original is ready to copy.", "可直接复制原图。"), systemImage: "photo.on.rectangle")
                    }
                case .selectable: EmptyView()
                case .translating:
                    ProgressView().controlSize(.small)
                    Text(UIStrings.Image.translatingBlocks(done: translation.blocks.count - translation.pendingCount, of: translation.blocks.count))
                        .monospacedDigit()
                        .contentTransition(reducedMotion ? .identity : .numericText())
                        .animation(reducedMotion ? nil : Theme.Motion.touch, value: translation.pendingCount)
                case .done where translation.painting:
                    ProgressView().controlSize(.small)
                    Text(UIStrings.Image.finishing)
                case .done where translation.rendered == nil:
                    Label(UIStrings.Image.paintFailed, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.warningText)
                case .done:
                    Label(UIStrings.Image.translatedBlocks(translation.blocks.count), systemImage: "checkmark.circle")
                        .foregroundStyle(Theme.successText)
                case .noText:
                    Label(UIStrings.Image.noTextHint, systemImage: "text.magnifyingglass")
                    if translation.viewMode == .translated {
                        Button(UIStrings.Menu.translateImage) { actions.openImage(.screen(.translate)) }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                case .paused:
                    if !translation.blocks.isEmpty || translation.viewMode == .translated {
                        Button(UIStrings.Image.resume) { translation.resume() }
                    } else {
                        Text(UIStrings.text("Paused when the window closed.", "窗口关闭时已暂停。"))
                    }
                case .problem(let problem):
                    let prefix = translation.failedCount > 0 ? UIStrings.Image.failed(translation.failedCount, of: translation.blocks.count) + " " : ""
                    Label(prefix + problem.message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.dangerText)
                        .fixedSize(horizontal: false, vertical: true)
                    if problem.remedy != .retry {
                        Button(problem.remedyTitle) { perform(problem.remedy) }
                            .buttonStyle(SecondaryButtonStyle()).fixedSize()
                    }
                    if !translation.blocks.isEmpty || translation.viewMode == .translated {
                        Button(translation.failedCount > 0 ? UIStrings.Image.retryFailed : UIStrings.Popover.retry) {
                            translation.retry()
                        }.buttonStyle(PrimaryButtonStyle()).fixedSize()
                    }
                }
            }
            if let note = translation.fallbackNote {
                Label(note, systemImage: "arrow.uturn.backward.circle")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: Theme.FontSize.sm))
        .foregroundStyle(Theme.mutedForeground)
        .frame(minHeight: 22)
    }

    @ViewBuilder
    private var selectionResult: some View {
        if translation.controller.displayed.isVisible {
            ImageSelectionResult(document: translation, actions: actions)
                .transition(Theme.Motion.reveal(reducedMotion: reducedMotion))
        }
    }

    private var engineChips: [EngineKind] {
        var engines = translation.readyEngines
        if !engines.contains(translation.requestedEngine) { engines.insert(translation.requestedEngine, at: 0) }
        return engines
    }

    private func perform(_ remedy: PopoverProblem.Remedy) {
        switch remedy {
        case .openPermissionSettings(let permission): actions.openPermissionSettings(permission)
        case .openLanguagePackOnboarding(let pair): actions.openLanguagePackOnboarding(pair)
        case .openEngineSettings: actions.openEngineSettings()
        case .retryImage(let request): actions.openImage(request)
        case .retry: translation.retry()
        }
    }
}

/// The translation belongs beside the selection. On a small screen, narrow
/// the card before covering the word, and scroll inside it for long results.
struct ImageResultPlacement {
    let left: Bool
    let top: Bool
    let width: CGFloat

    @MainActor init(canvas: CGSize, selection: CGRect?) {
        let limit = min(PopoverView.width, max(1, canvas.width - 32))
        guard let selection, !selection.isEmpty else {
            left = false
            top = false
            width = limit
            return
        }
        left = selection.midX > canvas.width / 2
        top = selection.midY > canvas.height / 2
        let room = left ? selection.minX : canvas.width - selection.maxX
        width = selection.width >= canvas.width / 2 ? limit : min(limit, max(320, floor(room - 28)))
    }
}

private struct ImageSelectionResult: View {
    let document: ImageTranslation
    let actions: PopoverActions
    @ViewState private var height: CGFloat = 210

    var body: some View {
        GeometryReader { geometry in
            let reserved: CGFloat = document.selectingText ? 52 : 40
            let canvas = CGSize(width: geometry.size.width, height: max(1, geometry.size.height - reserved))
            let frame = document.viewMode == .text ? nil : document.selectionFrame()
            let placement = ImageResultPlacement(canvas: canvas, selection: frame)
            ScrollView {
                // Reserve two action rows, the source preview and the copy
                // footer. Text scrolls independently at the minimum window size.
                PopoverView(controller: document.controller, actions: actions, width: placement.width,
                            maximumTranslationHeight: min(140, max(44, canvas.height - 256)))
                    .fixedSize(horizontal: true, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: placement.width, height: min(height, max(1, canvas.height - 32)))
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous))
            .shadow(color: Theme.shadowTint.opacity(0.18), radius: 12, y: 4)
            .padding(16)
            .frame(width: canvas.width, height: canvas.height,
                   alignment: Alignment(horizontal: placement.left ? .leading : .trailing,
                                        vertical: placement.top ? .top : .bottom))
        }
    }
}
