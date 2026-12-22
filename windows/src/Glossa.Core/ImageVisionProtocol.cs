using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Glossa.Core;

public static class ImageVisionProtocol
{
    public const int MaxResponseBytes = 256 * 1024;

    public static string BuildSystemPrompt() =>
        "You are a precise multimodal image translator. " +
        "You will receive an image and a JSON list of OCR-detected text regions, each with an index, " +
        "normalized 0-1000 bounding box [ymin, xmin, ymax, xmax], draft OCR text, target language, " +
        "and optional userEdited flag. " +
        "For each region index, inspect the actual text visible in that region of the image to fix OCR typos, " +
        "icon noise, broken words, or missing words/lines (if userEdited is true, keep the provided text as source while still " +
        "using the image for context). Then translate each region accurately and naturally into its target language, " +
        "keeping UI labels and buttons concise and matching page tone. " +
        "Return ONLY valid JSON in the exact format " +
        "{\"paragraphs\":[{\"index\":0,\"source\":\"...\",\"translation\":\"...\"}]} " +
        "with each paragraph object on its own line, and no markdown code fences, commentary, or extra keys. " +
        "Keep non-translatable codes, @handles, #hashtags, numbers, and URLs unchanged.";

    public static bool TryParseStreamingItem(
        string objectJson,
        IReadOnlyDictionary<int, ImageParagraphInput> expectedByIndex,
        HashSet<int> seen,
        out ImageParagraphTranslation result)
    {
        result = default!;
        if (string.IsNullOrWhiteSpace(objectJson))
        {
            return false;
        }

        try
        {
            using var doc = JsonDocument.Parse(objectJson);
            var item = doc.RootElement;
            if (item.ValueKind != JsonValueKind.Object)
            {
                return false;
            }

            if (!TryReadIndex(item, out var index) ||
                !expectedByIndex.TryGetValue(index, out var input) ||
                !seen.Add(index))
            {
                return false;
            }

            var translated = ReadFirstString(item, "translation", "translated", "translatedText", "t")?.Trim();
            if (string.IsNullOrEmpty(translated))
            {
                seen.Remove(index);
                return false;
            }

            var correctedSource = input.IsSourceCorrected
                ? null
                : ReadFirstString(item, "source", "correctedSource", "original", "s")?.Trim();
            if (string.IsNullOrWhiteSpace(correctedSource))
            {
                correctedSource = null;
            }

            result = new ImageParagraphTranslation(index, correctedSource, translated);
            return true;
        }
        catch (JsonException)
        {
            return false;
        }
    }

    public static string BuildUserPrompt(
        IReadOnlyList<ImageParagraphInput> paragraphs,
        int imagePixelWidth,
        int imagePixelHeight)
    {
        var width = Math.Max(1.0, imagePixelWidth);
        var height = Math.Max(1.0, imagePixelHeight);
        var items = new JsonArray();

        foreach (var p in paragraphs)
        {
            var ymin = NormalizeCoord(p.Bounds.Y, height);
            var xmin = NormalizeCoord(p.Bounds.X, width);
            var ymax = NormalizeCoord(p.Bounds.Y + p.Bounds.Height, height);
            var xmax = NormalizeCoord(p.Bounds.X + p.Bounds.Width, width);

            var obj = new JsonObject
            {
                ["index"] = p.Index,
                ["box"] = new JsonArray { ymin, xmin, ymax, xmax },
                ["ocr"] = p.OcrText,
                ["target"] = LanguageCatalog.PromptLanguageLabel(p.TargetLanguage),
            };
            if (p.IsSourceCorrected)
            {
                obj["userEdited"] = true;
            }

            items.Add(obj);
        }

        var payload = new JsonObject { ["paragraphs"] = items };
        return "Translate every listed region in the image and return JSON matching the schema:\n" +
               payload.ToJsonString();
    }

