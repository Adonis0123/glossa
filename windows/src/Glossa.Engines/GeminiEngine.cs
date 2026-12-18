using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.Engines;

public sealed class GeminiEngine : ITranslationEngine
{
    private readonly ISecretStore _secrets;
    private readonly HttpClient _httpClient;

    public EngineKind Kind => EngineKind.Gemini;
    public string DisplayName => "Gemini";
    public bool IsConfigured => GetValidatedKey(_secrets) is not null;

    public GeminiEngine(ISecretStore secrets, HttpClient? httpClient = null)
    {
        _secrets = secrets ?? throw new ArgumentNullException(nameof(secrets));
        _httpClient = httpClient ?? SafeHttp.CreateClient();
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

        var body = BuildRequestBody(request);
        var url = new Uri(EngineDefaults.GeminiEndpoint);
        using var httpRequest = SafeHttp.CreateJsonPost(url, body.ToJsonString());
        httpRequest.Headers.TryAddWithoutValidation("x-goog-api-key", key);
        httpRequest.Headers.TryAddWithoutValidation("Accept", "text/event-stream");

        ct.ThrowIfCancellationRequested();
        await foreach (var piece in SafeHttp.StreamSseAsync(_httpClient, httpRequest, SseFormat.Gemini, ct).ConfigureAwait(false))
        {
            yield return piece;
        }
    }

    public static JsonObject BuildRequestBody(TranslationRequest request, string? model = null)
    {
        var effectiveModel = string.IsNullOrWhiteSpace(model) ? EngineDefaults.GeminiModel : model.Trim();
        // WHY: Gemini 2.5 Flash uses thinkingBudget=0 (2.5 Pro requires thinking), while Gemini 3.x uses thinkingLevel="MINIMAL".
        JsonObject? thinkingConfig = null;
        if (effectiveModel.StartsWith("gemini-2.5-flash", StringComparison.OrdinalIgnoreCase))
        {
            thinkingConfig = new JsonObject { ["thinkingBudget"] = 0 };
        }
        else if (effectiveModel.StartsWith("gemini-3", StringComparison.OrdinalIgnoreCase))
        {
            thinkingConfig = new JsonObject { ["thinkingLevel"] = EngineDefaults.GeminiThinkingLevel };
        }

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
