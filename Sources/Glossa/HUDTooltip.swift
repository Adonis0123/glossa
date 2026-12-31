import AppKit
import CoreGraphics
import Foundation
import GlossaCore
import SwiftUI

struct HUDTooltipItem: Equatable, Sendable {
    let label: String
    let keycap: String?

    init(_ label: String, keycap: String? = nil) {
        self.label = label
        let trimmed = keycap?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.keycap = (trimmed?.isEmpty == false) ? trimmed : nil
    }
}

enum HUDTooltipSide: Equatable, Sendable {
    case above
    case below
}

enum HUDTooltipBarRole: Equatable, Sendable {
    case auto
    case annotateTier1
    case annotateTier2
}

enum HUDTooltipBarContext: Equatable, Sendable {
    case single(barIsAboveAnchor: Bool)
    case tier1WithSubBar(tier2Rect: CGRect, barIsAboveAnchor: Bool)
    case tier2SubBar(tier1Rect: CGRect, barIsAboveAnchor: Bool)
}

struct HUDTooltipPlacementResult: Equatable, Sendable {
    let pillFrame: CGRect
    let panelFrame: CGRect
    let side: HUDTooltipSide
}

// WHY: Pure screen-space placement keeps 7pt bar clearance, flips near screen edges, and guarantees tooltips never cover Tier 2.
enum HUDTooltipPlacement {
    static func resolve(
        pillSize: CGSize,
        buttonRect: CGRect,
        barRect: CGRect,
        context: HUDTooltipBarContext,
        displayBounds: CGRect,
        scale: CGFloat = 2
    ) -> HUDTooltipPlacementResult {
        let clearance = Theme.HUD.Tooltip.barClearance
        let edgeMargin = Theme.HUD.Tooltip.edgeMargin
        let flipThreshold = Theme.HUD.Tooltip.flipThreshold
        let shadowInset = Theme.HUD.Tooltip.shadowInset
        let neededRoom = pillSize.height + clearance + edgeMargin

        var side: HUDTooltipSide
        var effectiveBar = barRect

        switch context {
        case .single(let barIsAboveAnchor):
            let preferred: HUDTooltipSide = barIsAboveAnchor ? .above : .below
            let roomBelow = barRect.minY - displayBounds.minY
            let roomAbove = displayBounds.maxY - barRect.maxY
            if preferred == .below, roomBelow < max(flipThreshold, neededRoom), roomAbove > roomBelow {
                side = .above
            } else if preferred == .above, roomAbove < max(flipThreshold, neededRoom), roomBelow > roomAbove {
                side = .below
            } else {
                side = preferred
            }

        case .tier1WithSubBar(let tier2Rect, _):
            let tier2IsAbove = tier2Rect.midY > barRect.midY
            let preferred: HUDTooltipSide = tier2IsAbove ? .below : .above
            if preferred == .above {
                let roomAbove = displayBounds.maxY - barRect.maxY
                if roomAbove < neededRoom, (tier2Rect.minY - displayBounds.minY) >= neededRoom {
                    side = .below
                    effectiveBar = barRect.union(tier2Rect)
                } else {
                    side = .above
                }
            } else {
                let roomBelow = barRect.minY - displayBounds.minY
                if roomBelow < neededRoom, (displayBounds.maxY - tier2Rect.maxY) >= neededRoom {
                    side = .above
                    effectiveBar = barRect.union(tier2Rect)
                } else {
                    side = .below
                }
            }

        case .tier2SubBar(let tier1Rect, _):
            let tier2IsAbove = barRect.midY >= tier1Rect.midY
            let preferred: HUDTooltipSide = tier2IsAbove ? .above : .below
            if preferred == .below {
                let roomBelow = barRect.minY - displayBounds.minY
                if roomBelow < max(flipThreshold, neededRoom), (displayBounds.maxY - tier1Rect.maxY) >= neededRoom {
                    side = .above
                    effectiveBar = barRect.union(tier1Rect)
                } else {
                    side = .below
                }
            } else {
                let roomAbove = displayBounds.maxY - barRect.maxY
                if roomAbove < max(flipThreshold, neededRoom), (tier1Rect.minY - displayBounds.minY) >= neededRoom {
                    side = .below
                    effectiveBar = barRect.union(tier1Rect)
                } else {
                    side = .above
                }
            }
        }

        let safe = displayBounds.insetBy(dx: edgeMargin, dy: edgeMargin)
        let resolvedScale = max(scale.isFinite && scale > 0 ? scale : 2, 1)
        let rawX = buttonRect.midX - pillSize.width / 2
        let rawY = side == .above
            ? effectiveBar.maxY + clearance
            : effectiveBar.minY - clearance - pillSize.height

        guard !safe.isNull, !safe.isEmpty, !safe.isInfinite,
              safe.origin.x.isFinite, safe.origin.y.isFinite,
              safe.width.isFinite, safe.height.isFinite,
              rawX.isFinite, rawY.isFinite,
              pillSize.width.isFinite, pillSize.height.isFinite else {
            let fallbackX = rawX.isFinite ? (rawX * resolvedScale).rounded() / resolvedScale : 0
            let fallbackY = rawY.isFinite ? (rawY * resolvedScale).rounded() / resolvedScale : 0
            let fallbackSize = CGSize(
                width: pillSize.width.isFinite ? max(0, pillSize.width) : 20,
                height: pillSize.height.isFinite ? max(0, pillSize.height) : Theme.HUD.Tooltip.pillHeight
            )
            let pillFrame = CGRect(origin: CGPoint(x: fallbackX, y: fallbackY), size: fallbackSize)
            return HUDTooltipPlacementResult(
                pillFrame: pillFrame,
                panelFrame: pillFrame.insetBy(dx: -shadowInset, dy: -shadowInset),
                side: side
            )
        }

        let clampedX = min(max(rawX, safe.minX), max(safe.minX, safe.maxX - pillSize.width))
        let clampedY = min(max(rawY, safe.minY), max(safe.minY, safe.maxY - pillSize.height))
        let snappedX = (clampedX * resolvedScale).rounded() / resolvedScale
        let snappedY = (clampedY * resolvedScale).rounded() / resolvedScale

        let pillFrame = CGRect(x: snappedX, y: snappedY, width: pillSize.width, height: pillSize.height)
        let panelFrame = pillFrame.insetBy(dx: -shadowInset, dy: -shadowInset)
        return HUDTooltipPlacementResult(pillFrame: pillFrame, panelFrame: panelFrame, side: side)
    }
}