    public static IReadOnlyList<ImageParagraphTranslation> ParseResponse(
        string rawText,
        IReadOnlyList<ImageParagraphInput> expected)
    {
        if (string.IsNullOrWhiteSpace(rawText))
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "Image translation response was empty.");
        }

        var expectedByIndex = expected.ToDictionary(p => p.Index);
        if (expectedByIndex.Count == 0)
        {
            return [];
        }

        var jsonText = ExtractJsonPayload(rawText);
        JsonDocument doc;
        try
        {
            doc = JsonDocument.Parse(jsonText);
        }
        catch (JsonException ex)
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "Could not parse image translation response.", ex);
        }

        using (doc)
        {
            JsonElement listElement;
            if (doc.RootElement.ValueKind == JsonValueKind.Array)
            {
                listElement = doc.RootElement;
            }
            else if (doc.RootElement.ValueKind == JsonValueKind.Object &&
                     TryGetPropertyIgnoreCase(doc.RootElement, "paragraphs", out var paragraphsProp) &&
                     paragraphsProp.ValueKind == JsonValueKind.Array)
            {
                listElement = paragraphsProp;
            }
            else
            {
                throw new EngineException(EngineErrorKind.InvalidResponse, "Image translation JSON lacked a paragraphs array.");
            }

            var results = new List<ImageParagraphTranslation>(expected.Count);
            var seen = new HashSet<int>();

            foreach (var item in listElement.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.Object)
                {
                    continue;
                }

                if (!TryReadIndex(item, out var index) ||
                    !expectedByIndex.TryGetValue(index, out var input) ||
                    !seen.Add(index))
                {
                    continue;
                }

                var translated = ReadFirstString(item, "translation", "translated", "translatedText")?.Trim();
                if (string.IsNullOrEmpty(translated))
                {
                    continue;
                }

                var correctedSource = input.IsSourceCorrected
                    ? null
                    : ReadFirstString(item, "source", "correctedSource", "original")?.Trim();
                if (string.IsNullOrWhiteSpace(correctedSource))
                {
                    correctedSource = null;
                }

                results.Add(new ImageParagraphTranslation(index, correctedSource, translated));
            }

            if (results.Count == 0)
            {
                throw new EngineException(EngineErrorKind.InvalidResponse, "Image translation returned no matching paragraphs.");
            }

            return results;
        }
    }

    public static bool IsLikelyVisionUnsupportedError(EngineException exception)
    {
        ArgumentNullException.ThrowIfNull(exception);
        if (exception.Kind is EngineErrorKind.Unauthorized or EngineErrorKind.RateLimited or
            EngineErrorKind.BillingRequired or EngineErrorKind.AccessDenied or
            EngineErrorKind.ContentBlocked or EngineErrorKind.Timeout or
            EngineErrorKind.NotConfigured or EngineErrorKind.LanguagePackMissing)
        {
            return false;
        }

        if (exception.Kind == EngineErrorKind.InvalidResponse)
        {
            return true;
        }

        if (exception.Kind == EngineErrorKind.Network)
        {
            var msg = exception.Message ?? string.Empty;
            if (msg.StartsWith("HTTP 400", StringComparison.OrdinalIgnoreCase) ||
                msg.StartsWith("HTTP 415", StringComparison.OrdinalIgnoreCase) ||
                msg.StartsWith("HTTP 422", StringComparison.OrdinalIgnoreCase))
            {
                return true;
            }
        }

        return false;
    }

    public static void AppendBounded(StringBuilder sb, ref int totalBytes, string piece)
    {
        if (string.IsNullOrEmpty(piece))
        {
            return;
        }

        var delta = Encoding.UTF8.GetByteCount(piece);
        if (totalBytes + delta > MaxResponseBytes)
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "Image translation response was too large.");
        }

        totalBytes += delta;
        sb.Append(piece);
    }

    private static int NormalizeCoord(double value, double dimension) =>
        Math.Clamp((int)Math.Round(value / dimension * 1000.0), 0, 1000);

    private static string ExtractJsonPayload(string raw)
    {
        var trimmed = raw.Trim();
        if (trimmed.StartsWith("```", StringComparison.Ordinal))
        {
            var firstNewline = trimmed.IndexOf('\n');
            if (firstNewline > 0)
            {
                trimmed = trimmed[(firstNewline + 1)..];
                var closingFence = trimmed.LastIndexOf("```", StringComparison.Ordinal);
                if (closingFence >= 0)
                {
                    trimmed = trimmed[..closingFence];
                }
                trimmed = trimmed.Trim();
            }
        }

        if ((trimmed.StartsWith('{') && trimmed.EndsWith('}')) ||
            (trimmed.StartsWith('[') && trimmed.EndsWith(']')))
        {
            return trimmed;
        }

        var firstObj = trimmed.IndexOf('{');
        var lastObj = trimmed.LastIndexOf('}');
        if (firstObj >= 0 && lastObj > firstObj)
        {
            return trimmed[firstObj..(lastObj + 1)];
        }

        var firstArr = trimmed.IndexOf('[');
        var lastArr = trimmed.LastIndexOf(']');
        if (firstArr >= 0 && lastArr > firstArr)
        {
            return trimmed[firstArr..(lastArr + 1)];
        }

        return trimmed;
    }

    private static bool TryReadIndex(JsonElement obj, out int index)
    {
        index = -1;
        if (!TryGetPropertyIgnoreCase(obj, "index", out var prop))
        {
            return false;
        }

        if (prop.ValueKind == JsonValueKind.Number && prop.TryGetInt32(out index))
        {
            return true;
        }

        if (prop.ValueKind == JsonValueKind.String && int.TryParse(prop.GetString(), out index))
        {
            return true;
        }

        return false;
    }

    private static string? ReadFirstString(JsonElement obj, params string[] names)
    {
        foreach (var name in names)
        {
            if (TryGetPropertyIgnoreCase(obj, name, out var prop) && prop.ValueKind == JsonValueKind.String)
            {
                return prop.GetString();
            }
        }

        return null;
    }

    private static bool TryGetPropertyIgnoreCase(JsonElement obj, string name, out JsonElement value)
    {
        foreach (var prop in obj.EnumerateObject())
        {
            if (string.Equals(prop.Name, name, StringComparison.OrdinalIgnoreCase))
            {
                value = prop.Value;
                return true;
            }
        }

        value = default;
        return false;
    }
}
