using System.Globalization;
using System.Text;

namespace Glossa.Core;

public static class TargetLanguageRule
{
    public const string Chinese = "zh-Hans";
    public const string TraditionalChinese = "zh-Hant";
    public const string English = "en";

    public sealed record Analysis(
        IReadOnlyList<string> Candidates,
        bool IsConfident,
        string? ContextualSource = null)
    {
        public string? Source => Candidates.Count > 0 ? Candidates[0] : null;
        public string Target => IsChineseId(Source) ? English : Chinese;
    }

    private static readonly HashSet<string> FrenchWords = new(StringComparer.OrdinalIgnoreCase)
    {
        "bonjour", "bonsoir", "salut", "merci", "beaucoup", "oui", "non", "tout", "tous", "toute", "toutes",
        "le", "la", "les", "un", "une", "des", "du", "au", "aux", "monde", "comment", "allez", "vous",
        "est", "sont", "suis", "sommes", "dans", "pour", "avec", "sans", "sur", "sous", "mais", "donc",
        "car", "chez", "cette", "cet", "ces", "mon", "ton", "son", "notre", "votre", "leur", "leurs",
        "je", "elle", "nous", "ils", "elles", "qui", "quoi", "dont", "quand", "très", "être", "avoir", "faire",
        "bienvenue", "aujourd'hui", "demain", "toujours", "jamais", "rien", "personne", "quelque",
        "utiliser", "ajouter", "supprimer", "modifier", "ouvrir", "fermer", "afficher", "masquer",
    };

    private static readonly HashSet<string> SpanishWords = new(StringComparer.OrdinalIgnoreCase)
    {
        "hola", "adiós", "adios", "gracias", "por", "favor", "buenos", "buenas", "días", "dias",
        "tardes", "noches", "casa", "bonita", "bonito", "cómo", "como", "estás", "estas", "está", "esta",
        "qué", "que", "quién", "quien", "dónde", "donde", "cuándo", "cuando", "para", "con", "sin",
        "una", "uno", "unos", "unas", "del", "los", "las", "el", "pero", "muy", "todo", "todos",
        "nada", "siempre", "nunca", "también", "tambien", "porque", "usted", "ustedes", "nosotros",
        "bienvenido", "señor", "senor", "señora", "tiempo", "mundo", "nuevo", "nueva",
    };

    private static readonly HashSet<string> GermanWords = new(StringComparer.OrdinalIgnoreCase)
    {
        "guten", "morgen", "tag", "abend", "nacht", "danke", "bitte", "hallo", "tschüss", "tschuss",
        "und", "oder", "aber", "nicht", "kein", "keine", "der", "die", "das", "den", "dem", "des",
        "ein", "eine", "einen", "einem", "einer", "ist", "sind", "war", "mit", "auf", "für", "fur",
        "von", "aus", "nach", "bei", "wie", "geht", "ihnen", "dir", "wir", "sie", "ich", "willkommen",
        "heute", "immer", "alles", "nichts", "datei", "einstellungen", "sprache",
    };

    private static readonly HashSet<string> ItalianWords = new(StringComparer.OrdinalIgnoreCase)
    {
        "ciao", "buongiorno", "buonasera", "grazie", "prego", "arrivederci", "bella", "bello",
        "come", "stai", "sta", "questo", "questa", "sono", "siamo", "della", "dello", "degli", "delle",
        "nella", "nello", "perché", "perche", "tutto", "tutti", "molto", "anche", "ancora",
    };

    private static readonly HashSet<string> PortugueseWords = new(StringComparer.OrdinalIgnoreCase)
    {
        "olá", "ola", "obrigado", "obrigada", "bom", "boa", "dia", "tarde", "noite", "tudo", "bem",
        "você", "voce", "vocês", "não", "nao", "sim", "muito", "para", "com", "uma", "dos", "das",
        "está", "estão", "isso", "isto", "também", "tambem", "mundo",
    };

