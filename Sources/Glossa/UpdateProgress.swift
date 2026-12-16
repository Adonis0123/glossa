import Foundation
import Observation
import Sparkle

// WHY: Only a user-approved transfer belongs in Settings. Sparkle still owns consent, errors and installation.
@MainActor @Observable
final class UpdateProgress: SPUStandardUserDriver {
    enum Stage { case idle, downloading, preparing, ready }

    @ObservationIgnored var onStageChange: ((Bool) -> Void)?
    @ObservationIgnored private var cancelDownload: (() -> Void)?
    @ObservationIgnored private var install: ((SPUUserUpdateChoice) -> Void)?
    private(set) var stage: Stage = .idle {
        didSet {
            if oldValue != stage { onStageChange?(oldValue == .idle) }
        }
    }
    private(set) var isDelta: Bool?
    private(set) var received: UInt64 = 0
    private(set) var total: UInt64 = 0
    var installOnQuit = false
    private var extraction: Double?

    var isActive: Bool { stage != .idle }
    var fraction: Double? {
        switch stage {
        case .downloading: total > 0 && received <= total ? Double(received) / Double(total) : nil
        case .preparing: extraction
        case .idle, .ready: nil
        }
    }

    // WHY: Sparkle can retry a failed delta with the full ZIP in the same session.
    func expectDownload(delta: Bool, length: UInt64) {
        isDelta = delta
        total = length
        received = 0
        installOnQuit = false
    }

    override func showDownloadInitiated(cancellation: @escaping () -> Void) {
        cancelDownload = cancellation
        received = 0
        stage = .downloading
    }

    override func showDownloadDidReceiveExpectedContentLength(_ length: UInt64) {
        if length > 0 { total = length }
    }

    override func showDownloadDidReceiveData(ofLength length: UInt64) {
        received += min(length, UInt64.max - received)
    }

    override func showDownloadDidStartExtractingUpdate() {
        cancelDownload = nil
        extraction = nil
        stage = .preparing
    }

    override func showExtractionReceivedProgress(_ progress: Double) {
        extraction = (0...1).contains(progress) ? progress : nil
    }

    override func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        installOnQuit = false
        install = reply
        stage = .ready
    }

    func cancel() {
        guard let cancelDownload else { return }
        reset()
        cancelDownload()
    }

    func finish(onQuit: Bool) {
        guard let install else { return }
        installOnQuit = onQuit
        reset()
        install(onQuit ? .dismiss : .install)
    }

    func reset() {
        cancelDownload = nil
        install = nil
        isDelta = nil
        stage = .idle
    }

    override func dismissUpdateInstallation() {
        reset()
        super.dismissUpdateInstallation()
    }
}
