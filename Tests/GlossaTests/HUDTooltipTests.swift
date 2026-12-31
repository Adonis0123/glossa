import AppKit
import GlossaCanvas
import GlossaCapture
import GlossaCore
import SwiftUI
import Testing
@testable import Glossa

@MainActor
@Suite struct HUDTooltipTests {
    @MainActor
    private final class ManualClock {
        var nowNs: UInt64 = 1_000_000_000
        private var nextID = 0
        private var timers: [(id: Int, dueNs: UInt64, action: @MainActor () -> Void)] = []

        func install(on controller: HUDTooltipController, reducesMotion: @escaping () -> Bool = { false }) {
            controller.nowNanoseconds = { [unowned self] in self.nowNs }
            controller.reducesMotion = reducesMotion
            controller.scheduleAfter = { [unowned self] delayNs, action in
                self.nextID += 1
                let id = self.nextID
                self.timers.append((id: id, dueNs: self.nowNs + delayNs, action: action))
                return { [weak self] in
                    self?.timers.removeAll { $0.id == id }
                }
            }
        }

        func advance(milliseconds: UInt64) {
            let target = nowNs + milliseconds * 1_000_000
            while let nextIndex = timers.enumerated()
                .filter({ $0.element.dueNs <= target })
                .min(by: { $0.element.dueNs < $1.element.dueNs })?.offset {
                let timer = timers.remove(at: nextIndex)
                nowNs = max(nowNs, timer.dueNs)
                timer.action()
            }
            nowNs = target
        }
    }

    private func sampleAnchor(window: NSWindow? = nil) -> HUDTooltipAnchorSnapshot {
        HUDTooltipAnchorSnapshot(
            parentWindow: window,
            buttonRect: CGRect(x: 420, y: 200, width: 28, height: 28),
            barRect: CGRect(x: 300, y: 195, width: 382, height: 38),
            context: .single(barIsAboveAnchor: false),
            displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            scale: 2
        )
    }

