using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace Glossa.Core;

public enum WritingDraftPieceKind
{
    Text,
    Marker,
}

public readonly record struct WritingDraftPiece(WritingDraftPieceKind Kind, string Value)
{
    public bool IsText => Kind == WritingDraftPieceKind.Text;
    public bool IsMarker => Kind == WritingDraftPieceKind.Marker;

    public static WritingDraftPiece Text(string value) => new(WritingDraftPieceKind.Text, value);
    public static WritingDraftPiece Marker(string value) => new(WritingDraftPieceKind.Marker, value);
}

public enum WritingDraftOutcome
{
    Landed,
    Untouched,
    Partial,
    Mixed,
    Missing,
}

public sealed class WritingDraftPage : IEquatable<WritingDraftPage>
{
    public IReadOnlyList<string> Rows { get; }
    public int Above { get; }
    public int Below { get; }
    public int Width { get; }
    public int Total => Above + Rows.Count + Below;

    public WritingDraftPage(IReadOnlyList<string> rows, int above, int below, int width)
    {
        Rows = rows is List<string> list ? [.. list] : rows.ToList();
        Above = above;
        Below = below;
        Width = width;
    }

    public bool Equals(WritingDraftPage? other) =>
        other is not null &&
        Above == other.Above &&
        Below == other.Below &&
        Width == other.Width &&
        Rows.SequenceEqual(other.Rows, StringComparer.Ordinal);

    public override bool Equals(object? obj) => obj is WritingDraftPage other && Equals(other);

    public override int GetHashCode()
    {
        var hc = new HashCode();
        hc.Add(Above);
        hc.Add(Below);
        hc.Add(Width);
        foreach (var row in Rows)
        {
            hc.Add(row, StringComparer.Ordinal);
        }

        return hc.ToHashCode();
    }
}

public sealed class WritingDraft : IEquatable<WritingDraft>
{
    private static readonly Regex MarkerRegex = new(
        @"\[(?:(?:Image|Pasted text) #\d+[^\]\n]*|Pasted Content \d+ chars)\](?: #\d+)?",
        RegexOptions.Compiled | RegexOptions.CultureInvariant);

    private static readonly Regex PromptLineRegex = new(
        @"^[❯›](?:\s|$)",
        RegexOptions.Compiled | RegexOptions.CultureInvariant);

    private static readonly Regex NumberedItemRegex = new(
        @"^\d+\.\s",
        RegexOptions.Compiled | RegexOptions.CultureInvariant);

    private static readonly string[] CodexStatusSignals =
    [
        "·",
        "tab to queue",
        "? for shortcuts",
        "context left",
    ];

    private static readonly Regex HiddenRowsRegex = new(
        @"^─── ([↑↓]) (\d+) more ─+$",
        RegexOptions.Compiled | RegexOptions.CultureInvariant);

    private static readonly Regex CodexPromptRegex = new(
        @"^›(?:\s|$)",
        RegexOptions.Compiled | RegexOptions.CultureInvariant);

    public IReadOnlyList<WritingDraftPiece> Pieces { get; }

    // WHY: The text drops blank lines at the end, but clearing the box has to go through them too.
    public int Rows { get; }

    // WHY: Claude Code connects an image to its name in the text. Codex connects it to one marker, which a paste cannot replace.
    public bool KeepsMarkersByName { get; }

    public WritingDraft(IEnumerable<WritingDraftPiece> pieces, int rows = 1, bool keepsMarkersByName = false)
    {
        ArgumentNullException.ThrowIfNull(pieces);
        Pieces = pieces is List<WritingDraftPiece> list ? [.. list] : pieces.ToList();
        Rows = Math.Max(1, rows);
        KeepsMarkersByName = keepsMarkersByName;
    }

    public static WritingDraft FromMarkedText(string text, int rows = 1, bool keepsMarkersByName = false)
    {
        ArgumentNullException.ThrowIfNull(text);
        var pieces = new List<WritingDraftPiece>();
        var pos = 0;
        foreach (Match match in MarkerRegex.Matches(text))
        {
            if (match.Index > pos)
            {
                pieces.Add(WritingDraftPiece.Text(text.Substring(pos, match.Index - pos)));
            }

            pieces.Add(WritingDraftPiece.Marker(match.Value));
            pos = match.Index + match.Length;
        }

        if (pos < text.Length)
        {
            pieces.Add(WritingDraftPiece.Text(text[pos..]));
        }

        return new WritingDraft(pieces, rows, keepsMarkersByName);
    }

