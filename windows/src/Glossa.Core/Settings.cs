using System.Diagnostics.CodeAnalysis;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Glossa.Core;

[JsonConverter(typeof(LogicalKeyChordJsonConverter))]
public sealed record LogicalKeyChord
{
    private static readonly HashSet<string> NonCharacterNamedKeys = new(StringComparer.OrdinalIgnoreCase)
    {
        "Escape", "Esc", "Tab", "Enter", "Return", "Backspace", "Back",
        "Insert", "Ins", "Delete", "Del", "Home", "End", "PageUp", "PgUp", "Prior", "PageDown", "PgDn", "Next",
        "Up", "Down", "Left", "Right", "ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight",
        "CapsLock", "NumLock", "ScrollLock", "PrintScreen", "PrtSc", "Snapshot", "Pause", "Break",
        "Apps", "ContextMenu", "LWin", "RWin", "Shift", "Ctrl", "Control", "Alt", "Menu",
    };

    public string Key { get; init; }
    public bool Shift { get; init; }
    public bool Ctrl { get; init; }
    public bool Alt { get; init; }
    public bool Win { get; init; }

    public LogicalKeyChord(string Key, bool Shift = false, bool Ctrl = false, bool Alt = false, bool Win = false)
    {
        this.Key = NormalizeKeyName(Key);
        this.Shift = Shift;
        this.Ctrl = Ctrl;
        this.Alt = Alt;
        this.Win = Win;
    }

    public void Deconstruct(out string Key, out bool Shift, out bool Ctrl, out bool Alt, out bool Win)
    {
        Key = this.Key;
        Shift = this.Shift;
        Ctrl = this.Ctrl;
        Alt = this.Alt;
        Win = this.Win;
    }

    public static readonly LogicalKeyChord F4 = new("F4");
    public static readonly LogicalKeyChord ShiftF4 = new("F4", Shift: true);
    public static readonly LogicalKeyChord F5 = new("F5");
    public static readonly LogicalKeyChord ShiftF5 = new("F5", Shift: true);
    public static readonly LogicalKeyChord AltF5 = new("F5", Alt: true);
    public static readonly LogicalKeyChord F6 = new("F6");
    public static readonly LogicalKeyChord ShiftF6 = new("F6", Shift: true);
    public static readonly LogicalKeyChord F7 = new("F7");
    public static readonly LogicalKeyChord F8 = new("F8");
    public static readonly LogicalKeyChord PlainT = new("T");
    public static readonly LogicalKeyChord AltT = new("T", Alt: true);
    public static readonly LogicalKeyChord AltShiftT = new("T", Shift: true, Alt: true);

    [JsonIgnore]
    public bool HasModifiers => Shift || Ctrl || Alt || Win;

    [JsonIgnore]
    public bool IsFunctionKey =>
        Key.Length is 2 or 3 &&
        (Key[0] == 'F' || Key[0] == 'f') &&
        int.TryParse(Key.AsSpan(1), out var number) &&
        number is >= 1 and <= 24;

    [JsonIgnore]
    public bool IsPlainCharacterKey =>
        !HasModifiers &&
        !string.IsNullOrEmpty(Key) &&
        !IsFunctionKey &&
        !NonCharacterNamedKeys.Contains(Key);

    [JsonIgnore]
    public bool TypesCharacter => IsPlainCharacterKey;

    public static implicit operator LogicalKeyChord(string chord) => Parse(chord);

    public static LogicalKeyChord Parse(string text)
    {
        if (!TryParse(text, out var chord))
        {
            throw new FormatException($"Invalid key chord '{text}'.");
        }

        return chord;
    }

