using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Automation;
using System.Windows.Automation.Text;
using Glossa.Core;

namespace Glossa.Capture;

public interface ISelectionTextReader
{
    Task<SourceText?> ReadSelectedTextAsync(CancellationToken ct = default);
}

public enum UiaSelectionStatus
{
    SelectedTextFound,
    EmptySelectionInNativeControl,
    EmptySelectionNeedsFallback,
    PasswordProtected,
    Unavailable,
}

public readonly record struct UiaSelectionResult(UiaSelectionStatus Status, string? Text = null);

public interface IUiaSelectionBackend
{
    UiaSelectionResult QueryActiveSelection();
}

public sealed record ForegroundCopyTarget(
    nint Hwnd,
    uint ProcessId,
    Func<bool> IsStillForeground,
    string? WindowClassName = null,
    string? FocusClassName = null)
{
    public static ForegroundCopyTarget CaptureLive()
    {
        nint hwnd = NativeMethods.GetForegroundWindow();
        uint pid = 0;
        uint threadId = 0;
        string? windowClass = null;
        string? focusClass = null;

        if (hwnd != 0)
        {
            threadId = NativeMethods.GetWindowThreadProcessId(hwnd, out pid);
            windowClass = NativeMethods.GetWindowClassName(hwnd);

            if (threadId != 0)
            {
                var guiInfo = new NativeMethods.GUITHREADINFO
                {
                    cbSize = Marshal.SizeOf<NativeMethods.GUITHREADINFO>(),
                };
                if (NativeMethods.GetGUIThreadInfo(threadId, ref guiInfo) && guiInfo.hwndFocus != 0)
                {
                    focusClass = NativeMethods.GetWindowClassName(guiInfo.hwndFocus);
                }
            }
        }

        return new ForegroundCopyTarget(
            Hwnd: hwnd,
            ProcessId: pid,
            IsStillForeground: () =>
            {
                if (hwnd == 0) return false;
                nint current = NativeMethods.GetForegroundWindow();
                if (current == hwnd) return true;
                if (current == 0 || pid == 0) return false;
                _ = NativeMethods.GetWindowThreadProcessId(current, out uint currentPid);
                return currentPid == pid;
            },
            WindowClassName: windowClass,
            FocusClassName: focusClass);
    }
}

public sealed class Win32UiaSelectionBackend : IUiaSelectionBackend
{
    public UiaSelectionResult QueryActiveSelection()
    {
        try
        {
            AutomationElement? focused = AutomationElement.FocusedElement;
            if (focused is null)
            {
                return new UiaSelectionResult(UiaSelectionStatus.Unavailable);
            }

            var current = focused.Current;
            if (current.IsPassword)
            {
                return new UiaSelectionResult(UiaSelectionStatus.PasswordProtected);
            }

            if (focused.TryGetCurrentPattern(TextPattern.Pattern, out object? patternObj) &&
                patternObj is TextPattern textPattern)
            {
                TextPatternRange[]? ranges = textPattern.GetSelection();
                if (ranges is { Length: > 0 })
                {
                    var sb = new StringBuilder();
                    foreach (TextPatternRange range in ranges)
                    {
                        string piece = range.GetText(65536);
                        if (!string.IsNullOrEmpty(piece))
                        {
                            if (sb.Length > 0) sb.Append('\n');
                            sb.Append(piece);
                        }
                    }

                    if (sb.Length > 0)
                    {
                        return new UiaSelectionResult(UiaSelectionStatus.SelectedTextFound, sb.ToString());
                    }
                }

                // WHY: Chromium / Electron / WebView2 editors can draw custom canvas selections (e.g. PDF.js, Canvas)
                // while reporting an empty TextPattern selection. Never include terminals here: sending Ctrl+C
                // without a selection sends SIGINT (^C) to the user's running shell process!
                string className = current.ClassName ?? string.Empty;
                nint fg = NativeMethods.GetForegroundWindow();
                string fgClass = NativeMethods.GetWindowClassName(fg);
                if (SelectionTextReader.IsTerminalWindowClass(className) ||
                    SelectionTextReader.IsTerminalWindowClass(fgClass))
                {
                    return new UiaSelectionResult(UiaSelectionStatus.EmptySelectionInNativeControl);
                }

                if (IsCustomSelectionCapableHost(className) || IsCustomSelectionCapableHost(fgClass))
                {
                    return new UiaSelectionResult(UiaSelectionStatus.EmptySelectionNeedsFallback);
                }

                return new UiaSelectionResult(UiaSelectionStatus.EmptySelectionInNativeControl);
            }

            return new UiaSelectionResult(UiaSelectionStatus.Unavailable);
        }
        catch
        {
            return new UiaSelectionResult(UiaSelectionStatus.Unavailable);
        }
    }

