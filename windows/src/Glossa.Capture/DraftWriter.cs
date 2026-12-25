using System.Runtime.InteropServices;
using Glossa.Core;

namespace Glossa.Capture;

// WHY: Abstract global keyboard/mouse touch detection so terminal rewrites abort immediately when the user types or clicks.
public interface IUserInputAbortMonitor : IDisposable
{
    bool IsUntouched { get; }
}

internal sealed class Win32UserInputAbortMonitor : IUserInputAbortMonitor
{
    private readonly Func<int, NativeMethods.LowLevelKeyboardProc, nint> _installHook;
    private readonly Action<nint> _removeHook;
    private readonly Thread? _hookThread;
    private readonly ManualResetEventSlim _ready = new(false);
    private volatile bool _isArmed;
    private volatile bool _isUntouched = true;
    private volatile bool _cancelledBeforeInit;
    private volatile uint _threadId;
    private int _disposed;

    // WHY: Treat monitor as touched unless both keyboard and mouse hooks installed and signaled ready within the timeout.
    public bool IsUntouched => _isArmed && _isUntouched;

    public Win32UserInputAbortMonitor()
        : this(
            installHook: static (idHook, proc) => NativeMethods.SetWindowsHookExW(idHook, proc, NativeMethods.GetModuleHandleW(null), 0),
            removeHook: static h => _ = NativeMethods.UnhookWindowsHookEx(h),
            readyTimeoutMs: 250)
    {
    }

    internal Win32UserInputAbortMonitor(
        Func<int, NativeMethods.LowLevelKeyboardProc, nint> installHook,
        Action<nint> removeHook,
        int readyTimeoutMs = 250)
    {
        _installHook = installHook;
        _removeHook = removeHook;
        if (!OperatingSystem.IsWindows())
        {
            return;
        }

        _hookThread = new Thread(RunMessageLoop)
        {
            IsBackground = true,
            Name = "Glossa.DraftUserAbortHook",
        };
        _hookThread.Start();
        if (!_ready.Wait(TimeSpan.FromMilliseconds(Math.Max(1, readyTimeoutMs))))
        {
            // WHY: Refuse destructive terminal edits if the abort hook failed to arm in time; also tear down once the thread finishes init.
            _cancelledBeforeInit = true;
            _isArmed = false;
            var tid = _threadId;
            if (tid != 0)
            {
                _ = NativeMethods.PostThreadMessageW(tid, NativeMethods.WM_QUIT, 0, 0);
            }
        }
    }

    private void RunMessageLoop()
    {
        _threadId = NativeMethods.GetCurrentThreadId();
        NativeMethods.LowLevelKeyboardProc kbdProc = OnKeyboardEvent;
        NativeMethods.LowLevelKeyboardProc mouseProc = OnMouseEvent;
        nint kbdHook = 0;
        nint mouseHook = 0;

        try
        {
            if (_cancelledBeforeInit || Volatile.Read(ref _disposed) != 0)
            {
                _ready.Set();
                return;
            }

            kbdHook = _installHook(NativeMethods.WH_KEYBOARD_LL, kbdProc);
            if (kbdHook != 0)
            {
                mouseHook = _installHook(NativeMethods.WH_MOUSE_LL, mouseProc);
            }

            bool armed = kbdHook != 0 && mouseHook != 0 && !_cancelledBeforeInit && Volatile.Read(ref _disposed) == 0;
            _isArmed = armed;
            _ready.Set();
            if (!armed)
            {
                return;
            }

            while (NativeMethods.GetMessageW(out var msg, 0, 0, 0) > 0)
            {
                if (msg.message == NativeMethods.WM_QUIT)
                {
                    break;
                }

                NativeMethods.TranslateMessage(ref msg);
                NativeMethods.DispatchMessageW(ref msg);
            }
        }
        finally
        {
            _isArmed = false;
            if (kbdHook != 0)
            {
                _removeHook(kbdHook);
            }

            if (mouseHook != 0)
            {
                _removeHook(mouseHook);
            }

            _ready.Set();
            GC.KeepAlive(kbdProc);
            GC.KeepAlive(mouseProc);
        }
    }

