import SwiftUI

struct ReadingSize: Equatable, Sendable {
    static let automatic = Self(percent: 100)
    static let range = 70...160
    let percent: Int

    init(percent: Int) {
        self.percent = Self.range.contains(percent) && percent.isMultiple(of: 10) ? percent : 100
    }

    var scale: CGFloat { CGFloat(percent) / 100 }

    func stepped(by amount: Int) -> Self {
        let next = percent + amount
        return Self.range.contains(next) ? Self(percent: next) : self
    }

    @MainActor func popoverScale(width: CGFloat, height: CGFloat, for controller: TranslationController) -> CGFloat {
        let model = controller.displayed
        guard model.phase == .done, !controller.isEditing else { return popoverScale(width: width, height: height) }
        return popoverScale(width: width, height: height, source: controller.draft?.text ?? model.source?.text ?? "",
                            translation: model.translation, editable: controller.draft != nil)
    }

    @MainActor func popoverScale(width: CGFloat, height: CGFloat, source: String = "", translation: String = "",
                                 editable: Bool = false) -> CGFloat {
        let wider = max(0, width - PopoverView.width) / 160
        let taller = max(0, height - 152) / 72
        let extra = min(6, (wider + taller).rounded())
        let base = Theme.FontSize.lg
        let preferred = 1 + extra / base
        guard extra > 0, width >= PopoverSize.splitThreshold, !source.isEmpty else { return preferred * scale }

        // WHY: Keep the normal reading size as a floor. Very long passages already need scrolling.
        guard source.utf16.prefix(2049).count <= 2048, translation.utf16.prefix(2049).count <= 2048 else { return scale }
        func fits(_ text: String, at size: CGFloat, spacing: CGFloat, inset: CGFloat) -> Bool {
            if text.isEmpty { return true }
            let string = TextLayout.attributed(text, size: size, bold: false, color: .black, lineSpacing: spacing)
            return TextLayout.Typeset(string, width: width / 2 - inset).usedSize.height.rounded(.up) <= height
        }
        let sourceSize = editable ? base : Theme.FontSize.base
        for step in stride(from: extra, through: 1, by: -1) {
            let factor = 1 + step / base
            if fits(source, at: sourceSize * factor, spacing: editable ? 4 : 3, inset: 36),
               fits(translation, at: base * factor, spacing: 4, inset: 40) { return factor * scale }
        }
        return scale
    }
}

struct ReadingSizeControl: View {
    @Binding var size: ReadingSize
    var imageOnly = false

    private var title: String {
        imageOnly ? UIStrings.text("Translation text size", "译文字号") : UIStrings.text("Text size", "字号")
    }
    private var value: String { size == .automatic ? UIStrings.text("Auto", "自动") : "\(size.percent)%" }
    private var reset: String {
        imageOnly ? UIStrings.text("Fit translation automatically", "自动适配译文字号") :
            UIStrings.text("Fit original and translation to the window", "原文和译文字号自动适配窗口")
    }
    private var smaller: String {
        imageOnly ? UIStrings.text("Smaller translation text", "缩小译文字号") : UIStrings.text("Smaller text", "缩小字号")
    }
    private var larger: String {
        imageOnly ? UIStrings.text("Larger translation text", "放大译文字号") : UIStrings.text("Larger text", "放大字号")
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                step(-10, label: smaller)
                Button { size = .automatic } label: {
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
                Button(larger) { change(10) }.disabled(size.percent == ReadingSize.range.upperBound)
                Button(smaller) { change(-10) }.disabled(size.percent == ReadingSize.range.lowerBound)
                Divider()
                Button(reset) { size = .automatic }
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
    }

    private func step(_ amount: Int, label: String) -> some View {
        Button { change(amount) } label: {
            Text(amount < 0 ? "A−" : "A+")
                .font(.system(size: amount < 0 ? Theme.FontSize.sm : Theme.FontSize.md, weight: .medium))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(ToolButtonStyle())
        .disabled(!ReadingSize.range.contains(size.percent + amount))
        .help(label)
        .accessibilityLabel(label)
    }

    private func change(_ amount: Int) {
        size = size.stepped(by: amount)
    }
}
