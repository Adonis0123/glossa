import Carbon
import GlossaCore
import Testing
@testable import GlossaCapture

@MainActor @Test func aFnCombinationOnALetterIsNotTheLetterItself() {
    let fn = Int(kEventKeyModifierFnMask)
    #expect(ShortcutUse.chord(code: kVK_ANSI_C, carbon: cmdKey | optionKey) == .optionCommandC)
    #expect(ShortcutUse.chord(code: kVK_F3, carbon: shiftKey | fn) == .shiftF3)
    // WHY: As macOS lists "Move left a space".
    #expect(ShortcutUse.chord(code: kVK_LeftArrow, carbon: controlKey | fn) == KeyChord(keyCode: UInt16(kVK_LeftArrow), modifiers: .control))
    #expect(ShortcutUse.chord(code: kVK_ANSI_T, carbon: fn) == nil && ShortcutUse.chord(code: 0xFFFF, carbon: 0) == nil)
    #expect(ShortcutUse.chord(code: kVK_F12, carbon: fn) == nil)
}