    internal static bool IsCustomSelectionCapableHost(string className)
    {
        if (string.IsNullOrEmpty(className) || SelectionTextReader.IsTerminalWindowClass(className))
        {
            return false;
        }

        return className.Contains("Chrome_WidgetWin", StringComparison.OrdinalIgnoreCase) ||
               className.Contains("MozillaWindowClass", StringComparison.OrdinalIgnoreCase) ||
               className.Contains("ApplicationFrameWindow", StringComparison.OrdinalIgnoreCase);
    }
}

/// <summary>
/// Coordinates ADR-0004 lossless simulated Ctrl+C clipboard reads:
/// - Serializes consecutive invocations so late writes from a slow app never interleave with the next read.
/// - Snapshots all formats + records <c>GetClipboardSequenceNumber()</c> before <c>Ctrl+C</c>.
/// - Polls up to 180 ms; restores snapshot ONLY when <c>GetClipboardSequenceNumber()</c> changed once and matches atomically.
/// - Registers and writes Win11 <c>ExcludeClipboardContentFromMonitorProcessing</c>, <c>CanIncludeInClipboardHistory</c>,
///   and <c>CanUploadToCloudClipboard</c> markers so Win+V and Cloud Clipboard are never polluted.
/// </summary>
public sealed class SimulatedCopyCoordinator
{
    public static readonly TimeSpan DefaultTimeout = TimeSpan.FromMilliseconds(180);
    public static readonly TimeSpan DefaultPollInterval = TimeSpan.FromMilliseconds(10);
    public static readonly TimeSpan DefaultLateWriteWindow = TimeSpan.FromMilliseconds(1000);

    private readonly object _tailLock = new();
    private Task _tail = Task.CompletedTask;

    public async Task<string?> ReadSelectionViaCopyAsync(
        IClipboardBackend clipboard,
        ForegroundCopyTarget target,
        Action sendCtrlC,
        TimeSpan? timeout = null,
        TimeSpan? pollInterval = null,
        TimeSpan? lateWriteWindow = null,
        Func<TimeSpan, CancellationToken, Task>? delayAsync = null,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(clipboard);
        ArgumentNullException.ThrowIfNull(target);
        ArgumentNullException.ThrowIfNull(sendCtrlC);

        TimeSpan effectiveTimeout = timeout ?? DefaultTimeout;
        TimeSpan effectivePoll = pollInterval ?? DefaultPollInterval;
        TimeSpan effectiveLateWindow = lateWriteWindow ?? DefaultLateWriteWindow;
        var sleep = delayAsync ?? ((span, token) => Task.Delay(span, token));

        Task previousTail;
        var currentDone = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        lock (_tailLock)
        {
            previousTail = _tail;
            _tail = currentDone.Task;
        }

        // WHY: Always move off the UI Dispatcher thread before capturing a clipboard snapshot so notification sync can pump the UI loop.
        return await Task.Run(async () =>
        {
            try
            {
                await previousTail.ConfigureAwait(false);
            }
            catch
            {
            }

            if (ct.IsCancellationRequested || !target.IsStillForeground())
            {
                currentDone.TrySetResult();
                return null;
            }

            uint baselineSeq = clipboard.GetSequenceNumber();
            ClipboardSnapshot? snapshot = clipboard.TryCaptureSnapshot();
            if (snapshot is null ||
                clipboard.GetSequenceNumber() != baselineSeq ||
                ct.IsCancellationRequested ||
                !target.IsStillForeground())
            {
                currentDone.TrySetResult();
                return null;
            }

            sendCtrlC();

            TimeSpan waited = TimeSpan.Zero;
            while (waited < effectiveTimeout)
            {
                try
                {
                    await sleep(effectivePoll, ct).ConfigureAwait(false);
                }
                catch (OperationCanceledException)
                {
                    // WHY: Still spawn late-write guard so a pending Ctrl+C that lands right after cancel is cleaned up safely.
                    StartLateWriteWatch(clipboard, snapshot, baselineSeq, target, effectivePoll, effectiveLateWindow, sleep, currentDone);
                    throw;
                }

                waited += effectivePoll;

                if (clipboard.GetSequenceNumber() == baselineSeq)
                {
                    continue;
                }

                var observationCompleted = false;
                try
                {
                    var obs = clipboard.TryObserveChange(baselineSeq);
                    if (obs is null)
                    {
                        continue;
                    }

                    observationCompleted = true;
                    if (!IsAttributedSingleWrite(obs.Value, target))
                    {
                        return null;
                    }

                    string? extracted = obs.Value.IsEmptySelectionLineCopy ? null : obs.Value.PlainText;

                    // WHY: TryRestoreSnapshot checks the sequence again under the clipboard lock.
                    if (!clipboard.TryRestoreSnapshot(
                            snapshot,
                            expectedSequenceNumber: obs.Value.SequenceNumber,
                            attachPrivacyExclusions: true))
                    {
                        return null;
                    }

                    return extracted;
                }
                catch
                {
                    observationCompleted = true;
                    throw;
                }
                finally
                {
                    if (observationCompleted)
                    {
                        currentDone.TrySetResult();
                    }
                }
            }

            StartLateWriteWatch(clipboard, snapshot, baselineSeq, target, effectivePoll, effectiveLateWindow, sleep, currentDone);
            return null;
        }, CancellationToken.None).ConfigureAwait(false);
    }