    public static bool TryParse(string? text, [NotNullWhen(true)] out LogicalKeyChord? chord)
    {
        chord = null;
        if (string.IsNullOrWhiteSpace(text))
        {
            return false;
        }

        var raw = text.Trim();
        bool shift = false, ctrl = false, alt = false, win = false;

        // WHY: Shared shortcuts can contain compact macOS modifier symbols.
        var index = 0;
        while (index < raw.Length)
        {
            switch (raw[index])
            {
                case '⇧':
                    shift = true;
                    index++;
                    continue;
                case '⌃':
                    ctrl = true;
                    index++;
                    continue;
                case '⌥':
                    alt = true;
                    index++;
                    continue;
                case '⌘':
                    win = true;
                    index++;
                    continue;
            }
            break;
        }

        raw = raw[index..].Trim();
        if (raw.Length == 0)
        {
            return false;
        }

        if (raw == "+")
        {
            chord = new LogicalKeyChord("+", shift, ctrl, alt, win);
            return true;
        }

        // WHY: A trailing plus can be the key itself, as in Ctrl++.
        string? trailingPlusKey = null;
        if (raw.EndsWith("++", StringComparison.Ordinal))
        {
            trailingPlusKey = "+";
            raw = raw[..^2];
        }

        var parts = raw.Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        string? mainKey = trailingPlusKey;

        for (var i = 0; i < parts.Length; i++)
        {
            var token = parts[i];
            var isLast = i == parts.Length - 1 && trailingPlusKey is null;
            if (!isLast && TryApplyModifier(token, ref shift, ref ctrl, ref alt, ref win))
            {
                continue;
            }

            if (trailingPlusKey is not null && TryApplyModifier(token, ref shift, ref ctrl, ref alt, ref win))
            {
                continue;
            }

            if (mainKey is not null)
            {
                return false;
            }

            if (IsModifierOnlyToken(token))
            {
                return false;
            }

            mainKey = token;
        }

        if (string.IsNullOrWhiteSpace(mainKey))
        {
            return false;
        }

        chord = new LogicalKeyChord(mainKey, shift, ctrl, alt, win);
        return true;
    }

    private static bool TryApplyModifier(string token, ref bool shift, ref bool ctrl, ref bool alt, ref bool win)
    {
        switch (token.ToLowerInvariant())
        {
            case "shift" or "shft":
                shift = true;
                return true;
            case "ctrl" or "control" or "ctl":
                ctrl = true;
                return true;
            case "alt" or "option" or "opt":
                alt = true;
                return true;
            case "win" or "windows" or "meta" or "cmd" or "command" or "super":
                win = true;
                return true;
            default:
                return false;
        }
    }

    private static bool IsModifierOnlyToken(string token) =>
        token.ToLowerInvariant() is "shift" or "shft" or "ctrl" or "control" or "ctl"
            or "alt" or "option" or "opt" or "win" or "windows" or "meta" or "cmd" or "command" or "super";

    public static string NormalizeKeyName(string key)
    {
        if (string.IsNullOrWhiteSpace(key))
        {
            return string.Empty;
        }

        var trimmed = key.Trim();
        if (trimmed.Length == 1)
        {
            return char.IsAsciiLetter(trimmed[0]) ? char.ToUpperInvariant(trimmed[0]).ToString() : trimmed;
        }

        // WHY: WPF reports the top-row digit keys as D0 through D9.
        if (trimmed.Length == 2 && (trimmed[0] == 'D' || trimmed[0] == 'd') && char.IsAsciiDigit(trimmed[1]))
        {
            return trimmed[1].ToString();
        }

        if ((trimmed[0] == 'F' || trimmed[0] == 'f') &&
            int.TryParse(trimmed.AsSpan(1), out var fn) &&
            fn is >= 1 and <= 24)
        {
            return $"F{fn}";
        }

        return trimmed.ToLowerInvariant() switch
        {
            "esc" or "escape" => "Escape",
            "space" or "spacebar" => "Space",
            "return" or "enter" => "Enter",
            "del" or "delete" => "Delete",
            "ins" or "insert" => "Insert",
            "bksp" or "back" or "backspace" => "Backspace",
            "tab" => "Tab",
            "pgup" or "pageup" or "prior" => "PageUp",
            "pgdn" or "pagedown" or "next" => "PageDown",
            "home" => "Home",
            "end" => "End",
            "up" or "arrowup" => "Up",
            "down" or "arrowdown" => "Down",
            "left" or "arrowleft" => "Left",
            "right" or "arrowright" => "Right",
            "oemplus" or "plus" => "=",
            "oemminus" or "minus" => "-",
            "oemcomma" or "comma" => ",",
            "oemperiod" or "period" => ".",
            "oemquestion" or "slash" => "/",
            "oem1" or "oemsemicolon" or "semicolon" => ";",
            "oem3" or "oemtilde" or "backquote" or "grave" => "`",
            "oem4" or "oemopenbrackets" => "[",
            "oem5" or "oempipe" or "backslash" => "\\",
            "oem6" or "oemclosebrackets" => "]",
            "oem7" or "oemquotes" or "quote" => "'",
            _ => trimmed,
        };
    }

