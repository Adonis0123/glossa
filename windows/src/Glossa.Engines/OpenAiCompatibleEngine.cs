using System.Runtime.CompilerServices;
using System.Text.Json;
using System.Text.Json.Nodes;
using Glossa.Core;

namespace Glossa.Engines;

public sealed record ApiEndpointPreset(string Name, string BaseUrl, string Model, string Note);

public sealed class OpenAiCompatibleEngine : ITranslationEngine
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
            // WHY: Suppress default chain-of-thought delay on known Gemini 2.5 Flash and Gemini 3.x translation models.
            if (model.StartsWith("gemini-2.5-flash", StringComparison.OrdinalIgnoreCase))
            {
                body["reasoning_effort"] = "none";
            }
            else if (model.StartsWith("gemini-3", StringComparison.OrdinalIgnoreCase))
            {
                body["reasoning_effort"] = "minimal";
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
}
