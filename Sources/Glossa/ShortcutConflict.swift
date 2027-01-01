import AppKit
import GlossaCapture
import GlossaCore

// WHY: Glossa receives a shared key first, and the other app's command silently stops working. Only a warning, because the owner may want exactly that.
enum ShortcutConflict: Equatable {
    case system
    // WHY: Nil when macOS says the key is taken but not by whom.
    case app(String?)
    // WHY: Most apps register keys in a way nobody can see. All that is known is that the app runs and has this key by default.
    case possibly(String)

    private struct KnownApp {
        let name: String, bundleID: String, keys: Set<KeyChord>
    }

    // WHY: Only defaults the makers document themselves: alfredapp.com/help/getting-started/cheatsheet, snipaste.com and Maccy's README.
    private static let known = [
        KnownApp(name: "Alfred", bundleID: "com.runningwithcrayons.Alfred", keys: [.optionCommandC]),
        KnownApp(name: "Snipaste", bundleID: "com.Snipaste", keys: [.f1, .f3]),
        KnownApp(name: "Maccy", bundleID: "org.p0deje.Maccy", keys: [KeyChord(keyCode: 0x08, modifiers: [.shift, .command])]),
    ]

    static func find(_ chord: KeyChord, system: Set<KeyChord>, isHeld: Bool, running: Set<String>) -> ShortcutConflict? {
        if system.contains(chord) { return .system }
        let name = known.first { running.contains($0.bundleID) && $0.keys.contains(chord) }?.name
        return isHeld ? .app(name) : name.map(ShortcutConflict.possibly)
    }

    @MainActor static func all(in chords: [KeyChord]) -> [KeyChord: ShortcutConflict] {
        #if DEBUG
        // WHY: Pictures must not depend on what else runs on this Mac.
        if PreviewSnapshots.isPreviewProcess {
            guard let scene = PreviewSnapshots.activeScene, scene.hasPrefix("shortcutsConflict") || scene.hasPrefix("clip") else { return [:] }
            return [.f1: .app("Snipaste"), .f3: .app(nil), .optionCommandC: .possibly("Alfred")].filter { chords.contains($0.key) }
        }
        #endif
        let system = ShortcutUse.system(), running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        return chords.reduce(into: [:]) { $0[$1] = find($1, system: system, isHeld: ShortcutUse.isHeldByAnotherApp($1), running: running) }
    }

    var message: String {
        switch self {
        case .system: UIStrings.text("macOS uses this shortcut too. One of the two may stop working.", "macOS 也用这个快捷键，其中一个可能会失效。")
        case .app(let name?): UIStrings.text("\(name) uses this shortcut too. It won’t work there while Keyling is running.", "\(name) 也用这个快捷键。Keyling 运行时，它在 \(name) 里会失效。")
        case .app(nil): UIStrings.text("Another app uses this shortcut too. It won’t work there while Keyling is running.", "另一个软件也用这个快捷键。Keyling 运行时，它在那边会失效。")
        case .possibly(let name): UIStrings.text("\(name) is running and may use this shortcut too. Keyling gets it first.", "\(name) 正在运行，可能也用这个快捷键。按下时 Keyling 会先收到。")
        }
    }

    // WHY: Ignoring covers this owner on this key only. A new conflict must show up again.
    func id(on chord: KeyChord) -> String {
        let owner = switch self {
        case .system: "macOS"
        case .app(let name): name ?? "?"
        case .possibly(let name): name
        }
        return "\(chord.keyCode).\(chord.modifiers.rawValue).\(owner)"
    }
}
