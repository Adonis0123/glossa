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
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @ViewState private var menuHovering = false

    private static let stepWidth: CGFloat = 28
    private static let centerWidth: CGFloat = 42
    private static let innerHeight: CGFloat = 22
    private static let troughInset: CGFloat = 2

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

    private var activeSegment: Int {
        if size.percent < 100 { return 0 }
        if size.percent > 100 { return 2 }
        return 1
    }

    private var thumbOffsetX: CGFloat {
        switch activeSegment {
        case 0: 0
        case 1: Self.stepWidth
        default: Self.stepWidth + Self.centerWidth
        }
    }

    private var thumbWidth: CGFloat {
        activeSegment == 1 ? Self.centerWidth : Self.stepWidth
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                step(-10, label: smaller, active: activeSegment == 0)
                Button { size = .automatic } label: {
                    Text(value)
                        .monospacedDigit()
                        .font(.system(size: 11.5, weight: activeSegment == 1 ? .semibold : .medium))
                        .foregroundStyle(activeSegment == 1 ? Theme.PopoverChrome.primaryInk : Theme.PopoverChrome.mutedInk)
                        .frame(width: Self.centerWidth, height: Self.innerHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(reset)
                .accessibilityLabel(reset)
                .accessibilityValue(value)
                .accessibilityAddTraits(size == .automatic ? .isSelected : [])
                step(10, label: larger, active: activeSegment == 2)
            }
            .background(alignment: .leading) {
                let thumbShape = Capsule(style: .circular)
                thumbShape
                    .fill(Theme.PopoverChrome.thumb)
                    .shadow(color: Theme.PopoverChrome.thumbShadow, radius: 1.5, x: 0, y: 0.75)
                    .overlay {
                        thumbShape.strokeBorder(Theme.PopoverChrome.thumbRing, lineWidth: 0.5)
                    }
                    .frame(width: thumbWidth, height: Self.innerHeight)
                    .offset(x: thumbOffsetX)
                    .animation(reducedMotion ? nil : Theme.Motion.selection, value: activeSegment)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .padding(Self.troughInset)
            .frame(height: 26)
            .background(Theme.PopoverChrome.trough, in: Capsule(style: .circular))
            .overlay {
                Capsule(style: .circular)
                    .strokeBorder(Theme.PopoverChrome.troughRim, lineWidth: 0.5)
            }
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
                Image(systemName: "textformat.size")
                    .font(.system(size: Theme.FontSize.md, weight: .medium))
                    .foregroundStyle(menuHovering ? Theme.foreground : Theme.mutedForeground)
                    .frame(width: Theme.PopoverChrome.headerControlSize, height: Theme.PopoverChrome.headerControlSize)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: Theme.PopoverChrome.headerControlSize, height: Theme.PopoverChrome.headerControlSize)
            .background(menuHovering ? Theme.hover : .clear, in: Capsule(style: .circular))
            .contentShape(Rectangle())
            .onHover { menuHovering = $0 }
            .animation(reducedMotion ? nil : Theme.Motion.touch, value: menuHovering)
            .fixedSize()
            .help("\(title) · \(value)")
            .accessibilityLabel(title)
            .accessibilityValue(value)
        }
    }

    private func step(_ amount: Int, label: String, active: Bool) -> some View {
        let canStep = ReadingSize.range.contains(size.percent + amount)
        return Button { change(amount) } label: {
            Text(amount < 0 ? "A−" : "A+")
                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? Theme.PopoverChrome.primaryInk : Theme.PopoverChrome.mutedInk)
                .frame(width: Self.stepWidth, height: Self.innerHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(canStep ? 1 : 0.4)
        .disabled(!canStep)
        .help(label)
        .accessibilityLabel(label)
    }

    private func change(_ amount: Int) {
        size = size.stepped(by: amount)
    }
}
