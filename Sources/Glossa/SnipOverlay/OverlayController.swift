import AppKit
import GlossaCanvas
import GlossaCapture
import GlossaCore

// WHY: Everything that touches the real screen goes through here, so tests run the same controller without windows.
struct OverlayEnvironment {
    // WHY: `nil` shows no windows. The controller still answers every event.
    var screens: (@MainActor () -> [CGDirectDisplayID: NSScreen])?
    var pointer: @MainActor () -> CGPoint?
    var warp: @MainActor (CGPoint) -> Void
    var ownsOpenPanel: @MainActor () -> Bool
    var keepsWindowsWarm = false
    // WHY: Never activate Glossa here. The app in front would turn gray and back again on every capture.
    var show: @MainActor (_ windows: [OverlayWindow], _ key: OverlayWindow) -> Void = { windows, key in
        for window in windows where window !== key { window.orderFrontRegardless() }
        key.makeKeyAndOrderFront(nil)
        OpenMenus.close()
    }

    static let headless = OverlayEnvironment(screens: nil, pointer: { nil }, warp: { _ in }, ownsOpenPanel: { false })

    @MainActor static let live = OverlayEnvironment(
        screens: {
            Dictionary(NSScreen.screens.compactMap { screen in
                (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { ($0.uint32Value, screen) }
            }) { first, _ in first }
        },
        pointer: {
            let location = NSEvent.mouseLocation
            // WHY: AppKit measures from the bottom of the main display, snapshots from its top.
            return CGPoint(x: location.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - location.y)
        },
        warp: {
            CGWarpMouseCursorPosition($0)
            // WHY: After a warp the system holds the pointer still for a moment unless told otherwise.
            CGAssociateMouseAndMouseCursorPosition(1)
        },
        ownsOpenPanel: { NSApp.windows.contains { $0.isVisible && ($0 is NSSavePanel || $0 is NSColorPanel || $0 is NSFontPanel) } },
        keepsWindowsWarm: true
    )
}

// WHY: Making a window, its tracking area and its layers takes several frames. One set per display is built early and used for every capture.
@MainActor
final class OverlayWindowPool {
    private var idle: [CGDirectDisplayID: OverlayWindow] = [:]

    var count: Int { idle.count }

    func prewarm(_ screens: [CGDirectDisplayID: NSScreen]) {
        for (id, window) in idle where screens[id] == nil {
            window.orderOut(nil)
            window.overlay.unload()
            window.close()
            idle.removeValue(forKey: id)
        }
        for (id, screen) in screens where idle[id] == nil { idle[id] = OverlayWindow(screen: screen, id: id) }
    }

    func take(_ id: CGDirectDisplayID, on screen: NSScreen) -> OverlayWindow {
        let window = idle.removeValue(forKey: id) ?? OverlayWindow(screen: screen, id: id)
        window.fit(screen)
        return window
    }

    // WHY: A frozen 5K picture is about 60 MB. An idle window must not hold on to it, and any temporary double-buffer window closes once one warm window is parked.
    func give(_ window: OverlayWindow) {
        window.orderOut(nil)
        window.overlay.unload()
        let id = window.overlay.display.id
        if let spare = idle[id], spare !== window { spare.close() }
        idle[id] = window
    }
}

@MainActor
final class OverlayController {
    static let outputs: [SnipOutput] = [.copy, .save, .quickSave, .pin, .text(.translate), .agent]
    // WHY: Accessibility answers at most this often. The first question goes out at once, so a resting pointer never waits.
    static let lookupInterval: Duration = .milliseconds(20)
    static let holdDuration: Duration = .milliseconds(120)
    static let lookupSlop: CGFloat = 1.5
    static let noticeDuration: Duration = .milliseconds(1600)

    private struct WordsKey: Equatable {
        var rect: CGRect
        var frame: UUID
    }

    @MainActor
    private struct Draft {
        let editor: any AnnotationEditing
        let loaded: AnnotationDocument
        let selection: CGRect
        let cursor: UUID?
        let id: UUID
        let frame: CaptureFrame
        let reading: (key: WordsKey, task: Task<Void, Never>)?
        let bareWords: (map: TextSelectionMap, frame: CGRect)?
        let naming: @MainActor (AnnotationDocument) -> AnnotationDocument

        var entry: CaptureHistoryRing.Entry? {
            var document = editor.history.current
            guard document.nodes != loaded.nodes else { return nil }
            document.viewport = selection
            return .init(id: cursor ?? id, frame: frame, document: naming(document))
        }
    }

    // WHY: Kept beside the undo history, because an answer that arrives late is not a step the user took.
    private var subjects: [AnnotationNode.ID: (request: UUID, center: CGPoint, found: NamedElement?)] = [:]
    private var subjectTasks: [AnnotationNode.ID: Task<Void, Never>] = [:]

    private(set) var state: OverlayState
    private(set) var editor: (any AnnotationEditing)?
    private(set) var noticePoint = CGPoint.zero
    private let session: SnipSession
    private let services: SnipServices
    private let environment: OverlayEnvironment
    private let pool: OverlayWindowPool
    private var loaded = AnnotationDocument(viewport: .zero)
    private var views: [OverlayView] = []
    private var windows: [OverlayWindow] = []
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    private var flagsMonitors: [Any] = []
    private var lookup: (id: UUID, window: CGWindowID, task: Task<Void, Never>)?
    private var wanted: (point: CGPoint, window: DetectedRegion)?
    private var asked: (point: CGPoint, window: CGWindowID)?
    private var holdTask: Task<Void, Never>?
    private var toolbarSide = OverlaySide()
    private var captionFrame: CGRect?
    private var reading: (key: WordsKey, task: Task<Void, Never>)?
    // WHY: Holds masked words too, so undoing a mask can bring them back. Nothing outside this class may see it.
    private var bareWords: (map: TextSelectionMap, frame: CGRect)?
    private var noticeTask: Task<Void, Never>?
    private var label: (key: WordsKey, text: String)?
    private var done: ((SnipResult) -> Void)?
    // WHY: A press outside the area may be a stray click. The editor waits here, hidden, with every undo step it has.
    private var stash: Draft?
    // WHY: Its ink and toolbar stay on screen until `dismiss`, but nothing may reach it any more.
    private var parked: (any AnnotationEditing)?
    private var isOver = false
    private var toolWatch = 0
    private(set) var isAdjusting = false

