using System.Globalization;
using System.Text.RegularExpressions;

namespace Glossa.Core;

public enum DraftKey
{
    Left,
    Right,
    Up,
    ClearAfter,
    DeleteBefore,
    DeleteAfter,
    // WHY: Move to the end of the line and one step further, which does nothing at the end of the message.
    PastLineEnd,
}

// WHY: Abstract terminal keys and viewport reads so unit tests exercise the exact same rewrite algorithm as live terminals.
public interface IDraftTerminal
{
    // WHY: False when keys were not sent because the user switched windows or touched keyboard/mouse.
    Task<bool> PressAsync(DraftKey key, int times);

    // WHY: False when the terminal did not accept every part of the pasted text.
    Task<bool> PasteAsync(WritingDraft draft);

    Task<string?> ReadScreenAsync();

    Task PauseAsync();
}

// WHY: An attached image is lost for good once its marker is deleted, and a terminal hides trailing spaces and updates its
// caret asynchronously. Paste new text first with a unique sentinel mark; only delete old text once the live screen proves
// it sits right behind that mark.
public sealed class MarkerRewrite
{
    private const string CandidateMarks = "§¤¶‡†¬±µ";

    private readonly IDraftTerminal _terminal;
    private readonly List<char> _marks;

    private MarkerRewrite(IDraftTerminal terminal, List<char> marks)
    {
        _terminal = terminal;
        _marks = marks;
    }

    public static async Task<bool> RunAsync(WritingDraft oldDraft, WritingDraft newDraft, IDraftTerminal terminal)
    {
        ArgumentNullException.ThrowIfNull(oldDraft);
        ArgumentNullException.ThrowIfNull(newDraft);
        ArgumentNullException.ThrowIfNull(terminal);

        // WHY: The user may have typed while the engine answered. A message taller than its box spans several screens.
        if (oldDraft.Pieces.Count != newDraft.Pieces.Count || oldDraft.Equals(newDraft))
        {
            return false;
        }

        var before = await terminal.ReadScreenAsync().ConfigureAwait(false);
        if (before is null)
        {
            return false;
        }

        var now = WritingDraft.TryParseTerminalScreen(before) ??
                  await PagedDraft.ReadAsync(before, terminal).ConfigureAwait(false);
        if (now is null || !now.Equals(oldDraft))
        {
            return false;
        }

        var marks = new List<char>(CandidateMarks.Length);
        foreach (var ch in CandidateMarks)
        {
            if (!before.Contains(ch) && !oldDraft.Text.Contains(ch) && !newDraft.Text.Contains(ch))
            {
                marks.Add(ch);
            }
        }

        if (marks.Count <= 2)
        {
            return false;
        }

        var rewrite = new MarkerRewrite(terminal, marks);
        // WHY: Extra Left presses do nothing once the caret reaches the start of the message.
        if (!await rewrite.PressChunkedAsync(DraftKey.Left, CountTextElements(oldDraft.Text) + oldDraft.RowPresses + 20).ConfigureAwait(false))
        {
            return false;
        }

        return oldDraft.KeepsMarkersByName
            ? await rewrite.ReplaceAllAsync(oldDraft, newDraft).ConfigureAwait(false)
            : await rewrite.ReplaceBetweenMarkersAsync(oldDraft, newDraft).ConfigureAwait(false);
    }

    // WHY: A busy agent may still display the previous mark; rotating prevents an old frame from proving a new step.
    private char NextMark()
    {
        var first = _marks[0];
        _marks.RemoveAt(0);
        _marks.Add(first);
        return first;
    }

    // WHY: Terminal agents read input in ~1 KB chunks; longer unbroken bursts can tear an escape sequence into stray letters.
    private async Task<bool> PressChunkedAsync(DraftKey key, int times)
    {
        for (var start = 0; start < times; start += 100)
        {
            if (start > 0)
            {
                await _terminal.PauseAsync().ConfigureAwait(false);
            }

            if (!await _terminal.PressAsync(key, Math.Min(100, times - start)).ConfigureAwait(false))
            {
                return false;
            }
        }

        return true;
    }

