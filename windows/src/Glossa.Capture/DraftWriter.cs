using System.Globalization;
using Glossa.Core;

namespace Glossa.Capture;

public sealed class DraftWriter
{
    private readonly FieldWriter _fieldWriter;
    private readonly IWritingKeySender _keys;
    private volatile bool _isWriting;

    public bool IsWriting => _isWriting;

    public DraftWriter(
        FieldWriter fieldWriter,
        IWritingKeySender? keys = null)
    {
        _fieldWriter = fieldWriter ?? throw new ArgumentNullException(nameof(fieldWriter));
        _keys = keys ?? new Win32WritingKeySender();
    }

    public async Task<WritingDraft?> ReadAsync(
        InputField field,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(field);

        if (!field.Facts.IsTerminal)
        {
            return field.Facts.Draft;
        }

        if (!await _fieldWriter.WaitForKeysReleasedAsync(ct).ConfigureAwait(false))
        {
            return null;
        }

        // WHY: Windows Terminal, Conhost, and accessible xterm read only the live visible viewport via UIA
        // with zero visual flash and zero clipboard touch. Never copy terminal scrollback into the clipboard.
        return await ReadTerminalDirectAsync(field, ct).ConfigureAwait(false);
    }

    public async Task<WriteResult> RewriteAsync(
        WritingDraft oldDraft,
        WritingDraft newDraft,
        InputField field,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(oldDraft);
        ArgumentNullException.ThrowIfNull(newDraft);
        ArgumentNullException.ThrowIfNull(field);

        if (_isWriting ||
            oldDraft.Pieces.Count != newDraft.Pieces.Count ||
            oldDraft.Equals(newDraft) ||
            !await _fieldWriter.WaitForKeysReleasedAsync(ct).ConfigureAwait(false) ||
            ct.IsCancellationRequested)
        {
            return WriteResult.Refused;
        }

        _isWriting = true;
        // WHY: Stopping halfway would leave the message deleted. Once writing starts it runs to the end, even after Escape.
        return await Task.Run(async () =>
        {
            try
            {
                if (!field.Facts.IsTerminal)
                {
                    return await RewriteRunsAsync(oldDraft, newDraft, field).ConfigureAwait(false);
                }

                if (!await field.VerifyStillFocusedAsync(CancellationToken.None).ConfigureAwait(false))
                {
                    return WriteResult.Refused;
                }

                // WHY: Verify clipboard snapshotting works before sending any destructive terminal clear/backspace keys.
                if (!_fieldWriter.CanPrepareClipboard())
                {
                    return WriteResult.Refused;
                }

                // WHY: The user may have kept typing while the engine answered, or while the caret moved.
                if (!await MoveToEndAsync(oldDraft, field).ConfigureAwait(false))
                {
                    return WriteResult.Refused;
                }

                var now = await ReadScreenAsync(field).ConfigureAwait(false);
                if (now is not null && now.Equals(oldDraft))
                {
                    return oldDraft.HasMarkers
                        ? await RewriteAroundMarkersAsync(oldDraft, newDraft, field).ConfigureAwait(false)
                        : await RewriteAllAsync(oldDraft, newDraft, field).ConfigureAwait(false);
                }

                return WriteResult.Refused;
            }
            finally
            {
                _isWriting = false;
            }
        }, CancellationToken.None).ConfigureAwait(false);
    }

