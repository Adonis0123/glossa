import Foundation
import Testing
@testable import Glossa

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
