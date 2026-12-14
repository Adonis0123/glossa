import AppKit
import CoreGraphics
import Foundation
import GlossaCore
import Synchronization
import Testing
@testable import Glossa

// MARK: - Fakes

private struct SnapshotBroke: Error {}

/// Stands in for ScreenCaptureKit: counts snapshot requests and answers with `result`.
private final class FakeScreens: Sendable {
    let calls = Mutex(0)
    let delay: Duration
    let result: @Sendable () throws -> [ScreenSnapshot]

    init(delay: Duration = .zero, result: @escaping @Sendable () throws -> [ScreenSnapshot]) {
        self.delay = delay
        self.result = result
    }

    var count: Int { calls.withLock { $0 } }

    func snapshot() async throws -> [ScreenSnapshot] {
        calls.withLock { $0 += 1 }
        if delay > .zero { try? await Task.sleep(for: delay) }
        return try result()
    }
}

@MainActor
private final class Recorder {
    var granted = true
    var requested: [Permission] = []
    var onboarding = 0
    var delivered: [CGImage] = []
    var purposes: [ImagePurpose] = []
    var failures: [ImageRequest] = []
}

@MainActor
private final class FakePickerUI {
    var presented = 0
    var dismissed = 0
    var shown: [ScreenSnapshot] = []
    var initial: ImagePurpose?
    var finish: (@MainActor (RegionPicker.Pick?) -> Void)?

    lazy var present: RegionPicker.Present = { [unowned self] snapshots, purpose, finish in
        presented += 1
        shown = snapshots
        initial = purpose
        self.finish = finish
        return { [unowned self] in dismissed += 1 }
    }
}

/// A Retina display to the left of the main one, frozen as a plain image.
private func retinaSnapshot() throws -> ScreenSnapshot {
    let frame = CGRect(x: -800, y: 0, width: 800, height: 500)
    let context = try #require(CGContext(data: nil, width: 1600, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    return ScreenSnapshot(displayID: 42, frame: frame, image: try #require(context.makeImage()))
}

@MainActor
private func makeFlow(screens: FakeScreens, recorder: Recorder, ui: FakePickerUI, pasteboard: NSPasteboard = NSPasteboard(name: .init("glossa-tests-\(UUID().uuidString)"))) -> ImageCaptureFlow {
    var environment = AppEnvironment.stubbed()
    environment.snapshotScreens = { try await screens.snapshot() }
    environment.permissions = .init(
        isGranted: { [recorder] _ in recorder.granted },
        request: { [recorder] in recorder.requested.append($0) },
        openSettings: { _ in }
    )
    return ImageCaptureFlow(
        environment: environment,
        picker: RegionPicker(present: ui.present),
        pasteboard: pasteboard,
        actions: .init(
            showOnboarding: { [recorder] in recorder.onboarding += 1 },
            deliver: { [recorder] image, _, purpose in
                recorder.delivered.append(image)
                recorder.purposes.append(purpose)
             },
            showFailure: { [recorder] in recorder.failures.append($0) }
        )
    )
}

@MainActor
private func waitUntil(_ condition: () -> Bool) async {
    for _ in 0..<400 where !condition() {
        try? await Task.sleep(for: .milliseconds(5))
    }
}

// MARK: - Image Shortcut

@MainActor
@Test func missingScreenRecordingAsksFirstAndTakesNoSnapshot() async {
    let screens = FakeScreens { [] }
    let recorder = Recorder()
    recorder.granted = false
    let ui = FakePickerUI()
    let flow = makeFlow(screens: screens, recorder: recorder, ui: ui)

    #expect(flow.capture() == nil)
    #expect(screens.count == 0)
    #expect(ui.presented == 0)
    #expect(recorder.onboarding == 1)
    #expect(recorder.requested == [.screenRecording])
    #expect(!flow.isBusy)
}

@MainActor
@Test func drawnRegionIsCutFromTheSnapshotAndDelivered() async throws {
    let snapshot = try retinaSnapshot()
    let screens = FakeScreens { [snapshot] }
    let recorder = Recorder()
    let ui = FakePickerUI()
    let flow = makeFlow(screens: screens, recorder: recorder, ui: ui)

    let task = try #require(flow.capture())
    await waitUntil { ui.presented == 1 }
    #expect(ui.shown.map(\.displayID) == [42])
    ui.finish?(RegionPicker.Pick(displayID: 42, rect: CGRect(x: -700, y: 100, width: 100, height: 50)))
    await task.value

    #expect(recorder.delivered.map { CGSize(width: $0.width, height: $0.height) } == [CGSize(width: 200, height: 100)])
    #expect(screens.count == 1) // cropped from the same snapshot, never a second capture
    #expect(ui.dismissed == 1)
    #expect(recorder.failures.isEmpty)
    #expect(!flow.isBusy)
}

