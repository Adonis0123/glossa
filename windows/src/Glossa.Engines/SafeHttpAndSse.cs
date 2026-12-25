using System.Net;
using System.Net.Http.Headers;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.Engines;

public enum SseFormat
{
    Completions,
    Responses,
    Gemini,
}

// WHY: A network chunk can end in the middle of a UTF-8 scalar or a server-sent event.
public sealed class SseParser
{
    private static readonly UTF8Encoding StrictUtf8 = new(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: true);

    private readonly List<byte> _buffer = new(4096);
    private readonly List<string> _eventLines = new(4);
    private int _eventBytes;
    private bool _hasText;

    public SseFormat Format { get; }
    public bool Completed { get; private set; }

    public SseParser(SseFormat format = SseFormat.Completions)
    {
        Format = format;
    }

    public IReadOnlyList<string> Append(ReadOnlySpan<byte> chunk)
    {
        if (Completed || chunk.IsEmpty)
        {
            return [];
        }

        if (_buffer.Count + chunk.Length > EngineDefaults.SseMaxBufferBytes)
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "SSE line too large.");
        }

        var hasNewline = false;
        foreach (var b in chunk)
        {
            _buffer.Add(b);
            if (b == (byte)'\n')
            {
                hasNewline = true;
            }
        }

        if (!hasNewline)
        {
            return [];
        }

        var output = new List<string>();
        var readOffset = 0;

        while (readOffset < _buffer.Count)
        {
            var nlIndex = _buffer.IndexOf((byte)'\n', readOffset);
            if (nlIndex < 0)
            {
                break;
            }

            var lineLength = nlIndex - readOffset;
            var lineBytes = new byte[lineLength];
            _buffer.CopyTo(readOffset, lineBytes, 0, lineLength);
            readOffset = nlIndex + 1;

            string line;
            try
            {
                line = StrictUtf8.GetString(lineBytes);
            }
            catch (DecoderFallbackException ex)
            {
                throw new EngineException(EngineErrorKind.InvalidResponse, "Invalid UTF-8 in SSE stream.", ex);
            }

            if (line.EndsWith('\r'))
            {
                line = line[..^1];
            }

            if (line.Length == 0)
            {
                var piece = FlushEvent();
                _eventLines.Clear();
                _eventBytes = 0;
                if (!string.IsNullOrEmpty(piece))
                {
                    output.Add(piece);
                }

                if (Completed)
                {
                    _buffer.Clear();
                    return output;
                }
            }
            else if (line.StartsWith("data:", StringComparison.Ordinal))
            {
                var value = line.AsSpan(5);
                if (value.Length > 0 && value[0] == ' ')
                {
                    value = value[1..];
                }

                var valueStr = value.ToString();
                _eventBytes += Encoding.UTF8.GetByteCount(valueStr);
                if (_eventBytes >= EngineDefaults.SseMaxBufferBytes)
                {
                    throw new EngineException(EngineErrorKind.InvalidResponse, "SSE event too large.");
                }

                _eventLines.Add(valueStr);
            }
        }

        if (readOffset > 0)
        {
            _buffer.RemoveRange(0, readOffset);
        }

        return output;
    }

    public void CompleteStream()
    {
        if (!Completed)
        {
            throw new EngineException(EngineErrorKind.Incomplete, "SSE stream ended before completion.");
        }
    }

    private string? FlushEvent()
    {
        if (_eventLines.Count == 0)
        {
            return null;
        }

        var payload = string.Join("\n", _eventLines);
        if (payload == "[DONE]")
        {
            if (Format != SseFormat.Completions)
            {
                throw new EngineException(EngineErrorKind.Incomplete, "Unexpected [DONE] sentinel.");
            }

            Completed = true;
            return null;
        }

        JsonDocument doc;
        try
        {
            doc = JsonDocument.Parse(payload);
        }
        catch (JsonException ex)
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "Malformed SSE data.", ex);
        }

        using (doc)
        {
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
            {
                throw new EngineException(EngineErrorKind.InvalidResponse, "Malformed SSE JSON object.");
            }

            return Format switch
            {
                SseFormat.Gemini => ParseGeminiFrame(root),
                SseFormat.Responses => ParseResponsesFrame(root),
                _ => ParseCompletionsFrame(root),
            };
        }
    }

    private string? ParseGeminiFrame(JsonElement root)
    {
        var (text, finished) = GeminiEngine.ParseEvent(root);
        if (!_hasText && !string.IsNullOrWhiteSpace(text))
        {
            _hasText = true;
        }

        if (finished && !_hasText)
        {
            throw new EngineException(EngineErrorKind.Incomplete, "Gemini finished without returning translation text.");
        }

        Completed = finished;
        return text;
    }

    private string? ParseResponsesFrame(JsonElement root)
    {
        var type = root.TryGetProperty("type", out var typeProp) && typeProp.ValueKind == JsonValueKind.String
            ? typeProp.GetString()
            : null;

        switch (type)
        {
            case "response.output_text.delta":
                return root.TryGetProperty("delta", out var deltaProp) && deltaProp.ValueKind == JsonValueKind.String
                    ? deltaProp.GetString()
                    : null;
            case "response.completed":
                Completed = true;
                return null;
            case "response.refusal.delta":
            case "response.refusal.done":
                throw new EngineException(EngineErrorKind.ContentBlocked, "The model refused to translate this content.");
            case "response.incomplete":
                throw new EngineException(EngineErrorKind.Incomplete, "The translation response was incomplete.");
            case "response.failed":
            case "error":
                throw new EngineException(EngineErrorKind.InvalidResponse, "Responses request failed.");
            default:
                return null;
        }
    }

    private static string? ParseCompletionsFrame(JsonElement root)
    {
        if (root.TryGetProperty("error", out var errProp) && errProp.ValueKind != JsonValueKind.Null)
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "Provider returned a stream error.");
        }

        if (!root.TryGetProperty("choices", out var choicesProp) || choicesProp.ValueKind != JsonValueKind.Array)
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "Missing choices in completions event.");
        }

        if (choicesProp.GetArrayLength() == 0)
        {
            return null;
        }

        var first = choicesProp[0];
        if (first.TryGetProperty("finish_reason", out var reasonProp) &&
            reasonProp.ValueKind == JsonValueKind.String)
        {
            var reason = reasonProp.GetString();
            if (!string.IsNullOrEmpty(reason) && reason != "stop")
            {
                throw reason == "content_filter"
                    ? new EngineException(EngineErrorKind.ContentBlocked, "Content blocked by provider filter.")
                    : new EngineException(EngineErrorKind.Incomplete, "Translation output was truncated.");
            }
        }

        if (!first.TryGetProperty("delta", out var delta) || delta.ValueKind != JsonValueKind.Object)
        {
            return null;
        }

        if (delta.TryGetProperty("refusal", out var refusalProp) &&
            refusalProp.ValueKind == JsonValueKind.String &&
            !string.IsNullOrEmpty(refusalProp.GetString()))
        {
            throw new EngineException(EngineErrorKind.ContentBlocked, "The model refused to translate this content.");
        }

        return delta.TryGetProperty("content", out var contentProp) && contentProp.ValueKind == JsonValueKind.String
            ? contentProp.GetString()
            : null;
    }
}

