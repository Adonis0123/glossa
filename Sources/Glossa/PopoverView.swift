import AppKit
import GlossaCore
import SwiftUI

@MainActor
struct PopoverActions {
    var openPermissionSettings: (Permission) -> Void
    var openLanguagePackOnboarding: (LanguagePair) -> Void
    var openEngineSettings: (EngineKind) -> Void
    var openImage: (ImageRequest) -> Void = { _ in }
}

struct PopoverDragArea: View {
    var showsGrip = true
    var height: CGFloat = Theme.PopoverChrome.headerHeight
    var headerHovered = false
    @ViewState private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        Spacer(minLength: showsGrip ? 28 : 0)
            .frame(height: height)
            .overlay(alignment: .trailing) {
                if showsGrip {
                    VStack(spacing: 3) {
                        ForEach(0..<2, id: \.self) { _ in
                            HStack(spacing: 2.5) {
                                ForEach(0..<3, id: \.self) { _ in
                                    Circle().frame(width: 2.2, height: 2.2)
                                }
                            }
                        }
                    }
                    .foregroundStyle(Theme.PopoverChrome.primaryInk.opacity(hovering || headerHovered ? 0.52 : 0.20))
                    .frame(width: 24, height: 26)
                    .padding(.trailing, 4)
                    .animation(reducedMotion ? nil : Theme.Motion.touch, value: hovering || headerHovered)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(UIStrings.Popover.move)
                }
            }
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
            .allowsWindowActivationEvents()
            .pointerStyle(.grabIdle)
            .onHover { hovering = $0 }
            .help(UIStrings.Popover.move)
            .layoutPriority(-1)
    }
}

struct PopoverWindowControls: View {
    let controller: TranslationController
    var floating = true
    var height: CGFloat = Theme.PopoverChrome.headerHeight
    var headerHovered = false

    var body: some View {
        let buttonSize = Theme.PopoverChrome.headerControlSize
        if controller.displayed.source != nil || controller.draft != nil {
            ReadingSizeControl(size: Binding(get: { controller.textSize }, set: { controller.textSize = $0 }))
                .layoutPriority(-0.5)
        }
        if floating {
            PopoverDragArea(height: height, headerHovered: headerHovered)
            IconAction(controller.isPinned ? UIStrings.text("Unpin", "取消置顶") : UIStrings.text("Keep Open", "保持浮窗打开"),
                       controller.isPinned ? "pin.fill" : "pin", size: buttonSize, selected: controller.isPinned) {
                controller.isPinned.toggle()
            }
        } else {
            Spacer(minLength: 0)
        }
        IconAction(UIStrings.Popover.close, "xmark", size: buttonSize, action: controller.close)
    }
}

struct PopoverView: View {
    static let width: CGFloat = 420
    static let resizeCorner: CGFloat = 22
    static let footerInset = resizeCorner + 10

