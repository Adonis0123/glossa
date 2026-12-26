using System.Globalization;
using System.Runtime.CompilerServices;
using System.Speech.Synthesis;
using Glossa.Core;
using Glossa.Core.Generated;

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
    SpeechBackendKind? ActiveBackend => null;
    string? FallbackNotice => null;
    event Action? StateChanged;

    IReadOnlyList<SpeechVoiceInfo> GetInstalledVoices(string? languageId = null);
    SpeechVoiceInfo? ResolveVoice(string languageId, IReadOnlyDictionary<string, string>? preferences = null);
    SpeechPlaybackState GetState(object owner, SpeechSide side);
    void RetireCache() { }

    void ConfigureEngines(
        IEngineProvider? engines,
        Func<SpeechSettings>? speechSettingsProvider = null,
        Func<EngineSettings>? engineSettingsProvider = null) { }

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

public static class SpeechLanguageMapper
{
    public const string AutomaticVoicePreference = "automatic";

    public static string NormalizeLanguageTag(string? tag) =>
        SpeechTextFrontEnd.NormalizedLanguagePrefix(tag);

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

    public static string PrepareSpokenText(string text, string resolvedLanguageId) =>
        SpeechTextFrontEnd.Normalize(text, resolvedLanguageId);
}

// WHY: Only one utterance may be active across all windows; routing covers RAM cache, opt-in cloud, local neural, and WinRT OneCore.
public sealed class SpeechSynthesizerService : ISpeechService
{
    private sealed record ActivePlayback(
        int OwnerHash,
        WeakReference<object> OwnerRef,
        SpeechSide Side,
        long UtteranceGeneration,
        CancellationTokenSource Cts,
        Prompt? ActiveSapiPrompt,
        SpeechPlaybackState State,
        SpeechBackendKind? Backend,
        string? FallbackNotice);

    private readonly object _lock = new();
    private readonly ISpeechAudioPlayer _player;
    private SpeechAudioCache _cache = new();
    private IEngineProvider? _engines;
    private Func<SpeechSettings>? _speechSettingsProvider;
    private Func<EngineSettings>? _engineSettingsProvider;
    private SpeechSynthesizer? _sapiFallback;
    private List<SpeechVoiceInfo>? _cachedVoices;
    private ActivePlayback? _active;
    private long _generation;
    private volatile bool _disposed;

    public event Action? StateChanged;

    public SpeechSynthesizerService(ISpeechAudioPlayer? player = null)
    {
        _player = player ?? new WaveOutPcmAudioPlayer();
    }

    public void ConfigureEngines(
        IEngineProvider? engines,
        Func<SpeechSettings>? speechSettingsProvider = null,
        Func<EngineSettings>? engineSettingsProvider = null)
    {
        lock (_lock)
        {
            _engines = engines;
            _speechSettingsProvider = speechSettingsProvider;
            _engineSettingsProvider = engineSettingsProvider;
        }
    }