@MainActor
@Test func cancellingKeepsTheImageWindowAsItWas() async throws {
    let snapshot = try retinaSnapshot()
    let recorder = Recorder()
    let ui = FakePickerUI()
    let flow = makeFlow(screens: FakeScreens { [snapshot] }, recorder: recorder, ui: ui)

    let task = try #require(flow.capture())
    await waitUntil { ui.presented == 1 }
    ui.finish?(nil) // Esc or right-click
    await task.value

    #expect(recorder.delivered.isEmpty)
    #expect(recorder.failures.isEmpty)
    #expect(ui.dismissed == 1)
    #expect(!flow.isBusy)
}

@MainActor
@Test func aSecondCaptureCannotCreateOverlappingPickers() async throws {
    let snapshot = try retinaSnapshot()
    let screens = FakeScreens(delay: .milliseconds(40)) { [snapshot] }
    let recorder = Recorder()
    let ui = FakePickerUI()
    let flow = makeFlow(screens: screens, recorder: recorder, ui: ui)

    let task = try #require(flow.capture())
    // During the snapshot…
    #expect(flow.capture() == nil)
    await waitUntil { ui.presented == 1 }
    // …and while picking.
    #expect(flow.capture() == nil)
    #expect(screens.count == 1)
    #expect(ui.presented == 1)

    ui.finish?(nil)
    await task.value
    #expect(!flow.isBusy)

    // Once it is over, the shortcut works again.
    let again = try #require(flow.capture())
    await waitUntil { ui.presented == 2 }
    ui.finish?(nil)
    await again.value
    #expect(screens.count == 2)
}

@MainActor
@Test func snapshotFailureIsShownToTheUser() async throws {
    let recorder = Recorder()
    let ui = FakePickerUI()
    let flow = makeFlow(screens: FakeScreens { throw SnapshotBroke() }, recorder: recorder, ui: ui)
    await flow.capture()?.value
    #expect(recorder.failures == [.screen(.translate)])
    #expect(ui.presented == 0)
    #expect(recorder.delivered.isEmpty)
    #expect(!flow.isBusy)

    // No displays at all is a failure too, not a silent no-op.
    let empty = makeFlow(screens: FakeScreens { [] }, recorder: recorder, ui: ui)
    await empty.capture()?.value
    #expect(recorder.failures.count == 2)
    #expect(ui.presented == 0)
}

@MainActor
@Test func permissionRevokedDuringTheSnapshotOpensOnboarding() async {
    let recorder = Recorder()
    let ui = FakePickerUI()
    let flow = makeFlow(screens: FakeScreens { throw CaptureError.permissionDenied(.screenRecording) }, recorder: recorder, ui: ui)
    await flow.capture()?.value
    #expect(recorder.onboarding == 1)
    #expect(recorder.requested == [.screenRecording])
    #expect(recorder.failures.isEmpty)
    #expect(ui.presented == 0)
}

@MainActor
@Test func pickOnAnUnknownDisplayFailsVisibly() async throws {
    let snapshot = try retinaSnapshot()
    let recorder = Recorder()
    let ui = FakePickerUI()
    let flow = makeFlow(screens: FakeScreens { [snapshot] }, recorder: recorder, ui: ui)
    let task = try #require(flow.capture())
    await waitUntil { ui.presented == 1 }
    ui.finish?(RegionPicker.Pick(displayID: 99, rect: CGRect(x: 0, y: 0, width: 10, height: 10)))
    await task.value
    #expect(recorder.failures == [.screen(.translate)])
    #expect(recorder.delivered.isEmpty)
}

@MainActor
@Test func cancellationDismissesTheActivePickerAndDoesNotDeliverAFrame() async throws {
    let snapshot = try retinaSnapshot()
    let ui = FakePickerUI()
    let recorder = Recorder()
    let flow = makeFlow(screens: FakeScreens { [snapshot] }, recorder: recorder, ui: ui)
    let task = try #require(flow.capture())
    await waitUntil { ui.presented == 1 }
    flow.cancel()
    await task.value
    #expect(!flow.isBusy && ui.dismissed == 1)
    #expect(recorder.failures.isEmpty && recorder.delivered.isEmpty)
}

