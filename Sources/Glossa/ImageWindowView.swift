import GlossaCore
import SwiftUI

private enum PendingImageSwitch {
    case engine(EngineKind)
    case model(String)
    case vision
}

// WHY: Switching layouts must not restart OCR.
struct ImageWindowView: View {
    let translation: ImageTranslation
    let actions: PopoverActions
    @ViewState private var slowRead = false
    @ViewState private var pendingSwitch: PendingImageSwitch?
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
            Spacer(minLength: 0)
            copyNotice
        }
        .padding(.horizontal, 18)
        .frame(minHeight: 42)
        Divider().overlay(Theme.border)
        imageEngineBar
        Divider().overlay(Theme.border)
        HStack(spacing: 16) {
            paneActions(.original)
            paneActions(.translated)
        }
        .padding(.horizontal, 18)
        .frame(height: 47)
        SpeechNotice(controller: translation)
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
            if translation.phase == .done {
                ImageRetranslateButton(document: translation, paragraph: nil)
            }
            Spacer(minLength: 0)
            selectionActions
        }
        .frame(minHeight: 32)
        .padding(.horizontal, 18)
        .padding(.bottom, 9)
    }

    private var textCapture: some View {
        VStack(spacing: 0) {
            SpeechNotice(controller: translation)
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
                    SpeechButton(controller: translation, side: .original)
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
                    .disabled(translation.draft != nil || translation.selection?.text.allSatisfy(\.isWhitespace) == true)
                    .help(action + " · " + engine)
                    .accessibilityLabel(action + " · " + engine)
                    let title = translation.selection.map { UIStrings.Image.copySelection($0.text.count) } ?? UIStrings.Image.copyAll
                    CopyButton(title: title, text: translation.textToCopy, prominent: true,
                               confirmation: translation.selectionFeedback)
                        // WHY: A copy in the same event as a selection change belongs to the new selection.
                        .id(translation.selection?.text)
                        .fixedSize()
                        .disabled(translation.draft != nil)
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
        if translation.draft != nil {
            Text(translation.viewMode == .text
                 ? UIStrings.text("Edits stay on this Mac · ⌘↩ Save", "校正只保留在本机 · ⌘↩ 保存")
                 : UIStrings.text("Return to Text to finish editing.", "请回到「文字」完成校正。"))
        } else if translation.copyState != nil || translation.pasteUnavailable {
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
            Label(canvas ? UIStrings.text("Click or drag · ↩ Copy all & close", "点按或拖选 · ↩ 复制全部并关闭")
                         : UIStrings.text("Drag to select · Click a pencil to correct text", "拖选文字，点铅笔校正识别结果"),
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
                let hint = UIStrings.text("Double-click a word or drag to select · ⌘C to copy", "双击选词，拖动选段，⌘C 复制")
                ViewThatFits(in: .horizontal) {
                    Text(hint).fixedSize()
                    Text(UIStrings.Popover.selectionHint).fixedSize()
                    Text("⌘C")
                }
                .font(.system(size: Theme.FontSize.sm))
                .foregroundStyle(Theme.mutedForeground)
                .help(hint)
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
        let symbol = copying ? "clock" : "photo.on.rectangle"
        return HStack(spacing: original ? 6 : 4) {
            Text(original ? UIStrings.Popover.original : UIStrings.Popover.translation)
                .font(.system(size: Theme.FontSize.base, weight: .semibold))
                .fixedSize()
            if !original, translation.viewMode != .text {
                IconAction(UIStrings.Image.showOriginal, translation.showsOriginal ? "eye.fill" : "eye",
                           selected: translation.showsOriginal) {
                    translation.showsOriginal.toggle()
                }
                .disabled(translation.rendered == nil)
            }
            if !original {
                TranslationSizeControl(document: translation)
                    .layoutPriority(1)
            }
            Spacer(minLength: 0)
            SpeechButton(controller: translation, side: original ? .original : .translation)
            CopyButton(title: copy, text: contents, shortTitle: UIStrings.text("Text", copy),
                       confirmation: !original && translation.selection == nil ? translation.selectionFeedback : nil)
                .fixedSize()
            Button { translation.copyImage(side) } label: {
                ViewThatFits(in: .horizontal) {
                    Label(UIStrings.text("Image", imageTitle), systemImage: symbol)
                        .labelStyle(.titleAndIcon)
                        .padding(.horizontal, 5)
                        .fixedSize()
                    Image(systemName: symbol).frame(width: 28)
                }
                .font(.system(size: Theme.FontSize.sm, weight: .medium))
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(ToolButtonStyle())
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
                    if translation.isRunningVision {
                        Text(UIStrings.Image.visionReading(UIStrings.Engines.name(translation.requestedEngine)))
                    } else {
                        Text(UIStrings.Image.translatingBlocks(done: translation.blocks.count - translation.pendingCount, of: translation.blocks.count))
                            .monospacedDigit()
                            .contentTransition(reducedMotion ? .identity : .numericText())
                            .animation(reducedMotion ? nil : Theme.Motion.touch, value: translation.pendingCount)
                    }
                case .done where translation.painting && translation.rendered == nil:
                    ProgressView().controlSize(.small)
                    Text(UIStrings.Image.finishing)
                case .done where translation.rendered == nil:
                    Label(UIStrings.Image.paintFailed, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.warningText)
                case .done:
                    if let sizeNotice {
                        readInText(sizeNotice)
                    } else {
                        Label(UIStrings.Image.translatedBlocks(translation.blocks.count), systemImage: "checkmark.circle")
                            .foregroundStyle(Theme.successText)
                    }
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
            if case .problem = translation.phase, let sizeNotice {
                readInText(sizeNotice)
            }
            if let note = translation.fallbackNote {
                Label(note, systemImage: "arrow.uturn.backward.circle")
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = translation.visionFallbackNote {
                Label(note, systemImage: "eye.slash")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: Theme.FontSize.sm))
        .foregroundStyle(Theme.mutedForeground)
        .frame(minHeight: 22)
    }

    private var sizeNotice: String? {
        guard translation.viewMode != .text else { return nil }
        let painted = translation.placedTexts.filter { $0.preservedLines.isEmpty }
        if painted.contains(where: { $0.placement.overflows }) {
            return UIStrings.text("Text clipped · Read in Text", "译图显示不全，查看全文")
        }
        if painted.contains(where: { $0.placement.limited }) {
            return UIStrings.text("Size limited · Read in Text", "字号受限，查看全文")
        }
        return nil
    }

    private func readInText(_ title: String) -> some View {
        Button { translation.setViewMode(.text) } label: {
            Label(title, systemImage: "text.alignleft")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Theme.link)
    }

    private var imageEngineBar: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(EngineKind.allCases, id: \.self) { engine in
                    let ready = translation.readyEngines.contains(engine)
                    let base = UIStrings.Engines.chipTitle(engine, isDefault: engine == translation.controller.defaultEngine)
                    let title = ready ? base : "\(base) · \(UIStrings.Image.needsSetup)"
                    Button {
                        if ready { requestSwitch(.engine(engine)) }
                        else { actions.openEngineSettings(engine) }
                    } label: {
                        if engine == translation.requestedEngine { Label(title, systemImage: "checkmark") } else { Text(title) }
                    }
                }
                Divider()
                Button(UIStrings.Onboarding.engineSettings) { actions.openEngineSettings(translation.requestedEngine) }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: translation.requestedEngine == .apple ? "laptopcomputer" : "globe")
                    Text(UIStrings.Engines.name(translation.requestedEngine))
                }
                .font(.system(size: Theme.FontSize.sm, weight: .medium))
                .foregroundStyle(Theme.accentForeground)
                .padding(.horizontal, 4)
                .frame(height: 26)
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .tint(Theme.link)
            .fixedSize()
            .disabled(!translation.canSwitchTranslationSettings)
            .help(UIStrings.Image.switchEngine)

            if translation.showModelSwitcher {
                Divider().frame(height: 14)
                Menu {
                    ForEach(translation.quickModelPresets, id: \.id) { preset in
                        let title = modelMenuTitle(preset)
                        let selected = preset.id.caseInsensitiveCompare(translation.effectiveModelId) == .orderedSame
                            || (preset.id.isEmpty && translation.effectiveModelId.isEmpty)
                        Button { requestSwitch(.model(preset.id)) } label: {
                            if selected { Label(title, systemImage: "checkmark") } else { Text(title) }
                        }
                    }
                    if !translation.effectiveModelId.isEmpty,
                       !translation.quickModelPresets.contains(where: { $0.id.caseInsensitiveCompare(translation.effectiveModelId) == .orderedSame }) {
                        Button { requestSwitch(.model(translation.effectiveModelId)) } label: {
                            Label(translation.effectiveModelId, systemImage: "checkmark")
                        }
                    }
                    Divider()
                    Button(UIStrings.Image.moreModels) { actions.openEngineSettings(translation.requestedEngine) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "cpu")
                        Text(translation.activeModelLabel)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .font(.system(size: Theme.FontSize.sm, weight: .medium))
                    .foregroundStyle(Theme.foreground)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: 220, alignment: .leading)
                    .frame(height: 26)
                    .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.visible)
                .fixedSize()
                .disabled(!translation.canSwitchTranslationSettings)
                .help(UIStrings.Image.switchModel)
            }

            if translation.canMakeActiveDefault {
                Button(UIStrings.Popover.makeDefault) { translation.makeActiveDefault() }
                    .font(.system(size: Theme.FontSize.xs, weight: .medium))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .buttonStyle(ToolButtonStyle())
                    .fixedSize()
            }

            Spacer(minLength: 0)

            if translation.supportsVisionForActiveEngine {
                Button { requestSwitch(.vision) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: translation.useVisionForAiEngines ? "eye.fill" : "eye.slash")
                        Text(UIStrings.Image.visionAssist)
                    }
                    .font(.system(size: Theme.FontSize.sm, weight: .medium))
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .contentShape(Rectangle())
                }
                .buttonStyle(ToolButtonStyle(selected: translation.useVisionForAiEngines))
                .fixedSize()
                .disabled(!translation.canSwitchTranslationSettings)
                .help(UIStrings.Image.visionAssistTooltip)
                .accessibilityLabel(UIStrings.Image.visionAssist)
                .accessibilityAddTraits(translation.useVisionForAiEngines ? .isSelected : [])
            }
        }
        .padding(.horizontal, 18)
        .frame(minHeight: 36)
        .background(Theme.card.opacity(0.6))
        .confirmationDialog(
            UIStrings.text("Replace your edited translation?", "要覆盖手动修改的译文吗？"),
            isPresented: Binding(
                get: { pendingSwitch != nil },
                set: { if !$0 { pendingSwitch = nil } }
            ),
            titleVisibility: .visible
        ) {
            if translation.editedTranslations.count < translation.blocks.count {
                Button(UIStrings.text("Keep My Edits and Retranslate the Rest", "保留手动修改，只重译其他段落")) {
                    applyPendingSwitch(replacingEdits: false)
                }
            }
            Button(UIStrings.text("Replace and Retranslate", "覆盖并重新翻译"), role: .destructive) {
                applyPendingSwitch(replacingEdits: true)
            }
            Button(UIStrings.Popover.cancel, role: .cancel) { pendingSwitch = nil }
        }
    }

    private func requestSwitch(_ target: PendingImageSwitch) {
        guard translation.canSwitchTranslationSettings else { return }
        if !translation.editedTranslations.isEmpty {
            pendingSwitch = target
        } else {
            applySwitch(target, replacingEdits: true)
        }
    }

    private func applyPendingSwitch(replacingEdits: Bool) {
        guard let target = pendingSwitch else { return }
        pendingSwitch = nil
        applySwitch(target, replacingEdits: replacingEdits)
    }

    private func applySwitch(_ target: PendingImageSwitch, replacingEdits: Bool) {
        switch target {
        case .engine(let engine): translation.pickEngine(engine, replacingEdits: replacingEdits)
        case .model(let model): translation.pickModel(model, replacingEdits: replacingEdits)
        case .vision: translation.toggleVisionAssist(replacingEdits: replacingEdits)
        }
    }

    private func modelMenuTitle(_ preset: ModelPreset) -> String {
        if preset.id.isEmpty { return UIStrings.Settings.modelAutoFastest }
        let isSavedDefault = preset.id.caseInsensitiveCompare(translation.savedModelIdForRequestedEngine) == .orderedSame
        let tier: String
        switch preset.tier {
        case "fastest": tier = isSavedDefault ? UIStrings.Settings.modelTierFastestDefault : UIStrings.Settings.modelTierFastest
        case "balanced": tier = UIStrings.Settings.modelTierBalanced
        case "accurate": tier = UIStrings.Settings.modelTierAccurate
        case "lightweight": tier = UIStrings.Settings.modelTierLightweight
        default: tier = ""
        }
        let base = tier.isEmpty ? preset.name : "\(preset.name) · \(tier)"
        return isSavedDefault && preset.tier != "fastest" ? "\(base) · \(UIStrings.Image.defaultBadge)" : base
    }

    @ViewBuilder
    private var selectionResult: some View {
        if translation.controller.displayed.isVisible {
            ImageSelectionResult(document: translation, actions: actions)
                .transition(Theme.Motion.reveal(reducedMotion: reducedMotion))
        }
    }

    private func perform(_ remedy: PopoverProblem.Remedy) {
        switch remedy {
        case .openPermissionSettings(let permission): actions.openPermissionSettings(permission)
        case .openLanguagePackOnboarding(let pair): actions.openLanguagePackOnboarding(pair)
        case .openEngineSettings: actions.openEngineSettings(translation.requestedEngine)
        case .retryImage(let request): actions.openImage(request)
        case .retry: translation.retry()
        }
    }
}

