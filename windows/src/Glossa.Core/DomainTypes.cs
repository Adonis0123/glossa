using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Glossa.Core;

public static class AppIdentity
{
    public const string BundleId = "io.github.adonis0123.glossa";
    // WHY: Names the data folder of existing installs. The product name people see is UIStrings.AppName.
    public const string AppName = "Glossa";
}

[JsonConverter(typeof(ColorThemeIdJsonConverter))]
public enum ColorThemeId
{
    Amber,
    Blue,
    Green,
    Neutral,
}

[JsonConverter(typeof(InterfaceLanguageModeJsonConverter))]
public enum InterfaceLanguageMode
{
    System,
    English,
    SimplifiedChinese,
}

[JsonConverter(typeof(EngineKindJsonConverter))]
public enum EngineKind
{
    OnDevice,
    ChatGpt,
    ApiKey,
    ClaudeCode,
    GoogleCloud,
    Gemini,
}

public static class EngineKindExtensions
{
    // WHY: AI engines require an explicit switch before sending text elsewhere.
    public static bool IsAi(this EngineKind kind) => kind switch
    {
        EngineKind.ChatGpt or EngineKind.ApiKey or EngineKind.ClaudeCode or EngineKind.Gemini => true,
        EngineKind.OnDevice or EngineKind.GoogleCloud => false,
        _ => false,
    };

    public static bool IsOnDevice(this EngineKind kind) => kind == EngineKind.OnDevice;

    public static string ToWireId(this EngineKind kind) => kind switch
    {
        EngineKind.OnDevice => "onDevice",
        EngineKind.ChatGpt => "chatGPT",
        EngineKind.ApiKey => "apiKey",
        EngineKind.ClaudeCode => "claudeCode",
        EngineKind.GoogleCloud => "googleCloud",
        EngineKind.Gemini => "gemini",
        _ => "onDevice",
    };
}

[JsonConverter(typeof(JsonStringEnumConverter<LookupOrigin>))]
public enum LookupOrigin
{
    Hover,
    Selection,
    Input,
    Image,
}

[JsonConverter(typeof(JsonStringEnumConverter<ImageCaptureMode>))]
public enum ImageCaptureMode
{
    ImageTranslate,
    CaptureText,
}

[JsonConverter(typeof(JsonStringEnumConverter<ImageViewMode>))]
public enum ImageViewMode
{
    SideBySide,
    TranslatedImage,
    TextComparison,
    CaptureImage,
    CaptureTextView,
}

public sealed record SourceText(
    string Text,
    LookupOrigin Origin,
    (int Start, int Length)? FocusRange = null)
{
    public string? FocusWord =>
        FocusRange is { } range &&
        range.Start >= 0 &&
        range.Length >= 0 &&
        range.Start + range.Length <= Text.Length
            ? Text.Substring(range.Start, range.Length)
            : null;
}

public sealed record TranslationRequest(
    string Text,
    string? SourceLanguage = null,
    string TargetLanguage = "zh-Hans",
    bool IsTermLookup = false)
{
    [JsonIgnore]
    public TargetLanguageRule.Analysis? Analysis { get; init; }

    // WHY: Optional enclosing sentence lets word lookup resolve contextual part-of-speech (e.g. noun used as verb).
    [JsonIgnore]
    public string? ContextSentence { get; init; }

    [JsonIgnore]
    public bool IsWriting { get; init; }

    public static bool IsSingleTermText(string? text)
    {
        if (string.IsNullOrWhiteSpace(text))
        {
            return false;
        }

        var trimmed = text.Trim();
        if (trimmed.Length == 0 ||
            Encoding.UTF8.GetByteCount(trimmed) > 64 ||
            trimmed.Contains('\n') ||
            trimmed.Contains('\r'))
        {
            return false;
        }

        var last = trimmed[^1];
        if (last is '.' or '?' or '!' or ';' or ':' or '。' or '？' or '！' or '；' or '：')
        {
            return false;
        }

        var hanCount = 0;
        foreach (var rune in trimmed.EnumerateRunes())
        {
            if (TargetLanguageRule.IsHan(rune.Value))
            {
                hanCount++;
            }
        }

        if (hanCount > 0)
        {
            return hanCount <= 6 && !trimmed.Any(char.IsWhiteSpace);
        }

        var spaceCount = 0;
        var prevSpace = false;
        foreach (var ch in trimmed)
        {
            if (char.IsWhiteSpace(ch))
            {
                if (!prevSpace)
                {
                    spaceCount++;
                    prevSpace = true;
                }
            }
            else
            {
                prevSpace = false;
            }
        }

        return spaceCount <= 2;
    }

    public TranslationRequest WithText(string newText)
    {
        if (Encoding.UTF8.GetBytes(Text).AsSpan().SequenceEqual(Encoding.UTF8.GetBytes(newText)))
        {
            return this with { Text = newText };
        }

        return this with
        {
            Text = newText,
            IsTermLookup = false,
            Analysis = null,
            ContextSentence = null,
        };
    }
}

