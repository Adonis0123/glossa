import CoreGraphics
import Foundation
import GlossaCore
import Synchronization
import Testing
@testable import GlossaCapture

@Suite struct RegionsLaneTests {
    private let area = CGRect(x: -200, y: 10, width: 140, height: 100)
    private let point = CGPoint(x: -150, y: 40)

    @Test func hiddenWindowsAndOurOwnToolsCannotStealTheFrontHit() {
        func info(_ id: CGWindowID, pid: pid_t = 42, layer: Int = 0, alpha: Double = 1, share: Int = 1, frame: CGRect? = nil) -> [String: Any] {
            [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer,
             kCGWindowAlpha as String: alpha, kCGWindowSharingState as String: share, kCGWindowBounds as String: (frame ?? area).dictionaryRepresentation]
        }
        let display = area.insetBy(dx: -100, dy: -100), popover = CGRect(x: -80, y: 90, width: 60, height: 40)
        var hidden = info(8)
        hidden[kCGWindowIsOnscreen as String] = false
        var index = WindowRegions.index([
            hidden, info(12, share: 0), info(1, pid: 99), info(2, alpha: 0), info(3, layer: -1), info(4, layer: 1000),
            info(5, frame: .zero), [:], info(10, pid: 99, layer: 101, frame: popover), info(9, layer: 3, alpha: 0.7), info(6), info(7, frame: display),
        ], displays: [display], ownPID: 99, showing: [10])
        #expect(index.windows.compactMap(\.windowID) == [10, 9, 6, 7])
        index.add([DetectedRegion(kind: .element, frame: area, windowID: 6)], in: 6)
        #expect(index.candidates(at: point).map(\.kind) == [.window, .display])
        #expect(index.candidates(at: point).first?.windowID == 9)
        #expect(index.candidates(at: CGPoint(x: -20, y: 40)).first?.windowID == 7)
        // WHY: A popup nobody can snap to still hides a control. Only the Dock's own clear window and one left out of the picture hide nothing.
        let dock = Int(CGWindowLevelForKey(.dockWindow)), windows = [info(3, layer: 1000, share: 0, frame: display), info(5, pid: 50, layer: dock, frame: display), info(6), info(7, frame: display)]
        let popup = WindowRegions.index([info(4, layer: 1000, frame: popover)] + windows, displays: [display], ownPID: 99, dockPID: 50, showing: [])
        #expect(!WindowRegions.index(windows, displays: [display], ownPID: 99, dockPID: 51, showing: []).showsAll(of: area.insetBy(dx: 50, dy: 30), in: 6, on: [display]))
        #expect(popup.showsAll(of: area.insetBy(dx: 50, dy: 30), in: 6, on: [display]) && !popup.showsAll(of: popover, in: 6, on: [display]))
        #expect(!popup.showsAll(of: area, in: 7, on: [display]) && !popup.showsAll(of: area.insetBy(dx: 50, dy: 30), in: 6, on: [area.offsetBy(dx: 60, dy: 0)]))
        // WHY: The app answers from its live windows, so a twin behind a window that closed must never speak for it.
        let front = DetectedRegion(kind: .window, frame: area, windowID: 6, ownerPID: 42)
        let live = [[info(9, pid: 7), info(6), info(8)], [info(6), info(7, frame: display)], [info(8)], [info(8, share: 0), info(6)]].map { WindowRegions.standing(of: front, at: point, in: $0) }
        #expect(live.map(\.isInFront) == [true, true, false, false] && live[0].hasTwin && !live[1].hasTwin)
        let menu = popover.insetBy(dx: 15, dy: 10)
        #expect(WindowRegions.index([info(10, pid: 99, layer: 101, frame: popover)], displays: [], ownPID: 99, showing: [10], menus: [10: menu]).windows.map(\.frame) == [menu])
        #expect(WindowRegions.index([], displays: [display], ownPID: 99, showing: []).candidates(at: point).map(\.kind) == [.display])
    }