@MainActor
@Test func pressingImageShortcutAgainCancelsPendingScreenRead() async throws {
    let suite = "glossa-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    let board = NSPasteboard(name: .init(suite))
    defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: suite) }
    var environment = AppEnvironment.stubbed()
    environment.permissions.isGranted = { _ in true }
    environment.snapshotScreens = { try await Task.sleep(for: .milliseconds(100)); throw SnapshotBroke() }
    let app = AppDelegate(environment: environment, store: SettingsStore(defaults: defaults), pasteboard: board)
    let task = try #require(app.imageCapture.capture())
    app.handle(.translateImage)
    await task.value
    #expect(task.isCancelled && !app.imageCapture.isBusy)
    #expect(app.imageWindow == nil)
}

/// The app wiring: F6 starts a capture even with an image on the clipboard, and does not load that image.
@MainActor
@Test func imageShortcutAlwaysCapturesAndNeverReadsTheClipboard() async throws {
    let suite = "glossa-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let pasteboard = NSPasteboard(name: .init(suite))
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    pasteboard.writeObjects([NSImage(cgImage: try StubImages.sample(), size: .zero)])

    let screens = FakeScreens { throw SnapshotBroke() } // fails before any overlay reaches the screen
    var environment = AppEnvironment.stubbed()
    environment.snapshotScreens = { try await screens.snapshot() }
    environment.permissions.isGranted = { _ in true }
    let app = AppDelegate(environment: environment, store: SettingsStore(defaults: defaults), pasteboard: pasteboard)

    app.handle(.translateImage)
    #expect(app.imageCapture.isBusy)
    await waitUntil { !app.imageCapture.isBusy }

    #expect(screens.count == 1)
    #expect(app.imageWindow == nil)
}

// MARK: - Clipboard image

@MainActor
@Test func clipboardMenuItemIsOffWithoutAnImageAndLoadsOneWhenPresent() throws {
    let suite = "glossa-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let pasteboard = NSPasteboard(name: .init(suite))
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    pasteboard.setString("just text", forType: .string)

    let app = AppDelegate(environment: .stubbed(), store: SettingsStore(defaults: defaults), pasteboard: pasteboard)
    app.menuNeedsUpdate(NSMenu())
    #expect(!app.clipboardImageItem.isEnabled)

    let recorder = Recorder()
    let screens = FakeScreens { [] }
    let flow = makeFlow(screens: screens, recorder: recorder, ui: FakePickerUI(), pasteboard: pasteboard)
    #expect(!flow.openClipboardImage(.translate))
    #expect(recorder.delivered.isEmpty)

    let image = try StubImages.sample()
    pasteboard.clearContents()
    pasteboard.writeObjects([NSImage(cgImage: image, size: .zero)])
    app.menuNeedsUpdate(NSMenu())
    #expect(app.clipboardImageItem.isEnabled)

    #expect(flow.openClipboardImage(.translate))
    #expect(recorder.delivered.map { CGSize(width: $0.width, height: $0.height) } == [CGSize(width: image.width, height: image.height)])
    #expect(screens.count == 0) // the clipboard path never captures the screen
}

@MainActor @Test func retryAfterAnEarlyFailurePreservesTheRequestedAction() async throws {
    let recorder = Recorder(), ui = FakePickerUI()
    let flow = makeFlow(screens: FakeScreens { [] }, recorder: recorder, ui: ui)
    await flow.capture(.selectText)?.value
    #expect(recorder.failures == [.screen(.selectText)])
    let failed = try #require(recorder.failures.first)
    let problem = PopoverProblem.imageUnavailable(failed)
    #expect(problem.remedy == .retryImage(.screen(.selectText)))

    let snapshot = try retinaSnapshot()
    let ready = makeFlow(screens: FakeScreens { [snapshot] }, recorder: recorder, ui: ui)
    guard case .retryImage(let request) = problem.remedy else { return }
    ready.open(request)
    await waitUntil { ui.finish != nil }
    #expect(ui.initial == .selectText)
    ui.finish?(nil)
    await waitUntil { !ready.isBusy }
    #expect(recorder.delivered.isEmpty)
}

@MainActor @Test func cropFailureAfterTabKeepsTheFinalChoice() async throws {
    let snapshot = try retinaSnapshot()
    for purpose in [ImagePurpose.translate, .selectText] {
        let recorder = Recorder(), ui = FakePickerUI()
        let flow = makeFlow(screens: FakeScreens { [snapshot] }, recorder: recorder, ui: ui)
        let started = try #require(flow.capture(purpose))
        await waitUntil { ui.finish != nil }
        ui.finish?(.init(displayID: 99, rect: .zero, purpose: purpose.alternate))
        await started.value
        #expect(recorder.failures == [.screen(purpose.alternate)])
        #expect(recorder.delivered.isEmpty)
    }
}

