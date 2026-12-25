using System.Runtime.CompilerServices;
using System.Text;
using System.Text.RegularExpressions;

namespace Glossa.Core;

public sealed class WritingText : IEquatable<WritingText>
{
    // WHY: A bare path needs a file extension because Chinese prose uses a slash for "or", as in 每天/每周.
    // Bracket-enclosed paths protect any mixed folder name (（项目A/报告.md）); non-bracket paths protect pure-CJK, connector-mixed (项目-v2),
    // and uppercase-coded (项目A) folders while letting CJK+lowercase ASCII paths (改一下src/App.cs) preserve Chinese verbs for translation.
    private static readonly Regex LiteralPattern = new(
        string.Join("|",
            @"```[\s\S]*?```",
            @"`[^`\n]+`",
            @"https?://[^\s，。；、！？）】」]*[^\s，。；、！？）】」.,;:!?\)\]]",
            @"\[(?:(?:Image|Pasted text) #\d+[^\]\n]*|Pasted Content \d+ chars)\](?: #\d+)?",
            @"(?<![^\s，。；：、（(])@[^\s，。；、！？）】」@]*[^\s，。；、！？）】」@.,;:!?\)\]]",
            @"(?<![A-Za-z0-9_\\/:])(?:[A-Za-z]:\\|\\\\[^\s\\:，。；：、！？（）()【】「」""']+\\|\.{1,2}\\)(?:[^\s\\:，。；：、！？（）()【】「」""']+\\)*[^\s\\:，。；：、！？（）()【】「」""']*[^\s\\:，。；：、！？（）()【】「」""'.,;:!?\)\]]",
            @"(?<=[（(【「""'])(?:(?>[^\s\\:，。；：、！？（）()【】「」""']+)(?<!\.)\\)+[^\s\\:，。；：、！？（）()【】「」""']*\.[A-Za-z0-9]{1,8}(?![A-Za-z0-9_-]|\.[A-Za-z0-9])",
            @"(?<![^\s，。；：、！？])(?>(?>[^\s\\/:，。；：、！？（）()【】「」""'A-Za-z0-9_.-]+)(?:(?>[0-9_.-]+[A-Za-z0-9_.-]*)|(?>[A-Z](?![a-z]))|(?>[^\s\\/:，。；：、！？（）()【】「」""'A-Za-z0-9_.-]+))*)(?<!\.)\\(?:[^\s\\:，。；：、！？（）()【】「」""']+\\)*[^\s\\:，。；：、！？（）()【】「」""']*\.[A-Za-z0-9]{1,8}(?![A-Za-z0-9_-]|\.[A-Za-z0-9])",
            @"(?<![A-Za-z0-9_\\/:])(?:[A-Za-z0-9_.~-][^\s\\:，。；：、！？（）()【】「」""']*\\)+[^\s\\:，。；：、！？（）()【】「」""']*\.[A-Za-z0-9]{1,8}(?![A-Za-z0-9_-]|\.[A-Za-z0-9])",
            @"(?<=[（(【「""'])(?:(?>[^\s/:，。；：、！？（）()【】「」""']+)(?<!\.)/)+[^\s/，。；：、！？（）()【】「」""']*\.[A-Za-z0-9]{1,8}(?![A-Za-z0-9_-]|\.[A-Za-z0-9])",
            @"(?<![^\s，。；：、！？])(?>(?>[^\s\\/:，。；：、！？（）()【】「」""'A-Za-z0-9_.-]+)(?:(?>[0-9_.-]+[A-Za-z0-9_.-]*)|(?>[A-Z](?![a-z]))|(?>[^\s\\/:，。；：、！？（）()【】「」""'A-Za-z0-9_.-]+))*)(?<!\.)/(?:[^\s/，。；：、！？（）()【】「」""']+/)*[^\s/，。；：、！？（）()【】「」""']*\.[A-Za-z0-9]{1,8}(?![A-Za-z0-9_-]|\.[A-Za-z0-9])",
            @"(?<![A-Za-z0-9_./\\~-])(?:(?:~|\.{1,2})?/|(?=[A-Za-z0-9_.-])(?>[^\s/:，。；：、！？（）()【】「」""']+)(?<!\.)/)(?:[^\s/，。；：、！？（）()【】「」""']+/)*[^\s/，。；：、！？（）()【】「」""']*\.[A-Za-z0-9]{1,8}(?![A-Za-z0-9_-]|\.[A-Za-z0-9])",
            @"(?<![A-Za-z0-9_./\\:-])[/$][A-Za-z](?>[A-Za-z0-9_:\-]*)(?![/.\\]\S)"),
        RegexOptions.Compiled | RegexOptions.CultureInvariant);

