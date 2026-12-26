using System.Collections.Concurrent;
using System.Diagnostics;
using System.Runtime.CompilerServices;
using System.Text;
using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.Engines;

public sealed class EngineProvider : IEngineProvider, IDisposable
{
    private const int MaxCachedClaudeEngines = 3;
    private readonly object _claudeGate = new();
    private readonly HttpClient _httpClient;
    private readonly IClaudeProcessLauncher _claudeLauncher;
    private readonly List<(string Path, string Model, ClaudeCodeEngine Engine)> _cachedClaudes = [];
    private readonly ConcurrentDictionary<string, long> _lastPrewarmMs = new(StringComparer.OrdinalIgnoreCase);

    public ISecretStore Secrets { get; }
    public ChatGptAccountService ChatGptAccount { get; }
    public OnDeviceTranslationEngine OnDevice { get; }
    public SpeechPackManager SpeechPacks { get; }
    private readonly SherpaOnnxSpeechEngine _localSpeech;

    public EngineProvider(
        ISecretStore? secrets = null,
        HttpClient? httpClient = null,
        IClaudeProcessLauncher? claudeLauncher = null,
        BergamotPackManager? packManager = null,
        bool? useStubs = null,
        SpeechPackManager? speechPackManager = null)
    {
        Secrets = secrets ?? new DpapiSecretStore();
        _httpClient = httpClient ?? SafeHttp.CreateClient();
        _claudeLauncher = claudeLauncher ?? new Win32ClaudeProcessLauncher();
        ChatGptAccount = new ChatGptAccountService(Secrets, _httpClient);
        OnDevice = new OnDeviceTranslationEngine(packManager, useStubs);
        SpeechPacks = speechPackManager ?? new SpeechPackManager();
        _localSpeech = new SherpaOnnxSpeechEngine(SpeechPacks);
    }

    // WHY: Pre-warm TLS/HTTP2 socket to the active online engine origin so the first F8 press avoids a cold handshake.
    public void WarmupConnectionInBackground(EngineKind kind, EngineSettings settings)
    {
        ArgumentNullException.ThrowIfNull(settings);
        var origin = ResolveWarmupOrigin(kind, settings);
        if (origin is null)
        {
            return;
        }

        var key = origin.GetLeftPart(UriPartial.Authority);
        var now = Environment.TickCount64;
        if (_lastPrewarmMs.TryGetValue(key, out var last) && now - last < 60_000)
        {
            return;
        }

        _lastPrewarmMs[key] = now;
        _ = Task.Run(() => SafeHttp.PrewarmOriginAsync(_httpClient, origin));
    }

    private static Uri? ResolveWarmupOrigin(EngineKind kind, EngineSettings settings)
    {
        switch (kind)
        {
            case EngineKind.Gemini:
                return Uri.TryCreate(EngineDefaults.GeminiModelsBaseUrl, UriKind.Absolute, out var geminiUri) ? geminiUri : null;
            case EngineKind.GoogleCloud:
                return Uri.TryCreate(EngineDefaults.GoogleCloudEndpoint, UriKind.Absolute, out var cloudUri) ? cloudUri : null;
            case EngineKind.ApiKey:
                try
                {
                    return SafeHttp.ResolveEndpoint(settings.ApiKey.BaseUrl, "chat/completions");
                }
                catch (EngineException)
                {
                    return null;
                }
            default:
                return null;
        }
    }

    public ISpeechPackManager? SpeechPackManager => SpeechPacks;
    public ISpeechSynthesizer? GetLocalSpeechEngine() => _localSpeech;
    public ISpeechSynthesizer? GetCloudSpeechEngine(SpeechCloudProvider provider, EngineSettings settings) =>
        new CloudSpeechEngine(provider, settings, Secrets, _httpClient);
    public bool IsCloudSpeechReady(SpeechCloudProvider provider, EngineSettings settings) =>
        CloudSpeechEngine.IsProviderReady(provider, settings, Secrets);