public static class SafeHttp
{
    public static SocketsHttpHandler CreateNoRedirectHandler() => new()
    {
        // WHY: Never forward Source Text or credentials to a redirect destination.
        AllowAutoRedirect = false,
        AutomaticDecompression = DecompressionMethods.GZip | DecompressionMethods.Deflate,
        UseCookies = false,
        // WHY: Keep TLS/HTTP2 sockets warm between F8 presses so translation does not pay a cold handshake every minute.
        PooledConnectionIdleTimeout = TimeSpan.FromMinutes(5),
        PooledConnectionLifetime = TimeSpan.FromMinutes(15),
        KeepAlivePingPolicy = HttpKeepAlivePingPolicy.Always,
        KeepAlivePingDelay = TimeSpan.FromSeconds(30),
        KeepAlivePingTimeout = TimeSpan.FromSeconds(10),
        EnableMultipleHttp2Connections = true,
    };

    public static HttpClient CreateClient(HttpMessageHandler? handler = null, bool disposeHandler = true)
    {
        var client = new HttpClient(handler ?? CreateNoRedirectHandler(), disposeHandler)
        {
            Timeout = TimeSpan.FromSeconds(EngineDefaults.HttpRequestTimeoutSeconds),
            DefaultRequestVersion = HttpVersion.Version20,
            DefaultVersionPolicy = HttpVersionPolicy.RequestVersionOrLower,
        };
        return client;
    }

