using Glossa.Core;

namespace Glossa.Capture;

public enum WriteResult
{
    Written,
    Sent,
    Refused,
    Failed,
}

public interface IWritingKeySender
{
    bool AreHeldKeysReleased();
    void SendCtrlA();
    void SendCtrlV();
    void SendCtrlShiftV();
    void SendShiftInsert();
    void SendCtrlE();
    void SendCtrlK(int repeat = 1);
    void SendCtrlU(int repeat = 1);
    void SendCtrlY();
    void SendKey(ushort vk, int repeat = 1);
}

public sealed class Win32WritingKeySender : IWritingKeySender
{
    private readonly Win32KeyboardInputSender _sender = new();

    public bool AreHeldKeysReleased() => Win32KeyboardInputSender.AreHeldKeysReleased();
    public void SendCtrlA() => _sender.SendCleanCtrlA();
    public void SendCtrlV() => _sender.SendCleanCtrlV();
    public void SendCtrlShiftV() => _sender.SendCleanCtrlShiftV();
    public void SendShiftInsert() => _sender.SendCleanShiftInsert();
    public void SendCtrlE() => _sender.SendCleanCtrlE();
    public void SendCtrlK(int repeat = 1) => _sender.SendCleanCtrlK(repeat);
    public void SendCtrlU(int repeat = 1) => _sender.SendCleanCtrlKey(0x55, repeat);
    public void SendCtrlY() => _sender.SendCleanCtrlY();
    public void SendKey(ushort vk, int repeat = 1) => _sender.SendCleanKey(vk, repeat);
}

public sealed class FieldWriter : IDisposable
{
    public const int QuietPeriodMs = 200;
    public const int EarliestRestoreMs = 300;
    public const int EarlyReadDelayMs = 1000;
    public const int LatestRestoreMs = 8000;

    private readonly SemaphoreSlim _exclusiveGate = new(1, 1);
    private readonly IPasteOfferBoard _board;
    private readonly IWritingKeySender _keys;
    private readonly bool _ownsBoard;
    private readonly object _activeTasksLock = new();
    private readonly HashSet<Task> _activeTasks = [];
    private readonly CancellationTokenSource _shutdownCts = new();
    private int _disposed;

    public FieldWriter(IPasteOfferBoard? board = null, IWritingKeySender? keys = null)
    {
        _ownsBoard = board is null;
        _board = board ?? new Win32DelayedPasteOfferBoard();
        _keys = keys ?? new Win32WritingKeySender();
    }

    // WHY: Verify clipboard snapshotting works before destructive terminal edits delete user text.
    internal bool CanPrepareClipboard() => _board.TryCaptureSnapshot() is not null;

    public Task WaitForIdleAsync()
    {
        Task[] snapshot;
        lock (_activeTasksLock)
        {
            snapshot = [.. _activeTasks];
        }

        return snapshot.Length == 0 ? Task.CompletedTask : Task.WhenAll(snapshot);
    }

    public Task FlushAndWaitForIdleAsync()
    {
        try
        {
            _shutdownCts.Cancel();
        }
        catch (ObjectDisposedException)
        {
        }

        return WaitForIdleAsync();
    }

    private Task TrackTask(Task task)
    {
        lock (_activeTasksLock)
        {
            _activeTasks.Add(task);
        }

        _ = task.ContinueWith(
            (t, state) =>
            {
                var self = (FieldWriter)state!;
                lock (self._activeTasksLock)
                {
                    self._activeTasks.Remove(t);
                }
            },
            this,
            CancellationToken.None,
            TaskContinuationOptions.ExecuteSynchronously,
            TaskScheduler.Default);

        return task;
    }

    private Task<T> TrackTask<T>(Task<T> task)
    {
        _ = TrackTask((Task)task);
        return task;
    }

    internal async Task ExclusivelyAsync(Func<Task> action)
    {
        await _exclusiveGate.WaitAsync(CancellationToken.None).ConfigureAwait(false);
        try
        {
            await action().ConfigureAwait(false);
        }
        finally
        {
            _exclusiveGate.Release();
        }
    }

