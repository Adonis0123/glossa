using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Glossa.Core;

namespace Glossa.Engines;

public sealed record ApiEndpointPreset(string Name, string BaseUrl, string Model, string Note);

public sealed class OpenAiCompatibleEngine : IImageTranslationEngine, IParagraphBatchEngine
{
    private readonly ApiKeyEngineSettings _settings;
    private readonly ISecretStore _secrets;
    private readonly HttpClient _httpClient;

    public static readonly IReadOnlyList<ApiEndpointPreset> Presets =
    [
        new("OpenAI", "https://api.openai.com/v1", "gpt-6-luna", "Efficient high-volume model"),
        new("Anthropic", "https://api.anthropic.com/v1", "claude-haiku-5-5", "Use a workspace-scoped API key"),
        new("Gemini", "https://generativelanguage.googleapis.com/v1beta/openai", "gemini-3.5-flash-lite", "Free-tier data may be used to improve Google products"),
        new("xAI", "https://api.x.ai/v1", "grok-build-0.1", "Lowest listed text token price; latency is not guaranteed"),
        new("DeepSeek", "https://api.deepseek.com", "deepseek-flash", "Flash model, thinking disabled"),
        new("Ollama", "http://localhost:11434/v1", "qwen3:0.6b", "Install this small local model first. Speed depends on your hardware."),
    ];

    public EngineKind Kind => EngineKind.ApiKey;
    public string DisplayName => "API Key";
    public bool SupportsImageInput => ModelCatalog.SupportsImageInput(EngineKind.ApiKey, _settings.Model, _settings.BaseUrl);

    public bool IsConfigured
    {
        get
        {
            if (string.IsNullOrWhiteSpace(_settings.Model))
            {
                return false;
            }

            Uri endpoint;
            try
            {
                endpoint = SafeHttp.ResolveEndpoint(_settings.BaseUrl, "chat/completions");
            }
            catch (EngineException)
            {
                return false;
            }

            if (SafeHttp.IsLoopbackHost(endpoint))
            {
                return true;
            }

            return !string.IsNullOrWhiteSpace(_secrets.GetSecret(SecretKeys.ApiKey));
        }
    }

    public OpenAiCompatibleEngine(
        ApiKeyEngineSettings settings,
        ISecretStore secrets,
        HttpClient? httpClient = null)
    {
        _settings = settings ?? throw new ArgumentNullException(nameof(settings));
        _secrets = secrets ?? throw new ArgumentNullException(nameof(secrets));
        _httpClient = httpClient ?? SafeHttp.CreateClient();
    }

    public async IAsyncEnumerable<string> TranslateAsync(
        TranslationRequest request,
        [EnumeratorCancellation] CancellationToken ct = default)
    {
        var url = SafeHttp.ResolveEndpoint(_settings.BaseUrl, "chat/completions");
        if (string.IsNullOrWhiteSpace(_settings.Model))
        {
            throw new EngineException(EngineErrorKind.NotConfigured, "Choose a model.");
        }

        var isLocal = SafeHttp.IsLoopbackHost(url);
        var key = isLocal ? string.Empty : (_secrets.GetSecret(SecretKeys.ApiKey) ?? string.Empty).Trim();
        if (!isLocal && string.IsNullOrEmpty(key))
        {
            throw new EngineException(EngineErrorKind.NotConfigured, "Enter an API key.");
        }

        var body = BuildRequestBody(url, _settings.Model.Trim(), request);
        using var httpRequest = SafeHttp.CreateJsonPost(url, body.ToJsonString(), isLocal ? null : key);
        await foreach (var piece in SafeHttp.StreamSseAsync(_httpClient, httpRequest, SseFormat.Completions, ct).ConfigureAwait(false))
        {
            yield return piece;
        }
    }

