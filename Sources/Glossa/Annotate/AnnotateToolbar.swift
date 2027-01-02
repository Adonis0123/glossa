import AppKit
import GlossaCore
import SwiftUI

enum AnnotateAction {
    case tool(AnnotateTool), variant, choose(AnnotateVariant), area(AnnotateArea), dim(Double), color(InkColor), size(CGFloat), toggleSelectText, toggleEyedropper, undo, redo, output(SnipOutput), close
}

// WHY: Decides what the bar offers without a view. A fresh capture shows tools and results only, and settings wait until a tool or shape has them.
@MainActor
struct AnnotateBarPlan: Equatable {
    enum Option: Equatable { case tools([AnnotateTool]), variants([AnnotateVariant]), areas, dims, sizes, colors }

    static let tools: [AnnotateTool] = [.rectangle, .ellipse, .line, .pen, .text, .counter, .redact]

    let outputs: [SnipOutput]
    let canSelectText: Bool
    let canPickColor: Bool
    let canClose: Bool
    let options: [Option]

    init(_ model: AnnotateModel, outputs: [SnipOutput]) {
        // WHY: Quick Save looks like Save and keeps its shortcut. Select Text appears only when the host enables live OCR selection.
        self.outputs = [.text(.translate), .save, .pin, .agent].filter(outputs.contains)
            + (outputs.contains(.copy) ? [.copy] : [])
        canSelectText = model.canSelectText
        canPickColor = model.canPickColor
        canClose = model.canClose
        options = Self.options(model)
    }

    var buttonCount: Int { Self.tools.count + outputs.count + (canSelectText ? 1 : 0) + (canPickColor ? 1 : 0) + (canClose ? 1 : 0) }

    private static func options(_ model: AnnotateModel) -> [Option] {
        switch model.subjectTool {
        case nil: []
        case .rectangle, .ellipse: [.variants(AnnotateVariant.shapes)] + (model.variant == .spotlight ? [.dims] : [.sizes, .colors])
        case .line: [.variants(AnnotateVariant.lines)] + (model.usesSize ? [.sizes] : []) + [.colors]
        // WHY: A finished stroke cannot change its kind, so the choice belongs to the tool in hand.
        case .pen, .highlighter: (model.tool == nil ? [] : [.tools([.pen, .highlighter])]) + [.sizes, .colors]
        case .text: [.sizes, .colors]
        case .counter: [.colors]
        case .redact: [.variants(AnnotateVariant.covers)] + (model.tool == .redact ? [.areas] : []) + (model.usesSize ? [.sizes] : [])
        // WHY: Only its key arms the eraser. It appears here while it is in hand, so the user can see what the pointer does.
        case .eraser: (model.tool == nil ? [] : [.tools([.pen, .highlighter, .eraser])]) + [.sizes]
        }
    }
}

// WHY: Every width is fixed, so the bar can reserve its largest one. Hosts place it once, and no tool moves when the settings change.
@MainActor
private enum BarMetrics {
    static let icon: CGFloat = 32, confirmWidth: CGFloat = 38
    static let optionIcon: CGFloat = 26, swatch: CGFloat = 24, percent: CGFloat = 36
    static let cellGap: CGFloat = 2, confirmGap: CGFloat = 4, divider: CGFloat = 9, optionDivider: CGFloat = 13
    static let inset: CGFloat = 5, optionInset: CGFloat = 4, gap: CGFloat = 5, margin: CGFloat = 5
    static let row = icon + inset * 2
    static let optionRow = optionIcon + optionInset * 2
    static let growth = optionRow + gap

    static func groupWidth(_ count: Int, cell: CGFloat, gap: CGFloat = cellGap) -> CGFloat {
        count > 0 ? CGFloat(count) * cell + CGFloat(count - 1) * gap : 0
    }

    static func primary(_ plan: AnnotateBarPlan) -> CGFloat {
        let toolsWidth = groupWidth(AnnotateBarPlan.tools.count, cell: icon)
        let midCount = plan.outputs.filter { $0 != .copy }.count + (plan.canSelectText ? 1 : 0) + (plan.canPickColor ? 1 : 0)
        let midWidth = groupWidth(midCount, cell: icon)
        let hasClose = plan.canClose
        let hasCopy = plan.outputs.contains(.copy)
        let endWidth: CGFloat = (hasClose ? icon : 0) + (hasClose && hasCopy ? confirmGap : 0) + (hasCopy ? confirmWidth : 0)
        let firstDivider: CGFloat = (midCount > 0 || endWidth > 0) ? divider : 0
        let secondDivider: CGFloat = (midCount > 0 && endWidth > 0) ? divider : 0
        return inset * 2 + toolsWidth + firstDivider + midWidth + secondDivider + endWidth
    }

