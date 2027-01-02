import CoreGraphics
import Foundation

// WHY: A key or click that lands between two steps of a rewrite goes into the middle of the message, and stopping there left both
// texts in the box. The rewrite takes a fraction of a second, so whatever the user does meanwhile waits and then follows in order.
final class InputHold: @unchecked Sendable {
    // WHY: The user must get the keyboard back when an agent stops answering. The rewrite sees the silence and ends first, so no key
    // lands in the middle of the message. While the agent answers, the rewrite ends by itself.
    static let silence: Duration = .seconds(3)

    private let lock = NSLock()
    private var held: [CGEvent] = [], isHolding = true, isReleasing = false, dropsReturn = false, onTheWay = 0, lastAnswer = ContinuousClock.now, lastEvent = ContinuousClock.now
    // WHY: The rewrite presses Control and Command itself, and macOS adds them to whatever the user types in that moment: a “y”
    // became Control-Y, which pastes the cleared text again. Nothing is pressed when the hold starts, so these are the user's.
    private var modifiers: Set<Int64> = []
    private let replay: @Sendable (CGEvent) -> Void
    private var tap: CFMachPort?, runLoop: CFRunLoop?

    init(replay: @escaping @Sendable (CGEvent) -> Void = { $0.post(tap: .cgSessionEventTap) }) { self.replay = replay }

    static func start() -> InputHold {
        let hold = InputHold()
        hold.run()
        // WHY: The user can press Command right before the tap is there.
        let pressed = [0x3B, 0x3E, 0x37, 0x36].filter { CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0)) }
        hold.lock.withLock { hold.modifiers.formUnion(pressed.map(Int64.init)) }
        Task.detached { [weak hold] in
            while let end = hold?.end {
                guard end > .now else { hold?.release(withReturn: false); return }
                try? await Task.sleep(until: end)
            }
        }
        return hold
    }

    private var end: ContinuousClock.Instant? { lock.withLock { isHolding ? lastAnswer + Self.silence * 2 : nil } }
    var isSilent: Bool { lock.withLock { lastAnswer + Self.silence < .now } }

    func noteAnswer() { lock.withLock { lastAnswer = .now } }

    // WHY: False lets the event through. Keyling's own keys do the rewriting, and a returned event must not be held again.
    func takes(_ event: CGEvent) -> Bool {
        let sender = event.getIntegerValueField(.eventSourceUserData)
        lock.withLock { lastEvent = .now }
        if sender == Self.returned {
            if lock.withLock({ () -> Bool in onTheWay -= 1; return onTheWay == 0 }) { giveBack() }
            return false
        }
        guard sender != FieldWriter.ownEvent, let copy = event.copy() else { return false }
        return lock.withLock {
            guard event.type != .flagsChanged else {
                let key = event.getIntegerValueField(.keyboardEventKeycode)
                if modifiers.remove(key) == nil { modifiers.insert(key) }
                return false
            }
            if modifiers.isDisjoint(with: [0x3B, 0x3E]) { copy.flags.remove(.maskControl) }
            if modifiers.isDisjoint(with: [0x37, 0x36]) { copy.flags.remove(.maskCommand) }
            // WHY: A Return that is kept down repeats while the other keys go back.
            if isHolding, !(dropsReturn && copy.isReturn) { held.append(copy) }
            return isHolding
        }
    }

    // WHY: After a failed rewrite the box holds both texts, and a Return pressed meanwhile would send them.
    func release(withReturn: Bool = true) {
        // WHY: The end of the rewrite and the silence limit can meet. Two returns at once would mix up the order.
        guard lock.withLock({ () -> Bool in
            defer { isReleasing = true }
            if !isReleasing, !withReturn {
                dropsReturn = true
                held.removeAll(where: \.isReturn)
            }
            return !isReleasing
        }) else { return }
        giveBack()
        Task.detached { await self.closeInAPause() }
    }

    // WHY: An event that meets a closing tap is dropped or overtaken, so the tap closes in a pause between two events.
    // macOS can also turn a tap off. Then no returned event passes here, and the rest must not wait for one.
    private func closeInAPause() async {
        var round = 0
        while true {
            try? await Task.sleep(for: .milliseconds(50))
            round += 1
            let isStillHolding: Bool = lock.withLock { isHolding }
            let quiet: Duration = lock.withLock { lastEvent.duration(to: .now) }
            if isStillHolding {
                if round >= 10 { giveBack() }
            } else if quiet > .milliseconds(50) {
                stop()
                return
            }
        }
    }

    // WHY: A key pressed during the return would overtake the earlier ones, so it is held as well until those have passed this tap.
    private func giveBack() {
        let (next, isWatching) = lock.withLock { () -> ([CGEvent], Bool) in
            defer { held = [] }
            (isHolding, onTheWay) = (!held.isEmpty, held.count)
            return (held, runLoop != nil)
        }
        guard !next.isEmpty else { return }
        for event in next {
            event.setIntegerValueField(.eventSourceUserData, value: Self.returned)
            replay(event)
        }
        if !isWatching { giveBack() }
    }

    private func stop() {
        guard let runLoop = lock.withLock({ () -> CFRunLoop? in defer { self.runLoop = nil }; return self.runLoop }) else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [self] in
            if let tap {
                // WHY: A key can be on its way through at this moment. It gets its answer before the tap closes.
                CGEvent.tapEnable(tap: tap, enable: false)
                CFRunLoopRunInMode(.defaultMode, 0.1, false)
                CFMachPortInvalidate(tap)
            }
            tap = nil
            CFRunLoopStop(runLoop)
        }
        CFRunLoopWakeUp(runLoop)
    }

    private static let returned: Int64 = 0x474C_5245
    private static let mask = [CGEventType.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp,
                               .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged].reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }

    // WHY: A thread of its own, because the main one is busy with the rewrite and macOS turns a slow tap off.
    private func run() {
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: Self.mask, callback: { _, type, event, info in
                guard let info, type != .tapDisabledByUserInput else { return Unmanaged.passUnretained(event) }
                let hold = Unmanaged<InputHold>.fromOpaque(info).takeUnretainedValue()
                // WHY: macOS turns a tap off when one answer took long, which a busy computer can cause.
                guard type != .tapDisabledByTimeout else {
                    if let tap = hold.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                    return Unmanaged.passUnretained(event)
                }
                return hold.takes(event) ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque())
            guard let tap else { ready.signal(); return }
            let loop = CFRunLoopGetCurrent()
            lock.withLock { runLoop = loop }
            CFRunLoopAddSource(loop, CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
            ready.signal()
            CFRunLoopRun()
        }
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
    }
}

private extension CGEvent {
    var isReturn: Bool { [.keyDown, .keyUp].contains(type) && [0x24, 0x4C].contains(getIntegerValueField(.keyboardEventKeycode)) }
}
