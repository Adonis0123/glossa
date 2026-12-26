using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace Glossa.Core;

public sealed record SpeechTextSegment(string Language, string Text);

public static partial class SpeechTextFrontEnd
{
    private const string ZhDigits = "零一二三四五六七八九";

    private static readonly (string Abbr, string Full)[] EnglishTitles =
    [
        ("Dr.", "Doctor"), ("Mr.", "Mister"), ("Mrs.", "Missus"), ("Ms.", "Miz"), ("Prof.", "Professor"),
    ];

    private static readonly (string Abbr, string Full)[] EnglishMonths =
    [
        ("Jan.", "January"), ("Feb.", "February"), ("Mar.", "March"), ("Apr.", "April"),
        ("Jun.", "June"), ("Jul.", "July"), ("Aug.", "August"), ("Sep.", "September"),
        ("Sept.", "September"), ("Oct.", "October"), ("Nov.", "November"), ("Dec.", "December"),
    ];

    [GeneratedRegex(@"([A-Za-z]{2,})-\s*\n\s*([A-Za-z]{2,})", RegexOptions.CultureInvariant)]
    private static partial Regex HyphenLinebreakRegex();

    [GeneratedRegex(@"\n{2,}", RegexOptions.CultureInvariant)]
    private static partial Regex MultiNewlineRegex();

    [GeneratedRegex(@"[ \t]*\n[ \t]*", RegexOptions.CultureInvariant)]
    private static partial Regex SingleNewlineRegex();

    [GeneratedRegex(@"[ \t]{2,}", RegexOptions.CultureInvariant)]
    private static partial Regex MultiSpaceRegex();

    [GeneratedRegex(@"\b(Shift|Ctrl|Control|Alt|Option|Cmd|Command|Win)\s*\+\s*(F\d{1,2}|[A-Za-z0-9])\b", RegexOptions.CultureInvariant)]
    private static partial Regex ShortcutRegex();

    [GeneratedRegex(@"\bv(\d+)\.(\d+)(?:\.(\d+))?\b", RegexOptions.CultureInvariant)]
    private static partial Regex SemverRegex();

    [GeneratedRegex(@"\bSHA-(\d+)\b", RegexOptions.CultureInvariant)]
    private static partial Regex ShaRegex();

    [GeneratedRegex(@"\$(\d+(?:,\d{3})*)(?:\.(\d{2}))?\b", RegexOptions.CultureInvariant)]
    private static partial Regex UsdRegex();

    [GeneratedRegex(@"[¥￥](\d+(?:,\d{3})*)(?:\.(\d{2}))?\b", RegexOptions.CultureInvariant)]
    private static partial Regex CnyRegex();

    [GeneratedRegex(@"\b(\d{1,2}):(\d{1,2})\b", RegexOptions.CultureInvariant)]
    private static partial Regex ColonNumRegex();

    [GeneratedRegex(@"\b([01]?\d|2[0-3]):([0-5]\d)\b", RegexOptions.CultureInvariant)]
    private static partial Regex Time24Regex();

    [GeneratedRegex(@"\b([A-Z]{2,})-(\d{2,5})\b", RegexOptions.CultureInvariant)]
    private static partial Regex AlphaNumCodeRegex();

    [GeneratedRegex(@"\b([A-Z]{4,})(\d{1,4})\b", RegexOptions.CultureInvariant)]
    private static partial Regex BookingCodeRegex();

    [GeneratedRegex(@"\b(\d{1,2})([A-F])\b", RegexOptions.CultureInvariant)]
    private static partial Regex SeatCodeRegex();

    [GeneratedRegex(@"\b(\d+(?:\.\d+)?)%", RegexOptions.CultureInvariant)]
    private static partial Regex PercentRegex();

