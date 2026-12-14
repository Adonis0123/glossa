import GlossaCore

/// What the event tap does with one key-down event.
public enum TriggerDecision: Sendable, Equatable {
    /// Let the event reach the focused app untouched.
    case pass
    /// Swallow the event without firing, e.g. auto-repeat of a chord that already fired.
    case swallow
    /// Swallow the event and fire.
    case fire(Kind)

    public enum Kind: Sendable, Equatable {
        case translate
        case enterText
        case translateImage
        case selectImageText
        case reopenLastCapture
    }

    /// Modifier bits that must match exactly. Caps Lock, Fn and numeric-pad flags are ignored.
    static let relevantModifiers: KeyChord.Modifiers = [.shift, .control, .option, .command]

    /// Decides whether a key-down event fires a Trigger Key, using CGEventFlags-compatible `flags`.
    ///
    /// - Parameters:
    ///   - repeatOfSwallowed: the event is auto-repeat of a key whose first press was swallowed.
    ///   - isEditable: asked only for a plain character key, because it costs an Accessibility round trip.
    public static func decide(
        keyCode: UInt16,
        flags: UInt64,
        isAutorepeat: Bool,
        repeatOfSwallowed: Bool,
        keys: TriggerKeys,
        isEditable: () -> Bool
    ) -> TriggerDecision {
        let pressed = KeyChord(keyCode: keyCode, modifiers: KeyChord.Modifiers(rawValue: flags).intersection(relevantModifiers))
        let kind: Kind
        if matches(pressed, keys.image) { kind = .translateImage }
        else if matches(pressed, keys.anywhere) || matches(pressed, keys.primary) { kind = .translate }
        else if matches(pressed, keys.input) { kind = .enterText }
        else if let reopen = keys.reopen, matches(pressed, reopen) { kind = .reopenLastCapture }
        else if matches(pressed, keys.selectText) { kind = .selectImageText }
        else { return .pass }
        if isAutorepeat { return repeatOfSwallowed ? .swallow : .pass }
        if pressed.typesCharacter, isEditable() { return .pass }
        return .fire(kind)
    }

    static func matches(_ pressed: KeyChord, _ chord: KeyChord?) -> Bool {
        guard let chord else { return false }
        return pressed.keyCode == chord.keyCode && pressed.modifiers == chord.modifiers.intersection(relevantModifiers)
    }
}
