import CoreGraphics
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
    // WHY: F4 works inside text fields because it never types a character.
    public static let keyCodeF4: UInt16 = 0x76
    public static let f4 = KeyChord(keyCode: keyCodeF4)
    public static let shiftF4 = KeyChord(keyCode: keyCodeF4, modifiers: .shift)
    public static let keyCodeF5: UInt16 = 0x60
    public static let f5 = KeyChord(keyCode: keyCodeF5)
    public static let shiftF5 = KeyChord(keyCode: keyCodeF5, modifiers: .shift)
    public static let optionF5 = KeyChord(keyCode: keyCodeF5, modifiers: .option)
    public static let keyCodeF6: UInt16 = 0x61
    public static let f6 = KeyChord(keyCode: keyCodeF6)

    public static let shiftF6 = KeyChord(keyCode: keyCodeF6, modifiers: .shift)

    public static let f1 = KeyChord(keyCode: 0x7A)
    public static let f3 = KeyChord(keyCode: 0x63)
    public static let shiftF3 = KeyChord(keyCode: 0x63, modifiers: .shift)
    public static let f7 = KeyChord(keyCode: 0x62)
    public static let f8 = KeyChord(keyCode: 0x64)

    public static let optionCommandC = KeyChord(keyCode: 0x08, modifiers: [.option, .command])

    /// kVK_F1…kVK_F20: keys that never type a character.
    package static let functionKeyCodes: Set<UInt16> = [
        0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F,
        0x69, 0x6B, 0x71, 0x6A, 0x40, 0x4F, 0x50, 0x5A,
    ]
    public static let optionT = KeyChord(keyCode: keyCodeT, modifiers: .option)
    public static let optionShiftT = KeyChord(keyCode: keyCodeT, modifiers: [.option, .shift])

    public var isPlainKey: Bool { modifiers.isEmpty }

    /// Plain character keys must pass through in text inputs. Function keys can fire anywhere.
    public var typesCharacter: Bool { isPlainKey && !isFunctionKey }

    package var isFunctionKey: Bool { Self.functionKeyCodes.contains(keyCode) }
}

public enum RecentCaptures: Int, CaseIterable, Sendable {
    case off = 0, last = 1, ten = 10
}

// WHY: Stores only non-secret preset choices; screen-sampled colours remain in memory only.
public struct AnnotateStylePreferences: Codable, Sendable, Equatable {
    public enum ShapeStyle: String, Codable, Sendable, Equatable, CaseIterable { case outline, filled, spotlight }
    public enum LineStyle: String, Codable, Sendable, Equatable, CaseIterable { case arrow, curve, line, dimension }
    public enum RedactStyle: String, Codable, Sendable, Equatable, CaseIterable { case mosaic, blur, solid, smartFill }
    public enum RedactArea: String, Codable, Sendable, Equatable, CaseIterable { case box, brush }
    public enum BrushStyle: String, Codable, Sendable, Equatable, CaseIterable { case pen, highlighter }

    public var inkWidth: CGFloat = 4
    public var highlighterWidth: CGFloat = 16
    public var textSize: CGFloat = 20
    public var redactSize: CGFloat = 16
    public var eraserWidth: CGFloat = 16
    public var inkColorHex: String?
    public var highlighterColorHex: String?
    public var redactColorHex: String?
    public var shapeStyle: ShapeStyle = .outline
    public var lineStyle: LineStyle = .arrow
    public var redactStyle: RedactStyle = .mosaic
    public var redactArea: RedactArea = .box
    public var brush: BrushStyle = .pen
    public var spotlightDimAlpha: Double = 0.52

    public init() {}