    public async IAsyncEnumerable<ParagraphAnswer> TranslateBatchAsync(
        IReadOnlyList<TranslationRequest> requests,
        [EnumeratorCancellation] CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(requests);
        if (requests.Count == 0)
        {
            yield break;
        }

        var url = SafeHttp.ResolveEndpoint(_settings.BaseUrl, "chat/completions");
        if (string.IsNullOrWhiteSpace(_settings.Model))
        {
            throw new EngineException(EngineErrorKind.NotConfigured, "Choose a model.");
        }

        var isLocal = SafeHttp.IsLoopbackHost(url);
        var key = isLocal ? string.Empty : (_secrets.GetSecret(SecretKeys.ApiKey) ?? string.Empty).Trim();
        if (!isLocal && string.IsNullOrEmpty(key))
        {
            throw new EngineException(EngineErrorKind.NotConfigured, "Enter an API key.");
        }

        var body = BuildBatchRequestBody(url, _settings.Model.Trim(), requests);
        using var httpRequest = SafeHttp.CreateJsonPost(url, body.ToJsonString(), isLocal ? null : key);
        var scanner = new IncrementalJsonObjectScanner();
        var seen = new HashSet<int>();
        await foreach (var piece in SafeHttp.StreamSseAsync(_httpClient, httpRequest, SseFormat.Completions, ct).ConfigureAwait(false))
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

        var url = SafeHttp.ResolveEndpoint(_settings.BaseUrl, "chat/completions");
        if (string.IsNullOrWhiteSpace(_settings.Model))
        {
            throw new EngineException(EngineErrorKind.NotConfigured, "Choose a model.");
        }

        var isLocal = SafeHttp.IsLoopbackHost(url);
        var key = isLocal ? string.Empty : (_secrets.GetSecret(SecretKeys.ApiKey) ?? string.Empty).Trim();
        if (!isLocal && string.IsNullOrEmpty(key))
        {
            throw new EngineException(EngineErrorKind.NotConfigured, "Enter an API key.");
        }

        var body = BuildImageRequestBody(url, _settings.Model.Trim(), image, paragraphs);
        using var httpRequest = SafeHttp.CreateJsonPost(url, body.ToJsonString(), isLocal ? null : key);
        var expectedByIndex = paragraphs.ToDictionary(p => p.Index);
        var seen = new HashSet<int>();
        var scanner = new IncrementalJsonObjectScanner();
        var rawBuffer = new StringBuilder();
        var totalBytes = 0;
        await foreach (var piece in SafeHttp.StreamSseAsync(_httpClient, httpRequest, SseFormat.Completions, ct).ConfigureAwait(false))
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

    public static JsonObject BuildRequestBody(Uri endpointUrl, string model, TranslationRequest request)
    {
        var body = new JsonObject
        {
            ["model"] = model,
            ["stream"] = true,
            ["temperature"] = 0.1,
            ["messages"] = new JsonArray
            {
                new JsonObject
                {
                    ["role"] = "system",
                    ["content"] = SafeHttp.BuildInstructions(request),
                },
                new JsonObject
                {
                    ["role"] = "user",
                    ["content"] = request.Text,
                },
            },
        };

        var host = endpointUrl.DnsSafeHost;
        var isProTier = model.Contains("-pro", StringComparison.OrdinalIgnoreCase);
        if (string.Equals(host, "api.openai.com", StringComparison.OrdinalIgnoreCase) && !isProTier)
        {
            if (model.StartsWith("gpt-6", StringComparison.OrdinalIgnoreCase) ||
                model.StartsWith("gpt-5.", StringComparison.OrdinalIgnoreCase))
            {
                body["reasoning_effort"] = "none";
            }
            else if (model.StartsWith("gpt-5", StringComparison.OrdinalIgnoreCase))
            {
                body["reasoning_effort"] = "minimal";
            }
        }
        else if (string.Equals(host, "generativelanguage.googleapis.com", StringComparison.OrdinalIgnoreCase) && !isProTier)
        {
            // WHY: Suppress default chain-of-thought delay on known Gemini Flash / Helium / 4.x translation models.
            switch (ModelCatalog.ResolveGeminiThinkingMode(model))
            {
                case GeminiThinkingMode.BudgetZero:
                    body["reasoning_effort"] = "none";
                    break;
                case GeminiThinkingMode.LevelMinimal:
                    body["reasoning_effort"] = "minimal";
                    break;
                case GeminiThinkingMode.LevelLow:
                    body["reasoning_effort"] = "low";
                    break;
            }
        }

        // WHY: Current Anthropic models reject non-default sampling values on the OpenAI-compatible shim.
        if (string.Equals(host, "api.anthropic.com", StringComparison.OrdinalIgnoreCase))
        {
            body.Remove("temperature");
        }

        if (string.Equals(host, "api.deepseek.com", StringComparison.OrdinalIgnoreCase))
        {
            body["thinking"] = new JsonObject { ["type"] = "disabled" };
        }

        return body;
    }

    public static JsonObject BuildBatchRequestBody(Uri endpointUrl, string model, IReadOnlyList<TranslationRequest> requests)
    {
        var body = new JsonObject
        {
            ["model"] = model,
            ["stream"] = true,
            ["temperature"] = 0.1,
            ["messages"] = new JsonArray
            {
                new JsonObject
                {
                    ["role"] = "system",
                    ["content"] = TextBatchTranslationProtocol.BuildSystemPrompt(requests[0].TargetLanguage, TextBatchTranslationProtocol.ResolveBatchSourceLanguage(requests)),
                },
                new JsonObject
                {
                    ["role"] = "user",
                    ["content"] = TextBatchTranslationProtocol.BuildUserPrompt(requests),
                },
            },
        };

        ApplyProviderTuning(body, endpointUrl, model);
        return body;
    }

    private static void ApplyProviderTuning(JsonObject body, Uri endpointUrl, string model)
    {
        var host = endpointUrl.DnsSafeHost;
        var isProTier = model.Contains("-pro", StringComparison.OrdinalIgnoreCase);
        if (string.Equals(host, "api.openai.com", StringComparison.OrdinalIgnoreCase) && !isProTier)
        {
            if (model.StartsWith("gpt-6", StringComparison.OrdinalIgnoreCase) ||
                model.StartsWith("gpt-5.", StringComparison.OrdinalIgnoreCase))
            {
                body["reasoning_effort"] = "none";
            }
            else if (model.StartsWith("gpt-5", StringComparison.OrdinalIgnoreCase))
            {
                body["reasoning_effort"] = "minimal";
            }
        }
        else if (string.Equals(host, "generativelanguage.googleapis.com", StringComparison.OrdinalIgnoreCase) && !isProTier)
        {
            switch (ModelCatalog.ResolveGeminiThinkingMode(model))
            {
                case GeminiThinkingMode.BudgetZero:
                    body["reasoning_effort"] = "none";
                    break;
                case GeminiThinkingMode.LevelMinimal:
                    body["reasoning_effort"] = "minimal";
                    break;
                case GeminiThinkingMode.LevelLow:
                    body["reasoning_effort"] = "low";
                    break;
            }
        }

        if (string.Equals(host, "api.anthropic.com", StringComparison.OrdinalIgnoreCase))
        {
            body.Remove("temperature");
        }

        if (string.Equals(host, "api.deepseek.com", StringComparison.OrdinalIgnoreCase))
        {
            body["thinking"] = new JsonObject { ["type"] = "disabled" };
        }
    }

    public static JsonObject BuildImageRequestBody(
        Uri endpointUrl,
        string model,
        ImagePayload image,
        IReadOnlyList<ImageParagraphInput> paragraphs)
    {
        var dataUrl = $"data:{image.MimeType};base64,{Convert.ToBase64String(image.Bytes)}";
        var body = new JsonObject
        {
            ["model"] = model,
            ["stream"] = true,
            ["temperature"] = 0.1,
            ["messages"] = new JsonArray
            {
                new JsonObject
                {
                    ["role"] = "system",
                    ["content"] = ImageVisionProtocol.BuildSystemPrompt(),
                },
                new JsonObject
                {
                    ["role"] = "user",
                    ["content"] = new JsonArray
                    {
                        new JsonObject
                        {
                            ["type"] = "image_url",
                            ["image_url"] = new JsonObject
                            {
                                ["url"] = dataUrl,
                                ["detail"] = "high",
                            },
                        },
                        new JsonObject
                        {
                            ["type"] = "text",
                            ["text"] = ImageVisionProtocol.BuildUserPrompt(paragraphs, image.PixelWidth, image.PixelHeight),
                        },
                    },
                },
            },
        };

        var host = endpointUrl.DnsSafeHost;
        var isProTier = model.Contains("-pro", StringComparison.OrdinalIgnoreCase);
        if (string.Equals(host, "api.openai.com", StringComparison.OrdinalIgnoreCase) && !isProTier)
        {
            if (model.StartsWith("gpt-6", StringComparison.OrdinalIgnoreCase) ||
                model.StartsWith("gpt-5.", StringComparison.OrdinalIgnoreCase))
            {
                body["reasoning_effort"] = "none";
            }
            else if (model.StartsWith("gpt-5", StringComparison.OrdinalIgnoreCase))
            {
                body["reasoning_effort"] = "minimal";
            }
        }
        else if (string.Equals(host, "generativelanguage.googleapis.com", StringComparison.OrdinalIgnoreCase) && !isProTier)
        {
            switch (ModelCatalog.ResolveGeminiThinkingMode(model))
            {
                case GeminiThinkingMode.BudgetZero:
                    body["reasoning_effort"] = "none";
                    break;
                case GeminiThinkingMode.LevelMinimal:
                    body["reasoning_effort"] = "minimal";
                    break;
                case GeminiThinkingMode.LevelLow:
                    body["reasoning_effort"] = "low";
                    break;
            }
        }

        if (string.Equals(host, "api.anthropic.com", StringComparison.OrdinalIgnoreCase))
        {
            body.Remove("temperature");
        }

        if (string.Equals(host, "api.deepseek.com", StringComparison.OrdinalIgnoreCase))
        {
            body["thinking"] = new JsonObject { ["type"] = "disabled" };
        }

        return body;
    }

    public static async Task<IReadOnlyList<string>> FetchAvailableModelsAsync(
        string baseUrl,
        ISecretStore secrets,
        HttpClient? httpClient = null,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(secrets);
        var url = SafeHttp.ResolveEndpoint(baseUrl, "models");
        var isLocal = SafeHttp.IsLoopbackHost(url);
        var key = isLocal ? string.Empty : (secrets.GetSecret(SecretKeys.ApiKey) ?? string.Empty).Trim();
        if (!isLocal && string.IsNullOrEmpty(key))
        {
            throw new EngineException(EngineErrorKind.NotConfigured, "Enter an API key.");
        }

        using var ownedClient = httpClient is null ? SafeHttp.CreateClient() : null;
        var client = httpClient ?? ownedClient!;
        using var request = new HttpRequestMessage(HttpMethod.Get, url);
        request.Headers.TryAddWithoutValidation("Accept", "application/json");
        if (!string.IsNullOrEmpty(key))
        {
            request.Headers.Authorization = new System.Net.Http.Headers.AuthenticationHeaderValue("Bearer", key);
        }

        using var response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, ct).ConfigureAwait(false);
        await using var stream = await response.Content.ReadAsStreamAsync(ct).ConfigureAwait(false);
        using var ms = new MemoryStream();
        var buffer = new byte[8192];
        int read;
        const int maxBytes = 2 * 1024 * 1024;
        while ((read = await stream.ReadAsync(buffer.AsMemory(0, buffer.Length), ct).ConfigureAwait(false)) > 0)
        {
            if (ms.Length + read > maxBytes)
            {
                throw new EngineException(EngineErrorKind.InvalidResponse, "Model list response was too large.");
            }

            ms.Write(buffer, 0, read);
        }

        var body = ms.ToArray();
        if ((int)response.StatusCode is < 200 or >= 300)
        {
            throw SafeHttp.MapStandardFailure((int)response.StatusCode);
        }

        return ParseModelsResponse(body);
    }