    public static WritingDraft FromRows(IReadOnlyList<string> allRows, int width, bool isClaude = true, int extraRows = 0)
    {
        ArgumentNullException.ThrowIfNull(allRows);
        if (allRows.Count == 0)
        {
            return new WritingDraft([], rows: 1, keepsMarkersByName: isClaude);
        }

        var rows = new List<string>(allRows);
        while (rows.Count > 1 && rows[^1].Length == 0)
        {
            rows.RemoveAt(rows.Count - 1);
        }

        var text = rows[0];
        for (var i = 1; i < rows.Count; i++)
        {
            var joint = isClaude
                ? ClaudeJoint(text, rows[i - 1], rows[i], width)
                : CodexJoint(text, rows[i - 1], rows[i], width);
            text += joint + rows[i];
        }

        return FromMarkedText(text, allRows.Count + Math.Max(0, extraRows), keepsMarkersByName: isClaude);
    }

    // WHY: One press clears a row and the next joins it to the row above.
    public int RowPresses => Rows * 2 + 2;

    public string Text => string.Concat(Pieces.Select(static p => p.Value));

    public bool HasMarkers => Pieces.Any(static p => p.IsMarker);

    // WHY: Distinguish Claude Code / Codex folded-paste placeholders from attached image markers before clearing a failed expand.
    public static bool IsPastedTextMarker(string? marker) =>
        !string.IsNullOrEmpty(marker) &&
        (marker.StartsWith("[Pasted text #", StringComparison.Ordinal) ||
         marker.StartsWith("[Pasted Content ", StringComparison.Ordinal));

    public IReadOnlyList<string> Chinese =>
        Pieces.Where(static p => p.IsText && WritingText.HasChinese(p.Value))
            .Select(static p => p.Value)
            .ToList();

    public bool IsSame(WritingDraft? other) =>
        other is not null &&
        string.Equals(WritingText.Plain(Text), WritingText.Plain(other.Text), StringComparison.Ordinal);

    // WHY: Claude Code folds a paste of more than three lines or 800 characters into a marker, which hides the English.
    // Split on text-element boundaries so surrogate pairs and combining sequences are never torn across chunks.
    public IReadOnlyList<string> PasteParts
    {
        get
        {
            var normalized = Text.Replace("\r\n", "\n", StringComparison.Ordinal).Replace('\r', '\n');
            var parts = new List<StringBuilder> { new() };
            var breaks = 0;

            var enumerator = StringInfo.GetTextElementEnumerator(normalized);
            while (enumerator.MoveNext())
            {
                var element = enumerator.GetTextElement();
                var current = parts[^1];
                var isWhitespace = element.Length == 1 && char.IsWhiteSpace(element[0]);
                if (current.Length > 0 &&
                    (breaks == 2 ||
                     (current.Length >= 600 && isWhitespace) ||
                     current.Length + element.Length > 780))
                {
                    current = new StringBuilder();
                    parts.Add(current);
                    breaks = 0;
                }

                current.Append(element);
                if (element == "\n")
                {
                    breaks++;
                }
            }

            return parts.Select(static sb => sb.ToString()).ToList();
        }
    }