    // WHY: A viewport read can catch a half-drawn frame; unexpected states only count once they stay stable across reads.
    private async Task<T?> ReadStableAsync<T>(
        int tries,
        Func<T, bool> isExpected,
        Func<string, T?> find) where T : struct
    {
        T? last = null;
        var same = 0;
        for (var i = 0; i < tries; i++)
        {
            var screen = await _terminal.ReadScreenAsync().ConfigureAwait(false);
            var value = screen is not null ? find(screen) : null;
            if (value is { } present && isExpected(present))
            {
                return present;
            }

            same = Nullable.Equals(value, last) ? same + 1 : 1;
            if (value is { } settled && same >= 6)
            {
                return settled;
            }

            last = value;
            await _terminal.PauseAsync().ConfigureAwait(false);
        }

        return null;
    }

    private readonly record struct Sides(string Before, string After, bool IsAtRowEnd);

    private async Task<Sides?> PasteWithMarkAsync(string words, Func<Sides, bool> isExpected)
    {
        var mark = NextMark();
        _ = await _terminal.PasteAsync(new WritingDraft([WritingDraftPiece.Text(words + mark)])).ConfigureAwait(false);
        return await ReadStableAsync(
            tries: 40,
            isExpected: isExpected,
            find: screen =>
            {
                var draft = WritingDraft.TryParseTerminalScreen(screen);
                if (draft is null)
                {
                    return (Sides?)null;
                }

                var parts = draft.Text.Split(mark);
                if (parts.Length != 2)
                {
                    return null;
                }

                return new Sides(
                    WritingText.Plain(parts[0]),
                    WritingText.Plain(parts[1]),
                    parts[1].StartsWith('\n'));
            }).ConfigureAwait(false);
    }

    // WHY: Claude Code binds an image by its inline marker name as long as that name never disappears from the box.
    private async Task<bool> ReplaceAllAsync(WritingDraft oldDraft, WritingDraft newDraft)
    {
        var chinese = WritingText.Plain(oldDraft.Text);
        // WHY: Confirm single-char sentinel probing works at index 0 before pasting newDraft so a broken probe path never leaves newDraft+mark mixed with oldDraft.
        if (!await VerifyProbeAtStartAsync(oldDraft).ConfigureAwait(false))
        {
            return false;
        }

        var mark = NextMark().ToString();

        var withMark = new WritingDraft(newDraft.Pieces.Append(WritingDraftPiece.Text(mark)));
        var isTaken = await _terminal.PasteAsync(withMark).ConfigureAwait(false);
        if (!isTaken)
        {
            return false;
        }

        // WHY: Never clear old text unless the full new draft and every parsed marker are verified in front of the mark.
        // If combined new+old overflowed the box, verify via PagedDraft and then reposition to the mark with a live sentinel probe
        // so caret steps never overshoot across atomic marker chips into newDraft.
        var (isInFront, wasPaged, undoBeforeCount) = await ReadVerifiedInFrontAsync(newDraft, mark, chinese).ConfigureAwait(false);
        if (isInFront != true)
        {
            // WHY: When verification failed while oldDraft remains intact behind the mark, reposition (if paged) and delete only
            // our failed insert to the left of the caret so oldDraft and its markers stay completely intact.
            if (undoBeforeCount is > 0 &&
                (!wasPaged || await RepositionAfterMarkAsync(oldDraft, mark).ConfigureAwait(false)))
            {
                _ = await PressChunkedAsync(DraftKey.DeleteBefore, undoBeforeCount.Value).ConfigureAwait(false);
            }

            return false;
        }

        if (wasPaged && !await RepositionAfterMarkAsync(oldDraft, mark).ConfigureAwait(false))
        {
            return false;
        }

        // WHY: The lower box rule right after the mark proves all old text is gone, even when the start has scrolled out of view.
        bool? IsAlone(string screen)
        {
            var all = WritingText.Plain(screen);
            return all.Contains(mark + "───", StringComparison.Ordinal) &&
                   !all.Contains(mark + "───↓", StringComparison.Ordinal)
                ? true
                : null;
        }

        if (!await PressChunkedAsync(DraftKey.ClearAfter, oldDraft.RowPresses).ConfigureAwait(false))
        {
            return false;
        }

        if (await ReadStableAsync<bool>(tries: 4, isExpected: static _ => true, find: IsAlone).ConfigureAwait(false) is null)
        {
            // WHY: Ctrl+K stops at a soft wrap right after the caret; only old text remains behind the mark, so Delete is safe.
            if (!await PressChunkedAsync(DraftKey.DeleteAfter, CountTextElements(oldDraft.Text) + 20).ConfigureAwait(false) ||
                await ReadStableAsync<bool>(tries: 40, isExpected: static _ => true, find: IsAlone).ConfigureAwait(false) is null)
            {
                return false;
            }
        }

        if (!await PressChunkedAsync(DraftKey.DeleteBefore, 1).ConfigureAwait(false))
        {
            return false;
        }

        var finished = await ReadStableAsync<bool>(
            tries: 40,
            isExpected: static v => v,
            find: screen =>
            {
                if (screen.Contains(mark, StringComparison.Ordinal))
                {
                    return null;
                }

                var box = WritingDraft.TryParseTerminalScreen(screen);
                return box is not null ? IsWritten(newDraft, box, beforeRest: string.Empty) : null;
            }).ConfigureAwait(false);

        if (finished == true)
        {
            return true;
        }

        // WHY: When the final English alone is taller than the box, verify the complete scrolled draft via PagedDraft.
        var finalScreen = await _terminal.ReadScreenAsync().ConfigureAwait(false);
        if (finalScreen is null || finalScreen.Contains(mark, StringComparison.Ordinal))
        {
            return false;
        }

        var finalPaged = await PagedDraft.ReadAsync(finalScreen, _terminal).ConfigureAwait(false);
        return finalPaged is not null && IsWritten(newDraft, finalPaged, beforeRest: string.Empty);
    }

