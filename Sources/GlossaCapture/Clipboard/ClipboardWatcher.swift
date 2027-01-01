import AppKit
import GlossaCore

public enum ClipboardAccess: Sendable, Equatable {
    case allowed, asks, denied
}

public enum CopyRefusal: Sendable, Equatable { case tooLarge, withoutFile }

public struct ClipRules: Sendable, Equatable {
    public var expiresSecrets: Bool
    public var ignoredApps: Set<String>

    public init(_ preferences: ClipboardPreferences) {
        expiresSecrets = preferences.expiresSecrets
        ignoredApps = Set(preferences.ignoredApps)
    }
}

@MainActor
public final class ClipboardWatcher {
    public var onCapture: ((ClipCapture) -> Void)?
    public var onAccessChange: ((ClipboardAccess) -> Void)?
    // WHY: The skipped copy produces no capture, so this is the only sign that `skipsNext` has ended.
    public var onSkip: (() -> Void)?
    // WHY: A copy that cannot be kept would otherwise vanish without a word.
    public var onRefusal: ((CopyRefusal) -> Void)?
    public private(set) var access = ClipboardAccess.allowed
    public private(set) var isRunning = false
    // WHY: One copy the user does not want kept. It ends after that copy.
    public var skipsNext = false

    static let interval: TimeInterval = 0.25
    static let tolerance: TimeInterval = 0.05
    private static let maxAttempts = 4

    private enum Pause: Hashable { case asleep, locked, switchedAway }
    private struct Copy {
        var changeCount: Int
        var apps: [ClipSource]
        var attempts = 0
    }

    private let pasteboard: NSPasteboard
    private let frontmost: @MainActor () -> ClipSource?
    private var rules = ClipRules(ClipboardPreferences())
    private var seen = 0
    private var copy: Copy?
    private var lastFront: ClipSource?
    private var timer: Timer?
    private var pauses: Set<Pause> = []
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

    public convenience init(_ pasteboard: NSPasteboard = .general) { self.init(pasteboard, frontmost: Self.frontmostApp) }

    init(_ pasteboard: NSPasteboard, frontmost: @escaping @MainActor () -> ClipSource?) {
        self.pasteboard = pasteboard
        self.frontmost = frontmost
    }

    // WHY: Starting again only replaces the rules. What is already on the clipboard is not recorded.
    public func start(_ rules: ClipRules) {
        self.rules = rules
        guard !isRunning else { return }
        isRunning = true
        seen = pasteboard.changeCount
        copy = nil
        lastFront = frontmost()
        checkAccess()
        ClipboardLoan.beforeWrite(on: pasteboard.name) { [weak self] in self?.poll() }
        observePauses()
        startTimer()
    }

    public func stop() {
        guard isRunning else { return }
        isRunning = false
        timer?.invalidate()
        timer = nil
        ClipboardLoan.beforeWrite(on: pasteboard.name, nil)
        for observer in observers { observer.center.removeObserver(observer.token) }
        observers = []
        pauses = []
    }