private struct TranslationSizeControl: View {
    let document: ImageTranslation
    private var size: ImageTextSize { document.textSize }
    private var title: String { UIStrings.text("Translation text size", "译文字号") }
    private var value: String { size == .automatic ? UIStrings.text("Auto", "自动") : "\(size.percent)%" }
    private var reset: String { UIStrings.text("Fit translation automatically", "自动适配译文字号") }
    private var smaller: String { UIStrings.text("Smaller translation text", "缩小译文字号") }
    private var larger: String { UIStrings.text("Larger translation text", "放大译文字号") }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                step(-10, label: smaller)
                Button { document.setTextSize(.automatic) } label: {
                    Text(value).monospacedDigit().frame(width: 44, height: 28)
                }
                .buttonStyle(ToolButtonStyle(selected: size == .automatic, drawsSelection: false))
                .help(reset)
                .accessibilityLabel(reset)
                .accessibilityValue(value)
                .accessibilityAddTraits(size == .automatic ? .isSelected : [])
                step(10, label: larger)
            }
            .font(.system(size: Theme.FontSize.sm, weight: .semibold))
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.lg))
            .overlay { RoundedRectangle(cornerRadius: Theme.Radius.lg).strokeBorder(Theme.border) }
            .fixedSize()
            .accessibilityElement(children: .contain)
            .accessibilityLabel(title)

            Menu {
                Text("\(title) · \(value)")
                Button(larger) { change(10) }.disabled(size.percent == ImageTextSize.range.upperBound)
                Button(smaller) { change(-10) }.disabled(size.percent == ImageTextSize.range.lowerBound)
                Divider()
                Button(reset) { document.setTextSize(.automatic) }
            } label: {
                Image(systemName: "textformat.size").frame(width: 28, height: 28)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("\(title) · \(value)")
            .accessibilityLabel(title)
            .accessibilityValue(value)
        }
        .disabled(!document.canResizeText)
    }

    private func step(_ amount: Int, label: String) -> some View {
        Button { change(amount) } label: {
            Text(amount < 0 ? "A−" : "A+")
                .font(.system(size: amount < 0 ? Theme.FontSize.sm : Theme.FontSize.md, weight: .medium))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(ToolButtonStyle())
        .disabled(!ImageTextSize.range.contains(size.percent + amount))
        .help(label)
        .accessibilityLabel(label)
    }

    private func change(_ amount: Int) {
        document.setTextSize(ImageTextSize(percent: size.percent + amount))
    }
}

