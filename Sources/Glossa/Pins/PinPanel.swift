import AppKit
import GlossaCore

// WHY: Borderless and non-activating, so a pin never brings up a Dock icon or takes focus from the app it floats over.
final class PinPanel: NSPanel, PreviewCapturable, PinSurface, NSWindowDelegate {
    // WHY: The border sits outside the picture. Drawing it inside would hide the outermost pixels.
    static let border: CGFloat = 1
    // WHY: Above the menu bar and the Dock, but still below menus and the capture overlay.
    static let raisedLevel = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)

    let pin: PinModel
    let view: PinView
    private let input: PinInput
    private let bar: PinBarPanel
    private let wordsBar: PinBarPanel
    private let lens = PinLensPanel()
    private let raised: @MainActor () -> Void
    private var isPlacing = false
    private var wasThumbnail = false
    private var shownOpacity: Double?
    private var shownGeometry: PinGeometry?
    private(set) var showsLens = false
    private var shift = LoneShift()
    private var isFlattening = false
    private var tookKeysForLens = false
    private var lastMove: ContinuousClock.Instant?
    private var flagsMonitors: [Any] = []
    // WHY: A warp may not be reported at once, and rounding it would lose the half points that single pixels need.
    private var warped: CGPoint?

    init(pin: PinModel, input: PinInput = .live, raised: @escaping @MainActor () -> Void) {
        self.pin = pin
        self.input = input
        self.raised = raised
        view = PinView(pin: pin, input: input)
        bar = PinBarPanel(pin: pin, role: .tools)
        wordsBar = PinBarPanel(pin: pin, role: .words)
        super.init(contentRect: CGRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = false
        acceptsMouseMovedEvents = true
        // WHY: Glossa is almost never the active app while a pin is used.
        allowsToolTipsWhenApplicationIsInactive = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        animationBehavior = .none
        contentView = view
        delegate = self
        makeFirstResponder(view)
        pin.useSample = { [weak self] in self?.useSample() }
        pin.words.changed = { [weak self] in self?.wordsChanged() }
    }

    isolated deinit { stopWatchingFlags() }

    override var canBecomeKey: Bool { !ignoresMouseEvents }
    override var canBecomeMain: Bool { false }
    // WHY: AppKit pushes windows back below the menu bar. A pin may be dragged partly off screen on purpose.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    var windowID: CGWindowID? {
        guard isVisible, isOnActiveSpace, windowNumber > 0 else { return nil }
        return CGWindowID(windowNumber)
    }

    func present(takingKeys: Bool) {
        // WHY: The picture must be complete before the window appears, or the first frame would be empty.
        view.layoutSubtreeIfNeeded()
        displayIfNeeded()
        if takingKeys { makeKeyAndOrderFront(nil) } else { orderFrontRegardless() }
        syncBar()
    }

    func conceal() {
        pointerLeft()
        pin.words.clear()
        bar.leave()
        wordsBar.leave()
        orderOut(nil)
    }

    func dismiss() {
        pointerLeft()
        for bar in [bar, wordsBar] {
            bar.leave()
            bar.close()
        }
        close()
    }

    func reflect() {
        let placement = pin.geometry.placement
        if var last = shownGeometry, last != pin.geometry {
            last.placement.center = placement.center
            // WHY: Dragging changes only the place. Redrawing a full-screen capture on every step would make it lag behind the pointer.
            if last == pin.geometry {
                shownGeometry = last
                place(animated: false)
                return syncBar()
            }
        }
        shownGeometry = pin.geometry
        let spaces: NSWindow.CollectionBehavior = pin.services.preferences().pinsFollowSpaces
            ? [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle] : [.fullScreenAuxiliary, .ignoresCycle]
        if collectionBehavior != spaces { collectionBehavior = spaces }
        let wantsShadow = !placement.isFlushRim
        if hasShadow != wantsShadow {
            hasShadow = wantsShadow
            invalidateShadow()
        }
        if ignoresMouseEvents != placement.passesClicksThrough, !isPreview { passClicks(placement.passesClicksThrough) }
        if shownOpacity != placement.opacity {
            shownOpacity = placement.opacity
            if !isPreview { alphaValue = placement.opacity }
        }
        setAccessibilityLabel(pin.title)
        place(animated: wasThumbnail != placement.isThumbnail)
        wasThumbnail = placement.isThumbnail
        view.sync()
        syncBar()
        if showsLens { updateLens(input.flags()) }
    }

    private func wordsChanged() {
        view.syncWords()
        syncBar()
    }

    // WHY: A key window keeps the keyboard even when it ignores the mouse. Leaving the screen for a moment returns it to the app below.
    private func passClicks(_ passes: Bool) {
        hideLens()
        pin.words.clear()
        ignoresMouseEvents = passes
        if passes { returnKeys() }
    }

    private func returnKeys() {
        guard isKeyWindow else { return }
        orderOut(nil)
        orderFrontRegardless()
    }

    // WHY: The display the pin belongs to. A window that has not moved there yet still reports the one it came from.
    private var displayScale: CGFloat { pin.host?.scale(for: pin) ?? screen?.backingScaleFactor ?? 2 }
    private var snapScale: CGFloat { max(displayScale, pin.contentScale) }

    // WHY: Offscreen panels inherit the host display's scale instead of the pin's own display or content scale.
    func bitmapImageRep() -> NSBitmapImageRep? {
        let bounds = view.bounds, scale = snapScale
        let width = Int((bounds.width * scale).rounded()), height = Int((bounds.height * scale).rounded())
        guard width > 0, height > 0 else { return nil }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?
            .retagging(with: .sRGB)
        rep?.size = bounds.size
        return rep
    }

    private func place(animated: Bool) {
        let wanted: NSWindow.Level = pin.needsRaisedLevel ? Self.raisedLevel : .floating
        if level != wanted, !isPreview { level = wanted }
        let window = PinGeometry.window(for: pin.geometry.frame, scale: snapScale)
        defer { view.insets = window.insets }
        let target = PopoverPlacement.topLeftRect(fromAppKit: window.frame, mainScreenHeight: PinScreen.mainHeight).insetBy(dx: -Self.border, dy: -Self.border)
        guard target != frame else { return }
        isPlacing = true
        if animated, isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            // WHY: The view fits the picture to the window on every frame, so the picture itself grows and shrinks.
            NSAnimationContext.runAnimationGroup({
                $0.duration = 0.16
                $0.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().setFrame(target, display: true)
            }, completionHandler: { MainActor.assumeIsolated { [weak self] in
                self?.place(animated: false)
                self?.settle()
            } })
        } else {
            let isMove = abs(target.width - frame.width) < 0.01 && abs(target.height - frame.height) < 0.01
            if isMove { setFrameOrigin(target.origin) } else { setFrame(target, display: isVisible) }
            isPlacing = false
            if !isMove { settle() }
        }
    }

    private func settle() {
        isPlacing = false
        invalidateShadow()
        view.needsDisplay = true
    }

    private func syncBar() {
        for bar in [bar, wordsBar] {
            guard isVisible, !pin.isHidden else { bar.leave(); continue }
            bar.reflect(below: self)
            if bar.level != level, !isPreview { bar.level = level }
        }
    }

    // WHY: The system can move a pin too, for example when Stage Manager or a preview places it.
    func windowDidMove(_ notification: Notification) {
        guard !isPlacing else { return }
        let shown = PopoverPlacement.topLeftRect(fromAppKit: frame, mainScreenHeight: PinScreen.mainHeight)
        let expected = PinGeometry.window(for: pin.geometry.frame, scale: snapScale).frame
        let dx = shown.midX - expected.midX, dy = shown.midY - expected.midY
        if abs(dx) > 1 || abs(dy) > 1 { pin.change { $0.move(dx: dx, dy: dy) } }
    }

    func windowDidChangeBackingProperties(_ notification: Notification) {
        guard !isPlacing else { return }
        place(animated: false)
        view.needsDisplay = true
    }

    override func becomeKey() {
        super.becomeKey()
        view.isActive = true
        raised()
    }

    override func resignKey() {
        super.resignKey()
        view.isActive = false
        tookKeysForLens = false
        hideLens()
        pin.words.clear()
        pin.endEditing()
    }

    // WHY: Glossa is not the active app while a pin has the keyboard, so its main menu never sees these keys.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, isKeyWindow, handle(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown, .rightMouseDown, .otherMouseDown, .scrollWheel: shift.interrupt()
        default: break
        }
        switch event.type {
        case .keyDown:
            if handle(event) { return }
        case .flagsChanged: flagsChanged(event.modifierFlags)
        case .leftMouseDown, .leftMouseDragged, .leftMouseUp:
            shift.interrupt()
            // WHY: A click says the user wants this pin, so letting go of Option must not hand the keyboard back.
            tookKeysForLens = false
            super.sendEvent(event)
            if showsLens || event.modifierFlags.contains(.option) { updateLens(event.modifierFlags) }
            return
        case .rightMouseDown where !pin.isEditing:
            // WHY: The text layer would show its own menu, which does not know about the pin.
            makeKey()
            return NSMenu.popUpContextMenu(PinMenu.make(for: pin, at: pointer), with: event, for: view)
        default: break
        }
        super.sendEvent(event)
    }

    private var pointer: CGPoint { warped ?? input.pointer() }

    func handle(_ event: NSEvent) -> Bool {
        let command = PinCommand.decide(event, isMagnifying: showsLens)
        if pin.isEditing, let editor = pin.editor {
            // WHY: Escape first cancels an unfinished Chinese word. Only the input method can do that.
            if (firstResponder as? any NSTextInputClient)?.hasMarkedText() == true { return false }
            // WHY: The editor would take Escape for its tool, but selected words come first.
            if command != .escape {
                if editor.handleKey(event) { return true }
                if editor.isEditingText { return false }
            }
            if command == .flushRim || command == .lock { return false }
        }
        guard let command else { return false }
        if event.isARepeat, !command.repeats { return true }
        if case .movePointer(let dx, let dy) = command {
            stepPointer(dx: dx, dy: dy)
            return true
        }
        if pin.isLocked, command.isBlockedWhenLocked || (command == .escape && pin.words.selection == nil && !pin.isEditing && pin.reading == .none) {
            view.showLock()
            return true
        }
        let isZoom = command == .zoomIn || command == .zoomOut
        pin.perform(command, at: isZoom && pin.geometry.frame.contains(pointer) ? pointer : nil)
        if isZoom || command == .reset { view.showZoom() }
        if case .fade = command { view.showOpacity() }
        view.updateCursor(event.modifierFlags)
        return true
    }

    private func stepPointer(dx: CGFloat, dy: CGFloat) {
        let scale = displayScale, from = pointer, frame = pin.geometry.frame
        let next = CGPoint(x: min(max(from.x + dx / scale, frame.minX), frame.maxX - 1 / scale),
                           y: min(max(from.y + dy / scale, frame.minY), frame.maxY - 1 / scale))
        input.warp(next)
        warped = next
        updateLens(input.flags())
    }

    func pointerMoved(_ flags: NSEvent.ModifierFlags) {
        warped = nil
        lastMove = .now
        watchFlags()
        if pin.words.state == .unread, input.isOnTop(self) { pin.words.readIfNeeded() }
        // WHY: Option can already be down when the pointer arrives, and macOS may refuse to report keys pressed in other apps.
        updateLens(flags)
    }

    func pointerEntered(_ flags: NSEvent.ModifierFlags) {
        if input.isOnTop(self) { pin.words.readIfNeeded() }
        pointerMoved(flags)
    }

    func pointerLeft() {
        stopWatchingFlags()
        warped = nil
        hideLens()
    }

    // WHY: Another app or pin has the keyboard while the pointer only rests on a pin, so this window never hears of Option.
    // It listens only while the pointer is inside, and only for modifier keys.
    private func watchFlags() {
        guard flagsMonitors.isEmpty, isVisible else { return }
        let elsewhere = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let flags = event.modifierFlags
            MainActor.assumeIsolated { self?.flagsChanged(flags) }
        }
        let here = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            if let self, !isKeyWindow { flagsChanged(event.modifierFlags) }
            return event
        }
        flagsMonitors = [elsewhere, here].compactMap { $0 }
    }

    private func stopWatchingFlags() {
        flagsMonitors.forEach(NSEvent.removeMonitor)
        flagsMonitors = []
    }

    func flagsChanged(_ flags: NSEvent.ModifierFlags) {
        if showsLens, flags.contains(.option), shift.change(flags) {
            PinLensPanel.format = PinLensPanel.format.next(displayP3: pin.services.preferences().offersDisplayP3)
        }
        updateLens(flags)
        view.updateCursor(flags)
    }

    // WHY: A stroke needs a free view, and Option is a normal key while typing.
    private var canMagnify: Bool { !pin.isEditing || pin.editor?.isEditingText != true && pin.editor?.isDrawing != true }

    func updateLens(_ flags: NSEvent.ModifierFlags) {
        let point = pointer
        guard flags.contains(.option), canMagnify, !ignoresMouseEvents, pin.geometry.frame.contains(point), input.isOnTop(self) else { return hideLens() }
        if !showsLens { shift = LoneShift(flags) }
        showsLens = true
        takeKeysForLens()
        // WHY: A translated picture is already turned and has no ink. The loupe must name the colours in front.
        if let translated = pin.translatedImage { return lens.show(translated, geometry: pin.geometry.asShown, at: point, over: self) }
        if let image = pin.sampledImage { return lens.show(image, geometry: pin.geometry, at: point, over: self) }
        // WHY: Inked pins need one flattening first. Showing the bare pixels meanwhile would reveal what the ink covers.
        lens.hide()
        guard !isFlattening else { return }
        isFlattening = true
        Task { [weak self] in
            let image = await self?.pin.inkedImage()
            guard let self else { return }
            isFlattening = false
            if image != nil, showsLens { updateLens(input.flags()) }
        }
    }

    // WHY: Without the keyboard, C would type into the app below. Someone who types there with the pointer parked on a pin
    // also uses Option, so only a pointer that has just moved takes the keys.
    private func takeKeysForLens() {
        guard isVisible, !isKeyWindow, let lastMove, lastMove.duration(to: .now) < .milliseconds(1500) else { return }
        makeKey()
        tookKeysForLens = true
    }

    private func hideLens() {
        guard showsLens else { return }
        showsLens = false
        lens.hide()
        guard tookKeysForLens else { return }
        tookKeysForLens = false
        if !pin.isEditing { returnKeys() }
    }

    var lensText: String? { lens.colorText }

    private func useSample() {
        guard let sample = lens.sample, let text = lens.colorText else { return }
        if pin.take(sample, as: text) { view.show(UIStrings.text("Pen color ", "画笔颜色 ") + sample.sRGB.hexText) }
    }

    #if DEBUG
    private(set) var isPreview = false
    // WHY: Screenshots stage the window themselves. The ring must show although a staged window is never key.
    func preparePreview(isActive: Bool) {
        reflect()
        view.isActive = isActive
        isPreview = PreviewSnapshots.isRendering
        _ = bar.stage(below: self)
    }
    #else
    private let isPreview = false
    #endif
}

extension PinModel {
    var title: String {
        switch artwork.content {
        case .image: UIStrings.text("Pinned image", "图片贴图")
        case .text: UIStrings.text("Pinned text", "文字贴图")
        case .color: UIStrings.text("Pinned color", "颜色贴图")
        }
    }
}