    init(session: SnipSession, services: SnipServices, environment: OverlayEnvironment, pool: OverlayWindowPool = OverlayWindowPool()) {
        self.session = session
        self.services = services
        self.environment = environment
        self.pool = pool
        let live = session.frame.displays.map { [$0.displayID.description, "\($0.frame)"] }
        var usable = CaptureHistoryRing(maxEntries: max(session.history.maxEntries, 1), maxBytes: .max)
        // WHY: An earlier capture is shown on today's windows, so it must cover the same displays.
        for entry in session.history.entries where entry.frame.displays.map({ [$0.displayID.description, "\($0.frame)"] }) == live {
            usable.record(entry)
        }
        state = OverlayState(displays: session.frame.displays.map(OverlayDisplay.init), regions: session.regions, history: usable,
                             pointer: environment.pointer(), offersDisplayP3: services.preferences().offersDisplayP3, draftID: session.frame.id)
    }

    private func recalled(_ cursor: UUID?) -> CaptureHistoryRing.Entry? { cursor.flatMap { id in state.history.entries.first { $0.id == id } } }
    private var shownEntry: CaptureHistoryRing.Entry? { recalled(state.cursor) }
    var frame: CaptureFrame { shownEntry?.frame ?? session.frame }
    var holdsWindows: Bool { !windows.isEmpty }

