import Foundation
import GlossaCore
import ScreenCaptureKit
import Testing
@testable import GlossaCapture

@Test func declinedScreenRecordingDuringASnapshotReadsAsAMissingPermission() {
    let declined = NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.userDeclined.rawValue)
    #expect(ScreenCapturer.captureError(from: declined) as? CaptureError == .permissionDenied(.screenRecording))
    #expect(ScreenCapturer.captureError(from: CaptureError.noText) as? CaptureError == .noText)
    let other = NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.failedToStart.rawValue)
    #expect((ScreenCapturer.captureError(from: other) as NSError).code == SCStreamError.Code.failedToStart.rawValue)
}