    internal async Task<T> ExclusivelyAsync<T>(Func<Task<T>> action)
    {
        await _exclusiveGate.WaitAsync(CancellationToken.None).ConfigureAwait(false);
        try
        {
            return await action().ConfigureAwait(false);
        }
        finally
        {
            _exclusiveGate.Release();
        }
    }

    public async Task<WriteResult> PasteAsync(
        string text,
        InputField field,
        Action revealTarget,
        Func<bool>? isGlossaFocused = null,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(field);
        ArgumentNullException.ThrowIfNull(revealTarget);

        // WHY: Without bracketed paste, a raw shell runs every line it receives.
        var trimmed = text.Trim('\r', '\n');
        if (string.IsNullOrEmpty(trimmed) ||
            (field.Facts.IsTerminal && (trimmed.Contains('\n') || trimmed.Contains('\r'))))
        {
            return WriteResult.Refused;
        }

        var formatted = FormatForField(trimmed, field.Facts);
        return await TrackTask(ExclusivelyAsync(async () =>
        {
            if (!await WaitForKeysReleasedAsync(ct).ConfigureAwait(false) || ct.IsCancellationRequested)
            {
                return WriteResult.Refused;
            }

            revealTarget();
            if (!await WaitForFocusSettleAsync(field, isGlossaFocused).ConfigureAwait(false))
            {
                return WriteResult.Refused;
            }

            return await PostToFieldAsync(
                formatted,
                field,
                isReady: () => field.IsReadyForPasteAsync(ct),
                ct: ct).ConfigureAwait(false);
        })).ConfigureAwait(false);
    }

    // WHY: The user waits for the text, not for clipboard restoration. Answer as soon as the English lands
    // so they can keep typing right away, while restoring the clipboard safely in the background.
    public async Task<WriteResult> ReplaceAsync(
        string text,
        InputField field,
        bool wholeField,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(field);

        var formatted = FormatForField(text, field.Facts);
        var firstAnswer = new TaskCompletionSource<WriteResult>(TaskCreationOptions.RunContinuationsAsynchronously);
        var workCts = new CancellationTokenSource();
        var reg = ct.CanBeCanceled
            ? ct.Register(static state => ((CancellationTokenSource)state!).Cancel(), workCts)
            : default;

        var backgroundTask = Task.Run(async () =>
        {
            try
            {
                var result = await OverwriteAsync(
                    formatted,
                    field,
                    wholeField,
                    onLanded: () =>
                    {
                        reg.Dispose();
                        firstAnswer.TrySetResult(WriteResult.Written);
                    },
                    ct: workCts.Token).ConfigureAwait(false);
                firstAnswer.TrySetResult(result);
            }
            catch
            {
                firstAnswer.TrySetResult(WriteResult.Failed);
            }
            finally
            {
                reg.Dispose();
                workCts.Dispose();
            }
        }, CancellationToken.None);

        _ = TrackTask(backgroundTask);
        return await firstAnswer.Task.ConfigureAwait(false);
    }

    // WHY: Only for a terminal message box that was just recognized. Bracketed paste takes multiple lines safely.
    internal async Task<WriteResult> TypeIntoTerminalAsync(
        string text,
        InputField field,
        bool trustsCaret = false,
        CancellationToken ct = default,
        Func<bool>? isUntouched = null)
    {
        var lfText = text.Replace("\r\n", "\n", StringComparison.Ordinal).Replace('\r', '\n');
        return await TrackTask(ExclusivelyAsync(async () =>
        {
            if (isUntouched?.Invoke() == false)
            {
                return WriteResult.Failed;
            }

            var caretBefore = await field.GetCaretRectAsync(ct).ConfigureAwait(false);
            return await PostCoreAsync(
                text: lfText,
                before: string.Empty,
                readable: false,
                targetProcessId: field.ProcessId,
                board: _board,
                isReady: async () => (isUntouched?.Invoke() != false) &&
                                     await field.VerifyStillFocusedAsync(ct).ConfigureAwait(false) &&
                                     (isUntouched?.Invoke() != false),
                postPaste: () => SendTerminalPaste(field.Facts.TerminalKind),
                readValue: async () =>
                {
                    if (_board.LastReadAtMs is null)
                    {
                        return string.Empty;
                    }

                    var caretNow = await field.GetCaretRectAsync(CancellationToken.None).ConfigureAwait(false);
                    return caretBefore is not null && caretNow is not null && caretNow != caretBefore
                        ? lfText
                        : string.Empty;
                },
                endsOnLanding: trustsCaret && field.Facts.ReportsCaret,
                canSendPaste: isUntouched,
                shutdownToken: _shutdownCts.Token).ConfigureAwait(false);
        })).ConfigureAwait(false);
    }

