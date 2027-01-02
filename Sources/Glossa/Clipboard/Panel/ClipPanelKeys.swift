import AppKit

enum ClipPanelCommand: Hashable {
    case accept, acceptPlain, acceptQueue, acceptReplacing
    case pasteRow(Int), pasteJoined(String)
    case move(Int), extend(Int), next, previous, complete
    case menu, reveal, scroll(Int), zoom(ImageTranslation.Zoom), resetLayout, translate, improve, shorten, instruct
    case copy, copyImageText, annotate, pin
    case save, saveAsNew, rename, edit, newItem, newCategory, delete, undo
    case nextKind, stepCategory(Int), category(Int)
    case setPaused(Bool), openEngines
    case cancel, close, nothing

    // WHY: These need the rows that match what was typed. While a query runs, the screen still shows the old ones.
    var actsOnRows: Bool {
        switch self {
        case .menu, .newItem, .newCategory, .undo, .nextKind, .stepCategory, .category, .setPaused, .openEngines, .scroll, .zoom, .resetLayout, .cancel, .close, .nothing: false
        default: true
        }
    }
}

struct ClipPanelKeystroke {
    var code: UInt16
    var characters = ""
    var flags: NSEvent.ModifierFlags = []
    var isRepeat = false

    // WHY: Digits and brackets move between keyboard layouts, so those go by position.
    private static let digits: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]

    // WHY: While an input method composes, Return, arrows, Tab and digits all belong to its candidate window.
    func command(isComposing: Bool, zooms: Bool = false) -> ClipPanelCommand? {
        guard !isComposing else { return nil }
        let flags = flags.intersection([.command, .shift, .option, .control])
        if zooms, let zoom = zoom(flags) { return .zoom(zoom) }
        switch (code, flags) {
        case (36, _), (76, _):
            // WHY: A held Return must not paste again into whatever has the keyboard next.
            if isRepeat { return .nothing }
            return switch flags {
            case []: .accept
            case .shift: .acceptPlain
            case .option: .acceptQueue
            case .command: .acceptReplacing
            default: nil
            }
        case (53, []): return isRepeat ? .nothing : .cancel
        case (48, []): return .next
        case (48, .shift): return .previous
        case (124, []): return .complete
        case (125, []): return .move(1)
        case (126, []): return .move(-1)
        case (125, .shift): return .extend(1)
        case (126, .shift): return .extend(-1)
        // WHY: The plain arrows belong to the list. Whenever the footer does not offer these, the text field gets them.
        case (125, .option): return .scroll(1)
        case (126, .option): return .scroll(-1)
        case (121, []): return .move(7)
        case (116, []): return .move(-7)
        case (125, .command): return .move(.max)
        case (126, .command): return .move(.min)
        case (51, .command): return .delete
        case (33, .command): return .stepCategory(-1)
        case (30, .command): return .stepCategory(1)
        default: break
        }
        if let digit = Self.digits[code] {
            if flags == .command { return .pasteRow(digit) }
            if flags == .option { return .category(digit) }
        }
        switch (characters.lowercased(), flags) {
        case ("c", .command): return .copy
        case ("k", .command): return .menu
        case ("y", .command): return .reveal
        case ("t", .command): return .translate
        case ("p", .command): return .pin
        case ("s", .command): return .save
        case ("r", .command): return .rename
        case ("e", .command): return .edit
        case ("n", .command): return .newItem
        case ("z", .command): return .undo
        case ("f", .command): return .nextKind
        case ("w", .command): return .close
        case ("c", [.command, .shift]): return .copyImageText
        case ("a", [.command, .shift]): return .annotate
        case ("s", [.command, .shift]): return .saveAsNew
        default: return nil
        }
    }

    // WHY: A German or Spanish keyboard has its plus where others have a bracket. Beside a picture it zooms, anywhere else it changes the category.
    // Where plus or minus shares a key with a digit, the digit keeps it, or ⌘1 would no longer paste.
    private func zoom(_ flags: NSEvent.ModifierFlags) -> ImageTranslation.Zoom? {
        guard Self.digits[code] == nil else { return nil }
        return switch (characters, flags) {
        case ("+", .command), ("=", .command), ("+", [.command, .shift]): .larger
        case ("-", .command): .smaller
        case ("0", .command): .fit
        case (_, .command) where code == 29: .fit
        default: nil
        }
    }
}

extension ClipPanelKeystroke {
    init(_ event: NSEvent) {
        let plain = event.charactersIgnoringModifiers ?? ""
        // WHY: A Cyrillic or Greek layout names its letter keys differently, yet macOS still maps Command to the Latin ones.
        let latin = plain.allSatisfy(\.isASCII) ? plain : event.characters(byApplyingModifiers: .command) ?? plain
        self.init(code: event.keyCode, characters: latin, flags: event.modifierFlags, isRepeat: event.isARepeat)
    }
}
