import CoreFoundation
import Foundation
import GlossaCore
import Synchronization
import Testing
@testable import GlossaCapture

/// Records every enable/disable the context asks for.
private final class EnableLog: Sendable {
    let calls = Mutex<[Bool]>([])
}

private func dummyPort() -> CFMachPort {
    CFMachPortCreate(nil, { _, _, _, _ in }, nil, nil)!
}

private func context(_ log: EnableLog) -> TapContext {
    TapContext(keys: TriggerKeys(), isEditable: { false }, handler: { _ in }, setEnabled: { _, enabled in
        log.calls.withLock { $0.append(enabled) }
    })
}

@Test func stopDisablesOnceAndLaterReenablesAreIgnored() {
    let log = EnableLog()
    let tap = context(log)
    tap.run(tap: dummyPort())
    tap.reenable()
    tap.stop()
    tap.reenable()
    tap.stop()
    #expect(log.calls.withLock { $0 } == [true, true, false])
}

@Test func reenableRacingStopNeverEnablesAfterTheDisable() async {
    for _ in 0..<50 {
        let log = EnableLog()
        let tap = context(log)
        tap.run(tap: dummyPort())
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask { for _ in 0..<50 { tap.reenable() } }
            }
            group.addTask { tap.stop() }
        }
        tap.reenable()
        let calls = log.calls.withLock { $0 }
        #expect(calls.last == false)
        #expect(calls.filter { !$0 }.count == 1)
    }
}

@Test func stopBeforeTheThreadStartsListeningIsSafe() {
    let log = EnableLog()
    let tap = context(log)
    tap.stop()
    tap.run(tap: dummyPort())
    tap.stop()
    #expect(log.calls.withLock { $0 }.isEmpty)
}