    @Test func onlyNestedOnPointerControlsSurviveClippingAndTheWindowAppearsOnce() async {
        let window = DetectedRegion(kind: .window, frame: area, windowID: 7, ownerPID: 42)
        let inner = CGRect(x: -155, y: 33, width: 14, height: 12)
        let nearWrapper = inner.insetBy(dx: -2, dy: -1)
        let parent = CGRect(x: -240, y: 20, width: 140, height: 70)
        let highIoUWrapper = CGRect(x: -200, y: 20, width: 102, height: 71)
        let detector = WindowRegions(timeout: .seconds(60)) { pid, hit, _ in
            #expect(!Thread.isMainThread && pid == 42 && hit == point)
            return [.zero, inner, inner, nearWrapper, inner.offsetBy(dx: 40, dy: 0), parent, highIoUWrapper, area, area.insetBy(dx: -10, dy: -10)]
        }
        let found = await detector.elements(at: point, in: window)
        #expect(found.map(\.frame) == [inner, parent.intersection(area)])
        #expect(found.allSatisfy { $0.kind == .element && $0.windowID == 7 && $0.ownerPID == 42 })
        var index = RegionIndex(windows: [window])
        let staleCross = DetectedRegion(kind: .element, frame: CGRect(x: -160, y: 36, width: 40, height: 16), windowID: 7, ownerPID: 42)
        index.add([staleCross], in: 7); index.add(found, in: 7)
        #expect(index.candidates(at: point) == found + [window])
        #expect(await detector.elements(at: .zero, in: window).isEmpty)
        #expect(await detector.elements(at: point, in: DetectedRegion(kind: .display, frame: area)).isEmpty)
    }

    @Test func onlyTheLatestPointRunsAfterAStallEvenWhenThePointerChangesApps() async {
        let (started, signal) = AsyncStream<Void>.makeStream(), gate = DispatchSemaphore(value: 0)
        defer { gate.signal(); signal.finish() }
        let calls = Mutex<[Int]>([])
        let detector = WindowRegions(timeout: .seconds(3)) { _, hit, _ in
            calls.withLock { $0.append(Int(hit.x)) }
            if hit == point {
                signal.yield()
                _ = gate.wait(timeout: .now() + 3)
            }
            return [area.insetBy(dx: 5, dy: 5)]
        }
        let window = DetectedRegion(kind: .window, frame: area, windowID: 7, ownerPID: 42)
        let other = DetectedRegion(kind: .window, frame: area, windowID: 8, ownerPID: 43)
        let first = Task { await detector.elements(at: point, in: window) }
        for await _ in started { break }
        let skipped = Task { await detector.elements(at: CGPoint(x: -140, y: 40), in: window) }
        #expect(await first.value.isEmpty)
        let last = Task { await detector.elements(at: CGPoint(x: -120, y: 40), in: other) }
        #expect(await skipped.value.isEmpty)
        #expect(calls.withLock { $0 } == [-150])
        gate.signal()
        #expect(await last.value.first?.windowID == 8)
        #expect(calls.withLock { $0 } == [-150, -120])
    }

    @Test func quickQueriesStartAtLeastTwentyMillisecondsApart() async throws {
        let times = Mutex<[ContinuousClock.Instant]>([])
        let detector = WindowRegions(timeout: .seconds(60)) { _, _, _ in times.withLock { $0.append(.now) }; return [] }
        let window = DetectedRegion(kind: .window, frame: area, windowID: 7, ownerPID: 42)
        _ = await detector.elements(at: point, in: window)
        _ = await detector.elements(at: CGPoint(x: -130, y: 40), in: window)
        let calls = times.withLock { $0 }
        try #require(calls.count == 2)
        #expect(calls[1] - calls[0] >= .milliseconds(19))
    }

