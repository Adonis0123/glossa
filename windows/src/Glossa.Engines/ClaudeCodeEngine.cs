using System.Diagnostics;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading.Channels;
using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.Engines;

public interface IClaudeProcess : IDisposable
{
    Task SendLineAsync(string jsonLine, CancellationToken ct = default);
    Task<string?> ReadLineAsync(CancellationToken ct = default);
    void Terminate();
}

public interface IClaudeProcessLauncher
{
    IClaudeProcess Launch(string executablePath, IReadOnlyList<string> arguments);
}

public sealed class Win32ClaudeProcessLauncher : IClaudeProcessLauncher
{
    public IClaudeProcess Launch(string executablePath, IReadOnlyList<string> arguments) =>
        new Win32ClaudeProcess(executablePath, arguments);
}

public sealed class Win32ClaudeProcess : IClaudeProcess
{
    private static readonly UTF8Encoding Utf8NoBom = new(encoderShouldEmitUTF8Identifier: false);

    private readonly object _gate = new();
    private readonly Process _process;
    private readonly StringBuilder _stderrSample = new();
    private readonly Task _stderrPump;
    private bool _terminated;
    private bool _disposed;

    public ProcessStartInfo StartInfo => _process.StartInfo;

    public Win32ClaudeProcess(string executablePath, IReadOnlyList<string> arguments)
    {
        var isBatchShim = executablePath.EndsWith(".cmd", StringComparison.OrdinalIgnoreCase) ||
                          executablePath.EndsWith(".bat", StringComparison.OrdinalIgnoreCase);

        var psi = new ProcessStartInfo
        {
            FileName = isBatchShim
                ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "cmd.exe")
                : executablePath,
            WorkingDirectory = Path.GetTempPath(),
            CreateNoWindow = true,
            UseShellExecute = false,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardInputEncoding = Utf8NoBom,
            StandardOutputEncoding = Utf8NoBom,
            StandardErrorEncoding = Utf8NoBom,
        };

        if (isBatchShim)
        {
            // WHY: cmd.exe /s /c strips the outermost quote pair across the entire command string.
            // Without an explicit outer quote pair, a quoted path with spaces at the start and a quoted
            // --system-prompt at the end lose their opening/closing quotes and fail with EXIT=1.
            psi.Arguments = FormatBatchShimArguments(executablePath, arguments);
        }
        else
        {
            foreach (var arg in arguments)
            {
                psi.ArgumentList.Add(arg);
            }
        }

        psi.Environment.Remove("CLAUDECODE");
        psi.Environment["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1";
        var exeDir = Path.GetDirectoryName(executablePath);
        if (!string.IsNullOrEmpty(exeDir))
        {
            var existingPath = psi.Environment.TryGetValue("PATH", out var p) ? p : Environment.GetEnvironmentVariable("PATH");
            psi.Environment["PATH"] = string.IsNullOrEmpty(existingPath) ? exeDir : $"{exeDir}{Path.PathSeparator}{existingPath}";
        }

        _process = new Process { StartInfo = psi };
        try
        {
            if (!_process.Start())
            {
                throw new EngineException(EngineErrorKind.NotConfigured, "Claude Code process failed to start.");
            }
        }
        catch (EngineException)
        {
            throw;
        }
        catch (Exception ex)
        {
            throw new EngineException(EngineErrorKind.NotConfigured, "Install Claude Code and sign in.", ex);
        }

        _stderrPump = Task.Run(async () =>
        {
            try
            {
                var buf = new char[512];
                while (true)
                {
                    var count = await _process.StandardError.ReadAsync(buf, 0, buf.Length).ConfigureAwait(false);
                    if (count <= 0) break;
                    lock (_gate)
                    {
                        var remaining = Math.Max(0, 4096 - _stderrSample.Length);
                        if (remaining > 0)
                        {
                            _stderrSample.Append(buf, 0, Math.Min(count, remaining));
                        }
                    }
                }
            }
            catch
            {
            }
        });
    }