    private nint OnKeyboardEvent(int nCode, nuint wParam, nint lParam)
    {
        if (nCode == NativeMethods.HC_ACTION &&
            (wParam == NativeMethods.WM_KEYDOWN || wParam == NativeMethods.WM_SYSKEYDOWN))
        {
            var info = Marshal.PtrToStructure<NativeMethods.KBDLLHOOKSTRUCT>(lParam);
            if (info.dwExtraInfo != Win32KeyboardInputSender.SelfInjectedExtraInfo)
            {
                _isUntouched = false;
            }
        }

        return NativeMethods.CallNextHookEx(0, nCode, wParam, lParam);
    }

    private nint OnMouseEvent(int nCode, nuint wParam, nint lParam)
    {
        if (nCode == NativeMethods.HC_ACTION &&
            wParam is NativeMethods.WM_LBUTTONDOWN or NativeMethods.WM_RBUTTONDOWN or NativeMethods.WM_MBUTTONDOWN or NativeMethods.WM_XBUTTONDOWN)
        {
            var info = Marshal.PtrToStructure<NativeMethods.MSLLHOOKSTRUCT>(lParam);
            if (info.dwExtraInfo != Win32KeyboardInputSender.SelfInjectedExtraInfo)
            {
                _isUntouched = false;
            }
        }

        return NativeMethods.CallNextHookEx(0, nCode, wParam, lParam);
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0)
        {
            return;
        }

        var tid = _threadId;
        if (tid != 0)
        {
            _ = NativeMethods.PostThreadMessageW(tid, NativeMethods.WM_QUIT, 0, 0);
        }

        if (_hookThread is { IsAlive: true })
        {
            _hookThread.Join(TimeSpan.FromMilliseconds(200));
        }

        _ready.Dispose();
    }
}

public sealed class DraftWriter
{
    private const int KeyBurstLimit = 16;
    private const int KeyBurstPauseMs = 40;

    private readonly FieldWriter _fieldWriter;
    private readonly IWritingKeySender _keys;
    private readonly Func<IUserInputAbortMonitor> _createAbortMonitor;
    private volatile bool _isWriting;

    public bool IsWriting => _isWriting;