    // WHY: Only the box after the paste can tell whether the old message is gone.
    public WritingDraftOutcome JudgeOutcome(WritingDraft oldDraft, WritingDraft newDraft)
    {
        // WHY: Agents fold a long paste into a marker.
        if (HasMarkers)
        {
            return WritingDraftOutcome.Landed;
        }

        var box = WritingText.Plain(Text);
        var before = WritingText.Plain(oldDraft.Text);
        var after = WritingText.Plain(newDraft.Text);

        if (string.Equals(box, before, StringComparison.Ordinal))
        {
            return WritingDraftOutcome.Untouched;
        }

        bool IsLeftover(string candidate) =>
            candidate.Length > 2 &&
            (before.Contains(candidate, StringComparison.Ordinal) ||
             CommonPrefixLength(candidate, before) + CommonSuffixLength(candidate, before) >= candidate.Length);

        // WHY: Any other extra text is something the user typed meanwhile, and must stay.
        var afterIdx = after.Length > 0 ? box.IndexOf(after, StringComparison.Ordinal) : -1;
        if (afterIdx >= 0)
        {
            var remaining = box.Remove(afterIdx, after.Length);
            return IsLeftover(remaining) ? WritingDraftOutcome.Mixed : WritingDraftOutcome.Landed;
        }

        // WHY: A long text is pasted in parts, and a later part may not have arrived.
        if (box.Length > 0 && after.StartsWith(box, StringComparison.Ordinal))
        {
            return WritingDraftOutcome.Partial;
        }

        // WHY: A terminal may draw a few characters differently from the ones it was given.
        var prefixLen = Math.Min(12, after.Length);
        var suffixLen = Math.Min(12, after.Length);
        if (Math.Abs(box.Length - after.Length) <= 2 &&
            box.StartsWith(after.AsSpan(0, prefixLen), StringComparison.Ordinal) &&
            box.EndsWith(after.AsSpan(after.Length - suffixLen, suffixLen), StringComparison.Ordinal))
        {
            return WritingDraftOutcome.Landed;
        }

        var shortPrefixLen = Math.Min(6, after.Length);
        return IsLeftover(box) || (shortPrefixLen > 0 && box.Contains(after[..shortPrefixLen], StringComparison.Ordinal))
            ? WritingDraftOutcome.Mixed
            : WritingDraftOutcome.Missing;
    }

    public WritingDraft ReplacingChinese(IReadOnlyList<string> translations)
    {
        ArgumentNullException.ThrowIfNull(translations);
        var nextIndex = 0;
        var updated = new List<WritingDraftPiece>(Pieces.Count);

        foreach (var piece in Pieces)
        {
            if (piece.IsText && WritingText.HasChinese(piece.Value) && nextIndex < translations.Count)
            {
                var original = piece.Value;
                var translation = translations[nextIndex++];
                // WHY: The space next to an image belongs to the message, and engines trim it.
                var startLen = 0;
                while (startLen < original.Length && char.IsWhiteSpace(original[startLen]))
                {
                    startLen++;
                }

                var endLen = 0;
                while (endLen < original.Length - startLen && char.IsWhiteSpace(original[original.Length - 1 - endLen]))
                {
                    endLen++;
                }

                var leading = original[..startLen];
                var trailing = endLen > 0 ? original[(original.Length - endLen)..] : string.Empty;
                updated.Add(WritingDraftPiece.Text(leading + translation.Trim() + trailing));
            }
            else
            {
                updated.Add(piece);
            }
        }

        return new WritingDraft(updated, Rows, KeepsMarkersByName);
    }

    // WHY: One text for an engine that needs the whole message as context. Markers become numbered tokens it must keep.
    public string Marked
    {
        get
        {
            var number = 0;
            var sb = new StringBuilder();
            foreach (var piece in Pieces)
            {
                if (piece.IsMarker)
                {
                    number++;
                    sb.Append("[Image #").Append(number).Append(']');
                }
                else
                {
                    sb.Append(piece.Value);
                }
            }

            return sb.ToString();
        }
    }

    // WHY: An engine may move or drop a marker. Null then asks for each piece on its own.
    public IReadOnlyList<string>? ExtractChineseFromMarkedTranslation(string translation)
    {
        var translated = FromMarkedText(translation);
        if (translated.Pieces.Count != Pieces.Count)
        {
            return null;
        }

        var result = new List<string>();
        var number = 0;
        for (var i = 0; i < Pieces.Count; i++)
        {
            var oldPiece = Pieces[i];
            var newPiece = translated.Pieces[i];
            if (oldPiece.IsMarker && newPiece.IsMarker)
            {
                number++;
                if (!string.Equals(newPiece.Value, $"[Image #{number}]", StringComparison.Ordinal))
                {
                    return null;
                }
            }
            else if (oldPiece.IsText && newPiece.IsText)
            {
                if (WritingText.HasChinese(oldPiece.Value) && string.IsNullOrWhiteSpace(newPiece.Value))
                {
                    return null;
                }

                if (WritingText.HasChinese(oldPiece.Value))
                {
                    result.Add(newPiece.Value);
                }
            }
            else
            {
                return null;
            }
        }

        return result;
    }