    func begin(tookKeyboard: @escaping @MainActor () -> Void, done: @escaping (SnipResult) -> Void) {
        HUDTooltipController.shared.dismissImmediately()
        self.done = done
        defer { lookUpElements() }
        guard let screens = environment.screens?() else { return }
        for snapshot in session.frame.displays {
            guard let screen = screens[snapshot.displayID] else { continue }
            let window = pool.take(snapshot.displayID, on: screen)
            windows.append(window)
            load(window.overlay, snapshot)
        }
        guard !windows.isEmpty else { return send(.lostFocus) }
        var announced = false
        observe(NotificationCenter.default, NSWindow.didBecomeKeyNotification) { [weak self] note in
            guard let self, !announced, let window = note.object as? OverlayWindow, windows.contains(window) else { return }
            announced = true
            tookKeyboard()
        }
        // WHY: The panels never activate Glossa, so only a real switch to another app means the user left.
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didActivateApplicationNotification) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let self, Self.leaves(activated: app?.processIdentifier, front: front, ownsOpenPanel: environment.ownsOpenPanel()) else { return }
            send(.lostFocus)
        }
        // WHY: The frozen pictures no longer match the displays.
        observe(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification) { [weak self] _ in self?.send(.lostFocus) }
        // WHY: Everything is in place before the windows appear, so the first frame already shows the picture, the frame and the loupe.
        render()
        for window in windows {
            window.overlay.layoutSubtreeIfNeeded()
            window.overlay.displayIfNeeded()
        }
        CATransaction.flush()
        environment.show(windows, windows.first { $0.overlay.display.frame.contains(state.pointer) } ?? windows[0])
        if windows.contains(where: \.isVisible) {
            watchFlags()
            modifiers(NSEvent.modifierFlags, isKeyChange: false)
        }
        refreshCursor()
    }

    // WHY: Non-activating capture panels leave the frontmost app active, so global and local flags monitors guarantee Option/Command loupe and OCR modifiers always arrive.
    private func watchFlags() {
        guard flagsMonitors.isEmpty else { return }
        let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let flags = event.modifierFlags
            MainActor.assumeIsolated { self?.modifiers(flags, isKeyChange: true) }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            if let self, self.windows.allSatisfy({ !$0.isKeyWindow }) {
                self.modifiers(event.modifierFlags, isKeyChange: true)
            }
            return event
        }
        flagsMonitors = [global, local].compactMap { $0 }
    }

    // WHY: News about the app that was already in front can arrive late. It is not a switch.
    nonisolated static func leaves(activated: pid_t?, own: pid_t = getpid(), front: pid_t? = nil, ownsOpenPanel: Bool) -> Bool {
        activated != own && (front == nil || activated != front) && !ownsOpenPanel
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ body: @escaping @MainActor (Notification) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { note in
            nonisolated(unsafe) let note = note
            MainActor.assumeIsolated { body(note) }
        }
        observers.append((center, token))
    }

    @discardableResult
    func attach(_ snapshot: ScreenSnapshot) -> OverlayView {
        let view = OverlayView(display: OverlayDisplay(snapshot))
        load(view, snapshot)
        return view
    }

    private func load(_ view: OverlayView, _ snapshot: ScreenSnapshot) {
        view.load(OverlayDisplay(snapshot), image: snapshot.image)
        view.controller = self
        views.append(view)
    }

    private func stop() {
        isOver = true
        toolWatch += 1
        lookup?.task.cancel()
        subjectTasks.values.forEach { $0.cancel() }
        reading?.task.cancel()
        noticeTask?.cancel()
        holdTask?.cancel()
        (lookup, wanted, reading, bareWords, noticeTask) = (nil, nil, nil, nil, nil)
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        flagsMonitors.forEach(NSEvent.removeMonitor)
        flagsMonitors = []
    }

    // WHY: The windows cover the screen until the next picture or the pin is ready. Closing them here would show the desktop for a moment.
    private func suspend(hidingTools: Bool) {
        HUDTooltipController.shared.dismissImmediately()
        if hidingTools {
            // WHY: Words, shape and tool are all the levels there are. An editor that never runs out must not hang a covered screen.
            for _ in 0..<3 { guard editor?.stepBack() == true else { break } }
            editor?.toolbar.isHidden = true
        } else if state.phase == .ready, !isAdjusting {
            noteEditing()
            placeToolbar()
            if !state.toolbarHidden { editor?.toolbar.layer?.removeAllAnimations(); editor?.toolbar.alphaValue = 1 }
        }
        render()
        stop()
        // WHY: Without an editor every click ends in the overlay's own view, which no longer answers.
        (parked, editor) = (editor, nil)
        for window in windows {
            if window.firstResponder !== window.overlay { window.makeFirstResponder(window.overlay) }
            window.overlay.layoutSubtreeIfNeeded()
            window.overlay.displayIfNeeded()
        }
        CATransaction.flush()
    }

    func dismiss() {
        HUDTooltipController.shared.dismissImmediately()
        stop()
        dropEditor()
        if let parked { remove(parked) }
        if let stash { remove(stash.editor) }
        (parked, stash) = (nil, nil)
        if !windows.isEmpty { NSCursor.arrow.set() }
        windows.forEach(pool.give)
        (windows, views) = ([], [])
    }

    func send(_ event: OverlayEvent) {
        guard !isOver else { return }
        if case .command(.toggleEyedropper) = event, state.phase == .ready, !state.pickingColor, editor?.isEditingText != true {
            while editor?.stepBack() == true {}
        }
        let before = state
        noteEditing()
        let effects = state.handle(event)
        sync(from: before)
        for effect in effects {
            switch effect {
            case .warp(let point): environment.warp(point)
            case .takePenColor: takePenColor()
            case .copyPickedText: copyPickedText()
            case .copyPickedColor: copyPickedColor()
            case .finish(let outcome): return finish(outcome)
            }
        }
        if let notice = state.notice, notice != before.notice { hold(notice) }
        render(isPointerMove: { if case .pointer = event { true } else { false } }())
    }

    private func noteEditing() {
        let now = OverlayEditing(isArmed: editor?.hasTool == true, isTyping: editor?.isEditingText == true, isDrawing: editor?.isDrawing == true)
        if now != state.editing { _ = state.handle(.editing(now)) }
    }

    private func hold(_ notice: OverlayNotice) {
        noticePoint = state.pointer
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            do { try await Task.sleep(for: Self.noticeDuration) } catch { return }
            self?.send(.noticeEnded)
        }
    }

    // WHY: While text is being typed, a click anywhere else only finishes the text. It must not also move or drop the area.
    func press(_ event: OverlayEvent) {
        guard !isOver else { return }
        if let editor, editor.isEditingText { return editor.commitText() }
        send(event)
    }

    // WHY: The words being typed, then the shape, then the tool. Only after those does a right-click reach the area itself.
    func rightClick() {
        guard !isOver else { return }
        if state.phase == .ready, editor?.stepBack() == true { return refresh() }
        send(.rightClick)
    }

    // WHY: Shift is only taken from a real change of keys. A mouse event that reports it late would look like a tap.
    func modifiers(_ flags: NSEvent.ModifierFlags, isKeyChange: Bool) {
        if flags.contains(.option) != state.optionHeld { send(.option(flags.contains(.option))) }
        if flags.contains(.command) != state.commandHeld { send(.commandKey(flags.contains(.command))) }
        // WHY: The press may have been seen only by a mouse event. Its release must still end the lock.
        if isKeyChange, flags.contains(.shift) != shiftHeld || flags.contains(.shift) != state.shiftHeld {
            shiftHeld = flags.contains(.shift)
            send(.shift(shiftHeld))
        }
        // WHY: Shift can already be down when the overlay opens. A drag must still see it.
        if !isKeyChange, flags.contains(.shift) != state.shiftHeld { send(.shiftSeen(flags.contains(.shift))) }
        if isKeyChange, flags.contains(.control) { interruptShift() }
    }

    // WHY: Many keys and clicks end in the editor, the toolbar or nowhere. Each of them still means Shift was not tapped alone.
    func interruptShift() { _ = state.handle(.shiftUsed) }

    private var shiftHeld = false

    func receive(_ action: HotkeyAction) {
        guard !isOver else { return }
        if let editor, editor.isEditingText {
            // WHY: While text is being typed, a shortcut must neither discard it nor send it to an engine. These two keep it.
            guard action == .snip || action == .pin else { return }
            editor.commitForOutput()
        }
        send(.hotkey(action))
    }

    func key(_ event: NSEvent, modifiers: KeyChord.Modifiers) -> Bool {
        HUDTooltipController.shared.dismissImmediately()
        guard !isOver else { return true }
        let command = OverlayKeys.command(keyCode: event.keyCode, modifiers: modifiers)
        // WHY: The editor would spend Escape on its tool. Here one press leaves the capture, and only typing comes first.
        if command == .escape { escape(); return true }
        if state.phase == .ready, editor?.handleKey(event) == true { refresh(); return true }
        // WHY: The event tap ignores a shortcut with an extra modifier, so Option with the pin key arrives here as a plain key.
        // Any other shortcut keeps its exact chord, or an unassigned Option-F6 would send the area to an engine.
        if editor?.isEditingText != true, modifiers.contains(.option),
           session.hotkeys.action(for: KeyChord(keyCode: event.keyCode, modifiers: modifiers.subtracting(.option))) == .pin {
            if !event.isARepeat { send(.pinColor) }
            return true
        }
        guard let command else { return false }
        if command == .toggleEyedropper, event.isARepeat { return true }
        send(.command(command))
        return true
    }

    func escape() {
        guard !isOver else { return }
        if state.phase == .ready, editor?.isEditingText == true, editor?.escape() == true { return refresh() }
        if state.phase == .ready, !state.inked, editor?.stepBack() == true { return refresh() }
        send(.command(.escape))
    }

    private func refresh() {
        guard !isOver else { return }
        let before = state
        noteEditing()
        sync(from: before)
        render()
    }

    private func finish(_ outcome: OverlayOutcome) {
        guard let done else { return }
        self.done = nil
        let result: SnipResult
        // WHY: Text still being typed and a shape still being dragged are work too, whichever way the capture ends.
        editor?.commitForOutput()
        let left = stash?.entry, kept = draft(in: state)?.entry ?? left
        var lost: CaptureHistoryRing.Entry?
        switch outcome {
        case .cancel: result = .cancelled(keeping: kept)
        case .resnip: result = .resnip(keeping: kept)
        case .color: (result, lost) = colorText.map { (.color($0), kept) } ?? (.cancelled(keeping: kept), nil)
        case .pinColor: (result, lost) = sample.map { (.pinColor($0, at: state.aim), kept) } ?? (.cancelled(keeping: kept), nil)
        case .translateText:
            let area = state.pickedRects.reduce(CGRect.null) { $0.union($1) }
            result = text(of: state.picked, in: state.words).map { .translateText($0, at: CGPoint(x: area.midX, y: area.maxY), keeping: kept) }
                ?? .cancelled(keeping: kept)
        case .image(let output, let rect): (result, lost) = (.image(output, entry(rect)), left)
        }
        // WHY: These results have no room for ink left behind on another area or beside the colour.
        if let lost { services.rememberDraft(lost) }
        switch outcome {
        case .resnip where holdsWindows: suspend(hidingTools: false)
        case .image(.pin, _) where holdsWindows: suspend(hidingTools: true)
        default: dismiss()
        }
        done(result)
    }

    // WHY: Asked for only after the last stroke joined the document. A word covered at the last moment must not leave.
    private func text(of picked: TextSelectionMap.Selection?, in words: TextSelectionMap?) -> String? {
        guard let picked, let words, let bareWords, visible(bareWords) == words else { return nil }
        let text = words.text(of: picked)
        return text.isEmpty ? nil : text
    }

    private func copyPickedText() {
        // WHY: Committing ink puts the words down, so they are held here and then checked against the final masks.
        let (picked, words) = (state.picked, state.words)
        editor?.commitForOutput()
        if let text = text(of: picked, in: words) { services.exporter.copy(text) }
    }

    private func copyPickedColor() {
        if let text = colorText { services.exporter.copy(text) }
    }

    private func entry(_ rect: CGRect) -> CaptureHistoryRing.Entry {
        var document = editor?.history.current ?? AnnotationDocument(viewport: rect)
        document.viewport = rect
        return .init(id: state.cursor ?? state.draftID, frame: frame, document: named(document))
    }

    private func named(_ document: AnnotationDocument) -> AnnotationDocument {
        var document = document
        for index in document.nodes.indices {
            guard let known = subjects[document.nodes[index].id] else { continue }
            document.nodes[index].subject = known.found
        }
        return document
    }

    // WHY: An earlier capture shows a screen that is gone, so the apps of today cannot name what is in it.
    private func askForSubjects(in document: AnnotationDocument) {
        guard session.namesControls, state.cursor == nil else { return }
        for node in document.nodes {
            guard case .counter(_, let center) = node.shape, subjects[node.id]?.center != center,
                  let window = session.regions.windows.first(where: { $0.frame.contains(center) }), let id = window.windowID else { continue }
            let request = UUID()
            subjects[node.id] = (request, center, nil)
            subjectTasks[node.id]?.cancel()
            subjectTasks[node.id] = Task { [weak self, detector = services.detector] in
                for attempt in 0..<3 {
                    // WHY: A caret blinks. Asked again a moment later, a field that did not change matches.
                    if attempt > 0 { do { try await Task.sleep(for: .milliseconds(350)) } catch { return } }
                    guard let found = await detector.subject(at: center, in: window), let part = self?.frozen(found.frame, in: id) else { return }
                    // WHY: Asked on both sides of the comparison, so a name the app showed only for a moment is not taken for the one in the picture.
                    guard await detector.stillShows(part.image, at: part.frame), await detector.subject(at: center, in: window) == found else { continue }
                    // WHY: A number can move away and back while its first question is open, so the place alone does not tell the answers apart.
                    guard let self, !isOver, subjects[node.id]?.request == request else { return }
                    return subjects[node.id] = (request, center, found)
                }
            }
        }
    }

    // WHY: Whole pixels, so the same place can be captured again and compared.
    private func frozen(_ frame: CGRect, in window: CGWindowID) -> (image: CGImage, frame: CGRect)? {
        guard !isOver, session.regions.showsAll(of: frame, in: window, on: session.frame.displays.map(\.frame)),
              let screen = session.frame.displays.first(where: { $0.frame.contains(frame) }), let pixels = screen.pixelRect(for: frame),
              let image = screen.image.cropping(to: pixels) else { return nil }
        return (image, ScreenCrop.points(for: pixels, on: screen))
    }

    var colorText: String? { sample.map(state.format.text) }

    private var sample: PixelSample? {
        let display = OverlayGeometry.display(at: state.aim, in: state.displays)
        guard let snapshot = frame.displays.first(where: { $0.displayID == display.id }) else { return nil }
        let pixel = snapshot.pixel(at: state.aim)
        return PixelSample.nearest(in: snapshot.image, x: pixel.x, y: pixel.y)
    }

    private func takePenColor() {
        guard let sample, let editor else { return }
        let taken = editor.setActivePenColor(sample.sRGB)
        _ = state.handle(.penColor(taken ? state.format.label(sample) : nil))
    }

    private func draft(in state: OverlayState) -> Draft? {
        editor.map {
            Draft(editor: $0, loaded: loaded, selection: state.selection, cursor: state.cursor, id: state.draftID,
                  frame: recalled(state.cursor)?.frame ?? session.frame, reading: reading, bareWords: bareWords, naming: named)
        }
    }

    private func hide(_ draft: Draft) {
        stash = draft
        draft.editor.views.forEach { $0.isHidden = true }
        draft.editor.toolbar.isHidden = true
        editor = nil
        show(nil)
        // WHY: Words still being read have nowhere to arrive now. They are asked for again if the area comes back.
        if bareWords == nil { forgetWords() } else { (reading, bareWords) = (nil, nil) }
    }

    private func restore(_ draft: Draft) {
        (editor, loaded) = (draft.editor, draft.loaded)
        if draft.bareWords != nil { (reading, bareWords) = (draft.reading, draft.bareWords) }
        draft.editor.views.forEach { $0.isHidden = false }
        draft.editor.toolbar.isHidden = state.toolbarHidden || draft.editor.toolbar.frame.isEmpty
        placeCaptions()
        noteEditing()
        watchTools()
    }

    private func archive(_ draft: Draft) {
        draft.editor.commitForOutput()
        remove(draft.editor)
        guard let entry = draft.entry else { return }
        state.recordDraft(entry)
        services.rememberDraft(entry)
    }

    private func settleStash() -> Bool {
        guard let stash, state.phase != .dragging else { return false }
        self.stash = nil
        guard state.phase == .ready, stash.id == state.draftID else { archive(stash); return false }
        restore(stash)
        return true
    }

    private func sync(from before: OverlayState) {
        let isRestored = settleStash()
        if state.phase == .ready {
            if state.cursor == nil { session.text?.startIfNeeded() }
            let isDragged = switch state.gesture { case .move, .resize: true; case .words, nil: false }
            if !isRestored, editor == nil || state.cursor != before.cursor {
                makeEditor()
            } else if isDragged {
                if state.selection != before.selection { adjust() }
            } else if isAdjusting || state.selection != before.selection {
                placeEditor()
            }
            if !isAdjusting, state.editing != before.editing { placeToolbar() }
            if state.toolbarHidden != before.toolbarHidden { showToolbar() }
            (editor as? AnnotateEditor)?.model.isSelectingText = state.selectingText
            (editor as? AnnotateEditor)?.model.isPickingColor = state.pickingColor
        } else if let draft = draft(in: before) {
            if state.phase == .dragging {
                hide(draft)
            } else {
                dropEditor()
                archive(draft)
                _ = state.handle(.inked(false))
            }
        }
        readWords()
        let tracksElements = state.phase == .hover
            || (state.phase == .ready && !state.inked && !state.editing.isTyping && !state.pickingColor && state.gesture == nil && !state.selection.contains(state.pointer))
        if !tracksElements {
            stopLookup()
        } else if state.pointer != before.pointer || before.phase != state.phase || state.windowsOnly != before.windowsOnly {
            lookUpElements()
        }
    }

    private func parts(of rect: CGRect) -> [(source: EditorSource, display: OverlayDisplay)] {
        state.displays.compactMap { display in
            let part = rect.intersection(display.frame)
            guard !part.isEmpty, let snapshot = frame.displays.first(where: { $0.displayID == display.id }),
                  let pixels = snapshot.pixelRect(for: part), let image = snapshot.image.cropping(to: pixels) else { return nil }
            return (EditorSource(image: image, frame: part), display)
        }
    }

    private func makeEditor() {
        dropEditor()
        guard let source = parts(of: state.selection).first?.source else { return }
        var document = shownEntry?.document ?? AnnotationDocument(viewport: state.selection)
        document.viewport = state.selection
        loaded = document
        let editor = services.makeEditor(source, document, Self.outputs)
        if let host = editor.toolbar as? AnnotateToolbarHost,
           let customPin = session.hotkeys[.pin],
           customPin != HotkeyMap()[.pin] {
            host.pinKeycap = KeyChordFormatter.string(for: customPin)
        }
        (editor as? AnnotateEditor)?.model.notesBelow = true
        editor.onOutput = { [weak self] in self?.send(.command(.output($0))) }
        // WHY: Escape steps back through words and typing first. The close button always leaves, and the ink still goes to the history.
        (editor as? AnnotateEditor)?.onClose = { [weak self] in self?.send(.lostFocus) }
        (editor as? AnnotateEditor)?.onToggleSelectText = { [weak self] in self?.send(.command(.toggleSelectText)) }
        (editor as? AnnotateEditor)?.onToggleEyedropper = { [weak self] in self?.send(.command(.toggleEyedropper)) }
        (editor as? AnnotateEditor)?.onStateChange = { [weak self, weak editor] in
            guard let self, let editor, self.editor === editor else { return }
            let now = OverlayEditing(isArmed: editor.hasTool, isTyping: editor.isEditingText, isDrawing: editor.isDrawing)
            if now != state.editing { refresh() }
        }
        (editor as? AnnotateEditor)?.model.isSelectingText = state.selectingText
        (editor as? AnnotateEditor)?.model.isPickingColor = state.pickingColor
        // WHY: While a stroke is drawn the canvas gets every mouse event. Without this the next colour would come from where the stroke began.
        (editor as? AnnotateEditor)?.onPointer = { [weak self] in self?.send(.pointer($0)) }
        // WHY: Only work the history does not already hold needs protecting from a stray key.
        editor.onChange = { [weak self, weak editor] in
            // WHY: An editor that was left commits its last stroke too. That says nothing about the area on screen now.
            guard let self, let editor, self.editor === editor else { return }
            // WHY: New ink can cover words, and an undone mask can uncover them.
            if let bareWords { _ = state.handle(.words(visible(bareWords, under: $0), in: bareWords.frame)) }
            send(.inked($0.nodes != loaded.nodes))
            askForSubjects(in: $0)
            if !isAdjusting { placeToolbar() }
        }
        self.editor = editor
        _ = state.handle(.inked(false))
        noteEditing()
        placeEditor()
        showToolbar()
        watchTools()
    }

    // WHY: A tool can be picked in the toolbar, which sends no event here. Its extra row changes the size of the toolbar.
    private func watchTools() {
        guard let editor else { return }
        toolWatch += 1
        withObservationTracking {
            _ = (editor.hasTool, editor.isEditingText, editor.activePenColor)
        } onChange: { [weak self, watch = toolWatch] in
            Task { @MainActor in
                guard let self, self.toolWatch == watch, self.editor != nil else { return }
                self.refresh()
                if !self.isAdjusting { self.placeToolbar() }
                self.watchTools()
            }
        }
    }

    // WHY: Cropping the picture and laying out the toolbar on every step would cost frames. Ink stays where it was drawn,
    // so it is enough to draw it once for the whole display and move only the window through which it shows.
    private func adjust() {
        if !isAdjusting {
            isAdjusting = true
            editor?.toolbar.isHidden = true
            show(nil)
            if let editor, !editor.history.current.nodes.isEmpty { place(editor, on: parts(of: state.desktop)) }
        }
        (editor as? AnnotateEditor)?.setViewport(state.selection)
        views.forEach { $0.clipInk(to: state.selection) }
    }

    private func place(_ editor: any AnnotationEditing, on parts: [(source: EditorSource, display: OverlayDisplay)]) {
        editor.sources = parts.map(\.source)
        for (view, part) in zip(editor.views, parts) {
            guard let host = views.first(where: { $0.display.id == part.display.id }) else { continue }
            if view.superview !== host.ink { host.ink.addSubview(view) }
            view.frame = host.local(part.source.frame)
        }
    }

    private func placeEditor() {
        let parts = parts(of: state.selection)
        guard let editor, !parts.isEmpty else { return }
        views.forEach { $0.clipInk(to: state.selection) }
        place(editor, on: parts)
        (editor as? AnnotateEditor)?.setViewport(state.selection)
        placeToolbar()
        if isAdjusting {
            isAdjusting = false
            showToolbar()
        }
    }

    // WHY: Each display shows its own part, because the area can reach across two of them.
    private func show(_ captions: Captions?, at frame: CGRect = .zero) {
        captionFrame = captions == nil ? nil : frame
        for view in views where captions != nil || view.captions.captions != nil {
            view.captions.captions = captions
            view.captions.frame = view.local(frame)
        }
    }

    private func placeCaptions() {
        guard var document = editor?.history.current else { return show(nil) }
        document.viewport = state.selection
        guard let captions = Captions(Canvas.legible(document, notesBelow: true)) else { return show(nil) }
        // WHY: An area can end on two displays of different height. The strip has to fit on both, or half of it would hang below the shorter one.
        let area = state.selection, edge = CGRect(x: area.minX, y: area.maxY - 1, width: area.width, height: 1)
        // WHY: The last row can fall into the gap below a shorter display. Then the displays that show the rest of the area count.
        let frames = state.displays.map(\.frame), below = frames.filter { $0.intersects(edge) }, ends = below.isEmpty ? frames.filter { $0.intersects(area) } : below
        guard let top = ends.map(\.minY).max(), let bottom = ends.map(\.maxY).min() else { return show(nil) }
        let room = ends.reduce(CGRect.null) { $0.union($1) }
        show(captions, at: OverlayGeometry.strip(captions.size, below: area, in: CGRect(x: room.minX, y: top, width: room.width, height: bottom - top)))
    }

    private func placeToolbar() {
        placeCaptions()
        let middle = OverlayGeometry.display(at: CGPoint(x: state.selection.midX, y: state.selection.midY), in: state.displays)
        guard let editor, let host = views.first(where: { $0.display.id == middle.id }) else { return }
        if editor.toolbar.superview !== host { host.addSubview(editor.toolbar, positioned: .below, relativeTo: host.loupe) }
        let fitting = editor.toolbar.fittingSize, size = fitting == .zero ? editor.toolbar.frame.size : fitting
        let notes = captionFrame.map(host.local), anchor = host.local(state.selection)
        let room = host.bounds.insetBy(dx: 4, dy: 4)
        func place(beside anchor: CGRect, in room: CGRect, clearOf notes: [CGRect] = []) -> CGRect {
            toolbarSide.frame(size, beside: anchor, in: room, scale: host.display.scale, trailing: true, avoiding: notes)
        }
        let frame: CGRect
        var isInside = false
        if let notes {
            // WHY: The settings row opens away from the picture and turns back where it has no room, which would cover the notes.
            // So both rows stand beyond the notes, or both stand inside the area.
            let both = (editor.toolbar as? AnnotateToolbarHost)?.fullSize.height ?? size.height, outer = anchor.union(notes)
            isInside = outer.minY - 8 - both < room.minY && outer.maxY + 8 + both > room.maxY
            let inner = CGRect(x: room.minX, y: anchor.minY, width: room.width, height: anchor.height).intersection(room)
            frame = isInside ? place(beside: anchor, in: inner, clearOf: [notes]) : place(beside: outer, in: room.insetBy(dx: 0, dy: both - size.height), clearOf: [notes])
        } else {
            frame = place(beside: anchor, in: room)
        }
        if editor.toolbar.frame != frame { editor.toolbar.frame = frame }
        (editor.toolbar as? AnnotateToolbarHost)?.isAbovePicture = (frame.midY < anchor.midY) != isInside
    }

    private func showToolbar() {
        guard let toolbar = editor?.toolbar else { return }
        let hides = state.toolbarHidden || toolbar.frame.isEmpty
        guard toolbar.isHidden != hides || !hides else { return }
        toolbar.isHidden = hides
        guard !hides, toolbar.window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return toolbar.alphaValue = 1 }
        toolbar.alphaValue = 0
        NSAnimationContext.runAnimationGroup {
            $0.duration = 0.10
            $0.timingFunction = CAMediaTimingFunction(name: .easeOut)
            toolbar.animator().alphaValue = 1
        }
    }

    private func dropEditor() {
        if let editor { remove(editor) }
        (editor, isAdjusting) = (nil, false)
        show(nil)
    }

    private func remove(_ editor: any AnnotationEditing) {
        editor.views.forEach { $0.removeFromSuperview() }
        editor.toolbar.removeFromSuperview()
    }

    // WHY: The map was made for one rectangle, and the area may have moved since. Masks must be placed against that same rectangle.
    private func visible(_ bare: (map: TextSelectionMap, frame: CGRect), under document: AnnotationDocument? = nil) -> TextSelectionMap {
        guard var document = document ?? editor?.history.current else { return bare.map }
        document.viewport = bare.frame
        return bare.map.hiding(document)
    }

    private func readWords() {
        guard state.phase == .ready, state.gesture == nil else {
            // WHY: Pressing without moving keeps the area, so its words stay too.
            if state.phase != .ready || isAdjusting { forgetWords() }
            return
        }
        guard let live = session.liveText, let crop = ScreenCrop(state.selection, on: frame.displays) else { return }
        let key = WordsKey(rect: state.selection, frame: frame.id)
        if key == reading?.key {
            if state.words == nil, let bareWords { _ = state.handle(.words(visible(bareWords), in: bareWords.frame)) }
            return
        }
        let isStep = reading != nil
        forgetWords()
        let shown = frame
        reading = (key, Task { [weak self] in
            // WHY: A held arrow key passes through many areas. Only the one where it stops is worth reading.
            if isStep { do { try await Task.sleep(for: .milliseconds(80)) } catch { return } }
            guard !Task.isCancelled else { return }
            let answer = live.whenReady(key.rect, of: shown) { [weak self] map in
                guard let self, reading?.key == key else { return }
                bareWords = (map, crop.frame)
                _ = state.handle(.words(visible((map, crop.frame)), in: crop.frame))
                render()
            }
            await withTaskCancellationHandler { await answer.value } onCancel: { answer.cancel() }
        })
    }

    private func forgetWords() {
        reading?.task.cancel()
        (reading, bareWords) = (nil, nil)
    }

    private func stopLookup() {
        lookup?.task.cancel()
        (lookup, wanted, asked) = (nil, nil, nil)
    }

    private func settle() {
        holdTask?.cancel()
        holdTask = nil
        if state.held != nil { send(.elementsSettled) }
    }

    // WHY: Asking an app for its controls can take long. The window highlight works at once, and controls refine it when they arrive.
    // One question is open at a time, and the newest pointer position is the next one asked.
    private func lookUpElements() {
        let canLookUp = state.phase == .hover
            || (state.phase == .ready && !state.inked && !state.editing.isTyping && !state.pickingColor && state.gesture == nil && !state.selection.contains(state.pointer))
        guard canLookUp, !state.windowsOnly, !state.finished,
              let window = state.regions.candidates(at: state.pointer).first(where: { $0.kind == .window }), let id = window.windowID else { stopLookup(); return settle() }
        if state.held == nil {
            holdTask?.cancel()
            holdTask = nil
            // WHY: A resting hand trembles. Inside the same control the answer is already known, but one point across its edge it is not.
            if let asked, asked.window == id, state.candidates.first?.kind == .element, hypot(asked.point.x - state.pointer.x, asked.point.y - state.pointer.y) < Self.lookupSlop { return }
        } else if holdTask == nil {
            holdTask = Task { [weak self] in
                do { try await Task.sleep(for: Self.holdDuration) } catch { return }
                self?.settle()
            }
        }
        // WHY: Another app may be slow to answer. Its question must not hold up the window the pointer is on now.
        if let lookup, lookup.window != id { stopLookup() }
        wanted = (state.pointer, window)
        asked = (state.pointer, id)
        guard lookup == nil else { return }
        let detector = services.detector, run = UUID()
        lookup = (run, id, Task { [weak self] in
            while let next = self?.takeWanted(run) {
                let found = await detector.elements(at: next.point, in: next.window)
                guard !Task.isCancelled else { return }
                self?.receive(found, in: id)
                do { try await Task.sleep(for: Self.lookupInterval) } catch { return }
            }
        })
    }

    // WHY: Every answer is kept, because its frames stay true wherever the pointer went. Only a frame around the pointer can light up.
    private func receive(_ found: [DetectedRegion], in window: CGWindowID) {
        if !found.isEmpty { send(.elements(found, window: window)) }
        if wanted == nil { settle() }
    }

    private func takeWanted(_ run: UUID) -> (point: CGPoint, window: DetectedRegion)? {
        guard lookup?.id == run else { return nil }
        defer { wanted = nil }
        if wanted == nil { lookup = nil }
        return wanted
    }

    // WHY: The pointer moves far more often than the area changes, and counting its pixels again would be wasted work.
    var sizeLabel: String? {
        guard !state.finished, let marquee = state.marquee else { return nil }
        let key = WordsKey(rect: marquee, frame: frame.id)
        if let label, label.key == key { return label.text }
        guard let crop = ScreenCrop(marquee, on: frame.displays) else { return nil }
        let text = UIStrings.Image.regionSize(width: Int(crop.size.width), height: Int(crop.size.height))
        label = (key, text)
        return text
    }

    var noticeText: String? {
        switch state.notice {
        case .noEarlierCaptures: UIStrings.text("No earlier captures", "没有更早的截图")
        case .windowsOnly: UIStrings.text("Windows only", "只识别窗口")
        case .windowsAndControls: UIStrings.text("Windows and controls", "识别窗口和控件")
        case .penColor(let color?): UIStrings.text("Pen color \(color)", "画笔颜色 \(color)")
        case .penColor(nil): UIStrings.text("This tool has no color", "这个工具没有颜色")
        case nil: nil
        }
    }

    // WHY: Layers animate every change by themselves, which would make the frame trail behind the pointer.
    func render(isPointerMove: Bool = false) {
        let label = sizeLabel, notice = noticeText, displays = frame.displays
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for view in views {
            guard let image = displays.first(where: { $0.displayID == view.display.id })?.image else { continue }
            view.render(state, image: image, sizeLabel: label, notice: notice)
        }
        CATransaction.commit()
        refreshCursor(isPointerMove: isPointerMove)
    }

    private func refreshCursor(isPointerMove: Bool = false) {
        views.first { $0.display.frame.contains(state.pointer) }?.updateCursor(isPointerMove: isPointerMove)
    }
}

