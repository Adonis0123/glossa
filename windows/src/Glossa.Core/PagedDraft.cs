namespace Glossa.Core;

// WHY: Claude Code and Codex scroll messages taller than their input box so one viewport shows only a slice.
// Walk upward from the bottom because extra keys at the bottom are no-ops, whereas pressing Up past row 0 loads command history.
public static class PagedDraft
{
    public static async Task<WritingDraft?> ReadAsync(string screen, IDraftTerminal terminal)
    {
        ArgumentNullException.ThrowIfNull(screen);
        ArgumentNullException.ThrowIfNull(terminal);

        var claudeFirst = WritingDraft.TryParseClaudePage(screen);
        if (claudeFirst is not null && claudeFirst.Total <= 300)
        {
            var claudeRows = await ReadClaudeRowsAsync(claudeFirst, terminal).ConfigureAwait(false);
            if (claudeRows is null)
            {
                // WHY: A partial read must never leave the caret stranded in the middle of the user's draft.
                _ = await MoveToEndAsync(claudeFirst.Total, terminal).ConfigureAwait(false);
                return null;
            }

            return WritingDraft.FromRows(claudeRows, claudeFirst.Width, isClaude: true);
        }

        var codexFirst = WritingDraft.TryParseCodexPage(screen);
        if (codexFirst is null)
        {
            return null;
        }

        var codexRows = await ReadCodexRowsAsync(terminal).ConfigureAwait(false);
        if (codexRows is null)
        {
            _ = await ReadCodexEndAsync(terminal).ConfigureAwait(false);
            return null;
        }

        var draft = WritingDraft.FromRows(codexRows, codexFirst.Width, isClaude: false);
        // WHY: Words around an image are rewritten piece-by-piece on a single visible screen.
        return draft.HasMarkers ? null : draft;
    }

    private static async Task<List<string>?> ReadClaudeRowsAsync(WritingDraftPage first, IDraftTerminal terminal)
    {
        var total = first.Total;
        var rows = new string?[total];

        // WHY: A resized terminal wraps lines differently; never mix rows captured under two layouts.
        async Task<WritingDraftPage?> WaitPageAsync(Func<WritingDraftPage, bool> isNext)
        {
            for (var i = 0; i < 30; i++)
            {
                var text = await terminal.ReadScreenAsync().ConfigureAwait(false);
                var page = WritingDraft.TryParseClaudePage(text);
                if (page is not null && page.Total == total && page.Width == first.Width && isNext(page))
                {
                    return page;
                }

                await terminal.PauseAsync().ConfigureAwait(false);
            }

            return null;
        }

        bool Keep(WritingDraftPage page)
        {
            for (var i = 0; i < page.Rows.Count; i++)
            {
                var slot = page.Above + i;
                if (slot < 0 || slot >= total)
                {
                    return false;
                }

                if (rows[slot] is not null && !string.Equals(rows[slot], page.Rows[i], StringComparison.Ordinal))
                {
                    return false;
                }

                rows[slot] = page.Rows[i];
            }

            return true;
        }

        // WHY: The box scrolls only when the caret leaves the viewport; starting from the last row guarantees Up never passes row 0.
        if (!await MoveToEndAsync(total, terminal).ConfigureAwait(false))
        {
            return null;
        }

        var now = await WaitPageAsync(static p => p.Below == 0).ConfigureAwait(false);
        if (now is null)
        {
            return null;
        }

        // WHY: Claude Code keeps the caret near the middle of the box; adapt step size so every hidden row is seen at least once.
        var caret = total - 1;
        var place = now.Rows.Count - 1;
        while (Keep(now) && now.Above > 0)
        {
            var above = now.Above;
            var goal = Math.Max(0, Math.Min(above - 1, above - now.Rows.Count + place));
            if (!await terminal.PressAsync(DraftKey.Up, caret - goal).ConfigureAwait(false))
            {
                return null;
            }

            var next = await WaitPageAsync(p => p.Above < above).ConfigureAwait(false);
            if (next is null || next.Above + next.Rows.Count < above)
            {
                return null;
            }

            now = next;
            caret = goal;
            place = Math.Max(place, goal - next.Above);
        }

        if (!Keep(now))
        {
            return null;
        }

        var collected = new List<string>(total);
        foreach (var row in rows)
        {
            if (row is null)
            {
                return null;
            }

            collected.Add(row);
        }

        // WHY: Re-checking the bottom verifies the message did not change while paging.
        if (!await MoveToEndAsync(total, terminal).ConfigureAwait(false))
        {
            return null;
        }

        var last = await WaitPageAsync(static p => p.Below == 0).ConfigureAwait(false);
        return last is not null && Keep(last) ? collected : null;
    }