    public static string FormatBatchShimArguments(string executablePath, IReadOnlyList<string> arguments)
    {
        ValidateBatchSafe(executablePath, "Claude Code path");

        var sb = new StringBuilder();
        sb.Append("/d /s /c \"");
        sb.Append('"').Append(executablePath).Append('"');
        foreach (var arg in arguments)
        {
            sb.Append(' ').Append(QuoteBatchArgument(arg));
        }
        sb.Append('"');
        return sb.ToString();
    }

    private static void ValidateBatchSafe(string value, string label)
    {
        // WHY: cmd.exe /c treats quotes, newlines, %, and ! as command delimiters or expansions that cannot be safely escaped in batch shims.
        foreach (var ch in value)
        {
            if (ch is '\0' or '\r' or '\n' or '"' or '%' or '!')
            {
                throw new EngineException(
                    EngineErrorKind.NotConfigured,
                    $"{label} contains characters that cannot run safely through a batch shim.");
            }
        }
    }

    private static string QuoteBatchArgument(string arg)
    {
        if (arg.Length == 0)
        {
            return "\"\"";
        }

        ValidateBatchSafe(arg, "Claude Code argument");

        var needsQuotes = false;
        foreach (var ch in arg)
        {
            if (char.IsWhiteSpace(ch) || ch is '&' or '|' or '<' or '>' or '^' or '(' or ')' or ';' or ',' or '=')
            {
                needsQuotes = true;
                break;
            }
        }

        return needsQuotes ? $"\"{arg}\"" : arg;
    }

    // WHY: Arbitrary stderr can contain user Source Text or secrets. Surface only recognized sanitized diagnostics.
    public static string SafeDiagnostic(string? rawStderr)
    {
        var text = (rawStderr ?? string.Empty).ToLowerInvariant();
        if (text.Contains("node") && (text.Contains("no such file") || text.Contains("not found") || text.Contains("not recognized")))
        {
            return "Claude Code couldn't find Node.js. Install Node.js or choose the native Claude Code binary.";
        }

        if (text.Contains("permission denied") || text.Contains("access is denied"))
        {
            return "Claude Code couldn't run because permission was denied.";
        }

        if (text.Contains("unknown option"))
        {
            return "Claude Code doesn't support this CLI option. Update Claude Code.";
        }

        if (text.Contains("not logged in") || text.Contains("authentication") || text.Contains("login"))
        {
            return "Claude Code authentication failed. Sign in with Claude Code.";
        }

        return "Claude Code exited without returning a result. Check your CLI installation and sign-in.";
    }

    public async Task SendLineAsync(string jsonLine, CancellationToken ct = default)
    {
        lock (_gate)
        {
            if (_terminated || _process.HasExited)
            {
                throw new EngineException(EngineErrorKind.Network, "Claude Code stopped.");
            }
        }

        try
        {
            await _process.StandardInput.WriteAsync(jsonLine.AsMemory(), ct).ConfigureAwait(false);
            await _process.StandardInput.WriteAsync("\n".AsMemory(), ct).ConfigureAwait(false);
            await _process.StandardInput.FlushAsync(ct).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            throw;
        }
        catch (Exception ex)
        {
            throw new EngineException(EngineErrorKind.Network, "Claude Code stopped.", ex);
        }
    }

    public async Task<string?> ReadLineAsync(CancellationToken ct = default)
    {
        string? line;
        try
        {
            line = await _process.StandardOutput.ReadLineAsync(ct).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            Terminate();
            throw;
        }
        catch (Exception ex)
        {
            throw new EngineException(EngineErrorKind.Network, GetDiagnosticMessage(), ex);
        }

        if (line is null)
        {
            try
            {
                await _stderrPump.WaitAsync(TimeSpan.FromMilliseconds(100), CancellationToken.None).ConfigureAwait(false);
            }
            catch
            {
            }

            throw new EngineException(EngineErrorKind.Network, GetDiagnosticMessage());
        }

        if (Encoding.UTF8.GetByteCount(line) > EngineDefaults.ClaudeMaxEventBytes)
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "Claude event too large.");
        }

        return line;
    }

    private string GetDiagnosticMessage()
    {
        lock (_gate)
        {
            return SafeDiagnostic(_stderrSample.ToString());
        }
    }

    public void Terminate()
    {
        // WHY: Serialize termination and disposal so Kill(entireProcessTree: true) never races against _process.Dispose().
        lock (_gate)
        {
            TerminateLocked();
        }
    }

    public void Dispose()
    {
        lock (_gate)
        {
            TerminateLocked();
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            _process.Dispose();
        }
    }

    private void TerminateLocked()
    {
        if (_terminated || _disposed)
        {
            return;
        }

        _terminated = true;

        try
        {
            _process.StandardInput.Close();
        }
        catch
        {
        }

        try
        {
            if (!_process.HasExited)
            {
                _process.Kill(entireProcessTree: true);
            }
        }
        catch
        {
        }
    }
}