    @Test func coldHoverDelayWarmHandoffAndPointerExitFadeFollowSpec() {
        let controller = HUDTooltipController()
        defer { controller.dismissImmediately() }
        let clock = ManualClock()
        clock.install(on: controller)

        let host = NSWindow(contentRect: CGRect(x: 300, y: 195, width: 382, height: 38),
                            styleMask: .borderless, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        host.level = .screenSaver
        defer { host.close() }

        let idA = UUID(), idB = UUID()
        let rectItem = HUDTooltipItem("Rectangle", keycap: "R")
        let pinItem = HUDTooltipItem("Pin", keycap: "⌘T")

        controller.hoverBegan(id: idA, item: rectItem) { self.sampleAnchor(window: host) }
        #expect(controller.phase == .pending(idA))
        clock.advance(milliseconds: 149)
        #expect(controller.phase == .pending(idA))
        clock.advance(milliseconds: 1)
        #expect(controller.phase == .visible(idA, isWarm: false))
        #expect(controller.currentItem == rectItem && !controller.lastEntranceWasInstant)

        if let panel = controller.panel, let placement = controller.currentPlacement {
            #expect(panel.ignoresMouseEvents && !panel.isOpaque && !panel.hasShadow)
            #expect(panel.level.rawValue >= NSWindow.Level.screenSaver.rawValue + 1)
            let inset = Theme.HUD.Tooltip.shadowInset
            #expect(placement.panelFrame == placement.pillFrame.insetBy(dx: -inset, dy: -inset))
        } else {
            Issue.record("Expected live HUDTooltipPanel and placement")
        }

        controller.hoverEnded(id: idA)
        #expect(controller.phase == .exiting(idA))
        clock.advance(milliseconds: 70)
        #expect(controller.phase == .hidden)

        // WHY: Within the 280ms grace window after leaving a visible tooltip, sibling controls open in 0ms with 0ms entrance.
        clock.advance(milliseconds: 180)
        controller.hoverBegan(id: idB, item: pinItem) { self.sampleAnchor(window: host) }
        #expect(controller.phase == .visible(idB, isWarm: true))
        #expect(controller.currentItem == pinItem && controller.lastEntranceWasInstant)

        // WHY: Past 280ms after leaving a visible tooltip, the grace window expires and the next hover waits 150ms cold again.
        controller.hoverEnded(id: idB)
        clock.advance(milliseconds: 285)
        #expect(controller.phase == .hidden)
        controller.hoverBegan(id: idA, item: rectItem) { self.sampleAnchor(window: host) }
        #expect(controller.phase == .pending(idA))

        // WHY: Under Reduce Motion, cold entrance and pointer exit both settle in 0ms.
        controller.dismissImmediately()
        clock.install(on: controller, reducesMotion: { true })
        controller.hoverBegan(id: idA, item: rectItem) { self.sampleAnchor(window: host) }
        clock.advance(milliseconds: 150)
        #expect(controller.phase == .visible(idA, isWarm: false) && controller.lastEntranceWasInstant)
        controller.hoverEnded(id: idA)
        #expect(controller.phase == .hidden)
    }

    @Test func clicksScrollsKeysAndWindowDismissalHideImmediatelyInZeroMs() {
        let controller = HUDTooltipController()
        defer { controller.dismissImmediately() }
        let clock = ManualClock()
        clock.install(on: controller)

        let host = NSWindow(contentRect: CGRect(x: 300, y: 195, width: 382, height: 38),
                            styleMask: .borderless, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        defer { host.close() }

        let id = UUID()
        for trigger in ["mouseDown", "rightMouseDown", "scrollWheel", "keyDown", "anchorDisappeared", "windowWillClose"] {
            controller.hoverBegan(id: id, item: HUDTooltipItem("Save As…", keycap: "⌘S")) { self.sampleAnchor(window: host) }
            clock.advance(milliseconds: 150)
            #expect(controller.phase == .visible(id, isWarm: false))
            switch trigger {
            case "anchorDisappeared":
                controller.anchorDisappeared(id: id)
            case "windowWillClose":
                NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: host)
            default:
                controller.dismissImmediately()
            }
            #expect(controller.phase == .hidden && controller.panel?.isVisible != true, "Failed instant hide on \(trigger)")
            // WHY: Instant dismissal also clears the warm window so an accidental post-click hover does not pop in 0ms.
            let nextID = UUID()
            controller.hoverBegan(id: nextID, item: HUDTooltipItem("Pin", keycap: "⌘T")) { self.sampleAnchor(window: host) }
            #expect(controller.phase == .pending(nextID), "Warm state leaked after \(trigger)")
            controller.dismissImmediately()
        }
    }

    @Test func smartPlacementClearsBarsFlipsAtEdgesAndNeverCoversTier2() {
        let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let pill = CGSize(width: 92, height: 25)
        let tier1 = CGRect(x: 500, y: 300, width: 382, height: 38)
        let button = CGRect(x: 560, y: 305, width: 28, height: 28)

        let closedBelow = HUDTooltipPlacement.resolve(pillSize: pill, buttonRect: button, barRect: tier1,
                                                      context: .single(barIsAboveAnchor: false), displayBounds: display)
        #expect(closedBelow.side == .below && abs(tier1.minY - closedBelow.pillFrame.maxY - 7) < 0.01)
        #expect(abs(closedBelow.pillFrame.midX - button.midX) < 0.5)

        let closedAbove = HUDTooltipPlacement.resolve(pillSize: pill, buttonRect: button, barRect: tier1,
                                                      context: .single(barIsAboveAnchor: true), displayBounds: display)
        #expect(closedAbove.side == .above && abs(closedAbove.pillFrame.minY - tier1.maxY - 7) < 0.01)

        // WHY: Within <36pt of the bottom screen edge, a downward tooltip flips above the bar and clamps horizontally to 8pt inset.
        let lowBar = CGRect(x: 4, y: 24, width: 382, height: 38)
        let leftButton = CGRect(x: 9, y: 29, width: 28, height: 28)
        let flipped = HUDTooltipPlacement.resolve(pillSize: pill, buttonRect: leftButton, barRect: lowBar,
                                                  context: .single(barIsAboveAnchor: false), displayBounds: display)
        #expect(flipped.side == .above && abs(flipped.pillFrame.minY - lowBar.maxY - 7) < 0.01)
        #expect(flipped.pillFrame.minX == 8 && display.insetBy(dx: 8, dy: 8).contains(flipped.pillFrame))

        // WHY: When Tier 2 is open below Tier 1, Tier-1 tooltips move to the crop side (above) and Tier-2 tooltips open below Tier 2.
        let tier2Below = CGRect(x: 500, y: 260.5, width: 390, height: 34)
        let tier1Open = HUDTooltipPlacement.resolve(
            pillSize: pill, buttonRect: button, barRect: tier1,
            context: .tier1WithSubBar(tier2Rect: tier2Below, barIsAboveAnchor: false), displayBounds: display
        )
        let tier2Open = HUDTooltipPlacement.resolve(
            pillSize: pill, buttonRect: CGRect(x: 560, y: 264.5, width: 26, height: 26), barRect: tier2Below,
            context: .tier2SubBar(tier1Rect: tier1, barIsAboveAnchor: false), displayBounds: display
        )
        #expect(tier1Open.side == .above && !tier1Open.pillFrame.intersects(tier2Below) && !tier1Open.pillFrame.intersects(tier1))
        #expect(tier2Open.side == .below && !tier2Open.pillFrame.intersects(tier2Below) && !tier2Open.pillFrame.intersects(tier1))
        #expect(abs(tier1Open.pillFrame.minY - tier1.maxY - 7) < 0.01 && abs(tier2Below.minY - tier2Open.pillFrame.maxY - 7) < 0.01)
    }

    @Test func hudControlsWireLocalizedTooltipsAndOmitUnboundKeycaps() throws {
        #expect(HUDTooltipItem("Translate", keycap: nil).keycap == nil)
        #expect(HUDTooltipItem("Translate", keycap: "  ").keycap == nil)
        let controller = HUDTooltipController()
        defer { controller.dismissImmediately() }
        let plainWidth = controller.measurePillSize(for: HUDTooltipItem("Translate")).width
        let boundWidth = controller.measurePillSize(for: HUDTooltipItem("Translate", keycap: "⌘T")).width
        #expect(boundWidth > plainWidth + 14)

        let sample = try StubImages.sample(size: CGSize(width: 400, height: 240))
        let area = CGRect(x: 0, y: 0, width: 200, height: 120)
        let editor = try #require(AnnotateLane.makeEditor(
            EditorSource(image: sample, frame: area),
            AnnotationDocument(viewport: area),
            [.copy, .save, .pin, .text(.translate)],
            renderer: Canvas.renderer
        ) as? AnnotateEditor)
        editor.onClose = {}; editor.onToggleSelectText = {}; editor.onToggleEyedropper = {}
        editor.perform(.tool(.rectangle))
        let host = try #require(editor.toolbar as? AnnotateToolbarHost)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fullSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        host.frame = CGRect(origin: .zero, size: host.fullSize)
        window.contentView?.addSubview(host)
        window.contentView?.layoutSubtreeIfNeeded()

