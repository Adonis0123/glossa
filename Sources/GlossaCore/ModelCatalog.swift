import Foundation

public enum GeminiThinkingMode: Sendable, Equatable {
    case omit
    case budgetZero
    case levelMinimal
    case levelLow
}

public struct ModelPreset: Sendable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let tier: String
    public let isDefault: Bool

    public init(id: String, name: String, tier: String, isDefault: Bool = false) {
        self.id = id
        self.name = name
        self.tier = tier
        self.isDefault = isDefault
    }
}

public struct ApiProviderPreset: Sendable, Equatable {
    public let id: String
    public let name: String
    public let baseURL: String
    public let note: String
    public let models: [ModelPreset]

    public init(id: String, name: String, baseURL: String, note: String, models: [ModelPreset]) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.note = note
        self.models = models
    }
}

public enum ModelCatalog {
    public static let defaultClaudeCodeModel = "haiku"
    public static let defaultGeminiModel = "gemini-3.5-flash-lite"
    public static let geminiModelsBaseURL = "https://generativelanguage.googleapis.com/v1beta/models"
    public static let customSentinel = "__glossa_custom__"

    public static let geminiPresets: [ModelPreset] = [
        ModelPreset(id: "gemini-3.5-flash-lite", name: "Gemini 3.5 Flash-Lite", tier: "fastest", isDefault: true),
        ModelPreset(id: "gemini-helium", name: "Gemini Helium", tier: "balanced"),
        ModelPreset(id: "gemini-4-hydrogen", name: "Gemini 4 Hydrogen", tier: "balanced"),
        ModelPreset(id: "gemini-4-neon", name: "Gemini 4 Neon", tier: "accurate"),
        ModelPreset(id: "gemini-4-carbon", name: "Gemini 4 Carbon", tier: "accurate"),
        ModelPreset(id: "gemini-2.5-flash-lite", name: "Gemini 2.5 Flash-Lite", tier: "lightweight"),
    ]

    public static let chatGPTPresets: [ModelPreset] = [
        ModelPreset(id: "", name: "Auto", tier: "fastest", isDefault: true),
        ModelPreset(id: "gpt-6-luna", name: "GPT-6 Luna", tier: "fastest"),
        ModelPreset(id: "gpt-6.2-sol", name: "GPT-6.2 Sol", tier: "balanced"),
        ModelPreset(id: "gpt-6.3-astra", name: "GPT-6.3 Astra", tier: "accurate"),
    ]

    public static let claudeCodePresets: [ModelPreset] = [
        ModelPreset(id: "haiku", name: "Claude Haiku", tier: "fastest", isDefault: true),
        ModelPreset(id: "sonnet", name: "Claude Sonnet", tier: "balanced"),
        ModelPreset(id: "opus", name: "Claude Opus", tier: "accurate"),
    ]