@MainActor
final class OverlayPresenter: SnipOverlayPresenting {
    private let services: SnipServices
    private let environment: OverlayEnvironment
    private(set) var controller: OverlayController?
    // WHY: This capture has answered, but its windows still cover the screen until `dismiss`.
    private var suspended: OverlayController?
    let pool = OverlayWindowPool()
    private var screenObserver: (any NSObjectProtocol)?

    init(services: SnipServices, environment: OverlayEnvironment = .live) {
        self.services = services
        self.environment = environment
        guard environment.keepsWindowsWarm else { return }
        // WHY: Launch and a display change are busy moments. The windows are built right after them, long before the next shortcut.
        Task { [weak self] in self?.prewarm() }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.prewarm() }
        }
    }

    isolated deinit { if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) } }

    private func prewarm() {
        guard controller == nil, suspended == nil, let screens = environment.screens?() else { return }
        pool.prewarm(screens)
    }

    func run(_ session: SnipSession, tookKeyboard: @escaping @MainActor () -> Void) async -> SnipResult {
        // WHY: One instance serves every capture, so nothing from the last one may survive.
        controller?.send(.lostFocus)
        let controller = OverlayController(session: session, services: services, environment: environment, pool: pool)
        self.controller = controller
        // WHY: The new windows appear above the old ones first, so the desktop never shows between two captures.
        let previous = suspended
        suspended = nil
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<SnipResult, Never>) in
                controller.begin(tookKeyboard: tookKeyboard) { continuation.resume(returning: $0) }
                if let previous {
                    previous.dismiss()
                    if controller.holdsWindows { controller.render() }
                    CATransaction.flush()
                }
                if Task.isCancelled { controller.send(.lostFocus) }
            }
        } onCancel: {
            Task { @MainActor in controller.send(.lostFocus) }
        }
        if self.controller === controller { self.controller = nil }
        if controller.holdsWindows {
            if Task.isCancelled { controller.dismiss() } else { suspended = controller }
        }
        if environment.keepsWindowsWarm { prewarm() }
        return result
    }

    func receive(_ action: HotkeyAction) { controller?.receive(action) }

    func dismiss() {
        suspended?.dismiss()
        suspended = nil
        if environment.keepsWindowsWarm { prewarm() }
    }

    #if DEBUG
    private var previewed: OverlayController?

    // WHY: Fixtures must never capture the screen or install screen-level overlays.
    func preview(_ scene: String) -> NSWindow? {
        // WHY: The narrowest supported display. The full toolbar must fit on it.
        let area = CGRect(x: 0, y: 0, width: 1024, height: 400)
        guard let image = try? StubImages.sample(size: area.size) else { return nil }
        let snapshot = ScreenSnapshot(displayID: 0, frame: area, image: image)
        guard let frame = CaptureFrame(displays: [snapshot]) else { return nil }
        let card = DetectedRegion(kind: .window, frame: CGRect(x: 20, y: 92, width: 520, height: 106), windowID: 1)
        let regions = scene == "snipDetect" ? RegionIndex(windows: [card], displays: [DetectedRegion(kind: .display, frame: area)]) : RegionIndex()
        let words = CGRect(x: 20, y: 92, width: 500, height: 116)
        let live = scene == "snipSelection" ? LiveText(frame: frame, frozen: nil, reader: PreviewWords(area: words)) : nil
        let controller = OverlayController(session: SnipSession(frame: frame, regions: regions, history: CaptureHistoryRing(), liveText: live),
                                           services: services, environment: .headless)
        let view = controller.attach(snapshot)
        switch scene {
        case "snipDetect":
            controller.send(.elements([DetectedRegion(kind: .element, frame: CGRect(x: 28, y: 132, width: 500, height: 30), windowID: 1)], window: 1))
            controller.send(.pointer(CGPoint(x: 300, y: 146)))
        case "snipLoupe":
            controller.send(.mouseDown(CGPoint(x: 26, y: 98), clicks: 1))
            controller.send(.mouseDragged(CGPoint(x: 424, y: 196)))
        case "snipArmed":
            controller.send(.mouseDown(words.origin, clicks: 1))
            controller.send(.mouseUp(CGPoint(x: words.maxX, y: words.maxY)))
            (controller.editor as? AnnotateEditor)?.perform(.tool(.rectangle))
        case "snipNotes":
            controller.send(.mouseDown(words.origin, clicks: 1))
            controller.send(.mouseUp(CGPoint(x: words.maxX, y: words.maxY)))
            (controller.editor as? AnnotateEditor)?.addSampleNotes(in: words)
        case "snipEyedropper":
            let wide = CGRect(x: 20, y: 92, width: 542, height: 116)
            controller.send(.mouseDown(wide.origin, clicks: 1))
            controller.send(.mouseUp(CGPoint(x: wide.maxX, y: wide.maxY)))
            controller.send(.command(.toggleEyedropper))
            controller.send(.pointer(CGPoint(x: 590, y: 68)))
        case "snipSelection":
            controller.send(.mouseDown(words.origin, clicks: 1))
            controller.send(.mouseUp(CGPoint(x: words.maxX, y: words.maxY)))
            Task {
                for _ in 0..<100 where controller.state.words == nil { try? await Task.sleep(for: .milliseconds(10)) }
                controller.send(.mouseDown(CGPoint(x: 160, y: 148), clicks: 1))
                controller.send(.mouseDragged(CGPoint(x: 200, y: 178)))
                controller.send(.mouseUp(CGPoint(x: 200, y: 178)))
            }
        default: controller.send(.pointer(CGPoint(x: 620, y: 60)))
        }
        previewed = controller
        let window = NSWindow(contentRect: area, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        window.contentView = view
        window.title = UIStrings.Menu.snip
        return window
    }
    #endif
}

#if DEBUG
private struct PreviewWords: ImageTextReading {
    var area: CGRect
    func lines(in image: CGImage) async throws -> [RecognizedLine] {
        await MainActor.run { StubImages.screenText(width: StubImages.size.width).lines(in: area) ?? [] }
    }
}
#endif