    private async Task<WriteResult> RewriteAllAsync(
        WritingDraft oldDraft,
        WritingDraft newDraft,
        InputField field)
    {
        if (!_fieldWriter.CanPrepareClipboard() ||
            !await field.VerifyStillFocusedAsync(CancellationToken.None).ConfigureAwait(false))
        {
            return WriteResult.Refused;
        }

        var caretBeforeClear = await field.GetCaretRectAsync(CancellationToken.None).ConfigureAwait(false);

        // WHY: One Ctrl+U clears one row or joins a blank line. Extra presses do nothing in an empty box.
        if (!await PressCtrlUAsync(oldDraft.RowPresses, field).ConfigureAwait(false))
        {
            return WriteResult.Refused;
        }

        // WHY: The caret jumping back to the start must not look like the paste arriving.
        var isSettled = false;
        if (field.Facts.ReportsCaret && caretBeforeClear is not null)
        {
            for (int i = 0; i < 12 && !isSettled; i++)
            {
                var cur = await field.GetCaretRectAsync(CancellationToken.None).ConfigureAwait(false);
                isSettled = cur is not null && cur != caretBeforeClear;
                if (!isSettled)
                {
                    await Task.Delay(15, CancellationToken.None).ConfigureAwait(false);
                }
            }
        }

        // WHY: An empty Claude Code box shows a grey suggestion that plain text reads cannot tell from a draft.
        // Pasting clears the suggestion, so only the box after the paste can judge what happened.
        var typed = await TypeDraftAsync(newDraft, field, trustsCaret: isSettled).ConfigureAwait(false);
        var hasArrived = typed is WriteResult.Written or WriteResult.Sent;

        WritingDraft? now = null;
        WritingDraftOutcome? outcome = null;
        for (int attempt = 0; attempt < 10; attempt++)
        {
            if (attempt > 0)
            {
                await Task.Delay(60, CancellationToken.None).ConfigureAwait(false);
            }

            var seen = await ReadScreenAsync(field).ConfigureAwait(false);
            if (seen is null)
            {
                // WHY: English can grow past the visible box, which cannot be read back.
                if (typed == WriteResult.Written)
                {
                    return WriteResult.Written;
                }

                continue;
            }

            now = seen;
            outcome = seen.JudgeOutcome(oldDraft, newDraft);
            if (outcome == WritingDraftOutcome.Landed)
            {
                break;
            }
        }

        if (outcome == WritingDraftOutcome.Landed && !hasArrived && now?.HasMarkers == true)
        {
            outcome = WritingDraftOutcome.Mixed;
        }

        switch (outcome)
        {
            case WritingDraftOutcome.Landed:
                await PressCtrlEAsync(field).ConfigureAwait(false);
                return WriteResult.Written;

            case WritingDraftOutcome.Partial:
                if (now is not null &&
                    await MoveToEndAsync(now, field).ConfigureAwait(false) &&
                    await PressCtrlUAsync(now.RowPresses, field).ConfigureAwait(false))
                {
                    _ = await TypeDraftAsync(oldDraft, field).ConfigureAwait(false);
                }

                return WriteResult.Failed;

            // WHY: Codex brings back only the last cleared row with Ctrl+Y, so paste the original and use Ctrl+Y as fallback.
            case WritingDraftOutcome.Missing:
                var back = await TypeDraftAsync(oldDraft, field).ConfigureAwait(false);
                if (back is not (WriteResult.Written or WriteResult.Sent))
                {
                    await PressCtrlYAsync(field).ConfigureAwait(false);
                }

                return WriteResult.Failed;

            // WHY: The box may hold words the user just typed. Leave it untouched; the toast offers Copy Original.
            case WritingDraftOutcome.Mixed:
            case WritingDraftOutcome.Untouched:
                return WriteResult.Failed;

            default:
                return hasArrived ? typed : WriteResult.Failed;
        }
    }