    private static readonly HashSet<string> CommonEnglishWords = new(StringComparer.OrdinalIgnoreCase)
    {
        "the", "and", "for", "that", "this", "with", "from", "your", "you", "are", "was", "were",
        "will", "can", "have", "has", "had", "not", "no", "but", "all", "any", "new", "open", "close",
        "save", "saved", "copy", "paste", "cut", "edit", "view", "file", "files", "window", "seat",
        "book", "hover", "click", "press", "drag", "screen", "image", "text", "translate", "translation",
        "settings", "setting", "language", "engine", "engines", "model", "key", "shortcut", "shortcuts",
        "worktree", "frags", "claude", "code", "meeting", "starts", "welcome", "point", "sentence",
        "trigger", "result", "right", "next", "pointer", "capture", "area", "changes", "automatically",
        "project", "choose", "duck", "when", "say", "read", "write", "hello", "world", "love",
        "prod", "jenkin", "jenkins", "server", "restart", "status", "error", "retry", "cancel",
        "add", "create", "remove", "delete", "share", "post", "reply", "resolve", "push", "revert",
        "search", "select", "show", "hide", "mark", "find", "use", "change", "move", "rename", "clear",
        "sort", "filter", "report", "preview", "send", "submit", "update", "refresh", "upload", "download",
        "go", "here", "previous", "friend", "photo", "video", "link", "thread", "message", "notification",
        "people", "history", "leave", "back", "my", "her", "his", "our", "their", "don't", "don’t",
    };

    public static string Target(string text) => Analyze(text).Target;
    public static string TargetFor(string text) => Analyze(text).Target;
    public static string? Detect(string text) => Analyze(text).Source;

    public static IReadOnlyList<string> Candidates(string text, int maximum = 3)
    {
        if (maximum <= 0)
        {
            return [];
        }

        return Analyze(text, maximum).Candidates;
    }

    public static Analysis Analyze(string text, int maximum = 3)
    {
        var maxCount = Math.Max(1, maximum);
        if (string.IsNullOrWhiteSpace(text))
        {
            return new Analysis([], IsConfident: false);
        }

        int hanCount = 0, kanaCount = 0, hangulCount = 0, cyrillicCount = 0, arabicCount = 0, thaiCount = 0, devanagariCount = 0;
        int anyLetterCount = 0, asciiLetterCount = 0;

        foreach (var rune in text.EnumerateRunes())
        {
            var v = rune.Value;
            if (IsKana(v))
            {
                kanaCount++;
                anyLetterCount++;
            }
            else if (IsHangul(v))
            {
                hangulCount++;
                anyLetterCount++;
            }
            else if (IsHan(v))
            {
                hanCount++;
                anyLetterCount++;
            }
            else if (v is >= 0x0400 and <= 0x052F)
            {
                cyrillicCount++;
                anyLetterCount++;
            }
            else if (v is >= 0x0600 and <= 0x06FF or >= 0x0750 and <= 0x077F)
            {
                arabicCount++;
                anyLetterCount++;
            }
            else if (v is >= 0x0E00 and <= 0x0E7F)
            {
                thaiCount++;
                anyLetterCount++;
            }
            else if (v is >= 0x0900 and <= 0x097F)
            {
                devanagariCount++;
                anyLetterCount++;
            }
            else if (Rune.IsLetter(rune))
            {
                anyLetterCount++;
                if (v <= 0x7F)
                {
                    asciiLetterCount++;
                }
            }
        }

        if (anyLetterCount == 0)
        {
            return new Analysis([], IsConfident: false);
        }

        var results = new List<string>(4);
        var confident = false;

        if (kanaCount > 0)
        {
            results.Add("ja");
            confident = kanaCount + hanCount >= 2;
        }
        else if (hangulCount > 0 && hangulCount >= hanCount)
        {
            results.Add("ko");
            confident = hangulCount >= 2;
        }
        else if (IsChinese(text, hanCount))
        {
            results.Add(Chinese);
            confident = hanCount >= 2;
        }
        else if (cyrillicCount > asciiLetterCount)
        {
            results.Add("ru");
            confident = cyrillicCount >= 3;
        }
        else if (arabicCount > asciiLetterCount)
        {
            results.Add("ar");
            confident = arabicCount >= 3;
        }
        else if (thaiCount > asciiLetterCount)
        {
            results.Add("th");
            confident = thaiCount >= 3;
        }
        else if (devanagariCount > asciiLetterCount)
        {
            results.Add("hi");
            confident = devanagariCount >= 3;
        }

        if (results.Count == 0)
        {
            var (latinLang, latinConfident, secondary) = DetectLatinLanguage(text);
            results.Add(latinLang);
            if (secondary is not null && !string.Equals(secondary, latinLang, StringComparison.OrdinalIgnoreCase))
            {
                results.Add(secondary);
            }
            confident = latinConfident;
        }
        else if (asciiLetterCount > 0 && !results.Contains(English))
        {
            results.Add(English);
        }

        if (results.Count > maxCount)
        {
            results = results.Take(maxCount).ToList();
        }

        return new Analysis(results, confident);
    }