    public WritingDraft WithPiece(int index, WritingDraftPiece piece)
    {
        var list = Pieces.ToList();
        list[index] = piece;
        return new WritingDraft(list, Rows, KeepsMarkersByName);
    }

    public static WritingDraft? TryParseTerminalScreen(string? screen, int? terminalColumns = null)
    {
        if (string.IsNullOrEmpty(screen))
        {
            return null;
        }

        var normalized = screen.Replace("\r\n", "\n", StringComparison.Ordinal).Replace('\r', '\n');
        var rawLines = normalized.Split('\n');
        var lines = new List<string>(rawLines.Length);
        foreach (var raw in rawLines)
        {
            lines.Add(raw.TrimEnd());
        }

        while (lines.Count > 0 && lines[^1].Length == 0)
        {
            lines.RemoveAt(lines.Count - 1);
        }

        var start = -1;
        for (var i = lines.Count - 1; i >= 0; i--)
        {
            if (PromptLineRegex.IsMatch(lines[i]))
            {
                start = i;
                break;
            }
        }

        if (start < 0)
        {
            return null;
        }

        var promptChar = lines[start][0];
        var first = lines[start].Length >= 2 ? lines[start][2..] : string.Empty;
        var isClaude = promptChar == '❯';
        int end;
        int footer;

        if (isClaude)
        {
            // WHY: Claude Code draws its message box between two rules. A permission menu uses the same arrow without them.
            if (start == 0)
            {
                return null;
            }

            var upperRule = lines[start - 1];
            // WHY: The upper rule can carry a label, as in "─── History 8/9 ───" or a long session name.
            // An arrow there means that part of the message has scrolled away.
            if (!(upperRule.StartsWith("───", StringComparison.Ordinal) || upperRule.EndsWith(" ─", StringComparison.Ordinal)) ||
                upperRule.Contains('↑'))
            {
                return null;
            }

            var rule = -1;
            for (var i = start + 1; i < lines.Count; i++)
            {
                if (IsRule(lines[i]))
                {
                    rule = i;
                    break;
                }
            }

            if (rule < 0)
            {
                return null;
            }

            end = rule;
            footer = rule + 1;
        }
        else
        {
            // WHY: Codex numbers its menu choices behind the same arrow. Its message box always has a status line below.
            // Without a background colour the box sits between two rules instead of blank lines.
            static bool IsMenu(string text) =>
                text.Contains("enter", StringComparison.Ordinal) &&
                text.Contains("esc", StringComparison.Ordinal);

            var gap = -1;
            for (var i = lines.Count - 1; i >= start + 1; i--)
            {
                if (lines[i].Length == 0 || IsRule(lines[i]))
                {
                    gap = i;
                    break;
                }
            }

            var status = gap >= 0 ? string.Join("\n", lines.Skip(gap)).ToLowerInvariant() : string.Empty;
            // WHY: A last paragraph of the message can hold the same dot. An image there would be taken for the status line.
            if (gap >= 0 &&
                CodexStatusSignals.Any(sig => status.Contains(sig, StringComparison.Ordinal)) &&
                !status.Contains("[image #", StringComparison.Ordinal))
            {
                if (NumberedItemRegex.IsMatch(first) && IsMenu(status))
                {
                    return null;
                }

                end = gap;
                footer = lines[gap].Length == 0 ? gap : gap + 1;
            }
            else
            {
                // WHY: A tall message pushes the status line off the screen. Then nothing but its rows may follow, and a
                // list that explains its keys is a menu.
                end = lines.Count > 0 && IsRule(lines[^1]) ? lines.Count - 1 : lines.Count;
                if (end - start < 8 ||
                    !IsBoxEdge(start > 0 ? lines[start - 1] : null) ||
                    NumberedItemRegex.IsMatch(first))
                {
                    return null;
                }

                for (var i = start + 1; i < end; i++)
                {
                    if (lines[i].Length > 0 && !lines[i].StartsWith("  ", StringComparison.Ordinal))
                    {
                        return null;
                    }
                }

                var bodyLower = string.Join("\n", lines.Skip(start).Take(end - start)).ToLowerInvariant();
                if (IsMenu(bodyLower))
                {
                    return null;
                }

                footer = lines.Count;
            }
        }

        // WHY: Agents indent the status lines below the box. A line at the edge is a shell prompt printed after the agent quit.
        for (var i = footer; i < lines.Count; i++)
        {
            if (lines[i].Length > 0 && lines[i][0] != ' ')
            {
                return null;
            }
        }

        // WHY: A long message scrolls inside the box. Replacing the visible part would delete the rest.
        for (var i = start; i < end; i++)
        {
            if (lines[i].EndsWith(" ↑", StringComparison.Ordinal) ||
                lines[i].EndsWith(" ↓", StringComparison.Ordinal))
            {
                return null;
            }
        }

        // WHY: Codex puts its arrow right behind a row that fills the box.
        if (!isClaude)
        {
            var firstBoxLine = lines[start];
            var lastBoxLine = lines[end - 1];
            if (firstBoxLine.EndsWith("↑", StringComparison.Ordinal) ||
                firstBoxLine.EndsWith("↓", StringComparison.Ordinal) ||
                lastBoxLine.EndsWith("↑", StringComparison.Ordinal) ||
                lastBoxLine.EndsWith("↓", StringComparison.Ordinal))
            {
                return null;
            }
        }

        var rows = new List<string>(end - start) { first };
        for (var i = start + 1; i < end; i++)
        {
            var line = lines[i];
            rows.Add(line.StartsWith("  ", StringComparison.Ordinal) ? line[2..] : line.TrimStart(' '));
        }

        var maxLineWidth = 0;
        foreach (var line in lines)
        {
            var w = DisplayWidth(line);
            if (w > maxLineWidth)
            {
                maxLineWidth = w;
            }
        }

        // WHY: Without a status line or a rule only the padding of the rows shows how wide the box is.
        if (footer == lines.Count)
        {
            foreach (var raw in rawLines)
            {
                var w = DisplayWidth(raw);
                if (w > maxLineWidth)
                {
                    maxLineWidth = w;
                }
            }
        }

        var effectiveScreenWidth = terminalColumns is > 8 ? Math.Max(maxLineWidth, terminalColumns.Value) : maxLineWidth;
        var width = effectiveScreenWidth - 4;
        var isFullScreenCodex = footer == lines.Count && !isClaude;
        // WHY: Blank rows at the end look like the space below such a box. Clearing takes a key for each, and spare keys do nothing.
        var draft = FromRows(rows, width, isClaude: isClaude, extraRows: isFullScreenCodex ? rows.Count : 0);
        // WHY: Words around an image are replaced piece by piece and checked on one screen. A box that already fills the
        // screen starts to scroll when the English is longer, and then nothing can be checked.
        if (isFullScreenCodex && draft.HasMarkers)
        {
            return null;
        }

        return draft;
    }