    // WHY: Public because opening the history or quitting must not wait for the next tick.
    public func poll(at date: Date = .now) {
        guard isRunning else { return }
        let front = frontmost(), before = lastFront ?? front
        lastFront = front
        checkAccess()
        let changeCount = pasteboard.changeCount
        // WHY: The clipboard is borrowed. The count stays unseen, so whatever is there after the loan is judged then.
        guard changeCount != seen, !ClipboardLoan.isActive(on: pasteboard.name) else { return }
        guard !ClipboardLoan.isSettled(changeCount, on: pasteboard.name) else { return finish(changeCount) }
        // WHY: Someone may copy a password and switch apps before the next look. Either app may be the one that copied.
        if copy?.changeCount != changeCount { copy = Copy(changeCount: changeCount, apps: [before, front].compactMap { $0 }) }
        // WHY: Every read would show the system's question again, or fail without a word. The panel tells the user instead.
        guard access == .allowed else { return finish(changeCount) }
        // WHY: An app clears the clipboard first and writes afterwards, and only the clearing moves the count. Until something is there, this copy is still to come.
        guard let types = pasteboard.types, !types.isEmpty else { return }
        if skipsNext {
            finish(changeCount)
            skipsNext = false
            onSkip?()
            return
        }
        guard !ClipReader.isUnwanted(pasteboard), case .app(let source) = origin(of: types) else { return finish(changeCount) }

        let reading = ClipReader.read(pasteboard, at: date)
        // WHY: Something was written during the read. A marker may be among it, so look again.
        guard pasteboard.changeCount == changeCount, pasteboard.types == types else { return }
        if !reading.isComplete, let attempts = copy?.attempts, attempts + 1 < Self.maxAttempts {
            copy?.attempts += 1
            return
        }
        finish(changeCount)
        if reading.isTooLarge { onRefusal?(.tooLarge) } else if reading.isWithoutFile { onRefusal?(.withoutFile) }
        guard var capture = reading.capture else { return }
        capture.source = source
        if rules.expiresSecrets, capture.kind != .file, ClipSecret.isLikely(capture.text) {
            capture.expiresAt = date.addingTimeInterval(ClipboardPreferences.secretLifetime)
        }
        onCapture?(capture)
    }

    private func finish(_ changeCount: Int) {
        seen = changeCount
        copy = nil
    }

    private enum Origin {
        case app(ClipSource?)
        // WHY: The user has excluded this app. Its contents are not even read.
        case ignored
    }

    private func origin(of types: [NSPasteboard.PasteboardType]) -> Origin {
        if let marker = pasteboard.string(forType: ClipReader.source), !marker.isEmpty {
            return rules.ignoredApps.contains(marker) ? .ignored : .app(Self.app(marker))
        }
        // WHY: The copy came from another device. The app in front here had no part in it.
        if types.contains(ClipReader.remote) { return .app(nil) }
        let apps = copy?.apps ?? []
        return apps.contains { rules.ignoredApps.contains($0.bundleID) } ? .ignored : .app(apps.first)
    }

    private func checkAccess() {
        let now: ClipboardAccess = switch pasteboard.accessBehavior {
        case .alwaysDeny: .denied
        case .ask: .asks
        // WHY: "Default" means macOS has never asked about Glossa. If the first read makes it ask, this changes to `.ask`.
        default: .allowed
        }
        guard now != access else { return }
        access = now
        onAccessChange?(now)
    }

    private func startTimer() {
        guard timer == nil, pauses.isEmpty else { return }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated { self.poll() }
        }
        timer.tolerance = Self.tolerance
        // WHY: An open menu or a window being dragged must not stop the watch.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    // WHY: Nobody can copy at a dark or locked screen, so the Mac may rest.
    private func observePauses() {
        let workspace = NSWorkspace.shared.notificationCenter, system = DistributedNotificationCenter.default()
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.pause(.asleep) }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.resume(.asleep) }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.pause(.switchedAway) }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.resume(.switchedAway) }
        observe(system, .init("com.apple.screenIsLocked")) { $0.pause(.locked) }
        observe(system, .init("com.apple.screenIsUnlocked")) { $0.resume(.locked) }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ act: @escaping @MainActor (ClipboardWatcher) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { act(self) } }
        }
        observers.append((center, token))
    }

    private func pause(_ reason: Pause) {
        // WHY: A copy made right before locking has not been seen yet.
        if pauses.isEmpty { poll() }
        pauses.insert(reason)
        timer?.invalidate()
        timer = nil
    }

    private func resume(_ reason: Pause) {
        pauses.remove(reason)
        startTimer()
    }

    private static func frontmostApp() -> ClipSource? {
        guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier else { return nil }
        return ClipSource(bundleID: id, name: app.localizedName ?? id)
    }

    private static func app(_ id: String) -> ClipSource {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.localizedName
        let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.deletingPathExtension().lastPathComponent
        return ClipSource(bundleID: id, name: running ?? installed ?? id)
    }
}
