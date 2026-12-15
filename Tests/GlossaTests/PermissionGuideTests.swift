import AppKit
import GlossaCore
import Testing
@testable import Glossa

@Test func permissionGuideUsesThePickerStartingWithMacOS273() {
    for permission in Permission.allCases {
        for (major, minor, picker) in [(26, 6, false), (27, 2, false), (27, 3, true), (28, 0, true)] {
            let version = OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 1)
            let pane = PermissionPane(permission, version: version)
            #expect(pane.usesPicker == picker)
            #expect(pane.instructions.contains(pane.name))
            #expect(pane.instructions.contains("Glossa"))
        }
    }
}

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

@MainActor @Test func permissionGuideHandlesAnImmediateGrantAndSwitchesPanes() {
    var allowed: Set<Permission> = []
    var opened: [Permission] = []
    let guide = PermissionGuide(permissions: .init(
        isGranted: { allowed.contains($0) },
        request: { if $0 == .screenRecording { allowed.insert($0) } },
        openSettings: { opened.append($0) }
    ), onAccessibilityGranted: { Issue.record("Screen Recording must not start shortcuts") }, back: {})
    guide.start(.accessibility, openSettings: true)
    guide.start(.screenRecording, openSettings: true)
    #expect(opened == [.accessibility])
    #expect(guide.pending == nil && guide.granted == [.screenRecording])
    allowed.removeAll()
    guide.start(.screenRecording)
    #expect(guide.pending == .screenRecording && guide.granted.isEmpty)
    #expect(opened == [.accessibility, .screenRecording])
    guide.dismiss()
}

@MainActor @Test func permissionGuidePrefersBelowAndKeepsAddReachableOnSmallDisplays() {
    let size = CGSize(width: 442, height: 131)
    let display = CGRect(x: -1600, y: -180, width: 1600, height: 950)
    let settings = CGRect(x: -1150, y: 50, width: 700, height: 650)
    let origin = PermissionGuide.origin(size: size, settings: settings, screen: display)
    #expect(display.contains(CGRect(origin: origin, size: size)))
    #expect(origin.y + size.height < settings.minY)
    let small = CGRect(x: 0, y: 30, width: 1024, height: 690)
    let full = CGRect(x: 95, y: 35, width: 830, height: 680)
    let fallback = PermissionGuide.origin(size: size, settings: full, screen: small)
    let panel = CGRect(origin: fallback, size: size)
    #expect(small.contains(panel))
    #expect(!panel.contains(CGPoint(x: full.minX + 235, y: full.minY + 30)))
    #expect(panel.maxX < full.maxX - 60)
    let wide = CGRect(x: 0, y: 0, width: 1920, height: 768)
    let tall = CGRect(x: 600, y: 50, width: 720, height: 680)
    let side = PermissionGuide.origin(size: size, settings: tall, screen: wide)
    #expect(wide.contains(CGRect(origin: side, size: size)))
    #expect(!tall.intersects(CGRect(origin: side, size: size)))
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

@MainActor @Test func permissionDragStartsOnlyOncePerPress() throws {
    let view = AppDragSource.DragView()
    let press = try #require(NSEvent.mouseEvent(
        with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
    ))
    view.mouseDown(with: press)
    #expect(view.takeDragItem() != nil)
    #expect(view.takeDragItem() == nil)
    view.mouseDown(with: press)
    #expect(view.takeDragItem() != nil)
}