public enum ClaudeEventKind
{
    Ignored,
    Text,
    Done,
}

public readonly record struct ClaudeStreamEvent(ClaudeEventKind Kind, string? Text = null, string? SessionId = null)
{
    public static ClaudeStreamEvent Parse(string jsonLine)
    {
        JsonDocument doc;
        try
        {
            doc = JsonDocument.Parse(jsonLine);
        }
        catch (JsonException ex)
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "Malformed Claude event.", ex);
        }

        using (doc)
        {
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
            {
                throw new EngineException(EngineErrorKind.InvalidResponse, "Malformed Claude event object.");
            }

            var type = root.TryGetProperty("type", out var typeProp) && typeProp.ValueKind == JsonValueKind.String
                ? typeProp.GetString()
                : null;

            if (type is "assistant" or "result")
            {
                if (root.TryGetProperty("aborted", out var abortedProp) && abortedProp.ValueKind == JsonValueKind.True)
                {
                    throw new EngineException(EngineErrorKind.Incomplete, "Claude Code turn was aborted.");
                }

                string? stopReason = null;
                if (root.TryGetProperty("message", out var msgObj) &&
                    msgObj.ValueKind == JsonValueKind.Object &&
                    msgObj.TryGetProperty("stop_reason", out var msgStop) &&
                    msgStop.ValueKind == JsonValueKind.String)
                {
                    stopReason = msgStop.GetString();
                }
                else if (root.TryGetProperty("stop_reason", out var rootStop) &&
                         rootStop.ValueKind == JsonValueKind.String)
                {
                    stopReason = rootStop.GetString();
                }

                if (!string.IsNullOrEmpty(stopReason))
                {
                    switch (stopReason)
                    {
                        case "end_turn" or "stop_sequence":
                            break;
                        case "refusal":
                            throw new EngineException(EngineErrorKind.ContentBlocked, "Claude Code refused to translate this content.");
                        default:
                            throw new EngineException(EngineErrorKind.Incomplete, $"Claude Code stopped early ({stopReason}).");
                    }
                }
            }

            if (type == "result")
            {
                if (root.TryGetProperty("is_error", out var errProp) && errProp.ValueKind == JsonValueKind.True)
                {
                    throw new EngineException(EngineErrorKind.Network, "Claude Code returned an error.");
                }

                var sessionId = root.TryGetProperty("session_id", out var sidProp) && sidProp.ValueKind == JsonValueKind.String
                    ? sidProp.GetString()
                    : null;
                return new ClaudeStreamEvent(ClaudeEventKind.Done, SessionId: sessionId);
            }

            if (type == "stream_event" &&
                root.TryGetProperty("event", out var evObj) && evObj.ValueKind == JsonValueKind.Object &&
                evObj.TryGetProperty("type", out var evType) && evType.GetString() == "content_block_delta" &&
                evObj.TryGetProperty("delta", out var deltaObj) && deltaObj.ValueKind == JsonValueKind.Object &&
                deltaObj.TryGetProperty("type", out var deltaType) && deltaType.GetString() == "text_delta" &&
                deltaObj.TryGetProperty("text", out var textProp) && textProp.ValueKind == JsonValueKind.String &&
                !string.IsNullOrEmpty(textProp.GetString()))
            {
                return new ClaudeStreamEvent(ClaudeEventKind.Text, Text: textProp.GetString());
            }

            return new ClaudeStreamEvent(ClaudeEventKind.Ignored);
        }
    }
}