// WHY: Masks interior shadow pixels out of the 0.96 translucent porcelain/obsidian pill so fill luminance stays untinted.
private struct HUDTooltipShadowCutout: Shape {
    let radius: CGFloat
    let inset: CGFloat

    func path(in rect: CGRect) -> Path {
        let inner = rect.insetBy(dx: inset, dy: inset)
        guard inner.width > 0, inner.height > 0 else { return Path() }
        var path = Path()
        path.addRect(rect)
        path.addPath(RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: inner))
        return path
    }
}

struct HUDTooltipView: View {
    let item: HUDTooltipItem
    var side: HUDTooltipSide = .below
    var presented: Bool = true
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let pillRadius = Theme.HUD.Tooltip.pillRadius
        let pillShape = RoundedRectangle(cornerRadius: pillRadius, style: .continuous)
        let reduces = reduceTransparency || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let highContrast = contrast == .increased || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let outerWidth: CGFloat = highContrast ? 1.0 : Theme.HUD.outerKeylineWidth
        let innerPill = pillShape.inset(by: outerWidth)
        let isDark = colorScheme == .dark
        let fill = (reduces || highContrast) ? Theme.HUD.Tooltip.surfaceOpaque : Theme.HUD.Tooltip.surface
        let slideY: CGFloat = side == .below ? -2 : 2

