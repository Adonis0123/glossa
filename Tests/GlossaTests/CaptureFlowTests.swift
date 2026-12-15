import AppKit
import CoreGraphics
import Foundation
import GlossaCore
import Synchronization
import Testing
@testable import Glossa

// MARK: - Fakes

private struct SnapshotBroke: Error {}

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
@Test func cancellationDismissesTheActivePickerAndDoesNotDeliverAFrame() async throws {
    let snapshot = try retinaSnapshot()
    let ui = FakePickerUI()
    let recorder = Recorder()
    let flow = makeFlow(screens: FakeScreens { [snapshot] }, recorder: recorder, ui: ui)
    let task = try #require(flow.capture())
    await waitUntil { ui.presented == 1 }
    #expect(flow.capture() == nil)
    #expect(ui.presented == 1)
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

// MARK: - Clipboard image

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
        let original = board.changeCount
        flow.open(request)
        #expect(board.changeCount == original)
        #expect(recorder.requested.isEmpty)
        #expect(recorder.purposes == [purpose])
        #expect(screens.count == 0 && !flow.isBusy)
    }
}

// MARK: - Picker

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
    #expect(recorder.delivered.allSatisfy { $0.width == 320 && $0.height == 160 })
    #expect(!flow.isBusy)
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