    public ITranslationEngine GetEngine(EngineKind kind, EngineSettings settings)
    {
        ArgumentNullException.ThrowIfNull(settings);
        return kind switch
        {
            EngineKind.OnDevice => OnDevice,
            EngineKind.ApiKey => new OpenAiCompatibleEngine(settings.ApiKey, Secrets, _httpClient),
            EngineKind.ChatGpt => new ChatGptEngine(ChatGptAccount, settings.ChatGptModel, _httpClient),
            EngineKind.GoogleCloud => new GoogleCloudEngine(Secrets, _httpClient),
            EngineKind.Gemini => new GeminiEngine(Secrets, _httpClient, settings.GeminiModel),
            EngineKind.ClaudeCode => GetOrCreateClaudeEngine(settings),
            _ => OnDevice,
        };
    }

    private ClaudeCodeEngine GetOrCreateClaudeEngine(EngineSettings settings)
    {
        lock (_claudeGate)
        {
            for (var i = 0; i < _cachedClaudes.Count; i++)
            {
                var cached = _cachedClaudes[i];
                if (cached.Path == settings.ClaudeCodePath &&
                    cached.Model == settings.ClaudeCodeModel)
                {
                    if (i != _cachedClaudes.Count - 1)
                    {
                        _cachedClaudes.RemoveAt(i);
                        _cachedClaudes.Add(cached);
                    }
                    return cached.Engine;
                }
            }

            if (_cachedClaudes.Count >= MaxCachedClaudeEngines)
            {
                var evicted = _cachedClaudes[0];
                _cachedClaudes.RemoveAt(0);
                evicted.Engine.Dispose();
            }

            var created = new ClaudeCodeEngine(settings, _claudeLauncher);
            _cachedClaudes.Add((settings.ClaudeCodePath, settings.ClaudeCodeModel, created));
            return created;
        }
    }

    public async Task<EngineStatus> GetStatusAsync(
        EngineKind kind,
        EngineSettings settings,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(settings);
        ct.ThrowIfCancellationRequested();

        switch (kind)
        {
            case EngineKind.OnDevice:
                return OnDevice.GetEngineStatus();
            case EngineKind.ChatGpt:
                return await ChatGptAccount.IsSignedInAsync(ct).ConfigureAwait(false)
                    ? EngineStatus.Ready
                    : EngineStatus.NeedsSetup("Sign in with ChatGPT.");
            case EngineKind.ClaudeCode:
                if (settings.Preferred == EngineKind.ClaudeCode)
                {
                    _ = GetEngine(EngineKind.ClaudeCode, settings);
                }

                return ClaudeCodeEngine.LocateBinary(settings, allowPathSearch: true) is null
                    ? EngineStatus.NeedsSetup("Install Claude Code and sign in.")
                    : EngineStatus.Ready;
            case EngineKind.GoogleCloud:
                return HasNonEmptySecret(SecretKeys.GoogleCloudKey)
                    ? EngineStatus.Ready
                    : EngineStatus.NeedsSetup("Enter a Google Cloud Translation key.");
            case EngineKind.Gemini:
                if (GeminiEngine.GetValidatedKey(Secrets) is null)
                {
                    return EngineStatus.NeedsSetup("Add a Gemini API key from Google AI Studio.");
                }

                return ModelCatalog.TryNormalizeGeminiModelId(settings.GeminiModel, out _)
                    ? EngineStatus.Ready
                    : EngineStatus.NeedsSetup("Enter a valid Gemini model ID.");
            case EngineKind.ApiKey:
                if (string.IsNullOrWhiteSpace(settings.ApiKey.Model))
                {
                    return EngineStatus.NeedsSetup("Choose an API endpoint and model.");
                }

                Uri url;
                try
                {
                    url = SafeHttp.ResolveEndpoint(settings.ApiKey.BaseUrl, "chat/completions");
                }
                catch (EngineException)
                {
                    return EngineStatus.NeedsSetup("Choose an API endpoint and model.");
                }

                if (SafeHttp.IsLoopbackHost(url))
                {
                    return EngineStatus.Ready;
                }

                return HasNonEmptySecret(SecretKeys.ApiKey)
                    ? EngineStatus.Ready
                    : EngineStatus.NeedsSetup("Enter an API key.");
            default:
                return EngineStatus.NeedsSetup("Unknown engine.");
        }
    }

