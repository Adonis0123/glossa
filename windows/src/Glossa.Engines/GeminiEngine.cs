using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.Engines;

public sealed class GeminiEngine : IImageTranslationEngine, IParagraphBatchEngine
{
    private readonly ISecretStore _secrets;
    private readonly string _model;
    private readonly HttpClient _httpClient;

    public EngineKind Kind => EngineKind.Gemini;
    public string DisplayName => "Gemini";
    public bool IsConfigured => GetValidatedKey(_secrets) is not null && ModelCatalog.TryNormalizeGeminiModelId(_model, out _);
    public bool SupportsImageInput => true;

    public GeminiEngine(ISecretStore secrets, HttpClient? httpClient = null, string? model = null)
    {
        _secrets = secrets ?? throw new ArgumentNullException(nameof(secrets));
        _httpClient = httpClient ?? SafeHttp.CreateClient();
        _model = model?.Trim() ?? string.Empty;
    }

    public static string? GetValidatedKey(ISecretStore secrets)
    {
        var raw = secrets.GetSecret(SecretKeys.GeminiKey);
        return SecretKeys.IsValidGeminiKey(raw) ? raw!.Trim() : null;
    }

    public async IAsyncEnumerable<string> TranslateAsync(
        TranslationRequest request,
        [EnumeratorCancellation] CancellationToken ct = default)
    {
        ct.ThrowIfCancellationRequested();
        var key = GetValidatedKey(_secrets);
        if (key is null)
        {
            throw new EngineException(EngineErrorKind.NotConfigured, "Add a Gemini API key from Google AI Studio.");
        }

        var effectiveModel = ModelCatalog.ResolveGeminiModelId(_model);
        var body = BuildRequestBody(request, effectiveModel);
        var url = BuildStreamEndpoint(effectiveModel);
        using var httpRequest = SafeHttp.CreateJsonPost(url, body.ToJsonString());
        httpRequest.Headers.TryAddWithoutValidation("x-goog-api-key", key);
        httpRequest.Headers.TryAddWithoutValidation("Accept", "text/event-stream");

        ct.ThrowIfCancellationRequested();
        await foreach (var piece in SafeHttp.StreamSseAsync(_httpClient, httpRequest, SseFormat.Gemini, ct).ConfigureAwait(false))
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

        ct.ThrowIfCancellationRequested();
        var key = GetValidatedKey(_secrets);
        if (key is null)
        {
            throw new EngineException(EngineErrorKind.NotConfigured, "Add a Gemini API key from Google AI Studio.");
        }

        var effectiveModel = ModelCatalog.ResolveGeminiModelId(_model);
        var body = BuildBatchRequestBody(requests, effectiveModel);
        var url = BuildStreamEndpoint(effectiveModel);
        using var httpRequest = SafeHttp.CreateJsonPost(url, body.ToJsonString());
        httpRequest.Headers.TryAddWithoutValidation("x-goog-api-key", key);
        httpRequest.Headers.TryAddWithoutValidation("Accept", "text/event-stream");

        var scanner = new IncrementalJsonObjectScanner();
        var seen = new HashSet<int>();
        await foreach (var piece in SafeHttp.StreamSseAsync(_httpClient, httpRequest, SseFormat.Gemini, ct).ConfigureAwait(false))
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

        ct.ThrowIfCancellationRequested();
        var key = GetValidatedKey(_secrets);
        if (key is null)
        {
            throw new EngineException(EngineErrorKind.NotConfigured, "Add a Gemini API key from Google AI Studio.");
        }

        var effectiveModel = ModelCatalog.ResolveGeminiModelId(_model);
        var body = BuildImageRequestBody(image, paragraphs, effectiveModel);
        var url = BuildStreamEndpoint(effectiveModel);
        using var httpRequest = SafeHttp.CreateJsonPost(url, body.ToJsonString());
        httpRequest.Headers.TryAddWithoutValidation("x-goog-api-key", key);
        httpRequest.Headers.TryAddWithoutValidation("Accept", "text/event-stream");

        var expectedByIndex = paragraphs.ToDictionary(p => p.Index);
        var seen = new HashSet<int>();
        var scanner = new IncrementalJsonObjectScanner();
        var rawBuffer = new StringBuilder();
        var totalBytes = 0;

        await foreach (var piece in SafeHttp.StreamSseAsync(_httpClient, httpRequest, SseFormat.Gemini, ct).ConfigureAwait(false))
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

    public static Uri BuildStreamEndpoint(string? model = null)
    {
        var effectiveModel = ModelCatalog.ResolveGeminiModelId(model);
        return new Uri($"{EngineDefaults.GeminiModelsBaseUrl}/{Uri.EscapeDataString(effectiveModel)}:streamGenerateContent?alt=sse");
    }

    public static async Task<IReadOnlyList<string>> FetchAvailableModelsAsync(
        ISecretStore secrets,
        HttpClient? httpClient = null,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(secrets);
        var key = GetValidatedKey(secrets);
        if (key is null)
        {
            throw new EngineException(EngineErrorKind.NotConfigured, "Add a Gemini API key from Google AI Studio.");
        }

        using var ownedClient = httpClient is null ? SafeHttp.CreateClient() : null;
        var client = httpClient ?? ownedClient!;
        using var request = new HttpRequestMessage(
            HttpMethod.Get,
            new Uri($"{EngineDefaults.GeminiModelsBaseUrl}?pageSize=200"));
        request.Headers.TryAddWithoutValidation("x-goog-api-key", key);
        request.Headers.TryAddWithoutValidation("Accept", "application/json");

        using var response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, ct).ConfigureAwait(false);
        var body = await ReadBoundedBytesAsync(response, 1024 * 1024, ct).ConfigureAwait(false);
        if ((int)response.StatusCode is < 200 or >= 300)
        {
            throw MapFailure((int)response.StatusCode, body);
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
            if (!doc.RootElement.TryGetProperty("models", out var models) || models.ValueKind != JsonValueKind.Array)
            {
                return [];
            }

            var result = new List<string>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var item in models.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.Object)
                {
                    continue;
                }

                var supportsGenerate = false;
                if (item.TryGetProperty("supportedGenerationMethods", out var methods) &&
                    methods.ValueKind == JsonValueKind.Array)
                {
                    foreach (var m in methods.EnumerateArray())
                    {
                        if (m.ValueKind == JsonValueKind.String &&
                            string.Equals(m.GetString(), "generateContent", StringComparison.OrdinalIgnoreCase))
                        {
                            supportsGenerate = true;
                            break;
                        }
                    }
                }

                if (!supportsGenerate)
                {
                    continue;
                }

                string? rawName = null;
                if (item.TryGetProperty("name", out var nameProp) && nameProp.ValueKind == JsonValueKind.String)
                {
                    rawName = nameProp.GetString();
                }

                if (!string.IsNullOrWhiteSpace(rawName) &&
                    ModelCatalog.TryNormalizeGeminiModelId(rawName, out var normalized) &&
                    ModelCatalog.IsSupportedTextModelId(normalized) &&
                    seen.Add(normalized))
                {
                    result.Add(normalized);
                }
            }