    private async Task<(bool? Verified, bool WasPaged, int? UndoBeforeCount)> ReadVerifiedInFrontAsync(WritingDraft newDraft, string mark, string chinese)
    {
        string? overflowScreen = null;
        bool? last = null;
        WritingDraft? lastBox = null;
        var same = 0;

        for (var i = 0; i < 40; i++)
        {
            var screen = await _terminal.ReadScreenAsync().ConfigureAwait(false);
            if (screen is not null && WritingText.Plain(screen).Contains(mark, StringComparison.Ordinal))
            {
                var box = WritingDraft.TryParseTerminalScreen(screen);
                if (box is not null)
                {
                    var matched = IsWritten(newDraft, box, mark: mark, beforeRest: mark + chinese);
                    if (matched)
                    {
                        return (true, false, null);
                    }

                    same = last == matched ? same + 1 : 1;
                    lastBox = box;
                    if (same >= 6)
                    {
                        int? undoCount = null;
                        var markPos = box.Text.IndexOf(mark, StringComparison.Ordinal);
                        if (markPos >= 0 && WritingText.Plain(box.Text).EndsWith(mark + chinese, StringComparison.Ordinal))
                        {
                            undoCount = CountTextElements(box.Text[..markPos]) + 1;
                        }

                        return (false, false, undoCount);
                    }

                    last = matched;
                }
                else
                {
                    overflowScreen = screen;
                    break;
                }
            }

            await _terminal.PauseAsync().ConfigureAwait(false);
        }

        if (overflowScreen is null)
        {
            int? fallbackUndo = null;
            if (lastBox is not null)
            {
                var markPos = lastBox.Text.IndexOf(mark, StringComparison.Ordinal);
                if (markPos >= 0 && WritingText.Plain(lastBox.Text).EndsWith(mark + chinese, StringComparison.Ordinal))
                {
                    fallbackUndo = CountTextElements(lastBox.Text[..markPos]) + 1;
                }
            }

            return (null, false, fallbackUndo);
        }

        var paged = await PagedDraft.ReadAsync(overflowScreen, _terminal).ConfigureAwait(false);
        if (paged is null)
        {
            return (false, true, null);
        }

        if (!IsWritten(newDraft, paged, mark: mark, beforeRest: mark + chinese))
        {
            int? pagedUndo = null;
            var markPos = paged.Text.IndexOf(mark, StringComparison.Ordinal);
            if (markPos >= 0 && WritingText.Plain(paged.Text).EndsWith(mark + chinese, StringComparison.Ordinal))
            {
                pagedUndo = CountTextElements(paged.Text[..markPos]) + 1;
            }

            return (false, true, pagedUndo);
        }

        return (true, true, null);
    }