    public Task<IReadOnlyList<string>> FetchAvailableModelsAsync(
        EngineKind kind,
        EngineSettings settings,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(settings);
        return kind switch
        {
            EngineKind.Gemini => GeminiEngine.FetchAvailableModelsAsync(Secrets, _httpClient, ct),
            EngineKind.ChatGpt => ChatGptEngine.FetchAvailableModelsAsync(ChatGptAccount, _httpClient, ct),
            EngineKind.ApiKey => OpenAiCompatibleEngine.FetchAvailableModelsAsync(settings.ApiKey.BaseUrl, Secrets, _httpClient, ct),
            _ => Task.FromResult<IReadOnlyList<string>>([]),
        };
    }

    private bool HasNonEmptySecret(string key) =>
        !string.IsNullOrWhiteSpace(Secrets.GetSecret(key));

    public void Dispose()
    {
        OnDevice.Dispose();
        _localSpeech.Dispose();
        lock (_claudeGate)
        {
            foreach (var cached in _cachedClaudes)
            {
                cached.Engine.Dispose();
            }
            _cachedClaudes.Clear();
        }
    }
}

public sealed class StubChatGptAccount : IChatGptAccount
{
    public bool IsSignedIn { get; set; }

    public Task<bool> IsSignedInAsync(CancellationToken ct = default) => Task.FromResult(IsSignedIn);

    public Task SignInAsync(CancellationToken ct = default)
    {
        IsSignedIn = true;
        return Task.CompletedTask;
    }

    public Task SignOutAsync(CancellationToken ct = default)
    {
        IsSignedIn = false;
        return Task.CompletedTask;
    }
}

public sealed class StubTranslationEngine : IWordAligningEngine, IParagraphBatchEngine
{
    private readonly OnDeviceTranslationEngine _offline = new(useStubs: true);
    private readonly string? _activeScene;

    public EngineKind Kind { get; }
    public string DisplayName { get; }
    public bool IsConfigured { get; init; } = true;

    public StubTranslationEngine(EngineKind kind, string? activeScene = null, string? displayName = null)
    {
        Kind = kind;
        _activeScene = activeScene;
        DisplayName = displayName ?? kind switch
        {
            EngineKind.OnDevice => "Offline Translation",
            EngineKind.ChatGpt => "ChatGPT",
            EngineKind.ApiKey => "API Key",
            EngineKind.ClaudeCode => "Claude Code",
            EngineKind.GoogleCloud => "Google Cloud Translation",
            EngineKind.Gemini => "Gemini",
            _ => "Offline Translation",
        };
    }

    public Task<TranslationAnswer> TranslateWithAlignmentAsync(TranslationRequest request, CancellationToken ct = default) =>
        _offline.TranslateWithAlignmentAsync(request, ct);

    public IAsyncEnumerable<ParagraphAnswer> TranslateBatchAsync(
        IReadOnlyList<TranslationRequest> requests,
        CancellationToken ct = default) =>
        _offline.TranslateBatchAsync(requests, ct);