struct ImageRetranslateButton: View {
    let document: ImageTranslation
    let paragraph: Int?
    @ViewState private var confirming = false

    private var title: String {
        paragraph == nil ? UIStrings.text("Retranslate Image", "重新翻译整图") :
            UIStrings.text("Retranslate Paragraph", "重译此段")
    }

    var body: some View {
        let hint = title + " · " + UIStrings.Engines.name(document.requestedEngine)
        Group {
            if paragraph == nil {
                ViewThatFits(in: .horizontal) {
                    Button(action: translate) {
                        Label(title, systemImage: "arrow.clockwise")
                            .font(.system(size: Theme.FontSize.sm, weight: .medium))
                            .padding(.horizontal, 6).frame(height: 28)
                    }
                    .buttonStyle(ToolButtonStyle()).fixedSize().help(hint).accessibilityLabel(hint)
                    IconAction(hint, "arrow.clockwise", action: translate)
                }
            } else {
                IconAction(hint, "arrow.clockwise", action: translate)
            }
        }
        .disabled(!document.canRetranslate)
        .confirmationDialog(UIStrings.text("Replace your edited translation?", "要覆盖手动修改的译文吗？"),
                            isPresented: $confirming, titleVisibility: .visible) {
            if paragraph == nil && document.editedTranslations.count < document.blocks.count {
                Button(UIStrings.text("Keep My Edits and Retranslate the Rest", "保留手动修改，只重译其他段落")) {
                    document.retranslate(paragraph: nil)
                }
            }
            Button(UIStrings.text("Replace and Retranslate", "覆盖并重新翻译"), role: .destructive) {
                document.retranslate(paragraph: paragraph, replacingEdits: true)
            }
            Button(UIStrings.Popover.cancel, role: .cancel) {}
        }
    }

    private func translate() {
        if paragraph.map(document.editedTranslations.contains) ?? !document.editedTranslations.isEmpty {
            confirming = true
        } else {
            document.retranslate(paragraph: paragraph)
        }
    }
}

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
                // WHY: Allow space for both action rows, the preview and footer when the text scrolls.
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
