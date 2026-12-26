import Foundation

/// A key plus modifiers, stored as macOS virtual key code and CGEventFlags-compatible modifier bits.
public struct KeyChord: Codable, Sendable, Equatable, Hashable {
    public struct Modifiers: OptionSet, Codable, Sendable, Hashable {
        public let rawValue: UInt64
        public init(rawValue: UInt64) { self.rawValue = rawValue }
        public static let shift = Modifiers(rawValue: 0x0002_0000)
        public static let control = Modifiers(rawValue: 0x0004_0000)
        public static let option = Modifiers(rawValue: 0x0008_0000)
        public static let command = Modifiers(rawValue: 0x0010_0000)
    }

    public var keyCode: UInt16
    public var modifiers: Modifiers

    public init(keyCode: UInt16, modifiers: Modifiers = []) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public static let keyCodeT: UInt16 = 0x11
    public static let plainT = KeyChord(keyCode: keyCodeT)
    // WHY: F5 works inside text fields because it never types a character.
    public static let keyCodeF5: UInt16 = 0x60
    public static let f5 = KeyChord(keyCode: keyCodeF5)
    public static let shiftF5 = KeyChord(keyCode: keyCodeF5, modifiers: .shift)
    public static let optionF5 = KeyChord(keyCode: keyCodeF5, modifiers: .option)
    public static let keyCodeF6: UInt16 = 0x61
    public static let f6 = KeyChord(keyCode: keyCodeF6)

    public static let shiftF6 = KeyChord(keyCode: keyCodeF6, modifiers: .shift)

    public static let f7 = KeyChord(keyCode: 0x62)
    public static let f8 = KeyChord(keyCode: 0x64)

    /// kVK_F1…kVK_F20: keys that never type a character.
    package static let functionKeyCodes: Set<UInt16> = [
        0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F,
        0x69, 0x6B, 0x71, 0x6A, 0x40, 0x4F, 0x50, 0x5A,
    ]
    public static let optionT = KeyChord(keyCode: keyCodeT, modifiers: .option)
    public static let optionShiftT = KeyChord(keyCode: keyCodeT, modifiers: [.option, .shift])

    public var isPlainKey: Bool { modifiers.isEmpty }

    /// Plain character keys must pass through in text inputs. Function keys can fire anywhere.
    public var typesCharacter: Bool { isPlainKey && !Self.functionKeyCodes.contains(keyCode) }
}

public struct TriggerKeys: Codable, Sendable, Equatable {
    public var primary: KeyChord? = .f5
    /// A second binding for the same lookup, retained across upgrades.
    public var anywhere: KeyChord?
    public var input: KeyChord? = .shiftF5
    public var replace: KeyChord? = .f8
    public var image: KeyChord? = .f6
    public var selectText: KeyChord? = .shiftF6
    /// nil leaves the menu action available without intercepting a key.
    public var reopen: KeyChord? = .f7

    public init() {}

    public static let unassigned: Self = {
        var keys = Self()
        keys.primary = nil
        keys.anywhere = nil
        keys.input = nil
        keys.replace = nil
        keys.image = nil
        keys.selectText = nil
        keys.reopen = nil
        return keys
    }()

    public var isEmpty: Bool { self == .unassigned }

    package var assigned: [KeyChord] {
        [primary, anywhere, input, replace, image, selectText, reopen].compactMap { $0 }
    }

    public init(from decoder: Decoder) throws {
        let keys = try decoder.container(keyedBy: CodingKeys.self)
        primary = try keys.decodeIfPresent(KeyChord.self, forKey: .primary)
        anywhere = try keys.decodeIfPresent(KeyChord.self, forKey: .anywhere)
        image = try keys.decodeIfPresent(KeyChord.self, forKey: .image)
        // WHY: Missing keys predate the binding. An explicit null disables it.
        let hadShortcuts = primary != nil || anywhere != nil || image != nil
        reopen = keys.contains(.reopen) ? try keys.decodeIfPresent(KeyChord.self, forKey: .reopen)
            : (hadShortcuts ? .f7 : nil)
        if let reopen, [primary, anywhere, image].contains(reopen) { self.reopen = nil }
        // WHY: New defaults must respect disabled keys and custom bindings.
        selectText = keys.contains(.selectText) ? try keys.decodeIfPresent(KeyChord.self, forKey: .selectText)
            : (image == .f6 ? .shiftF6 : nil)
        if let selectText, [primary, anywhere, image, reopen].contains(selectText) { self.selectText = nil }
        input = keys.contains(.input) ? try keys.decodeIfPresent(KeyChord.self, forKey: .input)
            : (primary == .f5 ? .shiftF5 : nil)
        if let input, [primary, anywhere, image, reopen, selectText].contains(input) { self.input = nil }
        replace = keys.contains(.replace) ? try keys.decodeIfPresent(KeyChord.self, forKey: .replace)
            : (primary == .f5 ? .f8 : nil)
        if let replace, [primary, anywhere, image, reopen, selectText, input].contains(replace) { self.replace = nil }
    }