            return result;
        }
        catch (JsonException ex)
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "Could not parse Gemini model list.", ex);
        }
    }

    private static async Task<byte[]> ReadBoundedBytesAsync(HttpResponseMessage response, int maxBytes, CancellationToken ct)
    {
        await using var stream = await response.Content.ReadAsStreamAsync(ct).ConfigureAwait(false);
        using var ms = new MemoryStream();
        var buffer = new byte[8192];
        int read;
        while ((read = await stream.ReadAsync(buffer.AsMemory(0, buffer.Length), ct).ConfigureAwait(false)) > 0)
        {
            if (ms.Length + read > maxBytes)
            {
                throw new EngineException(EngineErrorKind.InvalidResponse, "Model list response was too large.");
            }

            ms.Write(buffer, 0, read);
        }

        return ms.ToArray();
    }

    public static JsonObject BuildRequestBody(TranslationRequest request, string? model = null)
    {
        var effectiveModel = string.IsNullOrWhiteSpace(model) ? EngineDefaults.GeminiModel : model.Trim();
        JsonObject? thinkingConfig = ModelCatalog.ResolveGeminiThinkingMode(effectiveModel) switch
        {
            GeminiThinkingMode.BudgetZero => new JsonObject { ["thinkingBudget"] = 0 },
            GeminiThinkingMode.LevelMinimal => new JsonObject { ["thinkingLevel"] = EngineDefaults.GeminiThinkingLevel },
            GeminiThinkingMode.LevelLow => new JsonObject { ["thinkingLevel"] = "LOW" },
            _ => null,
        };

        var genConfig = new JsonObject();
        if (thinkingConfig is not null)
        {
            genConfig["thinkingConfig"] = thinkingConfig;
        }

        return new JsonObject
        {
            ["systemInstruction"] = new JsonObject
            {
                ["parts"] = new JsonArray
                {
                    new JsonObject { ["text"] = SafeHttp.BuildInstructions(request) },
                },
            },
            ["contents"] = new JsonArray
            {
                new JsonObject
                {
                    ["role"] = "user",
                    ["parts"] = new JsonArray
                    {
                        new JsonObject { ["text"] = request.Text },
                    },
                },
            },
            ["generationConfig"] = genConfig,
        };
    }

    public static JsonObject BuildBatchRequestBody(IReadOnlyList<TranslationRequest> requests, string? model = null)
    {
        var effectiveModel = string.IsNullOrWhiteSpace(model) ? EngineDefaults.GeminiModel : model.Trim();
        var genConfig = BuildGenerationConfig(effectiveModel);
        var target = requests[0].TargetLanguage;
        var source = TextBatchTranslationProtocol.ResolveBatchSourceLanguage(requests);

        return new JsonObject
        {
            ["systemInstruction"] = new JsonObject
            {
                ["parts"] = new JsonArray
                {
                    new JsonObject { ["text"] = TextBatchTranslationProtocol.BuildSystemPrompt(target, source) },
                },
            },
            ["contents"] = new JsonArray
            {
                new JsonObject
                {
                    ["role"] = "user",
                    ["parts"] = new JsonArray
                    {
                        new JsonObject { ["text"] = TextBatchTranslationProtocol.BuildUserPrompt(requests) },
                    },
                },
            },
            ["generationConfig"] = genConfig,
        };
    }

    private static JsonObject BuildGenerationConfig(string effectiveModel)
    {
        JsonObject? thinkingConfig = ModelCatalog.ResolveGeminiThinkingMode(effectiveModel) switch
        {
            GeminiThinkingMode.BudgetZero => new JsonObject { ["thinkingBudget"] = 0 },
            GeminiThinkingMode.LevelMinimal => new JsonObject { ["thinkingLevel"] = EngineDefaults.GeminiThinkingLevel },
            GeminiThinkingMode.LevelLow => new JsonObject { ["thinkingLevel"] = "LOW" },
            _ => null,
        };

        var genConfig = new JsonObject();
        if (thinkingConfig is not null)
        {
            genConfig["thinkingConfig"] = thinkingConfig;
        }

        return genConfig;
    }

    public static JsonObject BuildImageRequestBody(
        ImagePayload image,
        IReadOnlyList<ImageParagraphInput> paragraphs,
        string? model = null)
    {
        var effectiveModel = string.IsNullOrWhiteSpace(model) ? EngineDefaults.GeminiModel : model.Trim();
        JsonObject? thinkingConfig = ModelCatalog.ResolveGeminiThinkingMode(effectiveModel) switch
        {
            GeminiThinkingMode.BudgetZero => new JsonObject { ["thinkingBudget"] = 0 },
            GeminiThinkingMode.LevelMinimal => new JsonObject { ["thinkingLevel"] = EngineDefaults.GeminiThinkingLevel },
            GeminiThinkingMode.LevelLow => new JsonObject { ["thinkingLevel"] = "LOW" },
            _ => null,
        };

        var genConfig = new JsonObject();
        if (thinkingConfig is not null)
        {
            genConfig["thinkingConfig"] = thinkingConfig;
        }

        return new JsonObject
        {
            ["systemInstruction"] = new JsonObject
            {
                ["parts"] = new JsonArray
                {
                    new JsonObject { ["text"] = ImageVisionProtocol.BuildSystemPrompt() },
                },
            },
            ["contents"] = new JsonArray
            {
                new JsonObject
                {
                    ["role"] = "user",
                    ["parts"] = new JsonArray
                    {
                        new JsonObject
                        {
                            ["inlineData"] = new JsonObject
                            {
                                ["mimeType"] = image.MimeType,
                                ["data"] = Convert.ToBase64String(image.Bytes),
                            },
                        },
                        new JsonObject
                        {
                            ["text"] = ImageVisionProtocol.BuildUserPrompt(paragraphs, image.PixelWidth, image.PixelHeight),
                        },
                    },
                },
            },
            ["generationConfig"] = genConfig,
        };
    }

    public static EngineException MapFailure(int statusCode, ReadOnlySpan<byte> body)
    {
        switch (statusCode)
        {
            case 400:
                if (!body.IsEmpty)
                {
                    try
                    {
                        using var doc = JsonDocument.Parse(body.ToArray());
                        if (doc.RootElement.TryGetProperty("error", out var errObj) &&
                            errObj.ValueKind == JsonValueKind.Object &&
                            errObj.TryGetProperty("details", out var details) &&
                            details.ValueKind == JsonValueKind.Array)
                        {
                            foreach (var detail in details.EnumerateArray())
                            {
                                if (detail.ValueKind == JsonValueKind.Object &&
                                    detail.TryGetProperty("reason", out var reasonProp) &&
                                    reasonProp.ValueKind == JsonValueKind.String &&
                                    reasonProp.GetString() == "API_KEY_INVALID")
                                {
                                    return new EngineException(EngineErrorKind.Unauthorized, "Gemini API key is not valid.");
                                }
                            }
                        }
                    }
                    catch (JsonException)
                    {
                    }
                }

                return new EngineException(
                    EngineErrorKind.InvalidResponse,
                    "Gemini rejected this request. Check your model access or try shorter text.");
            case 401:
                return new EngineException(EngineErrorKind.Unauthorized, "Gemini API key is unauthorized.");
            case 402:
                return new EngineException(EngineErrorKind.BillingRequired, "Gemini requires an active billing account in this region.");
            case 403:
                return new EngineException(EngineErrorKind.AccessDenied, "Gemini denied access for this key or region.");
            case 408 or 504:
                return new EngineException(EngineErrorKind.Timeout, "Gemini timed out.");
            case 429:
                return new EngineException(EngineErrorKind.RateLimited, "Gemini rate limit reached.");
            default:
                return new EngineException(EngineErrorKind.Network, $"HTTP {statusCode}");
        }
    }

    public static (string Text, bool Finished) ParseEvent(JsonElement root)
    {
        if (root.TryGetProperty("error", out var errorObj) && errorObj.ValueKind == JsonValueKind.Object)
        {
            if (errorObj.TryGetProperty("code", out var codeProp) && codeProp.TryGetInt32(out var code))
            {
                throw MapFailure(code, []);
            }

            throw new EngineException(EngineErrorKind.Incomplete, "Gemini returned an incomplete error frame.");
        }

        if (root.TryGetProperty("promptFeedback", out var feedback) &&
            feedback.ValueKind == JsonValueKind.Object &&
            feedback.TryGetProperty("blockReason", out var blockReasonProp) &&
            blockReasonProp.ValueKind == JsonValueKind.String)
        {
            var blockReason = blockReasonProp.GetString();
            if (!string.IsNullOrEmpty(blockReason) && blockReason != "BLOCK_REASON_UNSPECIFIED")
            {
                throw new EngineException(EngineErrorKind.ContentBlocked, "Gemini blocked the request content.");
            }
        }

        if (!root.TryGetProperty("candidates", out var candidates) ||
            candidates.ValueKind != JsonValueKind.Array ||
            candidates.GetArrayLength() == 0)
        {
            // WHY: Separate usageMetadata frame is allowed, but cannot finish a translation on its own.
            if (root.TryGetProperty("usageMetadata", out _) && !root.TryGetProperty("candidates", out _))
            {
                return (string.Empty, false);
            }

            throw new EngineException(EngineErrorKind.Incomplete, "Gemini frame contained no candidates.");
        }

        if (candidates.GetArrayLength() != 1)
        {
            throw new EngineException(EngineErrorKind.Incomplete, "Unexpected multiple Gemini candidates.");
        }

        var candidate = candidates[0];
        var candidateIndex = candidate.TryGetProperty("index", out var idxProp) && idxProp.TryGetInt32(out var idx) ? idx : 0;
        if (candidateIndex != 0)
        {
            throw new EngineException(EngineErrorKind.Incomplete, "Unexpected Gemini candidate index.");
        }

        var finishReason = candidate.TryGetProperty("finishReason", out var reasonProp) && reasonProp.ValueKind == JsonValueKind.String
            ? reasonProp.GetString()
            : null;

        switch (finishReason)
        {
            case "SAFETY" or "RECITATION" or "BLOCKLIST" or "PROHIBITED_CONTENT" or "SPII" or "IMAGE_SAFETY":
                throw new EngineException(EngineErrorKind.ContentBlocked, "Gemini blocked the generated content.");
            case null or "STOP" or "FINISH_REASON_UNSPECIFIED":
                break;
            default:
                throw new EngineException(EngineErrorKind.Incomplete, $"Gemini stopped early ({finishReason}).");
        }

        var sb = new StringBuilder();
        var hasContent = candidate.TryGetProperty("content", out var content) && content.ValueKind != JsonValueKind.Null;
        if (hasContent &&
            content.ValueKind == JsonValueKind.Object &&
            content.TryGetProperty("parts", out var parts) &&
            parts.ValueKind == JsonValueKind.Array)
        {
            foreach (var part in parts.EnumerateArray())
            {
                if (part.ValueKind != JsonValueKind.Object)
                {
                    throw new EngineException(EngineErrorKind.Incomplete, "Invalid Gemini content part.");
                }

                if (part.TryGetProperty("thought", out var thoughtProp) &&
                    thoughtProp.ValueKind == JsonValueKind.True)
                {
                    continue;
                }

                if (!part.TryGetProperty("text", out var textProp) || textProp.ValueKind != JsonValueKind.String)
                {
                    throw new EngineException(EngineErrorKind.Incomplete, "Non-text part in Gemini translation response.");
                }

                sb.Append(textProp.GetString());
            }
        }
        else if (hasContent || finishReason != "STOP")
        {
            throw new EngineException(EngineErrorKind.Incomplete, "Gemini candidate lacked parts.");
        }

        return (sb.ToString(), finishReason == "STOP");
    }
}
