import AppKit
import Foundation
import GlossaCore
import Synchronization
import Testing
@testable import Glossa

// MARK: - Fakes

@MainActor
private final class Recorder {
    nonisolated let screenReads = Mutex(0)
    var granted = true
    var requested: [Permission] = []
    var onboarding = 0
    var delivered: [(image: CGImage, purpose: ImagePurpose)] = []
    var failures: [ImageRequest] = [], copied: [String] = []
    var presented = 0
    var dismissed = 0
    var initial: ImagePurpose?
    var finish: (@MainActor (RegionPicker.Pick?) -> Void)?

    lazy var present: RegionPicker.Present = { [unowned self] _, purpose, _, finish in
        presented += 1
        initial = purpose
        self.finish = finish
        return { [unowned self] in dismissed += 1 }
    }
}

private func retinaSnapshot() throws -> ScreenSnapshot {
    let frame = CGRect(x: -800, y: 0, width: 800, height: 500)
    let context = try #require(CGContext(data: nil, width: 1600, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 1440, y: 840, width: 160, height: 160))
    return ScreenSnapshot(displayID: 42, frame: frame, image: try #require(context.makeImage()))
}

@MainActor
private func makeFlow(screens: @escaping @Sendable () throws -> [ScreenSnapshot], recorder: Recorder,
                      pasteboard: NSPasteboard = NSPasteboard(name: .init("glossa-tests-\(UUID().uuidString)"))) -> ImageCaptureFlow {
    var environment = AppEnvironment.stubbed()
    environment.snapshotScreens = { options in
        #expect(!options.allowsUnfilteredRect); recorder.screenReads.withLock { $0 += 1 }
        return try screens()
    }
    environment.permissions = .init(
        isGranted: { [recorder] _ in recorder.granted },
        request: { [recorder] in recorder.requested.append($0) },
        openSettings: { _ in }
    )
    return ImageCaptureFlow(
        environment: environment,
        picker: RegionPicker(present: recorder.present),
        pasteboard: pasteboard,
        actions: .init(
            showOnboarding: { [recorder] in recorder.onboarding += 1 },
            deliver: { image, _, purpose, _ in recorder.delivered.append((image, purpose)) },
            showFailure: { [recorder] in recorder.failures.append($0) }, confirmCopy: { [recorder] in if $1 { recorder.copied.append($0) } }
        )
    )
}

// MARK: - Image Shortcut

@MainActor
@Test func missingScreenRecordingAsksFirstAndTakesNoSnapshot() async {
    let recorder = Recorder()
    recorder.granted = false
    let flow = makeFlow(screens: { [] }, recorder: recorder)

    #expect(flow.capture() == nil)
    #expect(recorder.screenReads.withLock { $0 } == 0)
    #expect(recorder.presented == 0)
    #expect(recorder.onboarding == 1)
    #expect(recorder.requested == [.screenRecording])
    #expect(!flow.isBusy)
}

@MainActor
@Test func permissionRevokedDuringTheSnapshotOpensOnboarding() async {
    let recorder = Recorder()
    let flow = makeFlow(screens: { throw CaptureError.permissionDenied(.screenRecording) }, recorder: recorder)
    await flow.capture()?.value
    #expect(recorder.onboarding == 1)
    #expect(recorder.requested == [.screenRecording])
    #expect(recorder.failures.isEmpty)
    #expect(recorder.presented == 0)
}

@MainActor
@Test func cancellationDismissesTheActivePickerAndDoesNotDeliverAFrame() async throws {
    let snapshot = try retinaSnapshot()
    let recorder = Recorder()
    let flow = makeFlow(screens: { [snapshot] }, recorder: recorder)
    let task = try #require(flow.capture())
    await waitUntil { recorder.presented == 1 }
    #expect(flow.capture() == nil)
    #expect(recorder.presented == 1)
    flow.cancel()
    await task.value
    #expect(!flow.isBusy && recorder.dismissed == 1)
    #expect(recorder.failures.isEmpty && recorder.delivered.isEmpty)
}

@MainActor
@Test func pressingImageShortcutAgainCancelsPendingScreenRead() async throws {
    let (store, _, cleanUp) = try temporaryStore(.apple)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally(); cleanUp() }
    var environment = AppEnvironment.stubbed()
    environment.permissions.isGranted = { _ in true }
    environment.snapshotScreens = { _ in try await Task.sleep(for: .milliseconds(100)); throw CaptureError.noText }
    let app = AppDelegate(environment: environment, store: store, pasteboard: board)
    let task = try #require(app.imageCapture.capture())
    app.handle(HotkeyEvent(.image, at: .zero))
    await task.value
    #expect(task.isCancelled && !app.imageCapture.isBusy)
    #expect(app.imageWindow == nil)
}