    static func options(_ options: [AnnotateBarPlan.Option], swatches: Int, showsNumber: Bool) -> CGFloat {
        let widths = options.map { option -> CGFloat in
            switch option {
            case .tools(let tools): groupWidth(tools.count, cell: optionIcon)
            case .variants(let variants): groupWidth(variants.count, cell: optionIcon)
            case .areas: groupWidth(AnnotateArea.allCases.count, cell: optionIcon)
            case .sizes: groupWidth(3 + (showsNumber ? 1 : 0), cell: optionIcon)
            case .dims: groupWidth(3 + (showsNumber ? 1 : 0), cell: percent)
            case .colors: CGFloat(swatches) * swatch
            }
        }
        return optionInset * 2 + widths.reduce(0, +) + CGFloat(max(widths.count - 1, 0)) * optionDivider
    }

    // WHY: The longest row of each tool, with the number of an odd size and a ninth swatch for a sampled colour.
    static let widest = [
        [.variants(AnnotateVariant.shapes), .sizes, .colors],
        [.variants(AnnotateVariant.lines), .sizes, .colors],
        [.variants(AnnotateVariant.covers), .areas, .sizes],
        [.tools([.pen, .highlighter, .eraser]), .sizes, .colors],
    ].map { options($0, swatches: 9, showsNumber: true) }.max() ?? 0

    static func size(_ plan: AnnotateBarPlan) -> CGSize {
        CGSize(width: max(primary(plan), widest) + margin * 2, height: row + growth + margin * 2)
    }
}

// WHY: The panels around it never activate Glossa, so the first click must already press the button.
private final class AnnotateToolbarContent: NSHostingView<AnnotateToolbar> {
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// WHY: Hosts make room for the tools only. The settings row reaches past this view on the side that has room, so a capture near
// the edge of the display keeps its tools beside the picture, and nothing moves when the row appears.
final class AnnotateToolbarHost: NSView {
    private let content: AnnotateToolbarContent

    init(rootView: AnnotateToolbar) {
        content = AnnotateToolbarContent(rootView: rootView)
        super.init(frame: .zero)
        addSubview(content)
        setFrameSize(fittingSize)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    // WHY: A window of its own needs both rows. A view inside another one needs only the tools.
    var fullSize: CGSize { content.rootView.fullSize }
    override var fittingSize: NSSize { CGSize(width: fullSize.width, height: fullSize.height - BarMetrics.growth) }
    override var intrinsicContentSize: NSSize { fittingSize }

    // WHY: The settings row stays on the far side of the picture. Only the host knows on which side the bar landed.
    var isAbovePicture = false { didSet { if oldValue != isAbovePicture { arrange() } } }

    // WHY: The frozen picture lies inside the capture window, but a pin's tools float in a clear panel with only the desktop behind them.
    var vibrancy: HUDVibrancy {
        get { content.rootView.vibrancy }
        set { if content.rootView.vibrancy != newValue { content.rootView.vibrancy = newValue } }
    }

    var pinKeycap: String? {
        get { content.rootView.pinKeycap }
        set { if content.rootView.pinKeycap != newValue { content.rootView.pinKeycap = newValue } }
    }

    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); arrange() }
    override func setFrameOrigin(_ newOrigin: NSPoint) { super.setFrameOrigin(newOrigin); arrange() }
    override func viewDidMoveToSuperview() { super.viewDidMoveToSuperview(); arrange() }
    override func viewDidHide() {
        super.viewDidHide()
        HUDTooltipController.shared.dismissImmediately()
    }

    private func arrange() {
        let full = fullSize, hasBothRows = bounds.height >= full.height
        func place(up: Bool) -> CGRect { CGRect(x: 0, y: up && !hasBothRows ? -BarMetrics.growth : 0, width: full.width, height: full.height) }
        func fits(_ rect: CGRect) -> Bool {
            guard let superview else { return true }
            let box = convert(rect, to: superview)
            return box.minY >= superview.bounds.minY && box.maxY <= superview.bounds.maxY
        }
        let wish = isAbovePicture, up = hasBothRows || fits(place(up: wish)) || !fits(place(up: !wish)) ? wish : !wish
        let clip = superview.map { max(0, convert(CGRect(origin: .zero, size: full), to: $0).maxX - $0.bounds.maxX) } ?? 0
        if content.rootView.growsUp != up || content.rootView.trailingClip != clip {
            var root = content.rootView
            root.growsUp = up
            root.trailingClip = clip
            content.rootView = root
        }
        content.frame = place(up: up)
    }

