import CoreGraphics
import Testing
import GlossaCore
@testable import GlossaCapture

@Test func onlyLiveCaptureCommandsInterceptEscapeAndReopen() async throws {
    let scope = CaptureShortcuts()
    let tap = TapContext(keys: HotkeyMap(), isEditable: { false }, handler: { _ in }, capture: scope)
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
    scope.set(.canReopen, true)
    #expect(tap.handle(reopen))
    scope.set(.canReopen, false)
    #expect(!tap.handle(reopen))
    scope.set(.canReopen, true)
    reopen.flags = .maskControl
    #expect(!tap.handle(reopen))
    let toggle = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0x63, keyDown: true))
    toggle.flags = .maskShift
    #expect(!tap.handle(toggle))
    scope.set(.hasPins, true)
    #expect(tap.handle(toggle))
}

@Test func selectingScreenshotTextIsIndependentOfTranslatingAndReopening() {
    var keys = HotkeyMap()
    func decision(_ flags: KeyChord.Modifiers, repeating: Bool = false) -> TriggerDecision {
        TriggerDecision.decide(keyCode: KeyChord.keyCodeF6, flags: flags.rawValue, isAutorepeat: repeating,
                               repeatOfSwallowed: repeating, keys: keys, isEditable: { true })
    }
    #expect(decision(.shift) == .fire(.selectText))
    #expect(decision([]) == .fire(.image))
    #expect(decision([.shift, .command]) == .pass)
    #expect(decision(.shift, repeating: true) == .swallow)
    keys[.selectText] = nil
    #expect(decision(.shift) == .pass)
    keys = .unassigned
    keys[.selectText] = .f6
    #expect(!keys.isEmpty)
    #expect(decision([]) == .fire(.selectText))
}