public sealed class ClaudeCodeEngine : IImageTranslationEngine, IParagraphBatchEngine, IDisposable
{
    private static readonly object BinaryCacheGate = new();
    private static string? CachedBinaryPath;
    private static DateTimeOffset? LastBinarySearchAt;

    private readonly SemaphoreSlim _workerLock = new(1, 1);
    private readonly EngineSettings _settings;
    private readonly IClaudeProcessLauncher _launcher;
    private readonly int _requestLimit;
    private readonly TimeSpan _turnTimeout;

    private IClaudeProcess? _process;
    private int _requestCount;
    private int _disposed;

    public EngineKind Kind => EngineKind.ClaudeCode;
    public string DisplayName => "Claude Code";
    public bool IsConfigured => LocateBinary(_settings, allowPathSearch: true) is not null;
    public bool SupportsImageInput => true;

    public ClaudeCodeEngine(
        EngineSettings settings,
        IClaudeProcessLauncher? launcher = null,
        int requestLimit = EngineDefaults.ClaudeCodeRequestLimit,
        TimeSpan? turnTimeout = null,
        bool prewarm = false)
    {
        _settings = settings ?? throw new ArgumentNullException(nameof(settings));
        _launcher = launcher ?? new Win32ClaudeProcessLauncher();
        _requestLimit = Math.Max(1, requestLimit);
        _turnTimeout = turnTimeout ?? TimeSpan.FromSeconds(EngineDefaults.ClaudeTurnTimeoutSeconds);

        if (prewarm)
        {
            _ = Task.Run(PrewarmAsync);
        }
    }

    public static string ValidateModelName(string? model)
    {
        if (string.IsNullOrWhiteSpace(model))
        {
            return EngineDefaults.DefaultClaudeCodeModel;
        }

        var trimmed = model.Trim();
        if (trimmed.Length > 128 || trimmed[0] == '-')
        {
            throw new EngineException(EngineErrorKind.NotConfigured, "Enter a valid Claude Code model name.");
        }

        var basePart = trimmed.AsSpan();
        var bracketIdx = basePart.IndexOf('[');
        if (bracketIdx >= 0)
        {
            var suffix = basePart[bracketIdx..];
            // WHY: Allow documented context-window suffixes such as claude-opus-4-6[1m] without permitting arbitrary brackets.
            if (bracketIdx == 0 || suffix.Length < 4 || suffix[^1] != ']')
            {
                throw new EngineException(EngineErrorKind.NotConfigured, "Enter a valid Claude Code model name.");
            }

            var unit = suffix[^2];
            if (unit is not ('k' or 'K' or 'm' or 'M'))
            {
                throw new EngineException(EngineErrorKind.NotConfigured, "Enter a valid Claude Code model name.");
            }

            var digits = suffix[1..^2];
            if (digits.IsEmpty)
            {
                throw new EngineException(EngineErrorKind.NotConfigured, "Enter a valid Claude Code model name.");
            }

            foreach (var d in digits)
            {
                if (d is < '0' or > '9')
                {
                    throw new EngineException(EngineErrorKind.NotConfigured, "Enter a valid Claude Code model name.");
                }
            }

            basePart = basePart[..bracketIdx];
        }

        foreach (var ch in basePart)
        {
            var valid = (ch is >= 'a' and <= 'z') ||
                        (ch is >= 'A' and <= 'Z') ||
                        (ch is >= '0' and <= '9') ||
                        ch is '.' or '-' or '_' or ':' or '/' or '@';
            if (!valid)
            {
                throw new EngineException(EngineErrorKind.NotConfigured, "Enter a valid Claude Code model name.");
            }
        }

        return trimmed;
    }

    public static IReadOnlyList<string> BuildCliArguments(string model) =>
    [
        "-p",
        "--input-format", "stream-json",
        "--output-format", "stream-json",
        "--verbose",
        "--include-partial-messages",
        "--model", ValidateModelName(model),
        "--tools", "",
        "--strict-mcp-config",
        "--setting-sources", "",
        "--system-prompt", EngineDefaults.ClaudeSystemPrompt,
        "--exclude-dynamic-system-prompt-sections",
        "--no-session-persistence",
    ];