    // WHY: Pre-establish DNS + TCP + TLS/HTTP2 to the active API host off the F8 hot path with zero credentials or quota usage.
    public static async Task PrewarmOriginAsync(HttpClient client, Uri origin, CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(client);
        ArgumentNullException.ThrowIfNull(origin);

        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(TimeSpan.FromSeconds(4));
        try
        {
            var root = new UriBuilder(origin.Scheme, origin.DnsSafeHost, origin.Port, "/").Uri;
            using var req = new HttpRequestMessage(HttpMethod.Head, root)
            {
                Version = HttpVersion.Version20,
                VersionPolicy = HttpVersionPolicy.RequestVersionOrLower,
            };
            using var _ = await client.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, cts.Token).ConfigureAwait(false);
        }
        catch
        {
        }
    }

    public static bool IsLoopbackHost(string? host)
    {
        if (string.IsNullOrWhiteSpace(host))
        {
            return false;
        }

        var normalized = host.Trim();
        if (normalized.StartsWith('[') && normalized.EndsWith(']'))
        {
            normalized = normalized[1..^1];
        }

        return normalized.Equals("localhost", StringComparison.OrdinalIgnoreCase) ||
               normalized is "127.0.0.1" or "::1";
    }

    public static bool IsLoopbackHost(Uri uri) => IsLoopbackHost(uri.DnsSafeHost);

    public static Uri ResolveEndpoint(string baseUrl, string relativePath)
    {
        if (string.IsNullOrWhiteSpace(baseUrl) ||
            !Uri.TryCreate(baseUrl.Trim(), UriKind.Absolute, out var uri) ||
            string.IsNullOrEmpty(uri.DnsSafeHost) ||
            !string.IsNullOrEmpty(uri.UserInfo) ||
            !string.IsNullOrEmpty(uri.Query) ||
            !string.IsNullOrEmpty(uri.Fragment))
        {
            throw new EngineException(EngineErrorKind.NotConfigured, "Use an HTTPS endpoint or a local HTTP server.");
        }

        var scheme = uri.Scheme.ToLowerInvariant();
        var allowed = scheme == "https" || (scheme == "http" && IsLoopbackHost(uri));
        if (!allowed)
        {
            throw new EngineException(EngineErrorKind.NotConfigured, "Use an HTTPS endpoint or a local HTTP server.");
        }

        var builder = new UriBuilder(uri);
        var basePath = builder.Path.TrimEnd('/');
        var subPath = relativePath.TrimStart('/');
        builder.Path = string.IsNullOrEmpty(basePath) ? $"/{subPath}" : $"{basePath}/{subPath}";
        return builder.Uri;
    }

    public static HttpRequestMessage CreateJsonPost(Uri url, string jsonBody, string? bearerToken = null)
    {
        var message = new HttpRequestMessage(HttpMethod.Post, url)
        {
            Version = HttpVersion.Version20,
            VersionPolicy = HttpVersionPolicy.RequestVersionOrLower,
            Content = new StringContent(jsonBody, Encoding.UTF8, "application/json"),
        };

        if (!string.IsNullOrEmpty(bearerToken))
        {
            message.Headers.Authorization = new AuthenticationHeaderValue("Bearer", bearerToken);
        }

        return message;
    }

    public static void ValidateStandardStatus(int statusCode)
    {
        if (statusCode is >= 200 and < 300)
        {
            return;
        }

        throw MapStandardFailure(statusCode);
    }

    public static EngineException MapHttpFailure(
        int statusCode,
        ReadOnlySpan<byte> body = default,
        string provider = "standard")
    {
        if (string.Equals(provider, "gemini", StringComparison.OrdinalIgnoreCase))
        {
            return GeminiEngine.MapFailure(statusCode, body);
        }

        if (string.Equals(provider, "responses", StringComparison.OrdinalIgnoreCase) && statusCode == 400)
        {
            return new EngineException(EngineErrorKind.Network, FormatResponsesErrorDescription(statusCode, body));
        }

        return MapStandardFailure(statusCode);
    }

    public static EngineException MapStandardFailure(int statusCode) => statusCode switch
    {
        401 or 403 => new EngineException(EngineErrorKind.Unauthorized, "Authentication failed. Check your credentials."),
        402 => new EngineException(EngineErrorKind.BillingRequired, "Billing or quota activation is required for this account."),
        408 or 504 => new EngineException(EngineErrorKind.Timeout, "The provider timed out."),
        429 => new EngineException(EngineErrorKind.RateLimited, "Rate limit reached. Try again shortly."),
        _ => new EngineException(EngineErrorKind.Network, $"HTTP {statusCode}"),
    };

    // WHY: Diagnostics for the official OpenAI Responses API only. Custom endpoints could reflect credentials.
    public static string FormatResponsesErrorDescription(int statusCode, ReadOnlySpan<byte> body)
    {
        if (body.IsEmpty)
        {
            return $"HTTP {statusCode}";
        }

        try
        {
            using var doc = JsonDocument.Parse(body.ToArray());
            var root = doc.RootElement;
            string? message = null;
            if (root.TryGetProperty("error", out var errObj) &&
                errObj.ValueKind == JsonValueKind.Object &&
                errObj.TryGetProperty("message", out var errMsg) &&
                errMsg.ValueKind == JsonValueKind.String)
            {
                message = errMsg.GetString();
            }
            else if (root.TryGetProperty("message", out var topMsg) && topMsg.ValueKind == JsonValueKind.String)
            {
                message = topMsg.GetString();
            }

            if (!string.IsNullOrEmpty(message))
            {
                var truncated = message.Length > 200 ? message[..200] : message;
                return $"HTTP {statusCode}: {truncated}";
            }
        }
        catch (JsonException)
        {
        }

        return $"HTTP {statusCode}";
    }

    public static string BuildInstructions(TranslationRequest request)
    {
        var sourceLabel = string.IsNullOrWhiteSpace(request.SourceLanguage)
            ? null
            : LanguageCatalog.PromptLanguageLabel(request.SourceLanguage);
        var targetLabel = LanguageCatalog.PromptLanguageLabel(request.TargetLanguage);
        var instructions = EngineDefaults.TranslationInstructions(targetLabel, sourceLabel, request.IsTermLookup, request.IsWriting);
        if (request.IsTermLookup && !string.IsNullOrWhiteSpace(request.ContextSentence))
        {
            var jsonContext = JsonSerializer.Serialize(request.ContextSentence.Trim());
            return $"{instructions} Context sentence (use only to disambiguate part of speech and contextual meaning; do not translate the whole sentence): {jsonContext}";
        }

        return instructions;
    }

    public static async IAsyncEnumerable<string> StreamSseAsync(
        HttpClient client,
        HttpRequestMessage request,
        SseFormat format,
        [EnumeratorCancellation] CancellationToken ct = default)
    {
        HttpResponseMessage response;
        try
        {
            response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, ct).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            throw;
        }
        catch (OperationCanceledException ex)
        {
            throw new EngineException(EngineErrorKind.Timeout, "The request timed out.", ex);
        }
        catch (HttpRequestException ex)
        {
            throw new EngineException(EngineErrorKind.Network, "The request could not be completed.", ex);
        }

        using (response)
        {
            var statusCode = (int)response.StatusCode;
            if (statusCode is < 200 or >= 300)
            {
                byte[] sample = [];
                if (statusCode == 400 && format is SseFormat.Gemini or SseFormat.Responses)
                {
                    sample = await ReadSampleBytesAsync(response.Content, EngineDefaults.ErrorBodySampleBytes, ct).ConfigureAwait(false);
                }

                var provider = format switch
                {
                    SseFormat.Gemini => "gemini",
                    SseFormat.Responses => "responses",
                    _ => "standard",
                };
                throw MapHttpFailure(statusCode, sample, provider);
            }

            var parser = new SseParser(format);
            await using var stream = await response.Content.ReadAsStreamAsync(ct).ConfigureAwait(false);
            var readBuf = new byte[1024];
            var lineChunk = new List<byte>(1024);

            while (true)
            {
                int bytesRead;
                try
                {
                    bytesRead = await stream.ReadAsync(readBuf.AsMemory(), ct).ConfigureAwait(false);
                }
                catch (OperationCanceledException) when (ct.IsCancellationRequested)
                {
                    throw;
                }
                catch (Exception ex) when (ex is IOException or HttpRequestException)
                {
                    throw new EngineException(EngineErrorKind.Network, "Stream interrupted while reading response.", ex);
                }

                if (bytesRead == 0)
                {
                    break;
                }

                for (var i = 0; i < bytesRead; i++)
                {
                    var b = readBuf[i];
                    lineChunk.Add(b);
                    // WHY: Flush at every newline boundary so the first token never waits for a full read buffer.
                    if (b == (byte)'\n' || lineChunk.Count >= 4096)
                    {
                        ct.ThrowIfCancellationRequested();
                        var pieces = parser.Append(System.Runtime.InteropServices.CollectionsMarshal.AsSpan(lineChunk));
                        lineChunk.Clear();
                        foreach (var piece in pieces)
                        {
                            yield return piece;
                        }

                        if (parser.Completed)
                        {
                            yield break;
                        }
                    }
                }
            }

            if (lineChunk.Count > 0 && !parser.Completed)
            {
                var pieces = parser.Append(System.Runtime.InteropServices.CollectionsMarshal.AsSpan(lineChunk));
                lineChunk.Clear();
                foreach (var piece in pieces)
                {
                    yield return piece;
                }

                if (parser.Completed)
                {
                    yield break;
                }
            }

            parser.CompleteStream();
        }
    }

    internal static async Task<byte[]> ReadSampleBytesAsync(HttpContent content, int maxBytes, CancellationToken ct)
    {
        await using var stream = await content.ReadAsStreamAsync(ct).ConfigureAwait(false);
        var buffer = new byte[maxBytes];
        var total = 0;
        while (total < maxBytes)
        {
            var read = await stream.ReadAsync(buffer.AsMemory(total, maxBytes - total), ct).ConfigureAwait(false);
            if (read == 0)
            {
                break;
            }
            total += read;
        }
        return buffer[..total];
    }
}