    // WHY: Clearing the box would drop attached images. Walk back from the end and touch only the text between them.
    private async Task<WriteResult> RewriteAroundMarkersAsync(
        WritingDraft oldDraft,
        WritingDraft newDraft,
        InputField field)
    {
        if (!_fieldWriter.CanPrepareClipboard() ||
            !await field.VerifyStillFocusedAsync(CancellationToken.None).ConfigureAwait(false))
        {
            return WriteResult.Refused;
        }

        var firstChanged = -1;
        for (int i = 0; i < oldDraft.Pieces.Count; i++)
        {
            if (oldDraft.Pieces[i] != newDraft.Pieces[i])
            {
                firstChanged = i;
                break;
            }
        }

        if (firstChanged < 0)
        {
            return WriteResult.Refused;
        }

        // WHY: Terminals vary in how many Backspace/Left presses cross ZWJ or combining sequences; abort cleanly rather than eating an adjacent image marker.
        for (int i = firstChanged; i < oldDraft.Pieces.Count; i++)
        {
            if ((oldDraft.Pieces[i].IsText && HasAmbiguousCursorCluster(oldDraft.Pieces[i].Value)) ||
                (newDraft.Pieces[i].IsText && HasAmbiguousCursorCluster(newDraft.Pieces[i].Value)))
            {
                return WriteResult.Refused;
            }
        }

        var now = oldDraft;
        for (int index = oldDraft.Pieces.Count - 1; index >= firstChanged; index--)
        {
            var oldPiece = oldDraft.Pieces[index];
            var newPiece = newDraft.Pieces[index];
            if (!oldPiece.IsText || !newPiece.IsText)
            {
                if (!await StepOverMarkerAsync(field).ConfigureAwait(false))
                {
                    return WriteResult.Failed;
                }

                continue;
            }

            var written = oldPiece.Value;
            var after = newPiece.Value;
            var isLast = index == oldDraft.Pieces.Count - 1;
            var trailing = isLast ? 0 : CountTrailingWhitespace(written);

            if (string.Equals(written, after, StringComparison.Ordinal))
            {
                if (!await PressKeyAsync(NativeMethods.VK_LEFT, CountTextElements(written), field).ConfigureAwait(false))
                {
                    return WriteResult.Failed;
                }

                continue;
            }

            var core = written.Trim();
            if (!_fieldWriter.CanPrepareClipboard() ||
                !await PressKeyAsync(NativeMethods.VK_LEFT, trailing, field).ConfigureAwait(false) ||
                !await PressKeyAsync(NativeMethods.VK_BACK, CountTextElements(core), field).ConfigureAwait(false))
            {
                return WriteResult.Failed;
            }

            var before = now;
            now = now.WithPiece(index, WritingDraftPiece.Text(string.Empty));
            if (!await DeletesRestAsync(now, before, field).ConfigureAwait(false))
            {
                return WriteResult.Failed;
            }

            var emptied = now;
            var result = await TypeDraftAsync(new WritingDraft([WritingDraftPiece.Text(after.Trim())]), field).ConfigureAwait(false);
            now = now.WithPiece(index, WritingDraftPiece.Text(after));
            if (!await ReachesAsync(field, seen => seen.IsSame(now)).ConfigureAwait(false))
            {
                if (result != WriteResult.Written &&
                    (await ReadScreenAsync(field).ConfigureAwait(false))?.IsSame(emptied) == true)
                {
                    _ = await TypeDraftAsync(new WritingDraft([WritingDraftPiece.Text(core)]), field).ConfigureAwait(false);
                }

                return WriteResult.Failed;
            }

            if (index > firstChanged &&
                !await PressKeyAsync(NativeMethods.VK_LEFT, Math.Max(0, CountTextElements(after) - trailing), field).ConfigureAwait(false))
            {
                return WriteResult.Failed;
            }
        }

        await PressCtrlEAsync(field).ConfigureAwait(false);
        return WriteResult.Written;
    }

