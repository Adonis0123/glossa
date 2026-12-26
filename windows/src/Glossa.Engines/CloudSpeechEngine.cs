using System.Globalization;
using System.IO;
using System.Net.Http;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.Engines;

// WHY: Only invoked when the user explicitly opts into cloud speech; reuses existing Glossa DPAPI secrets.
public sealed class CloudSpeechEngine : ISpeechSynthesizer
{
    public SpeechBackendKind Backend => SpeechBackendKind.Cloud;

    private readonly SpeechCloudProvider _provider;
    private readonly EngineSettings _engineSettings;
    private readonly ISecretStore _secrets;
    private readonly HttpClient _httpClient;
    private readonly TimeSpan _firstAudioTimeout;

    public CloudSpeechEngine(
        SpeechCloudProvider provider,
        EngineSettings engineSettings,
        ISecretStore secrets,
        HttpClient httpClient,
        TimeSpan? firstAudioTimeout = null)
    {
        _provider = provider;
        _engineSettings = engineSettings;
        _secrets = secrets;
        _httpClient = httpClient;
        _firstAudioTimeout = firstAudioTimeout ?? TimeSpan.FromSeconds(EngineDefaults.SpeechCloudFirstAudioTimeoutSeconds);
    }

    public static bool IsProviderReady(SpeechCloudProvider provider, EngineSettings settings, ISecretStore secrets)
    {
        return provider switch
        {
            SpeechCloudProvider.Gemini => GeminiEngine.GetValidatedKey(secrets) is not null,
            SpeechCloudProvider.GoogleCloud => !string.IsNullOrWhiteSpace(TryGetSecret(secrets, SecretKeys.GoogleCloudKey)),
            SpeechCloudProvider.OpenAiCompatible => IsOpenAiSpeechReady(settings, secrets),
            _ => false,
        };
    }

    private static bool IsOpenAiSpeechReady(EngineSettings settings, ISecretStore secrets)
    {
        try
        {
            var url = SafeHttp.ResolveEndpoint(settings.ApiKey.BaseUrl, "audio/speech");
            if (SafeHttp.IsLoopbackHost(url)) return true;
            return !string.IsNullOrWhiteSpace(TryGetSecret(secrets, SecretKeys.ApiKey));
        }
        catch
        {
            return false;
        }
    }

    private static string? TryGetSecret(ISecretStore secrets, string key)
    {
        try { return secrets.GetSecret(key)?.Trim(); }
        catch { return null; }
    }

    public IAsyncEnumerable<SpeechAudioChunk> SynthesizeAsync(SpeechSynthesisRequest request, CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(request);
        string normalized = SpeechTextFrontEnd.Normalize(request.Text, request.Language);
        return _provider switch
        {
            SpeechCloudProvider.Gemini => SynthesizeGeminiAsync(normalized, request, ct),
            SpeechCloudProvider.GoogleCloud => SynthesizeGoogleCloudAsync(normalized, request, ct),
            SpeechCloudProvider.OpenAiCompatible => SynthesizeOpenAiAsync(normalized, request, ct),
            _ => throw new SpeechEngineException("not_configured", "Unsupported cloud speech provider."),
        };
    }