    let controller: TranslationController
    let actions: PopoverActions
    var width: CGFloat = PopoverView.width
    var maximumTranslationHeight: CGFloat = 140
    var size: PopoverSize?
    @ViewState private var resizeStart: CGSize?
    @ViewState private var selected = ""
    @ViewState private var selectedRange: NSRange?
    @ViewState private var selectedAnswer = ""
    @ViewState private var draftFit: CGFloat?
    @ViewState private var slowRequest: Int?
    @ViewState private var selectionGroup = ResultSelectionGroup()
    @ViewState private var compactHeaderHovered = false
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    private var model: PopoverModel { controller.displayed }
    // WHY: An editor inside a screenshot belongs to the selection card, never the floating panel.
    private var currentSize: PopoverSize? { size.map { controller.draft == nil ? $0 : .input } }
    private var panelWidth: CGFloat { currentSize?.panelWidth(for: model.source?.text ?? "") ?? width }
    private var compact: Bool { panelWidth < 375 }
    private var split: Bool { panelWidth >= PopoverSize.splitThreshold && (controller.draft != nil || model.source != nil) }
    private var paneHeight: CGFloat {
        guard let size = currentSize else { return maximumTranslationHeight }
        let limit = size.maximumHeight(width: panelWidth)
        if size.heightIsFixed || !split { return min(size.translationHeight, limit) }
        if model.isSingleTerm { return 120 }
        return min((model.source?.text.utf16.prefix(201).count ?? 0) > 200 ? 280 : 152, limit)
    }
    private var automaticScale: CGFloat {
        let height = split || currentSize?.heightIsFixed == true ? resultHeight : 0
        let fit = ReadingSize.automatic.popoverScale(width: panelWidth, height: height, for: controller)
        // WHY: Keep the last fit between keystrokes and while the next answer streams.
        if let draftFit, controller.draft?.isEmpty == false, controller.isEditing || model.phase != .done {
            return min(fit, draftFit)
        }
        return fit
    }
    private var resultHeight: CGFloat {
        if !split && (size == nil || controller.draft == nil) { return paneHeight }
        let note = model.unchangedTerm || model.commandMeaning != nil || model.preview != nil || model.fallbackNote != nil
        return note ? paneHeight - 52 : paneHeight
    }
    private var minimumResultHeight: CGFloat {
        if model.requestedEngine == .apple { return 24 }
        if model.isSingleTerm { return compact ? 36 : 30 }
        return 64
    }
    private var canUseApple: Bool {
        model.source != nil && model.requestedEngine.isAI && model.readyEngines.contains(.apple)
    }

    var body: some View {
        let fit = automaticScale
        let fontScale = fit * controller.textSize.scale
        VStack(alignment: .leading, spacing: 0) {
            switch model.phase {
            case .hidden: EmptyView()
            case _ where split || controller.draft != nil:
                TextComposer(controller: controller, actions: actions, width: panelWidth, height: paneHeight,
                             floating: size != nil, fontScale: fontScale, group: selectionGroup) {
                    if let source = model.source { originalText(source, height: paneHeight, fontScale: fontScale) }
                } lookup: {
                    lookupAction
                } answer: {
                    if size != nil, case .problem(let problem) = model.phase {
                        ScrollView { problemView(problem) }
                    } else {
                        result(fontScale: fontScale)
                    }
                } resultActions: {
                    resultActions
                }
            case .noCapture: firstCapture
            case .noText, .entering: recovery
            case .problem where model.source == nil: recovery
            default:
                if let source = model.source {
                    sourceArea(source, fontScale: fontScale)
                    Rectangle().fill(Theme.PopoverChrome.divider).frame(height: 0.5)
                    VStack(alignment: .leading, spacing: 12) {
                        result(fontScale: fontScale)
                        footer
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 15)
                    .padding(.bottom, 12)
                    .background(size != nil ? Theme.PopoverChrome.result : Theme.card)
                } else {
                    HStack(spacing: 0) {
                        loading
                        windowControls
                    }
                    .frame(height: Theme.PopoverChrome.headerHeight)
                    .padding(.leading, 14)
                    .padding(.trailing, 10)
                    .padding(.vertical, 6)
                }
            }
            if controller.draftLookup != nil || controller.captureNotice != nil {
                draftLookupNotice
            }
            SpeechNotice(controller: controller)
        }
        .frame(width: panelWidth, alignment: .leading)
        .background {
            let cornerRadius = size != nil ? Theme.PopoverChrome.radius : Theme.Radius.xl
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            let reduces = reduceTransparency || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            let highContrast = contrast == .increased || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            ZStack {
                if size != nil && !reduces && !highContrast {
                    HUDVibrancyBacking(vibrancy: .behindWindow, radius: cornerRadius, isDark: colorScheme == .dark)
                        .clipShape(shape)
                        .allowsHitTesting(false)
                }
                shape.fill(size != nil ? Theme.PopoverChrome.result : Theme.popover)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: size != nil ? Theme.PopoverChrome.radius : Theme.Radius.xl, style: .continuous))
        .overlay {
            let cornerRadius = size != nil ? Theme.PopoverChrome.radius : Theme.Radius.xl
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            if size != nil {
                if contrast != .increased {
                    shape.inset(by: 0.5).strokeBorder(Theme.PopoverChrome.specularGradient, lineWidth: 1)
                }
                shape.strokeBorder(Theme.PopoverChrome.outerRing, lineWidth: contrast == .increased ? 1 : 0.5)
            }
            if let currentSize {
                ResizeEdges(size: currentSize, displayed: CGSize(width: panelWidth, height: paneHeight), start: $resizeStart)
            }
        }
        .foregroundStyle(Theme.PopoverChrome.primaryInk)
        .tint(Theme.link)
        .onChange(of: controller.draft?.isEmpty == false ? fit : nil, initial: true) { _, value in draftFit = value }
        .onChange(of: model.generation) {
            selected = ""
            selectedRange = nil
            selectedAnswer = ""
            controller.selectedOriginal = ""
            controller.selectedTranslation = ""
            controller.resultFeedback.clear()
            controller.selectionFeedback.clear()
        }
        .onChange(of: selected.isEmpty && selectedAnswer.isEmpty) { _, empty in
            if empty { controller.selectionFeedback.clear() }
        }
        .onChange(of: controller.isEditing) {
            selected = ""
            selectedRange = nil
            selectedAnswer = ""
            controller.selectedOriginal = ""
            controller.selectedTranslation = ""
        }
    }

