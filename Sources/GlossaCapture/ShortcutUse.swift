import AppKit
import Carbon
import GlossaCore

// WHY: macOS tells about its own shortcuts and about keys another app holds exclusively. An ordinary registration, which most apps use, stays invisible.
@MainActor
public enum ShortcutUse {
    public static func system() -> Set<KeyChord> {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let entries = list?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return Set(entries.compactMap { entry in
            guard (entry[kHISymbolicHotKeyEnabled as String] as? Bool) == true, let code = entry[kHISymbolicHotKeyCode as String] as? Int,
                  let modifiers = entry[kHISymbolicHotKeyModifiers as String] as? Int else { return nil }
            return chord(code: code, carbon: modifiers)
        })
    }

    static func chord(code: Int, carbon: Int) -> KeyChord? {
        guard let keyCode = UInt16(exactly: code), keyCode != .max else { return nil }
        let chord = KeyChord(keyCode: keyCode, modifiers: modifiers.reduce(into: []) { if carbon & $1.carbon != 0 { $0.insert($1.modifier) } })
        // WHY: Function keys and these always carry the Fn bit. On a letter it means the Fn key itself, which Glossa's shortcuts cannot hold.
        if carbon & Int(kEventKeyModifierFnMask) != 0, !KeyChord(keyCode: keyCode).isFunctionKey, !navigationKeys.contains(code) { return nil }
        // WHY: macOS lists a plain F12 that nothing answers to.
        return chord == KeyChord(keyCode: UInt16(kVK_F12)) ? nil : chord
    }

    // WHY: Asks for the key and gives it back at once. Only another exclusive owner makes this fail.
    public static func isHeldByAnotherApp(_ chord: KeyChord) -> Bool {
        var key: EventHotKeyRef?
        let carbon = modifiers.reduce(0) { chord.modifiers.contains($1.modifier) ? $0 | $1.carbon : $0 }
        let status = RegisterEventHotKey(UInt32(chord.keyCode), UInt32(carbon), EventHotKeyID(signature: 0x474C_4F53, id: 1),
                                         GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &key)
        if let key { UnregisterEventHotKey(key) }
        return status == OSStatus(eventHotKeyExistsErr)
    }

    private static let navigationKeys: Set<Int> = [
        kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_ForwardDelete, kVK_Help,
    ]
    private static let modifiers: [(modifier: KeyChord.Modifiers, carbon: Int)] = [
        (.command, cmdKey), (.option, optionKey), (.control, controlKey), (.shift, shiftKey),
    ]
}