    public Task WaitForIdleAsync()
    {
        lock (_tailLock)
        {
            return _tail;
        }
    }

    private static void StartLateWriteWatch(
        IClipboardBackend clipboard,
        ClipboardSnapshot snapshot,
        uint baselineSeq,
        ForegroundCopyTarget target,
        TimeSpan pollInterval,
        TimeSpan lateWriteWindow,
        Func<TimeSpan, CancellationToken, Task> sleep,
        TaskCompletionSource currentDone)
    {
        if (lateWriteWindow <= TimeSpan.Zero)
        {
            currentDone.TrySetResult();
            return;
        }

        _ = Task.Run(async () =>
        {
            try
            {
                TimeSpan watched = TimeSpan.Zero;
                while (watched < lateWriteWindow)
                {
                    await sleep(pollInterval, CancellationToken.None).ConfigureAwait(false);
                    watched += pollInterval;

                    if (clipboard.GetSequenceNumber() == baselineSeq)
                    {
                        continue;
                    }

                    var obs = clipboard.TryObserveChange(baselineSeq);
                    if (obs is null)
                    {
                        continue;
                    }

                    if (IsAttributedSingleWrite(obs.Value, target))
                    {
                        _ = clipboard.TryRestoreSnapshot(
                            snapshot,
                            expectedSequenceNumber: obs.Value.SequenceNumber,
                            attachPrivacyExclusions: true);
                    }

                    return;
                }
            }
            catch
            {
            }
            finally
            {
                currentDone.TrySetResult();
            }
        });
    }

    private static bool IsAttributedSingleWrite(ClipboardReadObservation obs, ForegroundCopyTarget target)
    {
        if (obs.DistinctWriteBurstsSinceBaseline != 1)
        {
            return false;
        }

        if (!target.IsStillForeground())
        {
            return false;
        }

        if (obs.OwnerProcessId != 0)
        {
            if (target.ProcessId == 0 || obs.OwnerProcessId != target.ProcessId)
            {
                return false;
            }
        }

        return true;
    }
}

public sealed class SelectionTextReader : ISelectionTextReader
{
    private readonly IUiaSelectionBackend _uiaBackend;
    private readonly IClipboardBackend _clipboardBackend;
    private readonly IKeyboardInputSender _keyboardSender;
    private readonly Func<ForegroundCopyTarget> _targetProvider;
    private readonly SimulatedCopyCoordinator _copyCoordinator;
    private readonly Func<TimeSpan, CancellationToken, Task>? _delayOverride;