        HStack(spacing: Theme.HUD.Tooltip.itemGap) {
            Text(item.label)
                .font(.system(size: Theme.HUD.Tooltip.labelFontSize, weight: .medium))
                .foregroundStyle(Theme.HUD.Tooltip.label)
                .lineLimit(1)
                .fixedSize()
            if let keycap = item.keycap {
                keycapBadge(keycap, highContrast: highContrast)
            }
        }
        .padding(.leading, Theme.HUD.Tooltip.leadingPadding)
        .padding(.trailing, item.keycap == nil
            ? Theme.HUD.Tooltip.trailingTextOnlyPadding
            : Theme.HUD.Tooltip.trailingWithKeycapPadding)
        .frame(height: Theme.HUD.Tooltip.pillHeight)
        .background {
            ZStack {
                ZStack {
                    pillShape
                        .fill(Color.black)
                        .shadow(
                            color: Theme.HUD.Tooltip.contactShadowColor,
                            radius: Theme.HUD.Tooltip.contactShadowRadius,
                            x: 0,
                            y: Theme.HUD.Tooltip.contactShadowY
                        )
                    pillShape
                        .fill(Color.black)
                        .shadow(
                            color: Theme.HUD.Tooltip.ambientShadowColor,
                            radius: Theme.HUD.Tooltip.ambientShadowRadius(dark: isDark),
                            x: 0,
                            y: Theme.HUD.Tooltip.ambientShadowY(dark: isDark)
                        )
                }
                .padding(24)
                .mask {
                    HUDTooltipShadowCutout(radius: pillRadius, inset: 24)
                        .fill(style: FillStyle(eoFill: true))
                }
                .padding(-24)
                .allowsHitTesting(false)

                innerPill.fill(fill)
            }
        }
        .overlay {
            if !highContrast {
                innerPill.strokeBorder(Theme.HUD.Tooltip.innerRimGradient, lineWidth: Theme.HUD.innerRimWidth)
            }
            pillShape.strokeBorder(Theme.HUD.Tooltip.outerKeyline, lineWidth: outerWidth)
        }
        .scaleEffect(presented ? 1.0 : 0.98)
        .offset(y: presented ? 0 : slideY)
        .opacity(presented ? 1.0 : 0.0)
        .padding(Theme.HUD.Tooltip.shadowInset)
        .fixedSize()
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func keycapBadge(_ text: String, highContrast: Bool) -> some View {
        let capRadius = Theme.HUD.Tooltip.keycapRadius
        let capShape = RoundedRectangle(cornerRadius: capRadius, style: .continuous)
        let lipHeight = 1 / max(displayScale, 1)
        Text(verbatim: text)
            .font(.system(size: Theme.HUD.Tooltip.keycapFontSize, weight: .semibold).monospacedDigit())
            .foregroundStyle(Theme.HUD.Tooltip.keycapGlyph)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, Theme.HUD.Tooltip.keycapHorizontalPadding)
            .frame(minWidth: Theme.HUD.Tooltip.keycapMinWidth,
                   minHeight: Theme.HUD.Tooltip.keycapHeight,
                   maxHeight: Theme.HUD.Tooltip.keycapHeight)
            .background {
                capShape
                    .fill(Theme.HUD.Tooltip.keycapFill)
                    .overlay(alignment: .bottom) {
                        Rectangle()
                            .fill(Theme.HUD.Tooltip.keycapBottomLip)
                            .frame(height: lipHeight)
                    }
                    .clipShape(capShape)
            }
            .overlay {
                capShape.strokeBorder(Theme.HUD.Tooltip.keycapBorder, lineWidth: highContrast ? 1.0 : 0.5)
            }
    }
}

// WHY: A clear non-interactive child NSPanel prevents NSHostingView/PinBarPanel clipping and never steals mouse or keyboard focus.
final class HUDTooltipPanel: NSPanel {
    init() {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 80, height: 41),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

struct HUDTooltipAnchorSnapshot {
    weak var parentWindow: NSWindow?
    let buttonRect: CGRect
    let barRect: CGRect
    let context: HUDTooltipBarContext
    let displayBounds: CGRect
    let scale: CGFloat
}

@MainActor
final class HUDTooltipController {
    static let shared = HUDTooltipController()

    static let coldDelayNanoseconds: UInt64 = 150_000_000
    static let warmGraceNanoseconds: UInt64 = 280_000_000
    static let exitFadeNanoseconds: UInt64 = 70_000_000
    static let exitFadeDuration: TimeInterval = 0.070
    static let coldEntranceDuration: TimeInterval = 0.110

    enum Phase: Equatable {
        case hidden
        case pending(UUID)
        case visible(UUID, isWarm: Bool)
        case exiting(UUID)
    }