    internal async Task<bool> WaitForKeysReleasedAsync(CancellationToken ct = default)
    {
        for (int i = 0; i < 200; i++)
        {
            if (_keys.AreHeldKeysReleased())
            {
                return true;
            }

            try
            {
                await Task.Delay(5, ct).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                return false;
            }
        }

        return false;
    }

    private async Task<WriteResult> OverwriteAsync(
        string text,
        InputField field,
        bool wholeField,
        Action onLanded,
        CancellationToken ct)
    {
        return await ExclusivelyAsync(async () =>
        {
            if (!await WaitForKeysReleasedAsync(ct).ConfigureAwait(false) ||
                !field.IsFrontmost() ||
                !await field.IsUnchangedAsync(ct).ConfigureAwait(false) ||
                !await field.VerifyStillFocusedAsync(ct).ConfigureAwait(false) ||
                ct.IsCancellationRequested)
            {
                return WriteResult.Refused;
            }

            if (wholeField)
            {
                bool selectedAll = false;
                bool triedPatternFirst = false;
                // WHY: Synchronous EM_SETSEL on classic Win32 Edit avoids a keyboard round-trip and lands in <1 ms.
                if (field.Facts.IsClassicWin32Edit)
                {
                    triedPatternFirst = true;
                    if (await field.TrySelectAllViaPatternAsync(ct).ConfigureAwait(false))
                    {
                        selectedAll = await SelectsEverythingAsync(field, tries: 3, ct, checkImmediately: true).ConfigureAwait(false);
                    }
                }

                if (!selectedAll)
                {
                    // WHY: Focus (including switching to another window/control in the same process) or cancellation can change during awaits;
                    // re-verify unchanged state and live control focus right before sending Ctrl+A.
                    if (triedPatternFirst &&
                        (ct.IsCancellationRequested ||
                         !field.IsFrontmost() ||
                         !await field.IsUnchangedAsync(ct).ConfigureAwait(false)))
                    {
                        await UndoSelectionAsync(field).ConfigureAwait(false);
                        return WriteResult.Refused;
                    }

                    if (ct.IsCancellationRequested ||
                        !field.IsFrontmost() ||
                        !await field.VerifyStillFocusedAsync(ct).ConfigureAwait(false) ||
                        ct.IsCancellationRequested)
                    {
                        await UndoSelectionAsync(field).ConfigureAwait(false);
                        return WriteResult.Refused;
                    }

                    _keys.SendCtrlA();
                    selectedAll = await SelectsEverythingAsync(field, tries: 14, ct, checkImmediately: false).ConfigureAwait(false);
                }

                if (!selectedAll && !field.Facts.IsClassicWin32Edit &&
                    !ct.IsCancellationRequested &&
                    field.IsFrontmost() &&
                    await field.VerifyStillFocusedAsync(ct).ConfigureAwait(false) &&
                    await field.TrySelectAllViaPatternAsync(ct).ConfigureAwait(false))
                {
                    selectedAll = await SelectsEverythingAsync(field, tries: 6, ct, checkImmediately: true).ConfigureAwait(false);
                }

                if (!selectedAll)
                {
                    await UndoSelectionAsync(field).ConfigureAwait(false);
                    return WriteResult.Refused;
                }
            }

            var result = await PostToFieldAsync(
                text,
                field,
                isReady: async () => wholeField
                    ? await SelectsEverythingAsync(field, tries: 1, ct, checkImmediately: true).ConfigureAwait(false)
                    : await field.IsUnchangedAsync(ct).ConfigureAwait(false),
                onLanded: onLanded,
                ct: ct).ConfigureAwait(false);

            if (wholeField && result is WriteResult.Refused or WriteResult.Failed)
            {
                await UndoSelectionAsync(field).ConfigureAwait(false);
            }

            return result;
        }).ConfigureAwait(false);
    }