    public static string? LocateBinary(EngineSettings settings, bool allowPathSearch = true)
    {
        if (!string.IsNullOrWhiteSpace(settings.ClaudeCodePath))
        {
            var custom = settings.ClaudeCodePath.Trim();
            return File.Exists(custom) ? custom : null;
        }

        var userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);

        string[] standardCandidates =
        [
            Path.Combine(userProfile, ".local", "bin", "claude.exe"),
            Path.Combine(userProfile, ".claude", "local", "claude.exe"),
            Path.Combine(localAppData, "Programs", "claude", "claude.exe"),
            Path.Combine(localAppData, "AnthropicClaude", "claude.exe"),
            Path.Combine(appData, "npm", "claude.cmd"),
        ];

        foreach (var candidate in standardCandidates)
        {
            if (!string.IsNullOrEmpty(candidate) && File.Exists(candidate))
            {
                return candidate;
            }
        }

        lock (BinaryCacheGate)
        {
            if (CachedBinaryPath is not null && File.Exists(CachedBinaryPath))
            {
                return CachedBinaryPath;
            }
        }

        if (!allowPathSearch)
        {
            return null;
        }

        lock (BinaryCacheGate)
        {
            if (LastBinarySearchAt is { } last && (DateTimeOffset.UtcNow - last) < TimeSpan.FromSeconds(30))
            {
                return CachedBinaryPath is not null && File.Exists(CachedBinaryPath) ? CachedBinaryPath : null;
            }

            LastBinarySearchAt = DateTimeOffset.UtcNow;
        }

        var found = SearchPathEnvironment();
        lock (BinaryCacheGate)
        {
            CachedBinaryPath = found;
        }

