using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Glossa.Core;

// WHY: Extract each completed JSON item object during SSE streaming so translations appear immediately without waiting for the full payload.
public sealed class IncrementalJsonObjectScanner
{
    private readonly StringBuilder _current = new(256);
    private readonly int _maxBufferBytes;
    private int _totalBytes;
    private int _braceDepth;
    private bool _inString;
    private bool _escaped;
    private bool _insideWrapperArray;
    private int _wrapperArrayDepth;

    public IncrementalJsonObjectScanner(int maxBufferBytes = ImageVisionProtocol.MaxResponseBytes)
    {
        _maxBufferBytes = maxBufferBytes;
    }

    public IReadOnlyList<string> Append(string chunk)
    {
        if (string.IsNullOrEmpty(chunk))
        {
            return [];
        }

        var delta = Encoding.UTF8.GetByteCount(chunk);
        if (_totalBytes + delta > _maxBufferBytes)
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "Streaming batch translation response was too large.");
        }

        _totalBytes += delta;
        List<string>? completed = null;

        foreach (var ch in chunk)
        {
            if (_inString)
            {
                if (_braceDepth > 0)
                {
                    _current.Append(ch);
                }

                if (_escaped)
                {
                    _escaped = false;
                }
                else if (ch == '\\')
                {
                    _escaped = true;
                }
                else if (ch == '"')
                {
                    _inString = false;
                }

                continue;
            }

            if (ch == '"')
            {
                _inString = true;
                if (_braceDepth > 0)
                {
                    _current.Append(ch);
                }

                continue;
            }

            if (ch == '[' && !_insideWrapperArray && _braceDepth <= 1)
            {
                // WHY: A response wrapped in {"paragraphs":[{...},{...}]} opens an array at depth 1; emit each inner element object individually.
                _insideWrapperArray = true;
                _wrapperArrayDepth = _braceDepth;
                _current.Clear();
                continue;
            }

            if (ch == ']' && _insideWrapperArray && _braceDepth == _wrapperArrayDepth)
            {
                _insideWrapperArray = false;
                _wrapperArrayDepth = 0;
                continue;
            }

            if (ch == '{')
            {
                var isItemStart = _insideWrapperArray
                    ? _braceDepth == _wrapperArrayDepth
                    : _braceDepth == 0;
                _braceDepth++;
                if (isItemStart)
                {
                    _current.Clear();
                    _current.Append(ch);
                }
                else if (_current.Length > 0)
                {
                    _current.Append(ch);
                }

                continue;
            }

            if (ch == '}')
            {
                if (_braceDepth <= 0)
                {
                    continue;
                }

                var isItemEnd = _insideWrapperArray
                    ? _braceDepth == _wrapperArrayDepth + 1
                    : _braceDepth == 1;

                if (_current.Length > 0)
                {
                    _current.Append(ch);
                }

                _braceDepth--;

                if (isItemEnd && _current.Length >= 2)
                {
                    var objJson = _current.ToString();
                    _current.Clear();
                    if (!IsWrapperContainerObject(objJson))
                    {
                        completed ??= [];
                        completed.Add(objJson);
                    }
                }

                continue;
            }

            if (_current.Length > 0)
            {
                _current.Append(ch);
            }
        }

        return completed ?? (IReadOnlyList<string>)[];
    }

    // WHY: Identify outer {"paragraphs":[...]} wrappers by JSON structure so valid items whose text equals "Paragraphs" are never dropped.
    private static bool IsWrapperContainerObject(string objJson)
    {
        try
        {
            using var doc = JsonDocument.Parse(objJson);
            if (doc.RootElement.ValueKind != JsonValueKind.Object)
            {
                return false;
            }

            return doc.RootElement.TryGetProperty("paragraphs", out var arr) &&
                   arr.ValueKind == JsonValueKind.Array &&
                   !doc.RootElement.TryGetProperty("i", out _) &&
                   !doc.RootElement.TryGetProperty("index", out _) &&
                   !doc.RootElement.TryGetProperty("t", out _) &&
                   !doc.RootElement.TryGetProperty("translation", out _);
        }
        catch (JsonException)
        {
            return false;
        }
    }
}

public static class TextBatchTranslationProtocol
{
    public const int AiBatchChunkSize = 20;
    public const int AiMaxConcurrentChunks = 2;