    private async IAsyncEnumerable<SpeechAudioChunk> SynthesizeGeminiAsync(
        string text,
        SpeechSynthesisRequest request,
        [EnumeratorCancellation] CancellationToken ct)
    {
        string key = GeminiEngine.GetValidatedKey(_secrets)
            ?? throw new SpeechEngineException("not_configured", "Add a Gemini API key in Engine Settings.");
        var url = new Uri($"{EngineDefaults.GeminiModelsBaseUrl}/{EngineDefaults.SpeechGeminiTtsModel}:streamGenerateContent?alt=sse");
        string voice = string.IsNullOrWhiteSpace(request.VoiceId) ? EngineDefaults.SpeechGeminiTtsVoice : request.VoiceId!;
        string prompt = request.Speed < 0.9
            ? $"Read the following text aloud slowly and clearly for language shadowing. Speak only the text:\n{text}"
            : $"Read the following text aloud naturally. Speak only the text:\n{text}";

        var payload = new
        {
            contents = new[] { new { role = "user", parts = new[] { new { text = prompt } } } },
            generationConfig = new
            {
                responseModalities = new[] { "AUDIO" },
                speechConfig = new
                {
                    voiceConfig = new
                    {
                        prebuiltVoiceConfig = new { voiceName = voice },
                    },
                },
            },
        };

        using var httpReq = SafeHttp.CreateJsonPost(url, JsonSerializer.Serialize(payload));
        httpReq.Headers.TryAddWithoutValidation("x-goog-api-key", key);
        httpReq.Headers.TryAddWithoutValidation("Accept", "text/event-stream");

        using var response = await SendWithFirstAudioTimeoutAsync(httpReq, ct).ConfigureAwait(false);
        ValidateStatus((int)response.StatusCode);

        await using var stream = await response.Content.ReadAsStreamAsync(ct).ConfigureAwait(false);
        using var reader = new StreamReader(stream, Encoding.UTF8);
        bool sawAudio = false;

        while (true)
        {
            ct.ThrowIfCancellationRequested();
            string? line = await reader.ReadLineAsync(ct).ConfigureAwait(false);
            if (line is null) break;
            if (!line.StartsWith("data:", StringComparison.Ordinal)) continue;
            string jsonText = line[5..].Trim();
            if (jsonText.Length == 0 || jsonText == "[DONE]") continue;

            using var doc = TryParseJson(jsonText);
            if (doc is null || !doc.RootElement.TryGetProperty("candidates", out var candidates) ||
                candidates.ValueKind != JsonValueKind.Array) continue;

            foreach (var cand in candidates.EnumerateArray())
            {
                if (!cand.TryGetProperty("content", out var content) ||
                    !content.TryGetProperty("parts", out var parts) ||
                    parts.ValueKind != JsonValueKind.Array) continue;
                foreach (var part in parts.EnumerateArray())
                {
                    if (!part.TryGetProperty("inlineData", out var inline) ||
                        !inline.TryGetProperty("data", out var dataProp) ||
                        dataProp.ValueKind != JsonValueKind.String) continue;
                    string? b64 = dataProp.GetString();
                    if (string.IsNullOrEmpty(b64)) continue;
                    string mime = inline.TryGetProperty("mimeType", out var mimeProp) && mimeProp.ValueKind == JsonValueKind.String
                        ? (mimeProp.GetString() ?? "audio/L16;rate=24000")
                        : "audio/L16;rate=24000";
                    int rate = ParseSampleRate(mime) ?? 24000;
                    float[] samples = Pcm16LeToFloat(Convert.FromBase64String(b64));
                    if (samples.Length > 0)
                    {
                        sawAudio = true;
                        yield return new SpeechAudioChunk(samples, rate);
                    }
                }
            }
        }

        if (!sawAudio) throw new SpeechEngineException("invalid_response", "Gemini TTS returned no audio.");
    }

    private async IAsyncEnumerable<SpeechAudioChunk> SynthesizeGoogleCloudAsync(
        string text,
        SpeechSynthesisRequest request,
        [EnumeratorCancellation] CancellationToken ct)
    {
        string? key = TryGetSecret(_secrets, SecretKeys.GoogleCloudKey);
        if (string.IsNullOrWhiteSpace(key))
        {
            throw new SpeechEngineException("not_configured", "Add a Google Cloud API key in Engine Settings.");
        }

        string langCode = GoogleLanguageCode(request.Language);
        string voiceName = string.IsNullOrWhiteSpace(request.VoiceId) ? $"{langCode}-Chirp3-HD-Kore" : request.VoiceId!;
        var payload = new
        {
            input = new { text },
            voice = new { languageCode = langCode, name = voiceName },
            audioConfig = new
            {
                audioEncoding = "LINEAR16",
                sampleRateHertz = 24000,
                speakingRate = Math.Clamp(request.Speed, 0.25, 2.0),
            },
        };

        using var httpReq = SafeHttp.CreateJsonPost(new Uri(EngineDefaults.SpeechGoogleCloudTtsEndpoint), JsonSerializer.Serialize(payload));
        httpReq.Headers.TryAddWithoutValidation("X-Goog-Api-Key", key);

        using var response = await SendWithFirstAudioTimeoutAsync(httpReq, ct).ConfigureAwait(false);
        ValidateStatus((int)response.StatusCode);

        string json = await response.Content.ReadAsStringAsync(ct).ConfigureAwait(false);
        using var doc = JsonDocument.Parse(json);
        if (!doc.RootElement.TryGetProperty("audioContent", out var audioProp) || audioProp.ValueKind != JsonValueKind.String)
        {
            throw new SpeechEngineException("invalid_response", "Google Cloud TTS returned no audioContent.");
        }

        byte[] raw = Convert.FromBase64String(audioProp.GetString()!);
        float[] samples = Pcm16LeToFloat(StripWavHeaderIfPresent(raw));
        if (samples.Length == 0) throw new SpeechEngineException("invalid_response", "Empty PCM payload.");
        yield return new SpeechAudioChunk(samples, 24000);
    }