    // WHY: Printed text that only looks like a message box has other text right above it.
    public static bool IsBoxEdge(string? line) =>
        line is not null && (line.Length == 0 || (line.Length >= 10 && line.All(static c => c == '─')));

    // WHY: The visible rows of a Claude Code message that is taller than its box. The rules say how many rows are hidden.
    public static WritingDraftPage? TryParseClaudePage(string? screen, int? terminalColumns = null)
    {
        if (string.IsNullOrEmpty(screen))
        {
            return null;
        }

        var normalized = screen.Replace("\r\n", "\n", StringComparison.Ordinal).Replace('\r', '\n');
        var rawLines = normalized.Split('\n');
        var lines = new List<string>(rawLines.Length);
        foreach (var raw in rawLines)
        {
            lines.Add(raw.TrimEnd());
        }

        while (lines.Count > 0 && lines[^1].Length == 0)
        {
            lines.RemoveAt(lines.Count - 1);
        }

        static int? ParseHidden(string line, char arrow)
        {
            if (line.Length >= 10 && line.All(static c => c == '─'))
            {
                return 0;
            }

            var match = HiddenRowsRegex.Match(line);
            if (!match.Success || match.Groups[1].Value[0] != arrow)
            {
                return null;
            }

            return int.TryParse(match.Groups[2].Value, NumberStyles.None, CultureInfo.InvariantCulture, out var count)
                ? count
                : null;
        }

        var end = -1;
        var below = 0;
        for (var i = lines.Count - 1; i >= 0; i--)
        {
            if (ParseHidden(lines[i], '↓') is { } b)
            {
                end = i;
                below = b;
                break;
            }
        }

        if (end <= 1)
        {
            return null;
        }

        for (var i = end + 1; i < lines.Count; i++)
        {
            if (lines[i].Length > 0 && lines[i][0] != ' ')
            {
                return null;
            }
        }

        var start = -1;
        var above = 0;
        for (var i = end - 1; i >= 0; i--)
        {
            if (lines[i].StartsWith("───", StringComparison.Ordinal))
            {
                if (ParseHidden(lines[i], '↑') is { } a)
                {
                    start = i;
                    above = a;
                }

                break;
            }
        }

        if (start < 0 || above + below <= 0 || end - start <= 1)
        {
            return null;
        }

        var rawBoxRows = lines.GetRange(start + 1, end - start - 1);
        if (rawBoxRows[0].StartsWith('❯') != (above == 0))
        {
            return null;
        }

        for (var i = 1; i < rawBoxRows.Count; i++)
        {
            if (rawBoxRows[i].Length > 0 && !rawBoxRows[i].StartsWith("  ", StringComparison.Ordinal))
            {
                return null;
            }
        }

        var rows = new List<string>(rawBoxRows.Count);
        foreach (var row in rawBoxRows)
        {
            rows.Add(row.Length >= 2 ? row[2..] : string.Empty);
        }

        var maxLineWidth = 0;
        foreach (var line in lines)
        {
            var w = DisplayWidth(line);
            if (w > maxLineWidth)
            {
                maxLineWidth = w;
            }
        }

        var effectiveScreenWidth = terminalColumns is > 8 ? Math.Max(maxLineWidth, terminalColumns.Value) : maxLineWidth;
        return new WritingDraftPage(rows, above, below, effectiveScreenWidth - 4);
    }