    // WHY: A slow redraw still shows the deleted text. Deleting again on that evidence would eat the image.
    private async Task<bool> DeletesRestAsync(WritingDraft goal, WritingDraft before, InputField field)
    {
        var currentBefore = before;
        WritingDraft? previous = null;

        for (int i = 0; i < 16; i++)
        {
            await Task.Delay(80, CancellationToken.None).ConfigureAwait(false);
            var now = await ReadScreenAsync(field).ConfigureAwait(false);
            if (now is null)
            {
                return false;
            }

            if (now.IsSame(goal))
            {
                return true;
            }

            var prev = previous;
            previous = now;
            if (!now.Equals(prev) || now.IsSame(currentBefore))
            {
                continue;
            }

            var rest = CountTextElements(WritingText.Plain(now.Text)) - CountTextElements(WritingText.Plain(goal.Text));
            var beforeDiff = CountTextElements(WritingText.Plain(currentBefore.Text)) - CountTextElements(WritingText.Plain(goal.Text));
            if (rest <= 0 || rest >= beforeDiff)
            {
                return false;
            }

            if (!await PressKeyAsync(NativeMethods.VK_BACK, rest, field).ConfigureAwait(false))
            {
                return false;
            }

            currentBefore = now;
            previous = null;
        }

        return false;
    }

    // WHY: Agents may keep an invisible space beside an image. The caret jumps many columns only when it crosses the image.
    private async Task<bool> StepOverMarkerAsync(InputField field)
    {
        var before = await GetSettledCaretAsync(field).ConfigureAwait(false);
        if (before is null)
        {
            return false;
        }

        for (int i = 0; i < 4; i++)
        {
            if (!await PressKeyAsync(NativeMethods.VK_LEFT, 1, field).ConfigureAwait(false))
            {
                return false;
            }

            var after = await GetSettledCaretAsync(field).ConfigureAwait(false);
            if (after is null)
            {
                return false;
            }

            if (after.Value.Y != before.Value.Y || before.Value.X - after.Value.X > Math.Max(before.Value.Width, 6) * 4)
            {
                return true;
            }

            before = after;
        }

        return false;
    }

    private static async Task<PixelRect?> GetSettledCaretAsync(InputField field)
    {
        await Task.Delay(120, CancellationToken.None).ConfigureAwait(false);
        var last = await field.GetCaretRectAsync(CancellationToken.None).ConfigureAwait(false);
        for (int i = 0; i < 12; i++)
        {
            await Task.Delay(50, CancellationToken.None).ConfigureAwait(false);
            var now = await field.GetCaretRectAsync(CancellationToken.None).ConfigureAwait(false);
            if (now == last)
            {
                return now;
            }

            last = now;
        }

        return null;
    }

    private async Task<WriteResult> RewriteRunsAsync(WritingDraft oldDraft, WritingDraft newDraft, InputField field)
    {
        if (!await field.IsUnchangedAsync(CancellationToken.None).ConfigureAwait(false))
        {
            return WriteResult.Refused;
        }

        var changed = false;
        for (int index = oldDraft.Pieces.Count - 1; index >= 0; index--)
        {
            if (oldDraft.Pieces[index] == newDraft.Pieces[index])
            {
                continue;
            }

            if (!oldDraft.Pieces[index].IsText || !newDraft.Pieces[index].IsText)
            {
                return changed ? WriteResult.Failed : WriteResult.Refused;
            }

            var run = await field.TrySelectRunAsync(oldDraft.Pieces[index].Value, index, CancellationToken.None).ConfigureAwait(false);
            if (run is null)
            {
                return changed ? WriteResult.Failed : WriteResult.Refused;
            }

            var result = await _fieldWriter.ReplaceAsync(newDraft.Pieces[index].Value, run, wholeField: false, CancellationToken.None).ConfigureAwait(false);
            // WHY: ReplaceAsync returns when text lands; wait for clipboard restore to finish before selecting the next run.
            await _fieldWriter.ExclusivelyAsync(() => Task.CompletedTask).ConfigureAwait(false);
            if (result != WriteResult.Written)
            {
                return changed ? WriteResult.Failed : result;
            }

            changed = true;
        }

        return changed ? WriteResult.Written : WriteResult.Refused;
    }

