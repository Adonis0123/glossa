using System.Globalization;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.Engines;

public sealed class GoogleCloudEngine : IParagraphBatchEngine
{
    private static readonly Dictionary<string, string> NamedHtmlEntities = new(StringComparer.Ordinal)
    {
        ["amp"] = "&",
        ["lt"] = "<",
        ["gt"] = ">",
        ["quot"] = "\"",
        ["apos"] = "'",
        ["nbsp"] = "\u00A0",
    };

    private readonly ISecretStore _secrets;
    private readonly HttpClient _httpClient;

    public EngineKind Kind => EngineKind.GoogleCloud;
    public string DisplayName => "Google Cloud Translation";
    public bool IsConfigured => !string.IsNullOrWhiteSpace(_secrets.GetSecret(SecretKeys.GoogleCloudKey));

    public GoogleCloudEngine(ISecretStore secrets, HttpClient? httpClient = null)
    {
        _secrets = secrets ?? throw new ArgumentNullException(nameof(secrets));
        _httpClient = httpClient ?? SafeHttp.CreateClient();
    }

    public async IAsyncEnumerable<string> TranslateAsync(
        TranslationRequest request,
        [EnumeratorCancellation] CancellationToken ct = default)
    {
        var key = _secrets.GetSecret(SecretKeys.GoogleCloudKey)?.Trim();
        if (string.IsNullOrEmpty(key))
        {
            throw new EngineException(EngineErrorKind.NotConfigured, "Enter a Google Cloud Translation key.");
        }

        var body = new JsonObject
        {
            ["q"] = EscapeHtml(request.Text),
            ["target"] = ToGoogleLanguageCode(request.TargetLanguage),
            ["format"] = "html",
        };

        if (!string.IsNullOrWhiteSpace(request.SourceLanguage))
        {
            body["source"] = ToGoogleLanguageCode(request.SourceLanguage);
        }

        using var httpRequest = SafeHttp.CreateJsonPost(new Uri(EngineDefaults.GoogleCloudEndpoint), body.ToJsonString());
        httpRequest.Headers.TryAddWithoutValidation("X-Goog-Api-Key", key);

        HttpResponseMessage response;
        try
        {
            response = await _httpClient.SendAsync(httpRequest, HttpCompletionOption.ResponseContentRead, ct).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            throw;
        }
        catch (OperationCanceledException ex)
        {
            throw new EngineException(EngineErrorKind.Timeout, "Google Cloud Translation timed out.", ex);
        }
        catch (HttpRequestException ex)
        {
            throw new EngineException(EngineErrorKind.Network, "The request could not be completed.", ex);
        }

        using (response)
        {
            SafeHttp.ValidateStandardStatus((int)response.StatusCode);
            var bytes = await response.Content.ReadAsByteArrayAsync(ct).ConfigureAwait(false);
            yield return ParseResponse(bytes);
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

        var key = _secrets.GetSecret(SecretKeys.GoogleCloudKey)?.Trim();
        if (string.IsNullOrEmpty(key))
        {
            throw new EngineException(EngineErrorKind.NotConfigured, "Enter a Google Cloud Translation key.");
        }

        var queries = new JsonArray();
        foreach (var req in requests)
        {
            queries.Add(EscapeHtml(req.Text));
        }

        var body = new JsonObject
        {
            ["q"] = queries,
            ["target"] = ToGoogleLanguageCode(requests[0].TargetLanguage),
            ["format"] = "html",
        };

        if (requests[0].SourceLanguage is { } batchSource && !string.IsNullOrWhiteSpace(batchSource))
        {
            body["source"] = ToGoogleLanguageCode(batchSource);
        }

        using var httpRequest = SafeHttp.CreateJsonPost(new Uri(EngineDefaults.GoogleCloudEndpoint), body.ToJsonString());
        httpRequest.Headers.TryAddWithoutValidation("X-Goog-Api-Key", key);

        HttpResponseMessage response;
        try
        {
            response = await _httpClient.SendAsync(httpRequest, HttpCompletionOption.ResponseContentRead, ct).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            throw;
        }
        catch (OperationCanceledException ex)
        {
            throw new EngineException(EngineErrorKind.Timeout, "Google Cloud Translation timed out.", ex);
        }
        catch (HttpRequestException ex)
        {
            throw new EngineException(EngineErrorKind.Network, "The request could not be completed.", ex);
        }

        using (response)
        {
            SafeHttp.ValidateStandardStatus((int)response.StatusCode);
            var bytes = await response.Content.ReadAsByteArrayAsync(ct).ConfigureAwait(false);
            var parsed = ParseBatchResponse(bytes);
            for (var i = 0; i < Math.Min(parsed.Count, requests.Count); i++)
            {
                if (!string.IsNullOrWhiteSpace(parsed[i]))
                {
                    yield return new ParagraphAnswer(i, parsed[i]);
                }
            }
        }
    }

    public static IReadOnlyList<string> ParseBatchResponse(ReadOnlySpan<byte> utf8Json)
    {
        try
        {
            using var doc = JsonDocument.Parse(utf8Json.ToArray());
            if (doc.RootElement.TryGetProperty("data", out var data) &&
                data.ValueKind == JsonValueKind.Object &&
                data.TryGetProperty("translations", out var translations) &&
                translations.ValueKind == JsonValueKind.Array)
            {
                var results = new List<string>(translations.GetArrayLength());
                foreach (var entry in translations.EnumerateArray())
                {
                    if (entry.TryGetProperty("translatedText", out var textProp) &&
                        textProp.ValueKind == JsonValueKind.String &&
                        textProp.GetString() is { } rawText)
                    {
                        results.Add(DecodeEntities(rawText));
                    }
                    else
                    {
                        results.Add(string.Empty);
                    }
                }

                return results;
            }
        }
        catch (JsonException ex)
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "Google didn't return a valid translation payload.", ex);
        }