    // WHY: Codex only marks the first and the last visible row with an arrow, so Above and Below say whether rows are
    // hidden, not how many. A scrolled box reaches the bottom of the screen and hides the status line.
    public static WritingDraftPage? TryParseCodexPage(string? screen, int? terminalColumns = null)
    {
        if (string.IsNullOrEmpty(screen))
        {
            return null;
        }

        var normalized = screen.Replace("\r\n", "\n", StringComparison.Ordinal).Replace('\r', '\n');
        var rawLines = normalized.Split('\n');
        var lines = new List<string>(rawLines.Length);
        foreach (var raw in rawLines)
        {
            lines.Add(raw.TrimEnd());
        }

        while (lines.Count > 0 && lines[^1].Length == 0)
        {
            lines.RemoveAt(lines.Count - 1);
        }

        var edge = 0;
        foreach (var line in lines)
        {
            var w = DisplayWidth(line);
            if (w > edge)
            {
                edge = w;
            }
        }

        var effectiveEdge = terminalColumns is > 8 ? Math.Max(edge, terminalColumns.Value) : edge;
        var width = effectiveEdge - 4;

        if (lines.Count > 0 && lines[^1].Length >= 10 && lines[^1].All(static c => c == '─'))
        {
            lines.RemoveAt(lines.Count - 1);
        }

        var start = -1;
        for (var i = lines.Count - 1; i >= 0; i--)
        {
            if (CodexPromptRegex.IsMatch(lines[i]))
            {
                start = i;
                break;
            }
        }

        if (start < 0 || lines.Count - start <= 2 || !IsBoxEdge(start > 0 ? lines[start - 1] : null))
        {
            return null;
        }

        for (var i = start + 1; i < lines.Count; i++)
        {
            if (lines[i].Length > 0 && !lines[i].StartsWith("  ", StringComparison.Ordinal))
            {
                return null;
            }
        }

        var rows = new List<string>(lines.Count - start);
        for (var i = start; i < lines.Count; i++)
        {
            rows.Add(lines[i].Length >= 2 ? lines[i][2..] : string.Empty);
        }

        // WHY: The arrow stands in the last column. An arrow the user typed ends its row earlier.
        int TakeArrow(char arrow, int index)
        {
            if (rows[index].Length == 0 || rows[index][^1] != arrow)
            {
                return 0;
            }

            var rowWidth = DisplayWidth(rows[index]) + 2;
            if (rowWidth != edge && rowWidth != effectiveEdge)
            {
                return 0;
            }

            rows[index] = rows[index][..^1].TrimEnd();
            return 1;
        }

        var above = TakeArrow('↑', 0);
        var below = TakeArrow('↓', rows.Count - 1);
        return above + below > 0 ? new WritingDraftPage(rows, above, below, width) : null;
    }