    public SelectionTextReader(
        IUiaSelectionBackend? uiaBackend = null,
        IClipboardBackend? clipboardBackend = null,
        IKeyboardInputSender? keyboardSender = null,
        Func<ForegroundCopyTarget>? targetProvider = null,
        SimulatedCopyCoordinator? copyCoordinator = null,
        Func<TimeSpan, CancellationToken, Task>? delayOverride = null)
    {
        _uiaBackend = uiaBackend ?? new Win32UiaSelectionBackend();
        _clipboardBackend = clipboardBackend ?? new Win32ClipboardBackend();
        _keyboardSender = keyboardSender ?? new Win32KeyboardInputSender();
        _targetProvider = targetProvider ?? ForegroundCopyTarget.CaptureLive;
        _copyCoordinator = copyCoordinator ?? new SimulatedCopyCoordinator();
        _delayOverride = delayOverride;
    }

    public async Task<SourceText?> ReadSelectedTextAsync(CancellationToken ct = default)
    {
        ct.ThrowIfCancellationRequested();

        var target = _targetProvider();
        if (target.Hwnd != 0 && UipiInspector.IsBlockedByUipi(target.Hwnd))
        {
            throw new UipiBlockedException(target.Hwnd);
        }

        var uia = _uiaBackend.QueryActiveSelection();
        switch (uia.Status)
        {
            case UiaSelectionStatus.SelectedTextFound:
                return ToSelectionSourceText(uia.Text);

            case UiaSelectionStatus.PasswordProtected:
            case UiaSelectionStatus.EmptySelectionInNativeControl:
                return null;

            case UiaSelectionStatus.EmptySelectionNeedsFallback:
            case UiaSelectionStatus.Unavailable:
            default:
                // WHY: Ctrl+C interrupts running processes in terminal windows.
                if (IsTerminalTarget(target))
                {
                    return null;
                }

                ct.ThrowIfCancellationRequested();
                string? copied = await _copyCoordinator.ReadSelectionViaCopyAsync(
                    clipboard: _clipboardBackend,
                    target: target,
                    sendCtrlC: _keyboardSender.SendCleanCtrlC,
                    delayAsync: _delayOverride,
                    ct: ct).ConfigureAwait(false);
                return ToSelectionSourceText(copied);
        }
    }

    public static bool IsTerminalTarget(ForegroundCopyTarget target)
    {
        if (IsTerminalWindowClass(target.WindowClassName) ||
            IsTerminalWindowClass(target.FocusClassName))
        {
            return true;
        }

        if (target.Hwnd != 0)
        {
            string liveClass = NativeMethods.GetWindowClassName(target.Hwnd);
            if (IsTerminalWindowClass(liveClass))
            {
                return true;
            }
        }

        return false;
    }

    public static bool IsTerminalWindowClass(string? className)
    {
        if (string.IsNullOrWhiteSpace(className))
        {
            return false;
        }

        return className.Contains("CASCADIA_HOSTING_WINDOW_CLASS", StringComparison.OrdinalIgnoreCase) ||
               className.Contains("PseudoConsoleWindow", StringComparison.OrdinalIgnoreCase) ||
               className.Contains("ConsoleWindowClass", StringComparison.OrdinalIgnoreCase) ||
               className.Contains("VirtualConsoleClass", StringComparison.OrdinalIgnoreCase) ||
               className.Contains("mintty", StringComparison.OrdinalIgnoreCase) ||
               string.Equals(className, "TermControl", StringComparison.OrdinalIgnoreCase) ||
               string.Equals(className, "PuTTY", StringComparison.OrdinalIgnoreCase) ||
               string.Equals(className, "KiTTY", StringComparison.OrdinalIgnoreCase) ||
               string.Equals(className, "Alacritty", StringComparison.OrdinalIgnoreCase) ||
               className.Contains("wezterm", StringComparison.OrdinalIgnoreCase);
    }

    public static SourceText? ToSelectionSourceText(string? rawText)
    {
        if (string.IsNullOrWhiteSpace(rawText))
        {
            return null;
        }

        string trimmed = rawText.Trim();
        return trimmed.Length == 0
            ? null
            : new SourceText(trimmed, LookupOrigin.Selection);
    }

    public Task WaitForIdleAsync() => _copyCoordinator.WaitForIdleAsync();
}

public sealed class StubSelectionTextReader(string? cannedSelection = null) : ISelectionTextReader
{
    public string? ActiveSelection { get; set; } = cannedSelection;

    public Task<SourceText?> ReadSelectedTextAsync(CancellationToken ct = default)
    {
        ct.ThrowIfCancellationRequested();
        return Task.FromResult(SelectionTextReader.ToSelectionSourceText(ActiveSelection));
    }
}