[JsonConverter(typeof(JsonStringEnumConverter<EngineErrorKind>))]
public enum EngineErrorKind
{
    NotConfigured,
    LanguagePackMissing,
    UnsupportedLanguage,
    Unauthorized,
    RateLimited,
    BillingRequired,
    AccessDenied,
    ContentBlocked,
    Incomplete,
    Network,
    InvalidResponse,
    Timeout,
}

public sealed class EngineException : Exception
{
    public EngineErrorKind Kind { get; }
    public string? MissingSourceLanguage { get; init; }
    public string? MissingTargetLanguage { get; init; }

    public EngineException(EngineErrorKind kind, string message)
        : base(message)
    {
        Kind = kind;
    }

    public EngineException(EngineErrorKind kind, string message, Exception? innerException)
        : base(message, innerException)
    {
        Kind = kind;
    }

    public static EngineException LanguagePackMissing(string source, string target, string? message = null) =>
        new(EngineErrorKind.LanguagePackMissing, message ?? $"Language pack missing for {source} -> {target}.")
        {
            MissingSourceLanguage = source,
            MissingTargetLanguage = target,
        };
}

public sealed record TranslationAnswer
{
    public const int WordLimit = 96;

    public string Text { get; init; }
    public IReadOnlyDictionary<(int Start, int Length), (int Start, int Length)>? Alignment { get; init; }

    public TranslationAnswer(
        string Text,
        IReadOnlyDictionary<(int Start, int Length), (int Start, int Length)>? Alignment = null)
    {
        this.Text = Text;
        if (Alignment is null)
        {
            this.Alignment = null;
        }
        else if (Alignment.Count <= WordLimit)
        {
            this.Alignment = Alignment;
        }
        else
        {
            var capped = new Dictionary<(int Start, int Length), (int Start, int Length)>(WordLimit);
            foreach (var entry in Alignment.OrderBy(e => e.Key.Start).ThenBy(e => e.Key.Length).Take(WordLimit))
            {
                capped[entry.Key] = entry.Value;
            }
            this.Alignment = capped;
        }
    }

    public void Deconstruct(
        out string Text,
        out IReadOnlyDictionary<(int Start, int Length), (int Start, int Length)>? Alignment)
    {
        Text = this.Text;
        Alignment = this.Alignment;
    }
}

public abstract record TranslationEvent
{
    private TranslationEvent() { }

    public sealed record Started(EngineKind Engine) : TranslationEvent;
    public sealed record Piece(string Text) : TranslationEvent;
    public sealed record WordAlignment(IReadOnlyDictionary<(int Start, int Length), (int Start, int Length)> Map) : TranslationEvent;
    public sealed record FellBack(EngineKind From, EngineKind To, EngineErrorKind Reason, string Message) : TranslationEvent;
}

public sealed record ParagraphAnswer(int Index, string Text);

public sealed record ImagePayload(
    byte[] Bytes,
    string MimeType,
    int PixelWidth,
    int PixelHeight);

public sealed record ImageParagraphInput(
    int Index,
    string OcrText,
    ScreenRect Bounds,
    string TargetLanguage,
    bool IsSourceCorrected = false);