    private async IAsyncEnumerable<SpeechAudioChunk> SynthesizeOpenAiAsync(
        string text,
        SpeechSynthesisRequest request,
        [EnumeratorCancellation] CancellationToken ct)
    {
        Uri url = SafeHttp.ResolveEndpoint(_engineSettings.ApiKey.BaseUrl, "audio/speech");
        bool local = SafeHttp.IsLoopbackHost(url);
        string? key = local ? null : TryGetSecret(_secrets, SecretKeys.ApiKey);
        if (!local && string.IsNullOrWhiteSpace(key))
        {
            throw new SpeechEngineException("not_configured", "Add an API key in Engine Settings.");
        }

        string voice = string.IsNullOrWhiteSpace(request.VoiceId) ? "alloy" : request.VoiceId!;
        var payload = new
        {
            model = "tts-1",
            input = text,
            voice,
            response_format = "pcm",
            speed = Math.Clamp(request.Speed, 0.25, 2.0),
        };

        using var httpReq = SafeHttp.CreateJsonPost(url, JsonSerializer.Serialize(payload), key);
        using var response = await SendWithFirstAudioTimeoutAsync(httpReq, ct).ConfigureAwait(false);
        ValidateStatus((int)response.StatusCode);

        await using var stream = await response.Content.ReadAsStreamAsync(ct).ConfigureAwait(false);
        byte[] buf = new byte[9600];
        var pending = new List<byte>(16384);
        bool sawAudio = false;

        int read;
        while ((read = await stream.ReadAsync(buf, ct).ConfigureAwait(false)) > 0)
        {
            for (int i = 0; i < read; i++) pending.Add(buf[i]);
            if (pending.Count >= 9600)
            {
                int even = pending.Count - (pending.Count % 2);
                float[] samples = Pcm16LeToFloat(pending.GetRange(0, even).ToArray());
                pending.RemoveRange(0, even);
                if (samples.Length > 0)
                {
                    sawAudio = true;
                    yield return new SpeechAudioChunk(samples, 24000);
                }
            }
        }

        if (pending.Count >= 2)
        {
            int even = pending.Count - (pending.Count % 2);
            float[] samples = Pcm16LeToFloat(pending.GetRange(0, even).ToArray());
            if (samples.Length > 0)
            {
                sawAudio = true;
                yield return new SpeechAudioChunk(samples, 24000);
            }
        }

        if (!sawAudio) throw new SpeechEngineException("invalid_response", "Speech endpoint returned no audio.");
    }

    private async Task<HttpResponseMessage> SendWithFirstAudioTimeoutAsync(HttpRequestMessage req, CancellationToken ct)
    {
        using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeoutCts.CancelAfter(_firstAudioTimeout);
        try
        {
            return await _httpClient.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, timeoutCts.Token).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            throw new SpeechEngineException("timeout", "Cloud speech timed out waiting for first audio.");
        }
    }

    private static void ValidateStatus(int statusCode)
    {
        if (statusCode is >= 200 and < 300) return;
        throw statusCode switch
        {
            401 or 403 => new SpeechEngineException("unauthorized", "Cloud speech authentication failed."),
            408 or 504 => new SpeechEngineException("timeout", "Cloud speech timed out."),
            429 => new SpeechEngineException("rate_limited", "Cloud speech rate limited."),
            _ => new SpeechEngineException("network", $"Cloud speech failed with HTTP {statusCode}."),
        };
    }

    public static float[] Pcm16LeToFloat(ReadOnlySpan<byte> data)
    {
        int count = data.Length / 2;
        if (count == 0) return [];
        float[] output = new float[count];
        for (int i = 0; i < count; i++)
        {
            short sample = (short)(data[i * 2] | (data[i * 2 + 1] << 8));
            output[i] = sample / 32768.0f;
        }
        return output;
    }

    public static ReadOnlySpan<byte> StripWavHeaderIfPresent(ReadOnlySpan<byte> data)
    {
        if (data.Length > 44 && data[0] == (byte)'R' && data[1] == (byte)'I' && data[2] == (byte)'F' && data[3] == (byte)'F')
        {
            return data[44..];
        }
        return data;
    }

    public static int? ParseSampleRate(string mime)
    {
        foreach (string part in mime.Split(';'))
        {
            string trimmed = part.Trim().ToLowerInvariant();
            if (trimmed.StartsWith("rate=", StringComparison.Ordinal) &&
                int.TryParse(trimmed[5..], CultureInfo.InvariantCulture, out int rate))
            {
                return rate;
            }
        }
        return null;
    }

    private static JsonDocument? TryParseJson(string json)
    {
        try { return JsonDocument.Parse(json); }
        catch { return null; }
    }

    private static string GoogleLanguageCode(string tag) => SpeechTextFrontEnd.NormalizedLanguagePrefix(tag) switch
    {
        "zh-Hans" => "cmn-CN",
        "zh-Hant" => "cmn-TW",
        "en" => string.Equals(tag, "en-GB", StringComparison.OrdinalIgnoreCase) ? "en-GB" : "en-US",
        "ja" => "ja-JP",
        "ko" => "ko-KR",
        "fr" => "fr-FR",
        "de" => "de-DE",
        "es" => "es-ES",
        _ => "en-US",
    };
}