    private static (string Primary, bool IsConfident, string? Secondary) DetectLatinLanguage(string text)
    {
        var tokens = ExtractWordTokens(text);
        if (tokens.Count == 0)
        {
            return (English, false, null);
        }

        double en = 0, fr = 0, es = 0, de = 0, it = 0, pt = 0;

        if (text.Contains('¡') || text.Contains('¿') || text.Contains('ñ') || text.Contains('Ñ'))
        {
            es += 3.0;
        }

        foreach (var ch in text)
        {
            switch (char.ToLowerInvariant(ch))
            {
                case 'ß' or 'ä' or 'ö' or 'ü':
                    de += 1.8;
                    break;
                case 'à' or 'è' or 'ù' or 'ê' or 'î' or 'ô' or 'œ' or 'ë' or 'ï':
                    fr += 1.6;
                    break;
                case 'ç':
                    fr += 1.3;
                    pt += 1.3;
                    break;
                case 'ã' or 'õ':
                    pt += 2.2;
                    break;
                case 'á' or 'í' or 'ó' or 'ú':
                    es += 1.3;
                    pt += 1.0;
                    break;
                case 'é':
                    fr += 1.1;
                    es += 1.0;
                    pt += 0.8;
                    break;
            }
        }

        int englishWords = 0, homographs = 0;
        foreach (var rawToken in tokens)
        {
            if (IsIdentifier(rawToken))
            {
                en += 2.0;
                continue;
            }

            var lower = rawToken.ToLowerInvariant();
            var matchedAny = false;

            if (CommonEnglishWords.Contains(lower) || HasEnglishMorphology(lower))
            {
                englishWords++;
                matchedAny = true;
            }
            else if (lower is "comment" or "tag" or "car" or "son" or "come" or "war" or "die" or "fur")
            {
                homographs++;
            }
            if (FrenchWords.Contains(lower))
            {
                fr += 2.2;
                matchedAny = true;
            }
            if (SpanishWords.Contains(lower))
            {
                es += 2.2;
                matchedAny = true;
            }
            if (GermanWords.Contains(lower))
            {
                de += 2.2;
                matchedAny = true;
            }
            if (ItalianWords.Contains(lower))
            {
                it += 2.1;
                matchedAny = true;
            }
            if (PortugueseWords.Contains(lower))
            {
                pt += 2.1;
                matchedAny = true;
            }

            if (!matchedAny)
            {
                if (lower.EndsWith("tion", StringComparison.Ordinal) || lower.EndsWith("ment", StringComparison.Ordinal))
                {
                    en += 0.6;
                    fr += 0.5;
                }
                else if (lower.EndsWith("ing", StringComparison.Ordinal) ||
                         lower.EndsWith("ed", StringComparison.Ordinal) ||
                         lower.EndsWith("ly", StringComparison.Ordinal) ||
                         lower.EndsWith("ness", StringComparison.Ordinal))
                {
                    en += 1.2;
                }
                else if (IsAllAscii(rawToken))
                {
                    en += 0.75;
                }
            }
        }

        // WHY: "New tag" and "Add a comment" share a word with German or French.
        // Count the English meaning only with an independent clue in the same text.
        if (englishWords > 0) en += (englishWords + homographs) * 1.6;

        var scored = new (string Lang, double Score)[]
        {
            (English, en),
            ("fr", fr),
            ("es", es),
            ("de", de),
            ("it", it),
            ("pt", pt),
        };

        Array.Sort(scored, static (a, b) =>
        {
            var cmp = b.Score.CompareTo(a.Score);
            return cmp != 0 ? cmp : string.CompareOrdinal(a.Lang, b.Lang);
        });

        var best = scored[0];
        var runnerUp = scored[1];
        var confident = best.Score >= 3.0 && best.Score >= runnerUp.Score + 1.5;
        var secondary = runnerUp.Score > 0.5 ? runnerUp.Lang : (best.Lang != English ? English : null);
        return (best.Lang, confident, secondary);
    }