    private static bool IsRule(string line) => line.StartsWith("──────────", StringComparison.Ordinal);

    // WHY: The agent breaks long lines itself, so the copied screen cannot tell a wrap from a new line.
    // It moves everything up to the next space to a new row, and cuts only what is longer than a whole row.
    private static string ClaudeJoint(string text, string line, string next, int width)
    {
        if (line.Length == 0 || next.Length == 0 || next[0] == ' ')
        {
            return "\n";
        }

        var head = FirstGrapheme(next);
        var row = DisplayWidth(line);
        var word = DisplayWidth(TakeWhilePrefix(next, static g => g != " "));
        var tail = DisplayWidth(TakeWhileSuffix(text, static g => !IsWhitespaceGrapheme(g)));

        if (row + (IsWide(head) ? 2 : 1) > width && tail + word > width)
        {
            return string.Empty;
        }

        return row + 1 + word > width ? " " : "\n";
    }

    // WHY: Codex also breaks between Chinese characters, where Chinese meets English, and after a slash.
    private static string CodexJoint(string text, string line, string next, int width)
    {
        if (line.Length == 0 || next.Length == 0 || next[0] == ' ')
        {
            return "\n";
        }

        var last = LastGrapheme(line);
        var head = FirstGrapheme(next);

        static bool IsWord(string g) => !IsWhitespaceGrapheme(g) && g != "/" && !IsWide(g);

        var row = DisplayWidth(line);
        var word = DisplayWidth(TakeWhilePrefix(next, IsWord));
        if (!IsWide(last) && !IsWide(head) && row >= width &&
            DisplayWidth(TakeWhileSuffix(text, IsWord)) + word > width)
        {
            return string.Empty;
        }

        var isTight = (IsWide(last) && IsWide(head)) ||
                      last == "/" ||
                      (IsWide(last) && !IsLetterGrapheme(last)) ||
                      (IsWide(head) && !IsLetterGrapheme(head));

        return row + (isTight ? 0 : 1) + Math.Max(word, IsWide(head) ? 2 : 1) > width
            ? (isTight ? string.Empty : " ")
            : "\n";
    }

    public static int DisplayWidth(string text)
    {
        var width = 0;
        var enumerator = StringInfo.GetTextElementEnumerator(text);
        while (enumerator.MoveNext())
        {
            width += IsWide(enumerator.GetTextElement()) ? 2 : 1;
        }

        return width;
    }

    private static string FirstGrapheme(string text)
    {
        var enumerator = StringInfo.GetTextElementEnumerator(text);
        return enumerator.MoveNext() ? enumerator.GetTextElement() : string.Empty;
    }

    private static string LastGrapheme(string text)
    {
        var last = string.Empty;
        var enumerator = StringInfo.GetTextElementEnumerator(text);
        while (enumerator.MoveNext())
        {
            last = enumerator.GetTextElement();
        }

        return last;
    }

    private static string TakeWhilePrefix(string text, Func<string, bool> predicate)
    {
        var sb = new StringBuilder();
        var enumerator = StringInfo.GetTextElementEnumerator(text);
        while (enumerator.MoveNext())
        {
            var g = enumerator.GetTextElement();
            if (!predicate(g))
            {
                break;
            }

            sb.Append(g);
        }

        return sb.ToString();
    }