    internal static LogicalKeyChord? FromLegacyMacKeyCode(ushort keyCode, ulong modifiers)
    {
        var key = keyCode switch
        {
            0x11 => "T",
            0x7A => "F1",
            0x78 => "F2",
            0x63 => "F3",
            0x76 => "F4",
            0x60 => "F5",
            0x61 => "F6",
            0x62 => "F7",
            0x64 => "F8",
            0x65 => "F9",
            0x6D => "F10",
            0x67 => "F11",
            0x6F => "F12",
            0x69 => "F13",
            0x6B => "F14",
            0x71 => "F15",
            0x6A => "F16",
            0x40 => "F17",
            0x4F => "F18",
            0x50 => "F19",
            0x5A => "F20",
            _ => null,
        };

        if (key is null)
        {
            return null;
        }

        var shift = (modifiers & 0x0002_0000UL) != 0;
        var ctrl = (modifiers & 0x0004_0000UL) != 0;
        var alt = (modifiers & 0x0008_0000UL) != 0;
        var win = (modifiers & 0x0010_0000UL) != 0;
        return new LogicalKeyChord(key, shift, ctrl, alt, win);
    }

    public string ToCanonicalString()
    {
        var parts = new List<string>(5);
        if (Ctrl) parts.Add("Ctrl");
        if (Alt) parts.Add("Alt");
        if (Shift) parts.Add("Shift");
        if (Win) parts.Add("Win");
        parts.Add(Key);
        return string.Join("+", parts);
    }

    public override string ToString() => ToCanonicalString();
}

[JsonConverter(typeof(TriggerKeysJsonConverter))]
public sealed record TriggerKeys
{
    private TriggerKeys? _undoSnapshot;

    public LogicalKeyChord? Primary { get; set; } = LogicalKeyChord.F4;
    public LogicalKeyChord? Anywhere { get; set; }
    public LogicalKeyChord? Input { get; set; } = LogicalKeyChord.ShiftF4;
    public LogicalKeyChord? Replace { get; set; } = LogicalKeyChord.F8;
    public LogicalKeyChord? Image { get; set; } = LogicalKeyChord.F6;
    public LogicalKeyChord? SelectText { get; set; } = LogicalKeyChord.ShiftF6;
    public LogicalKeyChord? Reopen { get; set; } = LogicalKeyChord.F7;

    public static TriggerKeys Default => new();

    public static TriggerKeys Unassigned => new()
    {
        Primary = null,
        Anywhere = null,
        Input = null,
        Replace = null,
        Image = null,
        SelectText = null,
        Reopen = null,
    };

    [JsonIgnore]
    public bool IsEmpty =>
        Primary is null &&
        Anywhere is null &&
        Input is null &&
        Replace is null &&
        Image is null &&
        SelectText is null &&
        Reopen is null;

    [JsonIgnore]
    public IReadOnlyList<LogicalKeyChord> Assigned
    {
        get
        {
            var list = new List<LogicalKeyChord>(7);
            if (Primary is not null) list.Add(Primary);
            if (Anywhere is not null) list.Add(Anywhere);
            if (Input is not null) list.Add(Input);
            if (Replace is not null) list.Add(Replace);
            if (Image is not null) list.Add(Image);
            if (SelectText is not null) list.Add(SelectText);
            if (Reopen is not null) list.Add(Reopen);
            return list;
        }
    }

    [JsonIgnore]
    public bool CanUndoClear => IsEmpty && _undoSnapshot is not null;

    public TriggerKeys EffectiveListeningKeys(bool keepsLastCapture) =>
        keepsLastCapture ? Copy() : Copy() with { Reopen = null };

    public TriggerKeys ClearAll()
    {
        if (IsEmpty)
        {
            return this;
        }

        var snapshot = Copy();
        snapshot._undoSnapshot = null;
        var cleared = Unassigned;
        cleared._undoSnapshot = snapshot;
        return cleared;
    }

    public TriggerKeys UndoClear()
    {
        if (_undoSnapshot is { } previous)
        {
            return previous.Copy();
        }

        return Copy();
    }

    public static TriggerKeys RestoreDefaults() => new();