    public static List<string> ExtractWordTokens(string text)
    {
        var tokens = new List<string>();
        var sb = new StringBuilder();
        foreach (var ch in text)
        {
            if (char.IsLetterOrDigit(ch) && !IsHan(ch) && !IsKana(ch) && !IsHangul(ch))
            {
                sb.Append(ch);
            }
            else if ((ch is '-' or '‑' or '\'' or '’') && sb.Length > 0)
            {
                sb.Append(ch);
            }
            else if (sb.Length > 0)
            {
                var token = sb.ToString().Trim('-', '‑', '\'', '’');
                if (token.Length > 0 && token.Any(char.IsLetter))
                {
                    tokens.Add(token);
                }
                sb.Clear();
            }
        }

        if (sb.Length > 0)
        {
            var token = sb.ToString().Trim('-', '‑', '\'', '’');
            if (token.Length > 0 && token.Any(char.IsLetter))
            {
                tokens.Add(token);
            }
        }

        return tokens;
    }

    public static bool IsIdentifier(string word)
    {
        if (string.IsNullOrEmpty(word))
        {
            return false;
        }

        if (word.Any(char.IsDigit))
        {
            return true;
        }

        if (word.Length <= 6 && word.All(c => !char.IsLetter(c) || char.IsUpper(c)) && word.Any(char.IsUpper))
        {
            return true;
        }

        var hasLower = word.Any(char.IsLower);
        var hasInnerUpper = word.Length > 1 && word.AsSpan(1).ToString().Any(char.IsUpper);
        return hasLower && hasInnerUpper;
    }

    private static bool HasEnglishMorphology(string lower) =>
        lower.Length >= 5 &&
        (lower.EndsWith("ing", StringComparison.Ordinal) ||
         lower.EndsWith("ings", StringComparison.Ordinal) ||
         lower.EndsWith("ed", StringComparison.Ordinal) ||
         lower.EndsWith("ness", StringComparison.Ordinal) ||
         lower.EndsWith("less", StringComparison.Ordinal) ||
         lower.EndsWith("able", StringComparison.Ordinal) ||
         lower.EndsWith("ship", StringComparison.Ordinal) ||
         lower.EndsWith("tree", StringComparison.Ordinal));

    private static bool IsAllAscii(string s)
    {
        foreach (var c in s)
        {
            if (c > 0x7F) return false;
        }
        return true;
    }

    private static bool IsChinese(string text, int hanCount)
    {
        if (hanCount <= 0)
        {
            return false;
        }

        // WHY: Counting each Han character against ASCII words keeps "I love 北京" in English
        // while classifying "prod jenkin ec2在重启吗?" as Chinese (4 Han > 3 Latin words).
        var latinWords = CountAsciiWords(text);
        return hanCount > latinWords;
    }

    private static int CountAsciiWords(string text)
    {
        var count = 0;
        var inWord = false;
        foreach (var ch in text)
        {
            var isAsciiWordChar = ch <= 0x7F && (char.IsAsciiLetter(ch) || char.IsAsciiDigit(ch));
            if (isAsciiWordChar)
            {
                if (!inWord)
                {
                    count++;
                    inWord = true;
                }
            }
            else
            {
                inWord = false;
            }
        }
        return count;
    }

    public static bool IsChineseId(string? languageId)
    {
        if (string.IsNullOrWhiteSpace(languageId))
        {
            return false;
        }

        var lower = languageId.Trim().ToLowerInvariant();
        return lower == "zh" || lower.StartsWith("zh-", StringComparison.Ordinal) || lower.StartsWith("zh_", StringComparison.Ordinal);
    }

    public static string NormalizeLanguageId(string? languageId)
    {
        if (string.IsNullOrWhiteSpace(languageId))
        {
            return string.Empty;
        }

        var trimmed = languageId.Trim().Replace('_', '-');
        var lower = trimmed.ToLowerInvariant();
        return lower switch
        {
            "zh" or "zh-cn" or "zh-hans" or "zh-sg" or "zh-hans-cn" => Chinese,
            "zh-tw" or "zh-hk" or "zh-mo" or "zh-hant" or "zh-hant-tw" or "zh-hant-hk" => TraditionalChinese,
            "en" or "en-us" => English,
            "pt-br" => "pt-BR",
            _ => trimmed.Contains('-') ? NormalizeBcp47Case(trimmed) : lower,
        };
    }

