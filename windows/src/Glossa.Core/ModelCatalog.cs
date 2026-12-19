using System.Text.RegularExpressions;
using Glossa.Core.Generated;

namespace Glossa.Core;

public enum GeminiThinkingMode
{
    Omit,
    BudgetZero,
    LevelMinimal,
    LevelLow,
}

public sealed record ModelChoiceItem(string Value, string DisplayLabel, bool IsCustomOption = false);

public static partial class ModelCatalog
{
    public const string CustomSentinel = "__glossa_custom__";

    private static readonly HashSet<string> ExcludedModelTokens = new(StringComparer.OrdinalIgnoreCase)
    {
        "embedding",
        "embeddings",
        "embed",
        "rerank",
        "reranker",
        "whisper",
        "tts",
        "moderation",
        "babbage",
        "davinci",
        "transcribe",
        "realtime",
        "sora",
        "imagen",
        "veo",
        "lyria",
        "aqa",
        "flux",
        "audio",
        "speech",
        "image",
        "live",
        "robotics",
        "bisociate",
    };

    private static readonly string[] ExcludedModelSubstrings =
    [
        "dall-e",
        "stable-diffusion",
        "computer-use",
        "deep-research",
        "text-embedding",
        "image-gen",
        "native-audio",
    ];

    // WHY: Disallow ':' because Google's Gemini REST API uses ':' as the custom method separator (:streamGenerateContent).
    [GeneratedRegex(@"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$", RegexOptions.CultureInvariant)]
    private static partial Regex SafeGeminiModelPattern();

    [GeneratedRegex(@"[^A-Za-z0-9]+", RegexOptions.CultureInvariant)]
    private static partial Regex TokenSplitPattern();

    public static bool TryNormalizeGeminiModelId(string? raw, out string normalized)
    {
        if (string.IsNullOrWhiteSpace(raw))
        {
            normalized = EngineDefaults.GeminiModel;
            return true;
        }

        var trimmed = raw.Trim();
        if (trimmed.StartsWith("models/", StringComparison.OrdinalIgnoreCase))
        {
            trimmed = trimmed["models/".Length..];
        }

        if (!SafeGeminiModelPattern().IsMatch(trimmed))
        {
            normalized = string.Empty;
            return false;
        }

        normalized = trimmed;
        return true;
    }

    public static string ResolveGeminiModelId(string? raw) =>
        TryNormalizeGeminiModelId(raw, out var normalized)
            ? normalized
            : throw new EngineException(EngineErrorKind.NotConfigured, "Enter a valid Gemini model ID.");

    // WHY: Gemini 2.5 Flash uses thinkingBudget=0 (2.5 Pro requires thinking),
    // Gemini 3.5 Flash-Lite / 3 / 3.6 Flash / Gemini Helium accept thinkingLevel="MINIMAL",
    // while Gemini 3.8 Flash and Gemini 4.x models accept "LOW" as their fastest tier.
    public static GeminiThinkingMode ResolveGeminiThinkingMode(string? model)
    {
        var effective = string.IsNullOrWhiteSpace(model) ? EngineDefaults.GeminiModel : model.Trim();
        if (effective.StartsWith("models/", StringComparison.OrdinalIgnoreCase))
        {
            effective = effective["models/".Length..];
        }

        if (effective.StartsWith("gemini-2.5-flash", StringComparison.OrdinalIgnoreCase))
        {
            return GeminiThinkingMode.BudgetZero;
        }

        if (effective.StartsWith("gemini-3.5-flash-lite", StringComparison.OrdinalIgnoreCase) ||
            effective.StartsWith("gemini-3-flash", StringComparison.OrdinalIgnoreCase) ||
            effective.StartsWith("gemini-3.6-flash", StringComparison.OrdinalIgnoreCase) ||
            effective.StartsWith("gemini-helium", StringComparison.OrdinalIgnoreCase))
        {
            return GeminiThinkingMode.LevelMinimal;
        }

        if (effective.StartsWith("gemini-3.8-flash", StringComparison.OrdinalIgnoreCase) ||
            effective.StartsWith("gemini-4-", StringComparison.OrdinalIgnoreCase))
        {
            return GeminiThinkingMode.LevelLow;
        }

        return GeminiThinkingMode.Omit;
    }

