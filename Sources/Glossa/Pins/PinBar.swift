import AppKit
import SwiftUI

// WHY: Beside the pin, not on it. Messages stay readable on a tiny or faded pin and never cover the picture or enter a capture.
final class PinBarPanel: NSPanel, PreviewCapturable {
    enum Role { case tools, words }

    private let pin: PinModel
    private let role: Role
    private var status: PinStatusHost?
    private var wordActions: PinWordsHost?

    init(pin: PinModel, role: Role) {
        self.pin = pin
        self.role = role
        super.init(contentRect: CGRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        allowsToolTipsWhenApplicationIsInactive = true
        animationBehavior = .none
    }

    // WHY: Taking the keyboard here would end the annotation the user is choosing a tool for.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func leave() {
        guard let parent else { return }
        HUDTooltipController.shared.dismissIfOwned(by: self)
        parent.removeChildWindow(self)
        orderOut(nil)
    }

    func reflect(below window: NSWindow) {
        guard place(below: window) else { return leave() }
        if parent !== window { window.addChildWindow(self, ordered: .above) }
    }

    private func flipped(_ rect: CGRect) -> CGRect { PopoverPlacement.topLeftRect(fromAppKit: rect, mainScreenHeight: PinScreen.mainHeight) }

    private func place(below window: NSWindow) -> Bool {
        let content: NSView
        var anchor = window.frame, words: [CGRect] = []
        if role == .words {
            // WHY: While the mouse still drags, buttons under the pointer would only be in the way.
            guard !pin.words.isSelecting else { return false }
            words = pin.words.rects(in: pin.geometry.fullFrame)
            guard !words.isEmpty else { return false }
            let view = wordActions ?? PinWordsHost(rootView: PinWordsBar(pin: pin, theme: Theme.current))
            view.rootView = PinWordsBar(pin: pin, theme: Theme.current)
            wordActions = view
            content = view
        } else if pin.isEditing, let editor = pin.editor {
            content = editor.toolbar
            // WHY: The buttons sit at the trailing end of the bar, so that end lines up with the pin.
            anchor.origin.x = anchor.maxX - content.fittingSize.width
        } else if pin.reading != .none {
            let view = status ?? PinStatusHost(rootView: PinStatusBar(pin: pin, theme: Theme.current))
            view.rootView = PinStatusBar(pin: pin, theme: Theme.current)
            status = view
            content = view
        } else {
            return false
        }
        let tools = content as? AnnotateToolbarHost, margin: CGFloat = tools == nil ? 8 : 3
        tools?.vibrancy = .behindWindow
        if contentView !== content { contentView = content }
        let size = tools?.fullSize ?? content.fittingSize
        guard size.width > 0, size.height > 0 else { return false }
        collectionBehavior = window.collectionBehavior
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? .infinite
        let bounds = visible.insetBy(dx: margin, dy: margin)
        let place = if words.isEmpty {
            RegionPicker.pillFrame(size: size, selection: anchor, bounds: bounds, gap: margin)
        } else {
            flipped(WordsBarPlacement.frame(size, selected: words, text: pin.words.textRects(in: pin.geometry.fullFrame), area: pin.geometry.frame, in: flipped(bounds),
                                            avoiding: (window.childWindows ?? []).filter { $0 !== self && $0.isVisible }.map { flipped($0.frame) }))
        }
        setFrame(place, display: true)
        tools?.isAbovePicture = place.minY >= anchor.maxY
        // WHY: The tools draw their own shadow, because their second row comes and goes inside this window.
        hasShadow = tools == nil
        invalidateShadow()
        return true
    }

    #if DEBUG
    func stage(below window: NSWindow) -> Bool {
        guard place(below: window) else { return false }
        if !PreviewSnapshots.stage(self) { window.addChildWindow(self, ordered: .above) }
        return true
    }
    #endif
}