    var rows: [CGRect] { content.rootView.rows(in: content.frame) }

    // WHY: The settings row lies outside this view, and the empty room beside both rows belongs to the picture below.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview, !isHidden else { return nil }
        let spot = convert(point, from: superview)
        return rows.contains { $0.contains(spot) } ? content.hitTest(spot) ?? content : nil
    }
}

struct AnnotateToolbar: View {
    private enum PrimarySlot: Hashable {
        case tool(AnnotateTool)
        case selectText
        case pickColor
        case translate
        case save
        case pin
        case close
        case copy
        case agent
    }

    let model: AnnotateModel
    let outputs: [SnipOutput]
    let perform: (AnnotateAction) -> Void
    var vibrancy: HUDVibrancy = .withinWindow
    var pinKeycap: String? = "⌘T"
    var growsUp = false
    var trailingClip: CGFloat = 0
    @ViewState private var hoveredSlot: PrimarySlot?
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    private var plan: AnnotateBarPlan { AnnotateBarPlan(model, outputs: outputs) }

    var fullSize: CGSize { BarMetrics.size(plan) }

    private static func primarySlot(for output: SnipOutput) -> PrimarySlot {
        switch output {
        case .text(.translate): .translate
        case .text(.selectText): .selectText
        case .save, .quickSave: .save
        case .pin: .pin
        case .copy: .copy
        case .agent: .agent
        }
    }

    private func isSlotSelected(_ slot: PrimarySlot) -> Bool {
        switch slot {
        case .tool(let base):
            let resolved = base == .pen ? model.brush : base
            return model.tool == resolved || (base == .pen && model.tool == .eraser)
        case .selectText:
            return model.isSelectingText
        case .pickColor:
            return model.isPickingColor
        case .translate, .save, .pin, .close, .copy, .agent:
            return false
        }
    }

    private func slotGeometries(for plan: AnnotateBarPlan) -> [PrimarySlot: (x: CGFloat, width: CGFloat)] {
        var result: [PrimarySlot: (x: CGFloat, width: CGFloat)] = [:]
        var x: CGFloat = 0
        for (index, base) in AnnotateBarPlan.tools.enumerated() {
            if index > 0 { x += BarMetrics.cellGap }
            let slot = PrimarySlot.tool(base)
            result[slot] = (x, BarMetrics.icon)
            x += BarMetrics.icon
        }
        var midSlots: [PrimarySlot] = []
        if plan.canSelectText { midSlots.append(.selectText) }
        if plan.canPickColor { midSlots.append(.pickColor) }
        for item in plan.outputs where item != .copy { midSlots.append(Self.primarySlot(for: item)) }
        let hasEnd = plan.canClose || plan.outputs.contains(.copy)
        if !midSlots.isEmpty || hasEnd { x += BarMetrics.divider }
        for (index, slot) in midSlots.enumerated() {
            if index > 0 { x += BarMetrics.cellGap }
            result[slot] = (x, BarMetrics.icon)
            x += BarMetrics.icon
        }
        return result
    }

    func rows(in bounds: CGRect) -> [CGRect] {
        let plan = plan
        let primaryWidth = BarMetrics.primary(plan)
        let room = BarMetrics.size(plan).width - BarMetrics.margin * 2
        let primaryY = bounds.minY + BarMetrics.margin + (growsUp ? BarMetrics.optionRow + BarMetrics.gap : 0)
        let optionsY = bounds.minY + BarMetrics.margin + (growsUp ? 0 : BarMetrics.row + BarMetrics.gap)
        let primaryRect = CGRect(x: bounds.minX + BarMetrics.margin + room - primaryWidth,
                                 y: primaryY, width: primaryWidth, height: BarMetrics.row)
        guard !plan.options.isEmpty else { return [primaryRect] }
        let optionsRect = CGRect(x: bounds.minX + BarMetrics.margin + optionsStart(plan),
                                 y: optionsY, width: optionsWidth(plan), height: BarMetrics.optionRow)
        return [primaryRect, optionsRect]
    }

    private func optionsWidth(_ plan: AnnotateBarPlan) -> CGFloat {
        BarMetrics.options(plan.options, swatches: swatchColors.count, showsNumber: showsNumber)
    }