    public DraftWriter(
        FieldWriter fieldWriter,
        IWritingKeySender? keys = null,
        Func<IUserInputAbortMonitor>? createAbortMonitor = null)
    {
        _fieldWriter = fieldWriter ?? throw new ArgumentNullException(nameof(fieldWriter));
        _keys = keys ?? new Win32WritingKeySender();
        _createAbortMonitor = createAbortMonitor ?? (() => new Win32UserInputAbortMonitor());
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

        // WHY: Windows Terminal, Conhost, and accessible xterm read the live visible viewport via UIA in ~2 ms
        // with zero visual flash and zero clipboard touch. Scrolled drafts fall back to PagedDraft via UIA.
        return await ReadScreenAsync(field, ct).ConfigureAwait(false);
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

                // WHY: Verify clipboard snapshotting works before sending any destructive terminal clear/delete keys.
                if (!_fieldWriter.CanPrepareClipboard())
                {
                    return WriteResult.Refused;
                }

                using var terminal = new FieldTerminal(this, field, _createAbortMonitor());
                if (!terminal.IsUntouched)
                {
                    return WriteResult.Refused;
                }

                // WHY: The user may have kept typing while the engine answered, or while the caret moved.
                if (!oldDraft.HasMarkers && !await MoveToEndAsync(oldDraft, field, terminal).ConfigureAwait(false))
                {
                    return WriteResult.Refused;
                }

                var now = await ReadScreenAsync(field, CancellationToken.None, terminal).ConfigureAwait(false);
                if (now is not null && now.Equals(oldDraft))
                {
                    if (oldDraft.HasMarkers)
                    {
                        var ok = await MarkerRewrite.RunAsync(oldDraft, newDraft, terminal).ConfigureAwait(false);
                        if (terminal.IsUntouched)
                        {
                            await PressCtrlEAsync(field, terminal).ConfigureAwait(false);
                        }

                        return ok ? WriteResult.Written : WriteResult.Failed;
                    }

                    return await RewriteAllAsync(oldDraft, newDraft, field, terminal).ConfigureAwait(false);
                }

                if (now is not null && terminal.IsUntouched)
                {
                    await PressCtrlEAsync(field, terminal).ConfigureAwait(false);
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
        InputField field,
        FieldTerminal terminal)
    {
        if (!_fieldWriter.CanPrepareClipboard() ||
            !terminal.IsUntouched ||
            !await field.VerifyStillFocusedAsync(CancellationToken.None).ConfigureAwait(false))
        {
            return WriteResult.Refused;
        }

        var caretBeforeClear = await field.GetCaretRectAsync(CancellationToken.None).ConfigureAwait(false);

        // WHY: One Ctrl+U clears one row or joins a blank line. Extra presses do nothing in an empty box.
        var (clearDone, clearedCount) = await PressCtrlUAsync(oldDraft.RowPresses, field, terminal).ConfigureAwait(false);
        if (!clearDone)
        {
            // WHY: Once any Ctrl+U has been sent, part of the user's draft may already be gone; return Failed so Copy Original is offered.
            return clearedCount > 0 ? WriteResult.Failed : WriteResult.Refused;
        }

        // WHY: Abort immediately if the user started typing right as the last Ctrl+U finished; never paste over new user input.
        if (!terminal.IsUntouched)
        {
            return WriteResult.Failed;
        }

        // WHY: The caret jumping back to the start must not look like the paste arriving.
        var isSettled = false;
        if (field.Facts.ReportsCaret && caretBeforeClear is not null)
        {
            for (int i = 0; i < 12 && !isSettled; i++)
            {
                if (!terminal.IsUntouched)
                {
                    return WriteResult.Failed;
                }

                var cur = await field.GetCaretRectAsync(CancellationToken.None).ConfigureAwait(false);
                isSettled = cur is not null && cur != caretBeforeClear;
                if (!isSettled)
                {
                    await Task.Delay(12, CancellationToken.None).ConfigureAwait(false);
                }
            }
        }

        if (!terminal.IsUntouched)
        {
            return WriteResult.Failed;
        }

        // WHY: An empty Claude Code box can show a grey suggestion in any language that plain text reads cannot distinguish.
        // Pasting clears the suggestion, so only the box after the paste can judge what happened.
        var typed = WriteResult.Refused;
        bool attemptedExpand = false;
        bool? isExpanded = false;
        if (oldDraft.KeepsMarkersByName && !newDraft.HasMarkers && newDraft.PasteParts.Count > 2)
        {
            attemptedExpand = true;
            isExpanded = await TypeAndExpandAsync(newDraft.Text, field, terminal).ConfigureAwait(false);
            // WHY: Unexpected content may be words the user just typed, so never clear or re-paste on null.
            if (isExpanded is null)
            {
                return WriteResult.Failed;
            }

            if (isExpanded == true)
            {
                typed = WriteResult.Sent;
            }
        }

        if (isExpanded == false)
        {
            typed = await TypeDraftAsync(newDraft, field, trustsCaret: isSettled, terminal: terminal).ConfigureAwait(false);
        }

        var hasArrived = typed is WriteResult.Written or WriteResult.Sent;

        WritingDraft? now = null;
        WritingDraftOutcome? outcome = null;
        for (int attempt = 0; attempt < 12; attempt++)
        {
            if (attempt > 0)
            {
                await Task.Delay(35, CancellationToken.None).ConfigureAwait(false);
            }

            var seen = await ReadScreenAsync(field, CancellationToken.None, terminal).ConfigureAwait(false);
            if (seen is null)
            {
                // WHY: English can grow past the visible box and fail paging if the user moved away.
                if (typed == WriteResult.Written && isExpanded == false && !attemptedExpand)
                {
                    return WriteResult.Written;
                }

                continue;
            }

            now = seen;
            outcome = seen.JudgeOutcome(oldDraft, newDraft);
            if (outcome == WritingDraftOutcome.Landed)
            {
                // WHY: After an expand attempt (or chunked fallback), verify the exact translation landed so a lingering fold or duplicated copy is rejected.
                if ((isExpanded == true || attemptedExpand) && !seen.IsSame(newDraft))
                {
                    continue;
                }

                break;
            }
        }

        // WHY: After an expand attempt (or chunked retry), require the box to match newDraft verbatim so folded or duplicated text never reports Written.
        if (outcome == WritingDraftOutcome.Landed &&
            (isExpanded == true || attemptedExpand
                ? now?.IsSame(newDraft) != true
                : (!hasArrived && now?.HasMarkers == true)))
        {
            outcome = WritingDraftOutcome.Mixed;
        }

        switch (outcome)
        {
            case WritingDraftOutcome.Landed:
                if (terminal.IsUntouched)
                {
                    await PressCtrlEAsync(field, terminal).ConfigureAwait(false);
                }

                return WriteResult.Written;

            case WritingDraftOutcome.Partial:
                if (terminal.IsUntouched &&
                    now is not null &&
                    await MoveToEndAsync(now, field, terminal).ConfigureAwait(false) &&
                    (await PressCtrlUAsync(now.RowPresses, field, terminal).ConfigureAwait(false)).Completed)
                {
                    _ = await TypeDraftAsync(oldDraft, field, trustsCaret: false, terminal: terminal).ConfigureAwait(false);
                }

                return WriteResult.Failed;

            // WHY: Codex brings back only the last cleared row with Ctrl+Y, so paste the original and use Ctrl+Y as fallback.
            case WritingDraftOutcome.Missing:
                if (terminal.IsUntouched)
                {
                    var back = await TypeDraftAsync(oldDraft, field, trustsCaret: false, terminal: terminal).ConfigureAwait(false);
                    if (back is not (WriteResult.Written or WriteResult.Sent) && terminal.IsUntouched)
                    {
                        await PressCtrlYAsync(field, terminal).ConfigureAwait(false);
                    }
                }

                return WriteResult.Failed;

            // WHY: The box may hold words the user just typed. Leave it untouched; the toast offers Copy Original.
            case WritingDraftOutcome.Mixed:
            case WritingDraftOutcome.Untouched:
                if (terminal.IsUntouched)
                {
                    await PressCtrlEAsync(field, terminal).ConfigureAwait(false);
                }

                return WriteResult.Failed;

            default:
                // WHY: A folded paste that was never seen expanded is not the translation.
                return hasArrived && isExpanded == false && !attemptedExpand ? typed : WriteResult.Failed;
        }
    }

    // WHY: Claude Code folds a long paste into a marker and offers "paste again to expand".
    // Two pastes replace one paste per three lines. False means only our folded paste marker was cleared back to empty for chunked fallback;
    // null means unexpected content (such as an attached image or user typing) appeared so nothing more may be sent or cleared.
    private async Task<bool?> TypeAndExpandAsync(string text, InputField field, FieldTerminal terminal)
    {
        if (!terminal.IsUntouched)
        {
            return null;
        }

        var first = await _fieldWriter.TypeIntoTerminalAsync(
            text,
            field,
            trustsCaret: false,
            CancellationToken.None,
            isUntouched: () => terminal.IsUntouched).ConfigureAwait(false);
        if (first is not (WriteResult.Written or WriteResult.Sent))
        {
            return null;
        }

        var expected = WritingDraft.FromMarkedText(text);
        for (int i = 0; i < 12; i++)
        {
            await Task.Delay(35, CancellationToken.None).ConfigureAwait(false);
            if (!terminal.IsUntouched)
            {
                return null;
            }

            var raw = await field.TryReadTerminalScreenDirectAsync(CancellationToken.None).ConfigureAwait(false);
            if (raw is not { } data)
            {
                continue;
            }

            var box = WritingDraft.TryParseTerminalScreen(data.ScreenText, data.Columns);
            if (box is null)
            {
                continue;
            }

            if (box.IsSame(expected))
            {
                return true;
            }

            if (!box.HasMarkers)
            {
                continue;
            }

            // WHY: Only clear or expand a single pasted-text fold marker; never delete an attached [Image #...] marker.
            if (box.Pieces.Count != 1 ||
                !box.Pieces[0].IsMarker ||
                !WritingDraft.IsPastedTextMarker(box.Pieces[0].Value))
            {
                return null;
            }

            // WHY: The expand hint appears right below the input box; identical text further up is older history.
            var tailLines = data.ScreenText.Replace("\r\n", "\n", StringComparison.Ordinal).Split('\n');
            var hasExpandHint = tailLines
                .Skip(Math.Max(0, tailLines.Length - 6))
                .Any(static line => line.Contains("paste again to expand", StringComparison.OrdinalIgnoreCase));
            if (hasExpandHint)
            {
                if (!terminal.IsUntouched)
                {
                    return null;
                }

                var second = await _fieldWriter.TypeIntoTerminalAsync(
                    text,
                    field,
                    trustsCaret: false,
                    CancellationToken.None,
                    isUntouched: () => terminal.IsUntouched).ConfigureAwait(false);
                return second is WriteResult.Written or WriteResult.Sent ? true : null;
            }

            // WHY: Without the offer, only our folded paste marker sits on one row; clear it cleanly and fall back to chunked pasting.
            return (await PressCtrlUAsync(2, field, terminal).ConfigureAwait(false)).Completed ? false : null;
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

    private async Task<WriteResult> TypeDraftAsync(
        WritingDraft draft,
        InputField field,
        bool trustsCaret = false,
        FieldTerminal? terminal = null)
    {
        var result = WriteResult.Refused;
        foreach (var part in draft.PasteParts)
        {
            if (terminal is not null && !terminal.IsUntouched)
            {
                return WriteResult.Failed;
            }

            result = await _fieldWriter.TypeIntoTerminalAsync(
                part,
                field,
                trustsCaret,
                CancellationToken.None,
                isUntouched: terminal is not null ? () => terminal.IsUntouched : null).ConfigureAwait(false);
            if (result is not (WriteResult.Written or WriteResult.Sent))
            {
                break;
            }
        }

        return result;
    }

    // WHY: Deleting starts at the caret. From an earlier line it would run into an image. Both keys do nothing at the end.
    private async Task<bool> MoveToEndAsync(WritingDraft draft, InputField field, FieldTerminal? terminal = null)
    {
        for (int i = 0; i < draft.RowPresses; i++)
        {
            if (i > 0 && i % KeyBurstLimit == 0)
            {
                await Task.Delay(KeyBurstPauseMs, CancellationToken.None).ConfigureAwait(false);
            }

            if ((terminal is not null && !terminal.IsUntouched) ||
                !await PressCtrlEAsync(field, terminal).ConfigureAwait(false) ||
                !await PressKeyAsync(NativeMethods.VK_RIGHT, 1, field, terminal).ConfigureAwait(false))
            {
                return false;
            }
        }

        return (terminal is null || terminal.IsUntouched) && await PressCtrlEAsync(field, terminal).ConfigureAwait(false);
    }

    private async Task<WritingDraft?> ReadScreenAsync(
        InputField field,
        CancellationToken ct,
        FieldTerminal? activeTerminal = null)
    {
        var raw = await field.TryReadTerminalScreenDirectAsync(ct).ConfigureAwait(false);
        if (raw is not { } data)
        {
            return null;
        }

        var single = WritingDraft.TryParseTerminalScreen(data.ScreenText, data.Columns);
        if (single is not null)
        {
            return single;
        }

        if (activeTerminal is not null)
        {
            return await PagedDraft.ReadAsync(data.ScreenText, activeTerminal).ConfigureAwait(false);
        }

        using var pagingTerminal = new FieldTerminal(this, field, _createAbortMonitor());
        return await PagedDraft.ReadAsync(data.ScreenText, pagingTerminal).ConfigureAwait(false);
    }

    // WHY: Re-check terminal.IsUntouched AFTER awaiting VerifyStillFocusedAsync so user input during the UIA RPC never gets overwritten by queued keys.
    private async Task<bool> PressCtrlEAsync(InputField field, FieldTerminal? terminal = null)
    {
        if ((terminal is not null && !terminal.IsUntouched) ||
            !await field.VerifyStillFocusedAsync(CancellationToken.None).ConfigureAwait(false) ||
            (terminal is not null && !terminal.IsUntouched))
        {
            return false;
        }

        _keys.SendCtrlE();
        return true;
    }

    private async Task<(bool Completed, int SentCount)> PressCtrlUAsync(int times, InputField field, FieldTerminal? terminal = null)
    {
        int sent = 0;
        while (sent < times)
        {
            // WHY: Claude Code ignores long unbroken runs of the same key; pause briefly every 16 presses.
            if (sent > 0 && sent % KeyBurstLimit == 0)
            {
                await Task.Delay(KeyBurstPauseMs, CancellationToken.None).ConfigureAwait(false);
            }

            if ((terminal is not null && !terminal.IsUntouched) ||
                !await field.VerifyStillFocusedAsync(CancellationToken.None).ConfigureAwait(false) ||
                (terminal is not null && !terminal.IsUntouched))
            {
                return (false, sent);
            }

            int batch = Math.Min(Math.Min(times - sent, 4), KeyBurstLimit - (sent % KeyBurstLimit));
            for (int i = 0; i < batch; i++)
            {
                if (terminal is not null && !terminal.IsUntouched)
                {
                    return (false, sent);
                }

                _keys.SendCtrlU(1);
                sent++;
            }
        }

        return (true, sent);
    }

    private async Task<bool> PressCtrlKAsync(int times, InputField field, FieldTerminal? terminal = null)
    {
        for (int sent = 0; sent < times;)
        {
            if (sent > 0 && sent % KeyBurstLimit == 0)
            {
                await Task.Delay(KeyBurstPauseMs, CancellationToken.None).ConfigureAwait(false);
            }

            if ((terminal is not null && !terminal.IsUntouched) ||
                !await field.VerifyStillFocusedAsync(CancellationToken.None).ConfigureAwait(false) ||
                (terminal is not null && !terminal.IsUntouched))
            {
                return false;
            }

            int batch = Math.Min(Math.Min(times - sent, 4), KeyBurstLimit - (sent % KeyBurstLimit));
            for (int i = 0; i < batch; i++)
            {
                if (terminal is not null && !terminal.IsUntouched)
                {
                    return false;
                }

                _keys.SendCtrlK(1);
                sent++;
            }
        }

        return true;
    }

    private async Task<bool> PressCtrlYAsync(InputField field, FieldTerminal? terminal = null)
    {
        if ((terminal is not null && !terminal.IsUntouched) ||
            !await field.VerifyStillFocusedAsync(CancellationToken.None).ConfigureAwait(false) ||
            (terminal is not null && !terminal.IsUntouched))
        {
            return false;
        }

        _keys.SendCtrlY();
        return true;
    }

    private async Task<bool> PressKeyAsync(ushort vk, int times, InputField field, FieldTerminal? terminal = null)
    {
        var isDestructive = vk is NativeMethods.VK_BACK or NativeMethods.VK_DELETE;
        for (int sent = 0; sent < times;)
        {
            if (sent > 0 && sent % KeyBurstLimit == 0)
            {
                await Task.Delay(KeyBurstPauseMs, CancellationToken.None).ConfigureAwait(false);
            }

            if ((terminal is not null && !terminal.IsUntouched) ||
                !await field.VerifyStillFocusedAsync(CancellationToken.None).ConfigureAwait(false) ||
                (terminal is not null && !terminal.IsUntouched))
            {
                return false;
            }

            int batch = Math.Min(Math.Min(times - sent, 8), KeyBurstLimit - (sent % KeyBurstLimit));
            if (isDestructive)
            {
                for (int i = 0; i < batch; i++)
                {
                    if (terminal is not null && !terminal.IsUntouched)
                    {
                        return false;
                    }

                    _keys.SendKey(vk, 1);
                    sent++;
                }
            }
            else
            {
                _keys.SendKey(vk, batch);
                sent += batch;
            }
        }

        return true;
    }

    private sealed class FieldTerminal : IDraftTerminal, IDisposable
    {
        private readonly DraftWriter _owner;
        private readonly InputField _field;
        private readonly IUserInputAbortMonitor _monitor;

        public bool IsUntouched => _monitor.IsUntouched;

        public FieldTerminal(DraftWriter owner, InputField field, IUserInputAbortMonitor monitor)
        {
            _owner = owner;
            _field = field;
            _monitor = monitor;
        }

        public async Task<bool> PressAsync(DraftKey key, int times)
        {
            if (times <= 0)
            {
                return IsUntouched && await _field.VerifyStillFocusedAsync(CancellationToken.None).ConfigureAwait(false);
            }

            if (!IsUntouched || !await _field.VerifyStillFocusedAsync(CancellationToken.None).ConfigureAwait(false))
            {
                return false;
            }

            switch (key)
            {
                case DraftKey.Left:
                    return await _owner.PressKeyAsync(NativeMethods.VK_LEFT, times, _field, this).ConfigureAwait(false);
                case DraftKey.Right:
                    return await _owner.PressKeyAsync(NativeMethods.VK_RIGHT, times, _field, this).ConfigureAwait(false);
                case DraftKey.Up:
                    return await _owner.PressKeyAsync(NativeMethods.VK_UP, times, _field, this).ConfigureAwait(false);
                case DraftKey.DeleteBefore:
                    return await _owner.PressKeyAsync(NativeMethods.VK_BACK, times, _field, this).ConfigureAwait(false);
                case DraftKey.DeleteAfter:
                    return await _owner.PressKeyAsync(NativeMethods.VK_DELETE, times, _field, this).ConfigureAwait(false);
                case DraftKey.ClearAfter:
                    return await _owner.PressCtrlKAsync(times, _field, this).ConfigureAwait(false);
                case DraftKey.PastLineEnd:
                    for (int i = 0; i < times; i++)
                    {
                        if (i > 0 && i % KeyBurstLimit == 0)
                        {
                            await Task.Delay(KeyBurstPauseMs, CancellationToken.None).ConfigureAwait(false);
                        }

                        if (!IsUntouched ||
                            !await _field.VerifyStillFocusedAsync(CancellationToken.None).ConfigureAwait(false) ||
                            !IsUntouched)
                        {
                            return false;
                        }

                        _owner._keys.SendCtrlE();
                        if (!IsUntouched)
                        {
                            return false;
                        }

                        _owner._keys.SendKey(NativeMethods.VK_RIGHT, 1);
                    }

                    return true;
                default:
                    return false;
            }
        }

        public async Task<bool> PasteAsync(WritingDraft draft)
        {
            foreach (var part in draft.PasteParts)
            {
                if (!IsUntouched)
                {
                    return false;
                }

                var result = await _owner._fieldWriter.TypeIntoTerminalAsync(
                    part,
                    _field,
                    trustsCaret: false,
                    CancellationToken.None,
                    isUntouched: () => IsUntouched).ConfigureAwait(false);
                if (result is not (WriteResult.Written or WriteResult.Sent))
                {
                    return false;
                }
            }

            return true;
        }

        public async Task<string?> ReadScreenAsync()
        {
            if (!IsUntouched)
            {
                return null;
            }

            var raw = await _field.TryReadTerminalScreenDirectAsync(CancellationToken.None).ConfigureAwait(false);
            return raw?.ScreenText;
        }

        // WHY: Windows UIA GetVisibleRanges() reads in ~2 ms with zero clipboard overhead, so 25 ms settle cadence is plenty.
        public Task PauseAsync() => Task.Delay(IsUntouched ? 25 : 1, CancellationToken.None);

        public void Dispose() => _monitor.Dispose();
    }
}
