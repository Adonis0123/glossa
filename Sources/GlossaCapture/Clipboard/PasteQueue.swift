import AppKit
import GlossaCore

// WHY: Pastes several clips one at a time. The user presses Command-V, and the next clip is loaded once the app has read this one.
@MainActor
public final class PasteQueue {
    public struct State: Sendable, Equatable {
        public var ids: [Clip.ID]
        public var index = 0
        public var remaining: Int { ids.count - index }
        public var current: Clip.ID? { ids.indices.contains(index) ? ids[index] : nil }
    }

    // WHY: An app may ask for several formats in a row. Replacing the clip between two of them would paste a mixture.
    static let quietPeriod: TimeInterval = 0.2
    // WHY: Another clipboard app may have read the clip first. The system then answers the paste itself, and nobody tells us.
    static let earlyReadDelay: TimeInterval = 0.5
    // WHY: Command-V with nothing to paste into. A read long after it is not that paste.
    static let patience: TimeInterval = 8
    private static let idlePace: Duration = .milliseconds(250)
    private static let busyPace: Duration = .milliseconds(25)

    private enum Stage {
        case loading
        case ready([PasteboardItemSnapshot])
        case offered(at: TimeInterval, pressed: TimeInterval?, read: TimeInterval?)
    }

    public private(set) var state: State? {
        didSet { if state != oldValue { onChange?(state) } }
    }
    public var onChange: ((State?) -> Void)?
    // WHY: A queue also ends when the last clip is skipped or something else is copied. Only this means everything was pasted.
    public private(set) var isFinished = false
    private let paster: ClipPaster
    private let load: @MainActor (Clip.ID) async -> [PasteboardItemSnapshot]?
    private let clock: @MainActor () -> TimeInterval
    private let watchesKeys: Bool
    private var stage = Stage.loading
    private var expected = 0
    private var loading: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var monitors: [Any] = []

    // WHY: Seeing Command-V needs Accessibility. Without it the queue stays on its first clip.
    public convenience init(paster: ClipPaster, load: @escaping @MainActor (Clip.ID) async -> [PasteboardItemSnapshot]?) {
        // WHY: Key events carry the time they happened on this clock, so a read that is reported first still counts as the later one.
        self.init(paster: paster, load: load, clock: { ProcessInfo.processInfo.systemUptime }, watchesKeys: true)
    }

    init(paster: ClipPaster, load: @escaping @MainActor (Clip.ID) async -> [PasteboardItemSnapshot]?,
         clock: @escaping @MainActor () -> TimeInterval, watchesKeys: Bool) {
        self.paster = paster
        self.load = load
        self.clock = clock
        self.watchesKeys = watchesKeys
    }

    public func start(_ ids: [Clip.ID]) {
        guard !ids.isEmpty else { return stop() }
        expected = paster.pasteboard.changeCount
        isFinished = false
        if watchesKeys, monitors.isEmpty { watchKeys() }
        state = State(ids: ids)
        loadCurrent()
        tick()
    }

    // WHY: A clip that was just pasted stays where it is. Only what is still to come changes order.
    public func reverse() {
        guard var next = state else { return }
        if case .offered(_, .some, _) = stage {
            next.ids[(next.index + 1)...].reverse()
            state = next
        } else {
            next.ids[next.index...].reverse()
            guard next != state else { return }
            state = next
            loadCurrent()
        }
    }

    public func skip() { if state != nil { advance() } }

    // WHY: The current clip stays on the clipboard, as after any copy.
    public func stop() {
        loading?.cancel()
        ticker?.cancel()
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        stage = .loading
        state = nil
    }

    func userPasted(at time: TimeInterval) {
        // WHY: A press from before the offer pasted the previous clip.
        guard state != nil, case .offered(let start, nil, let read) = stage, time >= start else { return }
        stage = .offered(at: start, pressed: time, read: read)
        tick()
    }

    func step() {
        let board = paster.pasteboard.name, changeCount = paster.pasteboard.changeCount
        // WHY: A lookup or F8 has borrowed the clipboard and will return it.
        guard state != nil, !ClipboardLoan.isActive(on: board) else { return }
        if changeCount != expected {
            // WHY: Anything but our own clip coming back from a loan is a new copy, and the user wants that one now.
            guard ClipboardLoan.origin(of: changeCount, on: board) == expected else { return stop() }
            expected = changeCount
            guard case .offered(_, let pressed, _) = stage else { return }
            // WHY: The returned clip is plain data and reports no reads, so it has to be offered again.
            return pressed == nil ? loadCurrent() : advance(hasPasted: true)
        }
        switch stage {
        case .loading: return
        case .ready(let items): offer(items)
        case .offered(let start, let pressed?, let read):
            let now = clock()
            if let read, read >= pressed {
                if now - read >= Self.quietPeriod { advance(hasPasted: true) }
            } else if read != nil {
                if now - pressed >= Self.earlyReadDelay { advance(hasPasted: true) }
            } else if now - pressed >= Self.patience {
                stage = .offered(at: start, pressed: nil, read: nil)
            }
        case .offered: return
        }
    }

    private func offer(_ items: [PasteboardItemSnapshot]) {
        let start = clock()
        stage = .offered(at: start, pressed: nil, read: nil)
        let id = state?.current
        let changeCount = paster.offer(items) { [weak self] in
            guard let self, state?.current == id, case .offered(let start, let pressed, _) = stage else { return }
            stage = .offered(at: start, pressed: pressed, read: clock())
        }
        guard let changeCount else { return stop() }
        expected = changeCount
    }

    private func advance(hasPasted: Bool = false) {
        guard let now = state, now.remaining > 1 else {
            isFinished = hasPasted
            return stop()
        }
        state?.index += 1
        loadCurrent()
    }

    private func loadCurrent() {
        loading?.cancel()
        stage = .loading
        guard let id = state?.current else { return stop() }
        loading = Task { [weak self, load] in
            let items = await load(id)
            guard !Task.isCancelled, let self else { return }
            // WHY: The clip was deleted meanwhile. The others still want pasting.
            guard let items, !items.isEmpty else { return advance() }
            stage = .ready(items)
            step()
        }
    }

    // WHY: Looks often only while a paste is under way. Otherwise it just has to notice a new copy.
    private func tick() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while let pace = self?.pace {
                do { try await Task.sleep(for: pace) } catch { return }
                self?.step()
            }
        }
    }

    private var pace: Duration? {
        guard state != nil else { return nil }
        if case .offered(_, nil, _) = stage { return Self.idlePace }
        return Self.busyPace
    }

    private func watchKeys() {
        let isPaste: (NSEvent) -> Bool = { event in
            event.modifierFlags.contains(.command) && (event.keyCode == FieldWriter.keyCodeV || event.charactersIgnoringModifiers?.lowercased() == "v")
                && event.cgEvent?.getIntegerValueField(.eventSourceUserData) != FieldWriter.ownEvent
        }
        // WHY: The first sees other apps, the second Glossa's own windows.
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated { if isPaste(event) { self?.userPasted(at: event.timestamp) } }
            },
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated { if isPaste(event) { self?.userPasted(at: event.timestamp) } }
                return event
            },
        ].compactMap { $0 }
    }
}