    private static string NormalizeBcp47Case(string tag)
    {
        var parts = tag.Split('-');
        for (var i = 0; i < parts.Length; i++)
        {
            if (i == 0)
            {
                parts[i] = parts[i].ToLowerInvariant();
            }
            else if (parts[i].Length == 4)
            {
                parts[i] = char.ToUpperInvariant(parts[i][0]) + parts[i][1..].ToLowerInvariant();
            }
            else if (parts[i].Length == 2)
            {
                parts[i] = parts[i].ToUpperInvariant();
            }
        }
        return string.Join('-', parts);
    }

    public static bool IsHan(int codePoint) =>
        codePoint is (>= 0x4E00 and <= 0x9FFF)
            or (>= 0x3400 and <= 0x4DBF)
            or (>= 0xF900 and <= 0xFAFF)
            or (>= 0x20000 and <= 0x2CEAF);

    internal static bool IsKana(int codePoint) =>
        codePoint is (>= 0x3040 and <= 0x30FF)
            or (>= 0x31F0 and <= 0x31FF)
            or (>= 0xFF65 and <= 0xFF9F);

    internal static bool IsHangul(int codePoint) =>
        codePoint is (>= 0xAC00 and <= 0xD7AF)
            or (>= 0x1100 and <= 0x11FF)
            or (>= 0x3130 and <= 0x318F);
}

public sealed class ImageLanguage
{
    public TargetLanguageRule.Analysis Document { get; }
    public bool HasEnglishContext { get; }

    public ImageLanguage(IEnumerable<string> paragraphs)
    {
        var list = paragraphs as IReadOnlyList<string> ?? paragraphs.ToList();
        Document = TargetLanguageRule.Analyze(string.Join("\n", list));

        var substantialBytes = 0;
        var englishBytes = 0;
        foreach (var p in list)
        {
            var bytes = Encoding.UTF8.GetByteCount(p);
            if (bytes < 28)
            {
                continue;
            }
            substantialBytes += bytes;
            if (string.Equals(TargetLanguageRule.Detect(p), TargetLanguageRule.English, StringComparison.OrdinalIgnoreCase))
            {
                englishBytes += bytes;
            }
        }

        HasEnglishContext = englishBytes >= 28 &&
                            (string.Equals(Document.Source, TargetLanguageRule.English, StringComparison.OrdinalIgnoreCase) ||
                             englishBytes * 2 > substantialBytes);
    }

    public string? SourceHint(string text)
    {
        if (!HasEnglishContext || string.IsNullOrWhiteSpace(text))
        {
            return null;
        }

        if (Encoding.UTF8.GetByteCount(text) > 72)
        {
            return null;
        }

        foreach (var ch in text)
        {
            if (char.IsLetter(ch) && ch > 0x7F)
            {
                return null;
            }
        }

        var words = TargetLanguageRule.ExtractWordTokens(text);
        if (words.Count is < 1 or > 5)
        {
            return null;
        }

        var analysis = TargetLanguageRule.Analyze(text);
        // WHY: An ambiguous label such as "Open Tag" still needs the document
        // hint when English narrowly outranks another candidate.
        if (analysis.IsConfident || analysis.Candidates.Count < 2)
        {
            return null;
        }

        var hasEnglishWord = words.Any(w => w.Length >= 3 && string.Equals(TargetLanguageRule.Detect(w), TargetLanguageRule.English, StringComparison.OrdinalIgnoreCase));
        return hasEnglishWord ? TargetLanguageRule.English : null;
    }

    public TargetLanguageRule.Analysis? SelectionAnalysis(string text)
    {
        var hint = SourceHint(text);
        return hint is null ? null : new TargetLanguageRule.Analysis([hint], IsConfident: false, ContextualSource: hint);
    }

    public static bool AlreadyTranslated(TranslationRequest request)
    {
        var targetNorm = TargetLanguageRule.NormalizeLanguageId(request.TargetLanguage);
        if (!string.IsNullOrWhiteSpace(request.SourceLanguage))
        {
            return string.Equals(
                TargetLanguageRule.NormalizeLanguageId(request.SourceLanguage),
                targetNorm,
                StringComparison.OrdinalIgnoreCase);
        }

        if (request.Analysis is not { IsConfident: true, Source: { } source })
        {
            return false;
        }

        if (!string.Equals(TargetLanguageRule.NormalizeLanguageId(source), targetNorm, StringComparison.OrdinalIgnoreCase))
        {
            return false;
        }

        var containsHan = request.Text.EnumerateRunes().Any(r => TargetLanguageRule.IsHan(r.Value));
        if (string.Equals(source, TargetLanguageRule.English, StringComparison.OrdinalIgnoreCase))
        {
            return !containsHan;
        }

        if (TargetLanguageRule.IsChineseId(source))
        {
            if (request.Text.Any(char.IsAsciiLetter))
            {
                return false;
            }
            return TargetLanguageRule.IsChineseId(TargetLanguageRule.Detect(request.Text));
        }

        return false;
    }