    public void RetireCache()
    {
        lock (_lock)
        {
            _cache.Retire();
            _cache = new SpeechAudioCache();
        }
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

    public SpeechBackendKind? ActiveBackend
    {
        get { lock (_lock) return _active?.Backend; }
    }

    public string? FallbackNotice
    {
        get { lock (_lock) return _active?.FallbackNotice; }
    }

    public IReadOnlyList<SpeechVoiceInfo> GetInstalledVoices(string? languageId = null)
    {
        List<SpeechVoiceInfo> all;
        lock (_lock)
        {
            _cachedVoices ??= DiscoverLocalVoices();
            all = _cachedVoices;
        }

        if (string.IsNullOrWhiteSpace(languageId)) return all;
        return all.Where(v => SpeechLanguageMapper.VoiceMatchesLanguage(v, languageId)).ToList();
    }

    public SpeechVoiceInfo? ResolveVoice(string languageId, IReadOnlyDictionary<string, string>? preferences = null)
    {
        var matching = GetInstalledVoices(languageId);
        if (matching.Count == 0) return null;

        string normLang = SpeechLanguageMapper.NormalizeLanguageTag(languageId);
        string? preferredId = null;
        if (preferences is not null && !preferences.TryGetValue(languageId, out preferredId))
        {
            _ = preferences.TryGetValue(normLang, out preferredId);
        }

        if (!string.IsNullOrWhiteSpace(preferredId) &&
            !string.Equals(preferredId, SpeechLanguageMapper.AutomaticVoicePreference, StringComparison.OrdinalIgnoreCase))
        {
            var exact = matching.FirstOrDefault(v =>
                string.Equals(v.Id, preferredId, StringComparison.OrdinalIgnoreCase) ||
                string.Equals(v.Name, preferredId, StringComparison.OrdinalIgnoreCase));
            if (exact is not null) return exact;
        }

        string systemCulture = CultureInfo.InstalledUICulture.Name;
        return matching
            .OrderByDescending(v => string.Equals(v.CultureName, systemCulture, StringComparison.OrdinalIgnoreCase))
            .ThenByDescending(v => v.IsDirectlySelectableInSapi)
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
        CancellationToken ct = default) => Task.CompletedTask;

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
        if (string.IsNullOrWhiteSpace(text)) return;

        string resolvedLang = !string.IsNullOrWhiteSpace(languageId)
            ? languageId
            : (TargetLanguageRule.Detect(text) ?? "en");
        string normalizedText = SpeechTextFrontEnd.Normalize(text, resolvedLang);
        if (string.IsNullOrWhiteSpace(normalizedText)) return;

        int ownerHash = RuntimeHelpers.GetHashCode(owner);
        var ownerWeak = new WeakReference<object>(owner);
        var cts = new CancellationTokenSource();
        long gen;
        IEngineProvider? engines;
        SpeechSettings speechPrefs;
        EngineSettings engineSettings;

        lock (_lock)
        {
            ObjectDisposedException.ThrowIf(_disposed, this);
            CancelActiveLocked();
            _generation++;
            gen = _generation;
            engines = _engines;
            speechPrefs = _speechSettingsProvider?.Invoke() ?? new SpeechSettings();
            engineSettings = _engineSettingsProvider?.Invoke() ?? new EngineSettings();
            _active = new ActivePlayback(ownerHash, ownerWeak, side, gen, cts, null, SpeechPlaybackState.Preparing, null, null);
        }

        StateChanged?.Invoke();

        var prefsSnapshot = preferences is not null
            ? new Dictionary<string, string>(preferences, StringComparer.OrdinalIgnoreCase)
            : new Dictionary<string, string>(speechPrefs.Voices, StringComparer.OrdinalIgnoreCase);

        _ = Task.Run(() => ExecutePlaybackAsync(
            normalizedText,
            resolvedLang,
            prefsSnapshot,
            speechPrefs,
            engineSettings,
            engines,
            gen,
            cts.Token));
    }

    private async Task ExecutePlaybackAsync(
        string normalizedText,
        string resolvedLang,
        IReadOnlyDictionary<string, string> voicePrefs,
        SpeechSettings speechPrefs,
        EngineSettings engineSettings,
        IEngineProvider? engines,
        long gen,
        CancellationToken ct)
    {
        try
        {
            IReadOnlyList<string> installedPacks = engines?.SpeechPackManager?.InstalledPackIds() ?? [];
            bool cloudReady = speechPrefs.CloudEnabled &&
                              (engines?.IsCloudSpeechReady(speechPrefs.CloudProvider, engineSettings) ?? false);
            var plan = SpeechRoutingPolicy.Plan(
                speechPrefs.CloudEnabled,
                cloudReady,
                installedPacks,
                speechPrefs.PreferredPackId,
                resolvedLang);

            if (plan.Primary == SpeechBackendKind.Cloud && engines is not null)
            {
                var cloudEngine = engines.GetCloudSpeechEngine(speechPrefs.CloudProvider, engineSettings);
                if (cloudEngine is not null)
                {
                    string voiceId = string.IsNullOrWhiteSpace(speechPrefs.CloudVoice) ? string.Empty : speechPrefs.CloudVoice;
                    bool ok = await StreamSynthesizedAsync(
                        cloudEngine,
                        new SpeechSynthesisRequest(normalizedText, resolvedLang, voiceId.Length > 0 ? voiceId : null, speechPrefs.PlaybackSpeed),
                        $"{speechPrefs.CloudProvider}:{voiceId}",
                        gen,
                        ct).ConfigureAwait(false);
                    if (ok || ct.IsCancellationRequested) return;
                    SetFallbackNotice(gen, "Cloud speech unavailable — playing on device.");
                }

                if (plan.Fallback == SpeechBackendKind.LocalNeural && plan.NeuralPackId is not null)
                {
                    bool neuralOk = await TryLocalNeuralAsync(
                        engines, plan.NeuralPackId, normalizedText, resolvedLang, voicePrefs, speechPrefs, gen, ct).ConfigureAwait(false);
                    if (neuralOk || ct.IsCancellationRequested) return;
                }

                SpeakWithSystem(normalizedText, resolvedLang, voicePrefs, speechPrefs.PlaybackSpeed, gen, ct);
                return;
            }

            if (plan.Primary == SpeechBackendKind.LocalNeural && engines is not null && plan.NeuralPackId is not null)
            {
                bool neuralOk = await TryLocalNeuralAsync(
                    engines, plan.NeuralPackId, normalizedText, resolvedLang, voicePrefs, speechPrefs, gen, ct).ConfigureAwait(false);
                if (neuralOk || ct.IsCancellationRequested) return;
            }

            SpeakWithSystem(normalizedText, resolvedLang, voicePrefs, speechPrefs.PlaybackSpeed, gen, ct);
        }
        catch (OperationCanceledException)
        {
        }
        catch
        {
            UpdateState(gen, SpeechPlaybackState.Failed, null);
        }
    }