    public async IAsyncEnumerable<string> TranslateAsync(
        TranslationRequest request,
        [EnumeratorCancellation] CancellationToken ct = default)
    {
        if (string.Equals(_activeScene, "popover-error", StringComparison.OrdinalIgnoreCase) && Kind != EngineKind.OnDevice)
        {
            throw new EngineException(EngineErrorKind.Unauthorized, "Authentication failed. Check your credentials.");
        }

        if (string.Equals(_activeScene, "popover-fallback", StringComparison.OrdinalIgnoreCase) && Kind == EngineKind.GoogleCloud)
        {
            throw new EngineException(EngineErrorKind.Timeout, "Google Cloud Translation timed out.");
        }

        var answer = await _offline.TranslateWithAlignmentAsync(request, ct).ConfigureAwait(false);
        if (Kind.IsAi())
        {
            const int chunkLen = 5;
            for (var i = 0; i < answer.Text.Length; i += chunkLen)
            {
                ct.ThrowIfCancellationRequested();
                await Task.Delay(15, ct).ConfigureAwait(false);
                yield return answer.Text.Substring(i, Math.Min(chunkLen, answer.Text.Length - i));
            }
        }
        else
        {
            await Task.Delay(10, ct).ConfigureAwait(false);
            yield return answer.Text;
        }
    }
}

public sealed class StubEngineProvider : IEngineProvider
{
    public InMemorySecretStore Secrets { get; }
    public StubChatGptAccount ChatGptAccount { get; }
    public string? ActiveScene { get; set; }

    public StubEngineProvider(string? activeScene = null, InMemorySecretStore? secrets = null)
    {
        ActiveScene = activeScene;
        Secrets = secrets ?? new InMemorySecretStore();
        ChatGptAccount = new StubChatGptAccount { IsSignedIn = true };
        Secrets.SetSecret(SecretKeys.GeminiKey, "stub-gemini-preview-key");
        Secrets.SetSecret(SecretKeys.GoogleCloudKey, "stub-google-cloud-preview-key");
        Secrets.SetSecret(SecretKeys.ApiKey, "stub-openai-preview-key");
    }

    public ITranslationEngine GetEngine(EngineKind kind, EngineSettings settings) =>
        new StubTranslationEngine(kind, ActiveScene);

    public async Task<EngineStatus> GetStatusAsync(EngineKind kind, EngineSettings settings, CancellationToken ct = default)
    {
        return kind switch
        {
            EngineKind.OnDevice => EngineStatus.Ready,
            EngineKind.ChatGpt => await ChatGptAccount.IsSignedInAsync(ct).ConfigureAwait(false)
                ? EngineStatus.Ready
                : EngineStatus.NeedsSetup("Sign in with ChatGPT."),
            EngineKind.ClaudeCode => EngineStatus.Ready,
            EngineKind.GoogleCloud => !string.IsNullOrWhiteSpace(Secrets.GetSecret(SecretKeys.GoogleCloudKey))
                ? EngineStatus.Ready
                : EngineStatus.NeedsSetup("Enter a Google Cloud Translation key."),
            EngineKind.Gemini => SecretKeys.IsValidGeminiKey(Secrets.GetSecret(SecretKeys.GeminiKey))
                ? EngineStatus.Ready
                : EngineStatus.NeedsSetup("Add a Gemini API key from Google AI Studio."),
            EngineKind.ApiKey => !string.IsNullOrWhiteSpace(Secrets.GetSecret(SecretKeys.ApiKey))
                ? EngineStatus.Ready
                : EngineStatus.NeedsSetup("Enter an API key."),
            _ => EngineStatus.Ready,
        };
    }
}

public enum EngineTrialPhase
{
    Idle,
    Waiting,
    Streaming,
    Finished,
    Failed,
}

public sealed record EngineTrialProgress(
    EngineTrialPhase Phase,
    string Translation = "",
    int? TimeToFirstTextMs = null,
    int? TotalDurationMs = null,
    EngineErrorKind? ErrorKind = null,
    string? ErrorMessage = null);

public sealed record EngineTrialResult(
    EngineKind Engine,
    string SampleSentence,
    string Translation,
    int TimeToFirstTextMs,
    int TotalDurationMs);

public sealed class EngineTrialRunner
{
    public const string SampleSentence = EngineDefaults.TestSentence;
    public static readonly TimeSpan DefaultFirstPieceTimeout = TimeSpan.FromMilliseconds(EngineDefaults.TrialTimeoutMs);
    public const int MaxOutputBytes = EngineDefaults.TrialMaxOutputBytes;