    private async Task<WriteResult> PostToFieldAsync(
        string text,
        InputField field,
        Func<Task<bool>> isReady,
        Action? onLanded = null,
        CancellationToken ct = default)
    {
        var beforeValue = field.Facts.Value;
        var useCaretWindow = false;
        Func<Task<string?>> readValue = () => field.ReadCurrentValueAsync(CancellationToken.None);

        // WHY: In documents truncated past MaxReadCharacters, selections beyond 16,384 chars cannot change DocumentRange.GetText(16384);
        // capture and poll a TextPattern window around the live caret (sizing lookback to the full translation) and require occurrence count growth.
        if (!field.Facts.IsTerminal && field.Facts.IsValueTruncated)
        {
            var lookback = Math.Max(128, Math.Max(text.Length, field.Facts.SelectedText?.Length ?? 0) + 64);
            var windowBefore = await field.ReadCaretWindowAsync(lookback, ct).ConfigureAwait(false);
            if (windowBefore is not null)
            {
                beforeValue = windowBefore;
                useCaretWindow = true;
                readValue = () => field.ReadCaretWindowAsync(lookback, CancellationToken.None);
            }
        }

        return await PostCoreAsync(
            text: text,
            before: beforeValue,
            // WHY: Non-terminal replacements have no secondary screen verifier; keep readable=true so a clipboard manager reading WM_RENDERFORMAT cannot falsely report success on long docs.
            readable: !field.Facts.IsTerminal,
            targetProcessId: field.ProcessId,
            board: _board,
            isReady: async () => !ct.IsCancellationRequested &&
                                 field.IsFrontmost() &&
                                 await isReady().ConfigureAwait(false) &&
                                 await field.VerifyStillFocusedAsync(ct).ConfigureAwait(false),
            postPaste: () =>
            {
                if (field.Facts.IsTerminal)
                {
                    SendTerminalPaste(field.Facts.TerminalKind);
                }
                else
                {
                    _keys.SendCtrlV();
                }
            },
            readValue: readValue,
            onLanded: onLanded,
            requireAdditionalOccurrence: useCaretWindow,
            shutdownToken: _shutdownCts.Token).ConfigureAwait(false);
    }

