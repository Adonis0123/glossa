import CoreGraphics
import Testing
import GlossaCore
@testable import GlossaCapture

@Test func onlyLiveCaptureCommandsInterceptEscapeAndReopen() async throws {
    let scope = CaptureShortcuts()
    let tap = TapContext(keys: TriggerKeys(), isEditable: { false }, handler: { _ in }, capture: scope)
    let escape = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true))
    let reopen = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0x62, keyDown: true))
    escape.flags = []
    reopen.flags = []
    #expect(!tap.handle(escape))
    #expect(!tap.handle(reopen))
    let active = Task<Void, Never> { try? await Task.sleep(for: .seconds(1)) }
    scope.setCapture(active)
    escape.flags = [.maskCommand, .maskAlternate]
    #expect(!tap.handle(escape))
    #expect(!active.isCancelled)
    escape.flags = []
    #expect(tap.handle(escape))
    await active.value
    #expect(active.isCancelled)
    scope.setCapture(nil)
    #expect(!tap.handle(escape))
    scope.setCanReopen(true)
    #expect(tap.handle(reopen))
    scope.setCanReopen(false)
    #expect(!tap.handle(reopen))
}

@Test func restoreHasItsOwnShortcutAndNeverStealsControlF7() {
    var keys = TriggerKeys()
    func decision(flags: UInt64, repeating: Bool = false) -> TriggerDecision {
        TriggerDecision.decide(keyCode: 0x62, flags: flags, isAutorepeat: repeating, repeatOfSwallowed: repeating,
                               keys: keys, isEditable: { true })
    }
    #expect(decision(flags: 0) == .fire(.reopenLastCapture))
    #expect(decision(flags: 0x0080_0000) == .fire(.reopenLastCapture))
    #expect(decision(flags: 0, repeating: true) == .swallow)
    #expect(decision(flags: KeyChord.Modifiers.control.rawValue) == .pass)
    keys.reopen = nil
    #expect(decision(flags: 0) == .pass)
    keys.image = .f7
    #expect(decision(flags: 0) == .fire(.translateImage))
}

@Test func clearingShortcutsPassesEveryOldKeyThrough() {
    for key in [KeyChord.f5, .shiftF5, .f6, .f7, .optionT, .shiftF6] {
        for repeatPress in [false, true] {
            let decision = TriggerDecision.decide(keyCode: key.keyCode, flags: key.modifiers.rawValue,
                isAutorepeat: repeatPress, repeatOfSwallowed: repeatPress, keys: .unassigned) {
                    Issue.record("An empty key map must not query the foreground app.")
                    return false
                }
            #expect(decision == .pass)
        }
    }
}

@Test func selectingScreenshotTextIsIndependentOfTranslatingAndReopening() {
    var keys = TriggerKeys()
    func decision(_ flags: KeyChord.Modifiers, repeating: Bool = false) -> TriggerDecision {
        TriggerDecision.decide(keyCode: KeyChord.keyCodeF6, flags: flags.rawValue, isAutorepeat: repeating,
                               repeatOfSwallowed: repeating, keys: keys, isEditable: { true })
    }
    #expect(decision(.shift) == .fire(.selectImageText))
    #expect(decision([]) == .fire(.translateImage))
    #expect(decision([.shift, .command]) == .pass)
    #expect(decision(.shift, repeating: true) == .swallow)
    keys.selectText = nil
    #expect(decision(.shift) == .pass)
    keys = .unassigned
    keys.selectText = .f6
    #expect(!keys.isEmpty)
    #expect(decision([]) == .fire(.selectImageText))
}
