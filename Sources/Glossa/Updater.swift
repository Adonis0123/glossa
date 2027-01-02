import AppKit
import Observation
import Sparkle

// WHY: Previews and builds without a release key must never start a network-capable updater.
@MainActor @Observable
final class Updater: NSObject, @MainActor SPUStandardUserDriverDelegate, @MainActor SPUUpdaterDelegate {
    enum Channel: Equatable {
        case local, release, invalid

        // WHY: Never build a recovery link from an unverified feed.
        static let releases = "https://github.com/Adonis0123/keyling/releases"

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

    @ObservationIgnored private var engine: SPUUpdater?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var showProgress: (() -> Void)?
    @ObservationIgnored var hasOpenDraft: () -> Bool = { false }
    private(set) var progress: UpdateProgress?
    private(set) var inSession = false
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
        guard engine == nil else { return }
        let bundle = Bundle.main
        channel = Channel.resolve(bundle.infoDictionary ?? [:],
                                  preview: bundle.bundleIdentifier == LaunchContext.previewID,
                                  readOnly: LaunchContext.needsInstallation)
        guard channel == .release else { return }
        let driver = UpdateProgress(hostBundle: bundle, delegate: self)
        driver.onStageChange = { [weak self] began in
            self?.onChange?()
            if began { self?.showProgress?() }
        }
        let updater = SPUUpdater(hostBundle: bundle, applicationBundle: bundle, userDriver: driver, delegate: self)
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
        engine = updater
        progress = driver
        func watch<Value>(_ key: KeyPath<SPUUpdater, Value>) -> NSKeyValueObservation {
            updater.observe(key, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.refresh() }
            }
        }
        observations = [watch(\.canCheckForUpdates), watch(\.sessionInProgress), watch(\.lastUpdateCheckDate),
                        watch(\.automaticallyChecksForUpdates), watch(\.automaticallyDownloadsUpdates),
                        watch(\.allowsAutomaticUpdates)]
        refresh()
    }

    private func refresh() {
        guard let updater = engine else { return }
        canCheck = updater.canCheckForUpdates
        inSession = updater.sessionInProgress
        automatic = updater.automaticallyChecksForUpdates
        allowsDownloads = automatic && updater.allowsAutomaticUpdates
        downloads = allowsDownloads && updater.automaticallyDownloadsUpdates
        lastCheck = updater.lastUpdateCheckDate
        onChange?()
    }

    func setAutomatic(_ enabled: Bool) {
        guard let updater = engine else { return }
        if !enabled && updater.automaticallyDownloadsUpdates { updater.automaticallyDownloadsUpdates = false }
        updater.automaticallyChecksForUpdates = enabled
        refresh()
    }

    func setDownloads(_ enabled: Bool) {
        guard allowsDownloads else { return }
        engine?.automaticallyDownloadsUpdates = enabled
        refresh()
    }

    func check() {
        if progress?.isActive == true {
            showProgress?()
            return
        }
        guard let engine, engine.canCheckForUpdates else { return }
        engine.checkForUpdates()
        refresh()
    }

    var canOpen: Bool { canCheck || progress?.isActive == true }

    var actionTitle: String {
        if channel != .release { return UIStrings.text("Software Update…", "软件更新…") }
        if progress?.stage == .ready { return UIStrings.text("Update Ready…", "更新已就绪…") }
        if progress?.isActive == true { return UIStrings.text("View Update Progress…", "查看更新进度…") }
        if let availableVersion { return UIStrings.text("Update to ", "更新至 ") + availableVersion + "…" }
        if canCheck && (inSession || progress?.installOnQuit == true) { return UIStrings.text("View Update…", "查看更新…") }
        if progress?.isDelta != nil { return UIStrings.text("Updating in the background…", "正在后台更新…") }
        return canCheck ? UIStrings.Menu.checkForUpdates : UIStrings.text("Checking for Updates…", "正在检查更新…")
    }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        progress?.expectDownload(delta: item.isDeltaUpdate, length: item.contentLength)
        onChange?()
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        progress?.installOnQuit = true
        // WHY: Sparkle keeps scheduling checks only when it retains control of the installer.
        return false
    }

    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate updateItem: SUAppcastItem,
                 state: SPUUserUpdateState) {
        if choice == .skip { progress?.installOnQuit = false }
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        progress?.reset()
    }

    // WHY: Menu-bar apps have no Dock badge. Users may need to bring a scheduled update forward from the menu.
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

    #if DEBUG
    func previewUpdate(_ scene: String?) {
        guard PreviewSnapshots.isAutomated, engine == nil else { return }
        channel = .release
        canCheck = true
        automatic = true
        allowsDownloads = true
        downloads = true
        lastCheck = Date(timeIntervalSince1970: 1_797_392_700)
        let driver = UpdateProgress(hostBundle: .main, delegate: nil)
        progress = driver
        if scene == "updateDownload" {
            driver.expectDownload(delta: true, length: 571_262)
            driver.showDownloadInitiated {}
            driver.showDownloadDidReceiveData(ofLength: 190_420)
        } else if scene == "updateReady" {
            driver.showReady { _ in }
        }
    }
    #endif
}