    public static bool IsSupportedTextModelId(string? id)
    {
        if (string.IsNullOrWhiteSpace(id))
        {
            return false;
        }

        var trimmed = id.Trim();
        if (trimmed.StartsWith("models/", StringComparison.OrdinalIgnoreCase))
        {
            trimmed = trimmed["models/".Length..];
        }

        if (trimmed.Length == 0 || trimmed.Length > 160)
        {
            return false;
        }

        foreach (var sub in ExcludedModelSubstrings)
        {
            if (trimmed.Contains(sub, StringComparison.OrdinalIgnoreCase))
            {
                return false;
            }
        }

        foreach (var token in TokenSplitPattern().Split(trimmed))
        {
            if (token.Length > 0 && ExcludedModelTokens.Contains(token))
            {
                return false;
            }
        }

        return true;
    }

    public static ApiProviderPresetData? MatchApiProviderByBaseUrl(string? baseUrl)
    {
        if (string.IsNullOrWhiteSpace(baseUrl))
        {
            return null;
        }

        var raw = baseUrl.Trim();
        if (!raw.Contains("://", StringComparison.Ordinal))
        {
            raw = "https://" + raw;
        }

        if (!Uri.TryCreate(raw, UriKind.Absolute, out var uri) || string.IsNullOrWhiteSpace(uri.DnsSafeHost))
        {
            return null;
        }

        var host = uri.DnsSafeHost;
        foreach (var preset in EngineDefaults.ApiKeyProviderPresets)
        {
            if (!Uri.TryCreate(preset.BaseUrl, UriKind.Absolute, out var presetUri))
            {
                continue;
            }

            if (string.Equals(preset.Id, "ollama", StringComparison.OrdinalIgnoreCase))
            {
                if ((string.Equals(host, "localhost", StringComparison.OrdinalIgnoreCase) ||
                     string.Equals(host, "127.0.0.1", StringComparison.OrdinalIgnoreCase) ||
                     string.Equals(host, "::1", StringComparison.OrdinalIgnoreCase)) &&
                    uri.Port == presetUri.Port)
                {
                    return preset;
                }

                continue;
            }

            if (string.Equals(host, presetUri.DnsSafeHost, StringComparison.OrdinalIgnoreCase))
            {
                return preset;
            }
        }

        return null;
    }

    public static string FormatPresetLabel(ModelPresetData preset, bool? chinese = null)
    {
        var zh = chinese ?? UIStrings.IsChinese;
        if (string.IsNullOrEmpty(preset.Id))
        {
            return UIStrings.Settings.GetModelAutoFastest(zh);
        }

        var tierLabel = preset.Tier switch
        {
            "fastest" when preset.IsDefault => UIStrings.Settings.GetModelTierFastestDefault(zh),
            "fastest" => UIStrings.Settings.GetModelTierFastest(zh),
            "balanced" => UIStrings.Settings.GetModelTierBalanced(zh),
            "accurate" => UIStrings.Settings.GetModelTierAccurate(zh),
            "lightweight" => UIStrings.Settings.GetModelTierLightweight(zh),
            _ => string.Empty,
        };

        return string.IsNullOrEmpty(tierLabel)
            ? preset.Name
            : $"{preset.Name} · {tierLabel}";
    }

    public static IReadOnlyList<ModelChoiceItem> BuildChoices(
        IReadOnlyList<ModelPresetData> presets,
        IReadOnlyList<string>? fetchedIds,
        bool? chinese = null)
    {
        var zh = chinese ?? UIStrings.IsChinese;
        var items = new List<ModelChoiceItem>(presets.Count + (fetchedIds?.Count ?? 0) + 1);
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        foreach (var preset in presets)
        {
            items.Add(new ModelChoiceItem(preset.Id, FormatPresetLabel(preset, zh)));
            seen.Add(preset.Id);
        }

        if (fetchedIds is not null)
        {
            foreach (var rawId in fetchedIds)
            {
                if (!IsSupportedTextModelId(rawId))
                {
                    continue;
                }

                var id = rawId.Trim();
                if (id.StartsWith("models/", StringComparison.OrdinalIgnoreCase))
                {
                    id = id["models/".Length..];
                }

                if (seen.Add(id))
                {
                    items.Add(new ModelChoiceItem(id, id));
                }
            }
        }

        items.Add(new ModelChoiceItem(CustomSentinel, UIStrings.Settings.GetModelCustomOption(zh), IsCustomOption: true));
        return items;
    }

