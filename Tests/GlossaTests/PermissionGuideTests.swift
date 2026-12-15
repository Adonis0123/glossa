import AppKit
import GlossaCore
import Testing
@testable import Glossa

@MainActor @Test func permissionGuideOnlyTrustsTheSystemAndCanReopenAfterDismissal() {
    var allowed: Set<Permission> = []
    var requested: [Permission] = []
    var opened: [Permission] = []
    var resumed = 0
    let guide = PermissionGuide(permissions: .init(
        isGranted: { allowed.contains($0) },
        request: { requested.append($0) },
        openSettings: { opened.append($0) }
    ), onAccessibilityGranted: { resumed += 1 }, back: {})
    guide.refresh()
    #expect(requested.isEmpty && opened.isEmpty)
    guide.start(.accessibility, openSettings: true)
    #expect(requested == [.accessibility])
    #expect(opened == [.accessibility])
    guide.refresh()
    #expect(guide.pending == .accessibility && guide.granted.isEmpty && resumed == 0)
    guide.dismiss()
    #expect(guide.pending == nil)
    guide.start(.accessibility)
    #expect(requested == [.accessibility])
    #expect(opened == [.accessibility, .accessibility])
    allowed.insert(.screenRecording)
    guide.refresh()
    #expect(guide.pending == .accessibility && resumed == 0)
    allowed.insert(.accessibility)
    guide.refresh()
    guide.refresh()
    #expect(guide.pending == nil && guide.granted == allowed && resumed == 1)
    guide.start(.accessibility, openSettings: true)
    #expect(guide.pending == nil && requested.count == 1 && opened.count == 2)
}

@MainActor @Test func permissionGuideFollowsCaptureWithoutRequestingTwice() {
    var allowed = false
    let guide = PermissionGuide(permissions: .init(
        isGranted: { $0 == .screenRecording && allowed },
        request: { _ in Issue.record("Capture has its own prompt") },
        openSettings: { _ in Issue.record("Do not skip the system prompt") }
    ), onAccessibilityGranted: {}, back: {})
    guide.followCaptureRequest()
    #expect(guide.pending == .screenRecording && guide.requested == [.screenRecording])
    allowed = true
    guide.refresh()
    #expect(guide.pending == nil && guide.granted == [.screenRecording])
}

@MainActor @Test func permissionDragExportsOnlyTheInstalledBundleURL() {
    let url = URL(fileURLWithPath: "/Applications/Glossa Beta.app", isDirectory: true)
    let item = AppDragSource.item(bundle: url, identifier: "test.glossa")
    #expect(item.types == [.fileURL])
    #expect(item.string(forType: .fileURL) == url.absoluteString)
    let preview = AppDragSource.item(bundle: url, identifier: LaunchContext.previewID)
    #expect(preview.string(forType: .fileURL) == nil)
    #expect(preview.string(forType: .URL) == nil)
}