public sealed record ImageParagraphTranslation(
    int Index,
    string? CorrectedSourceText,
    string TranslatedText);

public interface ITranslationEngine
{
    EngineKind Kind { get; }
    string DisplayName { get; }
    bool IsConfigured { get; }
    IAsyncEnumerable<string> TranslateAsync(TranslationRequest request, CancellationToken ct = default);
}

public interface IWordAligningEngine : ITranslationEngine
{
    Task<TranslationAnswer> TranslateWithAlignmentAsync(TranslationRequest request, CancellationToken ct = default);
}

public interface IParagraphBatchEngine : ITranslationEngine
{
    IAsyncEnumerable<ParagraphAnswer> TranslateBatchAsync(
        IReadOnlyList<TranslationRequest> requests,
        CancellationToken ct = default);
}

public interface IImageTranslationEngine : ITranslationEngine
{
    bool SupportsImageInput { get; }
    Task<IReadOnlyList<ImageParagraphTranslation>> TranslateImageParagraphsAsync(
        ImagePayload image,
        IReadOnlyList<ImageParagraphInput> paragraphs,
        CancellationToken ct = default);

    async IAsyncEnumerable<ImageParagraphTranslation> StreamImageParagraphsAsync(
        ImagePayload image,
        IReadOnlyList<ImageParagraphInput> paragraphs,
        [System.Runtime.CompilerServices.EnumeratorCancellation] CancellationToken ct = default)
    {
        var results = await TranslateImageParagraphsAsync(image, paragraphs, ct).ConfigureAwait(false);
        foreach (var item in results)
        {
            yield return item;
        }
    }
}

public sealed record EngineStatus(bool IsReady, string? SetupMessage = null)
{
    public static readonly EngineStatus Ready = new(true);
    public static EngineStatus NeedsSetup(string message) => new(false, message);
}

public interface IEngineProvider
{
    ITranslationEngine GetEngine(EngineKind kind, EngineSettings settings);
    Task<EngineStatus> GetStatusAsync(EngineKind kind, EngineSettings settings, CancellationToken ct = default);
    ISpeechPackManager? SpeechPackManager => null;
    ISpeechSynthesizer? GetLocalSpeechEngine() => null;
    ISpeechSynthesizer? GetCloudSpeechEngine(SpeechCloudProvider provider, EngineSettings settings) => null;
    bool IsCloudSpeechReady(SpeechCloudProvider provider, EngineSettings settings) => false;
}

public interface IChatGptAccount
{
    Task<bool> IsSignedInAsync(CancellationToken ct = default);
    Task SignInAsync(CancellationToken ct = default);
    Task SignOutAsync(CancellationToken ct = default);
}

// WHY: Keep all secret values out of Settings.
public interface ISecretStore
{
    string? GetSecret(string key);
    void SetSecret(string key, string value);
    void DeleteSecret(string key);
}

public static class SecretKeys
{
    public const string ChatGptOAuth = "chatGPTTokens";
    public const string ApiKey = "apiKey";
    public const string GoogleCloudKey = "googleCloudKey";
    public const string GeminiKey = "geminiKey";

    public static readonly IReadOnlyList<string> All =
    [
        ChatGptOAuth,
        ApiKey,
        GoogleCloudKey,
        GeminiKey,
    ];

    // WHY: A pasted key can have a trailing newline, but must fit in a single HTTP header with printable ASCII.
    public static bool IsValidGeminiKey(string? input)
    {
        if (string.IsNullOrEmpty(input))
        {
            return false;
        }

        var trimmed = input.Trim();
        if (trimmed.Length == 0)
        {
            return false;
        }

        var byteCount = Encoding.UTF8.GetByteCount(trimmed);
        if (byteCount is 0 or > 512)
        {
            return false;
        }

        foreach (var ch in trimmed)
        {
            if (ch is < (char)33 or > (char)126)
            {
                return false;
            }
        }

        return true;
    }
}

public enum LayoutBlockKind
{
    Auto,
    Prose,
    UiLabel,
    Button,
    Heading,
    ListItem,
    Metadata,
    Code,
    Literal,
}