    public TriggerKeys Copy() => new()
    {
        Primary = Primary,
        Anywhere = Anywhere,
        Input = Input,
        Replace = Replace,
        Image = Image,
        SelectText = SelectText,
        Reopen = Reopen,
        _undoSnapshot = _undoSnapshot,
    };

    public bool Equals(TriggerKeys? other) =>
        other is not null &&
        Primary == other.Primary &&
        Anywhere == other.Anywhere &&
        Input == other.Input &&
        Replace == other.Replace &&
        Image == other.Image &&
        SelectText == other.SelectText &&
        Reopen == other.Reopen;

    public override int GetHashCode() =>
        HashCode.Combine(Primary, Anywhere, Input, Replace, Image, SelectText, Reopen);
}

// WHY: Only non-secret values belong in these settings.
public sealed record ApiKeyEngineSettings
{
    [JsonPropertyName("baseURL")]
    public string BaseUrl { get; set; } = string.Empty;

    [JsonPropertyName("model")]
    public string Model { get; set; } = string.Empty;
}

public sealed record EngineSettings
{
    [JsonPropertyName("preferred")]
    public EngineKind Preferred { get; set; } = EngineKind.OnDevice;

    [JsonPropertyName("writing")]
    public EngineKind? Writing { get; set; }

    [JsonIgnore]
    public EngineKind EffectiveWritingEngine => Writing ?? Preferred;

    [JsonPropertyName("chatGPTModel")]
    public string ChatGptModel { get; set; } = string.Empty;

    [JsonPropertyName("apiKey")]
    public ApiKeyEngineSettings ApiKey { get; set; } = new();

    [JsonPropertyName("claudeCodeModel")]
    public string ClaudeCodeModel { get; set; } = "haiku";

    [JsonPropertyName("claudeCodePath")]
    public string ClaudeCodePath { get; set; } = string.Empty;

    [JsonPropertyName("geminiModel")]
    public string GeminiModel { get; set; } = string.Empty;

    public string GetModel(EngineKind kind) => kind switch
    {
        EngineKind.ChatGpt => ChatGptModel,
        EngineKind.Gemini => GeminiModel,
        EngineKind.ClaudeCode => ClaudeCodeModel,
        EngineKind.ApiKey => ApiKey.Model,
        _ => string.Empty,
    };

    public EngineSettings WithModel(EngineKind kind, string? model)
    {
        var normalized = model?.Trim() ?? string.Empty;
        return kind switch
        {
            EngineKind.ChatGpt => this with { ChatGptModel = normalized },
            EngineKind.Gemini => this with { GeminiModel = normalized },
            EngineKind.ClaudeCode => this with { ClaudeCodeModel = string.IsNullOrEmpty(normalized) ? Generated.EngineDefaults.DefaultClaudeCodeModel : normalized },
            EngineKind.ApiKey => this with { ApiKey = ApiKey with { Model = normalized } },
            _ => this,
        };
    }
}

public sealed record ScreenshotSettings
{
    [JsonPropertyName("defaultView")]
    public ImageViewMode DefaultView { get; set; } = ImageViewMode.SideBySide;

    [JsonPropertyName("copyCapturedImage")]
    public bool CopyCapturedImage { get; set; } = true;

    [JsonPropertyName("copyCapturedText")]
    public bool CopyCapturedText { get; set; } = false;

    [JsonPropertyName("keepLastCapture")]
    public bool KeepLastCapture { get; set; } = true;

    [JsonPropertyName("useVisionForAiEngines")]
    public bool UseVisionForAiEngines { get; set; } = true;
}

public sealed record PrivacySettings
{
    [JsonPropertyName("reuseTranslations")]
    public bool ReuseTranslations { get; set; } = true;
}

public sealed record SpeechSettings
{
    [JsonPropertyName("voices")]
    public Dictionary<string, string> Voices { get; set; } = new(StringComparer.OrdinalIgnoreCase);

    [JsonPropertyName("preferredPackId")]
    public string PreferredPackId { get; set; } = SpeechCatalog.DefaultPackId;

    [JsonPropertyName("cloudEnabled")]
    public bool CloudEnabled { get; set; } = false;

    [JsonPropertyName("cloudProvider")]
    public SpeechCloudProvider CloudProvider { get; set; } = SpeechCloudProvider.Gemini;

    [JsonPropertyName("cloudVoice")]
    public string CloudVoice { get; set; } = string.Empty;

    [JsonPropertyName("slowShadowing")]
    public bool SlowShadowing { get; set; } = false;

