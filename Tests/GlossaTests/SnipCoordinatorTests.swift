import AppKit
import GlossaCanvas
import GlossaCore
import Synchronization
import Testing
@testable import Glossa
@testable import GlossaCapture

@MainActor
@Suite struct SnipCoordinatorTests {
    @MainActor
    final class Fixture {
        let overlay = LaneOverlaySpy(), pins = StatefulPinBoardSpy(), world = EchoWorld(), shortcuts = CaptureShortcuts()
        let store: SettingsStore, board = NSPasteboard.withUniqueName(), workspace: ImageWorkspace
        var onOpen: ((SnipTextCrop, ImagePurpose, CaptureHead?) -> Void)?
        var onSnapshot: ((SnapshotOptions) throws -> Void)?
        var content: Set<CGWindowID> = []
        var options: [SnapshotOptions] = [], opened: [ImagePurpose] = [], heads: [CaptureHead?] = [], crops: [SnipTextCrop] = [], failures = 0, messages: [(String, String, Bool)] = [], translated: [String] = []
        private(set) var snip: SnipCoordinator!
        private let cleanUp: () -> Void

        init(reader: (any ImageTextReading)? = nil, snapshot: ScreenSnapshot? = nil, readScreen: FrozenText.Read? = nil) throws {
            (store, _, cleanUp) = try temporaryStore(.apple)
            var environment = AppEnvironment.stubbed()
            environment.permissions.isGranted = { _ in true }
            environment.engines = EchoProvider(world: world)
            environment.captureShortcuts = shortcuts
            if let reader { environment.imageText = reader }
            let s: CGFloat = snapshot?.scale ?? (try? StubImages.screenSnapshots().first?.scale) ?? 1; environment.readScreen = readScreen ?? { _ in ScreenText(lines: [RecognizedLine(text: "frozen", box: CGRect(x: 15 * s, y: 15 * s, width: 20 * s, height: 8 * s))]) }
            workspace = ImageWorkspace(environment: environment, store: store, pasteboard: board)
            environment.snapshotScreens = { [weak self] options in
                try await MainActor.run { self?.options.append(options); try self?.onSnapshot?(options) }
                try Task.checkCancellation()
                return try snapshot.map { [$0] } ?? StubImages.screenSnapshots()
            }
            snip = SnipCoordinator(environment: environment, store: store, workspace: workspace, pasteboard: board, actions: .init(
                askForScreenRecording: {}, openText: { [weak self] in self?.crops.append($0); self?.opened.append($1); self?.heads.append($2); self?.onOpen?($0, $1, $2) },
                showFailure: { [weak self] in self?.failures += 1 }, confirm: { [weak self] in self?.messages.append(($0, $1, $2)) },
                translateText: { [weak self] text, _ in self?.translated.append(text) },
                contentWindows: { [weak self] in self?.content ?? [] }
            ), overlay: { [overlay] in overlay.rememberDraft = $0.rememberDraft; return overlay }, pins: { [pins] _ in pins })
        }

        isolated deinit { board.releaseGlobally(); cleanUp() }

        func finish(with result: (SnipSession) async throws -> SnipResult) async throws {
            let task = try #require(snip.start())
            await waitUntil { overlay.finish != nil }
            let result = try await result(try #require(overlay.sessions.last))
            overlay.resume(result)
            await task.value
            #expect(!snip.isBusy)
        }

        func finish(_ output: SnipOutput, nodes: [AnnotationNode] = [], earlier: CaptureFrame? = nil) async throws {
            try await finish { session in
                let frame = earlier ?? session.frame, area = frame.displays[0].frame
                session.text?.startIfNeeded()
                var document = AnnotationDocument(viewport: CGRect(x: area.minX + 10, y: area.minY + 10, width: 40, height: 30))
                document.nodes = nodes
                return .image(output, .init(frame: frame, document: document))
            }
        }
    }

    // WHY: The system must already know Glossa's windows when it lists what to leave out, or the first capture has to list everything again.
    @Test func launchBuildsTheOverlayWindowsBeforeItWarmsTheCapture() async throws {
        guard let screen = NSScreen.screens.first else { return }
        let (store, _, cleanUp) = try temporaryStore(.apple), board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); cleanUp() }
        var environment = AppEnvironment.stubbed(), warmed: [Int] = [], presenter: OverlayPresenter?
        var activeWindows: [OverlayWindow] = [], handoffCovered: [Bool] = []
        let snapshotGate = Mutex((allow: false, fail: false))
        let sample = try StubImages.sample(size: CGSize(width: 160, height: 120)), screenSize = screen.frame.size
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 1
        let pins = StatefulPinBoardSpy()
        environment.permissions.isGranted = { _ in snapshotGate.withLock(\.allow) }
        environment.prewarmScreens = { warmed.append(presenter?.pool.count ?? 0) }
        environment.snapshotScreens = { _ in
            let state = snapshotGate.withLock { $0 }
            guard state.allow else { Issue.record("Launching must not capture the screen"); return [] }
            if state.fail { throw CaptureError.noText }
            return [ScreenSnapshot(displayID: displayID, frame: CGRect(origin: .zero, size: screenSize), image: sample)]
        }
        let baselineOverlayCount = NSApplication.shared.windows.filter { $0 is OverlayWindow }.count
        let snip = SnipCoordinator(environment: environment, store: store, workspace: ImageWorkspace(environment: environment, store: store, pasteboard: board), pasteboard: board,
                                   actions: .init(askForScreenRecording: { Issue.record("Launching must not ask") }, openText: { _, _, _ in }, showFailure: {}, confirm: { _, _, _ in }),
                                   overlay: { services in
            var live = OverlayEnvironment.headless
            (live.screens, live.keepsWindowsWarm) = ({ [displayID: screen] }, true)
            live.show = { windows, _ in
                if !activeWindows.isEmpty { handoffCovered.append(activeWindows.allSatisfy(\.isVisible)) }
                windows.forEach { $0.orderFrontRegardless() }
                activeWindows = windows
            }
            let made = OverlayPresenter(services: services, environment: live)
            presenter = made
            return made
        }, pins: { _ in pins })
        await snip.prewarm().value
        #expect(warmed == [1] && !snip.isBusy)

