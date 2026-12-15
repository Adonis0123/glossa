import Foundation

/// The kinds of Translation Engine Glossa offers. See docs/adr/0002.
public enum EngineKind: String, Codable, Sendable, CaseIterable {
    case chatGPT
    case apiKey
    case claudeCode
    case apple
    case googleCloud
    case gemini

    /// AI engines share translation instructions and keep the selected engine until the user switches.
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
            }
        }
    }
    /// An isolated lookup can include a short gloss. Image overlays require literal translations.
    package var isTermLookup = false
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
    /// The engine needs setup the user has not done, e.g. no key or not signed in.
    case notConfigured(String)
    /// Apple Translation has no installed language pack for this pair.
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
    /// Emits text pieces in order; concatenated they form the translation.
    /// Non-streaming engines emit the whole translation as a single piece.
    func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error>
}

/// A complete local sentence. nil means no alignment was requested. An empty
/// dictionary means the engine tried, but gave no usable matches.
package struct TranslationAnswer: Equatable, Sendable {
    package static let wordLimit = 96
    package let text: String
    package let alignment: [NSRange: NSRange]?

    package init(_ text: String, alignment: [NSRange: NSRange]? = nil) {
        self.text = text
        self.alignment = alignment.flatMap { $0.count <= Self.wordLimit ? $0 : [:] }
    }
}

package protocol WordAligningEngine: TranslationEngine {
    func translateWithAlignment(_ request: TranslationRequest) async throws -> TranslationAnswer
}