    [JsonIgnore]
    public double PlaybackSpeed => SlowShadowing ? Generated.EngineDefaults.SpeechSlowSpeed : Generated.EngineDefaults.SpeechDefaultSpeed;

    public bool Equals(SpeechSettings? other)
    {
        if (other is null) return false;
        if (ReferenceEquals(this, other)) return true;
        if (!string.Equals(PreferredPackId, other.PreferredPackId, StringComparison.OrdinalIgnoreCase) ||
            CloudEnabled != other.CloudEnabled ||
            CloudProvider != other.CloudProvider ||
            !string.Equals(CloudVoice, other.CloudVoice, StringComparison.Ordinal) ||
            SlowShadowing != other.SlowShadowing)
        {
            return false;
        }
        if (Voices.Count != other.Voices.Count) return false;
        foreach (var (key, value) in Voices)
        {
            if (!other.Voices.TryGetValue(key, out var otherVal) || !string.Equals(value, otherVal, StringComparison.Ordinal))
            {
                return false;
            }
        }
        return true;
    }

    public override int GetHashCode()
    {
        var hash = HashCode.Combine(
            PreferredPackId.ToLowerInvariant(),
            CloudEnabled,
            CloudProvider,
            CloudVoice,
            SlowShadowing);
        foreach (var (key, value) in Voices)
        {
            hash ^= HashCode.Combine(key.ToLowerInvariant(), value);
        }
        return hash;
    }
}

public sealed record Settings
{
    [JsonPropertyName("triggers")]
    public TriggerKeys Triggers { get; set; } = new();

    [JsonPropertyName("engines")]
    public EngineSettings Engines { get; set; } = new();

    [JsonPropertyName("screenshots")]
    public ScreenshotSettings Screenshots { get; set; } = new();

    [JsonPropertyName("privacy")]
    public PrivacySettings Privacy { get; set; } = new();

    [JsonPropertyName("theme")]
    public ColorThemeId Theme { get; set; } = ColorThemeId.Amber;

    [JsonPropertyName("interfaceLanguage")]
    public InterfaceLanguageMode InterfaceLanguage { get; set; } = InterfaceLanguageMode.System;

    [JsonPropertyName("speech")]
    public SpeechSettings Speech { get; set; } = new();

    [JsonPropertyName("recentTargets")]
    public List<string> RecentTargets { get; set; } = ["zh-Hans", "en"];

    [JsonPropertyName("hasShownOnboarding")]
    public bool HasShownOnboarding { get; set; }

    [JsonPropertyName("launchAtLogin")]
    public bool LaunchAtLogin { get; set; }

    [JsonPropertyName("automaticUpdates")]
    public bool AutomaticUpdates { get; set; } = true;

    [JsonPropertyName("showRightClickTranslate")]
    public bool ShowRightClickTranslate { get; set; }

    private int _imageTextSize = ReadingSize.DefaultPercent;
    private int _popoverTextSize = ReadingSize.DefaultPercent;

    [JsonPropertyName("imageTextSize")]
    public int ImageTextSize
    {
        get => _imageTextSize;
        set => _imageTextSize = ReadingSize.NormalizePercent(value);
    }

    [JsonPropertyName("popoverTextSize")]
    public int PopoverTextSize
    {
        get => _popoverTextSize;
        set => _popoverTextSize = ReadingSize.NormalizePercent(value);
    }

    public static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        PropertyNameCaseInsensitive = true,
        WriteIndented = true,
    };

    public string ToJson() => JsonSerializer.Serialize(this, JsonOptions);

    public static Settings FromJson(string json) =>
        JsonSerializer.Deserialize<Settings>(json, JsonOptions) ?? new Settings();

    public bool Equals(Settings? other) =>
        other is not null &&
        Triggers == other.Triggers &&
        Engines == other.Engines &&
        Screenshots == other.Screenshots &&
        Privacy == other.Privacy &&
        Theme == other.Theme &&
        InterfaceLanguage == other.InterfaceLanguage &&
        Speech == other.Speech &&
        HasShownOnboarding == other.HasShownOnboarding &&
        LaunchAtLogin == other.LaunchAtLogin &&
        AutomaticUpdates == other.AutomaticUpdates &&
        ShowRightClickTranslate == other.ShowRightClickTranslate &&
        ReadingSize.NormalizePercent(ImageTextSize) == ReadingSize.NormalizePercent(other.ImageTextSize) &&
        ReadingSize.NormalizePercent(PopoverTextSize) == ReadingSize.NormalizePercent(other.PopoverTextSize) &&
        RecentTargets.SequenceEqual(other.RecentTargets, StringComparer.Ordinal);

    public override int GetHashCode()
    {
        var hc = new HashCode();
        hc.Add(Triggers);
        hc.Add(Engines);
        hc.Add(Screenshots);
        hc.Add(Privacy);
        hc.Add(Theme);
        hc.Add(InterfaceLanguage);
        hc.Add(Speech);
        hc.Add(ImageTextSize);
        hc.Add(PopoverTextSize);
        hc.Add(RecentTargets.Count);
        return hc.ToHashCode();
    }
}