    private var draftLookupNotice: some View {
        HStack(spacing: 8) {
            switch controller.captureNotice {
            case .permissionDenied(let permission):
                Text(UIStrings.Errors.permissionMissing(permission))
                Button(UIStrings.Errors.openPermission(permission)) {
                    controller.cancelDraftLookup()
                    actions.openPermissionSettings(permission)
                }.buttonStyle(SecondaryButtonStyle())
            case .noText:
                Label(UIStrings.Popover.noText, systemImage: "text.magnifyingglass")
                smallAction(UIStrings.Settings.imageKey, "viewfinder") {
                    controller.cancelDraftLookup()
                    actions.openImage(.screen(.translate))
                }
            case nil:
                ProgressView().controlSize(.small)
                Text(UIStrings.Popover.reading)
            }
            Spacer(minLength: 0)
            IconAction(UIStrings.Popover.cancel, "xmark", action: controller.cancelDraftLookup)
        }
        .font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 16).padding(.trailing, Self.resizeCorner).padding(.bottom, 8)
    }

    private var recovery: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 0) {
                smallAction(UIStrings.Menu.translateText, "square.and.pencil", height: Theme.PopoverChrome.headerControlSize,
                            action: controller.startTyping)
                windowControls
            }
            .frame(height: Theme.PopoverChrome.headerHeight)
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .onHover { compactHeaderHovered = $0 }
            Group {
                switch model.phase {
                case .noText: suggestion
                case .problem(let problem): problemView(problem)
                default: EmptyView()
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.bottom, 14)
    }

    private var windowControls: some View {
        PopoverWindowControls(controller: controller, floating: size != nil, headerHovered: compactHeaderHovered)
    }

    private func sourceArea(_ source: SourceText, fontScale: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                LanguageMenus(source: model.pickedSource, detected: model.detectedSource, target: model.target,
                              recents: model.recentTargets, pickSource: { controller.send(.pickSource($0)) },
                              pickTarget: { controller.send(.pickTarget($0)) },
                              swap: model.phase == .done && (model.pickedSource ?? model.detectedSource) != nil &&
                                    (model.pickedSource ?? model.detectedSource) != model.target
                                    ? { controller.send(.swapLanguages) } : nil)
                windowControls
            }
            .frame(height: Theme.PopoverChrome.headerHeight)
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .onHover { compactHeaderHovered = $0 }
            VStack(alignment: .leading, spacing: 9) {
                originalText(source, height: size == nil ? 64 : 112, fontScale: fontScale)
                HStack(spacing: 2) {
                    lookupAction
                        .transition(.asymmetric(insertion: .opacity, removal: .identity))
                        .animation(reducedMotion ? nil : Theme.Motion.touch, value: targetFocus != nil)
                    Spacer(minLength: 0)
                    IconAction(UIStrings.Popover.edit, "pencil", action: controller.editOriginal)
                    SpeechSpeedButton(controller: controller)
                    SpeechButton(controller: controller, side: .original)
                    CopyButton(title: UIStrings.Popover.copyOriginal, text: source.text, iconOnly: true)
                }
            }
            .padding(.top, 4)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
        .background(size != nil ? Theme.PopoverChrome.source : Theme.background)
    }

    private func originalText(_ source: SourceText, height: CGFloat, fontScale: CGFloat) -> some View {
        let generation = model.generation
        let clickable = size != nil && controller.draft == nil && model.canFocusWord
        return ResultText(text: source.text, generation: generation, original: true, focus: selected.isEmpty ? source.focusRange : nil,
                          maximumHeight: height, fontScale: fontScale, group: selectionGroup, copied: controller.selectionFeedback.record,
                          focusWord: clickable ? { controller.send(.focusWord(at: $0, generation: generation)) } : nil,
                          selectionChanged: { value, range in
            guard controller.displayed.generation == generation else { return }
            selected = value
            selectedRange = range
            controller.selectedOriginal = value
        })
    }

    private var targetFocus: Range<String.Index>? {
        if selected.isEmpty { return model.translationFocus }
        return selectedRange.flatMap { model.translationFocus(for: $0) }
    }

    @ViewBuilder
    private var lookupAction: some View {
        if model.isLookingUpWord {
            smallAction(UIStrings.Popover.sentence, "arrow.uturn.backward") { controller.send(.toggleWord) }
        } else if !selected.allSatisfy(\.isWhitespace), selected != model.source?.text {
            lookup(selected, label: UIStrings.Image.translateSelection) {
                controller.send(.lookupSelection(selected, range: selectedRange))
            }
        } else if let word = model.sentence?.focusWord {
            lookup(String(word), label: UIStrings.Popover.lookup(String(word))) { controller.send(.toggleWord) }
        } else if size != nil {
            smallAction(UIStrings.Settings.imageKey, "viewfinder") { openImage(.screen(.translate)) }
        }
    }

    @ViewBuilder
    private func lookup(_ word: String, label: String, action: @escaping () -> Void) -> some View {
        if let range = targetFocus {
            let meaning = String(model.translation[range])
            Button(action: action) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11.5, weight: .semibold))
                    Text(word).fontWeight(.semibold)
                    Text(UIStrings.text("In context", "句中")).foregroundStyle(Theme.PopoverChrome.mutedInk)
                    Text(meaning).fontWeight(.medium).foregroundStyle(Theme.PopoverChrome.primaryInk)
                    Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(Theme.PopoverChrome.mutedInk)
                }
                .font(.system(size: 12.5))
                .lineLimit(1)
            }
            .buttonStyle(LookupChipButtonStyle())
            .help(label + " · " + meaning)
        } else {
            Button(action: action) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11.5, weight: .semibold))
                    Text(label)
                }
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
            }
            .buttonStyle(LookupChipButtonStyle())
            .help(label)
        }
    }

    private func smallAction(_ title: String, _ icon: String, height: CGFloat = 28, help: String? = nil, action: @escaping () -> Void) -> some View {
        let resolvedHelp = help ?? title
        return Button(action: action) {
            Label(title, systemImage: icon)
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
                .font(.system(size: Theme.FontSize.sm, weight: .medium))
                .padding(.horizontal, 8)
                .frame(minWidth: height, minHeight: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(ToolButtonStyle(capsule: true))
        .contentShape(Rectangle())
        .help(resolvedHelp)
        .accessibilityLabel(resolvedHelp)
    }

    @ViewBuilder
    private func result(fontScale: CGFloat) -> some View {
        if let note = model.fallbackNote {
            Label(note, systemImage: "arrow.uturn.backward.circle")
                .font(.system(size: Theme.FontSize.sm))
                .foregroundStyle(Theme.mutedForeground)
                .fixedSize(horizontal: false, vertical: true)
                .transition(Theme.Motion.reveal(reducedMotion: reducedMotion))
        }
        switch model.phase {
        case .problem(let problem):
            problemView(problem)
                .transition(Theme.Motion.reveal(reducedMotion: reducedMotion))
        case .loading where model.preview == nil:
            loading.frame(minHeight: minimumResultHeight, alignment: .leading)
        default:
            VStack(alignment: .leading, spacing: 6) {
                if let _ = model.preview {
                    Text(UIStrings.Popover.previewNote(UIStrings.Engines.name(model.requestedEngine)))
                        .foregroundStyle(Theme.mutedForeground)
                        .font(.system(size: Theme.FontSize.sm))
                }
                let generation = model.generation
                ResultText(text: model.preview ?? model.translation, generation: generation,
                           focus: targetFocus,
                           maximumHeight: resultHeight,
                           fixedHeight: !split && controller.draft == nil && size?.heightIsFixed == true &&
                               (!model.isSingleTerm || size?.isResizing == true),
                           fontScale: fontScale, group: selectionGroup, copied: controller.selectionFeedback.record,
                           selectionChanged: { value, _ in
                    if controller.displayed.generation == generation {
                        selectedAnswer = value
                        controller.selectedTranslation = value
                    }
                })
                .onDisappear {
                    selectedAnswer = ""
                    controller.selectedTranslation = ""
                }
                if let meaning = model.commandMeaning {
                    HStack(spacing: 6) {
                        Text(UIStrings.text("In menus", "菜单里常译为"))
                            .font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground)
                        Text(meaning).font(.system(size: Theme.FontSize.base, weight: .medium)).textSelection(.enabled)
                        CopyButton(title: UIStrings.text("Copy \(meaning)", "复制「\(meaning)」"), text: meaning, iconOnly: true)
                    }
                } else if model.unchangedTerm {
                    Text(UIStrings.text("Translation matches the original text. It may be a proper name.", "译文和原文一样，可能是专有名词。"))
                        .font(.system(size: Theme.FontSize.sm))
                        .foregroundStyle(Theme.mutedForeground)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: minimumResultHeight, alignment: .leading)
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            EngineMenu(active: model.activeEngine, choices: model.engineChoices, preferred: controller.defaultEngine,
                       choose: { controller.send(.pickEngine($0)) }, makeDefault: controller.makeDefaultHere,
                       settings: { actions.openEngineSettings(model.requestedEngine) },
                       models: controller.models, chooseModel: controller.pickModel, compact: compact && !UIStrings.chinese)
            if model.phase == .streaming || model.preview != nil { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
            resultActions
        }
        .frame(height: 32)
        .padding(.trailing, size == nil ? 0 : Self.footerInset - 16)
        .animation(reducedMotion ? nil : Theme.Motion.feedback, value: !selected.isEmpty || !selectedAnswer.isEmpty)
    }

    @ViewBuilder private var resultActions: some View {
        let selection = selected.isEmpty ? selectedAnswer : selected
        if model.phase == .done {
            ViewThatFits(in: .horizontal) {
                finishedActions(selection: selection, showTitle: true)
                finishedActions(selection: selection, showTitle: false)
                finishedActions(selection: selection, showTitle: false, shortCopy: true)
            }
        } else if !selection.isEmpty {
            CopyButton(title: UIStrings.Image.copySelection(selection.count), text: selection,
                       shortTitle: compact ? UIStrings.text("Copy", "复制选中") : nil,
                       prominent: true, confirmation: controller.selectionFeedback)
                .fixedSize()
        } else if let preview = model.preview {
            CopyButton(title: UIStrings.Popover.copyPreview, text: preview, prominent: true, confirmation: controller.resultFeedback)
        }
    }

    private func finishedActions(selection: String, showTitle: Bool, shortCopy: Bool = false) -> some View {
        let title = UIStrings.Popover.retranslate
        let hint = title + " · " + UIStrings.Engines.name(model.requestedEngine)
        return HStack(spacing: 6) {
            if showTitle {
                smallAction(title, "arrow.clockwise", help: hint) { controller.send(.retry) }
            } else {
                IconAction(hint, "arrow.clockwise") { controller.send(.retry) }
            }
            SpeechButton(controller: controller, side: .translation)
            CopyButton(title: selection.isEmpty ? UIStrings.Popover.copyTranslation : UIStrings.Image.copySelection(selection.count),
                       text: selection.isEmpty ? model.translation : selection,
                       shortTitle: shortCopy ? UIStrings.text("Copy", "复制") : nil, prominent: !controller.pastesBack,
                       confirmation: selection.isEmpty ? controller.resultFeedback : controller.selectionFeedback)
        }.fixedSize()
    }

    private var useApple: some View {
        Button(UIStrings.text("Use Apple Translation", "改用 Apple 翻译")) {
            controller.send(.pickEngine(.apple))
        }
        .buttonStyle(SecondaryButtonStyle())
    }

    private var loading: some View {
        let generation = model.generation
        let waiting = model.source != nil && model.requestedEngine.isAI
        let name = UIStrings.Engines.name(model.requestedEngine)
        let label = waiting ? UIStrings.text("Waiting for \(name)…", "正在等 \(name) 返回译文…") : UIStrings.Popover.translating
        return HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(model.source == nil ? UIStrings.Popover.reading : label)
                .font(.system(size: Theme.FontSize.base)).foregroundStyle(Theme.mutedForeground)
                .fixedSize(horizontal: false, vertical: true)
            if canUseApple && slowRequest == generation {
                Spacer(minLength: 0)
                useApple
                    .transition(Theme.Motion.reveal(reducedMotion: reducedMotion))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: generation) {
            guard waiting else { return }
            do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
            slowRequest = generation
        }
    }

    private var suggestion: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(UIStrings.Popover.noText, systemImage: "text.magnifyingglass")
                .font(.system(size: Theme.FontSize.base, weight: .semibold))
            Text((controller.triggers[.primary] ?? controller.triggers[.anywhere]).map {
                UIStrings.Popover.noTextHint(KeyChordFormatter.string(for: $0))
            } ?? UIStrings.text("Select text and click Translate Selection in the menu bar, or open Translate Text to type directly.",
                                "选中文字后在菜单栏翻译，或打开输入翻译。"))
                .font(.system(size: Theme.FontSize.sm))
                .foregroundStyle(Theme.mutedForeground)
                .fixedSize(horizontal: false, vertical: true)
            FlowLayout {
                smallAction(UIStrings.Image.selectText, "text.viewfinder") { openImage(.screen(.selectText)) }
                smallAction(UIStrings.Settings.imageKey, "viewfinder") { openImage(.screen(.translate)) }
            }
        }
    }

    private var firstCapture: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 0) {
                Label(UIStrings.Image.noCapture, systemImage: "photo")
                    .font(.system(size: Theme.FontSize.md, weight: .semibold))
                windowControls
            }
            .frame(height: Theme.PopoverChrome.headerHeight)
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .onHover { compactHeaderHovered = $0 }
            VStack(alignment: .leading, spacing: 12) {
                Text(UIStrings.Image.firstCapture)
                    .foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
                FlowLayout {
                    Button(captureTitle(.selectText)) { openImage(.screen(.selectText)) }
                        .buttonStyle(PrimaryButtonStyle())
                    Button(captureTitle(.translate)) { openImage(.screen(.translate)) }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.bottom, 16)
    }

    private func problemView(_ problem: PopoverProblem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(problem.message)
                    .foregroundStyle(Theme.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            } icon: {
                Image(systemName: problem.remedy == .retry ? "exclamationmark.circle" : "info.circle")
                    .foregroundStyle(problem.remedy == .retry ? Theme.warningText : Theme.mutedForeground)
            }
            .font(.system(size: Theme.FontSize.base))
            FlowLayout {
                if model.canTryEnglish {
                    Button(UIStrings.Popover.tryEnglish) { controller.send(.pickSource("en")) }
                        .buttonStyle(PrimaryButtonStyle())
                    Button(problem.remedyTitle) { perform(problem.remedy) }.buttonStyle(SecondaryButtonStyle())
                } else {
                    Button(problem.remedyTitle) { perform(problem.remedy) }.buttonStyle(PrimaryButtonStyle())
                }
                if canUseApple { useApple }
            }
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Helpers

    private func captureTitle(_ purpose: ImagePurpose) -> String {
        let shortcut = purpose == .selectText ? controller.triggers[.selectText] : controller.triggers[.image]
        return purpose.title + (shortcut.map { "  " + KeyChordFormatter.string(for: $0) } ?? "")
    }

    private func openImage(_ request: ImageRequest) {
        controller.close()
        actions.openImage(request)
    }

    private func perform(_ remedy: PopoverProblem.Remedy) {
        switch remedy {
        case .openPermissionSettings(let permission):
            controller.close()
            actions.openPermissionSettings(permission)
        case .openLanguagePackOnboarding(let pair):
            controller.keepSourceForSetup()
            actions.openLanguagePackOnboarding(pair)
        case .openEngineSettings:
            controller.keepSourceForSetup()
            actions.openEngineSettings(model.requestedEngine)
        case .retryImage(let request): openImage(request)
        case .retry: controller.send(.retry)
        }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(for: subviews, width: proposal.width ?? .infinity)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        let width = proposal.width ?? rows.map(\.width).max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(for: subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(for subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.indices.isEmpty {
                rows.append(current)
                current = Row()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}

private struct ResizeEdges: View {
    let size: PopoverSize
    let displayed: CGSize
    @Binding var start: CGSize?
    private let thickness: CGFloat = 6

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.clear.allowsHitTesting(false)
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                strip(width: true, height: false).frame(width: thickness)
            }
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                strip(width: false, height: true).frame(height: thickness)
            }
            resizeGrip
        }
    }

    private func strip(width: Bool, height: Bool) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .pointerStyle(.frameResize(position: width && height ? .bottomTrailing : width ? .trailing : .bottom))
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let origin = start ?? displayed
                        if start == nil {
                            start = origin
                            size.isResizing = true
                        }
                        size.resize(from: origin, by: CGSize(width: width ? value.translation.width : 0,
                                                             height: height ? value.translation.height : 0))
                    }
                    .onEnded { _ in
                        start = nil
                        size.isResizing = false
                    }
            )
    }

    private var resizeGrip: some View {
        Path { path in
            for offset: CGFloat in [1, 5] {
                path.move(to: CGPoint(x: offset, y: 10))
                path.addLine(to: CGPoint(x: 10, y: offset))
            }
        }
        .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        .foregroundStyle(Theme.mutedForeground.opacity(0.65))
        .frame(width: 10, height: 10)
        .frame(width: PopoverView.resizeCorner, height: PopoverView.resizeCorner)
        .overlay { strip(width: true, height: true) }
        .help(UIStrings.Popover.resize)
        .accessibilityElement()
        .accessibilityLabel(UIStrings.Popover.resize)
    }
}