    // WHY: Probe once at index 0 before inserting newDraft so terminals that drop 1-char probes or failed to move the caret to start abort cleanly without modifying oldDraft.
    private async Task<bool> VerifyProbeAtStartAsync(WritingDraft oldDraft)
    {
        var probe = NextMark().ToString();
        if (!await _terminal.PasteAsync(new WritingDraft([WritingDraftPiece.Text(probe)])).ConfigureAwait(false))
        {
            return false;
        }

        string? probeScreen = null;
        for (var i = 0; i < 40; i++)
        {
            var screen = await _terminal.ReadScreenAsync().ConfigureAwait(false);
            if (screen is not null && WritingText.Plain(screen).Contains(probe, StringComparison.Ordinal))
            {
                probeScreen = screen;
                break;
            }

            await _terminal.PauseAsync().ConfigureAwait(false);
        }

        if (probeScreen is null)
        {
            return false;
        }

        if (!await PressChunkedAsync(DraftKey.DeleteBefore, 1).ConfigureAwait(false))
        {
            return false;
        }

        for (var i = 0; i < 20; i++)
        {
            var screen = await _terminal.ReadScreenAsync().ConfigureAwait(false);
            if (screen is not null && !screen.Contains(probe, StringComparison.Ordinal))
            {
                var visible = ExtractVisibleBoxText(probeScreen, out var hasHiddenAbove);
                if (visible is null || hasHiddenAbove)
                {
                    return false;
                }

                // WHY: On a short viewport whose first screen shows fewer than 12 characters of oldDraft, compare against the actual visible prefix after probe.
                var visiblePlain = WritingText.Plain(visible);
                if (!visiblePlain.StartsWith(probe, StringComparison.Ordinal))
                {
                    return false;
                }

                var afterProbe = visiblePlain[probe.Length..];
                var oldPlain = WritingText.Plain(oldDraft.Text);
                return afterProbe.Length > 0 &&
                       oldPlain.StartsWith(afterProbe, StringComparison.Ordinal);
            }

            await _terminal.PauseAsync().ConfigureAwait(false);
        }

        return false;
    }

    // WHY: After PagedDraft leaves the caret at the end of oldDraft, step Left using the minimum possible cursor count
    // (counting each marker chip as 1 unit and preserving trailing blank rows trimmed from Text) and prove landing via a second sentinel probe.
    private async Task<bool> RepositionAfterMarkAsync(WritingDraft oldDraft, string mark)
    {
        var textRows = oldDraft.Text.Count(static c => c == '\n') + 1;
        var trailingBlankRows = Math.Max(0, oldDraft.Rows - textRows);
        var minSteps = MinCursorSteps(oldDraft) + trailingBlankRows;
        var maxSteps = CountTextElements(oldDraft.Text) + trailingBlankRows;
        if (minSteps > 0 && !await PressChunkedAsync(DraftKey.Left, minSteps).ConfigureAwait(false))
        {
            return false;
        }

        var sentSteps = minSteps;
        for (var attempt = 0; attempt < 12; attempt++)
        {
            var probe = NextMark().ToString();
            if (!await _terminal.PasteAsync(new WritingDraft([WritingDraftPiece.Text(probe)])).ConfigureAwait(false))
            {
                return false;
            }

            string? probeScreen = null;
            for (var i = 0; i < 40; i++)
            {
                var screen = await _terminal.ReadScreenAsync().ConfigureAwait(false);
                if (screen is not null && WritingText.Plain(screen).Contains(probe, StringComparison.Ordinal))
                {
                    probeScreen = screen;
                    break;
                }

                await _terminal.PauseAsync().ConfigureAwait(false);
            }

            if (probeScreen is null)
            {
                return false;
            }

            if (!await PressChunkedAsync(DraftKey.DeleteBefore, 1).ConfigureAwait(false))
            {
                return false;
            }

            var probeCleared = false;
            for (var i = 0; i < 20; i++)
            {
                var screen = await _terminal.ReadScreenAsync().ConfigureAwait(false);
                if (screen is not null && !screen.Contains(probe, StringComparison.Ordinal))
                {
                    probeCleared = true;
                    break;
                }

                await _terminal.PauseAsync().ConfigureAwait(false);
            }

            if (!probeCleared)
            {
                return false;
            }

            var visible = ExtractVisibleBoxText(probeScreen, out var hasHiddenAbove);
            if (visible is null)
            {
                return false;
            }

            var probePos = visible.IndexOf(probe, StringComparison.Ordinal);
            if (probePos < 0)
            {
                return false;
            }

            var markPos = visible.IndexOf(mark, StringComparison.Ordinal);
            if (markPos >= 0)
            {
                if (markPos > probePos)
                {
                    return false;
                }

                var between = visible[(markPos + mark.Length)..probePos];
                if (between.Length == 0 ||
                    (!oldDraft.Text.StartsWith('\n') &&
                     !oldDraft.Text.StartsWith(' ') &&
                     WritingText.Plain(between).Length == 0))
                {
                    return true;
                }

                var stepLeft = Math.Max(1, MinCursorSteps(WritingDraft.FromMarkedText(between)));
                if (sentSteps + stepLeft > maxSteps || !await PressChunkedAsync(DraftKey.Left, stepLeft).ConfigureAwait(false))
                {
                    return false;
                }

                sentSteps += stepLeft;
                continue;
            }

            if (!hasHiddenAbove)
            {
                return false;
            }

            var remaining = maxSteps - sentSteps;
            if (remaining <= 0)
            {
                return false;
            }

            var visibleBefore = visible[..probePos];
            var advanceLeft = Math.Max(1, Math.Min(remaining, MinCursorSteps(WritingDraft.FromMarkedText(visibleBefore))));
            if (!await PressChunkedAsync(DraftKey.Left, advanceLeft).ConfigureAwait(false))
            {
                return false;
            }

            sentSteps += advanceLeft;
        }

        return false;
    }

