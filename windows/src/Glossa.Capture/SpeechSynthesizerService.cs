using System.Globalization;
using System.Runtime.CompilerServices;
using System.Speech.Synthesis;
using System.Text.RegularExpressions;
using Glossa.Core;
using Microsoft.Win32;

namespace Glossa.Capture;

public enum SpeechSide
{
    Original,
    Translation,
    Preview,
}

public enum SpeechPlaybackState
{
    Idle,
    Preparing,
    Speaking,
    Unavailable,
    Failed,
}

public sealed record SpeechVoiceInfo(
    string Id,
    string Name,
    string CultureName,
    string NormalizedLanguageId,
    bool IsDirectlySelectableInSapi = true);

public interface ISpeechService : IDisposable
{
    bool IsSpeaking { get; }
    event Action? StateChanged;

    IReadOnlyList<SpeechVoiceInfo> GetInstalledVoices(string? languageId = null);
    SpeechVoiceInfo? ResolveVoice(string languageId, IReadOnlyDictionary<string, string>? preferences = null);
    SpeechPlaybackState GetState(object owner, SpeechSide side);
    Task WarmUpOnceAsync(
        string languageId = "en",
        IReadOnlyDictionary<string, string>? preferences = null,
        CancellationToken ct = default);

    void ToggleSpeak(
        string text,
        string? languageId,
        object owner,
        SpeechSide side,
        IReadOnlyDictionary<string, string>? preferences = null);

    void Speak(
        string text,
        string? languageId,
        object owner,
        SpeechSide side,
        IReadOnlyDictionary<string, string>? preferences = null);

    void StopForOwner(object owner, bool keepOriginal = false);
    void StopAll();
    void RefreshInstalledVoices();
}

public static partial class SpeechLanguageMapper
{
    public const string AutomaticVoicePreference = "automatic";

