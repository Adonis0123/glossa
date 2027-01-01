import CoreGraphics
import Foundation

// WHY: Raw values are the keys already saved in preferences. Never rename one. Declaration order is the match order.
public enum HotkeyAction: String, CaseIterable, Codable, Sendable {
    case image, anywhere, primary, input, replace, reopen, selectText
    case snip, pin, togglePins, clickThrough
    case clipboard

    public var defaultChord: KeyChord? {
        switch self {
        case .image: .f6
        case .primary: .f5
        case .input: .shiftF5
        case .replace: .f8
        case .reopen: .f7
        case .selectText: .shiftF6
        case .snip: .f1
        case .pin: .f3
        case .togglePins: .shiftF3
        case .clipboard: .optionCommandC
        case .anywhere, .clickThrough: nil
        }
    }

    // WHY: Without anything to act on, the key belongs to the app in front.
    public var requirement: HotkeyContext {
        switch self {
        case .reopen: .canReopen
        case .togglePins, .clickThrough: .hasPins
        default: []
        }
    }
}

// WHY: The event tap must swallow or pass a key at once, so it reads this instead of asking the main actor.
public struct HotkeyContext: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let canReopen = Self(rawValue: 1)
    public static let hasPins = Self(rawValue: 2)
}

public struct HotkeyEvent: Sendable, Equatable {
    public var action: HotkeyAction
    // WHY: Global points from the top left of the main display, taken when the key went down.
    public var location: CGPoint

    public init(_ action: HotkeyAction, at location: CGPoint) {
        self.action = action
        self.location = location
    }
}

public struct HotkeyMap: Sendable, Equatable {
    private var chords: [HotkeyAction: KeyChord] = [:]

    public init() {
        for action in HotkeyAction.allCases { chords[action] = action.defaultChord }
    }

    public static let unassigned: Self = {
        var map = Self()
        map.chords = [:]
        return map
    }()

    public subscript(action: HotkeyAction) -> KeyChord? {
        get { chords[action] }
        set { chords[action] = newValue }
    }

    public var isEmpty: Bool { chords.isEmpty }

    package var assigned: [KeyChord] { HotkeyAction.allCases.compactMap { chords[$0] } }

    package func action(for pressed: KeyChord) -> HotkeyAction? {
        HotkeyAction.allCases.first { chords[$0] == pressed }
    }
}

extension HotkeyMap: Codable {
    private struct Key: CodingKey {
        let stringValue: String
        init(_ action: HotkeyAction) { stringValue = action.rawValue }
        init?(stringValue: String) { self.stringValue = stringValue }
        var intValue: Int? { nil }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: Key.self)
        for action in [HotkeyAction.primary, .anywhere, .image] {
            chords[action] = try saved.decodeIfPresent(KeyChord.self, forKey: Key(action))
        }
        let hadShortcuts = !chords.isEmpty, looksUp = chords[.primary] == .f5, captures = chords[.image] == .f6
        // WHY: A missing key predates the action and an explicit null disables it. New defaults must respect disabled keys and custom bindings.
        let upgrades: [(HotkeyAction, fillsIn: Bool)] = [
            (.reopen, hadShortcuts), (.selectText, captures), (.input, looksUp), (.replace, looksUp),
            (.snip, hadShortcuts), (.pin, hadShortcuts), (.togglePins, hadShortcuts), (.clickThrough, false),
            (.clipboard, hadShortcuts),
        ]
        for (action, fillsIn) in upgrades {
            let chord = saved.contains(Key(action)) ? try saved.decodeIfPresent(KeyChord.self, forKey: Key(action))
                : fillsIn ? action.defaultChord : nil
            if let chord, !chords.values.contains(chord) { chords[action] = chord }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var saved = encoder.container(keyedBy: Key.self)
        for action in HotkeyAction.allCases { try saved.encode(chords[action], forKey: Key(action)) }
    }
}