        snapshotGate.withLock { $0.allow = true }
        let livePresenter = try #require(presenter)
        let runTask = try #require(snip.start())
        for step in 0..<22 {
            await waitUntil { livePresenter.controller != nil }
            let current = try #require(livePresenter.controller)
            let shown = activeWindows
            #expect(!shown.isEmpty && shown.allSatisfy(\.isVisible))
            if step > 0 {
                #expect(NSApplication.shared.windows.filter { ($0 as? OverlayWindow)?.isVisible == true }.count == shown.count)
            }
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: shown[0])
            snip.receive(.snip)
            await waitUntil { livePresenter.controller != nil && livePresenter.controller !== current }
        }
        #expect(handoffCovered.count == 22 && handoffCovered.allSatisfy { $0 })
        let beforeError = activeWindows
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: beforeError[0])
        snapshotGate.withLock { $0.fail = true }
        snip.receive(.snip)
        await runTask.value
        #expect(!snip.isBusy && livePresenter.controller == nil && beforeError.allSatisfy { !$0.isVisible })
        #expect(NSApplication.shared.windows.filter { ($0 as? OverlayWindow)?.isVisible == true }.isEmpty && livePresenter.pool.count == 1)

        snapshotGate.withLock { $0.fail = false }
        activeWindows = []
        let cancelTask = try #require(snip.start())
        await waitUntil { livePresenter.controller != nil }
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: activeWindows[0])
        snip.cancel()
        await cancelTask.value
        #expect(!snip.isBusy && NSApplication.shared.windows.filter { ($0 as? OverlayWindow)?.isVisible == true }.isEmpty && livePresenter.pool.count == 1)
        #expect(NSApplication.shared.windows.filter { $0 is OverlayWindow }.count <= baselineOverlayCount + 1)
    }

    @Test func escapeBelongsToTheTapOnlyUntilTheOverlayHasTheKeyboard() async throws {
        let fixture = try Fixture()
        let task = try #require(fixture.snip.start())
        await waitUntil { fixture.overlay.finish != nil }
        fixture.snip.receive(.pin)
        #expect(fixture.overlay.received.isEmpty)
        let tap = TapContext(keys: HotkeyMap(), isEditable: { false }, handler: { _ in }, capture: fixture.shortcuts)
        let escape = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true))
        escape.flags = []
        fixture.overlay.tookKeyboard?()
        #expect(!tap.handle(escape) && !task.isCancelled)
        for action in [HotkeyAction.snip, .pin, .togglePins, .clickThrough] { fixture.snip.receive(action) }
        #expect(fixture.overlay.received == [.snip, .pin])
        #expect(!task.isCancelled && fixture.snip.isBusy)
        let first = try #require(fixture.overlay.sessions.first), kept = Self.entry(first.frame)
        let draft = CaptureHistoryRing.Entry(id: UUID(), frame: first.frame, document: kept.document)
        fixture.overlay.rememberDraft?(draft)
        #expect(fixture.workspace.history.entries.map(\.id) == [draft.id])
        fixture.store.settings.capture.includesPointer = true
        fixture.onSnapshot = { [unowned fixture] options in
            #expect(options.allowsUnfilteredRect && options.showsPointer && fixture.snip.isBusy)
            #expect(fixture.overlay.dismissals == 0 && fixture.workspace.history.entries.last?.id == kept.id)
            if fixture.options.count == 2 { for _ in 0..<3 { fixture.snip.receive(.snip) } }
        }
        fixture.overlay.resume(.resnip(keeping: kept))
        await waitUntil { !fixture.snip.isBusy || fixture.overlay.finish != nil }
        #expect(fixture.options.map(\.allowsUnfilteredRect) == [false, true, true] && fixture.overlay.dismissals == 0)
        let next = try #require(fixture.overlay.sessions.last)
        #expect(next.frame.id != first.frame.id && next.history.entries.map(\.id) == [draft.id, kept.id])
        #expect(await first.liveText?.read(kept.document.viewport, of: first.frame) == nil)
        #expect(fixture.snip.isBusy && tap.handle(escape) && task.isCancelled)
        fixture.overlay.resume(.cancelled(keeping: nil))
        await task.value
        #expect(!fixture.snip.isBusy && !fixture.shortcuts.cancelCapture() && fixture.failures == 0)
    }

    @Test(arguments: [true, false]) func repeatedSnipsQueueOneTrailingFreezeUnlessEscapeCancelsIt(usesEscape: Bool) async throws {
        let fixture = try Fixture()
        fixture.onSnapshot = { [unowned fixture] _ in
            #expect(fixture.snip.isBusy && fixture.snip.start() == nil)
            guard fixture.options.count == 1 else { return }
            for _ in 0..<4 { fixture.snip.receive(.snip) }
            if usesEscape { #expect(fixture.shortcuts.cancelCapture()) }
        }
        let task = try #require(fixture.snip.start())
        await waitUntil { !fixture.snip.isBusy || fixture.overlay.finish != nil }
        #expect(fixture.options.map(\.allowsUnfilteredRect) == (usesEscape ? [false] : [false, false]))
        #expect(fixture.overlay.sessions.count == (usesEscape ? 0 : 1) && task.isCancelled == usesEscape)
        fixture.overlay.resume(.cancelled(keeping: nil))
        await task.value
        #expect(!fixture.snip.isBusy && !fixture.shortcuts.cancelCapture() && fixture.failures == 0)
        let initial = fixture.options.count
        fixture.onSnapshot = { [unowned fixture] options in
            guard fixture.options.count > initial + 1 else { return }
            #expect(options.allowsUnfilteredRect && fixture.overlay.dismissals == 0)
            if usesEscape { #expect(fixture.shortcuts.cancelCapture()) }
            throw CaptureError.noText
        }
        try await fixture.finish { _ in fixture.overlay.tookKeyboard?(); return .resnip(keeping: nil) }
        #expect(fixture.options.count == initial + 2 && fixture.overlay.dismissals == 1 && fixture.failures == (usesEscape ? 0 : 1))
        #expect(!fixture.snip.isBusy && !fixture.shortcuts.cancelCapture())
    }

    // WHY: The privacy promise of plain captures. A shared helper could start a translation without any visible sign.
    @Test func plainOutputsNeverReachAnEngine() async throws {
        let fixture = try Fixture()
        let folder = FileManager.default.temporaryDirectory.appending(path: "glossa-snip-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        fixture.store.settings.capture.saveFolder = folder.path
        for output in [SnipOutput.copy, .quickSave, .quickSave, .pin, .text(.selectText)] { try await fixture.finish(output) }
        await waitUntil { fixture.board.data(forType: .png) != nil }
        let copied = fixture.board.data(forType: .png)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
        #expect(fixture.pins.items.count == 1 && fixture.shortcuts.context == .hasPins)
        #expect(fixture.opened == [.selectText] && fixture.failures == 0)
        // WHY: An open lookup is on screen like a pin, so the picture must show it too.
        fixture.content = [77]
        try await fixture.finish(.copy)
        #expect(fixture.options.map(\.visibleWindows) == [[], [], [], [], [100], [77, 100]])
        #expect(fixture.options.allSatisfy { !$0.allowsUnfilteredRect })
        #expect(fixture.world.requests.withLock { $0.isEmpty })
        #expect(fixture.workspace.history.entries.count == 6)
        // WHY: None of these left a document to reopen, but six pictures of the screen are still in memory.
        #expect(fixture.workspace.lastCapture == nil && fixture.workspace.retention.title == "6 recent captures kept")
        fixture.store.recentCaptures = .last
        #expect(fixture.workspace.history.entries.count == 1)
        fixture.store.recentCaptures = .off
        #expect(!fixture.workspace.hasCaptures && fixture.workspace.retention.title == "No screenshot yet")
        // WHY: A terminal takes the words and a chat takes the picture, so one copy must hold both, and the path must open.
        let noted = AnnotationNode(shape: .counter(1, center: CGPoint(x: 30, y: 25)), style: AnnotationStyle(color: Theme.Ink.colors[0], lineWidth: 1), note: "Too wide")
        try await fixture.finish(.agent, nodes: [noted])
        await waitUntil { fixture.board.string(forType: .string)?.hasPrefix(folder.path) == true }
        let words = try #require(fixture.board.string(forType: .string)), path = try #require(words.split(separator: "\n").first.map(String.init))
        #expect(FileManager.default.fileExists(atPath: path) && words.contains("1. Too wide") && fixture.world.requests.withLock { $0.isEmpty })
        // WHY: The area is 40 by 30 points. The page is wider and taller, because it also holds the note.
        let page = try #require(fixture.board.data(forType: .png).flatMap(NSBitmapImageRep.init)), plain = try #require(copied.flatMap(NSBitmapImageRep.init))
        #expect(page.pixelsWide == plain.pixelsWide * 6 && page.pixelsHigh > plain.pixelsHigh)
    }

    // WHY: Vision guesses a word from the half a mask leaves visible. This reader always does, on every reading of the picture.
    @Test func aHalfMaskedWordStaysHiddenOnEveryReading() async throws {
        let scale = try #require(StubImages.screenSnapshots().first).scale
        func line(_ text: String, _ y: CGFloat) -> RecognizedLine { .init(text: text, box: CGRect(x: 2 * scale, y: y * scale, width: 30 * scale, height: 6 * scale)) }
        let reader = CountedImageReader([line("PUBLIC", 1), line("CONFIDENTIAL", 12), line("OPEN", 23)])
        let fixture = try Fixture(reader: reader), origin = try #require(StubImages.screenSnapshots().first).frame.origin
        fixture.store.copiesCapturedText = true
        // WHY: The mask starts one point below the word's box, because Vision reports only what it saw of the word.
        let mask = AnnotationNode(shape: .redact(.rect(CGRect(x: origin.x + 10, y: origin.y + 29, width: 40, height: 2)), .solidMask),
                                  style: .init(color: InkColor(hex: 0), lineWidth: 1))
        for purpose in [ImagePurpose.selectText, .translate] {
            try await fixture.finish(.text(purpose), nodes: [mask])
            let crop = try #require(fixture.crops.last)
            let document = fixture.workspace.open(crop.image, cover: crop.cover, origin: .capture, purpose: purpose)
            document.startIfNeeded()
            await waitUntil { document.phase == .selectable || document.phase == .done }
            #expect(document.originalText.contains("PUBLIC") && document.originalText.contains("OPEN") && !document.originalText.contains("CONFIDENTIAL"))
            if purpose == .selectText {
                #expect(fixture.board.string(forType: .string) == document.originalText)
                let reads = reader.reads.withLock { $0 }
                document.close()
                document.reopen()
                document.translateAll()
                await waitUntil { document.phase == .done }
                #expect(document.phase == .done && reader.reads.withLock { $0 } == reads)
            }
            document.close()
        }
        let sent = fixture.world.requests.withLock { $0.map(\.text) }
        #expect(!sent.isEmpty && !sent.contains { $0.contains("CONFIDENTIAL") })
    }

    @Test func aCopyMadeWhileASnipRendersIsKept() async throws {
        let fixture = try Fixture(), area = try #require(StubImages.screenSnapshots().first).frame
        let blur = AnnotationNode(shape: .redact(.rect(area), .blur(radius: 40)), style: .init(color: InkColor(hex: 0), lineWidth: 1))
        async let finished: Void = fixture.finish(.copy, nodes: [blur])
        while !fixture.snip.isBusy { await Task.yield() }
        while fixture.snip.isBusy { await Task.yield() }
        fixture.board.clearContents()
        fixture.board.setString("newer", forType: .string)
        try await finished
        try await Task.sleep(for: .milliseconds(60))
        #expect(fixture.board.string(forType: .string) == "newer" && fixture.board.data(forType: .png) == nil)
    }

    @Test func onlyUneditedTextFromTodaysScreenReusesTheEarlyRead() async throws {
        let fixture = try Fixture(), mask = AnnotationNode(shape: .redact(.rect(CGRect(x: 0, y: 0, width: 900, height: 900)), .solidMask),
                                                          style: .init(color: InkColor(hex: 0), lineWidth: 1))
        try await fixture.finish(.text(.selectText))
        let image = try StubImages.sample()
        #expect(try await fixture.heads.last??.reader.read(image, proofreads: false).lines.map(\.text) == ["frozen"])
        let earlier = try #require(CaptureFrame(displays: StubImages.screenSnapshots()))
        try await fixture.finish(.text(.selectText), earlier: earlier)
        try await fixture.finish(.text(.selectText), nodes: [mask])
        try await fixture.finish(.text(.translate))
        #expect(fixture.heads.count == 4 && fixture.heads.dropFirst().allSatisfy { $0 == nil } && fixture.failures == 0)
    }

    @Test func anEarlierChoiceToKeepNothingSurvivesTheUpgrade() throws {
        let (_, defaults, cleanUp) = try temporaryStore(.apple)
        defer { cleanUp() }
        #expect(SettingsStore(defaults: defaults).recentCaptures == .ten)
        defaults.set(false, forKey: "keepLastCapture")
        #expect(SettingsStore(defaults: defaults).recentCaptures == .off)
    }

    private static func entry(_ frame: CaptureFrame, nodes: [AnnotationNode] = []) -> CaptureHistoryRing.Entry {
        let area = frame.displays[0].frame
        var document = AnnotationDocument(viewport: CGRect(x: area.minX + 5, y: area.minY + 5, width: 60, height: 40))
        document.nodes = nodes
        return .init(frame: frame, document: document)
    }

    @Test func wordsAreReadEarlyForEveryReaderAndFollowThePin() async throws {
        let fixture = try Fixture()
        var placements: [Bool] = []
        fixture.pins.onAdd = { [unowned fixture] in
            #expect(fixture.overlay.dismissals == 0 && fixture.snip.isBusy)
            placements.append($0)
        }
        try await fixture.finish { session in
            let live = try #require(session.liveText), entry = Self.entry(session.frame), area = entry.document.viewport
            #expect(live.ready(in: area, of: session.frame) == nil)
            // WHY: Nothing but the overlay taking the keyboard starts the reading here.
            fixture.overlay.tookKeyboard?()
            await waitUntil { live.ready(in: area, of: session.frame) != nil }
            var heard: [String] = []
            let tasks = (0..<2).map { _ in live.whenReady(area, of: session.frame) { heard.append($0.text(of: $0.all!)) } }
            for task in tasks { await task.value }
            #expect(heard == ["frozen", "frozen"])
            return .image(.pin, entry)
        }
        #expect(placements == [true] && fixture.overlay.dismissals == 1 && !fixture.snip.isBusy)
        var pin = try #require(fixture.pins.items.last)
        #expect(try #require(pin.selectableText?.all.map { pin.selectableText!.text(of: $0) }) == "frozen")
        pin.document.nodes = [AnnotationNode(shape: .redact(.rect(pin.document.viewport), .mosaic(block: 8)), style: .init(color: InkColor(hex: 0), lineWidth: 1))]
        #expect(pin.selectableText?.isEmpty == true && fixture.world.requests.withLock { $0.isEmpty })
        #expect(fixture.workspace.history.entries.count == 1)
        try await fixture.finish { .image(.pin, .init(frame: $0.frame, document: .init(viewport: .zero))) }
        #expect(fixture.failures == 1 && fixture.overlay.dismissals == 2 && placements == [true] && !fixture.snip.isBusy)
    }

    // WHY: The overlay may show an earlier capture. Words read from today's screen must not land on it.
    @Test func anEarlierCaptureReadsItsOwnPixels() async throws {
        let reader = CountedImageReader([RecognizedLine(text: "earlier", box: CGRect(x: 4, y: 4, width: 40, height: 16))])
        let fixture = try Fixture(reader: reader), earlier = try #require(CaptureFrame(displays: StubImages.screenSnapshots()))
        try await fixture.finish { session in
            let live = try #require(session.liveText), entry = Self.entry(earlier)
            session.text?.startIfNeeded()
            await waitUntil { live.ready(in: entry.document.viewport, of: session.frame) != nil }
            let map = try #require(await live.read(entry.document.viewport, of: earlier))
            #expect(map.text(of: try #require(map.all)) == "earlier" && reader.reads.withLock { $0 } == 1)
            #expect(live.ready(in: entry.document.viewport, of: earlier) == nil)
            return .image(.pin, entry)
        }
        #expect(fixture.pins.items.last?.ambientText == nil)
    }

    @Test func selectedWordsAndColorsLeaveTheScreenOnTheirOwnRoutes() async throws {
        let fixture = try Fixture(), sample = try #require(PixelSample(StubImages.sample(), x: 0, y: 0))
        try await fixture.finish { .copyText("选中文字", keeping: Self.entry($0.frame)) }
        #expect(fixture.board.string(forType: .string) == "选中文字" && fixture.messages.count == 1 && fixture.workspace.history.entries.count == 1)
        try await fixture.finish { _ in .color("234, 198, 72") }
        #expect(fixture.board.string(forType: .string) == "234, 198, 72" && fixture.messages.count == 2 && fixture.pins.colors.isEmpty)
        try await fixture.finish { _ in .pinColor(sample, at: .zero) }
        #expect(fixture.pins.colors == [sample.sRGB] && fixture.pins.items.isEmpty && fixture.translated.isEmpty)
        try await fixture.finish { _ in .translateText("selected", at: CGPoint(x: 3, y: 4), keeping: nil) }
        for display in [CGRect(x: 0, y: 0, width: 800, height: 600), CGRect(x: -800, y: -40, width: 800, height: 600)] {
            #expect(display.contains(SnipToast.corner(of: display)), "The message must stay on the display the user is looking at")
        }
        #expect(fixture.translated == ["selected"] && fixture.opened.isEmpty && fixture.workspace.history.entries.count == 1)
    }

    @Test func aRightClickLeavesOneLevelAndASampledColorReachesThePen() async throws {
        let source = EditorSource(image: try StubImages.sample(), frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        let inner = AnnotateEditor(source: source, document: .init(viewport: source.frame), outputs: [], renderer: Canvas.renderer)
        let editor: any AnnotationEditing = inner, blue = InkColor(red: 0, green: 0, blue: 1, alpha: 0.2)
        #expect(editor.activeTool == nil && !editor.setActivePenColor(blue) && !editor.stepBack())
        inner.perform(.tool(.rectangle))
        #expect(inner.model.begin(at: CGPoint(x: 10, y: 10), tolerance: 4) && editor.isDrawing)
        inner.model.drag(to: CGPoint(x: 90, y: 60), constrained: false, tolerance: 3)
        inner.model.end(at: CGPoint(x: 90, y: 60), constrained: false, tolerance: 3)
        #expect(editor.setActivePenColor(blue) && editor.activePenColor == InkColor(hex: 0x0000FF) && !editor.isDrawing)
        let hadShape = inner.model.selection != nil
        #expect(editor.stepBack())
        if hadShape { #expect(editor.activeTool == .rectangle && inner.model.selection == nil && editor.stepBack()) }
        #expect(editor.activeTool == nil && !editor.stepBack() && editor.history.current.nodes.count == 1)
        inner.perform(.tool(.eraser))
        #expect(!editor.setActivePenColor(blue), "An eraser has no colour")

        // WHY: Verifies SnipCoordinator wires updateAnnotateStyles to SettingsStore while keeping sampled colours in RAM, and tests W4-4 + W4-3 end-to-end.
        let (store, defaults, cleanUp) = try temporaryStore(.apple), board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); cleanUp() }
        var wiredServices: SnipServices?
        _ = SnipCoordinator(environment: .stubbed(), store: store, workspace: ImageWorkspace(environment: .stubbed(), store: store, pasteboard: board),
                            pasteboard: board, actions: .init(askForScreenRecording: {}, openText: { _, _, _ in }, showFailure: {}, confirm: { _, _, _ in }),
                            overlay: { wiredServices = $0; return LaneOverlaySpy() }, pins: { _ in StatefulPinBoardSpy() })
        let services = try #require(wiredServices)
        let area = CGRect(x: 0, y: 0, width: 160, height: 100)
        func makeCanvas(secret: Bool) throws -> CGImage {
            let ctx = try #require(CGContext.bitmap(width: 320, height: 200, space: CGColorSpace(name: CGColorSpace.sRGB)))
            ctx.setFillColor(CGColor(srgbRed: 0.94, green: 0.95, blue: 0.97, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 200))
            if secret {
                ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 1, alpha: 1))
                ctx.fill(CGRect(x: 36, y: 152, width: 52, height: 16))
                ctx.fill(CGRect(x: 36, y: 112, width: 52, height: 12))
            }
            return try #require(ctx.makeImage())
        }
        let plainImage = try makeCanvas(secret: false), secretImage = try makeCanvas(secret: true)
        let liveEditor = try #require(services.makeEditor(EditorSource(image: secretImage, frame: area), .init(viewport: area), [.copy]) as? AnnotateEditor)
        liveEditor.perform(.tool(.line)); liveEditor.perform(.choose(.curve)); liveEditor.perform(.size(4)); liveEditor.perform(.color(Theme.Ink.colors[4]))
        _ = liveEditor.setActivePenColor(InkColor(hex: 0x12AB34))
        #expect(store.settings.capture.annotateStyles.lineStyle == .curve && store.settings.capture.annotateStyles.inkWidth == 4)
        #expect(store.settings.capture.annotateStyles.inkColorHex == Theme.Ink.colors[4].hexText)
        #expect(SettingsStore(defaults: defaults).settings.capture.annotateStyles.lineStyle == .curve)
        liveEditor.perform(.color(Theme.Ink.colors[0]))

        func stroke(_ from: CGPoint, _ to: CGPoint, reach: CGFloat = 0) {
            _ = liveEditor.model.begin(at: from, tolerance: reach)
            liveEditor.model.drag(to: to, constrained: false, tolerance: 0)
            liveEditor.model.end(at: to, constrained: false, tolerance: 0)
        }
        stroke(CGPoint(x: 90, y: 86), CGPoint(x: 150, y: 86))
        guard case .curve(let cFrom, let cCtrl, let cTo, _) = liveEditor.model.selected?.shape else { Issue.record("Expected curved arrow"); return }
        let peak0 = AnnotateGeometry.peak(from: cFrom, control: cCtrl, to: cTo), targetPeak = CGPoint(x: 120, y: 72)
        stroke(peak0, targetPeak, reach: 6)
        #expect(liveEditor.history.current.nodes.count == 1 && liveEditor.model.hit(targetPeak, tolerance: 3) != nil)

        liveEditor.model.arm(.line, as: .dimension)
        stroke(CGPoint(x: 90, y: 20), CGPoint(x: 140, y: 22))
        #expect(liveEditor.model.selected?.shape == .dimension(from: CGPoint(x: 90, y: 20), to: CGPoint(x: 140, y: 20), pixelScale: 2))
        #expect(liveEditor.model.hit(CGPoint(x: 115, y: 20), tolerance: 4) != nil)

        liveEditor.perform(.tool(.rectangle)); liveEditor.perform(.choose(.spotlight)); liveEditor.perform(.dim(0.68))
        stroke(CGPoint(x: 85, y: 10), CGPoint(x: 155, y: 90))
        liveEditor.perform(.tool(.ellipse))
        stroke(CGPoint(x: 75, y: 35), CGPoint(x: 125, y: 65))
        #expect(store.settings.capture.annotateStyles.spotlightDimAlpha == 0.68)
        #expect(liveEditor.model.hit(CGPoint(x: 85, y: 50), tolerance: 2) == nil && liveEditor.model.hit(CGPoint(x: 155, y: 50), tolerance: 3) != nil)

        liveEditor.perform(.tool(.redact)); liveEditor.perform(.choose(.smartFill)); liveEditor.perform(.area(.box))
        stroke(CGPoint(x: 16, y: 14), CGPoint(x: 46, y: 26))
        liveEditor.perform(.area(.brush)); liveEditor.perform(.size(16))
        stroke(CGPoint(x: 16, y: 38), CGPoint(x: 46, y: 38))
        let doc = liveEditor.history.current
        let flatPlain = try #require(await Canvas.renderer.flatten(doc, over: plainImage, frame: area))
        let flatSecret = try #require(await Canvas.renderer.flatten(doc, over: secretImage, frame: area))
        #expect((flatPlain.dataProvider?.data as Data?) == (flatSecret.dataProvider?.data as Data?))
        #expect((PixelSample(flatSecret, x: 240, y: 110)?.sRGB.red ?? 0) > 0.7 && (PixelSample(flatSecret, x: 10, y: 180)?.sRGB.red ?? 1) < 0.4)
        let lines = [RecognizedLine(text: "BOXSECRET", box: CGRect(x: 36, y: 32, width: 52, height: 16)),
                     RecognizedLine(text: "BRUSHSECRET", box: CGRect(x: 36, y: 76, width: 52, height: 12)),
                     RecognizedLine(text: "VISIBLE", box: CGRect(x: 190, y: 100, width: 60, height: 16))]
        let visibleMap = LiveText.map(lines, size: CGSize(width: 320, height: 200)).hiding(doc)
        #expect(visibleMap.all.map { visibleMap.text(of: $0) } == "VISIBLE")
        let sealedLines = try await SnipTextCrop.read(secretImage, annotations: doc, reader: CountedImageReader(lines))
        #expect(sealedLines.map(\.text) == ["VISIBLE"])

        // WHY: Pressing an unmodified tool mnemonic (L) before mouse-up must never discard an active redaction drag in F1 or F3.
        let r1Area = CGRect(x: 0, y: 0, width: 120, height: 80)
        func r1Bitmap(secret: Bool) throws -> CGImage {
            let ctx = try #require(CGContext.bitmap(width: 240, height: 160, space: CGColorSpace(name: CGColorSpace.sRGB)))
            ctx.setFillColor(CGColor(srgbRed: 0.92, green: 0.93, blue: 0.95, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 160))
            if secret {
                ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 1, alpha: 1))
                ctx.fill(CGRect(x: 40, y: 160 - 56, width: 8, height: 8))
            }
            return try #require(ctx.makeImage())
        }
        let r1Plain = try r1Bitmap(secret: false), r1Secret = try r1Bitmap(secret: true)
        let r1Lines = [RecognizedLine(text: "SECRET", box: CGRect(x: 40, y: 48, width: 8, height: 8)),
                       RecognizedLine(text: "KEEP", box: CGRect(x: 150, y: 48, width: 40, height: 14))]
        let lKey = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                 context: nil, characters: "l", charactersIgnoringModifiers: "l", isARepeat: false, keyCode: 0x25))
        for variant in [AnnotateVariant.smartFill, .solid] {
            for areaMode in [AnnotateArea.box, .brush] {
                let f1Ed = try #require(services.makeEditor(EditorSource(image: r1Secret, frame: r1Area), .init(viewport: r1Area), [.copy]) as? AnnotateEditor)
                f1Ed.perform(.tool(.redact)); f1Ed.perform(.choose(variant)); f1Ed.perform(.area(areaMode)); f1Ed.perform(.size(16))
                let from = areaMode == .box ? CGPoint(x: 16, y: 20) : CGPoint(x: 14, y: 26)
                let to = areaMode == .box ? CGPoint(x: 30, y: 34) : CGPoint(x: 32, y: 26)
                _ = f1Ed.model.begin(at: from, tolerance: 6)
                f1Ed.model.drag(to: to, constrained: false, tolerance: 3)
                #expect(f1Ed.handleKey(lKey) && f1Ed.isDrawing)
                f1Ed.model.end(at: to, constrained: false, tolerance: 3)
                let f1Doc = f1Ed.history.current
                let f1OutSecret = try #require(await Canvas.renderer.flatten(f1Doc, over: r1Secret, frame: r1Area))
                let f1OutPlain = try #require(await Canvas.renderer.flatten(f1Doc, over: r1Plain, frame: r1Area))
                #expect((f1OutPlain.dataProvider?.data as Data?) == (f1OutSecret.dataProvider?.data as Data?))
                let f1Map = LiveText.map(r1Lines, size: CGSize(width: 240, height: 160)).hiding(f1Doc)
                #expect(f1Map.all.map { f1Map.text(of: $0) } == "KEEP")
                #expect(try await SnipTextCrop.read(r1Secret, annotations: f1Doc, reader: CountedImageReader(r1Lines)).map(\.text) == ["KEEP"])

                let pinBoard = NSPasteboard.withUniqueName()
                defer { pinBoard.releaseGlobally() }
                var pinServices = services
                pinServices.exporter = SnipExporter(clipboard: ImageClipboard(pinBoard), pasteboard: pinBoard,
                                                    folder: { FileManager.default.temporaryDirectory }, confirm: { _, _, _ in })
                pinServices.pasteboard = pinBoard
                let pinItem = PinnedItem(content: .image(r1Secret), document: .init(viewport: r1Area),
                                         placement: .init(center: CGPoint(x: 60, y: 40)),
                                         ambientText: LiveText.map(r1Lines, size: CGSize(width: 240, height: 160)))
                let pin = PinModel(pinItem, services: pinServices)
                let panel = PinPanel(pin: pin, input: PinInput(pointer: { .zero }, flags: { [] }, isOnTop: { _ in false }, warp: { _ in })) {}
                defer { panel.dismiss() }
                pin.perform(.annotate); panel.reflect()
                let pinEd = try #require(pin.editor as? AnnotateEditor)
                pinEd.perform(.tool(.redact)); pinEd.perform(.choose(variant)); pinEd.perform(.area(areaMode)); pinEd.perform(.size(16))
                _ = pinEd.model.begin(at: from, tolerance: 6)
                pinEd.model.drag(to: to, constrained: false, tolerance: 3)
                #expect(panel.handle(lKey) && pinEd.isDrawing && !pin.isLocked)
                pinEd.model.end(at: to, constrained: false, tolerance: 3)
                await pin.perform(.copy)?.value
                let png = try #require(pinBoard.data(forType: .png)), decoded = try #require(await PinClipboard.decode(png))
                for py in 48..<56 {
                    for px in 40..<48 {
                        let s = try #require(PixelSample(decoded, x: px, y: py)).sRGB
                        #expect(!(s.red > 0.85 && s.green < 0.15 && s.blue > 0.85))
                    }
                }
                #expect(pin.item.selectableText?.all.map { pin.item.selectableText!.text(of: $0) } == "KEEP")
            }
        }
        let directEd = try #require(services.makeEditor(EditorSource(image: r1Secret, frame: r1Area), .init(viewport: r1Area), [.copy]) as? AnnotateEditor)
        directEd.perform(.tool(.redact)); directEd.perform(.choose(.smartFill)); directEd.perform(.area(.box))
        _ = directEd.model.begin(at: CGPoint(x: 16, y: 20), tolerance: 6)
        directEd.model.drag(to: CGPoint(x: 30, y: 34), constrained: false, tolerance: 3)
        directEd.perform(.tool(.line))
        #expect(directEd.history.current.nodes.count == 1)
    }

    @Test func theLoupeChangesSidesOnlyWithRoomToSpare() {
        let size = SharedLoupeView.size, display = CGRect(x: -800, y: 0, width: 800, height: 600)
        var place = LoupePlacement()
        func x(_ pointer: CGFloat) -> CGFloat { place.origin(for: size, pointer: CGPoint(x: pointer, y: 100), in: display, scale: 2).x }
        let edge = display.maxX - size.width - LoupePlacement.gap, right = LoupePlacement.gap, left = -LoupePlacement.gap - size.width
        #expect(x(edge) == edge + right && x(edge + 1) == edge + 1 + left)
        #expect(x(edge - 15) == edge - 15 + left, "Within the slack it stays on the left")
        #expect(x(edge - 16) == edge - 16 + right && x(edge - 1) == edge - 1 + right)
        #expect(place.origin(for: size, pointer: CGPoint(x: -400, y: 599), in: display, scale: 2).y == 599 + -LoupePlacement.gap - size.height)
        _ = x(-1)
        #expect(place.isLeft && place.origin(for: size, pointer: CGPoint(x: 5, y: 5), in: CGRect(x: 0, y: 0, width: 800, height: 600), scale: 2).x == 25)
        let tiny = CGRect(x: 0, y: 0, width: 100, height: 100)
        #expect(place.origin(for: size, pointer: CGPoint(x: 50, y: 50), in: tiny, scale: 2) == .zero)
        // WHY: A pin follows through the view. A trembling hand must not move its loupe to the other side, even where neither side has room.
        for (area, pointer) in [(display, CGPoint(x: edge, y: 100)), (CGRect(x: 0, y: 0, width: 400, height: 300), CGPoint(x: 227, y: 71))] {
            let loupe = SharedLoupeView()
            let sides = (0..<10).map { step -> LoupePlacement in
                let wobble: CGFloat = step.isMultiple(of: 2) ? 0 : 2
                loupe.follow(CGPoint(x: pointer.x + wobble, y: pointer.y + wobble), in: area, scale: 2)
                return loupe.placement
            }
            #expect(zip(sides.dropFirst(), sides.dropFirst(2)).allSatisfy(==))
            for key in ["position", "bounds", "contents", "opacity", "hidden"] { #expect(loupe.layer?.actions?[key] is NSNull) }
        }
    }

    // WHY: Core Graphics counts rows from the bottom. Upside down, the readout would name another pixel than the one shown.
    @Test func theLoupeShowsThePixelsTheWayTheyLie() throws {
        let context = try #require(CGContext.bitmap(width: 3, height: 3, space: CGColorSpace(name: CGColorSpace.sRGB)))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 3, height: 3))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 2, width: 1, height: 1))
        let image = try #require(context.makeImage()), loupe = SharedLoupeView()
        #expect(PixelSample(image, x: 0, y: 0)?.sRGB.hexText == "#FF0000")
        func isRed(column: Int, row: Int) throws -> Bool {
            let bitmap = try #require(loupe.bitmapImageRepForCachingDisplay(in: loupe.bounds)), scale = CGFloat(bitmap.pixelsWide) / loupe.bounds.width
            loupe.cacheDisplay(in: loupe.bounds, to: bitmap)
            let x = (CGFloat(9 + column) + 0.5) * SharedLoupeView.cell * scale, y = (CGFloat(9 + row) + 0.5) * SharedLoupeView.cell * scale
            let color = try #require(bitmap.colorAt(x: Int(x), y: Int(y))?.usingColorSpace(.sRGB))
            return color.redComponent > 0.8 && color.greenComponent < 0.4
        }
        loupe.show(.init(image: image, x: 1, y: 1))
        #expect(try isRed(column: -1, row: -1) && !isRed(column: -1, row: 1) && !isRed(column: 1, row: -1))
        loupe.show(.init(image: image, x: 1, y: 1, orientation: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)))
        #expect(try isRed(column: 1, row: -1) && !isRed(column: -1, row: -1), "A clockwise turn moves the top left corner to the top right")
    }

    @Test func theLoupeShowsNoColorOutsideThePicture() throws {
        let image = try StubImages.sample(), loupe = SharedLoupeView()
        loupe.show(.init(image: image, x: image.width - 1, y: image.height - 1))
        let text = try #require(loupe.colorText)
        #expect(ColorText.parse(text) == loupe.sample?.sRGB.opaqueBytes && loupe.redraws == 1)
        loupe.show(.init(image: image, x: image.width - 1, y: image.height - 1))
        #expect(loupe.redraws == 1, "The same pixel is not drawn again")
        loupe.show(.init(image: image, x: image.width - 1, y: image.height - 1, format: .hex))
        #expect(loupe.colorText?.hasPrefix("#") == true && loupe.redraws == 2)
        let label = ColorFormat.displayP3.label(try #require(loupe.sample)) as NSString
        let width = label.size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: Theme.FontSize.xs, weight: .medium)]).width
        #expect(42 + width <= SharedLoupeView.size.width - 4, "The longest reading must fit beside the swatch")
        for (x, y) in [(image.width, 0), (-1, -1), (Int.max / 4, 0)] {
            loupe.show(.init(image: image, x: x, y: y))
            #expect(loupe.sample == nil && loupe.colorText == nil)
            let bitmap = try #require(loupe.bitmapImageRepForCachingDisplay(in: loupe.bounds))
            loupe.cacheDisplay(in: loupe.bounds, to: bitmap)
        }
        loupe.show(nil)
        #expect(loupe.content == nil && loupe.colorText == nil && loupe.hitTest(CGPoint(x: 5, y: 5)) == nil)
    }
}

private extension InkColor {
    var opaqueBytes: InkColor { InkColor(red: Double(bytes.red) / 255, green: Double(bytes.green) / 255, blue: Double(bytes.blue) / 255) }
}