    // WHY: The settings begin under the tools they belong to, unless they or a narrow display edge need the leading reserve.
    private func optionsStart(_ plan: AnnotateBarPlan) -> CGFloat {
        let room = BarMetrics.size(plan).width - BarMetrics.margin * 2
        let currentPrimary = BarMetrics.primary(plan)
        return max(0, min(room - currentPrimary, room - trailingClip - optionsWidth(plan)))
    }

    var body: some View {
        let plan = plan, size = BarMetrics.size(plan), motion = reducedMotion ? nil : Theme.Motion.touch
        VStack(alignment: .trailing, spacing: BarMetrics.gap) {
            if growsUp { optionsRow(plan) }
            primary(plan)
            if !growsUp { optionsRow(plan) }
        }
        .padding(BarMetrics.margin)
        .frame(width: size.width, height: size.height, alignment: .topTrailing)
        .animation(motion, value: plan)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(UIStrings.text("Annotation tools", "标注工具"))
        // WHY: Two more buttons would push the bar past twelve. Command-Z does this for the hand, and these do it for VoiceOver.
        .accessibilityActions {
            if model.history.canUndo { Button(UIStrings.text("Undo", "撤销")) { perform(.undo) } }
            if model.history.canRedo { Button(UIStrings.text("Redo", "重做")) { perform(.redo) } }
        }
    }

    private func primary(_ plan: AnnotateBarPlan) -> some View {
        let nonCopy = plan.outputs.filter { $0 != .copy }
        let hasMidGroup = !nonCopy.isEmpty || plan.canSelectText || plan.canPickColor
        let hasClose = plan.canClose
        let hasCopy = plan.outputs.contains(.copy)
        let hasEndGroup = hasClose || hasCopy
        let geometries = slotGeometries(for: plan)
        let activeGlider: (x: CGFloat, width: CGFloat)? = hoveredSlot.flatMap { slot in
            guard !isSlotSelected(slot) else { return nil }
            return geometries[slot]
        }
        return primaryCapsule(glider: activeGlider) {
            HStack(spacing: BarMetrics.cellGap) {
                ForEach(AnnotateBarPlan.tools, id: \.self) { slot in
                    let tool = slot == .pen ? model.brush : slot
                    let primarySlot = PrimarySlot.tool(slot)
                    toolButton(tool, primarySlot: primarySlot,
                               selected: model.tool == tool || slot == .pen && model.tool == .eraser,
                               cellSize: BarMetrics.icon, radius: Theme.HUD.Radius.cell, role: .annotateTier1) {
                        perform(.tool(slot == .pen && model.tool == .eraser ? .eraser : tool))
                    }
                }
            }
            if hasMidGroup || hasEndGroup { primaryDivider }
            if hasMidGroup {
                HStack(spacing: BarMetrics.cellGap) {
                    if plan.canSelectText {
                        hudAction(
                            voiceOver: UIStrings.text("Select Text (⌘)", "选取文字（⌘）"),
                            tooltip: HUDTooltipItem(UIStrings.text("Select Text", "选取文字"), keycap: "⌘"),
                            icon: .selectText,
                            primarySlot: .selectText,
                            selected: model.isSelectingText,
                            cellSize: BarMetrics.icon,
                            radius: Theme.HUD.Radius.cell,
                            tooltipRole: .annotateTier1
                        ) { perform(.toggleSelectText) }
                    }
                    if plan.canPickColor {
                        hudAction(
                            voiceOver: UIStrings.text("Pick color (I)", "取色（I）"),
                            tooltip: HUDTooltipItem(UIStrings.text("Pick color", "取色"), keycap: "I"),
                            icon: .eyedropper,
                            primarySlot: .pickColor,
                            selected: model.isPickingColor,
                            cellSize: BarMetrics.icon,
                            radius: Theme.HUD.Radius.cell,
                            tooltipRole: .annotateTier1
                        ) { perform(.toggleEyedropper) }
                    }
                    ForEach(nonCopy, id: \.hudIcon) { resultButton($0) }
                }
            }
            if hasMidGroup && hasEndGroup { primaryDivider }
            if hasEndGroup {
                HStack(spacing: BarMetrics.confirmGap) {
                    if hasClose {
                        hudAction(
                            voiceOver: UIStrings.text("Close (Esc)", "关闭（Esc）"),
                            tooltip: HUDTooltipItem(UIStrings.text("Close", "关闭"), keycap: "Esc"),
                            icon: .close,
                            primarySlot: .close,
                            buttonRole: .dismiss,
                            cellSize: BarMetrics.icon,
                            radius: Theme.HUD.Radius.cell,
                            tooltipRole: .annotateTier1
                        ) { perform(.close) }
                    }
                    if hasCopy {
                        // WHY: Fixed 38x32pt r:16pt icon-only confirm capsule never renders text so narrow viewports cannot wrap vertically.
                        hudAction(
                            voiceOver: SnipOutput.copy.annotateTitle,
                            tooltip: SnipOutput.copy.tooltipItem(pinKeycap: pinKeycap),
                            icon: SnipOutput.copy.hudIcon,
                            primarySlot: .copy,
                            prominent: true,
                            cellWidth: BarMetrics.confirmWidth,
                            cellSize: BarMetrics.icon,
                            tooltipRole: .annotateTier1
                        ) {
                            perform(.output(.copy))
                        }
                    }
                }
            }
        }
    }

