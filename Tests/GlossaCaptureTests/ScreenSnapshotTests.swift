import Foundation
import GlossaCore
import ScreenCaptureKit
import Testing
@testable import GlossaCapture

@Suite struct ScreenSnapshotTests {
    @Test func declinedScreenRecordingDuringASnapshotReadsAsAMissingPermission() {
        let declined = NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.userDeclined.rawValue)
        #expect(ScreenCapturer.captureError(from: declined) as? CaptureError == .permissionDenied(.screenRecording))
        #expect(ScreenCapturer.captureError(from: CaptureError.noText) as? CaptureError == .noText)
        let other = NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.failedToStart.rawValue)
        #expect((ScreenCapturer.captureError(from: other) as NSError).code == SCStreamError.Code.failedToStart.rawValue)
    }

    @Test func prewarmSharesThePendingListAndKeepsOnlyMatchingDisplayAndPinFilters() async throws {
        let cache = DisplayFilterCache<[ScreenCapturer.Target]>()
        let frame = CGRect(x: -100, y: 0, width: 100, height: 80)
        let one = [ScreenCapturer.Screen(id: 3, frame: frame, backingScaleFactor: 1)]
        let retina = [ScreenCapturer.Screen(id: 3, frame: frame, backingScaleFactor: 2)]
        let load: DisplayFilterCache<[ScreenCapturer.Target]>.Load = { screens, ids in
            (screens.map { ScreenCapturer.Target(screen: $0, filter: SCContentFilter()) }, !ids.contains(99))
        }
        let early = await cache.lookup(one, showing: [4], load: load)
        let simultaneous = await cache.lookup(one, showing: [4], load: load)
        #expect(simultaneous.id == early.id)
        _ = try await early.task.value
        let empty = try await cache.lookup(one, showing: [], load: load).task.value
        let ready = try #require(await cache.lookup(one, showing: [4], load: load).ready?.first?.filter)
        #expect(!SnapshotOptions().allowsUnfilteredRect)
        for raw in [false, true, false] {
            let options = SnapshotOptions(visibleWindows: [4], allowsUnfilteredRect: raw)
            let targets = try await ScreenCapturer.withTargets(options, on: one, cache: cache) { $0 }
            #expect(targets.map(\.screen) == one)
            #expect(raw ? targets.first?.filter == nil : targets.first?.filter === ready)
        }
        let changed = await cache.lookup(one, showing: [7], load: load)
        #expect(changed.id != early.id)
        #expect(await cache.lookup(one, showing: [], load: load).ready?.first?.filter === empty.first?.filter)
        let scaled = await cache.lookup(retina, showing: [7], load: load)
        #expect(scaled.id != changed.id)
        _ = try await scaled.task.value
        await cache.discard(changed.id, showing: [7])
        #expect(await cache.lookup(retina, showing: [7], load: load).id == scaled.id)
        let incomplete = await cache.lookup(retina, showing: [99], load: load)
        _ = try await incomplete.task.value
        #expect(await cache.lookup(retina, showing: [99], load: load).id != incomplete.id)
    }

    @Test func bothCapturePathsMatchTheOverlayBackingPixelsAndShowThePointerOnlyWhenAsked() {
        let frame = CGRect(x: -982, y: 36, width: 982, height: 1512)
        for scale in [1, 2] {
            let screen = ScreenCapturer.Screen(id: 7, frame: frame, backingScaleFactor: CGFloat(scale))
            let stream = screen.configuration(), rectangle = screen.rectangleConfiguration()
            #expect(stream.width == 982 * scale && stream.height == 1512 * scale)
            #expect(rectangle.width == stream.width && rectangle.height == stream.height)
            #expect(!stream.showsCursor && !rectangle.showsCursor && !stream.capturesAudio)
            #expect(screen.configuration(showsPointer: true).showsCursor && screen.rectangleConfiguration(showsPointer: true).showsCursor)
            let crop = screen.configuration(crop: CGRect(x: 12, y: 7, width: 64.5, height: 32.5))
            #expect(crop.width == (scale == 1 ? 65 : 129) && crop.height == (scale == 1 ? 33 : 65))
        }
    }
}