// WHY: This panel is never key, so without this the first click on Retry would do nothing.
private final class PinStatusHost: NSHostingView<PinStatusBar> {
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class PinWordsHost: NSHostingView<PinWordsBar> {
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct PinWordsBar: View {
    let pin: PinModel
    let theme: ColorTheme

    var body: some View {
        HUDSurface(radius: Theme.HUD.Radius.compactBar, padding: 4, vibrancy: .behindWindow, showsShadow: false) {
            HStack(spacing: 2) {
                wordButton(UIStrings.text("Copy", "复制"), icon: .copySheets, iconColor: nil,
                           voiceOver: UIStrings.text("Copy (⌘C)", "复制（⌘C）"),
                           tooltip: HUDTooltipItem(UIStrings.text("Copy", "复制"), keycap: "⌘C")) { pin.perform(.copy) }
                Theme.HUD.divider.frame(width: 1, height: 14)
                wordButton(UIStrings.text("Translate", "翻译"), icon: .translateGlyph, iconColor: Theme.HUD.accent,
                           voiceOver: UIStrings.text("Translate Text", "翻译文字"),
                           tooltip: HUDTooltipItem(UIStrings.text("Translate Text", "翻译文字"))) { pin.translateWords() }
            }
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(UIStrings.text("Selected text", "选中的文字"))
    }

    private func wordButton(_ title: String, icon: HUDIconView.Icon, iconColor: Color?,
                            voiceOver: String, tooltip: HUDTooltipItem,
                            action: @escaping () -> Void) -> some View {
        Button {
            HUDTooltipController.shared.dismissImmediately()
            action()
        } label: {
            HStack(spacing: 5) {
                HUDIconView(icon, size: 14, color: iconColor)
                PinBarLabel(title: title)
                    .foregroundStyle(Theme.HUD.foreground)
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
        }
        .buttonStyle(HUDButtonStyle(radius: Theme.HUD.Radius.compactCell))
        .hudTooltip(tooltip)
        .accessibilityLabel(voiceOver)
    }
}

struct PinStatusBar: View {
    let pin: PinModel
    let theme: ColorTheme

    var body: some View {
        HUDSurface(radius: Theme.HUD.Radius.bar, vibrancy: .behindWindow, showsShadow: false) {
            HStack(spacing: 8) {
                icon.frame(width: 16, height: 16)
                PinMessageLayout {
                    Text(message)
                        .monospacedDigit()
                        .foregroundStyle(Theme.HUD.foreground)
                        .lineLimit(6)
                }
                actions
            }
            .font(.system(size: Theme.FontSize.sm))
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .padding(.vertical, 9)
            .frame(minHeight: 42)
        }
        .fixedSize()
    }

    @ViewBuilder private var icon: some View {
        switch pin.reading {
        case .none: EmptyView()
        case .reading, .translating: PinSpinner()
        case .text: HUDIconView(.selectText, size: 16, color: Theme.HUD.accent)
        case .translated: HUDIconView(.translateGlyph, size: 16, color: Theme.HUD.accent)
        case .empty: HUDIconView(.noText, size: 16, color: Theme.HUD.muted)
        case .failed: HUDIconView(.statusWarning, size: 16, color: Theme.HUD.statusWarning)
        }
    }

    private var message: String {
        switch pin.reading {
        case .none: ""
        case .reading(let isSlow): isSlow ? UIStrings.Image.starting : UIStrings.Image.analyzing
        case .text: UIStrings.text("Select text on the image", "可以直接选中图上的文字")
        case .empty: UIStrings.text("No text found in this image.", "这张图里没有识别到文字。")
        case .translating(let done, let total): UIStrings.Image.translatingBlocks(done: done, of: total)
        case .translated: pin.showsOriginal ? UIStrings.Popover.original : UIStrings.Popover.translation
        case .failed(let detail): detail
        }
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 4) {
            switch pin.reading {
            case .text:
                button(UIStrings.Image.copyAll) { pin.perform(.copyAll) }
                button(UIStrings.text("Translate", "翻译")) { pin.perform(.translate) }
            case .translated:
                button(pin.showsOriginal ? UIStrings.text("Show Translation", "显示译图") : UIStrings.Image.showOriginal) { pin.showsOriginal.toggle() }
                button(UIStrings.text("Copy Text", "复制文字")) { pin.perform(.copy) }
            case .failed: button(UIStrings.Popover.retry) { pin.retry() }
            case .none, .reading, .empty, .translating: EmptyView()
            }
            Button {
                HUDTooltipController.shared.dismissImmediately()
                pin.stopReading()
            } label: {
                HUDIconView(.close, size: 14)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(HUDButtonStyle(role: .quietChip))
            .hudTooltip(closeTooltip)
            .accessibilityLabel(closeHint)
        }
    }

    private var closeHint: String {
        switch pin.reading {
        case .reading, .translating: UIStrings.text("Cancel (Esc)", "取消（Esc）")
        default: UIStrings.text("Done (Esc)", "完成（Esc）")
        }
    }

    private var closeTooltip: HUDTooltipItem {
        switch pin.reading {
        case .reading, .translating: HUDTooltipItem(UIStrings.text("Cancel", "取消"), keycap: "Esc")
        default: HUDTooltipItem(UIStrings.text("Done", "完成"), keycap: "Esc")
        }
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            HUDTooltipController.shared.dismissImmediately()
            action()
        } label: {
            PinBarLabel(title: title)
                .padding(.horizontal, 9)
                .frame(minHeight: 24)
        }
        .buttonStyle(HUDButtonStyle(role: .elevatedChip))
        .hudTooltip(HUDTooltipItem(title))
        .accessibilityLabel(title)
    }
}

// WHY: The window asks for the ideal size, and a flexible frame then answers with the height of a single line. Wrapped words would run over the edge.
private struct PinMessageLayout: Layout {
    private static let widest: CGFloat = 320

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        guard let text = subviews.first else { return .zero }
        let single = text.sizeThatFits(.unspecified)
        return single.width <= Self.widest ? single : text.sizeThatFits(ProposedViewSize(width: Self.widest, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

// WHY: A long message beside it must wrap first. An action name that wraps or is cut off cannot be recognised.
struct PinBarLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: Theme.FontSize.sm, weight: .medium))
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
    }
}

// WHY: The system spinner takes no colour and is hard to see on a dark card.
private struct PinSpinner: View {
    private static let spokes = 8

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { time in
            let step = Int(time.date.timeIntervalSinceReferenceDate * 10) % Self.spokes
            ZStack {
                ForEach(0..<Self.spokes, id: \.self) { index in
                    let age = (step - index + Self.spokes) % Self.spokes
                    Capsule()
                        .fill(Theme.HUD.foreground)
                        .frame(width: 1.75, height: 4.5)
                        .offset(y: -5.5)
                        .rotationEffect(.degrees(Double(index) * 360 / Double(Self.spokes)))
                        .opacity(max(0.22, 0.95 - Double(age) * 0.13))
                }
            }
        }
        .accessibilityLabel(UIStrings.text("Working", "处理中"))
    }
}