    private func hudAction(
        voiceOver: String,
        tooltip: HUDTooltipItem,
        icon: HUDIconView.Icon,
        primarySlot: PrimarySlot? = nil,
        selected: Bool = false,
        prominent: Bool = false,
        buttonRole: HUDButtonStyle.Role? = nil,
        cellWidth: CGFloat? = nil,
        cellSize: CGFloat,
        radius: CGFloat? = nil,
        tooltipRole: HUDTooltipBarRole,
        action: @escaping () -> Void
    ) -> some View {
        let resolvedRole = buttonRole ?? (prominent ? .primaryKeycap : .standard)
        let usesSharedGlider = primarySlot != nil && resolvedRole == .standard
        let resolvedWidth = cellWidth ?? cellSize
        return Button {
            HUDTooltipController.shared.dismissImmediately()
            action()
        } label: {
            HUDIconView(icon)
                .frame(width: resolvedWidth, height: cellSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(HUDButtonStyle(selected: selected, role: resolvedRole, radius: radius, drawsHover: !usesSharedGlider))
        .onHover { inside in
            guard let primarySlot else { return }
            if inside {
                hoveredSlot = primarySlot
            } else if hoveredSlot == primarySlot {
                hoveredSlot = nil
            }
        }
        .hudTooltip(tooltip, role: tooltipRole)
        .accessibilityLabel(voiceOver)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func resultButton(_ output: SnipOutput) -> some View {
        let slot = Self.primarySlot(for: output)
        return hudAction(
            voiceOver: output.annotateTitle,
            tooltip: output.tooltipItem(pinKeycap: pinKeycap),
            icon: output.hudIcon,
            primarySlot: slot,
            cellSize: BarMetrics.icon,
            radius: Theme.HUD.Radius.cell,
            tooltipRole: .annotateTier1
        ) { perform(.output(output)) }
    }

    private func toolButton(_ tool: AnnotateTool, primarySlot: PrimarySlot? = nil,
                            selected: Bool, cellSize: CGFloat, radius: CGFloat,
                            role: HUDTooltipBarRole, action: @escaping () -> Void) -> some View {
        hudAction(
            voiceOver: UIStrings.text("\(tool.title) (\(tool.letter) or \(tool.rawValue))", "\(tool.title)（\(tool.letter) 或 \(tool.rawValue)）"),
            tooltip: HUDTooltipItem(tool.title, keycap: tool.letter),
            icon: tool.hudIcon,
            primarySlot: primarySlot,
            selected: selected,
            cellSize: cellSize,
            radius: radius,
            tooltipRole: role,
            action: action
        )
        .accessibilityHint(UIStrings.text("Press \(tool.letter) or \(tool.rawValue)", "按 \(tool.letter) 或 \(tool.rawValue)"))
    }

    private func variantButtons(_ variants: [AnnotateVariant]) -> some View {
        HStack(spacing: BarMetrics.cellGap) {
            ForEach(variants, id: \.self) { variant in
                hudAction(
                    voiceOver: variant.title,
                    tooltip: variant.tooltipItem,
                    icon: variant.hudIcon(for: model.subjectTool),
                    selected: model.variant == variant,
                    cellSize: BarMetrics.optionIcon,
                    radius: Theme.HUD.Radius.compactCell,
                    tooltipRole: .annotateTier2
                ) {
                    perform(.choose(variant))
                }
            }
        }
    }

    @ViewBuilder private func optionsRow(_ plan: AnnotateBarPlan) -> some View {
        Group {
            if plan.options.isEmpty {
                Color.clear.frame(width: 1, height: BarMetrics.optionRow)
            } else {
                HStack(spacing: 0) {
                    optionsCapsule {
                        ForEach(plan.options.indices, id: \.self) { index in
                            if index > 0 { optionDivider }
                            option(plan.options[index])
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, optionsStart(plan))
                .transition(.opacity)
            }
        }
    }

    @ViewBuilder private func option(_ option: AnnotateBarPlan.Option) -> some View {
        switch option {
        case .tools(let tools):
            HStack(spacing: BarMetrics.cellGap) {
                ForEach(tools, id: \.self) { tool in
                    // WHY: Arming the armed tool would put it down, but a pressed choice must stay chosen.
                    toolButton(tool, selected: model.tool == tool, cellSize: BarMetrics.optionIcon,
                               radius: Theme.HUD.Radius.compactCell, role: .annotateTier2) {
                        if model.tool != tool { perform(.tool(tool)) }
                    }
                }
            }
        case .variants(let variants):
            variantButtons(variants)
        case .areas:
            HStack(spacing: BarMetrics.cellGap) {
                ForEach(AnnotateArea.allCases, id: \.self) { area in
                    let label = area == .box ? UIStrings.text("Cover a box", "框选遮盖") : UIStrings.text("Cover with a brush", "涂抹遮盖")
                    hudAction(
                        voiceOver: label,
                        tooltip: HUDTooltipItem(label),
                        icon: area == .box ? .outlineSquare : .brushRedact,
                        selected: model.area == area,
                        cellSize: BarMetrics.optionIcon,
                        radius: Theme.HUD.Radius.compactCell,
                        tooltipRole: .annotateTier2
                    ) { perform(.area(area)) }
                }
            }
        case .dims: dims
        case .sizes: sizes
        case .colors: swatches
        }
    }

    private func primaryCapsule(glider: (x: CGFloat, width: CGFloat)?,
                                @ViewBuilder _ content: () -> some View) -> some View {
        let motion = reducedMotion ? nil : Theme.Motion.spring
        return HUDSurface(radius: Theme.HUD.Radius.bar, padding: BarMetrics.inset, vibrancy: vibrancy) {
            HStack(spacing: 0, content: content)
                .background(alignment: .leading) {
                    if let glider {
                        Capsule(style: .continuous)
                            .fill(Theme.HUD.hover)
                            .frame(width: glider.width, height: BarMetrics.icon)
                            .offset(x: glider.x)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        }
        .fixedSize()
        .animation(motion, value: hoveredSlot)
    }

    private func optionsCapsule(@ViewBuilder _ content: () -> some View) -> some View {
        HUDSurface(radius: Theme.HUD.Radius.compactBar, padding: BarMetrics.optionInset, vibrancy: vibrancy, tier: .secondary) {
            HStack(spacing: 0, content: content)
        }
        .fixedSize()
    }

    private var primaryDivider: some View {
        Theme.HUD.divider
            .frame(width: 0.75, height: 15)
            .frame(width: BarMetrics.divider, height: BarMetrics.icon)
    }

    private var optionDivider: some View {
        Theme.HUD.divider
            .frame(width: 0.75, height: 14)
            .frame(width: BarMetrics.optionDivider, height: BarMetrics.optionIcon)
    }

    // WHY: A colour picked from the picture is in no palette. Without its own swatch the user could not see which colour the pen has.
    private var swatchColors: [InkColor] {
        let palette = model.family.palette
        return palette.contains(model.color) ? palette : palette + [model.color]
    }

    private var swatches: some View {
        HStack(spacing: 0) {
            ForEach(swatchColors.indices, id: \.self) { index in
                let color = swatchColors[index], selected = model.color == color
                let name = index < Self.colorNames.count ? Self.colorNames[index] : UIStrings.text("Picked color ", "取到的颜色 ") + color.hexText
                Button {
                    HUDTooltipController.shared.dismissImmediately()
                    perform(.color(color))
                } label: {
                    Color.clear.frame(width: BarMetrics.swatch, height: BarMetrics.optionIcon)
                }
                .buttonStyle(HUDSwatchButtonStyle(color: color, selected: selected, cellWidth: BarMetrics.swatch, cellHeight: BarMetrics.optionIcon))
                .hudTooltip(HUDTooltipItem(name), role: .annotateTier2)
                .accessibilityLabel(name)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    // WHY: The wheel reaches sizes between the three steps. Only then is no step marked, and the number says what the size is.
    private var showsNumber: Bool {
        model.variant == .spotlight ? !AnnotateDim.presets.contains(model.dimAlpha) : !model.family.presets.contains(model.size)
    }

    private var dims: some View {
        HStack(spacing: BarMetrics.cellGap) {
            ForEach(AnnotateDim.presets, id: \.self) { dim in
                let selected = model.dimAlpha == dim, name = UIStrings.text("Dim the rest by \(Self.percent(dim))", "其余部分压暗 \(Self.percent(dim))")
                Button {
                    HUDTooltipController.shared.dismissImmediately()
                    perform(.dim(dim))
                } label: {
                    percentLabel(dim)
                }
                .buttonStyle(HUDButtonStyle(selected: selected, radius: Theme.HUD.Radius.compactCell))
                .hudTooltip(HUDTooltipItem(name, keycap: "[ ]"), role: .annotateTier2)
                .accessibilityLabel(name)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            if showsNumber {
                percentLabel(model.dimAlpha)
                    .foregroundStyle(Theme.HUD.muted)
                    .hudTooltip(HUDTooltipItem(UIStrings.text("Dimming", "压暗程度"), keycap: "[ ]"), role: .annotateTier2)
                    .accessibilityLabel(UIStrings.text("Dimming", "压暗程度"))
                    .accessibilityValue(Self.percent(model.dimAlpha))
            }
        }
    }

    private func percentLabel(_ dim: Double) -> some View {
        Text(verbatim: Self.percent(dim))
            .font(.system(size: Theme.FontSize.xs, weight: .medium).monospacedDigit())
            .fixedSize()
            .frame(width: BarMetrics.percent, height: BarMetrics.optionIcon)
            .contentShape(Rectangle())
    }

    private static func percent(_ dim: Double) -> String { "\(Int((dim * 100).rounded()))%" }

    private var sizes: some View {
        let presets = model.family.presets
        return HStack(spacing: BarMetrics.cellGap) {
            ForEach(presets.indices, id: \.self) { index in
                let size = presets[index], selected = model.size == size, name = Self.sizeNames[index]
                Button {
                    HUDTooltipController.shared.dismissImmediately()
                    perform(.size(size))
                } label: {
                    Group {
                        if model.family == .text {
                            Text("A").font(.system(size: [Theme.FontSize.xs, Theme.FontSize.md, Theme.FontSize.lg][index], weight: .medium))
                        } else {
                            HUDStrokeWeightIcon(index: index)
                        }
                    }
                    .frame(width: BarMetrics.optionIcon, height: BarMetrics.optionIcon)
                    .contentShape(Rectangle())
                }
                .buttonStyle(HUDButtonStyle(selected: selected, radius: Theme.HUD.Radius.compactCell))
                .hudTooltip(HUDTooltipItem(name, keycap: "[ ]"), role: .annotateTier2)
                .accessibilityLabel(name)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            if showsNumber {
                Text(verbatim: "\(Int(model.size.rounded()))")
                    .font(.system(size: Theme.FontSize.xs, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.HUD.muted)
                    .frame(width: BarMetrics.optionIcon, height: BarMetrics.optionIcon)
                    .hudTooltip(HUDTooltipItem(UIStrings.text("Size", "大小"), keycap: "[ ]"), role: .annotateTier2)
                    .accessibilityLabel(UIStrings.text("Size", "大小"))
                    .accessibilityValue("\(Int(model.size.rounded()))")
            }
        }
    }

    private static var sizeNames: [String] {
        [UIStrings.text("Small", "小"), UIStrings.text("Medium", "中"), UIStrings.text("Large", "大")]
    }

    private static var colorNames: [String] {
        [UIStrings.text("Red", "红色"), UIStrings.text("Orange", "橙色"), UIStrings.text("Yellow", "黄色"), UIStrings.text("Green", "绿色"),
         UIStrings.text("Blue", "蓝色"), UIStrings.text("Cyan", "青色"), UIStrings.text("Black", "黑色"), UIStrings.text("White", "白色")]
    }
}

private extension AnnotateTool {
    var letter: String {
        switch self {
        case .rectangle: "R"
        case .ellipse: "O"
        case .line: "A"
        case .pen: "P"
        case .highlighter: "H"
        case .counter: "N"
        case .text: "T"
        case .redact: "M"
        case .eraser: "E"
        }
    }

    var title: String {
        switch self {
        case .rectangle: UIStrings.text("Rectangle", "矩形")
        case .ellipse: UIStrings.text("Ellipse", "椭圆")
        case .line: UIStrings.text("Arrow, line or ruler", "箭头、直线或标尺")
        case .pen: UIStrings.text("Pen", "画笔")
        case .highlighter: UIStrings.text("Highlighter", "荧光笔")
        case .counter: UIStrings.text("Number, double-click to add a note", "编号，双击可写说明")
        case .text: UIStrings.text("Text", "文字")
        case .redact: UIStrings.text("Hide content", "遮盖内容")
        case .eraser: UIStrings.text("Eraser", "橡皮擦")
        }
    }
}

private extension AnnotateVariant {
    var tooltipItem: HUDTooltipItem {
        switch self {
        case .outline: HUDTooltipItem(UIStrings.text("Outline", "空心"), keycap: "Tab")
        case .filled: HUDTooltipItem(UIStrings.text("Filled", "实心"), keycap: "Tab")
        case .spotlight: HUDTooltipItem(UIStrings.text("Spotlight", "聚光"), keycap: "S")
        case .arrow: HUDTooltipItem(UIStrings.text("Arrow", "箭头"), keycap: "A")
        case .curve: HUDTooltipItem(UIStrings.text("Curved arrow", "弧形箭头"), keycap: "Tab")
        case .line: HUDTooltipItem(UIStrings.text("Line", "直线"), keycap: "L")
        case .dimension: HUDTooltipItem(UIStrings.text("Pixel ruler", "像素标尺"), keycap: "D")
        case .mosaic: HUDTooltipItem(UIStrings.text("Mosaic", "马赛克"), keycap: "Tab")
        case .blur: HUDTooltipItem(UIStrings.text("Blur", "模糊"), keycap: "Tab")
        case .solid: HUDTooltipItem(UIStrings.text("Solid cover", "纯色遮盖"), keycap: "Tab")
        case .smartFill: HUDTooltipItem(UIStrings.text("Fill with the background", "用背景色填充"), keycap: "Tab")
        }
    }

    var title: String {
        let name = switch self {
        case .outline: UIStrings.text("Outline", "空心")
        case .filled: UIStrings.text("Filled", "实心")
        case .spotlight: UIStrings.text("Spotlight (S)", "聚光（S）")
        case .arrow: UIStrings.text("Arrow (A)", "箭头（A）")
        case .curve: UIStrings.text("Curved arrow", "弧形箭头")
        case .line: UIStrings.text("Line (L)", "直线（L）")
        case .dimension: UIStrings.text("Pixel ruler (D)", "像素标尺（D）")
        case .mosaic: UIStrings.text("Mosaic", "马赛克")
        case .blur: UIStrings.text("Blur", "模糊")
        case .solid: UIStrings.text("Solid cover", "纯色遮盖")
        case .smartFill: UIStrings.text("Fill with the background", "用背景色填充")
        }
        return UIStrings.text("\(name) — press Tab to change", "\(name)，按 Tab 切换")
    }
}

private extension SnipOutput {
    var annotateTitle: String {
        switch self {
        case .copy: UIStrings.text("Copy and finish (↩)", "复制并完成（↩）")
        case .save: UIStrings.text("Save As… (⌘S)", "另存为…（⌘S）")
        case .quickSave: UIStrings.text("Quick Save (⇧⌘S)", "快速保存（⇧⌘S）")
        case .pin: UIStrings.text("Pin (⌘T)", "贴图（⌘T）")
        case .agent: UIStrings.text("Copy for AI (⇧↩)", "复制给 AI（⇧↩）")
        case .text(.translate): UIStrings.text("Translate", "翻译")
        case .text(.selectText): UIStrings.text("Select Text", "选取文字")
        }
    }

    func tooltipItem(pinKeycap: String?) -> HUDTooltipItem {
        switch self {
        case .copy: HUDTooltipItem(UIStrings.text("Copy and finish", "复制并完成"), keycap: "↩")
        case .save: HUDTooltipItem(UIStrings.text("Save As…", "另存为…"), keycap: "⌘S")
        case .quickSave: HUDTooltipItem(UIStrings.text("Quick Save", "快速保存"), keycap: "⇧⌘S")
        case .pin: HUDTooltipItem(UIStrings.text("Pin", "贴图"), keycap: pinKeycap)
        case .agent: HUDTooltipItem(UIStrings.text("Copy for AI", "复制给 AI"), keycap: "⇧↩")
        case .text(.translate): HUDTooltipItem(UIStrings.text("Translate", "翻译"), keycap: nil)
        case .text(.selectText): HUDTooltipItem(UIStrings.text("Select Text", "选取文字"), keycap: nil)
        }
    }
}