    public static let apiKeyProviderPresets: [ApiProviderPreset] = [
        ApiProviderPreset(
            id: "openai", name: "OpenAI", baseURL: "https://api.openai.com/v1",
            note: "Efficient high-volume model",
            models: [
                ModelPreset(id: "gpt-6-luna", name: "GPT-6 Luna", tier: "fastest", isDefault: true),
                ModelPreset(id: "gpt-5.4-nano", name: "GPT-5.4 Nano", tier: "fastest"),
                ModelPreset(id: "gpt-6.2-sol", name: "GPT-6.2 Sol", tier: "balanced"),
                ModelPreset(id: "gpt-6.3-astra", name: "GPT-6.3 Astra", tier: "accurate"),
            ]
        ),
        ApiProviderPreset(
            id: "anthropic", name: "Anthropic", baseURL: "https://api.anthropic.com/v1",
            note: "Use a workspace-scoped API key",
            models: [
                ModelPreset(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", tier: "fastest", isDefault: true),
                ModelPreset(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5", tier: "balanced"),
                ModelPreset(id: "claude-opus-5-5", name: "Claude Opus 5.5", tier: "accurate"),
            ]
        ),
        ApiProviderPreset(
            id: "gemini", name: "Gemini", baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
            note: "Free-tier data may be used to improve Google products",
            models: [
                ModelPreset(id: "gemini-3.5-flash-lite", name: "Gemini 3.5 Flash-Lite", tier: "fastest", isDefault: true),
                ModelPreset(id: "gemini-helium", name: "Gemini Helium", tier: "balanced"),
                ModelPreset(id: "gemini-4-hydrogen", name: "Gemini 4 Hydrogen", tier: "balanced"),
                ModelPreset(id: "gemini-4-neon", name: "Gemini 4 Neon", tier: "accurate"),
                ModelPreset(id: "gemini-4-carbon", name: "Gemini 4 Carbon", tier: "accurate"),
            ]
        ),
        ApiProviderPreset(
            id: "xai", name: "xAI", baseURL: "https://api.x.ai/v1",
            note: "Lowest listed text token price; latency is not guaranteed",
            models: [
                ModelPreset(id: "grok-build-0.1", name: "Grok Build 0.1", tier: "fastest", isDefault: true),
            ]
        ),
        ApiProviderPreset(
            id: "deepseek", name: "DeepSeek", baseURL: "https://api.deepseek.com",
            note: "Flash model, thinking disabled",
            models: [
                ModelPreset(id: "deepseek-flash", name: "DeepSeek Flash", tier: "fastest", isDefault: true),
                ModelPreset(id: "deepseek-chat", name: "DeepSeek Chat", tier: "balanced"),
            ]
        ),
        ApiProviderPreset(
            id: "ollama", name: "Ollama", baseURL: "http://localhost:11434/v1",
            note: "Install this small local model first. Speed depends on your hardware.",
            models: [
                ModelPreset(id: "qwen3:0.6b", name: "Qwen3 0.6B", tier: "fastest", isDefault: true),
                ModelPreset(id: "qwen3:4b", name: "Qwen3 4B", tier: "balanced"),
            ]
        ),
    ]

    private static let excludedTokens: Set<String> = [
        "embedding", "embeddings", "embed", "rerank", "reranker",
        "whisper", "tts", "moderation", "babbage", "davinci",
        "transcribe", "realtime", "sora", "imagen", "veo", "lyria",
        "aqa", "flux", "audio", "speech", "image", "live", "robotics", "bisociate",
    ]

    private static let excludedSubstrings: [String] = [
        "dall-e", "stable-diffusion", "computer-use", "deep-research",
        "text-embedding", "image-gen", "native-audio",
    ]

    public static func validateClaudeCodeModel(_ raw: String?) -> String? {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return defaultClaudeCodeModel }
        guard trimmed.count <= 128, !trimmed.hasPrefix("-") else { return nil }
        var base = Substring(trimmed)
        if let bracketIndex = base.firstIndex(of: "[") {
            let suffix = base[bracketIndex...]
            // WHY: Allow documented context-window suffixes such as claude-opus-4-6[1m] without permitting arbitrary brackets.
            guard bracketIndex > base.startIndex, suffix.count >= 4, suffix.last == "]" else { return nil }
            let inner = suffix.dropFirst().dropLast()
            guard let unit = inner.last, unit == "k" || unit == "K" || unit == "m" || unit == "M" else { return nil }
            let digits = inner.dropLast()
            guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            base = base[..<bracketIndex]
        }
        guard base.utf8.allSatisfy({
            isAsciiAlnum($0) || $0 == 46 || $0 == 45 || $0 == 95 || $0 == 58 || $0 == 47 || $0 == 64
        }) else { return nil }
        return trimmed
    }

    public static func normalizeGeminiModelId(_ raw: String?) -> String? {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return defaultGeminiModel }
        let stripped = trimmed.lowercased().hasPrefix("models/") ? String(trimmed.dropFirst("models/".count)) : trimmed
        guard !stripped.isEmpty, stripped.count <= 128 else { return nil }
        // WHY: Restrict to ASCII alphanumerics plus '.', '_', '-' and exclude ':' (Gemini custom method delimiter).
        let bytes = Array(stripped.utf8)
        guard let first = bytes.first, isAsciiAlnum(first) else { return nil }
        guard bytes.allSatisfy({ isAsciiAlnum($0) || $0 == 46 || $0 == 95 || $0 == 45 }) else { return nil }
        return stripped
    }

    private static func isAsciiAlnum(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
    }

