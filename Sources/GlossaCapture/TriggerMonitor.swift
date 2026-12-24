import CoreGraphics
import Foundation
import GlossaCore
import Synchronization

// WHY: Escape must cancel the capture active on the tap thread at key-down, even if another starts immediately.
package final class CaptureShortcuts: Sendable {
    package init() {}
    private let current = Mutex<Task<Void, Never>?>(nil)
    private let available = Mutex(false)

    package func setCapture(_ task: Task<Void, Never>?) { current.withLock { $0 = task } }
    // WHY: Another capture may have started since. Its Escape must keep working.
    package func endCapture(_ task: Task<Void, Never>) { current.withLock { if $0 == task { $0 = nil } } }
    package func setCanReopen(_ value: Bool) { available.withLock { $0 = value } }
    var canReopen: Bool { available.withLock { $0 } }

    func cancelCapture() -> Bool {
        guard let task = current.withLock({ $0 }) else { return false }
        task.cancel()
        return true
    }
}

// WHY: Checking whether a field accepts typing can block the main run loop.
@MainActor
public final class TriggerMonitor: TriggerMonitoring {
    private var context: TapContext?
    package let captureShortcuts = CaptureShortcuts()
    private let isEditable: @Sendable () -> Bool

    public init(isEditable: @escaping @Sendable () -> Bool = { FocusInspector.isFocusedElementEditable() }) {
        self.isEditable = isEditable
    }

    public func start(keys: TriggerKeys, handler: @escaping @MainActor (TriggerAction) -> Void) throws {
        stop()
        guard !keys.isEmpty else { return }
        let context = TapContext(keys: keys, isEditable: isEditable, handler: handler, capture: captureShortcuts)
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: tapCallback,
            userInfo: Unmanaged.passUnretained(context).toOpaque()
        ) else {
            throw CaptureError.permissionDenied(.accessibility)
        }
        context.run(tap: tap)
        self.context = context
    }

    public func stop() {
        context?.stop()
        context = nil
    }

    isolated deinit {
        context?.stop()
    }
}

// WHY: The callback holds an unretained context, so stop() must wait for the tap thread to exit.
// Only that thread touches swallowedKeyCode. The lock guards tap, runLoop and stopped.
final class TapContext: @unchecked Sendable {
    let keys: TriggerKeys
    let capture: CaptureShortcuts?
    let isEditable: @Sendable () -> Bool
    let handler: @MainActor (TriggerAction) -> Void
    private let setEnabled: @Sendable (CFMachPort, Bool) -> Void
    private let lock = NSLock()
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?
    private var stopped = false
    private let exited = DispatchSemaphore(value: 0)
    var swallowedKeyCode: UInt16?

    init(
        keys: TriggerKeys,
        isEditable: @escaping @Sendable () -> Bool,
        handler: @escaping @MainActor (TriggerAction) -> Void,
        capture: CaptureShortcuts? = nil,
        setEnabled: @escaping @Sendable (CFMachPort, Bool) -> Void = { CGEvent.tapEnable(tap: $0, enable: $1) }
    ) {
        self.keys = keys
        self.capture = capture
        self.isEditable = isEditable
        self.handler = handler
        self.setEnabled = setEnabled
    }

    func run(tap: CFMachPort) {
        lock.withLock { self.tap = tap }
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            let runLoop = CFRunLoopGetCurrent()
            let source = lock.withLock { () -> CFRunLoopSource? in
                guard !stopped, let tap = self.tap else { return nil }
                self.runLoop = runLoop
                let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
                CFRunLoopAddSource(runLoop, source, .commonModes)
                setEnabled(tap, true)
                return source
            }
            ready.signal()
            guard let source else { exited.signal(); return }
            CFRunLoopRun()
            CFRunLoopRemoveSource(runLoop, source, .commonModes)
            exited.signal()
        }
        thread.name = "Glossa.TriggerTap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
    }

    func stop() {
        let runLoop = lock.withLock { () -> CFRunLoop? in
            guard !stopped else { return nil }
            stopped = true
            return self.runLoop
        }
        guard let runLoop else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [self] in
            lock.withLock {
                if let tap {
                    setEnabled(tap, false)
                    CFMachPortInvalidate(tap)
                }
            }
            CFRunLoopStop(runLoop)
        }
        CFRunLoopWakeUp(runLoop)
        exited.wait()
        lock.withLock {
            tap = nil
            self.runLoop = nil
        }
    }

    func reenable() {
        lock.withLock {
            guard !stopped, let tap else { return }
            setEnabled(tap, true)
        }
    }

    func handle(_ event: CGEvent) -> Bool {
        guard event.getIntegerValueField(.eventSourceUserData) != FieldWriter.ownEvent else { return false }
        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let isAutorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        // WHY: Never consume system shortcuts such as Command-Option-Escape.
        if keyCode == 53, event.flags.intersection([.maskCommand, .maskControl]).isEmpty {
            if isAutorepeat { return swallowedKeyCode == keyCode }
            if capture?.cancelCapture() == true {
                swallowedKeyCode = keyCode
                return true
            }
        }
        var activeKeys = keys
        if keyCode == keys.reopen?.keyCode, capture?.canReopen == false {
            activeKeys.reopen = nil
        }
        let decision = TriggerDecision.decide(
            keyCode: keyCode,
            flags: event.flags.rawValue,
            isAutorepeat: isAutorepeat,
            repeatOfSwallowed: swallowedKeyCode == keyCode,
            keys: activeKeys,
            isEditable: isEditable
        )
        if !isAutorepeat { swallowedKeyCode = nil }
        switch decision {
        case .pass:
            return false
        case .swallow:
            return true
        case .fire(let kind):
            swallowedKeyCode = keyCode
            let action: TriggerAction = switch kind {
            case .translate: .translate(at: event.location)
            case .enterText: .enterText(at: event.location)
            case .replaceText: .replaceText(at: event.location)
            case .translateImage: .translateImage
            case .selectImageText: .selectImageText
            case .reopenLastCapture: .reopenLastCapture
            }
            let handler = handler
            DispatchQueue.main.async { MainActor.assumeIsolated { handler(action) } }
            return true
        }
    }
}

private func tapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let context = Unmanaged<TapContext>.fromOpaque(userInfo).takeUnretainedValue()
    switch type {
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
        context.reenable()
        return Unmanaged.passUnretained(event)
    case .keyDown:
        return context.handle(event) ? nil : Unmanaged.passUnretained(event)
    default:
        return Unmanaged.passUnretained(event)
    }
}
