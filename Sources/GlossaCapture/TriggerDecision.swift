import GlossaCore

public enum TriggerDecision: Sendable, Equatable {
    case pass
    /// Swallow the event without firing, e.g. auto-repeat of a chord that already fired.
    case swallow
    /// Swallow the event and fire.
    case fire(HotkeyAction)

    /// Modifier bits that must match exactly. Caps Lock, Fn and numeric-pad flags are ignored.
    static let relevantModifiers: KeyChord.Modifiers = [.shift, .control, .option, .command]

    /// - Parameters:
    ///   - repeatOfSwallowed: Whether the first press of this repeating key was swallowed.
    ///   - isEditable: Queried only for plain character keys to avoid an Accessibility round trip.
    public static func decide(
        keyCode: UInt16,
        flags: UInt64,
        isAutorepeat: Bool,
        repeatOfSwallowed: Bool,
        keys: HotkeyMap,
        context: HotkeyContext = [.canReopen, .hasPins],
        isEditable: () -> Bool
    ) -> TriggerDecision {
        let pressed = KeyChord(keyCode: keyCode, modifiers: KeyChord.Modifiers(rawValue: flags).intersection(relevantModifiers))
        guard let action = keys.action(for: pressed), context.isSuperset(of: action.requirement) else { return .pass }
        if isAutorepeat { return repeatOfSwallowed ? .swallow : .pass }
        if pressed.typesCharacter, isEditable() { return .pass }
        return .fire(action)
    }
}
