import AppKit
import Observation
import Sparkle

/// Sparkle owns the update cycle and its preferences. Previews and local
/// builds without a release key never instantiate a network-capable updater.
@MainActor @Observable
final class Updater: NSObject, @MainActor SPUStandardUserDriverDelegate {
    enum Channel: Equatable {
        case local, release, invalid

        // Never build a recovery link from an unverified feed.
        static let releases = "https://github.com/Adonis0123/glossa/releases"

        var manualInstaller: URL? {
            guard self == .local else { return nil }
            return URL(string: Self.releases + "/latest/download/Glossa.dmg")
        }

        static func resolve(_ info: [String: Any], preview: Bool, readOnly: Bool) -> Self {
            guard !preview, !readOnly, let encoded = info["SUPublicEDKey"] as? String else { return .local }
            guard let key = Data(base64Encoded: encoded), key.count == 32, key.contains(where: { $0 != 0 }),
                  let feed = info["SUFeedURL"] as? String,
                  feed.wholeMatch(of: /https:\/\/github\.com\/[A-Za-z0-9-]+\/[A-Za-z0-9_][A-Za-z0-9._-]*\/releases\/latest\/download\/appcast\.xml/) != nil,
                  URL(string: feed)?.standardized.absoluteString == feed,
                  info["SURequireSignedFeed"] as? Bool == true,
                  info["SUVerifyUpdateBeforeExtraction"] as? Bool == true else { return .invalid }
            return .release
        }
    }

    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored var onChange: (() -> Void)?
    private(set) var channel: Channel = .local
    private(set) var canCheck = false
    private(set) var automatic = false
    private(set) var downloads = false
    private(set) var allowsDownloads = false
    private(set) var lastCheck: Date?
    private(set) var availableVersion: String? {
        didSet { onChange?() }
    }

    func start() {
        guard controller == nil else { return }
        let bundle = Bundle.main
        channel = Channel.resolve(bundle.infoDictionary ?? [:],
                                  preview: bundle.bundleIdentifier == LaunchContext.previewID,
                                  readOnly: LaunchContext.needsInstallation)
        guard channel == .release else { return }
        let driver = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: self)
        let updater = driver.updater
        guard updater.feedURL?.absoluteString == bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String else {
            channel = .invalid
            return
        }
        do {
            try updater.start()
        } catch {
            channel = .invalid
            return
        }
        controller = driver
        func watch<Value>(_ key: KeyPath<SPUUpdater, Value>) -> NSKeyValueObservation {
            updater.observe(key, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.refresh() }
            }
        }
        observations = [watch(\.canCheckForUpdates), watch(\.lastUpdateCheckDate),
                        watch(\.automaticallyChecksForUpdates), watch(\.automaticallyDownloadsUpdates),
                        watch(\.allowsAutomaticUpdates)]
        refresh()
    }

    private func refresh() {
        guard let updater = controller?.updater else { return }
        canCheck = updater.canCheckForUpdates
        automatic = updater.automaticallyChecksForUpdates
        allowsDownloads = automatic && updater.allowsAutomaticUpdates
        downloads = allowsDownloads && updater.automaticallyDownloadsUpdates
        lastCheck = updater.lastUpdateCheckDate
        onChange?()
    }

    func setAutomatic(_ enabled: Bool) {
        guard let updater = controller?.updater else { return }
        if !enabled && updater.automaticallyDownloadsUpdates { updater.automaticallyDownloadsUpdates = false }
        updater.automaticallyChecksForUpdates = enabled
        refresh()
    }

    func setDownloads(_ enabled: Bool) {
        guard allowsDownloads else { return }
        controller?.updater.automaticallyDownloadsUpdates = enabled
        refresh()
    }

    func check() {
        guard let controller, controller.updater.canCheckForUpdates else { return }
        controller.checkForUpdates(nil)
        refresh()
    }

    var actionTitle: String {
        if channel != .release { return UIStrings.text("Software Update…", "软件更新…") }
        if let availableVersion { return UIStrings.text("Update to ", "更新至 ") + availableVersion + "…" }
        return canCheck ? UIStrings.Menu.checkForUpdates : UIStrings.text("Checking for Updates…", "正在检查更新…")
    }

    // Menu-bar apps have no Dock badge. A scheduled check can wait for
    // the user to bring Sparkle's window forward from the menu.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                              andInImmediateFocus immediateFocus: Bool) -> Bool {
        immediateFocus
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                   state: SPUUserUpdateState) {
        guard !state.userInitiated else { return }
        availableVersion = String(update.displayVersionString.prefix(36))
        refresh()
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { availableVersion = nil }
    func standardUserDriverWillFinishUpdateSession() { availableVersion = nil }
}
