import GlossaCore
import SwiftUI

/// A two-pane surface for typing and for lookups whose popover was widened.
struct TextComposer<Original: View, Lookup: View, Answer: View, Copy: View>: View {
    let controller: TranslationController
    let actions: PopoverActions
    let width: CGFloat
    let height: CGFloat
    let group: ResultSelectionGroup
    @ViewBuilder let original: () -> Original
    @ViewBuilder let lookup: () -> Lookup
    @ViewBuilder let answer: () -> Answer
    @ViewBuilder let copy: () -> Copy

    @ViewState private var selection = ""
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    private var model: PopoverModel { controller.displayed }
    private var draft: TranslationDraft? { controller.draft }
    private var hasAnswer: Bool { model.source != nil && !controller.isEditing }
    private var text: String { draft?.text ?? model.source?.text ?? "" }
    private var showsSubmit: Bool { controller.isEditing || draft?.translatesLocally == false }
    private var canReverse: Bool {
        guard hasAnswer, model.phase == .done, let source = model.pickedSource ?? model.detectedSource else { return false }
        return source != model.target
    }

    private var languages: LanguageMenus {
        let detected = hasAnswer ? model.detectedSource : draft?.detected
        let source = draft == nil ? model.pickedSource : draft?.source
        let target = hasAnswer ? model.target : draft?.destination(detected: detected) ?? model.target
        return LanguageMenus(source: source, detected: detected, target: target, recents: controller.recentTargets,
                             pickSource: { id in
                                 if var draft, !hasAnswer {
                                     draft.source = id
                                     if let id, id == draft.target { draft.target = nil }
                                     controller.updateDraft(draft)
                                 } else { controller.send(.pickSource(id)) }
                             },
                             pickTarget: { id in
                                 if var draft, !hasAnswer {
                                     draft.target = id
                                     controller.updateDraft(draft)
                                 } else { controller.send(.pickTarget(id)) }
                             },
                             swap: canReverse ? { controller.send(.swapLanguages) } : nil)
    }

    var body: some View {
        if width < PopoverSize.splitThreshold {
            selectionCard
        } else {
            twoPanes
        }
    }