    public string Masked { get; }
    public IReadOnlyList<string> Literals { get; }

    public WritingText(string text)
    {
        ArgumentNullException.ThrowIfNull(text);

        // WHY: A source that already holds a marker would be restored as somebody else's literal.
        if (text.Contains('⟦'))
        {
            Masked = text;
            Literals = [];
            return;
        }

        var matches = LiteralPattern.Matches(text);
        if (matches.Count == 0)
        {
            Masked = text;
            Literals = [];
            return;
        }

        var sb = new StringBuilder(text.Length);
        var literals = new List<string>(matches.Count);
        var end = 0;
        foreach (Match match in matches)
        {
            if (match.Index > end)
            {
                sb.Append(text, end, match.Index - end);
            }

            sb.Append(Marker(literals.Count));
            literals.Add(match.Value);
            end = match.Index + match.Length;
        }

        if (end < text.Length)
        {
            sb.Append(text, end, text.Length - end);
        }

        Masked = sb.ToString();
        Literals = literals;
    }

    public static bool HasChinese(string? text)
    {
        if (string.IsNullOrEmpty(text))
        {
            return false;
        }

        var hasHan = false;
        foreach (var rune in text.EnumerateRunes())
        {
            var v = rune.Value;
            if (v is >= 0x3040 and <= 0x30FF)
            {
                return false;
            }

            if (TargetLanguageRule.IsHan(v))
            {
                hasHan = true;
            }
        }

        return hasHan;
    }

    // WHY: Editors report paragraph breaks, CRLF, and trailing spaces differently from the text that was pasted.
    public static string Plain(string? text)
    {
        if (string.IsNullOrEmpty(text))
        {
            return string.Empty;
        }

        var sb = new StringBuilder(text.Length);
        foreach (var ch in text)
        {
            if (!char.IsWhiteSpace(ch) && ch != '\u200B' && ch != '\uFEFF')
            {
                sb.Append(ch);
            }
        }

        return sb.ToString();
    }

    public static bool IsComplete(string? translation, string original)
    {
        if (string.IsNullOrWhiteSpace(translation) ||
            translation.Contains('⟦') ||
            translation.Contains('⟧'))
        {
            return false;
        }

        var originalLiterals = new WritingText(original).Literals;
        var translatedLiterals = new WritingText(translation).Literals;
        if (originalLiterals.Count != translatedLiterals.Count)
        {
            return false;
        }

        if (originalLiterals.Count == 0)
        {
            return true;
        }

        // WHY: Compare exact protected-literal multisets so extensions like /fix -> /fix-all, @Ada -> @Ada2, or src/App.cs -> src/App.cs.bak are rejected.
        var expectedCounts = new Dictionary<string, int>(StringComparer.Ordinal);
        foreach (var literal in originalLiterals)
        {
            expectedCounts[literal] = expectedCounts.TryGetValue(literal, out var count) ? count + 1 : 1;
        }

        foreach (var literal in translatedLiterals)
        {
            if (!expectedCounts.TryGetValue(literal, out var remaining) || remaining <= 0)
            {
                return false;
            }

            expectedCounts[literal] = remaining - 1;
        }

        foreach (var literal in expectedCounts.Keys)
        {
            if (CountOccurrences(translation, literal) != CountOccurrences(original, literal))
            {
                return false;
            }
        }

        return true;
    }

    internal static string Marker(int index) => $"⟦{index}⟧";

    private static int CountOccurrences(string haystack, string needle)
    {
        if (string.IsNullOrEmpty(needle))
        {
            return 0;
        }

        var count = 0;
        var idx = 0;
        while ((idx = haystack.IndexOf(needle, idx, StringComparison.Ordinal)) >= 0)
        {
            count++;
            idx += needle.Length;
        }

        return count;
    }

    public bool Equals(WritingText? other) =>
        other is not null &&
        string.Equals(Masked, other.Masked, StringComparison.Ordinal) &&
        Literals.SequenceEqual(other.Literals, StringComparer.Ordinal);

    public override bool Equals(object? obj) => obj is WritingText other && Equals(other);

    public override int GetHashCode()
    {
        var hc = new HashCode();
        hc.Add(Masked, StringComparer.Ordinal);
        hc.Add(Literals.Count);
        foreach (var literal in Literals)
        {
            hc.Add(literal, StringComparer.Ordinal);
        }

        return hc.ToHashCode();
    }

    public sealed class Restorer
    {
        private readonly IReadOnlyList<string> _literals;
        private readonly HashSet<int> _used = [];
        private string _held = string.Empty;

