import Foundation
import GlossaCore
import Testing
@testable import Glossa

@Suite struct AppleLanguagePacksTests {
    @Test func aNewCheckHidesTheStaleResult() {
        #expect(ApplePackStatus(.ready, checking: true) == .checking)
        #expect(ApplePackStatus(.needsSetup("missing"), checking: true) == .checking)
    }

    @Test func onlyAConfirmedMissingPairOffersTheDownloadGuide() {
        #expect(ApplePackStatus(.ready, checking: false) == .installed)
        #expect(ApplePackStatus(.needsSetup("missing"), checking: false) == .needsDownload)
        #expect(ApplePackStatus(nil, checking: false) == .unavailable)
    }

    @Test func onlySystemSettingsInASystemApplicationDirectoryCanOpenThePane() {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let system = root.appendingPathComponent("System/Applications", isDirectory: true)
        let expected = system.appendingPathComponent("System Settings.app")
        let lookalike = root.appendingPathComponent("Applications/System Settings.app")
        #expect(AppleLanguageSettings.isSystemSettings(expected, in: [system]))
        #expect(!AppleLanguageSettings.isSystemSettings(lookalike, in: [system]))
        #expect(!AppleLanguageSettings.isSystemSettings(system.appendingPathComponent("Other.app"), in: [system]))
        #expect(!AppleLanguageSettings.isSystemSettings(expected, in: []))
    }
}