private struct SlowCrop: ImageTextReading {
    var delay: Duration
    var error: CaptureError?
    func lines(in image: CGImage) async throws -> [RecognizedLine] {
        try await Task.sleep(for: delay)
        if let error { throw error }
        return [RecognizedLine(text: "crop", box: CGRect(x: 0, y: 0, width: 40, height: 10))]
    }
}

@MainActor @Test func lettingGoUsesWhicheverReadingFinishesFirstAndCancelStopsTheDisplay() async throws {
    let snapshot = try retinaSnapshot(), region = CGRect(x: 0, y: 0, width: 200, height: 100)
    let display = ScreenText(lines: [RecognizedLine(text: "display", box: CGRect(x: 10, y: 10, width: 70, height: 10))])
    let started = Mutex(0), cancelled = Mutex(0)
    func frozen(after delay: Duration) -> FrozenText {
        let text = FrozenText([snapshot], pointer: .zero) { _ in
            started.withLock { $0 += 1 }
            do { try await Task.sleep(for: delay) } catch { cancelled.withLock { $0 += 1 }; throw error }
            return display
        }
        text.startIfNeeded()
        return text
    }
    let cases: [(Duration, SlowCrop, String?)] = [
        (.zero, SlowCrop(delay: .seconds(9)), "display"), (.seconds(9), SlowCrop(delay: .zero), "crop"),
        (.seconds(9), SlowCrop(delay: .zero, error: .noText), nil)
    ]
    for (delay, crop, expected) in cases {
        let before = started.withLock { $0 }, text = frozen(after: delay)
        await waitUntil { started.withLock { $0 } > before }
        let reader = text.reader(for: 42, region: region, direct: crop)
        let answer = try? await reader.read(snapshot.image, proofreads: false).lines.first?.text
        #expect(answer == expected)
    }
    await waitUntil { cancelled.withLock { $0 } == 2 }
    let abandoned = frozen(after: .seconds(9))
    await waitUntil { started.withLock { $0 } == 4 }
    abandoned.cancel()
    await waitUntil { cancelled.withLock { $0 } == 3 }
    #expect(cancelled.withLock { $0 } == 3)
}

// MARK: - Clipboard image

@MainActor @Test func retryAfterAnEarlyFailurePreservesTheRequestedAction() async throws {
    let recorder = Recorder()
    let flow = makeFlow(screens: { [] }, recorder: recorder)
    await flow.capture(.selectText)?.value
    #expect(recorder.failures == [.screen(.selectText)])
    let failed = try #require(recorder.failures.first)
    let problem = PopoverProblem.imageUnavailable(failed)
    #expect(problem.remedy == .retryImage(.screen(.selectText)))

    let snapshot = try retinaSnapshot()
    let ready = makeFlow(screens: { [snapshot] }, recorder: recorder)
    guard case .retryImage(let request) = problem.remedy else { return }
    ready.open(request)
    await waitUntil { recorder.finish != nil }
    #expect(recorder.initial == .selectText)
    recorder.finish?(nil)
    await waitUntil { !ready.isBusy }
    #expect(recorder.delivered.isEmpty)
}