internal sealed class LogicalKeyChordJsonConverter : JsonConverter<LogicalKeyChord>
{
    public override LogicalKeyChord? Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType == JsonTokenType.Null)
        {
            return null;
        }

        if (reader.TokenType == JsonTokenType.String)
        {
            var str = reader.GetString();
            if (string.IsNullOrWhiteSpace(str))
            {
                return null;
            }
            return LogicalKeyChord.Parse(str);
        }

        if (reader.TokenType == JsonTokenType.StartObject)
        {
            using var doc = JsonDocument.ParseValue(ref reader);
            return ReadElement(doc.RootElement);
        }

        throw new JsonException($"Unexpected token {reader.TokenType} when reading LogicalKeyChord.");
    }

    internal static LogicalKeyChord? ReadElement(JsonElement element)
    {
        switch (element.ValueKind)
        {
            case JsonValueKind.Null:
            case JsonValueKind.Undefined:
                return null;
            case JsonValueKind.String:
                var s = element.GetString();
                return string.IsNullOrWhiteSpace(s) ? null : LogicalKeyChord.Parse(s);
            case JsonValueKind.Object:
            {
                if (TryGetProp(element, "key", out var keyProp) && keyProp.ValueKind == JsonValueKind.String)
                {
                    var key = keyProp.GetString();
                    if (string.IsNullOrWhiteSpace(key))
                    {
                        return null;
                    }
                    var shift = GetBool(element, "shift");
                    var ctrl = GetBool(element, "ctrl") || GetBool(element, "control");
                    var alt = GetBool(element, "alt") || GetBool(element, "option");
                    var win = GetBool(element, "win") || GetBool(element, "command") || GetBool(element, "meta");
                    return new LogicalKeyChord(key, shift, ctrl, alt, win);
                }

                if (TryGetProp(element, "keyCode", out var codeProp) && codeProp.TryGetUInt16(out var keyCode))
                {
                    ulong mods = 0;
                    if (TryGetProp(element, "modifiers", out var modProp))
                    {
                        if (modProp.ValueKind == JsonValueKind.Number && modProp.TryGetUInt64(out var rawMods))
                        {
                            mods = rawMods;
                        }
                        else if (modProp.ValueKind == JsonValueKind.Object &&
                                 TryGetProp(modProp, "rawValue", out var rawVal) &&
                                 rawVal.TryGetUInt64(out var nestedMods))
                        {
                            mods = nestedMods;
                        }
                    }
                    return LogicalKeyChord.FromLegacyMacKeyCode(keyCode, mods);
                }

                return null;
            }
            default:
                throw new JsonException($"Unsupported JSON value kind {element.ValueKind} for LogicalKeyChord.");
        }
    }

    private static bool GetBool(JsonElement obj, string name) =>
        TryGetProp(obj, name, out var prop) && prop.ValueKind is JsonValueKind.True or JsonValueKind.False && prop.GetBoolean();

    internal static bool TryGetProp(JsonElement obj, string name, out JsonElement value)
    {
        foreach (var prop in obj.EnumerateObject())
        {
            if (string.Equals(prop.Name, name, StringComparison.OrdinalIgnoreCase))
            {
                value = prop.Value;
                return true;
            }
        }
        value = default;
        return false;
    }

    public override void Write(Utf8JsonWriter writer, LogicalKeyChord value, JsonSerializerOptions options) =>
        writer.WriteStringValue(value.ToCanonicalString());
}

internal sealed class TriggerKeysJsonConverter : JsonConverter<TriggerKeys>
{
    // WHY: Only builds that default to F4 write this, so a saved F5 beside it was picked by hand.
    private const string DefaultsToF4 = "defaultsToF4";