    public static async Task<WriteResult> PostCoreAsync(
        string text,
        string? before,
        bool readable,
        uint targetProcessId,
        IPasteOfferBoard board,
        Func<Task<bool>> isReady,
        Action postPaste,
        Func<Task<string?>> readValue,
        Action? onLanded = null,
        bool endsOnLanding = false,
        Func<bool>? canSendPaste = null,
        bool requireAdditionalOccurrence = false,
        Func<long>? nowMsProvider = null,
        Func<int, Task>? delayMsAsync = null,
        CancellationToken shutdownToken = default)
    {
        var nowMs = nowMsProvider ?? (() => Environment.TickCount64);
        var delayAsync = delayMsAsync ?? (ms => Task.Delay(ms, CancellationToken.None));

        var seq0 = board.SequenceNumber;
        // WHY: Without a complete snapshot of the clipboard, restoring it would lose what the user copied.
        var original = board.TryCaptureSnapshot();
        if (original is null)
        {
            return WriteResult.Refused;
        }

        // WHY: Snapshotting a large clipboard takes time, and the user may have moved elsewhere meanwhile.
        if (!await isReady().ConfigureAwait(false) || board.SequenceNumber != seq0 || canSendPaste?.Invoke() == false)
        {
            return WriteResult.Refused;
        }

        if (!board.OfferText(text, seq0, out bool mutatedClipboard, targetProcessId))
        {
            if (mutatedClipboard && board.IsOfferStillOwned)
            {
                _ = board.TryRestoreOwnedSnapshot(original);
            }

            board.ClearOffer();
            return WriteResult.Refused;
        }

        // WHY: Re-check right before injecting the paste shortcut so late user input never gets overwritten; restore clipboard cleanly.
        if (canSendPaste?.Invoke() == false)
        {
            if (board.IsOfferStillOwned)
            {
                _ = board.TryRestoreOwnedSnapshot(original);
            }

            board.ClearOffer();
            return WriteResult.Failed;
        }

        var postedMs = nowMs();
        postPaste();

        var landed = false;
        // WHY: A fixed delay can restore the clipboard before a busy app reads it, pasting the user's old text instead.
        // Poll tightly before landing so the user sees the English immediately, then relax once only background restore remains.
        while (nowMs() - postedMs < LatestRestoreMs && board.IsOfferStillOwned)
        {
            var stepMs = !landed && (readable || endsOnLanding) ? 8 : 25;
            await delayAsync(stepMs).ConfigureAwait(false);

            if ((readable || endsOnLanding) && !landed)
            {
                var currentValue = await readValue().ConfigureAwait(false);
                landed = Lands(text, before, currentValue, requireAdditionalOccurrence);
                if (landed)
                {
                    onLanded?.Invoke();
                    if (endsOnLanding)
                    {
                        break;
                    }
                }
            }

            var elapsed = nowMs() - postedMs;
            if (shutdownToken.IsCancellationRequested && (landed || board.LastReadAtMs is not null || elapsed >= 600))
            {
                break;
            }

            if (elapsed < EarliestRestoreMs)
            {
                continue;
            }

            var readAt = board.LastReadAtMs;
            if (readAt is null)
            {
                if (landed)
                {
                    break;
                }

                continue;
            }

            var readerPid = board.LastReaderProcessId;
            var readByOtherProcess = targetProcessId != 0 && readerPid != 0 && readerPid != targetProcessId;

            if (landed && nowMs() - readAt.Value >= QuietPeriodMs)
            {
                break;
            }

            // WHY: Windows renders a delayed format once and caches it. A clipboard manager (e.g. CopyQ) can trigger
            // that render before the target app pastes, so hold the clipboard through EarlyReadDelayMs when that happens.
            var readAfterPost = readAt.Value >= postedMs && !readByOtherProcess;
            if (readAfterPost ? (nowMs() - readAt.Value >= QuietPeriodMs) : (elapsed >= EarlyReadDelayMs))
            {
                if (!readable || elapsed >= EarlyReadDelayMs)
                {
                    break;
                }
            }
        }

        if (board.IsOfferStillOwned)
        {
            _ = board.TryRestoreOwnedSnapshot(original);
        }

        board.ClearOffer();

        if (landed)
        {
            return WriteResult.Written;
        }

        if (readable && before is not null)
        {
            return WriteResult.Failed;
        }

        return board.LastReadAtMs is null ? WriteResult.Failed : WriteResult.Sent;
    }

    public static bool Lands(string text, string? before, string? now, bool requireAdditionalOccurrence = false)
    {
        if (now is null || string.Equals(now, before, StringComparison.Ordinal))
        {
            return false;
        }

        var expectedPlain = WritingText.Plain(text);
        if (expectedPlain.Length == 0)
        {
            return false;
        }

        var nowPlain = WritingText.Plain(now);
        if (!nowPlain.Contains(expectedPlain, StringComparison.Ordinal))
        {
            return false;
        }

        // WHY: In caret-window mode on truncated docs, collapsing a selection next to existing matching text (e.g., "Hello你好")
        // can shift window boundaries without pasting; require the occurrence count of the translation to strictly increase.
        if (requireAdditionalOccurrence && before is not null)
        {
            var beforePlain = WritingText.Plain(before);
            return CountPlainOccurrences(nowPlain, expectedPlain) > CountPlainOccurrences(beforePlain, expectedPlain);
        }

        return true;
    }

    private static int CountPlainOccurrences(string haystack, string needle)
    {
        var count = 0;
        var index = 0;
        while ((index = haystack.IndexOf(needle, index, StringComparison.Ordinal)) >= 0)
        {
            count++;
            index += needle.Length;
        }

        return count;
    }