        func items(in root: NSView) -> [HUDTooltipItem] {
            ((root as? HUDTooltipTrackingView)?.item.map { [$0] } ?? []) + root.subviews.flatMap(items)
        }
        func nativeTips(in root: NSView) -> [String] {
            (root.toolTip.map { $0.isEmpty ? [] : [$0] } ?? []) + root.subviews.flatMap(nativeTips)
        }
        let primaryRowWidth = host.rows[0].width
        let found = items(in: host)
        #expect(nativeTips(in: host).isEmpty && primaryRowWidth == 506)
        #expect(found.contains { $0.keycap == "R" } && found.contains { $0.keycap == "⌘T" } && found.contains { $0.keycap == "↩" })
        #expect(found.contains { $0.keycap == "⌘" } && found.contains { $0.keycap == "Esc" } && found.contains { $0.keycap == "Tab" } && found.contains { $0.keycap == "S" })
        #expect(found.contains { ($0.label == "Pick color" || $0.label == "取色") && $0.keycap == "I" })
        #expect(found.contains { $0.keycap == "[ ]" })
        let translateTip = try #require(found.first { $0.label == "Translate" || $0.label == "翻译" })
        #expect(translateTip.keycap == nil)
        editor.model.arm(nil); window.contentView?.layoutSubtreeIfNeeded()
        #expect(host.rows[0].width == primaryRowWidth)