        return found;
    }

    private static string? SearchPathEnvironment()
    {
        var pathEnv = Environment.GetEnvironmentVariable("PATH");
        if (string.IsNullOrWhiteSpace(pathEnv))
        {
            return null;
        }

        string[] names = ["claude.exe", "claude.cmd"];
        foreach (var dir in pathEnv.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            foreach (var name in names)
            {
                try
                {
                    var full = Path.Combine(dir, name);
                    if (File.Exists(full))
                    {
                        return full;
                    }
                }
                catch
                {
                }
            }
        }

        return null;
    }

    public async Task PrewarmAsync()
    {
        if (Volatile.Read(ref _disposed) != 0) return;
        try
        {
            await _workerLock.WaitAsync().ConfigureAwait(false);
            try
            {
                EnsureProcessStarted();
                if (Volatile.Read(ref _process) is { } proc)
                {
                    await RunTurnAsync(EngineDefaults.ClaudeClearCommand, proc, outputWriter: null, _turnTimeout).ConfigureAwait(false);
                }
            }
            catch
            {
                StopProcess();
            }
            finally
            {
                _workerLock.Release();
            }
        }
        catch
        {
        }
    }

    public async IAsyncEnumerable<string> TranslateAsync(
        TranslationRequest request,
        [EnumeratorCancellation] CancellationToken ct = default)
    {
        ObjectDisposedException.ThrowIf(Volatile.Read(ref _disposed) != 0, this);

        // WHY: Canceling a queued request must not interrupt the active process.
        ct.ThrowIfCancellationRequested();
        ObjectDisposedException.ThrowIf(Volatile.Read(ref _disposed) != 0, this);
        await _workerLock.WaitAsync(ct).ConfigureAwait(false);
        Task? turnTask = null;
        CancellationTokenSource? turnCts = null;
        IClaudeProcess? activeProcess = null;
        var turnCompleted = false;
        var releaseDeferred = false;
        try
        {
            ct.ThrowIfCancellationRequested();
            ObjectDisposedException.ThrowIf(Volatile.Read(ref _disposed) != 0, this);

            EnsureProcessStarted();
            var proc = Volatile.Read(ref _process) ?? throw new EngineException(EngineErrorKind.Network, "Claude Code could not start.");
            activeProcess = proc;

            var jsonSource = JsonSerializer.Serialize(request.Text);
            var prompt = EngineDefaults.FormatClaudeTurnPrompt(SafeHttp.BuildInstructions(request), jsonSource);

            var channel = Channel.CreateUnbounded<string>();
            turnCts = new CancellationTokenSource();
            var turnToken = turnCts.Token;

            // WHY: Drain both turns to keep the next request from reading a previous reply.
            turnTask = Task.Run(async () =>
            {
                try
                {
                    var previousSession = await RunTurnAsync(prompt, proc, channel.Writer, _turnTimeout, turnToken).ConfigureAwait(false);
                    channel.Writer.TryComplete();
                    var clearedSession = await RunTurnAsync(EngineDefaults.ClaudeClearCommand, proc, outputWriter: null, _turnTimeout, turnToken).ConfigureAwait(false);
                    if (string.IsNullOrEmpty(clearedSession) || clearedSession == previousSession)
                    {
                        throw new EngineException(
                            EngineErrorKind.InvalidResponse,
                            "Claude Code did not reset the conversation. Update Claude Code.");
                    }

                    if (Interlocked.Increment(ref _requestCount) >= _requestLimit)
                    {
                        StopProcess(proc);
                    }
                }
                catch (Exception ex)
                {
                    StopProcess(proc);
                    channel.Writer.TryComplete(ex);
                    throw;
                }
            }, CancellationToken.None);

            while (await channel.Reader.WaitToReadAsync(ct).ConfigureAwait(false))
            {
                while (channel.Reader.TryRead(out var piece))
                {
                    ct.ThrowIfCancellationRequested();
                    yield return piece;
                }
            }

            await turnTask.WaitAsync(ct).ConfigureAwait(false);
            turnCompleted = true;
        }
        finally
        {
            if (turnTask is not null && !turnCompleted)
            {
                // WHY: Terminate the abandoned subprocess and hold the worker lock until the background turn exits cleanly.
                turnCts?.Cancel();
                StopProcess(activeProcess);
                var ownedCts = turnCts;
                releaseDeferred = true;
                _ = turnTask.ContinueWith(
                    t =>
                    {
                        _ = t.Exception;
                        ownedCts?.Dispose();
                        _workerLock.Release();
                    },
                    CancellationToken.None,
                    TaskContinuationOptions.ExecuteSynchronously,
                    TaskScheduler.Default);
            }

            if (!releaseDeferred)
            {
                turnCts?.Dispose();
                _workerLock.Release();
            }
        }
    }

    public static JsonArray BuildImageContentBlocks(
        ImagePayload image,
        IReadOnlyList<ImageParagraphInput> paragraphs) =>
        new()
        {
            new JsonObject
            {
                ["type"] = "image",
                ["source"] = new JsonObject
                {
                    ["type"] = "base64",
                    ["media_type"] = image.MimeType,
                    ["data"] = Convert.ToBase64String(image.Bytes),
                },
            },
            new JsonObject
            {
                ["type"] = "text",
                ["text"] = "Override the plain-text output format for this multimodal image request and return ONLY the requested JSON object.\n\n" +
                           ImageVisionProtocol.BuildSystemPrompt() + "\n\n" +
                           ImageVisionProtocol.BuildUserPrompt(paragraphs, image.PixelWidth, image.PixelHeight),
            },
        };

    public async IAsyncEnumerable<ParagraphAnswer> TranslateBatchAsync(
        IReadOnlyList<TranslationRequest> requests,
        [EnumeratorCancellation] CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(requests);
        if (requests.Count == 0)
        {
            yield break;
        }

        var prompt =
            "Override the plain-text output format for this batch request and output ONLY NDJSON lines.\n\n" +
            TextBatchTranslationProtocol.BuildSystemPrompt(requests[0].TargetLanguage, TextBatchTranslationProtocol.ResolveBatchSourceLanguage(requests)) + "\n\n" +
            TextBatchTranslationProtocol.BuildUserPrompt(requests);

        var scanner = new IncrementalJsonObjectScanner();
        var seen = new HashSet<int>();
        await foreach (var piece in StreamRawTurnAsync(prompt, ct).ConfigureAwait(false))
        {
            foreach (var objJson in scanner.Append(piece))
            {
                if (TextBatchTranslationProtocol.TryParseItem(objJson, requests.Count, out var ans) && seen.Add(ans.Index))
                {
                    yield return ans;
                }
            }
        }
    }

    public async IAsyncEnumerable<ImageParagraphTranslation> StreamImageParagraphsAsync(
        ImagePayload image,
        IReadOnlyList<ImageParagraphInput> paragraphs,
        [EnumeratorCancellation] CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(image);
        ArgumentNullException.ThrowIfNull(paragraphs);
        if (paragraphs.Count == 0)
        {
            yield break;
        }

        var contentBlocks = BuildImageContentBlocks(image, paragraphs);
        var expectedByIndex = paragraphs.ToDictionary(p => p.Index);
        var seen = new HashSet<int>();
        var scanner = new IncrementalJsonObjectScanner();
        var rawBuffer = new StringBuilder();
        var totalBytes = 0;

        await foreach (var piece in StreamRawTurnAsync(contentBlocks, ct).ConfigureAwait(false))
        {
            ImageVisionProtocol.AppendBounded(rawBuffer, ref totalBytes, piece);
            foreach (var objJson in scanner.Append(piece))
            {
                if (ImageVisionProtocol.TryParseStreamingItem(objJson, expectedByIndex, seen, out var item))
                {
                    yield return item;
                }
            }
        }

        if (seen.Count == 0)
        {
            foreach (var fallbackItem in ImageVisionProtocol.ParseResponse(rawBuffer.ToString(), paragraphs))
            {
                yield return fallbackItem;
            }
        }
    }

    public async Task<IReadOnlyList<ImageParagraphTranslation>> TranslateImageParagraphsAsync(
        ImagePayload image,
        IReadOnlyList<ImageParagraphInput> paragraphs,
        CancellationToken ct = default)
    {
        var results = new List<ImageParagraphTranslation>(paragraphs.Count);
        await foreach (var item in StreamImageParagraphsAsync(image, paragraphs, ct).ConfigureAwait(false))
        {
            results.Add(item);
        }

        return results;
    }

    private async IAsyncEnumerable<string> StreamRawTurnAsync(
        object payload,
        [EnumeratorCancellation] CancellationToken ct)
    {
        ct.ThrowIfCancellationRequested();
        ObjectDisposedException.ThrowIf(Volatile.Read(ref _disposed) != 0, this);
        await _workerLock.WaitAsync(ct).ConfigureAwait(false);
        Task? turnTask = null;
        CancellationTokenSource? turnCts = null;
        IClaudeProcess? activeProcess = null;
        var turnCompleted = false;
        var releaseDeferred = false;
        try
        {
            ct.ThrowIfCancellationRequested();
            ObjectDisposedException.ThrowIf(Volatile.Read(ref _disposed) != 0, this);

            EnsureProcessStarted();
            var proc = Volatile.Read(ref _process) ?? throw new EngineException(EngineErrorKind.Network, "Claude Code could not start.");
            activeProcess = proc;

            var channel = Channel.CreateUnbounded<string>();
            turnCts = new CancellationTokenSource();
            var turnToken = turnCts.Token;

            turnTask = Task.Run(async () =>
            {
                try
                {
                    var previousSession = payload is JsonArray blocks
                        ? await RunTurnAsync(blocks, proc, channel.Writer, _turnTimeout, turnToken).ConfigureAwait(false)
                        : await RunTurnAsync((string)payload, proc, channel.Writer, _turnTimeout, turnToken).ConfigureAwait(false);
                    channel.Writer.TryComplete();
                    var clearedSession = await RunTurnAsync(EngineDefaults.ClaudeClearCommand, proc, outputWriter: null, _turnTimeout, turnToken).ConfigureAwait(false);
                    if (string.IsNullOrEmpty(clearedSession) || clearedSession == previousSession)
                    {
                        throw new EngineException(
                            EngineErrorKind.InvalidResponse,
                            "Claude Code did not reset the conversation. Update Claude Code.");
                    }

                    if (Interlocked.Increment(ref _requestCount) >= _requestLimit)
                    {
                        StopProcess(proc);
                    }
                }
                catch (Exception ex)
                {
                    StopProcess(proc);
                    channel.Writer.TryComplete(ex);
                    throw;
                }
            }, CancellationToken.None);

            while (await channel.Reader.WaitToReadAsync(ct).ConfigureAwait(false))
            {
                while (channel.Reader.TryRead(out var piece))
                {
                    ct.ThrowIfCancellationRequested();
                    yield return piece;
                }
            }

            await turnTask.WaitAsync(ct).ConfigureAwait(false);
            turnCompleted = true;
        }
        finally
        {
            if (turnTask is not null && !turnCompleted)
            {
                turnCts?.Cancel();
                StopProcess(activeProcess);
                var ownedCts = turnCts;
                releaseDeferred = true;
                _ = turnTask.ContinueWith(
                    t =>
                    {
                        _ = t.Exception;
                        ownedCts?.Dispose();
                        _workerLock.Release();
                    },
                    CancellationToken.None,
                    TaskContinuationOptions.ExecuteSynchronously,
                    TaskScheduler.Default);
            }

            if (!releaseDeferred)
            {
                turnCts?.Dispose();
                _workerLock.Release();
            }
        }
    }

    private void EnsureProcessStarted()
    {
        ObjectDisposedException.ThrowIf(Volatile.Read(ref _disposed) != 0, this);
        if (Volatile.Read(ref _process) is not null)
        {
            return;
        }

        var path = LocateBinary(_settings);
        if (string.IsNullOrEmpty(path))
        {
            throw new EngineException(EngineErrorKind.NotConfigured, "Install Claude Code and sign in.");
        }

        var launched = _launcher.Launch(path, BuildCliArguments(_settings.ClaudeCodeModel));
        if (Volatile.Read(ref _disposed) != 0)
        {
            try
            {
                launched.Terminate();
                launched.Dispose();
            }
            catch
            {
            }

            throw new ObjectDisposedException(nameof(ClaudeCodeEngine));
        }

        Volatile.Write(ref _process, launched);
        Volatile.Write(ref _requestCount, 0);
    }

    private void StopProcess(IClaudeProcess? expected = null)
    {
        IClaudeProcess? proc;
        if (expected is null)
        {
            proc = Interlocked.Exchange(ref _process, null);
        }
        else
        {
            proc = ReferenceEquals(Interlocked.CompareExchange(ref _process, null, expected), expected)
                ? expected
                : null;
        }

        if (proc is not null)
        {
            Volatile.Write(ref _requestCount, 0);
            try
            {
                proc.Terminate();
                proc.Dispose();
            }
            catch
            {
            }
        }
    }

    private static Task<string?> RunTurnAsync(
        string content,
        IClaudeProcess process,
        ChannelWriter<string>? outputWriter,
        TimeSpan timeout,
        CancellationToken ct = default) =>
        RunTurnAsync(JsonValue.Create(content)!, process, outputWriter, timeout, ct);

    private static async Task<string?> RunTurnAsync(
        JsonNode contentNode,
        IClaudeProcess process,
        ChannelWriter<string>? outputWriter,
        TimeSpan timeout,
        CancellationToken ct = default)
    {
        var userFrame = new JsonObject
        {
            ["type"] = "user",
            ["message"] = new JsonObject
            {
                ["role"] = "user",
                ["content"] = contentNode,
            },
        }.ToJsonString();

        using var timeoutCts = new CancellationTokenSource(timeout);
        using var linkedCts = CancellationTokenSource.CreateLinkedTokenSource(ct, timeoutCts.Token);
        try
        {
            await process.SendLineAsync(userFrame, linkedCts.Token).ConfigureAwait(false);
            while (true)
            {
                var line = await process.ReadLineAsync(linkedCts.Token).ConfigureAwait(false);
                if (line is null)
                {
                    throw new EngineException(EngineErrorKind.InvalidResponse, "Claude Code exited without a result.");
                }

                var ev = ClaudeStreamEvent.Parse(line);
                switch (ev.Kind)
                {
                    case ClaudeEventKind.Text when ev.Text is not null:
                        outputWriter?.TryWrite(ev.Text);
                        break;
                    case ClaudeEventKind.Done:
                        return ev.SessionId;
                }
            }
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested && timeoutCts.IsCancellationRequested)
        {
            process.Terminate();
            throw new EngineException(EngineErrorKind.Timeout, "Claude Code timed out.");
        }
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0)
        {
            return;
        }

        StopProcess();
    }
}