    public static bool IsLiteral(string text)
    {
        if (string.IsNullOrEmpty(text))
        {
            return true;
        }

        var letterCount = 0;
        var digitCount = 0;
        var allTimecodeNoiseLetters = true;
        var allUppercaseCodeChars = true;

        foreach (var ch in text)
        {
            if (char.IsLetter(ch))
            {
                letterCount++;
                if (!"xXIil".Contains(ch))
                {
                    allTimecodeNoiseLetters = false;
                }
            }

            if (char.IsNumber(ch))
            {
                digitCount++;
            }

            var isCodeChar = ch <= 0x7F && (char.IsAsciiLetterUpper(ch) || char.IsAsciiDigit(ch) || ch == '-' || ch == '_');
            if (!isCodeChar)
            {
                allUppercaseCodeChars = false;
            }
        }

        if (letterCount == 0)
        {
            return true;
        }

        var utf8Bytes = Encoding.UTF8.GetByteCount(text);
        if (utf8Bytes <= 32 && digitCount > 0 && allUppercaseCodeChars)
        {
            return true;
        }

        // WHY: Keep acronym handling consistent with Swift. A short uppercase code still needs a digit.
        return text.Contains(':') && digitCount >= 6 && letterCount <= 3 && allTimecodeNoiseLetters;
    }
}

public static class LanguageCatalog
{
    public const int RecentLimit = 4;

    public static readonly IReadOnlyList<string> All =
    [
        "zh-Hans", "en", "zh-Hant", "ja", "ko", "fr", "de", "es", "it", "pt-BR",
        "ru", "ar", "vi", "th", "id", "tr", "nl", "pl", "uk", "hi",
    ];

    private static readonly Dictionary<string, string> EnglishPromptNames = new(StringComparer.OrdinalIgnoreCase)
    {
        ["zh-Hans"] = "Chinese, Simplified",
        ["zh-Hant"] = "Chinese, Traditional",
        ["zh"] = "Chinese",
        ["en"] = "English",
        ["ja"] = "Japanese",
        ["ko"] = "Korean",
        ["fr"] = "French",
        ["de"] = "German",
        ["es"] = "Spanish",
        ["it"] = "Italian",
        ["pt-BR"] = "Portuguese (Brazil)",
        ["pt"] = "Portuguese",
        ["ru"] = "Russian",
        ["ar"] = "Arabic",
        ["vi"] = "Vietnamese",
        ["th"] = "Thai",
        ["id"] = "Indonesian",
        ["tr"] = "Turkish",
        ["nl"] = "Dutch",
        ["pl"] = "Polish",
        ["uk"] = "Ukrainian",
        ["hi"] = "Hindi",
    };

    public static List<string> UpdateRecents(IEnumerable<string> recents, string selectedId, int limit = RecentLimit)
    {
        var normalized = TargetLanguageRule.NormalizeLanguageId(selectedId);
        var result = new List<string>(limit) { normalized };
        foreach (var existing in recents)
        {
            var norm = TargetLanguageRule.NormalizeLanguageId(existing);
            if (!string.IsNullOrEmpty(norm) && !result.Contains(norm, StringComparer.OrdinalIgnoreCase))
            {
                result.Add(norm);
            }
            if (result.Count >= limit)
            {
                break;
            }
        }
        return result;
    }

    public static string PromptLanguageLabel(string languageId)
    {
        var normalized = TargetLanguageRule.NormalizeLanguageId(languageId);
        if (string.IsNullOrEmpty(normalized))
        {
            return languageId;
        }

        if (EnglishPromptNames.TryGetValue(normalized, out var englishName))
        {
            return $"{englishName} ({normalized})";
        }

        try
        {
            var culture = CultureInfo.GetCultureInfo(normalized);
            if (!string.IsNullOrWhiteSpace(culture.EnglishName))
            {
                return $"{culture.EnglishName} ({normalized})";
            }
        }
        catch (CultureNotFoundException)
        {
        }

        return normalized;
    }
}