    public static string? ResolveBatchSourceLanguage(IReadOnlyList<TranslationRequest> requests)
    {
        if (requests.Count == 0)
        {
            return null;
        }

        string? common = null;
        foreach (var req in requests)
        {
            var src = string.IsNullOrWhiteSpace(req.SourceLanguage)
                ? null
                : TargetLanguageRule.NormalizeLanguageId(req.SourceLanguage);
            if (string.IsNullOrEmpty(src))
            {
                return null;
            }

            if (common is null)
            {
                common = src;
            }
            else if (!string.Equals(common, src, StringComparison.OrdinalIgnoreCase))
            {
                return null;
            }
        }

        return common;
    }

    public static string BuildSystemPrompt(string targetLanguage, string? sourceLanguage = null)
    {
        var targetLabel = LanguageCatalog.PromptLanguageLabel(targetLanguage);
        var sourceClause = string.IsNullOrWhiteSpace(sourceLanguage)
            ? string.Empty
            : $" from {LanguageCatalog.PromptLanguageLabel(sourceLanguage)}";
        return
            $"You are a fast, accurate desktop UI and document translator. " +
            $"Translate each numbered text segment{sourceClause} into {targetLabel} using the full list as shared context for consistent terminology and tone. " +
            $"Output NDJSON: one compact JSON object per line in the exact format {{\"i\":0,\"t\":\"...\"}} with no markdown code fences, commentary, or extra keys. " +
            $"Preserve brand names, @handles, #hashtags, URLs, file names, code identifiers, numbers, and timestamps accurately; keep short UI menu labels and buttons concise.";
    }

    public static string BuildUserPrompt(IReadOnlyList<TranslationRequest> requests)
    {
        var sharedSource = ResolveBatchSourceLanguage(requests);
        var includePerItemSource = sharedSource is null && requests.Any(r => !string.IsNullOrWhiteSpace(r.SourceLanguage));
        var sb = new StringBuilder(requests.Count * 56);
        sb.AppendLine("Translate every segment below and output one JSON object per line {\"i\":index,\"t\":\"translation\"}:");
        for (var i = 0; i < requests.Count; i++)
        {
            var obj = new JsonObject
            {
                ["i"] = i,
                ["s"] = requests[i].Text,
            };
            if (includePerItemSource && !string.IsNullOrWhiteSpace(requests[i].SourceLanguage))
            {
                obj["from"] = LanguageCatalog.PromptLanguageLabel(requests[i].SourceLanguage!);
            }

            sb.AppendLine(obj.ToJsonString());
        }

        return sb.ToString();
    }

    public static bool TryParseItem(string objectJson, int maxCount, out ParagraphAnswer answer)
    {
        answer = default!;
        if (string.IsNullOrWhiteSpace(objectJson))
        {
            return false;
        }

        try
        {
            using var doc = JsonDocument.Parse(objectJson);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
            {
                return false;
            }

            if (!TryReadIndex(root, out var index) || index < 0 || index >= maxCount)
            {
                return false;
            }

            var translated = ReadFirstString(root, "t", "translation", "translated", "translatedText", "text")?.Trim();
            if (string.IsNullOrEmpty(translated))
            {
                return false;
            }

            answer = new ParagraphAnswer(index, translated);
            return true;
        }
        catch (JsonException)
        {
            return false;
        }
    }

    private static bool TryReadIndex(JsonElement obj, out int index)
    {
        index = -1;
        foreach (var name in new[] { "i", "index", "id" })
        {
            foreach (var prop in obj.EnumerateObject())
            {
                if (!string.Equals(prop.Name, name, StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }

                if (prop.Value.ValueKind == JsonValueKind.Number && prop.Value.TryGetInt32(out index))
                {
                    return true;
                }

                if (prop.Value.ValueKind == JsonValueKind.String && int.TryParse(prop.Value.GetString(), out index))
                {
                    return true;
                }
            }
        }

        return false;
    }

    private static string? ReadFirstString(JsonElement obj, params string[] names)
    {
        foreach (var name in names)
        {
            foreach (var prop in obj.EnumerateObject())
            {
                if (string.Equals(prop.Name, name, StringComparison.OrdinalIgnoreCase) &&
                    prop.Value.ValueKind == JsonValueKind.String)
                {
                    return prop.Value.GetString();
                }
            }
        }

        return null;
    }
}