        throw new EngineException(EngineErrorKind.InvalidResponse, "Google didn't return translations.");
    }

    public static string ToGoogleLanguageCode(string languageId)
    {
        var normalized = TargetLanguageRule.NormalizeLanguageId(languageId);
        if (string.Equals(normalized, TargetLanguageRule.TraditionalChinese, StringComparison.OrdinalIgnoreCase))
        {
            return "zh-TW";
        }

        if (TargetLanguageRule.IsChineseId(normalized))
        {
            return "zh-CN";
        }

        var dash = normalized.IndexOf('-');
        return dash > 0 ? normalized[..dash] : normalized;
    }

    // WHY: Google Translate v2 HTML mode requires escaping Source Text and decoding entities exactly once.
    public static string EscapeHtml(string text) =>
        text.Replace("&", "&amp;", StringComparison.Ordinal)
            .Replace("<", "&lt;", StringComparison.Ordinal)
            .Replace(">", "&gt;", StringComparison.Ordinal)
            .Replace("\"", "&quot;", StringComparison.Ordinal)
            .Replace("'", "&#39;", StringComparison.Ordinal);

    public static string ParseResponse(ReadOnlySpan<byte> utf8Json)
    {
        try
        {
            using var doc = JsonDocument.Parse(utf8Json.ToArray());
            if (doc.RootElement.TryGetProperty("data", out var data) &&
                data.ValueKind == JsonValueKind.Object &&
                data.TryGetProperty("translations", out var translations) &&
                translations.ValueKind == JsonValueKind.Array &&
                translations.GetArrayLength() > 0 &&
                translations[0].TryGetProperty("translatedText", out var textProp) &&
                textProp.ValueKind == JsonValueKind.String &&
                textProp.GetString() is { } rawText)
            {
                return DecodeEntities(rawText);
            }
        }
        catch (JsonException ex)
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "Google didn't return a valid translation payload.", ex);
        }

        throw new EngineException(EngineErrorKind.InvalidResponse, "Google didn't return a translation.");
    }

    public static string DecodeEntities(string text)
    {
        if (!text.Contains('&'))
        {
            return text;
        }

        var sb = new StringBuilder(text.Length);
        var cursor = 0;
        while (cursor < text.Length)
        {
            if (text[cursor] == '&')
            {
                var semi = text.IndexOf(';', cursor + 1);
                if (semi > cursor + 1 && semi - cursor < 32)
                {
                    var name = text[(cursor + 1)..semi];
                    string? decoded = null;
                    if (NamedHtmlEntities.TryGetValue(name, out var named))
                    {
                        decoded = named;
                    }
                    else if (name.StartsWith('#'))
                    {
                        var isHex = name.StartsWith("#x", StringComparison.OrdinalIgnoreCase);
                        var digits = isHex ? name.AsSpan(2) : name.AsSpan(1);
                        var style = isHex ? NumberStyles.AllowHexSpecifier : NumberStyles.None;
                        if (uint.TryParse(digits, style, CultureInfo.InvariantCulture, out var codePoint) &&
                            Rune.TryCreate((int)codePoint, out var rune))
                        {
                            decoded = rune.ToString();
                        }
                    }

                    if (decoded is not null)
                    {
                        sb.Append(decoded);
                        cursor = semi + 1;
                        continue;
                    }
                }
            }

            sb.Append(text[cursor]);
            cursor++;
        }

        return sb.ToString();
    }
}
