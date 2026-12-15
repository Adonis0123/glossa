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

@Test func terminalAndMisconfiguredPreviewsCannotStartAppKit() {
    let app = URL(fileURLWithPath: "/tmp/Fixture.app")
    let program = app.appendingPathComponent("Contents/MacOS/Fixture")
    let raw = URL(fileURLWithPath: "/tmp/Debug/Glossa")
    let previewID = LaunchContext.previewID
    #expect(!LaunchContext.allows(bundle: raw, identifier: nil, executable: raw, parent: 2, preview: false))
    #expect(!LaunchContext.allows(bundle: app, identifier: previewID, executable: raw, parent: 1, preview: true))
    #expect(!LaunchContext.allows(bundle: app, identifier: previewID, executable: program, parent: 42, preview: true))
    #expect(!LaunchContext.allows(bundle: app, identifier: "live", executable: program, parent: 42, preview: false))
    #expect(!LaunchContext.allows(bundle: raw, identifier: "live", executable: raw, parent: 1, preview: false))
    #expect(!LaunchContext.allows(bundle: app, identifier: previewID, executable: program, parent: 1, preview: false))
    #expect(!LaunchContext.allows(bundle: app, identifier: "live", executable: program, parent: 1, preview: true))
    #expect(LaunchContext.allows(bundle: app, identifier: previewID, executable: program, parent: 1, preview: true))
    #expect(LaunchContext.allows(bundle: app, identifier: "live", executable: program, parent: 1, preview: false))
}