    private async Task<WriteResult> TypeDraftAsync(WritingDraft draft, InputField field, bool trustsCaret = false)
    {
        var result = WriteResult.Refused;
        foreach (var part in draft.PasteParts)
        {
            result = await _fieldWriter.TypeIntoTerminalAsync(part, field, trustsCaret, CancellationToken.None).ConfigureAwait(false);
            if (result is not (WriteResult.Written or WriteResult.Sent))
            {
                break;
            }
        }

        return result;
    }

    // WHY: Deleting starts at the caret. From an earlier line it would run into an image. Both keys do nothing at the end.
    private async Task<bool> MoveToEndAsync(WritingDraft draft, InputField field)
    {
        for (int i = 0; i < draft.RowPresses; i++)
        {
            if (!await PressCtrlEAsync(field).ConfigureAwait(false) ||
                !await PressKeyAsync(NativeMethods.VK_RIGHT, 1, field).ConfigureAwait(false))
            {
                return false;
            }
        }

        return await PressCtrlEAsync(field).ConfigureAwait(false);
    }

    private static Task<WritingDraft?> ReadScreenAsync(InputField field) =>
        ReadTerminalDirectAsync(field, CancellationToken.None);

    private static async Task<WritingDraft?> ReadTerminalDirectAsync(InputField field, CancellationToken ct)
    {
        var raw = await field.TryReadTerminalScreenDirectAsync(ct).ConfigureAwait(false);
        return raw is { } data
            ? WritingDraft.TryParseTerminalScreen(data.ScreenText, data.Columns)
            : null;
    }

    private static async Task<bool> ReachesAsync(InputField field, Func<WritingDraft, bool> goal)
    {
        for (int i = 0; i < 10; i++)
        {
            await Task.Delay(60, CancellationToken.None).ConfigureAwait(false);
            var now = await ReadScreenAsync(field).ConfigureAwait(false);
            if (now is not null && goal(now))
            {
                return true;
            }
        }

        return false;
    }

    private async Task<bool> PressCtrlEAsync(InputField field)
    {
        if (!await field.VerifyStillFocusedAsync(CancellationToken.None).ConfigureAwait(false))
        {
            return false;
        }

        _keys.SendCtrlE();
        return true;
    }

    private async Task<bool> PressCtrlUAsync(int times, InputField field)
    {
        for (int remaining = times; remaining > 0;)
        {
            if (!await field.VerifyStillFocusedAsync(CancellationToken.None).ConfigureAwait(false))
            {
                return false;
            }

            int batch = Math.Min(remaining, 4);
            _keys.SendCtrlU(batch);
            remaining -= batch;
        }

        return true;
    }

    private async Task<bool> PressCtrlYAsync(InputField field)
    {
        if (!await field.VerifyStillFocusedAsync(CancellationToken.None).ConfigureAwait(false))
        {
            return false;
        }

        _keys.SendCtrlY();
        return true;
    }

    private async Task<bool> PressKeyAsync(ushort vk, int times, InputField field)
    {
        for (int remaining = times; remaining > 0;)
        {
            if (!await field.VerifyStillFocusedAsync(CancellationToken.None).ConfigureAwait(false))
            {
                return false;
            }

            int batch = Math.Min(remaining, 8);
            _keys.SendKey(vk, batch);
            remaining -= batch;
        }

        return true;
    }

    internal static int CountTextElements(string text) =>
        string.IsNullOrEmpty(text) ? 0 : new StringInfo(text).LengthInTextElements;

    internal static bool HasAmbiguousCursorCluster(string text)
    {
        if (string.IsNullOrEmpty(text))
        {
            return false;
        }

        var enumerator = StringInfo.GetTextElementEnumerator(text);
        while (enumerator.MoveNext())
        {
            var element = enumerator.GetTextElement();
            if (element.EnumerateRunes().Count() > 1)
            {
                return true;
            }
        }

        return false;
    }

    private static int CountTrailingWhitespace(string text)
    {
        var count = 0;
        for (int i = text.Length - 1; i >= 0 && char.IsWhiteSpace(text[i]); i--)
        {
            count++;
        }

        return count;
    }
}
