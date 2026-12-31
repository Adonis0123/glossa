import AppKit

enum PinCommand: Equatable {
    case escape, close, destroy
    case annotate, selectText, translate
    case copy, copyAll, copyImage, copyColor, selectAll, save, quickSave
    case zoomIn, zoomOut, fade(Double), reset, turn(Int), flip(horizontally: Bool)
    // WHY: Both count display pixels, the smallest step the user can see.
    case nudge(dx: CGFloat, dy: CGFloat)
    case movePointer(dx: CGFloat, dy: CGFloat)
    case thumbnail, clickThrough, lock, flushRim

    static func decide(_ event: NSEvent, isMagnifying: Bool = false) -> Self? {
        var code = event.keyCode
        // WHY: On a French or Dvorak keyboard Command-W sits on another key. Commands follow the printed letter.
        if event.modifierFlags.contains(.command), let letter = event.charactersIgnoringModifiers?.lowercased().first, ("a"..."z").contains(letter) {
            guard let known = [Character("a"): UInt16(0), "s": 1, "c": 8, "w": 13][letter] else { return nil }
            code = known
        }
        return decide(keyCode: code, flags: event.modifierFlags, isMagnifying: isMagnifying)
    }

    // WHY: A held key repeats only what is naturally done in small steps.
    var repeats: Bool {
        switch self {
        case .nudge, .movePointer, .zoomIn, .zoomOut, .fade: true
        default: false
        }
    }

    var isBlockedWhenLocked: Bool {
        switch self {
        case .zoomIn, .zoomOut, .fade, .reset, .turn, .flip, .nudge, .thumbnail: true
        default: false
        }
    }

    // WHY: W, A, S and D by their place on the keyboard, like the arrows.
    private static let steps: [UInt16: CGVector] = [13: CGVector(dx: 0, dy: -1), 0: CGVector(dx: -1, dy: 0), 1: CGVector(dx: 0, dy: 1), 2: CGVector(dx: 1, dy: 0)]

    // WHY: Key codes, not characters. A Chinese input method would otherwise take the digits and Space.
    static func decide(keyCode: UInt16, flags: NSEvent.ModifierFlags, isMagnifying: Bool = false) -> Self? {
        let keys = flags.intersection([.command, .control, .option, .shift])
        if isMagnifying {
            guard keys.subtracting([.option, .shift]).isEmpty else { return nil }
            // WHY: The hand that holds Option cannot place the mouse on one exact pixel, so these keys move the pointer.
            if let step = steps[keyCode] { return .movePointer(dx: step.dx, dy: step.dy) }
            return keyCode == 8 ? .copyColor : nil
        }
        switch (keyCode, keys) {
        case (53, []): return .escape
        case (53, .shift): return .destroy
        case (13, .command): return .close
        case (49, []): return .annotate
        case (11, []): return .flushRim
        case (37, []): return .lock
        case (8, .command): return .copy
        case (8, [.command, .shift]): return .copyImage
        case (0, .command): return .selectAll
        case (1, .command): return .save
        case (1, [.command, .shift]): return .quickSave
        case (18, []), (83, []): return .turn(1)
        case (19, []), (84, []): return .turn(-1)
        case (20, []), (85, []): return .flip(horizontally: true)
        case (21, []), (86, []): return .flip(horizontally: false)
        case (24, []), (24, .shift), (69, []): return .zoomIn
        case (27, []), (78, []): return .zoomOut
        case (24, .command), (24, [.command, .shift]), (69, .command): return .fade(0.05)
        case (27, .command), (78, .command): return .fade(-0.05)
        case (29, .command), (82, .command): return .reset
        case (123, []), (123, .shift): return .nudge(dx: keys.isEmpty ? -1 : -10, dy: 0)
        case (124, []), (124, .shift): return .nudge(dx: keys.isEmpty ? 1 : 10, dy: 0)
        case (125, []), (125, .shift): return .nudge(dx: 0, dy: keys.isEmpty ? 1 : 10)
        case (126, []), (126, .shift): return .nudge(dx: 0, dy: keys.isEmpty ? -1 : -10)
        default: return nil
        }
    }
}