    public override TriggerKeys Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType == JsonTokenType.Null)
        {
            return TriggerKeys.Unassigned;
        }

        using var doc = JsonDocument.ParseValue(ref reader);
        var root = doc.RootElement;
        if (root.ValueKind != JsonValueKind.Object)
        {
            throw new JsonException("Expected JSON object for TriggerKeys.");
        }

        var primary = TryReadChord(root, "primary", out var p) ? p : null;
        var anywhere = TryReadChord(root, "anywhere", out var a) ? a : null;
        var image = TryReadChord(root, "image", out var img) ? img : null;

        // WHY: Missing keys predate the binding. An explicit null disables it.
        var hadShortcuts = primary is not null || anywhere is not null || image is not null;

        var hasReopen = TryReadChord(root, "reopen", out var reopenValue);
        var reopen = hasReopen ? reopenValue : (hadShortcuts ? LogicalKeyChord.F7 : null);
        if (reopen is not null && (reopen == primary || reopen == anywhere || reopen == image))
        {
            reopen = null;
        }

        // WHY: New defaults must respect disabled keys and custom bindings.
        var hasSelectText = TryReadChord(root, "selectText", out var selectValue) ||
                            TryReadChord(root, "select_text", out selectValue);
        var selectText = hasSelectText ? selectValue : (image == LogicalKeyChord.F6 ? LogicalKeyChord.ShiftF6 : null);
        if (selectText is not null &&
            (selectText == primary || selectText == anywhere || selectText == image || selectText == reopen))
        {
            selectText = null;
        }

        var hasInput = TryReadChord(root, "input", out var inputValue);
        var input = hasInput ? inputValue : (primary == LogicalKeyChord.F5 ? LogicalKeyChord.ShiftF5 : null);
        if (input is not null &&
            (input == primary || input == anywhere || input == image || input == reopen || input == selectText))
        {
            input = null;
        }

        var hasReplace = TryReadChord(root, "replace", out var replaceValue);
        var replace = hasReplace ? replaceValue : (primary == LogicalKeyChord.F5 ? LogicalKeyChord.F8 : null);
        if (replace is not null &&
            (replace == primary || replace == anywhere || replace == image || replace == reopen || replace == selectText || replace == input))
        {
            replace = null;
        }

        var keys = new TriggerKeys
        {
            Primary = primary,
            Anywhere = anywhere,
            Input = input,
            Replace = replace,
            Image = image,
            SelectText = selectText,
            Reopen = reopen,
        };
        if (!LogicalKeyChordJsonConverter.TryGetProp(root, DefaultsToF4, out _))
        {
            var assigned = keys.Assigned;
            if (primary == LogicalKeyChord.F5 && !assigned.Contains(LogicalKeyChord.F4)) keys.Primary = LogicalKeyChord.F4;
            if (input == LogicalKeyChord.ShiftF5 && !assigned.Contains(LogicalKeyChord.ShiftF4)) keys.Input = LogicalKeyChord.ShiftF4;
        }

        return keys;
    }

    private static bool TryReadChord(JsonElement root, string name, out LogicalKeyChord? chord)
    {
        if (LogicalKeyChordJsonConverter.TryGetProp(root, name, out var prop))
        {
            chord = LogicalKeyChordJsonConverter.ReadElement(prop);
            return true;
        }

        chord = null;
        return false;
    }

    public override void Write(Utf8JsonWriter writer, TriggerKeys value, JsonSerializerOptions options)
    {
        writer.WriteStartObject();
        WriteChord(writer, "primary", value.Primary);
        WriteChord(writer, "anywhere", value.Anywhere);
        WriteChord(writer, "input", value.Input);
        WriteChord(writer, "replace", value.Replace);
        WriteChord(writer, "image", value.Image);
        WriteChord(writer, "reopen", value.Reopen);
        WriteChord(writer, "selectText", value.SelectText);
        writer.WriteBoolean(DefaultsToF4, true);
        writer.WriteEndObject();
    }

    private static void WriteChord(Utf8JsonWriter writer, string name, LogicalKeyChord? chord)
    {
        if (chord is null)
        {
            writer.WriteNull(name);
        }
        else
        {
            writer.WriteString(name, chord.ToCanonicalString());
        }
    }
}