    // WHY: Codex does not report hidden row counts, and pressing Up at row 0 recalls older history entries.
    // Stepping by 1 row once the top edge scrolls guarantees we never overshoot row 0 into history navigation.
    private static async Task<List<string>?> ReadCodexRowsAsync(IDraftTerminal terminal)
    {
        var bottom = await ReadCodexEndAsync(terminal).ConfigureAwait(false);
        if (bottom is null || bottom.Rows.Count <= 2)
        {
            return null;
        }

        var rows = new List<string>(bottom.Rows);
        var shown = bottom;
        int? height = null;
        var sent = 0;

        // WHY: Codex history navigation triggers on Up whenever an unmodified recalled draft has the caret at index 0 OR text.len().
        // Stepping Left once moves off text.len(); when the last visible row is empty, Left already moved up 1 row, so reduce the initial Up count by 1 to never overshoot row 0.
        if (shown.Above > 0 && !await terminal.PressAsync(DraftKey.Left, 1).ConfigureAwait(false))
        {
            return null;
        }

        var initialUps = bottom.Rows[^1].Length == 0
            ? Math.Max(1, bottom.Rows.Count - 1)
            : bottom.Rows.Count;

        while (shown.Above > 0)
        {
            // WHY: Never issue extra Up retries when a slow redraw hasn't settled yet; an extra Up at row 0 recalls older Codex history.
            // First press moves exactly to 1 row above visible top (accounting for Left crossing an empty final row); each next press steps 1 row.
            var keys = sent == 0 ? initialUps : 1;
            if (rows.Count > 300 || !await terminal.PressAsync(DraftKey.Up, keys).ConfigureAwait(false))
            {
                return null;
            }

            sent += keys;
            var next = await ReadCodexStepAsync(
                terminal,
                tries: 30,
                after: shown,
                far: static p => p.Below > 0 ? 1 : 0).ConfigureAwait(false);
            if (next is not { } stepResult)
            {
                return null;
            }

            if (height is { } knownHeight && knownHeight != stepResult.Page.Rows.Count)
            {
                return null;
            }

            rows.InsertRange(0, stepResult.Page.Rows.Take(stepResult.Shift));
            shown = stepResult.Page;
            height = stepResult.Page.Rows.Count;
        }

        var last = await ReadCodexEndAsync(terminal).ConfigureAwait(false);
        if (last is null || !last.Rows.SequenceEqual(bottom.Rows, StringComparer.Ordinal))
        {
            return null;
        }

        // WHY: Clearing the box needs one key per row, including trailing blank rows hidden below bottom.
        var trailingBlanks = Math.Max(0, (height ?? 0) - bottom.Rows.Count);
        for (var i = 0; i < trailingBlanks; i++)
        {
            rows.Add(string.Empty);
        }

        return rows;
    }

    // WHY: Require two identical consecutive frames and an exact overlap shift matching the Up keys sent; reject repeating-row ambiguity or disjoint history switches.
    private static async Task<(WritingDraftPage Page, int Shift)?> ReadCodexStepAsync(
        IDraftTerminal terminal,
        int tries,
        WritingDraftPage after,
        Func<WritingDraftPage, int> far)
    {
        WritingDraftPage? last = null;
        var same = 0;
        for (var i = 0; i < tries; i++)
        {
            await terminal.PauseAsync().ConfigureAwait(false);
            var screen = await terminal.ReadScreenAsync().ConfigureAwait(false);
            var page = WritingDraft.TryParseCodexPage(screen);
            same = page is not null && page.Equals(last) ? same + 1 : 0;
            last = page;

            if (page is null || same <= 0 || page.Equals(after) || page.Rows.Count < after.Rows.Count)
            {
                continue;
            }

            var tall = page.Rows.Count;
            var expectedFar = far(page);
            if (expectedFar <= 0 || expectedFar >= tall)
            {
                continue;
            }

            var before = new List<string>(tall);
            before.AddRange(after.Rows);
            while (before.Count < tall)
            {
                before.Add(string.Empty);
            }

            var fits = new List<int>();
            for (var shift = 1; shift <= expectedFar; shift++)
            {
                var matches = true;
                for (var r = 0; r < tall - shift; r++)
                {
                    if (!string.Equals(page.Rows[shift + r], before[r], StringComparison.Ordinal))
                    {
                        matches = false;
                        break;
                    }
                }

                if (matches)
                {
                    fits.Add(shift);
                }
            }

            if (fits.Count == 0 && same >= 3)
            {
                return null;
            }

            if (page.Above == 0 && fits.Count == 1)
            {
                return (page, fits[0]);
            }

            if (page.Above > 0 && ((fits.Count == 1 && fits[0] == expectedFar) || (fits.Contains(expectedFar) && same >= 5)))
            {
                return (page, expectedFar);
            }
        }

        return null;
    }

    private static async Task<WritingDraftPage?> ReadCodexEndAsync(IDraftTerminal terminal)
    {
        for (var i = 0; i < 12; i++)
        {
            if (!await terminal.PressAsync(DraftKey.PastLineEnd, 40).ConfigureAwait(false))
            {
                return null;
            }

            // WHY: The last row can scroll into view while the caret is still at its start.
            var page = await ReadCodexPageAsync(terminal, tries: 6, static p => p.Below == 0).ConfigureAwait(false);
            if (page is not null)
            {
                return await terminal.PressAsync(DraftKey.PastLineEnd, 2).ConfigureAwait(false) ? page : null;
            }
        }

        return null;
    }

    private static async Task<WritingDraftPage?> ReadCodexPageAsync(
        IDraftTerminal terminal,
        int tries,
        Func<WritingDraftPage, bool> isNext)
    {
        WritingDraftPage? last = null;
        for (var i = 0; i < tries; i++)
        {
            await terminal.PauseAsync().ConfigureAwait(false);
            var screen = await terminal.ReadScreenAsync().ConfigureAwait(false);
            var page = WritingDraft.TryParseCodexPage(screen);
            if (page is not null && page.Equals(last) && isNext(page))
            {
                return page;
            }

            last = page;
        }

        return null;
    }

    private static async Task<bool> MoveToEndAsync(int rows, IDraftTerminal terminal)
    {
        var total = rows + 2;
        for (var start = 0; start < total; start += 40)
        {
            if (start > 0)
            {
                await terminal.PauseAsync().ConfigureAwait(false);
            }

            if (!await terminal.PressAsync(DraftKey.PastLineEnd, Math.Min(40, total - start)).ConfigureAwait(false))
            {
                return false;
            }
        }

        return true;
    }
}