public sealed record OcrWordBox(
    string Text,
    double X,
    double Y,
    double Width,
    double Height,
    float Confidence = 1f)
{
    public ScreenRect Bounds => new(X, Y, Width, Height);
}

public sealed record OcrParagraph(
    string Id,
    string Text,
    double X,
    double Y,
    double Width,
    double Height,
    IReadOnlyList<OcrWordBox> Words,
    IReadOnlyList<RecognizedLine>? Lines = null,
    LayoutBlockKind BlockKind = LayoutBlockKind.Auto)
{
    public ScreenRect Bounds => new(X, Y, Width, Height);

    public IReadOnlyList<RecognizedLine> EffectiveLines =>
        Lines is { Count: > 0 }
            ? Lines
            : [new RecognizedLine(Text, Bounds)];
}

internal sealed class EngineKindJsonConverter : JsonConverter<EngineKind>
{
    public override EngineKind Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType == JsonTokenType.Number && reader.TryGetInt32(out var num) && Enum.IsDefined(typeof(EngineKind), num))
        {
            return (EngineKind)num;
        }

        var raw = reader.GetString()?.Trim();
        return Parse(raw);
    }

    public static EngineKind Parse(string? raw) => raw?.ToLowerInvariant() switch
    {
        "ondevice" or "on-device" or "on_device" or "apple" or "offline" or "local" => EngineKind.OnDevice,
        "chatgpt" or "chat-gpt" or "chat_gpt" => EngineKind.ChatGpt,
        "apikey" or "api-key" or "api_key" => EngineKind.ApiKey,
        "claudecode" or "claude-code" or "claude_code" => EngineKind.ClaudeCode,
        "googlecloud" or "google-cloud" or "google_cloud" => EngineKind.GoogleCloud,
        "gemini" => EngineKind.Gemini,
        _ => throw new JsonException($"Unknown EngineKind '{raw}'."),
    };

    public override void Write(Utf8JsonWriter writer, EngineKind value, JsonSerializerOptions options) =>
        writer.WriteStringValue(value.ToWireId());
}

internal sealed class ColorThemeIdJsonConverter : JsonConverter<ColorThemeId>
{
    public override ColorThemeId Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        var raw = reader.GetString()?.Trim();
        return raw?.ToLowerInvariant() switch
        {
            "blue" or "sky" or "skyblue" or "sky-blue" or "pacific-azure" or "arc-blue" or
            "teal" or "indigo" or "ink" or "optical-jade" or "mineral-teal" or "ceramic-slate" => ColorThemeId.Blue,
            "green" or "arc-emerald" => ColorThemeId.Green,
            "neutral" or "charcoal" or "arc-neutral" or "arc-charcoal" => ColorThemeId.Neutral,
            _ => ColorThemeId.Amber,
        };
    }

    public override void Write(Utf8JsonWriter writer, ColorThemeId value, JsonSerializerOptions options) =>
        writer.WriteStringValue(value switch
        {
            ColorThemeId.Blue => "blue",
            ColorThemeId.Green => "green",
            ColorThemeId.Neutral => "neutral",
            _ => "amber",
        });
}

internal sealed class InterfaceLanguageModeJsonConverter : JsonConverter<InterfaceLanguageMode>
{
    public override InterfaceLanguageMode Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        var raw = reader.GetString()?.Trim();
        return raw?.ToLowerInvariant() switch
        {
            "en" or "english" => InterfaceLanguageMode.English,
            "zh-hans" or "zh" or "zh-cn" or "simplifiedchinese" or "chinese" => InterfaceLanguageMode.SimplifiedChinese,
            _ => InterfaceLanguageMode.System,
        };
    }

    public override void Write(Utf8JsonWriter writer, InterfaceLanguageMode value, JsonSerializerOptions options) =>
        writer.WriteStringValue(value switch
        {
            InterfaceLanguageMode.English => "en",
            InterfaceLanguageMode.SimplifiedChinese => "zh-Hans",
            _ => "system",
        });
}