    private readonly TimeSpan _firstPieceTimeout;

    public EngineTrialRunner(TimeSpan? firstPieceTimeout = null)
    {
        _firstPieceTimeout = firstPieceTimeout ?? DefaultFirstPieceTimeout;
    }

    public Task<EngineTrialResult> RunAsync(
        EngineKind kind,
        IEngineProvider provider,
        EngineSettings settings,
        IProgress<EngineTrialProgress>? progress = null,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(provider);
        ArgumentNullException.ThrowIfNull(settings);

        var engine = provider.GetEngine(kind, settings);
        if (engine.Kind != kind)
        {
            throw new EngineException(EngineErrorKind.Incomplete, "Provider returned a mismatched engine kind.");
        }

        return RunAsync(engine, progress, ct);
    }

    public async Task<EngineTrialResult> RunAsync(
        ITranslationEngine engine,
        IProgress<EngineTrialProgress>? progress = null,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(engine);
        ct.ThrowIfCancellationRequested();

        progress?.Report(new EngineTrialProgress(EngineTrialPhase.Waiting));

        var request = new TranslationRequest(
            Text: SampleSentence,
            SourceLanguage: TargetLanguageRule.English,
            TargetLanguage: TargetLanguageRule.Chinese,
            IsTermLookup: false);

        // WHY: An engine trial must exercise that provider without a cache hit or local fallback.
        var translator = new Translator(
            primary: engine,
            fallback: null,
            firstPieceTimeout: _firstPieceTimeout,
            noFallbackTimeout: _firstPieceTimeout);

        var sw = Stopwatch.StartNew();
        int? firstTextMs = null;
        var sb = new StringBuilder();
        var totalUtf8Bytes = 0;

        try
        {
            await foreach (var ev in translator.TranslateAsync(request, ct).ConfigureAwait(false))
            {
                ct.ThrowIfCancellationRequested();
                if (ev is not TranslationEvent.Piece piece)
                {
                    continue;
                }

                if (firstTextMs is null)
                {
                    firstTextMs = Math.Max(0, (int)sw.ElapsedMilliseconds);
                }

                var pieceBytes = Encoding.UTF8.GetByteCount(piece.Text);
                if (totalUtf8Bytes + pieceBytes > MaxOutputBytes)
                {
                    throw new EngineException(EngineErrorKind.Incomplete, "Trial translation output exceeded maximum allowed size.");
                }

                sb.Append(piece.Text);
                totalUtf8Bytes += pieceBytes;

                progress?.Report(new EngineTrialProgress(
                    Phase: EngineTrialPhase.Streaming,
                    Translation: sb.ToString(),
                    TimeToFirstTextMs: firstTextMs));
            }

            ct.ThrowIfCancellationRequested();
            if (firstTextMs is null || sb.Length == 0)
            {
                throw new EngineException(EngineErrorKind.Incomplete, "The engine returned no text.");
            }

            var totalMs = Math.Max(firstTextMs.Value, (int)sw.ElapsedMilliseconds);
            var finalTranslation = sb.ToString();

            progress?.Report(new EngineTrialProgress(
                Phase: EngineTrialPhase.Finished,
                Translation: finalTranslation,
                TimeToFirstTextMs: firstTextMs.Value,
                TotalDurationMs: totalMs));

            return new EngineTrialResult(
                Engine: engine.Kind,
                SampleSentence: SampleSentence,
                Translation: finalTranslation,
                TimeToFirstTextMs: firstTextMs.Value,
                TotalDurationMs: totalMs);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            progress?.Report(new EngineTrialProgress(EngineTrialPhase.Idle));
            throw;
        }
        catch (Exception ex)
        {
            var mapped = Translator.ReasonFor(ex);
            progress?.Report(new EngineTrialProgress(
                Phase: EngineTrialPhase.Failed,
                ErrorKind: mapped.Kind,
                ErrorMessage: mapped.Message));
            throw mapped;
        }
    }
}
