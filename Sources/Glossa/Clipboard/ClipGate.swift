import AppKit
import GlossaCore
import LocalAuthentication

// WHY: One check covers filling a form with several fields. Locking the Mac ends it at once, even while the question is still open.
@MainActor
final class ClipGate {
    private static let grace: TimeInterval = 60
    private let ask: @MainActor () async -> Bool
    private let now: () -> TimeInterval
    private var openUntil: TimeInterval?
    private var question: Task<Bool, Never>?
    private var round = 0
    var onClose: () -> Void = {}
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

    init(ask: @escaping @MainActor () async -> Bool = ClipGate.askOwner, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.ask = ask
        self.now = now
        let close: @Sendable (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.close() } }
        let workspace = NSWorkspace.shared.notificationCenter, system = DistributedNotificationCenter.default()
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            observers.append((workspace, workspace.addObserver(forName: name, object: nil, queue: .main, using: close)))
        }
        observers.append((system, system.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main, using: close)))
    }

    isolated deinit { for observer in observers { observer.center.removeObserver(observer.token) } }

    func close() {
        openUntil = nil
        question = nil
        round += 1
        onClose()
    }

    func open() async -> Bool {
        if let openUntil, openUntil > now() { return true }
        // WHY: The panel and the library may both ask. The owner sees one question.
        let asked = round
        if let question {
            let isOwner = await question.value
            return isOwner && asked == round
        }
        let question = Task { [ask] in await ask() }
        self.question = question
        let isOwner = await question.value
        guard asked == round else { return false }
        self.question = nil
        if isOwner { openUntil = now() + Self.grace }
        return isOwner
    }

    private static func askOwner() async -> Bool {
        let reason = UIStrings.text("show an item from a private category", "查看私密分类中的内容")
        return (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true
    }
}