    private var selectionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                languages
                Spacer(minLength: 0)
                IconAction(UIStrings.Popover.close, "xmark", action: controller.close)
            }
            sourcePane.frame(height: 64)
            sourceActions.frame(height: 30)
            if hasAnswer || (controller.isEditing && model.phase == .done) {
                Divider().overlay(Theme.border)
                outputPane
            }
            if !controller.isEditing { outputActions.frame(height: 30) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Theme.card)
    }

    private var twoPanes: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 4) {
                    languages.sourceButton
                    Spacer(minLength: 0)
                    if let draft, !draft.text.isEmpty {
                        IconAction(UIStrings.text("Clear text", "清空原文"), "xmark.circle", action: controller.clearDraft)
                    }
                }
                .padding(.leading, 14)
                .padding(.trailing, 26)
                .frame(maxWidth: .infinity)
                HStack(spacing: 4) {
                    languages.targetButton
                    Spacer(minLength: 4)
                    IconAction(controller.isPinned ? UIStrings.text("Unpin", "取消置顶") : UIStrings.text("Keep Open", "保持浮窗打开"),
                               controller.isPinned ? "pin.fill" : "pin", selected: controller.isPinned) {
                        controller.isPinned.toggle()
                    }
                    IconAction(UIStrings.Popover.close, "xmark", action: controller.close)
                }
                .padding(.leading, 24)
                .padding(.trailing, 12)
                .frame(maxWidth: .infinity)
            }
            .overlay { languages.direction }
            .frame(height: 48)
            Divider().overlay(Theme.border)
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    sourcePane
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .frame(height: height, alignment: .topLeading)
                    sourceActions.frame(height: 30)
                }
                .padding(.horizontal, 18)
                .padding(.top, 17)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 12) {
                    outputPane
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .frame(height: height, alignment: .topLeading)
                    outputActions.frame(height: 30)
                }
                .padding(.leading, 20)
                .padding(.trailing, 26)
                .padding(.top, 17)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.background)
            }
            .overlay { Rectangle().fill(Theme.border).frame(width: 1).allowsHitTesting(false) }
        }
        .background(Theme.card)
        .onChange(of: text) { selection = "" }
    }

    @ViewBuilder private var sourcePane: some View {
        if let draft {
            DraftEditor(text: draft.text, focusRequest: controller.focusRequest,
                        group: group, selectionChanged: { selection = $0 }, changed: { value, composing in
                            guard var current = controller.draft else { return }
                            current.text = value
                            controller.updateDraft(current, composing: composing)
                        }, submit: controller.translateDraft)
                .overlay(alignment: .topLeading) {
                    if draft.text.isEmpty {
                        placeholder(UIStrings.Popover.input).padding(.leading, 2)
                    }
                }
        } else { original() }
    }

    @ViewBuilder private var outputPane: some View {
        if controller.isEditing, model.phase == .done {
            VStack(alignment: .leading, spacing: 8) {
                Text(UIStrings.text("Previous translation", "修改前的译文"))
                    .font(.system(size: Theme.FontSize.sm))
                    .foregroundStyle(Theme.mutedForeground)
                ResultText(text: model.translation, generation: model.generation, maximumHeight: max(30, height - 26), group: group)
            }
        } else if model.phase == .entering || controller.isEditing {
            placeholder(UIStrings.Popover.translation)
        } else {
            answer()
        }
    }

    private func placeholder(_ label: String) -> some View {
        Text(label)
            .font(.system(size: Theme.FontSize.lg))
            .foregroundStyle(Theme.mutedForeground)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var sourceActions: some View {
        HStack(spacing: 6) {
            if draft != nil {
                engineMenu
                Spacer(minLength: 0)
                CopyButton(title: selection.isEmpty ? UIStrings.Popover.copyOriginal : UIStrings.Image.copySelection(selection.count),
                           text: selection.isEmpty ? text : selection, iconOnly: true)
                if controller.isEditing {
                    Button(UIStrings.Popover.cancel, action: controller.cancelEdit)
                        .buttonStyle(SecondaryButtonStyle()).fixedSize()
                        .transition(Theme.Motion.reveal(reducedMotion: reducedMotion))
                }
                if showsSubmit {
                    Button(action: controller.translateDraft) { Label(UIStrings.Popover.submit, systemImage: "return") }
                        .buttonStyle(PrimaryButtonStyle()).fixedSize()
                        .disabled(draft?.isEmpty != false || (hasAnswer && (model.phase == .loading || model.phase == .streaming)))
                        .help(UIStrings.text("Press Return to translate, or Shift-Return for a new line.",
                                             "按回车翻译，按 Shift + 回车换行。"))
                        .transition(Theme.Motion.reveal(reducedMotion: reducedMotion))
                }
            } else {
                lookup()
                Spacer(minLength: 0)
                IconAction(UIStrings.Popover.edit, "pencil", action: controller.editOriginal)
                CopyButton(title: UIStrings.Popover.copyOriginal, text: text, iconOnly: true)
            }
        }
    }

    private var engineMenu: some View {
        let engine = hasAnswer ? model.activeEngine : draft?.engine ?? controller.defaultEngine
        let engines = hasAnswer ? model.engineChoices : model.readyEngines
        return EngineMenu(active: engine, choices: engines.contains(engine) ? engines : [engine] + engines,
                          preferred: controller.defaultEngine, choose: { controller.send(.pickEngine($0)) },
                          makeDefault: controller.makeDefault, settings: actions.openEngineSettings,
                          compact: controller.isEditing || (!UIStrings.chinese && (showsSubmit || (width < 760 && draft == nil))))
    }

    private var outputActions: some View {
        HStack(spacing: 6) {
            if draft == nil {
                engineMenu
            } else if model.phase == .entering, let draft {
                let hint = draft.translatesLocally ? UIStrings.text("Auto-translate", "停笔后自动翻译")
                    : UIStrings.text("Return to translate", "按回车翻译")
                Text(hint)
                    .font(.system(size: Theme.FontSize.sm))
                    .foregroundStyle(Theme.mutedForeground)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(reducedMotion ? .identity : .opacity)
                    .animation(reducedMotion ? nil : Theme.Motion.touch, value: draft.translatesLocally)
            }
            if model.phase == .streaming || model.preview != nil { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
            if hasAnswer { copy() }
            else {
                CopyButton(title: UIStrings.Popover.copyTranslation, text: "", prominent: true)
                    .fixedSize()
            }
        }
    }
}

@concurrent
func detectDraftLanguage(_ text: String) async -> String? {
    TargetLanguageRule.detect(text).map(LanguageCatalog.id(for:))
}