    private async Task<bool> TryLocalNeuralAsync(
        IEngineProvider engines,
        string packId,
        string normalizedText,
        string resolvedLang,
        IReadOnlyDictionary<string, string> voicePrefs,
        SpeechSettings speechPrefs,
        long gen,
        CancellationToken ct)
    {
        var engine = engines.GetLocalSpeechEngine();
        if (engine is null) return false;
        string prefix = SpeechTextFrontEnd.NormalizedLanguagePrefix(resolvedLang);
        voicePrefs.TryGetValue($"neural:{packId}:{prefix}", out string? savedVoice);
        if (string.IsNullOrWhiteSpace(savedVoice))
        {
            voicePrefs.TryGetValue($"neural:{packId}", out savedVoice);
        }

        return await StreamSynthesizedAsync(
            engine,
            new SpeechSynthesisRequest(normalizedText, resolvedLang, savedVoice, speechPrefs.PlaybackSpeed, packId),
            $"{packId}:{savedVoice ?? string.Empty}",
            gen,
            ct).ConfigureAwait(false);
    }

    private async Task<bool> StreamSynthesizedAsync(
        ISpeechSynthesizer engine,
        SpeechSynthesisRequest request,
        string cacheVoiceTag,
        long gen,
        CancellationToken ct)
    {
        var cacheKey = SpeechAudioCache.CacheKey.TryCreate(
            request.Text, request.Language, engine.Backend, cacheVoiceTag, request.Speed);

        SpeechAudioClip? cached = null;
        if (cacheKey is { } ck)
        {
            lock (_lock) cached = _cache.TryGet(ck);
        }
        if (cached is not null)
        {
            return PlayClip(cached, engine.Backend, gen);
        }

        bool started = false;
        int sampleRate = 24000;
        var recorded = cacheKey is not null ? new List<float>(16384) : null;
        const int maxRecordedSamples = 1_048_576;

        try
        {
            await foreach (var chunk in engine.SynthesizeAsync(request, ct).ConfigureAwait(false))
            {
                ct.ThrowIfCancellationRequested();
                if (!IsGenerationCurrent(gen)) return false;
                if (chunk.Samples.Length == 0) continue;

                if (!started)
                {
                    sampleRate = chunk.SampleRate;
                    _player.Start(sampleRate, () => FinishGeneration(gen));
                    started = true;
                    UpdateState(gen, SpeechPlaybackState.Speaking, engine.Backend);
                }

                _player.Enqueue(chunk.Samples);
                if (recorded is not null && recorded.Count + chunk.Samples.Length <= maxRecordedSamples)
                {
                    recorded.AddRange(chunk.Samples);
                }
            }

            if (ct.IsCancellationRequested || !IsGenerationCurrent(gen) || !started) return false;
            if (cacheKey is { } key && recorded is { Count: > 0 })
            {
                float[] clipSamples = recorded.ToArray();
                WaveOutPcmAudioPlayer.ApplyFadeOut(clipSamples, sampleRate);
                lock (_lock) _cache.Store(key, new SpeechAudioClip(clipSamples, sampleRate));
            }
            _player.FinishScheduling();
            return true;
        }
        catch
        {
            if (IsGenerationCurrent(gen)) _player.Stop();
            return false;
        }
    }