        public Restorer(IReadOnlyList<string> literals)
        {
            _literals = literals ?? throw new ArgumentNullException(nameof(literals));
        }

        public string Add(string piece)
        {
            if (string.IsNullOrEmpty(piece))
            {
                return string.Empty;
            }

            _held += piece;
            var ready = new StringBuilder(_held.Length);

            while (true)
            {
                var open = _held.IndexOf('⟦');
                if (open < 0)
                {
                    break;
                }

                var close = _held.IndexOf('⟧', open + 1);
                if (close < 0)
                {
                    ready.Append(_held, 0, open);
                    _held = _held[open..];
                    return ready.ToString();
                }

                ready.Append(_held, 0, open);
                var rawIndex = _held.AsSpan(open + 1, close - open - 1).Trim();
                // WHY: A repeated marker stays visible, so the finished text fails the completeness check.
                if (int.TryParse(rawIndex, out var number) &&
                    number >= 0 &&
                    number < _literals.Count &&
                    _used.Add(number))
                {
                    ready.Append(_literals[number]);
                }
                else
                {
                    ready.Append(_held, open, close - open + 1);
                }

                _held = _held[(close + 1)..];
            }

            ready.Append(_held);
            _held = string.Empty;
            return ready.ToString();
        }

        public string Finish()
        {
            var rest = _held;
            _held = string.Empty;
            return rest;
        }
    }
}

public sealed class WritingEngine : ITranslationEngine
{
    private readonly ITranslationEngine _baseEngine;

    public WritingEngine(ITranslationEngine baseEngine)
    {
        _baseEngine = baseEngine ?? throw new ArgumentNullException(nameof(baseEngine));
    }

    public EngineKind Kind => _baseEngine.Kind;
    public string DisplayName => _baseEngine.DisplayName;
    public bool IsConfigured => _baseEngine.IsConfigured;

    public async IAsyncEnumerable<string> TranslateAsync(
        TranslationRequest request,
        [EnumeratorCancellation] CancellationToken ct = default)
    {
        var normalized = request.Text.Replace("\r\n", "\n", StringComparison.Ordinal).Replace('\r', '\n');
        var writing = new WritingText(normalized);
        // WHY: Sentence engines rewrite line breaks. An AI engine keeps them and needs the whole text as context.
        var lines = Kind.IsAi() ? [writing.Masked] : writing.Masked.Split('\n');
        var restorer = new WritingText.Restorer(writing.Literals);
        // WHY: Translator drops blank pieces before the first word. Leading line breaks travel with it.
        var opening = new StringBuilder();
        var hasEmittedNonWhitespace = false;

        string? BufferOrEmit(string piece)
        {
            if (string.IsNullOrEmpty(piece))
            {
                return null;
            }

            if (hasEmittedNonWhitespace)
            {
                return piece;
            }

            opening.Append(piece);
            if (!piece.Any(static c => !char.IsWhiteSpace(c)))
            {
                return null;
            }

            hasEmittedNonWhitespace = true;
            var combined = opening.ToString();
            opening.Clear();
            return combined;
        }

        for (var i = 0; i < lines.Length; i++)
        {
            ct.ThrowIfCancellationRequested();
            if (i > 0)
            {
                var nl = BufferOrEmit("\n");
                if (nl is not null)
                {
                    yield return nl;
                }
            }

            var line = lines[i];
            if (string.IsNullOrWhiteSpace(line) || !WritingText.HasChinese(line))
            {
                var passthrough = BufferOrEmit(restorer.Add(line));
                if (passthrough is not null)
                {
                    yield return passthrough;
                }

                continue;
            }

            var part = request with
            {
                Text = line,
                SourceLanguage = request.SourceLanguage ?? TargetLanguageRule.Chinese,
                IsTermLookup = false,
                IsWriting = true,
                ContextSentence = null,
            };

            await foreach (var piece in _baseEngine.TranslateAsync(part, ct).ConfigureAwait(false))
            {
                ct.ThrowIfCancellationRequested();
                var ready = restorer.Add(piece);
                var toYield = BufferOrEmit(ready);
                if (toYield is not null)
                {
                    yield return toYield;
                }
            }
        }

        var tail = restorer.Finish();
        if (!string.IsNullOrEmpty(tail))
        {
            var flushed = BufferOrEmit(tail);
            if (flushed is not null)
            {
                yield return flushed;
            }
        }

        if (!hasEmittedNonWhitespace && opening.Length > 0)
        {
            yield return opening.ToString();
        }
    }
}