    public init(from decoder: Decoder) throws {
        let keys = try decoder.container(keyedBy: CodingKeys.self)
        func clamp<T: BinaryFloatingPoint>(_ value: T?, in range: ClosedRange<T>, fallback: T) -> T {
            guard let value, value.isFinite else { return fallback }
            return min(max(value, range.lowerBound), range.upperBound)
        }
        inkWidth = clamp(try? keys.decodeIfPresent(CGFloat.self, forKey: .inkWidth), in: 1...24, fallback: 4)
        highlighterWidth = clamp(try? keys.decodeIfPresent(CGFloat.self, forKey: .highlighterWidth), in: 4...96, fallback: 16)
        textSize = clamp(try? keys.decodeIfPresent(CGFloat.self, forKey: .textSize), in: 10...96, fallback: 20)
        redactSize = clamp(try? keys.decodeIfPresent(CGFloat.self, forKey: .redactSize), in: 4...96, fallback: 16)
        eraserWidth = clamp(try? keys.decodeIfPresent(CGFloat.self, forKey: .eraserWidth), in: 4...96, fallback: 16)
        inkColorHex = try? keys.decodeIfPresent(String.self, forKey: .inkColorHex)
        highlighterColorHex = try? keys.decodeIfPresent(String.self, forKey: .highlighterColorHex)
        redactColorHex = try? keys.decodeIfPresent(String.self, forKey: .redactColorHex)
        shapeStyle = (try? keys.decodeIfPresent(ShapeStyle.self, forKey: .shapeStyle)) ?? .outline
        lineStyle = (try? keys.decodeIfPresent(LineStyle.self, forKey: .lineStyle)) ?? .arrow
        redactStyle = (try? keys.decodeIfPresent(RedactStyle.self, forKey: .redactStyle)) ?? .mosaic
        redactArea = (try? keys.decodeIfPresent(RedactArea.self, forKey: .redactArea)) ?? .box
        brush = (try? keys.decodeIfPresent(BrushStyle.self, forKey: .brush)) ?? .pen
        spotlightDimAlpha = clamp(try? keys.decodeIfPresent(Double.self, forKey: .spotlightDimAlpha), in: 0.25...0.80, fallback: 0.52)
    }
}

public struct CapturePreferences: Codable, Sendable, Equatable {
    public var detectsWindows = true
    public var includesPointer = false
    public var pinsFollowSpaces = true
    public var doubleClickClosesPin = true
    // WHY: Empty means the Pictures folder, which needs no extra permission.
    public var saveFolder = ""
    // WHY: Most people paste RGB or HEX. A third stop on the Shift key would slow them down.
    public var offersDisplayP3 = false
    public var annotateStyles = AnnotateStylePreferences()

    public init() {}

    public init(from decoder: Decoder) throws {
        let keys = try decoder.container(keyedBy: CodingKeys.self)
        offersDisplayP3 = try keys.decodeIfPresent(Bool.self, forKey: .offersDisplayP3) ?? false
        detectsWindows = try keys.decodeIfPresent(Bool.self, forKey: .detectsWindows) ?? true
        includesPointer = try keys.decodeIfPresent(Bool.self, forKey: .includesPointer) ?? false
        pinsFollowSpaces = try keys.decodeIfPresent(Bool.self, forKey: .pinsFollowSpaces) ?? true
        doubleClickClosesPin = try keys.decodeIfPresent(Bool.self, forKey: .doubleClickClosesPin) ?? true
        saveFolder = try keys.decodeIfPresent(String.self, forKey: .saveFolder) ?? ""
        annotateStyles = (try? keys.decodeIfPresent(AnnotateStylePreferences.self, forKey: .annotateStyles)) ?? AnnotateStylePreferences()
    }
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
    public var triggers = HotkeyMap()
    public var capture = CapturePreferences()
    public var engines = EngineSettings()
    public var speech = SpeechPreferences()
    public var clipboard = ClipboardPreferences()
    /// Most recently used Target Languages, newest first, as BCP-47 identifiers.
    public var recentTargets: [String] = ["zh-Hans", "en"]
    public var showSelectionFloat: Bool = false
    public var useVisionForAiEngines: Bool = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let keys = try decoder.container(keyedBy: CodingKeys.self)
        triggers = try keys.decodeIfPresent(HotkeyMap.self, forKey: .triggers) ?? HotkeyMap()
        capture = try keys.decodeIfPresent(CapturePreferences.self, forKey: .capture) ?? CapturePreferences()
        engines = try keys.decodeIfPresent(EngineSettings.self, forKey: .engines) ?? EngineSettings()
        speech = try keys.decodeIfPresent(SpeechPreferences.self, forKey: .speech) ?? SpeechPreferences()
        clipboard = (try? keys.decodeIfPresent(ClipboardPreferences.self, forKey: .clipboard)) ?? ClipboardPreferences()
        recentTargets = try keys.decodeIfPresent([String].self, forKey: .recentTargets) ?? ["zh-Hans", "en"]
        showSelectionFloat = try keys.decodeIfPresent(Bool.self, forKey: .showSelectionFloat) ?? false
        useVisionForAiEngines = try keys.decodeIfPresent(Bool.self, forKey: .useVisionForAiEngines) ?? true
    }
}