    private static string? ExtractVisibleBoxText(string screen, out bool hasHiddenAbove)
    {
        hasHiddenAbove = false;
        var whole = WritingDraft.TryParseTerminalScreen(screen);
        if (whole is not null)
        {
            return whole.Text;
        }

        var claudePage = WritingDraft.TryParseClaudePage(screen);
        if (claudePage is not null)
        {
            hasHiddenAbove = claudePage.Above > 0;
            return string.Join("\n", claudePage.Rows);
        }

        var codexPage = WritingDraft.TryParseCodexPage(screen);
        if (codexPage is not null)
        {
            hasHiddenAbove = codexPage.Above > 0;
            return string.Join("\n", codexPage.Rows);
        }

        return null;
    }

    // WHY: Every inline marker chip occupies at least 1 cursor position (1 when atomic, or its character length when plain text).
    private static int MinCursorSteps(WritingDraft draft)
    {
        var steps = 0;
        foreach (var piece in draft.Pieces)
        {
            steps += piece.IsMarker ? 1 : CountTextElements(piece.Value);
        }

        return steps;
    }

    // WHY: Compare the full normalized body (never allowing missing middle chunks) plus every parsed image/paste marker verbatim.
    private static bool IsWritten(WritingDraft newDraft, WritingDraft box, string? mark = null, string beforeRest = "")
    {
        var all = WritingText.Plain(box.Text);
        var text = WritingText.Plain(newDraft.Text);
        if (!all.EndsWith(beforeRest, StringComparison.Ordinal))
        {
            return false;
        }

        var front = all[..^beforeRest.Length];
        if (!string.Equals(front, text, StringComparison.Ordinal))
        {
            return false;
        }

        string rawFront;
        if (!string.IsNullOrEmpty(mark))
        {
            var markPos = box.Text.IndexOf(mark, StringComparison.Ordinal);
            if (markPos < 0)
            {
                return false;
            }

            rawFront = box.Text[..markPos];
        }
        else
        {
            rawFront = box.Text;
        }

        var frontMarkers = WritingDraft.FromMarkedText(rawFront).Pieces
            .Where(static p => p.IsMarker)
            .Select(static p => p.Value)
            .ToList();
        var expectedMarkers = newDraft.Pieces
            .Where(static p => p.IsMarker)
            .Select(static p => p.Value)
            .ToList();
        return frontMarkers.SequenceEqual(expectedMarkers, StringComparer.Ordinal);
    }

    // WHY: Codex attaches the image to the live marker object itself; edit only the text segments around it.
    private async Task<bool> ReplaceBetweenMarkersAsync(WritingDraft oldDraft, WritingDraft newDraft)
    {
        var lastChanged = -1;
        for (var i = oldDraft.Pieces.Count - 1; i >= 0; i--)
        {
            if (oldDraft.Pieces[i] != newDraft.Pieces[i])
            {
                lastChanged = i;
                break;
            }
        }

        if (lastChanged < 0)
        {
            return false;
        }

        for (var index = 0; index <= lastChanged; index++)
        {
            var oldPiece = oldDraft.Pieces[index];
            var newPiece = newDraft.Pieces[index];
            if (!oldPiece.IsText || !newPiece.IsText)
            {
                if (!await PressChunkedAsync(DraftKey.Right, 1).ConfigureAwait(false))
                {
                    return false;
                }

                continue;
            }

            var before = oldPiece.Value;
            var after = newPiece.Value;
            if (string.Equals(before, after, StringComparison.Ordinal))
            {
                if (!await PressChunkedAsync(DraftKey.Right, CountTextElements(before)).ConfigureAwait(false))
                {
                    return false;
                }

                continue;
            }

            var core = before.Trim();
            var words = after.Trim();
            var startChars = 0;
            while (startChars < before.Length && char.IsWhiteSpace(before[startChars]))
            {
                startChars++;
            }

            var startSteps = CountTextElements(before[..startChars]);
            var trailingSteps = CountTextElements(before) - startSteps - CountTextElements(core);
            var front = WritingText.Plain(string.Concat(newDraft.Pieces.Take(index).Select(static p => p.Value)));
            var rest = WritingText.Plain(string.Concat(oldDraft.Pieces.Skip(index + 1).Select(static p => p.Value)));
            var startsRow = before[..startChars].Contains('\n');

            if (!await PressChunkedAsync(DraftKey.Right, startSteps).ConfigureAwait(false) ||
                !await InsertVerifiedAsync(words, front, WritingText.Plain(core) + rest, startsRow).ConfigureAwait(false) ||
                !await DeleteVerifiedAsync(core, front + WritingText.Plain(words), rest).ConfigureAwait(false) ||
                !await PressChunkedAsync(DraftKey.Right, Math.Max(0, trailingSteps)).ConfigureAwait(false))
            {
                return false;
            }
        }

        return true;
    }

