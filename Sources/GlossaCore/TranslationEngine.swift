import Foundation

// WHY: Each engine requires officially permitted access.
public enum EngineKind: String, Codable, Sendable, CaseIterable {
    case chatGPT
    case apiKey
    case claudeCode
    case apple
    case googleCloud
    case gemini

    // WHY: AI engines require an explicit switch before sending text elsewhere.
    public var isAI: Bool {
        switch self {
        case .chatGPT, .apiKey, .claudeCode, .gemini: true
        case .apple, .googleCloud: false
        }
    }
}

public struct TranslationRequest: Sendable, Equatable {
    public var text: String {
        didSet {
            if !oldValue.utf8.elementsEqual(text.utf8) {
                analysis = nil
                isTermLookup = false
                context = nil
                wantsWordPairs = false
            }
        }
    }
    // WHY: Image overlays need a literal translation without the gloss allowed for a term lookup.
    package var isTermLookup = false
    package var isWriting = false
    // WHY: Only for a lookup. The pairs follow the translation in the same answer, so nothing else is sent for them.
    package var wantsWordPairs = false
    // WHY: A word alone is ambiguous. Its sentence lets an AI engine pick the sense used there.
    package var context: String?
    // WHY: Replaces the translation task for an AI engine. It belongs to the task, so a new text keeps it.
    package var instruction: String?
    /// A hint for local engines. Auto-detect stays nil for providers with their own recognizer.
    package var analysis: TargetLanguageRule.Analysis?
    /// nil means auto-detect.
    public var source: Locale.Language?
    public var target: Locale.Language

    public init(text: String, source: Locale.Language? = nil, target: Locale.Language) {
        self.text = text
        self.source = source
        self.target = target
    }
}

public enum EngineError: Error, Sendable, Equatable {
    case notConfigured(String)
    case languagePackMissing(source: String, target: String)
    case unsupportedLanguage(String)
    case unauthorized
    case rateLimited
    case billingRequired
    case accessDenied
    case contentBlocked
    case incomplete
    case network(String)
    case invalidResponse(String)
    case timeout
}

public protocol TranslationEngine: Sendable {
    var kind: EngineKind { get }
    var displayName: String { get }
    /// Concatenate pieces in order. A non-streaming engine emits a single piece.
    func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error>
}

/// A complete local sentence. nil means no alignment was requested. An empty
/// dictionary means the engine tried, but gave no usable matches.
package struct TranslationAnswer: Equatable, Sendable {
    package static let wordLimit = 96
    // WHY: An AI answer lists its pairs behind the translation, so there is room for the longest text the popover lets the user click.
    package static let pairLimit = 400
    package let text: String
    package let alignment: [NSRange: NSRange]?

    package init(_ text: String, alignment: [NSRange: NSRange]? = nil) {
        self.text = text
        self.alignment = alignment.flatMap { $0.count <= Self.pairLimit ? $0 : [:] }
    }
}

package protocol WordAligningEngine: TranslationEngine {
    func translateWithAlignment(_ request: TranslationRequest) async throws -> TranslationAnswer
}