    [GeneratedRegex(@"\b(a\.m\.|p\.m\.)", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex MeridiemRegex();

    [GeneratedRegex(@"\b((?:19|20)\d{2})\s*年", RegexOptions.CultureInvariant)]
    private static partial Regex ZhYearRegex();

    [GeneratedRegex(@"\b(HTTP|RFC|TCP|UDP|UTF)\s+(\d{3,4})\b", RegexOptions.CultureInvariant)]
    private static partial Regex ZhProtoCodeRegex();

    [GeneratedRegex(@"\b(\d{1,3})\b", RegexOptions.CultureInvariant)]
    private static partial Regex ZhIntRegex();

    [GeneratedRegex(@"[\u4E00-\u9FFF\u3400-\u4DBF]+|[A-Za-z][A-Za-z0-9\-\']*", RegexOptions.CultureInvariant)]
    private static partial Regex ScriptTokenRegex();

    [GeneratedRegex(@"(?<=[.!?。！？;；\n])\s*", RegexOptions.CultureInvariant)]
    private static partial Regex StrongBoundaryRegex();

    [GeneratedRegex(@"(?<=[,，、:：—])\s*", RegexOptions.CultureInvariant)]
    private static partial Regex ClauseBoundaryRegex();

    public static string NormalizedLanguagePrefix(string? tag)
    {
        if (string.IsNullOrWhiteSpace(tag)) return "en";
        string cleaned = tag.Trim().Replace('_', '-');
        string lower = cleaned.ToLowerInvariant();
        if (lower.StartsWith("zh", StringComparison.Ordinal))
        {
            if (lower.Contains("hant", StringComparison.Ordinal) ||
                lower.EndsWith("-tw", StringComparison.Ordinal) ||
                lower.EndsWith("-hk", StringComparison.Ordinal) ||
                lower.EndsWith("-mo", StringComparison.Ordinal))
            {
                return "zh-Hant";
            }
            return "zh-Hans";
        }
        int dash = lower.IndexOf('-');
        return dash > 0 ? lower[..dash] : lower;
    }

    public static string CleanOcrLayout(string text)
    {
        if (string.IsNullOrEmpty(text)) return string.Empty;
        string result = text.Replace("\r\n", "\n", StringComparison.Ordinal).Replace("\r", "\n", StringComparison.Ordinal);
        result = HyphenLinebreakRegex().Replace(result, "$1$2");
        result = MultiNewlineRegex().Replace(result, ". ");
        result = SingleNewlineRegex().Replace(result, " ");
        result = MultiSpaceRegex().Replace(result, " ");
        return result.Trim();
    }

    public static string Normalize(string text, string language)
    {
        string result = CleanOcrLayout(text);
        string prefix = NormalizedLanguagePrefix(language);
        if (prefix == "en")
        {
            foreach (var (abbr, full) in EnglishTitles)
            {
                result = Regex.Replace(result, @"\b" + Regex.Escape(abbr), full, RegexOptions.CultureInvariant);
            }
            foreach (var (abbr, full) in EnglishMonths)
            {
                result = Regex.Replace(result, @"\b" + Regex.Escape(abbr), full, RegexOptions.CultureInvariant);
            }
            result = MeridiemRegex().Replace(result, m =>
                m.Groups[1].Value.StartsWith('a') || m.Groups[1].Value.StartsWith('A') ? "A M" : "P M");
            result = SemverRegex().Replace(result, m =>
            {
                var parts = new List<string>(3) { m.Groups[1].Value, m.Groups[2].Value };
                if (m.Groups[3].Success) parts.Add(m.Groups[3].Value);
                return "version " + string.Join(" point ", parts);
            });
            result = ShaRegex().Replace(result, "SHA $1");
            result = ShortcutRegex().Replace(result, "$1 plus $2");
            result = UsdRegex().Replace(result, m =>
            {
                string dollars = m.Groups[1].Value.Replace(",", "", StringComparison.Ordinal);
                if (m.Groups[2].Success && int.TryParse(m.Groups[2].Value, CultureInfo.InvariantCulture, out int cents) && cents != 0)
                {
                    return $"{dollars} dollars and {cents} cents";
                }
                return $"{dollars} dollars";
            });
            result = ColonNumRegex().Replace(result, m =>
            {
                string a = m.Groups[1].Value;
                string b = m.Groups[2].Value;
                if (b.Length == 1) return $"{a} by {b}";
                int h = int.TryParse(a, CultureInfo.InvariantCulture, out int hv) ? hv : 0;
                int mn = int.TryParse(b, CultureInfo.InvariantCulture, out int mv) ? mv : 0;
                if (mn == 0) return $"{h} o'clock";
                if (mn < 10) return $"{h} oh {mn}";
                return $"{h} {mn}";
            });
            result = AlphaNumCodeRegex().Replace(result, m =>
            {
                string letters = string.Join(" ", m.Groups[1].Value.Select(c => c.ToString()));
                string digits = string.Join(" ", m.Groups[2].Value.Select(c => c.ToString()));
                return $"{letters} {digits}";
            });
            result = BookingCodeRegex().Replace(result, m =>
            {
                string lower = m.Groups[1].Value.ToLowerInvariant();
                string cap = char.ToUpperInvariant(lower[0]) + lower[1..];
                return $"{cap} {m.Groups[2].Value}";
            });
            result = SeatCodeRegex().Replace(result, "$1 $2");
            result = PercentRegex().Replace(result, "$1 percent");
        }
        else if (prefix.StartsWith("zh", StringComparison.Ordinal))
        {
            result = ShortcutRegex().Replace(result, "$1 加 $2");
            result = ZhYearRegex().Replace(result, m => SpellDigitsZh(m.Groups[1].Value) + "年");
            result = CnyRegex().Replace(result, m =>
            {
                int yuanVal = int.TryParse(m.Groups[1].Value.Replace(",", "", StringComparison.Ordinal), CultureInfo.InvariantCulture, out int yv) ? yv : 0;
                string yuan = NumberToZh(yuanVal);
                if (m.Groups[2].Success)
                {
                    string trimmed = m.Groups[2].Value.TrimEnd('0');
                    if (trimmed.Length > 0) return $"{yuan}点{SpellDigitsZh(trimmed)}元";
                }
                return $"{yuan}元";
            });
            result = Time24Regex().Replace(result, m =>
            {
                int h = int.TryParse(m.Groups[1].Value, CultureInfo.InvariantCulture, out int hv) ? hv : 0;
                int mn = int.TryParse(m.Groups[2].Value, CultureInfo.InvariantCulture, out int mv) ? mv : 0;
                if (mn == 0) return $"{NumberToZh(h)}点";
                if (mn < 10) return $"{NumberToZh(h)}点零{NumberToZh(mn)}分";
                return $"{NumberToZh(h)}点{NumberToZh(mn)}分";
            });
            result = AlphaNumCodeRegex().Replace(result, m =>
            {
                string letters = string.Join(" ", m.Groups[1].Value.Select(c => c.ToString()));
                string digits = SpellDigitsZh(m.Groups[2].Value);
                return $"{letters} {digits}";
            });
            result = SeatCodeRegex().Replace(result, m =>
            {
                int num = int.TryParse(m.Groups[1].Value, CultureInfo.InvariantCulture, out int nv) ? nv : 0;
                return $"{NumberToZh(num)} {m.Groups[2].Value}";
            });
            result = ZhProtoCodeRegex().Replace(result, m => $"{m.Groups[1].Value} {SpellDigitsZh(m.Groups[2].Value)}");
            result = ZhIntRegex().Replace(result, m =>
            {
                int val = int.TryParse(m.Groups[1].Value, CultureInfo.InvariantCulture, out int iv) ? iv : 0;
                return NumberToZh(val);
            });
        }

        result = MultiSpaceRegex().Replace(result, " ");
        return result.Trim();
    }

    public static IReadOnlyList<SpeechTextSegment> SegmentByScript(string text, string hostLanguage)
    {
        string hostPrefix = NormalizedLanguagePrefix(hostLanguage);
        if (hostPrefix != "en" && !hostPrefix.StartsWith("zh", StringComparison.Ordinal))
        {
            return [new SpeechTextSegment(hostLanguage, text)];
        }

        string zhLang = hostPrefix == "zh-Hant" ? "zh-Hant" : "zh-Hans";
        var matches = ScriptTokenRegex().Matches(text);
        var raw = new List<(string Lang, StringBuilder Buf)>();
        int cursor = 0;

        void AppendGap(string gap)
        {
            if (gap.Length == 0) return;
            if (raw.Count > 0)
            {
                raw[^1].Buf.Append(gap);
            }
            else
            {
                raw.Add((hostPrefix == "en" ? "en-US" : zhLang, new StringBuilder(gap)));
            }
        }

        foreach (Match m in matches)
        {
            if (m.Index > cursor)
            {
                AppendGap(text.Substring(cursor, m.Index - cursor));
            }

            string tok = m.Value;
            bool isCjk = tok.Any(c => c is >= '\u3400' and <= '\u9FFF');
            string lang = isCjk ? zhLang : "en-US";
            if (raw.Count > 0 && raw[^1].Lang == lang)
            {
                raw[^1].Buf.Append(tok);
            }
            else
            {
                raw.Add((lang, new StringBuilder(tok)));
            }

            cursor = m.Index + m.Length;
        }

        if (cursor < text.Length)
        {
            AppendGap(text[cursor..]);
        }

        var cleaned = new List<SpeechTextSegment>(raw.Count);
        foreach (var (lang, buf) in raw)
        {
            string trimmed = buf.ToString().Trim();
            if (trimmed.Length > 0) cleaned.Add(new SpeechTextSegment(lang, trimmed));
        }
        return cleaned.Count > 0 ? cleaned : [new SpeechTextSegment(hostLanguage, text)];
    }

    public static IReadOnlyList<string> ChunkForStreaming(string text, string language, int firstMax = 48, int restMax = 120)
    {
        if (string.IsNullOrWhiteSpace(text)) return [];
        string prefix = NormalizedLanguagePrefix(language);
        bool isCjk = prefix.StartsWith("zh", StringComparison.Ordinal) || prefix is "ja" or "ko";
        int limitFirst = isCjk ? firstMax : (int)(firstMax * 1.8);
        int limitRest = isCjk ? restMax : (int)(restMax * 2.2);

        var sentences = SplitNonEmpty(text, StrongBoundaryRegex());
        if (sentences.Count == 0) return [text];

        var chunks = new List<string>();
        string sep = isCjk ? string.Empty : " ";
        foreach (string sentence in sentences)
        {
            int limit = chunks.Count == 0 ? limitFirst : limitRest;
            if (sentence.Length <= limit)
            {
                chunks.Add(sentence);
                continue;
            }

            var clauses = SplitNonEmpty(sentence, ClauseBoundaryRegex());
            string buffer = string.Empty;
            foreach (string clause in clauses)
            {
                int currentLimit = chunks.Count == 0 ? limitFirst : limitRest;
                string candidate = buffer.Length == 0 ? clause : (buffer + sep + clause).Trim();
                if (candidate.Length <= currentLimit || buffer.Length == 0)
                {
                    buffer = candidate;
                    if (chunks.Count == 0 && buffer.Length >= (int)(limitFirst * 0.55))
                    {
                        chunks.Add(buffer);
                        buffer = string.Empty;
                    }
                }
                else
                {
                    chunks.Add(buffer);
                    buffer = clause;
                }
            }

            if (buffer.Length > 0) chunks.Add(buffer);
        }

        return chunks.Count > 0 ? chunks : [text];
    }

    private static List<string> SplitNonEmpty(string text, Regex regex)
    {
        var parts = new List<string>();
        foreach (string piece in regex.Split(text))
        {
            string trimmed = piece.Trim();
            if (trimmed.Length > 0) parts.Add(trimmed);
        }
        return parts;
    }

    private static string SpellDigitsZh(string digits)
    {
        var sb = new StringBuilder(digits.Length);
        foreach (char c in digits)
        {
            if (c is >= '0' and <= '9') sb.Append(ZhDigits[c - '0']);
        }
        return sb.ToString();
    }

    private static string NumberToZh(int n)
    {
        if (n == 0) return "零";
        if (n < 10) return ZhDigits[n].ToString();
        if (n < 20) return "十" + (n == 10 ? string.Empty : ZhDigits[n % 10].ToString());
        if (n < 100)
        {
            int t = n / 10, o = n % 10;
            return $"{ZhDigits[t]}十" + (o == 0 ? string.Empty : ZhDigits[o].ToString());
        }
        if (n < 1000)
        {
            int h = n / 100, rem = n % 100;
            if (rem == 0) return $"{ZhDigits[h]}百";
            if (rem < 10) return $"{ZhDigits[h]}百零{ZhDigits[rem]}";
            if (rem < 20) return $"{ZhDigits[h]}百一十" + (rem == 10 ? string.Empty : ZhDigits[rem % 10].ToString());
            return $"{ZhDigits[h]}百{NumberToZh(rem)}";
        }
        return SpellDigitsZh(n.ToString(CultureInfo.InvariantCulture));
    }
}