    public func encode(to encoder: Encoder) throws {
        var keys = encoder.container(keyedBy: CodingKeys.self)
        try keys.encode(primary, forKey: .primary)
        try keys.encode(anywhere, forKey: .anywhere)
        try keys.encode(input, forKey: .input)
        try keys.encode(replace, forKey: .replace)
        try keys.encode(image, forKey: .image)
        try keys.encode(reopen, forKey: .reopen)
        try keys.encode(selectText, forKey: .selectText)
    }

    private enum CodingKeys: CodingKey { case primary, anywhere, input, replace, image, reopen, selectText }
}

// WHY: Only non-secret values belong in these settings.
public struct EngineSettings: Codable, Sendable, Equatable {
    public struct APIKeyEngine: Codable, Sendable, Equatable {
        /// Base URL of the OpenAI-compatible endpoint, including the API version if needed.
        public var baseURL: String = ""
        public var model: String = ""
        public init() {}
    }

    public var preferred: EngineKind = .apple
    public var writing: EngineKind?
    public var chatGPTModel: String = ""
    public var apiKey = APIKeyEngine()
    public var claudeCodeModel: String = "haiku"
    /// Leave empty to locate the user’s Claude Code executable automatically.
    public var claudeCodePath: String = ""
    public var geminiModel: String = ""

    public init() {}

    public init(from decoder: Decoder) throws {
        let keys = try decoder.container(keyedBy: CodingKeys.self)
        preferred = try keys.decodeIfPresent(EngineKind.self, forKey: .preferred) ?? .apple
        writing = try? keys.decodeIfPresent(EngineKind.self, forKey: .writing)
        chatGPTModel = try keys.decodeIfPresent(String.self, forKey: .chatGPTModel) ?? ""
        apiKey = try keys.decodeIfPresent(APIKeyEngine.self, forKey: .apiKey) ?? APIKeyEngine()
        claudeCodeModel = try keys.decodeIfPresent(String.self, forKey: .claudeCodeModel) ?? "haiku"
        claudeCodePath = try keys.decodeIfPresent(String.self, forKey: .claudeCodePath) ?? ""
        geminiModel = try keys.decodeIfPresent(String.self, forKey: .geminiModel) ?? ""
    }

    public func model(for kind: EngineKind) -> String {
        switch kind {
        case .chatGPT: chatGPTModel
        case .apiKey: apiKey.model
        case .claudeCode: claudeCodeModel
        case .gemini: geminiModel
        case .apple, .googleCloud: ""
        }
    }

    public func settingModel(_ model: String, for kind: EngineKind) -> EngineSettings {
        var copy = self
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .chatGPT: copy.chatGPTModel = trimmed
        case .apiKey: copy.apiKey.model = trimmed
        case .claudeCode: copy.claudeCodeModel = trimmed.isEmpty ? ModelCatalog.defaultClaudeCodeModel : trimmed
        case .gemini: copy.geminiModel = trimmed
        case .apple, .googleCloud: break
        }
        return copy
    }
}

public struct Settings: Codable, Sendable, Equatable {
    public var triggers = TriggerKeys()
    public var engines = EngineSettings()
    public var speech = SpeechPreferences()
    /// Most recently used Target Languages, newest first, as BCP-47 identifiers.
    public var recentTargets: [String] = ["zh-Hans", "en"]
    public var showSelectionFloat: Bool = false
    public var useVisionForAiEngines: Bool = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let keys = try decoder.container(keyedBy: CodingKeys.self)
        triggers = try keys.decodeIfPresent(TriggerKeys.self, forKey: .triggers) ?? TriggerKeys()
        engines = try keys.decodeIfPresent(EngineSettings.self, forKey: .engines) ?? EngineSettings()
        speech = try keys.decodeIfPresent(SpeechPreferences.self, forKey: .speech) ?? SpeechPreferences()
        recentTargets = try keys.decodeIfPresent([String].self, forKey: .recentTargets) ?? ["zh-Hans", "en"]
        showSelectionFloat = try keys.decodeIfPresent(Bool.self, forKey: .showSelectionFloat) ?? false
        useVisionForAiEngines = try keys.decodeIfPresent(Bool.self, forKey: .useVisionForAiEngines) ?? true
    }
}
