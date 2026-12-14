import CoreGraphics
import Dispatch
import GlossaCore
import Testing
@testable import GlossaCapture

private let t = KeyChord.keyCodeT
private let option = KeyChord.Modifiers.option.rawValue
private let shift = KeyChord.Modifiers.shift.rawValue
private let command = KeyChord.Modifiers.command.rawValue
private let capsLock: UInt64 = 0x0001_0000

/// These tests exercise the character-key rules, so they use plain `T` as the Trigger Key.
private let plainTKeys: TriggerKeys = {
    var keys = TriggerKeys()
    keys.primary = .plainT
    keys.anywhere = .optionT
    keys.image = .optionShiftT
    return keys
}()

private func decide(
    _ keyCode: UInt16 = t,
    flags: UInt64 = 0,
    autorepeat: Bool = false,
    repeatOfSwallowed: Bool = false,
    editable: Bool
) -> (TriggerDecision, askedEditable: Bool) {
    var asked = false
    let decision = TriggerDecision.decide(
        keyCode: keyCode, flags: flags, isAutorepeat: autorepeat, repeatOfSwallowed: repeatOfSwallowed,
        keys: plainTKeys, isEditable: { asked = true; return editable })
    return (decision, asked)
}

@Test func plainChordFiresOutsideEditable() {
    #expect(decide(editable: false).0 == .fire(.translate))
}

@Test func plainChordPassesInsideEditable() {
    #expect(decide(editable: true).0 == .pass)
}

@Test func anywhereChordFiresInsideEditableWithoutAsking() {
    let (decision, asked) = decide(flags: option, editable: true)
    #expect(decision == .fire(.translate))
    #expect(!asked)
}

@Test func imageChordFires() {
    #expect(decide(flags: option | shift, editable: true).0 == .fire(.translateImage))
}

@Test func otherKeysPassWithoutAskingFocus() {
    let (decision, asked) = decide(0x00, editable: false)
    #expect(decision == .pass)
    #expect(!asked)
}

@Test func modifierMismatchPasses() {
    #expect(decide(flags: shift, editable: false).0 == .pass)
    #expect(decide(flags: command, editable: false).0 == .pass)
}

@Test func extraModifiersOnAChordPass() {
    #expect(decide(flags: option | command, editable: false).0 == .pass)
}

@Test func irrelevantFlagsAreIgnored() {
    #expect(decide(flags: capsLock, editable: false).0 == .fire(.translate))
    #expect(decide(flags: option | capsLock, editable: true).0 == .fire(.translate))
}

@Test func autorepeatNeverFires() {
    #expect(decide(autorepeat: true, editable: false).0 == .pass)
    #expect(decide(flags: option, autorepeat: true, repeatOfSwallowed: true, editable: false).0 == .swallow)
}

@Test func autorepeatOfASwallowedPressIsSwallowedWithoutAsking() {
    let (decision, asked) = decide(autorepeat: true, repeatOfSwallowed: true, editable: false)
    #expect(decision == .swallow)
    #expect(!asked)
}

@Test func f5FiresEvenInsideTextInputs() {
    var keys = TriggerKeys()
    keys.primary = .f5
    var asked = false
    let decision = TriggerDecision.decide(keyCode: KeyChord.keyCodeF5, flags: 0, isAutorepeat: false, repeatOfSwallowed: false,
                                          keys: keys, isEditable: { asked = true; return true })
    #expect(decision == .fire(.translate))
    #expect(!asked) // function keys never type, so no Accessibility round trip
}

@Test func defaultKeysAreF5AndF6() {
    #expect(TriggerKeys().primary == .f5)
    #expect(TriggerKeys().image == .f6)
    #expect(!KeyChord.f6.typesCharacter)
    #expect(!KeyChord.f5.typesCharacter)
    #expect(KeyChord.plainT.typesCharacter)
    #expect(!KeyChord.optionT.typesCharacter)
}

@Test func f6StartsImageTranslateEverywhere() {
    let decision = TriggerDecision.decide(keyCode: KeyChord.keyCodeF6, flags: 0, isAutorepeat: false, repeatOfSwallowed: false,
                                          keys: TriggerKeys(), isEditable: { true })
    #expect(decision == .fire(.translateImage))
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