    public static IReadOnlyList<ModelPresetData> GetQuickModelPresets(EngineKind kind, string? apiKeyBaseUrl = null) => kind switch
    {
        EngineKind.Gemini => EngineDefaults.GeminiModelPresets,
        EngineKind.ChatGpt => EngineDefaults.ChatGptModelPresets,
        EngineKind.ClaudeCode => EngineDefaults.ClaudeCodeModelPresets,
        EngineKind.ApiKey => MatchApiProviderByBaseUrl(apiKeyBaseUrl)?.Models ?? [],
        _ => [],
    };

    public static string EffectiveModelId(EngineKind kind, string? configuredModel)
    {
        var trimmed = configuredModel?.Trim() ?? string.Empty;
        return kind switch
        {
            EngineKind.Gemini => string.IsNullOrEmpty(trimmed) ? EngineDefaults.GeminiModel : trimmed,
            EngineKind.ClaudeCode => string.IsNullOrEmpty(trimmed) ? EngineDefaults.DefaultClaudeCodeModel : trimmed,
            EngineKind.ChatGpt => trimmed,
            EngineKind.ApiKey => trimmed,
            _ => string.Empty,
        };
    }

    public static string FormatQuickModelLabel(
        EngineKind kind,
        string? configuredModel,
        string? apiKeyBaseUrl = null,
        bool? chinese = null)
    {
        var zh = chinese ?? UIStrings.IsChinese;
        var effective = EffectiveModelId(kind, configuredModel);
        var presets = GetQuickModelPresets(kind, apiKeyBaseUrl);
        foreach (var preset in presets)
        {
            if (string.Equals(preset.Id, effective, StringComparison.OrdinalIgnoreCase))
            {
                return string.IsNullOrEmpty(preset.Id)
                    ? UIStrings.Text("Auto", "自动", zh)
                    : preset.Name;
            }
        }

        if (string.IsNullOrEmpty(effective))
        {
            return kind == EngineKind.ChatGpt
                ? UIStrings.Text("Auto", "自动", zh)
                : UIStrings.Settings.GetModel(zh);
        }

        return effective;
    }

    public static bool SupportsImageInput(EngineKind kind, string? model = null, string? apiKeyBaseUrl = null)
    {
        switch (kind)
        {
            case EngineKind.OnDevice:
            case EngineKind.GoogleCloud:
                return false;
            case EngineKind.Gemini:
            case EngineKind.ChatGpt:
            case EngineKind.ClaudeCode:
                return true;
            case EngineKind.ApiKey:
            {
                var matchedProvider = MatchApiProviderByBaseUrl(apiKeyBaseUrl);
                var trimmed = model?.Trim() ?? string.Empty;

                if (matchedProvider is not null)
                {
                    if (string.Equals(matchedProvider.Id, "deepseek", StringComparison.OrdinalIgnoreCase))
                    {
                        return false;
                    }

                    if (string.Equals(matchedProvider.Id, "ollama", StringComparison.OrdinalIgnoreCase))
                    {
                        return LooksLikeVisionModelId(trimmed);
                    }

                    return true;
                }

                if (trimmed.StartsWith("deepseek-", StringComparison.OrdinalIgnoreCase))
                {
                    return false;
                }

                return !string.IsNullOrEmpty(trimmed);
            }
            default:
                return false;
        }
    }

    private static bool LooksLikeVisionModelId(string modelId)
    {
        if (string.IsNullOrWhiteSpace(modelId))
        {
            return false;
        }

        var lower = modelId.ToLowerInvariant();
        return lower.Contains("vl", StringComparison.Ordinal) ||
               lower.Contains("vision", StringComparison.Ordinal) ||
               lower.Contains("llava", StringComparison.Ordinal) ||
               lower.Contains("minicpm-v", StringComparison.Ordinal) ||
               lower.Contains("pixtral", StringComparison.Ordinal) ||
               lower.Contains("gemma3", StringComparison.Ordinal) ||
               lower.Contains("gemma-3", StringComparison.Ordinal) ||
               lower.Contains("moondream", StringComparison.Ordinal) ||
               lower.Contains("bakllava", StringComparison.Ordinal) ||
               lower.Contains("internvl", StringComparison.Ordinal) ||
               lower.Contains("qvq", StringComparison.Ordinal);
    }
}