    private static string TakeWhileSuffix(string text, Func<string, bool> predicate)
    {
        var elements = new List<string>();
        var enumerator = StringInfo.GetTextElementEnumerator(text);
        while (enumerator.MoveNext())
        {
            elements.Add(enumerator.GetTextElement());
        }

        var start = elements.Count;
        while (start > 0 && predicate(elements[start - 1]))
        {
            start--;
        }

        return start == elements.Count ? string.Empty : string.Concat(elements.Skip(start));
    }

    private static bool IsWhitespaceGrapheme(string g) =>
        g.Length > 0 && g.All(char.IsWhiteSpace);

    private static bool IsLetterGrapheme(string g) =>
        g.EnumerateRunes().Any(Rune.IsLetter);

    private static bool IsWide(string grapheme)
    {
        if (string.IsNullOrEmpty(grapheme))
        {
            return false;
        }

        var firstValue = -1;
        foreach (var rune in grapheme.EnumerateRunes())
        {
            var v = rune.Value;
            if (firstValue < 0)
            {
                firstValue = v;
            }

            if (v == 0xFE0F || IsEmojiPresentation(v))
            {
                return true;
            }
        }

        return firstValue switch
        {
            >= 0x1100 and <= 0x115F => true,
            >= 0x2E80 and <= 0xA4CF => true,
            >= 0xAC00 and <= 0xD7A3 => true,
            >= 0xF900 and <= 0xFAFF => true,
            >= 0xFE30 and <= 0xFE6F => true,
            >= 0xFF00 and <= 0xFF60 => true,
            >= 0xFFE0 and <= 0xFFE6 => true,
            >= 0x1F300 and <= 0x1FAFF => true,
            >= 0x20000 and <= 0x3FFFD => true,
            _ => false,
        };
    }

    private static bool IsEmojiPresentation(int scalar) => scalar switch
    {
        >= 0x231A and <= 0x231B => true,
        >= 0x23E9 and <= 0x23EC => true,
        0x23F0 or 0x23F3 => true,
        >= 0x25FD and <= 0x25FE => true,
        0x2614 or 0x2615 => true,
        >= 0x2648 and <= 0x2653 => true,
        0x267F or 0x2693 or 0x26A1 => true,
        >= 0x26AA and <= 0x26AB => true,
        >= 0x26BD and <= 0x26BE => true,
        >= 0x26C4 and <= 0x26C5 => true,
        0x26CE or 0x26D4 or 0x26EA => true,
        >= 0x26F2 and <= 0x26F3 => true,
        0x26F5 or 0x26FA or 0x26FD => true,
        0x2705 or 0x270A or 0x270B or 0x2728 or 0x274C or 0x274E => true,
        >= 0x2753 and <= 0x2755 => true,
        0x2757 or 0x2795 or 0x2796 or 0x2797 or 0x27B0 or 0x27BF => true,
        >= 0x2B1B and <= 0x2B1C => true,
        0x2B50 or 0x2B55 => true,
        >= 0x1F004 and <= 0x1FAFF => true,
        _ => false,
    };

    private static int CommonPrefixLength(string a, string b)
    {
        var limit = Math.Min(a.Length, b.Length);
        var i = 0;
        while (i < limit && a[i] == b[i])
        {
            i++;
        }

        return i;
    }

    private static int CommonSuffixLength(string a, string b)
    {
        var limit = Math.Min(a.Length, b.Length);
        var i = 0;
        while (i < limit && a[a.Length - 1 - i] == b[b.Length - 1 - i])
        {
            i++;
        }

        return i;
    }

    public bool Equals(WritingDraft? other) =>
        other is not null &&
        Pieces.SequenceEqual(other.Pieces);

    public override bool Equals(object? obj) => obj is WritingDraft other && Equals(other);

    public override int GetHashCode()
    {
        var hc = new HashCode();
        hc.Add(Pieces.Count);
        foreach (var piece in Pieces)
        {
            hc.Add(piece);
        }

        return hc.ToHashCode();
    }
}
