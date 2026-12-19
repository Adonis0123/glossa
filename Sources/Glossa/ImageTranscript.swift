import GlossaCore
import SwiftUI

// WHY: A single editor stays attached to its paragraph, even if the user scrolls it out of view.
struct ImageTranscript: View {
    let document: ImageTranslation
    @FocusState private var focused: Bool

    var body: some View {
        ScrollViewReader { proxy in
            paragraphs.onAppear {
                if let draft = document.draft { proxy.scrollTo(draft.index, anchor: .center) }
                else if document.selectingText, let row = document.selection?.paragraph {
                    proxy.scrollTo(row, anchor: .center)
                }
            }
        }
    }

    private var paragraphs: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(document.blocks.indices, id: \.self) { index in
                    HStack(alignment: .top, spacing: 24) {
                        cell(.original, index)
                        if !document.selectingText { cell(.translated, index) }
                    }
                    .padding(.vertical, document.selectingText ? 5 : 12)
                    .id(index)
                    if !document.selectingText && index < document.blocks.count - 1 { Divider().overlay(Theme.border) }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, document.selectingText ? 10 : 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
    }

    private func cell(_ side: ImageTranslation.ImageSide, _ index: Int) -> some View {
        let original = side == .original
        let text = document.transcriptText(side, at: index)
        let title = original ? UIStrings.text("Correct Recognition", "校正识别文字") : UIStrings.text("Edit Translation", "修改译文")
        let changed = original ? document.blocks[index].correction != nil : document.editedTranslations.contains(index)
        return VStack(alignment: .leading, spacing: 5) {
            if let draft = document.draft, draft.index == index, draft.side == side {
                let trimmed = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let binding = Binding(
                    get: { document.draft?.text ?? "" },
                    set: { value in
                        guard document.draft?.index == index, document.draft?.side == side else { return }
                        document.draft?.text = value
                    }
                )
                TextField(title, text: binding, axis: .vertical)
                    .font(original ? .body : .system(size: Theme.FontSize.lg * document.textSize.scale))
                    .lineLimit(2...8)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onAppear { focused = true }
                HStack(spacing: 6) {
                    Button(UIStrings.Popover.cancel) { document.draft = nil }
                        .keyboardShortcut(.cancelAction).buttonStyle(SecondaryButtonStyle())
                    let apply = original ? UIStrings.text("Translate Again", "重译这段") : UIStrings.text("Apply", "更新译图")
                    Button(document.selectingText ? UIStrings.text("Save Correction", "保存校正") : apply) {
                        if document.correct(side, at: index, text: trimmed) { document.draft = nil }
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!document.canCorrect || trimmed.isEmpty || trimmed == text)
                }
            } else {
                HStack(alignment: .top, spacing: 6) {
                    if let text {
                        ResultText(text: text, generation: index, original: original, maximumHeight: .greatestFiniteMagnitude,
                                   fontScale: original ? 1 : document.textSize.scale,
                                   transcript: document.transcriptSelection, copied: document.selectionFeedback.record)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                    } else if document.states.indices.contains(index), document.states[index] == .pending {
                        Text(UIStrings.Popover.translating).foregroundStyle(Theme.mutedForeground)
                    } else {
                        Label(UIStrings.text("Translation unavailable", "暂时无法翻译"), systemImage: "exclamationmark.circle")
                            .foregroundStyle(Theme.warningText)
                    }
                    Spacer(minLength: 0)
                    if !original {
                        ImageRetranslateButton(document: document, paragraph: index)
                    }
                    IconAction(title, "pencil") {
                        document.draft = .init(index: index, side: side, text: text ?? "")
                    }
                    .disabled(!document.canCorrect || document.draft != nil)
                }
                if changed {
                    Text(original ? UIStrings.text("Corrected", "已校正") : UIStrings.text("Edited on this Mac", "已在本机修改"))
                        .font(.system(size: Theme.FontSize.xs)).foregroundStyle(Theme.successText)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