    [GeneratedRegex(
        @"(?:^|[.!?;:\n\r\u201c""])[ \t]*(?:(?:yesterday|last[ \t]+(?:night|week|month|year)),?[ \t]+(?:I|we|they|you|he|she)[ \t]+(read)(?![-\w])|(?:I|we|they|you|he|she)[ \t]+(read)(?![-\w])(?:[ \t]+(?:it|them|this|that|(?:a|an|the|this|that|my|your|our|his|her|their)[ \t]+(?:book|article|paper|letter|novel|story|report|email|message)))?[ \t]+(?:yesterday|last[ \t]+(?:night|week|month|year))(?=[ \t]*(?:[.!?;\r\n\u201d""]|$)))",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex ExplicitPastTenseReadRegex();

    public static string NormalizeLanguageTag(string? tag)
    {
        if (string.IsNullOrWhiteSpace(tag))
        {
            return "en";
        }

        string trimmed = tag.Trim().Replace('_', '-');
        if (trimmed.StartsWith("zh", StringComparison.OrdinalIgnoreCase))
        {
            if (trimmed.Contains("Hant", StringComparison.OrdinalIgnoreCase) ||
                trimmed.EndsWith("-TW", StringComparison.OrdinalIgnoreCase) ||
                trimmed.EndsWith("-HK", StringComparison.OrdinalIgnoreCase) ||
                trimmed.EndsWith("-MO", StringComparison.OrdinalIgnoreCase))
            {
                return "zh-Hant";
            }

            return "zh-Hans";
        }

        int dash = trimmed.IndexOf('-');
        string primary = dash > 0 ? trimmed[..dash] : trimmed;
        return primary.ToLowerInvariant();
    }

    public static bool VoiceMatchesLanguage(SpeechVoiceInfo voice, string requestedLanguageId)
    {
        if (string.IsNullOrWhiteSpace(requestedLanguageId))
        {
            return true;
        }

        string normalizedReq = NormalizeLanguageTag(requestedLanguageId);
        if (string.Equals(voice.NormalizedLanguageId, normalizedReq, StringComparison.OrdinalIgnoreCase))
        {
            string cleanReq = requestedLanguageId.Trim().Replace('_', '-');
            if (cleanReq.Contains('-') &&
                !cleanReq.StartsWith("zh-Hans", StringComparison.OrdinalIgnoreCase) &&
                !cleanReq.StartsWith("zh-Hant", StringComparison.OrdinalIgnoreCase))
            {
                return voice.CultureName.StartsWith(cleanReq, StringComparison.OrdinalIgnoreCase) ||
                       string.Equals(voice.CultureName, cleanReq, StringComparison.OrdinalIgnoreCase);
            }

            return true;
        }

        return false;
    }

    public static bool HasExplicitPastTenseReadClause(string text) =>
        !string.IsNullOrEmpty(text) &&
        text.Contains("read", StringComparison.OrdinalIgnoreCase) &&
        ExplicitPastTenseReadRegex().IsMatch(text);

    public static string PrepareSpokenText(string text, string resolvedLanguageId)
    {
        if (!string.Equals(NormalizeLanguageTag(resolvedLanguageId), "en", StringComparison.OrdinalIgnoreCase) ||
            !HasExplicitPastTenseReadClause(text))
        {
            return text;
        }

        return ExplicitPastTenseReadRegex().Replace(text, match =>
        {
            Group target = match.Groups[1].Success ? match.Groups[1] : match.Groups[2];
            if (!target.Success)
            {
                return match.Value;
            }

            int relStart = target.Index - match.Index;
            string replacement = char.IsUpper(target.ValueSpan[0]) ? "Red" : "red";
            return string.Concat(
                match.Value.AsSpan(0, relStart),
                replacement,
                match.Value.AsSpan(relStart + target.Length));
        });
    }
}

// WHY: Only one utterance may be active across all windows.
public sealed class SpeechSynthesizerService : ISpeechService
{
    private const string OneCoreVoicesRegistryPath = @"SOFTWARE\Microsoft\Speech_OneCore\Voices\Tokens";

    private sealed record ActivePlayback(
        int OwnerHash,
        WeakReference<object> OwnerRef,
        SpeechSide Side,
        long UtteranceGeneration,
        Prompt? ActivePrompt,
        SpeechPlaybackState State);

    private readonly object _lock = new();
    private SpeechSynthesizer? _synthesizer;
    private List<SpeechVoiceInfo>? _cachedVoices;
    private ActivePlayback? _active;
    private long _generation;
    private bool _hasWarmedUp;
    private volatile bool _disposed;

    public event Action? StateChanged;

    public bool IsSpeaking
    {
        get
        {
            lock (_lock)
            {
                return _active is { State: SpeechPlaybackState.Preparing or SpeechPlaybackState.Speaking };
            }
        }
    }

    public IReadOnlyList<SpeechVoiceInfo> GetInstalledVoices(string? languageId = null)
    {
        List<SpeechVoiceInfo> all;
        lock (_lock)
        {
            _cachedVoices ??= DiscoverLocalVoices();
            all = _cachedVoices;
        }

        if (string.IsNullOrWhiteSpace(languageId))
        {
            return all;
        }

        return all.Where(v => SpeechLanguageMapper.VoiceMatchesLanguage(v, languageId)).ToList();
    }

    public SpeechVoiceInfo? ResolveVoice(
        string languageId,
        IReadOnlyDictionary<string, string>? preferences = null)
    {
        var matching = GetInstalledVoices(languageId);
        if (matching.Count == 0)
        {
            return null;
        }

        string normLang = SpeechLanguageMapper.NormalizeLanguageTag(languageId);
        string? preferredId = null;

        if (preferences is not null)
        {
            if (!preferences.TryGetValue(languageId, out preferredId))
            {
                _ = preferences.TryGetValue(normLang, out preferredId);
            }
        }

        if (!string.IsNullOrWhiteSpace(preferredId) &&
            !string.Equals(preferredId, SpeechLanguageMapper.AutomaticVoicePreference, StringComparison.OrdinalIgnoreCase))
        {
            var exact = matching.FirstOrDefault(v =>
                string.Equals(v.Id, preferredId, StringComparison.OrdinalIgnoreCase) ||
                string.Equals(v.Name, preferredId, StringComparison.OrdinalIgnoreCase));
            if (exact is not null)
            {
                return exact;
            }
        }

        // WHY: SAPI can select only a subset of voices exposed by the OneCore registry.
        string systemCulture = CultureInfo.InstalledUICulture.Name;
        return matching
            .OrderByDescending(v => v.IsDirectlySelectableInSapi)
            .ThenByDescending(v => string.Equals(v.CultureName, systemCulture, StringComparison.OrdinalIgnoreCase))
            .First();
    }

    public SpeechPlaybackState GetState(object owner, SpeechSide side)
    {
        ArgumentNullException.ThrowIfNull(owner);
        int ownerHash = RuntimeHelpers.GetHashCode(owner);

        lock (_lock)
        {
            if (_active is { } cur &&
                cur.OwnerHash == ownerHash &&
                cur.Side == side &&
                cur.OwnerRef.TryGetTarget(out object? target) &&
                ReferenceEquals(target, owner))
            {
                return cur.State;
            }

            return SpeechPlaybackState.Idle;
        }
    }

    public Task WarmUpOnceAsync(
        string languageId = "en",
        IReadOnlyDictionary<string, string>? preferences = null,
        CancellationToken ct = default)
    {
        lock (_lock)
        {
            if (_hasWarmedUp || _disposed)
            {
                return Task.CompletedTask;
            }

            _hasWarmedUp = true;
        }

        return Task.Run(() =>
        {
            if (ct.IsCancellationRequested) return;
            var voice = ResolveVoice(languageId, preferences);
            if (voice is null || !voice.IsDirectlySelectableInSapi) return;

            try
            {
                // WHY: Warm-up must not use user text or send audio to the speakers.
                using var warmupSynth = new SpeechSynthesizer();
                warmupSynth.SetOutputToNull();
                warmupSynth.SelectVoice(voice.Name);
                string fixedSample = SpeechLanguageMapper.NormalizeLanguageTag(languageId).StartsWith("zh", StringComparison.Ordinal)
                    ? "你好。"
                    : "Hi.";
                warmupSynth.Speak(fixedSample);
            }
            catch
            {
            }
        }, ct);
    }

    public void ToggleSpeak(
        string text,
        string? languageId,
        object owner,
        SpeechSide side,
        IReadOnlyDictionary<string, string>? preferences = null)
    {
        ArgumentNullException.ThrowIfNull(owner);
        var currentState = GetState(owner, side);
        if (currentState is SpeechPlaybackState.Preparing or SpeechPlaybackState.Speaking)
        {
            StopAll();
            return;
        }

        Speak(text, languageId, owner, side, preferences);
    }

    public void Speak(
        string text,
        string? languageId,
        object owner,
        SpeechSide side,
        IReadOnlyDictionary<string, string>? preferences = null)
    {
        ArgumentNullException.ThrowIfNull(owner);
        if (string.IsNullOrWhiteSpace(text))
        {
            return;
        }

        string resolvedLang = !string.IsNullOrWhiteSpace(languageId)
            ? languageId
            : (TargetLanguageRule.Detect(text) ?? "en");

        var voice = ResolveVoice(resolvedLang, preferences);
        int ownerHash = RuntimeHelpers.GetHashCode(owner);
        var ownerWeak = new WeakReference<object>(owner);

        lock (_lock)
        {
            ObjectDisposedException.ThrowIf(_disposed, this);
            _hasWarmedUp = true;
            CancelActiveLocked();

            _generation++;
            long gen = _generation;

            if (voice is null)
            {
                _active = new ActivePlayback(ownerHash, ownerWeak, side, gen, null, SpeechPlaybackState.Unavailable);
                goto Notify;
            }

            try
            {
                var synth = EnsureSynthesizerLocked();
                if (voice.IsDirectlySelectableInSapi)
                {
                    synth.SelectVoice(voice.Name);
                }

                string spokenText = SpeechLanguageMapper.PrepareSpokenText(text, resolvedLang);
                Prompt prompt = synth.SpeakAsync(spokenText);
                _active = new ActivePlayback(ownerHash, ownerWeak, side, gen, prompt, SpeechPlaybackState.Speaking);
            }
            catch
            {
                _active = new ActivePlayback(ownerHash, ownerWeak, side, gen, null, SpeechPlaybackState.Failed);
            }
        }

    Notify:
        StateChanged?.Invoke();
    }

    public void StopForOwner(object owner, bool keepOriginal = false)
    {
        ArgumentNullException.ThrowIfNull(owner);
        int ownerHash = RuntimeHelpers.GetHashCode(owner);
        bool changed = false;

        lock (_lock)
        {
            if (_active is { } cur &&
                cur.OwnerHash == ownerHash &&
                cur.OwnerRef.TryGetTarget(out object? target) &&
                ReferenceEquals(target, owner))
            {
                if (keepOriginal && cur.Side == SpeechSide.Original)
                {
                    return;
                }

                CancelActiveLocked();
                changed = true;
            }
        }

        if (changed)
        {
            StateChanged?.Invoke();
        }
    }

    public void StopAll()
    {
        bool changed;
        lock (_lock)
        {
            changed = _active is not null;
            CancelActiveLocked();
        }

        if (changed)
        {
            StateChanged?.Invoke();
        }
    }

    public void RefreshInstalledVoices()
    {
        lock (_lock)
        {
            _cachedVoices = null;
        }

        StateChanged?.Invoke();
    }

    private SpeechSynthesizer EnsureSynthesizerLocked()
    {
        if (_synthesizer is not null)
        {
            return _synthesizer;
        }

        var synth = new SpeechSynthesizer();
        synth.SetOutputToDefaultAudioDevice();
        synth.SpeakCompleted += OnSpeakCompleted;
        _synthesizer = synth;
        return synth;
    }

    private void OnSpeakCompleted(object? sender, SpeakCompletedEventArgs e)
    {
        bool changed = false;
        lock (_lock)
        {
            if (_active is { } cur && ReferenceEquals(cur.ActivePrompt, e.Prompt))
            {
                if (e.Error is not null && !e.Cancelled)
                {
                    _active = cur with { ActivePrompt = null, State = SpeechPlaybackState.Failed };
                }
                else
                {
                    _active = null;
                }

                changed = true;
            }
        }

        if (changed)
        {
            StateChanged?.Invoke();
        }
    }

    private void CancelActiveLocked()
    {
        _generation++;
        bool hadPrompt = _active?.ActivePrompt is not null;
        _active = null;
        if (hadPrompt && _synthesizer is not null)
        {
            try
            {
                _synthesizer.SpeakAsyncCancelAll();
            }
            catch
            {
            }
        }
    }

    private static List<SpeechVoiceInfo> DiscoverLocalVoices()
    {
        var byId = new Dictionary<string, SpeechVoiceInfo>(StringComparer.OrdinalIgnoreCase);

        try
        {
            using var probe = new SpeechSynthesizer();
            foreach (InstalledVoice iv in probe.GetInstalledVoices())
            {
                if (!iv.Enabled || iv.VoiceInfo is null)
                {
                    continue;
                }

                VoiceInfo vi = iv.VoiceInfo;
                if (string.IsNullOrWhiteSpace(vi.Name))
                {
                    continue;
                }

                string culture = vi.Culture?.Name ?? "en-US";
                string id = !string.IsNullOrWhiteSpace(vi.Id) ? vi.Id : vi.Name;
                byId[id] = new SpeechVoiceInfo(
                    Id: id,
                    Name: vi.Name,
                    CultureName: culture,
                    NormalizedLanguageId: SpeechLanguageMapper.NormalizeLanguageTag(culture),
                    IsDirectlySelectableInSapi: true);
            }
        }
        catch
        {
        }

        // WHY: Some local voices are registered only under OneCore.
        try
        {
            using RegistryKey? tokensKey = Registry.LocalMachine.OpenSubKey(OneCoreVoicesRegistryPath, writable: false);
            if (tokensKey is not null)
            {
                foreach (string subKeyName in tokensKey.GetSubKeyNames())
                {
                    using RegistryKey? token = tokensKey.OpenSubKey(subKeyName, writable: false);
                    using RegistryKey? attrs = token?.OpenSubKey("Attributes", writable: false);
                    if (token is null || attrs is null)
                    {
                        continue;
                    }

                    string? name = attrs.GetValue("Name") as string ?? token.GetValue(null) as string;
                    string? lcidHex = attrs.GetValue("Language") as string;
                    if (string.IsNullOrWhiteSpace(name) || string.IsNullOrWhiteSpace(lcidHex))
                    {
                        continue;
                    }

                    string firstLcid = lcidHex.Split(';', StringSplitOptions.RemoveEmptyEntries)[0].Trim();
                    if (!int.TryParse(firstLcid, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out int lcid))
                    {
                        continue;
                    }

                    string cultureName;
                    try
                    {
                        cultureName = CultureInfo.GetCultureInfo(lcid).Name;
                    }
                    catch
                    {
                        continue;
                    }

                    bool alreadyInSapi = byId.Values.Any(v =>
                        string.Equals(v.Name, name, StringComparison.OrdinalIgnoreCase));
                    if (!alreadyInSapi)
                    {
                        byId[subKeyName] = new SpeechVoiceInfo(
                            Id: subKeyName,
                            Name: name,
                            CultureName: cultureName,
                            NormalizedLanguageId: SpeechLanguageMapper.NormalizeLanguageTag(cultureName),
                            IsDirectlySelectableInSapi: false);
                    }
                }
            }
        }
        catch
        {
        }

        return byId.Values
            .OrderByDescending(v => v.IsDirectlySelectableInSapi)
            .ThenBy(v => v.CultureName, StringComparer.OrdinalIgnoreCase)
            .ThenBy(v => v.Name, StringComparer.OrdinalIgnoreCase)
            .ToList();
    }

    public void Dispose()
    {
        if (_disposed) return;
        lock (_lock)
        {
            if (_disposed) return;
            _disposed = true;
            CancelActiveLocked();
            if (_synthesizer is not null)
            {
                _synthesizer.SpeakCompleted -= OnSpeakCompleted;
                _synthesizer.Dispose();
                _synthesizer = null;
            }
        }
    }
}

public sealed class StubSpeechService : ISpeechService
{
    private readonly List<SpeechVoiceInfo> _voices;
    private readonly object _lock = new();
    private (int OwnerHash, WeakReference<object> OwnerRef, SpeechSide Side, SpeechPlaybackState State)? _active;

    public string? LastSpokenText { get; private set; }
    public SpeechVoiceInfo? LastSelectedVoice { get; private set; }
    public int SpeakInvocationCount { get; private set; }
    public int StopInvocationCount { get; private set; }
    public bool WarmUpCalled { get; private set; }

    public event Action? StateChanged;

    public StubSpeechService(IEnumerable<SpeechVoiceInfo>? voices = null)
    {
        _voices = voices?.ToList() ??
        [
            new SpeechVoiceInfo("ms-zira-en-us", "Microsoft Zira Desktop", "en-US", "en"),
            new SpeechVoiceInfo("ms-david-en-us", "Microsoft David Desktop", "en-US", "en"),
            new SpeechVoiceInfo("ms-hazel-en-gb", "Microsoft Hazel Desktop", "en-GB", "en"),
            new SpeechVoiceInfo("ms-huihui-zh-cn", "Microsoft Huihui Desktop", "zh-CN", "zh-Hans"),
            new SpeechVoiceInfo("ms-yaoyao-zh-cn", "Microsoft Yaoyao Desktop", "zh-CN", "zh-Hans"),
            new SpeechVoiceInfo("ms-hanhan-zh-tw", "Microsoft Hanhan Desktop", "zh-TW", "zh-Hant"),
        ];
    }

    public bool IsSpeaking
    {
        get
        {
            lock (_lock)
            {
                return _active is { State: SpeechPlaybackState.Preparing or SpeechPlaybackState.Speaking };
            }
        }
    }

    public IReadOnlyList<SpeechVoiceInfo> GetInstalledVoices(string? languageId = null)
    {
        lock (_lock)
        {
            if (string.IsNullOrWhiteSpace(languageId))
            {
                return [.. _voices];
            }

            return _voices.Where(v => SpeechLanguageMapper.VoiceMatchesLanguage(v, languageId)).ToList();
        }
    }

    public void SetInstalledVoices(IEnumerable<SpeechVoiceInfo> voices)
    {
        lock (_lock)
        {
            _voices.Clear();
            _voices.AddRange(voices);
        }

        StateChanged?.Invoke();
    }

    public SpeechVoiceInfo? ResolveVoice(
        string languageId,
        IReadOnlyDictionary<string, string>? preferences = null)
    {
        var matching = GetInstalledVoices(languageId);
        if (matching.Count == 0)
        {
            return null;
        }

        string normLang = SpeechLanguageMapper.NormalizeLanguageTag(languageId);
        string? preferred = null;
        if (preferences is not null && !preferences.TryGetValue(languageId, out preferred))
        {
            _ = preferences.TryGetValue(normLang, out preferred);
        }

        if (!string.IsNullOrWhiteSpace(preferred) &&
            !string.Equals(preferred, SpeechLanguageMapper.AutomaticVoicePreference, StringComparison.OrdinalIgnoreCase))
        {
            var found = matching.FirstOrDefault(v =>
                string.Equals(v.Id, preferred, StringComparison.OrdinalIgnoreCase) ||
                string.Equals(v.Name, preferred, StringComparison.OrdinalIgnoreCase));
            if (found is not null)
            {
                return found;
            }
        }

        return matching[0];
    }

    public SpeechPlaybackState GetState(object owner, SpeechSide side)
    {
        ArgumentNullException.ThrowIfNull(owner);
        int hash = RuntimeHelpers.GetHashCode(owner);
        lock (_lock)
        {
            if (_active is { } cur &&
                cur.OwnerHash == hash &&
                cur.Side == side &&
                cur.OwnerRef.TryGetTarget(out object? t) &&
                ReferenceEquals(t, owner))
            {
                return cur.State;
            }

            return SpeechPlaybackState.Idle;
        }
    }

    public Task WarmUpOnceAsync(
        string languageId = "en",
        IReadOnlyDictionary<string, string>? preferences = null,
        CancellationToken ct = default)
    {
        WarmUpCalled = true;
        return Task.CompletedTask;
    }

    public void ToggleSpeak(
        string text,
        string? languageId,
        object owner,
        SpeechSide side,
        IReadOnlyDictionary<string, string>? preferences = null)
    {
        if (GetState(owner, side) is SpeechPlaybackState.Preparing or SpeechPlaybackState.Speaking)
        {
            StopAll();
            return;
        }

        Speak(text, languageId, owner, side, preferences);
    }

    public void Speak(
        string text,
        string? languageId,
        object owner,
        SpeechSide side,
        IReadOnlyDictionary<string, string>? preferences = null)
    {
        ArgumentNullException.ThrowIfNull(owner);
        if (string.IsNullOrWhiteSpace(text))
        {
            return;
        }

        string resolvedLang = !string.IsNullOrWhiteSpace(languageId)
            ? languageId
            : (TargetLanguageRule.Detect(text) ?? "en");

        var voice = ResolveVoice(resolvedLang, preferences);
        int hash = RuntimeHelpers.GetHashCode(owner);
        var weak = new WeakReference<object>(owner);

        lock (_lock)
        {
            if (_active is { State: SpeechPlaybackState.Preparing or SpeechPlaybackState.Speaking })
            {
                StopInvocationCount++;
            }

            SpeakInvocationCount++;
            LastSelectedVoice = voice;
            LastSpokenText = SpeechLanguageMapper.PrepareSpokenText(text, resolvedLang);
            _active = (
                hash,
                weak,
                side,
                voice is null ? SpeechPlaybackState.Unavailable : SpeechPlaybackState.Speaking);
        }

        StateChanged?.Invoke();
    }

    public void CompleteCurrentUtterance()
    {
        bool changed = false;
        lock (_lock)
        {
            if (_active is not null)
            {
                _active = null;
                changed = true;
            }
        }

        if (changed)
        {
            StateChanged?.Invoke();
        }
    }

    public void StopForOwner(object owner, bool keepOriginal = false)
    {
        ArgumentNullException.ThrowIfNull(owner);
        int hash = RuntimeHelpers.GetHashCode(owner);
        bool changed = false;

        lock (_lock)
        {
            if (_active is { } cur &&
                cur.OwnerHash == hash &&
                cur.OwnerRef.TryGetTarget(out object? t) &&
                ReferenceEquals(t, owner))
            {
                if (keepOriginal && cur.Side == SpeechSide.Original)
                {
                    return;
                }

                _active = null;
                StopInvocationCount++;
                changed = true;
            }
        }

        if (changed)
        {
            StateChanged?.Invoke();
        }
    }

    public void StopAll()
    {
        bool changed = false;
        lock (_lock)
        {
            if (_active is not null)
            {
                _active = null;
                StopInvocationCount++;
                changed = true;
            }
        }

        if (changed)
        {
            StateChanged?.Invoke();
        }
    }

    public void RefreshInstalledVoices() => StateChanged?.Invoke();

    public void Dispose() => StopAll();
}
