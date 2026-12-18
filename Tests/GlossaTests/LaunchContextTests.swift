import Foundation
import Testing
@testable import Glossa

@Test func installationGuideOnlyRevealsTheOriginalReadOnlyCopy() {
    typealias Source = LaunchContext.InstallationSource
    let installed = URL(fileURLWithPath: "/Applications/Glossa.app")
    let mounted = URL(fileURLWithPath: "/Volumes/Glossa/Glossa.app")
    let relocated = URL(fileURLWithPath: "/tmp/AppTranslocation/fixture/d/Glossa.app")
    #expect(Source(bundle: installed, readOnly: false) == nil)
    #expect(Source(bundle: mounted, readOnly: true) == .readOnly)
    #expect(Source(bundle: relocated, readOnly: true) == .translocated)
    #expect(Source(bundle: relocated, readOnly: false) == .translocated)
    #expect(Source(bundle: URL(fileURLWithPath: "/tmp/AppTranslocationDemo/Glossa.app"), readOnly: false) == nil)
}

@Test func terminalAndMisconfiguredPreviewsCannotStartAppKit() throws {
    let app = URL(fileURLWithPath: "/tmp/Fixture.app")
    #expect(LaunchContext.Request(arguments: [], login: true) == .silent)
    #expect(LaunchContext.Request(arguments: ["--open-translate"], login: false) == .composer)
    #expect(LaunchContext.Request(arguments: ["--open-image", app.path], login: false) == .image(app))
    for request in [LaunchContext.Request.settings, .engines, .composer, .image(app)] {
        #expect(request.openURL.flatMap(LaunchContext.Request.init(url:)) == request)
    }
    #expect(LaunchContext.Request(url: try #require(URL(string: "glossa://composer?text=ignored"))) == nil)
    #expect(LaunchContext.Request(url: try #require(URL(string: "glossa://image/file"))) == nil)
    let program = app.appendingPathComponent("Contents/MacOS/Fixture")
    let raw = URL(fileURLWithPath: "/tmp/Debug/Glossa")
    let previewID = LaunchContext.previewID
    #expect(!LaunchContext.allows(bundle: raw, identifier: "live", executable: raw, parent: 1, preview: false))
    #expect(!LaunchContext.allows(bundle: app, identifier: previewID, executable: raw, parent: 1, preview: true))
    #expect(!LaunchContext.allows(bundle: app, identifier: previewID, executable: program, parent: 42, preview: true))
    #expect(!LaunchContext.allows(bundle: app, identifier: previewID, executable: program, parent: 1, preview: false))
    #expect(!LaunchContext.allows(bundle: app, identifier: "live", executable: program, parent: 1, preview: true))
    #expect(LaunchContext.allows(bundle: app, identifier: previewID, executable: program, parent: 1, preview: true))
    #expect(LaunchContext.allows(bundle: app, identifier: "live", executable: program, parent: 1, preview: false))
    #expect(LaunchContext.hasConflictingProductionInstance(currentPID: 100, otherPIDs: [200], isPreview: false, needsInstallation: false))
    #expect(!LaunchContext.hasConflictingProductionInstance(currentPID: 100, otherPIDs: [100], isPreview: false, needsInstallation: false))
    #expect(!LaunchContext.hasConflictingProductionInstance(currentPID: 100, otherPIDs: [200], isPreview: true, needsInstallation: false))
    #expect(!LaunchContext.hasConflictingProductionInstance(currentPID: 100, otherPIDs: [200], isPreview: false, needsInstallation: true))

    #expect(!PreviewSnapshots.shouldShowMenuBarIcon(isPreview: true))
    #expect(PreviewSnapshots.shouldShowMenuBarIcon(isPreview: false))
    #expect(PreviewSnapshots.shouldTerminateAfterWindowDismiss(isLivePreview: true, isRendering: false, hasVisiblePreviewWindow: false, needsInstallation: false))
    #expect(!PreviewSnapshots.shouldTerminateAfterWindowDismiss(isLivePreview: true, isRendering: false, hasVisiblePreviewWindow: true, needsInstallation: false))
    #expect(!PreviewSnapshots.shouldTerminateAfterWindowDismiss(isLivePreview: true, isRendering: true, hasVisiblePreviewWindow: false, needsInstallation: false))
    #expect(!PreviewSnapshots.shouldTerminateAfterWindowDismiss(isLivePreview: false, isRendering: false, hasVisiblePreviewWindow: false, needsInstallation: false))

    let lease = FileManager.default.temporaryDirectory.appendingPathComponent("glossa-lease-\(UUID().uuidString)")
    let closed = URL(fileURLWithPath: lease.path + ".closed")
    defer { try? FileManager.default.removeItem(at: lease); try? FileManager.default.removeItem(at: closed) }
    PreviewSnapshots.markClosedByUserIfLeased(environment: ["GLOSSA_STUBS": "1", "GLOSSA_PREVIEW_LEASE": lease.path])
    #expect(!FileManager.default.fileExists(atPath: closed.path))
    try Data().write(to: lease)
    PreviewSnapshots.markClosedByUserIfLeased(environment: ["GLOSSA_STUBS": "1", "GLOSSA_PREVIEW_LEASE": lease.path])
    #expect(FileManager.default.fileExists(atPath: closed.path))
}
