import Foundation
import Synchronization
import Testing
@testable import Glossa

@MainActor @Test func fallbackToFullArchiveStartsFreshAndRevokesDeltaCancellation() {
    let driver = UpdateProgress(hostBundle: .main, delegate: nil)
    driver.expectDownload(delta: true, length: 20)
    driver.showDownloadInitiated { Issue.record("Cancellation must end before extraction") }
    driver.showDownloadDidReceiveData(ofLength: 10)
    #expect(driver.fraction == 0.5)
    driver.showDownloadDidStartExtractingUpdate()
    driver.cancel()
    driver.expectDownload(delta: false, length: 100)
    #expect(driver.received == 0 && driver.total == 100 && driver.isDelta == false)
}

@MainActor @Test func onlySignedGitHubFeedsStartSparkle() async {
    let signed: [String: Any] = [
        "SUPublicEDKey": Data(repeating: 19, count: 32).base64EncodedString(),
        "SUFeedURL": "https://github.com/example/app/releases/latest/download/appcast.xml",
        "SURequireSignedFeed": true,
        "SUVerifyUpdateBeforeExtraction": true
    ]
    func channel(_ override: [String: Any]) -> Updater.Channel {
        Updater.Channel.resolve(signed.merging(override) { _, new in new }, preview: false, readOnly: false)
    }
    #expect(channel([:]) == .release)
    #expect(Updater.Channel.resolve([:], preview: false, readOnly: false) == .local)
    #expect(Updater.Channel.resolve(signed, preview: true, readOnly: false) == .local)
    #expect(Updater.Channel.resolve(signed, preview: false, readOnly: true) == .local)
    for bad in ["", "placeholder", Data(repeating: 0, count: 32).base64EncodedString()] {
        #expect(channel(["SUPublicEDKey": bad]) == .invalid)
    }
    for flag in ["SURequireSignedFeed", "SUVerifyUpdateBeforeExtraction"] {
        #expect(channel([flag: false]) == .invalid)
    }
    for path in ["..", ".private", "repo/../app", "app?x=1", "app#section", "%2Fother"] {
        #expect(channel(["SUFeedURL": "https://github.com/example/" + path + "/releases/latest/download/appcast.xml"]) == .invalid)
    }
    for prefix in ["http://github.com", "https://github.com.invalid", "https://example@github.com", "file:"] {
        #expect(channel(["SUFeedURL": prefix + "/example/app/releases/latest/download/appcast.xml"]) == .invalid)
    }
    #expect(Updater.Channel.local.manualInstaller != nil)
    #expect(Updater.Channel.invalid.manualInstaller == nil)
    #expect(Updater.Channel.release.manualInstaller == nil)

    let queue = DispatchQueue(label: "test.launchservices.open-queue")
    let outcomes = Mutex([false, true])
    let opener = ExternalLinkOpener { _ in
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: outcomes.withLock { $0.removeFirst() }) }
        }
    }
    for unsafe in ["javascript:alert(1)", "file:///etc/passwd", "http://example.com", "not a url"] {
        #expect(opener.open(unsafe) == nil && opener.failedAddress == unsafe && !opener.isOpening)
    }
    let first = opener.open(Updater.Channel.releases)
    #expect(opener.isOpening && opener.open(Updater.Channel.releases) == nil)
    await first?.value
    #expect(!opener.isOpening && opener.failedAddress == Updater.Channel.releases)
    await opener.open(Updater.Channel.releases)?.value
    #expect(!opener.isOpening && opener.failedAddress == nil)
}
