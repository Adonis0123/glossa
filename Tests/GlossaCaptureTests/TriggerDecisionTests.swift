import CoreGraphics
import Dispatch
import GlossaCore
import Testing
@testable import GlossaCapture

private let t = KeyChord.keyCodeT
private let option = KeyChord.Modifiers.option.rawValue
private let command = KeyChord.Modifiers.command.rawValue
private let capsLock: UInt64 = 0x0001_0000

private let plainTKeys: TriggerKeys = {
    var keys = TriggerKeys()
    keys.primary = .plainT
    keys.anywhere = .optionT
    keys.image = .optionShiftT
    return keys
}()

private func decide(
    flags: UInt64 = 0,
    autorepeat: Bool = false,
    repeatOfSwallowed: Bool = false,
    editable: Bool
) -> (TriggerDecision, askedEditable: Bool) {
    var asked = false
    let decision = TriggerDecision.decide(
        keyCode: t, flags: flags, isAutorepeat: autorepeat, repeatOfSwallowed: repeatOfSwallowed,
        keys: plainTKeys, isEditable: { asked = true; return editable })
    return (decision, asked)
}

@Test func printableChordsRespectFocusAndModifiers() {
    #expect(decide(flags: capsLock, editable: false).0 == .fire(.translate))
    #expect(decide(editable: true).0 == .pass)
    #expect(decide(flags: option | command, editable: false).0 == .pass)
    let (decision, asked) = decide(flags: option, editable: true)
    #expect(decision == .fire(.translate))
    #expect(!asked)
    #expect(decide(autorepeat: true, editable: false).0 == .pass)
    #expect(decide(autorepeat: true, repeatOfSwallowed: true, editable: false).0 == .swallow)
}

@Test func inputShortcutIsIndependentFromLookup() {
    var keys = TriggerKeys()
    func decision(_ key: KeyChord, repeating: Bool = false) -> TriggerDecision {
        TriggerDecision.decide(keyCode: key.keyCode, flags: key.modifiers.rawValue, isAutorepeat: repeating,
                               repeatOfSwallowed: repeating, keys: keys, isEditable: {
            Issue.record("Function keys should not query the foreground application.")
            return true
        })
    }
    #expect(decision(.f5) == .fire(.translate))
    #expect(decision(.shiftF5) == .fire(.enterText))
    #expect(decision(.shiftF5, repeating: true) == .swallow)
    #expect(decision(.optionT) == .pass)
    #expect(decision(KeyChord(keyCode: KeyChord.keyCodeF5, modifiers: [.shift, .command])) == .pass)
    keys.input = nil
    #expect(decision(.shiftF5) == .pass)
    keys = .unassigned
    keys.input = .optionT
    #expect(!keys.isEmpty)
    #expect(decision(.optionT) == .fire(.enterText))
    keys.input = .plainT
    #expect(TriggerDecision.decide(keyCode: t, flags: 0, isAutorepeat: false, repeatOfSwallowed: false,
                                   keys: keys, isEditable: { true }) == .pass)
}

@MainActor @Test func inputShortcutForwardsThePointerWhenPressed() async throws {
    var actions = [TriggerAction]()
    let tap = TapContext(keys: TriggerKeys(), isEditable: { true }, handler: { actions.append($0) })
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: KeyChord.keyCodeF5, keyDown: true))
    event.flags = [.maskShift, .maskSecondaryFn]
    let location = CGPoint(x: -412, y: 180)
    event.location = location
    #expect(tap.handle(event))
    event.location = .zero
    await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    #expect(actions == [.enterText(at: location)])
}