@MainActor @Test func retryingAChangedClipboardNeverCapturesTheScreen() throws {
    let board = NSPasteboard(name: .init("glossa-tests-\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    let screens = FakeScreens { [] }
    for purpose in [ImagePurpose.selectText, .translate] {
        board.clearContents()
        let recorder = Recorder()
        let flow = makeFlow(screens: screens, recorder: recorder, ui: FakePickerUI(), pasteboard: board)
        flow.open(.clipboard(purpose))
        #expect(recorder.failures == [.clipboard(purpose)])
        let problem = PopoverProblem.imageUnavailable(try #require(recorder.failures.first))
        #expect(problem.remedy == .retryImage(.clipboard(purpose)))
        guard case .retryImage(let request) = problem.remedy else { return }
        board.writeObjects([NSImage(cgImage: try StubImages.sample(), size: .zero)])
        flow.open(request)
        #expect(recorder.purposes == [purpose])
        #expect(screens.count == 0 && !flow.isBusy)
    }
}

// MARK: - Picker

@Test func sizePillStaysOnScreen() {
    let bounds = CGRect(x: 0, y: 0, width: 1000, height: 600)
    let pill = CGSize(width: 90, height: 24)
    // Room below: under the selection's left edge (AppKit coordinates, y up).
    #expect(RegionPicker.pillFrame(size: pill, selection: CGRect(x: 100, y: 300, width: 200, height: 100), bounds: bounds)
        == CGRect(x: 100, y: 270, width: 90, height: 24))
    // Selection touching the bottom edge: the pill goes above it.
    #expect(RegionPicker.pillFrame(size: pill, selection: CGRect(x: 100, y: 0, width: 200, height: 100), bounds: bounds).minY == 106)
    // Whole screen selected: the pill goes inside, still on screen.
    let full = RegionPicker.pillFrame(size: pill, selection: bounds, bounds: bounds)
    #expect(bounds.contains(full))
    // Selection at the right edge: the pill is pulled back inside.
    let right = RegionPicker.pillFrame(size: pill, selection: CGRect(x: 980, y: 300, width: 20, height: 20), bounds: bounds)
    #expect(right.maxX == bounds.maxX)
    #expect(bounds.contains(right))
}

@MainActor @Test func overlayChoiceWinsAndOnlyAppliesToTheCurrentCapture() async throws {
    let ui = FakePickerUI(), recorder = Recorder()
    let snapshot = try retinaSnapshot()
    let flow = makeFlow(screens: FakeScreens { [snapshot] }, recorder: recorder, ui: ui)
    let box = CGRect(x: -400, y: 40, width: 160, height: 80)
    for purpose in [ImagePurpose.translate, .selectText] {
        let task = try #require(flow.capture(purpose))
        await waitUntil { ui.finish != nil }
        #expect(ui.initial == purpose)
        ui.finish?(.init(displayID: 42, rect: box, purpose: purpose.alternate))
        ui.finish = nil
        await task.value
    }
    #expect(recorder.purposes == [.selectText, .translate])
    #expect(recorder.delivered.count == 2 && ui.dismissed == 2)
}

@MainActor @Test func selectingClipboardTextDoesNotCaptureTheScreenOrChangeClipboardOwnership() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let screens = FakeScreens { [] }
    let recorder = Recorder()
    recorder.granted = false
    let flow = makeFlow(screens: screens, recorder: recorder, ui: FakePickerUI(), pasteboard: board)
    #expect(!flow.openClipboardImage(.selectText))
    let image = try StubImages.sample()
    board.writeObjects([NSImage(cgImage: image, size: .zero)])
    let before = board.changeCount
    #expect(flow.openClipboardImage(.selectText))
    #expect(recorder.purposes == [.selectText])
    #expect(screens.count == 0 && recorder.requested.isEmpty && board.changeCount == before)
}

@MainActor @Test func shortcutsWaitForPermissionWithoutPromptingAndResumeOnReturn() throws {
    let suite = "glossa-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: suite) }
    var environment = AppEnvironment.stubbed()
    let trigger = try #require(environment.trigger as? StubTriggerMonitor)
    let recorder = Recorder()
    recorder.granted = false
    environment.permissions.isGranted = { permission in permission == .accessibility && recorder.granted }
    environment.permissions.request = { _ in Issue.record("Launching must not request permission") }
    let store = SettingsStore(defaults: defaults)
    let app = AppDelegate(environment: environment, store: store, pasteboard: board)
    app.startTrigger()
    #expect(trigger.handler == nil)
    app.restoreShortcutsIfNeeded()
    #expect(trigger.handler == nil)
    recorder.granted = true
    app.restoreShortcutsIfNeeded()
    #expect(trigger.handler != nil)
    store.settings.triggers = .unassigned
    app.startTrigger()
    app.restoreShortcutsIfNeeded()
    #expect(trigger.handler == nil)
}