    private(set) var phase: Phase = .hidden
    private(set) var currentItem: HUDTooltipItem?
    private(set) var currentPlacement: HUDTooltipPlacementResult?
    private(set) var lastEntranceWasInstant = false

    var nowNanoseconds: () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }
    var reducesMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    var scheduleAfter: (_ nanoseconds: UInt64, _ action: @escaping @MainActor () -> Void) -> (() -> Void) = { nanoseconds, action in
        let task = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: nanoseconds) } catch { return }
            guard !Task.isCancelled else { return }
            action()
        }
        return { task.cancel() }
    }

    private var cancelScheduled: (() -> Void)?
    private var lastVisibleExitNanoseconds: UInt64?
    private var panelInstance: HUDTooltipPanel?
    private var hostingInstance: NSHostingView<HUDTooltipView>?
    private weak var activeOwnerWindow: NSWindow?
    private var eventMonitor: Any?
    private var windowObservers: [any NSObjectProtocol] = []

    var panel: HUDTooltipPanel? { panelInstance }

    private func ensurePanel() -> (HUDTooltipPanel, NSHostingView<HUDTooltipView>) {
        if let panelInstance, let hostingInstance {
            return (panelInstance, hostingInstance)
        }
        let createdPanel = HUDTooltipPanel()
        let initialView = HUDTooltipView(item: HUDTooltipItem(""), side: .below, presented: true)
        let createdHosting = NSHostingView(rootView: initialView)
        createdPanel.contentView = createdHosting
        panelInstance = createdPanel
        hostingInstance = createdHosting
        return (createdPanel, createdHosting)
    }

    private func isWithinWarmWindow(at now: UInt64) -> Bool {
        switch phase {
        case .visible, .exiting:
            return true
        case .hidden, .pending:
            guard let lastExit = lastVisibleExitNanoseconds else { return false }
            return now >= lastExit && (now - lastExit) <= Self.warmGraceNanoseconds
        }
    }

    func hoverBegan(
        id: UUID,
        item: HUDTooltipItem,
        ownerWindow: NSWindow? = nil,
        resolveAnchor: @escaping @MainActor () -> HUDTooltipAnchorSnapshot?
    ) {
        guard !item.label.isEmpty else { return }
        cancelTimer()
        activeOwnerWindow = ownerWindow
        installEventMonitorIfNeeded()
        let now = nowNanoseconds()
        if isWithinWarmWindow(at: now) {
            present(id: id, item: item, resolveAnchor: resolveAnchor, isWarm: true)
        } else {
            phase = .pending(id)
            cancelScheduled = scheduleAfter(Self.coldDelayNanoseconds) { [weak self] in
                guard let self, self.phase == .pending(id) else { return }
                self.present(id: id, item: item, resolveAnchor: resolveAnchor, isWarm: false)
            }
        }
    }

    func hoverEnded(id: UUID) {
        switch phase {
        case .pending(let activeID) where activeID == id:
            cancelTimer()
            phase = .hidden
            removeEventMonitorIfIdle()

        case .visible(let activeID, _) where activeID == id:
            cancelTimer()
            lastVisibleExitNanoseconds = nowNanoseconds()
            if reducesMotion() {
                phase = .hidden
                hidePanel()
                removeEventMonitorIfIdle()
            } else {
                phase = .exiting(id)
                if let panelInstance {
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = Self.exitFadeDuration
                        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        panelInstance.animator().alphaValue = 0
                    }
                }
                cancelScheduled = scheduleAfter(Self.exitFadeNanoseconds) { [weak self] in
                    guard let self, self.phase == .exiting(id) else { return }
                    self.phase = .hidden
                    self.hidePanel()
                    self.removeEventMonitorIfIdle()
                }
            }

        default:
            break
        }
    }

    func anchorUpdated(
        id: UUID,
        item: HUDTooltipItem,
        resolveAnchor: @escaping @MainActor () -> HUDTooltipAnchorSnapshot?
    ) {
        guard case .visible(let activeID, let isWarm) = phase, activeID == id else { return }
        present(id: id, item: item, resolveAnchor: resolveAnchor, isWarm: isWarm, preserveVisibleState: true)
    }

    func anchorDisappeared(id: UUID) {
        switch phase {
        case .pending(let activeID) where activeID == id,
             .visible(let activeID, _) where activeID == id,
             .exiting(let activeID) where activeID == id:
            dismissImmediately()
        default:
            break
        }
    }

    func dismissIfOwned(by window: NSWindow) {
        if activeOwnerWindow === window || panelInstance?.parent === window {
            dismissImmediately()
        }
    }

    // WHY: Clicks, right-clicks, wheel scrolls, key presses and window dismissal hide the tooltip in 0ms so it never lingers over work.
    func dismissImmediately() {
        cancelTimer()
        lastVisibleExitNanoseconds = nil
        phase = .hidden
        currentItem = nil
        currentPlacement = nil
        activeOwnerWindow = nil
        hidePanel()
        clearWindowObservers()
        removeEventMonitorIfIdle()
    }

    #if DEBUG
    func showImmediately(for trackingView: HUDTooltipTrackingView) {
        guard let item = trackingView.item else { return }
        cancelTimer()
        activeOwnerWindow = trackingView.window
        present(id: trackingView.trackingID, item: item, resolveAnchor: { [weak trackingView] in
            trackingView?.captureSnapshot()
        }, isWarm: true)
    }
    #endif

    func measurePillSize(for item: HUDTooltipItem, appearance: NSAppearance? = nil) -> CGSize {
        let (_, hosting) = ensurePanel()
        if let appearance { hosting.appearance = appearance }
        hosting.rootView = HUDTooltipView(item: item, side: .below, presented: true)
        hosting.layoutSubtreeIfNeeded()
        let raw = hosting.fittingSize
        let inset = Theme.HUD.Tooltip.shadowInset * 2
        return CGSize(
            width: max(20, ceil(raw.width - inset)),
            height: Theme.HUD.Tooltip.pillHeight
        )
    }

    private func present(
        id: UUID,
        item: HUDTooltipItem,
        resolveAnchor: @MainActor () -> HUDTooltipAnchorSnapshot?,
        isWarm: Bool,
        preserveVisibleState: Bool = false
    ) {
        guard let snapshot = resolveAnchor() else {
            dismissImmediately()
            return
        }
        let safe = snapshot.displayBounds.insetBy(dx: Theme.HUD.Tooltip.edgeMargin, dy: Theme.HUD.Tooltip.edgeMargin)
        guard !safe.isNull, !safe.isEmpty, !safe.isInfinite,
              safe.origin.x.isFinite, safe.origin.y.isFinite,
              safe.width.isFinite, safe.height.isFinite else {
            dismissImmediately()
            return
        }
        activeOwnerWindow = snapshot.parentWindow ?? activeOwnerWindow
        let (panel, hosting) = ensurePanel()
        let parentAppearance = snapshot.parentWindow?.effectiveAppearance ?? NSApp?.effectiveAppearance
        panel.appearance = parentAppearance
        hosting.appearance = parentAppearance

        let pillSize = measurePillSize(for: item, appearance: parentAppearance)
        let placement = HUDTooltipPlacement.resolve(
            pillSize: pillSize,
            buttonRect: snapshot.buttonRect,
            barRect: snapshot.barRect,
            context: snapshot.context,
            displayBounds: snapshot.displayBounds,
            scale: snapshot.scale
        )

        currentItem = item
        currentPlacement = placement
        phase = .visible(id, isWarm: isWarm)

        let instant = isWarm || preserveVisibleState || reducesMotion()
        lastEntranceWasInstant = instant

        let targetLevel: Int
        if let parent = snapshot.parentWindow {
            targetLevel = max(parent.level.rawValue + 1, NSWindow.Level.screenSaver.rawValue + 1)
            if panel.parent !== parent {
                panel.parent?.removeChildWindow(panel)
                parent.addChildWindow(panel, ordered: .above)
            }
            observeParentWindow(parent)
        } else {
            targetLevel = NSWindow.Level.screenSaver.rawValue + 1
        }
        // WHY: AppKit resets a child window's level to its parent's level inside addChildWindow; apply targetLevel afterward.
        panel.level = NSWindow.Level(rawValue: targetLevel)

        hosting.rootView = HUDTooltipView(item: item, side: placement.side, presented: instant)
        panel.setFrame(placement.panelFrame, display: true)
        hosting.frame = CGRect(origin: .zero, size: placement.panelFrame.size)
        hosting.layoutSubtreeIfNeeded()
        panel.alphaValue = 1

        #if DEBUG
        if PreviewSnapshots.isRendering {
            if !instant {
                hosting.rootView = HUDTooltipView(item: item, side: placement.side, presented: true)
                hosting.layoutSubtreeIfNeeded()
            }
            return
        }
        #endif

        panel.orderFrontRegardless()
        if !instant {
            withAnimation(.easeOut(duration: Self.coldEntranceDuration)) {
                hosting.rootView = HUDTooltipView(item: item, side: placement.side, presented: true)
            }
        }
    }

    private func hidePanel() {
        clearWindowObservers()
        activeOwnerWindow = nil
        guard let panelInstance else { return }
        panelInstance.parent?.removeChildWindow(panelInstance)
        panelInstance.alphaValue = 0
        panelInstance.orderOut(nil)
    }

    private func cancelTimer() {
        cancelScheduled?()
        cancelScheduled = nil
    }

    private func observeParentWindow(_ parent: NSWindow) {
        clearWindowObservers()
        let center = NotificationCenter.default
        windowObservers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: parent, queue: .main) { [weak self, weak parent] _ in
            MainActor.assumeIsolated {
                guard parent != nil else { return }
                self?.dismissImmediately()
            }
        })
        if parent.canBecomeKey {
            windowObservers.append(center.addObserver(forName: NSWindow.didResignKeyNotification, object: parent, queue: .main) { [weak self, weak parent] _ in
                MainActor.assumeIsolated {
                    guard parent != nil else { return }
                    self?.dismissImmediately()
                }
            })
        }
        windowObservers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self, weak parent] _ in
            MainActor.assumeIsolated {
                guard let parent else { return }
                if !(parent is OverlayWindow) && !(parent is PinBarPanel) && !(parent is SelectionFloatWindow) {
                    self?.dismissImmediately()
                }
            }
        })
    }

    private func clearWindowObservers() {
        let center = NotificationCenter.default
        for observer in windowObservers { center.removeObserver(observer) }
        windowObservers.removeAll()
    }

    private func installEventMonitorIfNeeded() {
        guard eventMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.dismissImmediately() }
            return event
        }
    }

    private func removeEventMonitorIfIdle() {
        guard phase == .hidden, lastVisibleExitNanoseconds == nil, let eventMonitor else { return }
        NSEvent.removeMonitor(eventMonitor)
        self.eventMonitor = nil
    }
}