    private bool PlayClip(SpeechAudioClip clip, SpeechBackendKind backend, long gen)
    {
        if (!IsGenerationCurrent(gen)) return false;
        try
        {
            _player.Start(clip.SampleRate, () => FinishGeneration(gen));
            UpdateState(gen, SpeechPlaybackState.Speaking, backend);
            _player.Enqueue(clip.Samples);
            _player.FinishScheduling();
            return true;
        }
        catch
        {
            _player.Stop();
            return false;
        }
    }

    private void SpeakWithSystem(
        string normalizedText,
        string resolvedLang,
        IReadOnlyDictionary<string, string> voicePrefs,
        double speed,
        long gen,
        CancellationToken ct)
    {
        var voice = ResolveVoice(resolvedLang, voicePrefs);
        if (voice is null)
        {
            UpdateState(gen, SpeechPlaybackState.Unavailable, SpeechBackendKind.System);
            return;
        }

        // WHY: Prefer official WinRT OneCore synthesis first so every installed Windows OneCore voice speaks naturally.
        var clip = WinRtSpeechFallback.TrySynthesizeToClip(normalizedText, voice.Id, speed, ct);
        if (ct.IsCancellationRequested || !IsGenerationCurrent(gen)) return;
        if (clip is not null && PlayClip(clip, SpeechBackendKind.System, gen))
        {
            return;
        }

        // WHY: Last-resort fallback to SAPI 5 only if WinRT activation is unavailable in the current Windows session.
        lock (_lock)
        {
            if (_disposed || _active?.UtteranceGeneration != gen) return;
            try
            {
                var synth = EnsureSapiFallbackLocked();
                synth.Rate = speed < 0.9 ? -3 : 0;
                try { synth.SelectVoice(voice.Name); } catch { }
                Prompt prompt = synth.SpeakAsync(normalizedText);
                _active = _active with
                {
                    ActiveSapiPrompt = prompt,
                    State = SpeechPlaybackState.Speaking,
                    Backend = SpeechBackendKind.System,
                };
            }
            catch
            {
                _active = _active with { State = SpeechPlaybackState.Failed, Backend = SpeechBackendKind.System };
            }
        }
        StateChanged?.Invoke();
    }

    private bool IsGenerationCurrent(long gen)
    {
        lock (_lock) return !_disposed && _active?.UtteranceGeneration == gen;
    }

    private void SetFallbackNotice(long gen, string notice)
    {
        bool changed = false;
        lock (_lock)
        {
            if (_active is { UtteranceGeneration: var g } cur && g == gen)
            {
                _active = cur with { FallbackNotice = notice };
                changed = true;
            }
        }
        if (changed) StateChanged?.Invoke();
    }

    private void UpdateState(long gen, SpeechPlaybackState state, SpeechBackendKind? backend)
    {
        bool changed = false;
        lock (_lock)
        {
            if (_active is { UtteranceGeneration: var g } cur && g == gen)
            {
                _active = cur with { State = state, Backend = backend ?? cur.Backend };
                changed = true;
            }
        }
        if (changed) StateChanged?.Invoke();
    }