    @Test func retinaJitterReusesTheSameControlUntilThePointerLeavesTheDeadbandOrModeChanges() async {
        let window = DetectedRegion(kind: .window, frame: area, windowID: 7, ownerPID: 42)
        let calls = Mutex<[CGFloat]>([])
        let control = CGRect(x: -153, y: 36, width: 12, height: 8)
        let detector = WindowRegions(timeout: .seconds(60)) { _, hit, _ in calls.withLock { $0.append(hit.x) }; return [control] }
        for i in 0...10 {
            let hit = CGPoint(x: point.x + CGFloat(i % 2), y: point.y)
            #expect(await detector.elements(at: hit, in: window).first?.frame == control)
        }
        #expect(calls.withLock { $0 } == [point.x])
        let next = CGPoint(x: point.x + 1.5, y: point.y)
        _ = await detector.elements(at: next, in: window)
        _ = await detector.elements(at: next, in: window, windowOnly: true)
        _ = await detector.elements(at: next, in: window)
        #expect(calls.withLock { $0 } == [point.x, next.x, next.x])
    }

    @Test func aSmallStepOutOfAControlAsksAgain() async {
        let window = DetectedRegion(kind: .window, frame: area, windowID: 7, ownerPID: 42), left = CGRect(x: -170, y: 36, width: 20.5, height: 8)
        let right = left.offsetBy(dx: left.width, dy: 0)
        let detector = WindowRegions(timeout: .seconds(60)) { _, hit, _ in hit.x < left.maxX ? [left] : hit.x < right.maxX ? [right] : [] }
        for (x, control) in [(left.maxX - 0.5, left), (left.maxX + 0.5, right), (left.maxX, right), (right.maxX - 0.5, right), (right.maxX + 0.5, nil), (right.maxX - 0.5, right)] {
            #expect(await detector.elements(at: CGPoint(x: x, y: 40), in: window).first?.frame == control)
        }
    }

    @Test func windowOnlyAndCancelledHoverDiscardLateAnswers() async {
        let window = DetectedRegion(kind: .window, frame: area, windowID: 7, ownerPID: 42)
        for windowOnly in [true, false] {
            let gate = DispatchSemaphore(value: 0), (events, started) = AsyncStream<Void>.makeStream()
            let detector = WindowRegions(timeout: .seconds(3)) { _, _, _ in
                started.yield()
                _ = gate.wait(timeout: .now() + 3)
                return [area.insetBy(dx: 5, dy: 5)]
            }
            let hover = Task { await detector.elements(at: point, in: window) }
            for await _ in events { break }
            if windowOnly { #expect(await detector.elements(at: point, in: window, windowOnly: true).isEmpty) }
            else { hover.cancel() }
            #expect(await hover.value.isEmpty)
            gate.signal()
            started.finish()
        }
    }

    @Test(.timeLimit(.minutes(1))) func aLateRefinementKeepsOnlyThePreviousControlStillUnderThePointer() async {
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let control = CGRect(x: -153, y: 36, width: 12, height: 8)
        let detector = WindowRegions(timeout: .milliseconds(150)) { _, hit, _ in
            if hit == point { return [control] }
            _ = gate.wait(timeout: .now() + 2)
            return []
        }
        let window = DetectedRegion(kind: .window, frame: area, windowID: 7, ownerPID: 42)
        while !Task.isCancelled, await detector.elements(at: point, in: window).first?.frame != control {}
        #expect(await detector.elements(at: CGPoint(x: -146, y: 40), in: window).first?.frame == control)
        #expect(await detector.elements(at: CGPoint(x: -100, y: 40), in: window).isEmpty)
    }

    @Test func timeoutAndMissingAccessibilityLeaveTheWindowSelectable() async {
        let window = DetectedRegion(kind: .window, frame: area, windowID: 7, ownerPID: 42)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let slow = WindowRegions(timeout: .milliseconds(30)) { _, _, _ in
            _ = gate.wait(timeout: .now() + 3)
            return [area.insetBy(dx: 5, dy: 5)]
        }
        let start = ContinuousClock.now
        var index = RegionIndex(windows: [window])
        for detector in [slow, WindowRegions { _, _, _ in [] }] {
            index.add(await detector.elements(at: point, in: window), in: 7)
            #expect(index.candidates(at: point) == [window])
        }
        #expect(ContinuousClock.now - start < .seconds(2))
    }
}