@MainActor @Test func aClickCopiesAtOnceAndCropFailureAfterTabKeepsTheFinalChoice() async throws {
    let snapshot = try retinaSnapshot(), board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() }
    let name = RecognizedLine(text: " cat-rain-16x9.mp4", box: CGRect(x: 0, y: 0, width: 90, height: 10), segments: [.init(range: 1..<18, box: CGRect(x: 5, y: 0, width: 85, height: 10))])
    let clicked = try #require(ScreenWords(ScreenText(lines: [name])).hit(at: CGPoint(x: 40, y: 5))).text
    let shared = CGRect(x: 0, y: 0, width: 90, height: 10), link = RecognizedLine(text: "see foo(bar)", box: shared, segments: [.init(range: 4..<7, box: shared), .init(range: 8..<11, box: shared.offsetBy(dx: 1e-6, dy: 0))])
    #expect(ScreenWords(ScreenText(lines: [link])).hit(at: CGPoint(x: 80, y: 5))?.text == "foo(bar")
    for (purpose, text) in [(ImagePurpose.translate, nil), (.selectText, nil), (.translate, clicked)] {
        let recorder = Recorder()
        let started = try #require(makeFlow(screens: { [snapshot] }, recorder: recorder, pasteboard: board).capture(purpose))
        await waitUntil { recorder.finish != nil }; recorder.finish?(.init(displayID: 99, rect: .zero, purpose: purpose.alternate, copied: text))
        await started.value
        #expect(recorder.failures == (text == nil ? [.screen(purpose.alternate)] : []) && recorder.delivered.isEmpty)
        #expect(recorder.copied == (text == nil ? [] : ["cat-rain-16x9.mp4"]) && board.string(forType: .string) == recorder.copied.first)
    }
}

@MainActor @Test func retryingAChangedClipboardNeverCapturesTheScreen() throws {
    let board = NSPasteboard(name: .init("glossa-tests-\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    for purpose in [ImagePurpose.selectText, .translate] {
        board.clearContents()
        let recorder = Recorder()
        let flow = makeFlow(screens: { [] }, recorder: recorder, pasteboard: board)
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
        #expect(recorder.delivered.map(\.purpose) == [purpose])
        #expect(recorder.screenReads.withLock { $0 } == 0 && !flow.isBusy)
    }
}

// MARK: - Picker

@MainActor @Test func overlayChoiceWinsAndOnlyAppliesToTheCurrentCapture() async throws {
    let recorder = Recorder()
    let snapshot = try retinaSnapshot()
    let right = ScreenSnapshot(displayID: 43, frame: CGRect(x: 0, y: 0, width: 1600, height: 1000), image: snapshot.image)
    let flow = makeFlow(screens: { [snapshot, right] }, recorder: recorder)
    for purpose in [ImagePurpose.translate, .selectText] {
        let box = CGRect(x: purpose == .translate ? -400 : -80, y: 40, width: 160, height: 80)
        let task = try #require(flow.capture(purpose))
        await waitUntil { recorder.finish != nil }
        #expect(recorder.initial == purpose)
        recorder.finish?(.init(displayID: 42, rect: box, purpose: purpose.alternate))
        recorder.finish = nil
        await task.value
    }
    #expect(recorder.delivered.map(\.purpose) == [.selectText, .translate])
    #expect(recorder.dismissed == 2)
    #expect(recorder.delivered.allSatisfy { $0.image.width == 320 && $0.image.height == 160 })
    let pixels = try #require(recorder.delivered.last.flatMap { PixelBitmap($0.image) })
    #expect(pixels.color(x: 159, y: 79) == .white && pixels.color(x: 160, y: 79) == .black)
    #expect(pixels.color(x: 159, y: 80) == .black)
    #expect(!flow.isBusy)
}

@MainActor @Test func shortcutsWaitForPermissionWithoutPromptingAndResumeOnReturn() throws {
    let (store, _, cleanUp) = try temporaryStore(.apple)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally(); cleanUp() }
    var environment = AppEnvironment.stubbed()
    let trigger = try #require(environment.trigger as? StubTriggerMonitor)
    let recorder = Recorder()
    recorder.granted = false
    environment.permissions.isGranted = { permission in permission == .accessibility && recorder.granted }
    environment.permissions.request = { _ in Issue.record("Launching must not request permission") }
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