// WHY: Local NSTrackingArea on each HUD control fires only on button boundary crossings and adds zero work to 5K canvas pointer motion.
final class HUDTooltipTrackingView: NSView {
    let trackingID = UUID()
    var item: HUDTooltipItem? {
        didSet {
            guard item != oldValue else { return }
            if let item {
                HUDTooltipController.shared.anchorUpdated(id: trackingID, item: item) { [weak self] in
                    self?.captureSnapshot()
                }
            } else {
                HUDTooltipController.shared.anchorDisappeared(id: trackingID)
            }
        }
    }
    var role: HUDTooltipBarRole = .auto
    private var trackingAreaRef: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard let item else { return }
        HUDTooltipController.shared.hoverBegan(id: trackingID, item: item, ownerWindow: window) { [weak self] in
            self?.captureSnapshot()
        }
    }

    override func mouseExited(with event: NSEvent) {
        HUDTooltipController.shared.hoverEnded(id: trackingID)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            HUDTooltipController.shared.anchorDisappeared(id: trackingID)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidHide() {
        super.viewDidHide()
        HUDTooltipController.shared.anchorDisappeared(id: trackingID)
    }

    func captureSnapshot() -> HUDTooltipAnchorSnapshot? {
        guard let window, !isHiddenOrHasHiddenAncestor, bounds.width > 0, bounds.height > 0 else { return nil }
        let buttonInWindow = convert(bounds, to: nil)
        let buttonRect = window.convertToScreen(buttonInWindow)
        let screen = window.screen
            ?? NSScreen.screens.first { $0.frame.intersects(window.frame) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let displayBounds: CGRect
        if window is OverlayWindow {
            displayBounds = screen?.frame ?? window.frame
        } else {
            displayBounds = screen?.visibleFrame ?? screen?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        }
        let scale = max(window.backingScaleFactor, 1)

        var cursor: NSView? = superview
        while let current = cursor {
            if let host = current as? AnnotateToolbarHost {
                let rows = host.rows
                func rowInScreen(_ row: CGRect) -> CGRect {
                    window.convertToScreen(host.convert(row, to: nil))
                }
                let tier1 = rows.first.map(rowInScreen) ?? buttonRect
                if role == .annotateTier2, rows.count > 1 {
                    let tier2 = rowInScreen(rows[1])
                    return HUDTooltipAnchorSnapshot(
                        parentWindow: window,
                        buttonRect: buttonRect,
                        barRect: tier2,
                        context: .tier2SubBar(tier1Rect: tier1, barIsAboveAnchor: host.isAbovePicture),
                        displayBounds: displayBounds,
                        scale: scale
                    )
                } else if rows.count > 1 {
                    let tier2 = rowInScreen(rows[1])
                    return HUDTooltipAnchorSnapshot(
                        parentWindow: window,
                        buttonRect: buttonRect,
                        barRect: tier1,
                        context: .tier1WithSubBar(tier2Rect: tier2, barIsAboveAnchor: host.isAbovePicture),
                        displayBounds: displayBounds,
                        scale: scale
                    )
                } else {
                    return HUDTooltipAnchorSnapshot(
                        parentWindow: window,
                        buttonRect: buttonRect,
                        barRect: tier1,
                        context: .single(barIsAboveAnchor: host.isAbovePicture),
                        displayBounds: displayBounds,
                        scale: scale
                    )
                }
            }
            if let overlay = current as? OverlayView {
                let words = overlay.wordsBar
                let barRect = window.convertToScreen(words.convert(words.bounds, to: nil))
                return HUDTooltipAnchorSnapshot(
                    parentWindow: window,
                    buttonRect: buttonRect,
                    barRect: barRect,
                    context: .single(barIsAboveAnchor: overlay.wordsBarIsAboveSelection),
                    displayBounds: displayBounds,
                    scale: scale
                )
            }
            cursor = current.superview
        }

        let root = window.contentView ?? self
        let barRect = window.convertToScreen(root.convert(root.bounds, to: nil))
        let isAbove: Bool
        if let pinBar = window as? PinBarPanel, let parent = pinBar.parent {
            isAbove = pinBar.frame.midY > parent.frame.midY
        } else {
            isAbove = false
        }
        return HUDTooltipAnchorSnapshot(
            parentWindow: window,
            buttonRect: buttonRect,
            barRect: barRect,
            context: .single(barIsAboveAnchor: isAbove),
            displayBounds: displayBounds,
            scale: scale
        )
    }

    static func find(in root: NSView, matching predicate: (HUDTooltipItem) -> Bool) -> HUDTooltipTrackingView? {
        if let tracking = root as? HUDTooltipTrackingView, let item = tracking.item, predicate(item) {
            return tracking
        }
        for subview in root.subviews {
            if let found = find(in: subview, matching: predicate) { return found }
        }
        return nil
    }
}

private struct HUDTooltipAnchorRepresentable: NSViewRepresentable {
    let item: HUDTooltipItem?
    let role: HUDTooltipBarRole

    func makeNSView(context: Context) -> HUDTooltipTrackingView {
        let view = HUDTooltipTrackingView(frame: .zero)
        view.role = role
        view.item = item
        return view
    }

    func updateNSView(_ nsView: HUDTooltipTrackingView, context: Context) {
        nsView.role = role
        nsView.item = item
    }
}

extension View {
    func hudTooltip(_ item: HUDTooltipItem?, role: HUDTooltipBarRole = .auto) -> some View {
        overlay {
            HUDTooltipAnchorRepresentable(item: item, role: role)
                .allowsHitTesting(false)
        }
    }

    func hudTooltip(_ label: String, keycap: String? = nil, role: HUDTooltipBarRole = .auto) -> some View {
        hudTooltip(HUDTooltipItem(label, keycap: keycap), role: role)
    }
}