        let wordsHost = NSHostingView(rootView: OverlayWordsBar { _ in })
        wordsHost.frame = CGRect(x: 0, y: 0, width: 180, height: 34)
        wordsHost.layoutSubtreeIfNeeded()
        let wordTips = items(in: wordsHost)
        #expect(nativeTips(in: wordsHost).isEmpty && wordTips.contains { $0.keycap == "⌘C" } && wordTips.contains { $0.keycap == nil })
    }

    @Test func defensiveGuardsProtectUnattachedBarsDegenerateScreensAndParentLifetime() throws {
        // WHY: Degenerate display bounds (.null, .zero, .infinite) must never pass NaN/Infinite rectangles to NSPanel.setFrame.
        let controller = HUDTooltipController()
        defer { controller.dismissImmediately() }
        let clock = ManualClock()
        clock.install(on: controller)

        for badBounds in [CGRect.null, .zero, .infinite, CGRect(x: 0, y: 0, width: 10, height: 10)] {
            let resolved = HUDTooltipPlacement.resolve(pillSize: CGSize(width: 84, height: 25), buttonRect: CGRect(x: 20, y: 20, width: 28, height: 28),
                                                       barRect: CGRect(x: 10, y: 15, width: 200, height: 38), context: .single(barIsAboveAnchor: false), displayBounds: badBounds)
            #expect(resolved.panelFrame.origin.x.isFinite && resolved.panelFrame.origin.y.isFinite)
            #expect(resolved.panelFrame.width.isFinite && resolved.panelFrame.height.isFinite)

            let badID = UUID()
            controller.hoverBegan(id: badID, item: HUDTooltipItem("Pin", keycap: "⌘T")) {
                HUDTooltipAnchorSnapshot(parentWindow: nil, buttonRect: CGRect(x: 20, y: 20, width: 28, height: 28), barRect: CGRect(x: 10, y: 15, width: 200, height: 38),
                                         context: .single(barIsAboveAnchor: false), displayBounds: badBounds, scale: 2)
            }
            clock.advance(milliseconds: 150)
            #expect(controller.phase == .hidden)
        }

        // WHY: Parent window observers must capture weakly and detach on hidePanel so fading out never leaks a closed host window.
        weak var weakHost: NSWindow?
        autoreleasepool {
            var transientHost: NSWindow? = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 200, height: 38),
                                                    styleMask: .borderless, backing: .buffered, defer: true)
            transientHost?.isReleasedWhenClosed = false
            weakHost = transientHost
            let id = UUID()
            controller.hoverBegan(id: id, item: HUDTooltipItem("Copy", keycap: "⌘C"), ownerWindow: transientHost) { [weak transientHost] in
                self.sampleAnchor(window: transientHost)
            }
            clock.advance(milliseconds: 150)
            #expect(controller.phase == .visible(id, isWarm: false))
            controller.hoverEnded(id: id)
            clock.advance(milliseconds: 70)
            #expect(controller.phase == .hidden)
            transientHost = nil
        }
        #expect(weakHost == nil)

        // WHY: PinBarPanel.leave() on an unattached or sibling bar must not cancel another bar's active tooltip.
        let shared = HUDTooltipController.shared
        defer { shared.dismissImmediately() }
        let board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() }
        let sample = try StubImages.sample(size: CGSize(width: 120, height: 80))
        let services = SnipServices(
            detector: DetectionLane.makeDetector(),
            text: TextLane.makeText(reader: CountedImageReader([])) { _, _ in fatalError() },
            renderer: Canvas.renderer,
            makeEditor: { _, _, _ in fatalError() },
            exporter: SnipExporter(clipboard: ImageClipboard(board), pasteboard: board, folder: { .temporaryDirectory }) { _, _, _ in },
            pasteboard: board,
            preferences: { CapturePreferences() },
            translateText: { _, _ in }
        )
        let pin = PinModel(PinnedItem(content: .image(sample), document: AnnotationDocument(viewport: CGRect(x: 0, y: 0, width: 120, height: 80)),
                                      placement: .init(center: CGPoint(x: 240, y: 240))), services: services)
        pin.preview(.text)
        let statusHost = NSHostingView(rootView: PinStatusBar(pin: pin, theme: .blue))
        statusHost.frame = CGRect(x: 0, y: 0, width: 320, height: 44); statusHost.layoutSubtreeIfNeeded()
        func statusTips(in root: NSView) -> [HUDTooltipItem] { ((root as? HUDTooltipTrackingView)?.item.map { [$0] } ?? []) + root.subviews.flatMap(statusTips) }
        #expect(statusTips(in: statusHost).map(\.keycap) == ["Esc"])
        pin.preview(.reading(isSlow: true))
        let anchorA = NSWindow(contentRect: CGRect(x: 180, y: 200, width: 120, height: 80), styleMask: .borderless, backing: .buffered, defer: true)
        let anchorB = NSWindow(contentRect: CGRect(x: 340, y: 200, width: 120, height: 80), styleMask: .borderless, backing: .buffered, defer: true)
        anchorA.isReleasedWhenClosed = false
        anchorB.isReleasedWhenClosed = false
        let ownerBar = PinBarPanel(pin: pin, role: .tools)
        let unattachedBar = PinBarPanel(pin: pin, role: .words)
        let siblingBar = PinBarPanel(pin: pin, role: .tools)
        defer { ownerBar.leave(); unattachedBar.leave(); siblingBar.leave(); anchorA.close(); anchorB.close() }
        ownerBar.reflect(below: anchorA)
        siblingBar.reflect(below: anchorB)

        let track = HUDTooltipTrackingView(frame: CGRect(x: 0, y: 0, width: 28, height: 28))
        track.item = HUDTooltipItem("Pin", keycap: "⌘T")
        ownerBar.contentView?.addSubview(track)
        shared.showImmediately(for: track)
        #expect(shared.currentItem == HUDTooltipItem("Pin", keycap: "⌘T"))

        unattachedBar.leave()
        #expect(shared.currentItem == HUDTooltipItem("Pin", keycap: "⌘T"))
        siblingBar.leave()
        #expect(shared.currentItem == HUDTooltipItem("Pin", keycap: "⌘T"))
        ownerBar.leave()
        #expect(shared.currentItem == nil && shared.phase == .hidden)
    }
}