    public static func resolveGeminiThinkingMode(for model: String?) -> GeminiThinkingMode {
        let raw = (model ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = raw.lowercased().hasPrefix("models/") ? String(raw.dropFirst("models/".count)) : raw
        let effective = (stripped.isEmpty ? defaultGeminiModel : stripped).lowercased()

        if effective.hasPrefix("gemini-2.5-flash") { return .budgetZero }
        if effective.hasPrefix("gemini-3.5-flash-lite")
            || effective.hasPrefix("gemini-3-flash")
            || effective.hasPrefix("gemini-3.6-flash")
            || effective.hasPrefix("gemini-helium") {
            return .levelMinimal
        }
        if effective.hasPrefix("gemini-3.8-flash") || effective.hasPrefix("gemini-4-") {
            return .levelLow
        }
        return .omit
    }

    public static func isSupportedTextModelId(_ id: String?) -> Bool {
        let trimmed = (id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let stripped = trimmed.lowercased().hasPrefix("models/") ? String(trimmed.dropFirst("models/".count)) : trimmed
        guard !stripped.isEmpty, stripped.count <= 160 else { return false }
        let lower = stripped.lowercased()
        if excludedSubstrings.contains(where: { lower.contains($0) }) { return false }
        let tokens = lower.components(separatedBy: CharacterSet.alphanumerics.inverted)
        return !tokens.contains(where: { !$0.isEmpty && excludedTokens.contains($0) })
    }

    public static func validatedAPIEndpointURL(_ base: String) -> URL? {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(), !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.port.map({ (1...65535).contains($0) }) ?? true,
              scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(host)),
              let url = components.url else {
            return nil
        }
        return url
    }

    public static func isValidAPIEndpoint(_ base: String) -> Bool {
        validatedAPIEndpointURL(base) != nil
    }

    public static func matchApiProvider(baseURL: String) -> ApiProviderPreset? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withScheme = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let components = URLComponents(string: withScheme), let host = components.host?.lowercased() else { return nil }
        for preset in apiKeyProviderPresets {
            guard let presetComponents = URLComponents(string: preset.baseURL),
                  let presetHost = presetComponents.host?.lowercased() else { continue }
            if preset.id == "ollama" {
                if ["localhost", "127.0.0.1", "::1"].contains(host) && components.port == presetComponents.port {
                    return preset
                }
                continue
            }
            if host == presetHost { return preset }
        }
        return nil
    }

    public static func quickModelPresets(for kind: EngineKind, apiKeyBaseURL: String = "") -> [ModelPreset] {
        switch kind {
        case .gemini: geminiPresets
        case .chatGPT: chatGPTPresets
        case .claudeCode: claudeCodePresets
        case .apiKey: matchApiProvider(baseURL: apiKeyBaseURL)?.models ?? []
        case .apple, .googleCloud: []
        }
    }

    public static func effectiveModelId(for kind: EngineKind, configuredModel: String?) -> String {
        let trimmed = (configuredModel ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .gemini: return trimmed.isEmpty ? defaultGeminiModel : trimmed
        case .claudeCode: return trimmed.isEmpty ? defaultClaudeCodeModel : trimmed
        case .chatGPT, .apiKey: return trimmed
        case .apple, .googleCloud: return ""
        }
    }

    public static func formatQuickModelLabel(
        for kind: EngineKind,
        configuredModel: String?,
        apiKeyBaseURL: String = "",
        chinese: Bool
    ) -> String {
        let effective = effectiveModelId(for: kind, configuredModel: configuredModel)
        for preset in quickModelPresets(for: kind, apiKeyBaseURL: apiKeyBaseURL) {
            if preset.id.caseInsensitiveCompare(effective) == .orderedSame {
                return preset.id.isEmpty ? (chinese ? "自动" : "Auto") : preset.name
            }
        }
        if effective.isEmpty {
            return kind == .chatGPT ? (chinese ? "自动" : "Auto") : (chinese ? "模型" : "Model")
        }
        return effective
    }

    public static func supportsImageInput(
        for kind: EngineKind,
        model: String? = nil,
        apiKeyBaseURL: String = ""
    ) -> Bool {
        switch kind {
        case .apple, .googleCloud:
            return false
        case .gemini, .chatGPT, .claudeCode:
            return true
        case .apiKey:
            let trimmed = (model ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let provider = matchApiProvider(baseURL: apiKeyBaseURL) {
                if provider.id == "deepseek" { return false }
                if provider.id == "ollama" { return looksLikeVisionModelId(trimmed) }
                return true
            }
            if trimmed.lowercased().hasPrefix("deepseek-") { return false }
            return !trimmed.isEmpty
        }
    }

    private static func looksLikeVisionModelId(_ modelId: String) -> Bool {
        let lower = modelId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        let markers = ["vl", "vision", "llava", "minicpm-v", "pixtral", "gemma3", "gemma-3", "moondream", "bakllava", "internvl", "qvq"]
        return markers.contains(where: { lower.contains($0) })
    }
}