    private void SendTerminalPaste(TerminalKind kind)
    {
        switch (kind)
        {
            case TerminalKind.WindowsTerminal:
            case TerminalKind.Conhost:
            case TerminalKind.Alacritty:
            case TerminalKind.WezTerm:
                _keys.SendCtrlShiftV();
                break;
            case TerminalKind.Mintty:
                _keys.SendShiftInsert();
                break;
            default:
                _keys.SendCtrlV();
                break;
        }
    }

    private static string FormatForField(string text, InputFieldFacts facts)
    {
        var lf = text.Replace("\r\n", "\n", StringComparison.Ordinal).Replace('\r', '\n');
        // WHY: Classic Win32 multiline Edit/RichEdit controls require CRLF to display line breaks,
        // while terminals must receive LF-only so bracketed paste never interprets CR as Enter.
        return facts.IsClassicWin32Edit && !facts.IsTerminal
            ? lf.Replace("\n", "\r\n", StringComparison.Ordinal)
            : lf;
    }

    private static async Task<bool> WaitForFocusSettleAsync(InputField field, Func<bool>? isGlossaFocused)
    {
        for (int i = 0; i < 20; i++)
        {
            if (isGlossaFocused?.Invoke() != true &&
                field.IsFrontmost() &&
                await field.IsStillFocusedAsync(CancellationToken.None).ConfigureAwait(false))
            {
                return true;
            }

            if (i == 0 && field.WindowHwnd != 0)
            {
                _ = NativeMethods.SetForegroundWindow(field.WindowHwnd);
            }

            await Task.Delay(15, CancellationToken.None).ConfigureAwait(false);
        }

        return false;
    }

    private static async Task<bool> SelectsEverythingAsync(
        InputField field,
        int tries,
        CancellationToken ct,
        bool checkImmediately = false)
    {
        var expected = WritingText.Plain(field.Facts.Value);
        for (int i = 0; i < tries; i++)
        {
            if (i > 0 || !checkImmediately)
            {
                // WHY: Fast editors apply Ctrl+A within 3-8 ms; start tight and back off to 25 ms for slower Electron windows.
                var delayMs = i switch
                {
                    0 => 4,
                    1 => 8,
                    2 => 12,
                    3 => 18,
                    _ => 25,
                };
                await Task.Delay(delayMs, CancellationToken.None).ConfigureAwait(false);
            }

            if (ct.IsCancellationRequested)
            {
                return false;
            }

            var now = await field.CurrentAsync(ct).ConfigureAwait(false);
            if (now is null)
            {
                return false;
            }

            if (string.Equals(now.Facts.Value, field.Facts.Value, StringComparison.Ordinal) &&
                now.Facts.HasAttachments == field.Facts.HasAttachments &&
                !string.IsNullOrEmpty(now.Facts.SelectedText) &&
                string.Equals(WritingText.Plain(now.Facts.SelectedText), expected, StringComparison.Ordinal))
            {
                return true;
            }
        }

        return false;
    }

    // WHY: Leaving everything selected would let the next key the user types erase the field.
    private async Task UndoSelectionAsync(InputField field)
    {
        var now = await field.CurrentAsync(CancellationToken.None).ConfigureAwait(false);
        if (now is null || (now.Facts.SelectionLength ?? 1) <= 0)
        {
            return;
        }

        if (field.Facts.SelectionStart is { } start && field.Facts.SelectionLength is { } len)
        {
            if (await field.TrySelectRangeAsync(start, len, CancellationToken.None).ConfigureAwait(false))
            {
                await Task.Delay(40, CancellationToken.None).ConfigureAwait(false);
                var after = await field.CurrentAsync(CancellationToken.None).ConfigureAwait(false);
                if (after?.Facts.SelectionStart == start && after.Facts.SelectionLength == len)
                {
                    return;
                }
            }
        }

        if (field.IsFrontmost())
        {
            _keys.SendKey(NativeMethods.VK_RIGHT);
        }
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0)
        {
            return;
        }

        try
        {
            _shutdownCts.Cancel();
        }
        catch (ObjectDisposedException)
        {
        }

        if (_ownsBoard && _board is IDisposable disposable)
        {
            disposable.Dispose();
        }

        _shutdownCts.Dispose();
        _exclusiveGate.Dispose();
    }
}