    public static IReadOnlyList<string> ParseModelsResponse(ReadOnlySpan<byte> body)
    {
        if (body.IsEmpty)
        {
            return [];
        }

        try
        {
            using var doc = JsonDocument.Parse(body.ToArray());
            var root = doc.RootElement;
            var result = new List<string>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            if (root.TryGetProperty("data", out var data) && data.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in data.EnumerateArray())
                {
                    if (item.ValueKind == JsonValueKind.Object &&
                        item.TryGetProperty("id", out var idProp) &&
                        idProp.ValueKind == JsonValueKind.String)
                    {
                        AddCandidate(idProp.GetString(), result, seen);
                    }
                }
            }
            else if (root.TryGetProperty("models", out var models) && models.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in models.EnumerateArray())
                {
                    if (item.ValueKind != JsonValueKind.Object)
                    {
                        continue;
                    }

                    string? candidate = null;
                    if (item.TryGetProperty("id", out var idProp) && idProp.ValueKind == JsonValueKind.String)
                    {
                        candidate = idProp.GetString();
                    }
                    else if (item.TryGetProperty("name", out var nameProp) && nameProp.ValueKind == JsonValueKind.String)
                    {
                        candidate = nameProp.GetString();
                    }

                    AddCandidate(candidate, result, seen);
                }
            }

            return result;
        }
        catch (JsonException ex)
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "Could not parse model list.", ex);
        }
    }

    private static void AddCandidate(string? raw, List<string> result, HashSet<string> seen)
    {
        if (string.IsNullOrWhiteSpace(raw))
        {
            return;
        }

        var id = raw.Trim();
        if (id.StartsWith("models/", StringComparison.OrdinalIgnoreCase))
        {
            id = id["models/".Length..];
        }

        if (ModelCatalog.IsSupportedTextModelId(id) && seen.Add(id))
        {
            result.Add(id);
        }
    }
}