    private void FinishGeneration(long gen)
    {
        bool changed = false;
        lock (_lock)
        {
            if (_active is { UtteranceGeneration: var g } && g == gen)
            {
                _active = null;
                changed = true;
            }
        }
        if (changed) StateChanged?.Invoke();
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
                if (keepOriginal && cur.Side == SpeechSide.Original) return;
                CancelActiveLocked();
                changed = true;
            }
        }
        if (changed) StateChanged?.Invoke();
    }

    public void StopAll()
    {
        bool changed;
        lock (_lock)
        {
            changed = _active is not null;
            CancelActiveLocked();
        }
        if (changed) StateChanged?.Invoke();
    }

    public void RefreshInstalledVoices()
    {
        lock (_lock) _cachedVoices = null;
        StateChanged?.Invoke();
    }

    private SpeechSynthesizer EnsureSapiFallbackLocked()
    {
        if (_sapiFallback is not null) return _sapiFallback;
        var synth = new SpeechSynthesizer();
        synth.SetOutputToDefaultAudioDevice();
        synth.SpeakCompleted += OnSapiSpeakCompleted;
        _sapiFallback = synth;
        return synth;
    }

    private void OnSapiSpeakCompleted(object? sender, SpeakCompletedEventArgs e)
    {
        bool changed = false;
        lock (_lock)
        {
            if (_active is { } cur && ReferenceEquals(cur.ActiveSapiPrompt, e.Prompt))
            {
                _active = e.Error is not null && !e.Cancelled
                    ? cur with { ActiveSapiPrompt = null, State = SpeechPlaybackState.Failed }
                    : null;
                changed = true;
            }
        }
        if (changed) StateChanged?.Invoke();
    }

    private void CancelActiveLocked()
    {
        _generation++;
        var previous = _active;
        _active = null;
        if (previous is not null)
        {
            try { previous.Cts.Cancel(); } catch { }
            previous.Cts.Dispose();
            if (previous.ActiveSapiPrompt is not null && _sapiFallback is not null)
            {
                try { _sapiFallback.SpeakAsyncCancelAll(); } catch { }
            }
        }
        _player.Stop();
    }

    private static List<SpeechVoiceInfo> DiscoverLocalVoices()
    {
        var byId = new Dictionary<string, SpeechVoiceInfo>(StringComparer.OrdinalIgnoreCase);

        foreach (var voice in WinRtSpeechFallback.EnumerateVoices())
        {
            byId[voice.Id] = voice;
        }

        if (byId.Count == 0)
        {
            try
            {
                using var probe = new SpeechSynthesizer();
                foreach (InstalledVoice iv in probe.GetInstalledVoices())
                {
                    if (!iv.Enabled || iv.VoiceInfo is null || string.IsNullOrWhiteSpace(iv.VoiceInfo.Name)) continue;
                    string culture = iv.VoiceInfo.Culture?.Name ?? "en-US";
                    string id = !string.IsNullOrWhiteSpace(iv.VoiceInfo.Id) ? iv.VoiceInfo.Id : iv.VoiceInfo.Name;
                    byId[id] = new SpeechVoiceInfo(
                        Id: id,
                        Name: iv.VoiceInfo.Name,
                        CultureName: culture,
                        NormalizedLanguageId: SpeechLanguageMapper.NormalizeLanguageTag(culture),
                        IsDirectlySelectableInSapi: true);
                }
            }
            catch
            {
            }
        }

        return byId.Values
            .OrderBy(v => v.CultureName, StringComparer.OrdinalIgnoreCase)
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
            _cache.Retire();
            if (_sapiFallback is not null)
            {
                _sapiFallback.SpeakCompleted -= OnSapiSpeakCompleted;
                _sapiFallback.Dispose();
                _sapiFallback = null;
            }
        }
        _player.Dispose();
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
    public SpeechBackendKind? ActiveBackend => _active is not null ? SpeechBackendKind.System : null;
    public string? FallbackNotice { get; set; }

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
            if (string.IsNullOrWhiteSpace(languageId)) return [.. _voices];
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

    public SpeechVoiceInfo? ResolveVoice(string languageId, IReadOnlyDictionary<string, string>? preferences = null)
    {
        var matching = GetInstalledVoices(languageId);
        if (matching.Count == 0) return null;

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
            if (found is not null) return found;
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
        if (string.IsNullOrWhiteSpace(text)) return;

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
            _active = (hash, weak, side, voice is null ? SpeechPlaybackState.Unavailable : SpeechPlaybackState.Speaking);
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
        if (changed) StateChanged?.Invoke();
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
                if (keepOriginal && cur.Side == SpeechSide.Original) return;
                _active = null;
                StopInvocationCount++;
                changed = true;
            }
        }
        if (changed) StateChanged?.Invoke();
    }

    public void StopAll()
    {
        bool changed;
        lock (_lock)
        {
            changed = _active is not null;
            _active = null;
            if (changed) StopInvocationCount++;
        }
        if (changed) StateChanged?.Invoke();
    }

    public void RefreshInstalledVoices() => StateChanged?.Invoke();
    public void Dispose() { }
}