    // WHY: Terminals hide spaces at row ends so cursor steps can fall short; the sentinel mark reveals the true caret offset.
    private async Task<bool> InsertVerifiedAsync(string words, string front, string back, bool startsRow)
    {
        var english = WritingText.Plain(words);
        bool IsGoal(Sides box) =>
            string.Equals(box.Before, front + english, StringComparison.Ordinal) &&
            string.Equals(box.After, back, StringComparison.Ordinal) &&
            !(startsRow && box.IsAtRowEnd);

        for (var attempt = 0; attempt < 10; attempt++)
        {
            var box = await PasteWithMarkAsync(words, IsGoal).ConfigureAwait(false);
            if (box is not { } seen)
            {
                return false;
            }

            if (IsGoal(seen))
            {
                return await PressChunkedAsync(DraftKey.DeleteBefore, 1).ConfigureAwait(false);
            }

            if (!seen.Before.EndsWith(english, StringComparison.Ordinal) ||
                !await PressChunkedAsync(DraftKey.DeleteBefore, CountTextElements(words) + 1).ConfigureAwait(false))
            {
                return false;
            }

            var passed = seen.Before[..^english.Length];
            if (!front.StartsWith(passed, StringComparison.Ordinal))
            {
                return false;
            }

            var gap = front[passed.Length..];
            if (!string.Equals(gap + back, seen.After, StringComparison.Ordinal))
            {
                return false;
            }

            var beforeBracket = gap.IndexOf('[');
            var advanceText = beforeBracket >= 0 ? gap[..beforeBracket] : gap;
            var advanceSteps = Math.Max(1, CountTextElements(advanceText));
            if (!await PressChunkedAsync(DraftKey.Right, advanceSteps).ConfigureAwait(false))
            {
                return false;
            }
        }

        return false;
    }

    // WHY: Deleting only the count of visible characters can never cross into an image behind the text; hidden spaces take extra rounds.
    private async Task<bool> DeleteVerifiedAsync(string core, string front, string rest)
    {
        var left = WritingText.Plain(core);
        for (var attempt = 0; attempt < 20; attempt++)
        {
            bool IsKnown(Sides box) =>
                string.Equals(box.Before, front, StringComparison.Ordinal) &&
                box.After.EndsWith(rest, StringComparison.Ordinal) &&
                left.EndsWith(box.After[..^rest.Length], StringComparison.Ordinal);

            if (!await PressChunkedAsync(DraftKey.DeleteAfter, CountTextElements(left)).ConfigureAwait(false))
            {
                return false;
            }

            var box = await PasteWithMarkAsync(string.Empty, IsKnown).ConfigureAwait(false);
            if (box is not { } seen ||
                !await PressChunkedAsync(DraftKey.DeleteBefore, 1).ConfigureAwait(false) ||
                !IsKnown(seen))
            {
                return false;
            }

            left = seen.After[..^rest.Length];
            if (left.Length == 0)
            {
                return true;
            }
        }

        return false;
    }

    private static int CountTextElements(string text) =>
        string.IsNullOrEmpty(text) ? 0 : new StringInfo(text).LengthInTextElements;

    private static string Prefix(string text, int maxLen) =>
        text.Length <= maxLen ? text : text[..maxLen];

    private static string Suffix(string text, int maxLen) =>
        text.Length <= maxLen ? text : text[^maxLen..];
}
