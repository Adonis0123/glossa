import AppKit
import GlossaCore
import SwiftUI

/// What the popover's buttons do outside the popover itself.
@MainActor
struct PopoverActions {
    var openPermissionSettings: (Permission) -> Void
    var openLanguagePackOnboarding: (LanguagePair) -> Void
    var openEngineSettings: () -> Void
    var openImage: (ImageRequest) -> Void = { _ in }
}

/// The Result Popover's content.
struct PopoverView: View {
    static let width: CGFloat = 420

    let controller: TranslationController
    let actions: PopoverActions
    var width: CGFloat = PopoverView.width
    var maximumTranslationHeight: CGFloat = 140
    var size: PopoverSize?
    @ViewState private var resizeStart: CGSize?
    @ViewState private var selected = ""
    @ViewState private var selectedRange: NSRange?
    @ViewState private var selectedAnswer = ""
    @ViewState private var slowRequest: Int?
    @ViewState private var selectionGroup = ResultSelectionGroup()
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    private var model: PopoverModel { controller.displayed }
    // An editor inside a screenshot belongs to the selection card, never the floating panel.
    private var currentSize: PopoverSize? { size.map { controller.draft == nil ? $0 : .input } }
    private var panelWidth: CGFloat { currentSize?.width ?? width }
    private var compact: Bool { panelWidth < 375 }
    private var split: Bool { panelWidth >= PopoverSize.splitThreshold && (controller.draft != nil || model.source != nil) }
    private var paneHeight: CGFloat {
        guard let size = currentSize else { return maximumTranslationHeight }
        if controller.draft != nil { return size.translationHeight }
        if model.isSingleTerm && !size.isResizing { return 120 }
        return size.heightIsFixed ? size.translationHeight : 152
    }
    private var resultHeight: CGFloat {
        if !split { return size?.translationHeight ?? maximumTranslationHeight }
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
        VStack(alignment: .leading, spacing: 0) {
            switch model.phase {
            case .hidden: EmptyView()
            case _ where split || controller.draft != nil:
                TextComposer(controller: controller, actions: actions, width: panelWidth, height: paneHeight, group: selectionGroup) {
                    if let source = model.source { originalText(source, height: paneHeight) }
                } lookup: {
                    lookupAction
                } answer: {
                    if split, case .problem(let problem) = model.phase {
                        ScrollView { problemView(problem) }
                    } else {
                        result
                    }
                } copy: {
                    copyAction
                }
            case .noCapture: firstCapture
            case .noText, .entering: recovery
            case .problem where model.source == nil: recovery
            default:
                if let source = model.source {
                    sourceArea(source)
                    VStack(alignment: .leading, spacing: 12) {
                        result
                        footer
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 15)
                    .padding(.bottom, 12)
                } else {
                    HStack {
                        loading
                        closeButton
                    }.padding(14)
                }
            }
        }
        .frame(width: panelWidth, alignment: .leading)
        .overlay { if let currentSize { ResizeEdges(size: currentSize, start: $resizeStart) } }
        .background { Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()) }
        .background(Theme.popover)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous))
        .foregroundStyle(Theme.foreground)
        .tint(Theme.link)
        .onChange(of: model.generation) {
            selected = ""
            selectedRange = nil
            selectedAnswer = ""
            controller.resultFeedback.clear()
            controller.selectionFeedback.clear()
        }
        .onChange(of: selected.isEmpty && selectedAnswer.isEmpty) { _, empty in
            if empty { controller.selectionFeedback.clear() }
        }
        .onChange(of: controller.isEditing) { selected = ""; selectedRange = nil; selectedAnswer = "" }
    }

    private var recovery: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                smallAction(UIStrings.Menu.translateText, "square.and.pencil", action: controller.startTyping)
                Spacer(minLength: 0)
                closeButton
            }
            switch model.phase {
            case .noText: suggestion
            case .problem(let problem): problemView(problem)
            default: EmptyView()
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .padding(.top, 10)
    }

    private var closeButton: some View {
        IconAction(UIStrings.Popover.close, "xmark", action: controller.close)
    }

    private func sourceArea(_ source: SourceText) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 2) {
                LanguageMenus(source: model.pickedSource, detected: model.detectedSource, target: model.target,
                              recents: model.recentTargets, pickSource: { controller.send(.pickSource($0)) },
                              pickTarget: { controller.send(.pickTarget($0)) },
                              swap: model.phase == .done && (model.pickedSource ?? model.detectedSource) != nil &&
                                    (model.pickedSource ?? model.detectedSource) != model.target
                                    ? { controller.send(.swapLanguages) } : nil)
                Spacer(minLength: 0)
                if size != nil {
                    IconAction(controller.isPinned ? UIStrings.text("Unpin", "取消置顶") : UIStrings.text("Keep Open", "保持浮窗打开"),
                               controller.isPinned ? "pin.fill" : "pin", selected: controller.isPinned) {
                        controller.isPinned.toggle()
                    }
                }
                closeButton
            }
            originalText(source, height: size == nil ? 64 : 112)
            HStack(spacing: 2) {
                lookupAction
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
                    .animation(reducedMotion ? nil : Theme.Motion.touch, value: targetFocus != nil)
                Spacer(minLength: 0)
                IconAction(UIStrings.Popover.edit, "pencil", action: controller.editOriginal)
                CopyButton(title: UIStrings.Popover.copyOriginal, text: source.text, iconOnly: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 11)
        .padding(.bottom, 8)
        .background(Theme.background)
    }

    private func originalText(_ source: SourceText, height: CGFloat) -> some View {
        let generation = model.generation
        return ResultText(text: source.text, generation: model.generation, original: true, focus: selected.isEmpty ? source.focusRange : nil,
                   maximumHeight: height, group: selectionGroup, copied: controller.selectionFeedback.record,
                   selectionChanged: { value, range in
            if controller.displayed.generation == generation {
                selected = value
                selectedRange = range
            }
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
                HStack(spacing: 6) {
                    Text(word).fontWeight(.semibold).foregroundStyle(Theme.accentForeground)
                    Text(UIStrings.text("In context", "句中")).foregroundStyle(Theme.mutedForeground)
                    Text(meaning).fontWeight(.medium)
                    Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(Theme.mutedForeground)
                }
                .font(.system(size: Theme.FontSize.sm))
                .lineLimit(1)
                .frame(height: 28)
                .padding(.horizontal, 4)
            }
            .buttonStyle(ToolButtonStyle())
            .help(label + " · " + meaning)
        } else {
            smallAction(label, "text.magnifyingglass", action: action)
        }
    }

    private func smallAction(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
                .font(.system(size: Theme.FontSize.sm, weight: .medium))
                .frame(height: 28)
                .padding(.horizontal, 3)
        }
        .buttonStyle(ToolButtonStyle())
        .help(title)
    }

    @ViewBuilder
    private var result: some View {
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
                           fixedHeight: !split && size?.heightIsFixed == true && (!model.isSingleTerm || size?.isResizing == true),
                           group: selectionGroup, copied: controller.selectionFeedback.record,
                           selectionChanged: { value, _ in
                    if controller.displayed.generation == generation { selectedAnswer = value }
                })
                .onDisappear { selectedAnswer = "" }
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
                       choose: { controller.send(.pickEngine($0)) }, makeDefault: controller.makeDefault,
                       settings: actions.openEngineSettings, compact: compact && !UIStrings.chinese)
            if model.phase == .streaming || model.preview != nil { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
            copyAction
        }
        .frame(height: 30)
        .padding(.trailing, size == nil ? 0 : 13)
        .animation(reducedMotion ? nil : Theme.Motion.feedback, value: !selected.isEmpty || !selectedAnswer.isEmpty)
    }

    @ViewBuilder private var copyAction: some View {
        let selection = selected.isEmpty ? selectedAnswer : selected
        if !selection.isEmpty {
            CopyButton(title: UIStrings.Image.copySelection(selection.count), text: selection,
                       shortTitle: compact ? UIStrings.text("Copy", "复制选中") : nil,
                       prominent: true, confirmation: controller.selectionFeedback)
                .fixedSize()
        } else if let preview = model.preview {
            CopyButton(title: UIStrings.Popover.copyPreview, text: preview, prominent: true, confirmation: controller.resultFeedback)
        } else if model.phase == .done {
            CopyButton(title: UIStrings.Popover.copyTranslation, text: model.translation, prominent: true, confirmation: controller.resultFeedback)
        }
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
            Text((controller.triggers.primary ?? controller.triggers.anywhere).map {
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
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(UIStrings.Image.noCapture, systemImage: "photo")
                    .font(.system(size: Theme.FontSize.md, weight: .semibold))
                Spacer()
                closeButton
            }
            Text(UIStrings.Image.firstCapture)
                .foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
            FlowLayout {
                Button(captureTitle(.selectText)) { openImage(.screen(.selectText)) }
                    .buttonStyle(PrimaryButtonStyle())
                Button(captureTitle(.translate)) { openImage(.screen(.translate)) }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }.padding(16)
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
        let shortcut = purpose == .selectText ? controller.triggers.selectText : controller.triggers.image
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
            controller.close()
            actions.openLanguagePackOnboarding(pair)
        case .openEngineSettings:
            controller.close()
            actions.openEngineSettings()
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

/// Invisible strips along the right and bottom edges plus a visible resize button in the bottom-right
/// corner; all resize the popover and show the system resize cursors.
/// Right changes the width; bottom changes the translation area's height.
private struct ResizeEdges: View {
    let size: PopoverSize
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
            resizeButton
        }
    }

    private func strip(width: Bool, height: Bool) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .pointerStyle(.frameResize(position: width && height ? .bottomTrailing : width ? .trailing : .bottom))
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let origin = start ?? CGSize(width: size.width, height: size.translationHeight)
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

    /// A visible button in the bottom-right corner: drag it to resize in both directions.
    private var resizeButton: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: Theme.FontSize.xs, weight: .semibold))
            .foregroundStyle(Theme.mutedForeground)
            .frame(width: 22, height: 22)
            .overlay { strip(width: true, height: true) }
            .help(UIStrings.Popover.resize)
            .accessibilityLabel(UIStrings.Popover.resize)
            .padding(6)
    }
}
