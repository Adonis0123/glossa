using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Automation;
using System.Windows.Automation.Text;
using Glossa.Core;

namespace Glossa.Capture;

public interface ISelectionTextReader
{
    Task<SourceText?> ReadSelectedTextAsync(CancellationToken ct = default);

    Task<SourceText?> ReadSelectedTextAsync(PhysicalPoint? cursorPhysical, CancellationToken ct = default) =>
        ReadSelectedTextAsync(ct);
}

public enum UiaSelectionStatus
{
    SelectedTextFound,
    EmptySelectionInNativeControl,
    EmptySelectionInWebDocument,
    EmptySelectionNeedsFallback,
    PasswordProtected,
    Unavailable,
}

public readonly record struct UiaSelectionResult(
    UiaSelectionStatus Status,
    string? Text = null,
    IReadOnlyList<PixelRect>? SelectionBounds = null);

public interface IUiaSelectionBackend
{
    UiaSelectionResult QueryActiveSelection();

    UiaSelectionResult QueryActiveSelection(PhysicalPoint? cursorPhysical) =>
        QueryActiveSelection();

    UiaSelectionResult QueryActiveSelection(PhysicalPoint? cursorPhysical, bool includeBounds) =>
        QueryActiveSelection(cursorPhysical);
}

public sealed record ForegroundCopyTarget(
    nint Hwnd,
    uint ProcessId,
    Func<bool> IsStillForeground,
    string? WindowClassName = null,
    string? FocusClassName = null,
    uint FocusProcessId = 0)
{
    public static ForegroundCopyTarget CaptureLive()
    {
        nint hwnd = NativeMethods.GetForegroundWindow();
        uint pid = 0;
        uint focusPid = 0;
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
                    _ = NativeMethods.GetWindowThreadProcessId(guiInfo.hwndFocus, out focusPid);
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
                return currentPid == pid || (focusPid != 0 && currentPid == focusPid);
            },
            WindowClassName: windowClass,
            FocusClassName: focusClass,
            FocusProcessId: focusPid);
    }
}

public sealed class Win32UiaSelectionBackend : IUiaSelectionBackend
{
    private const uint GA_ROOT = 2;
    private static readonly Guid IidIAccessible = new("618736E0-3C3D-11CF-810C-00AA00389B71");

    public UiaSelectionResult QueryActiveSelection() => QueryActiveSelection(cursorPhysical: null, includeBounds: false);

    public UiaSelectionResult QueryActiveSelection(PhysicalPoint? cursorPhysical) =>
        QueryActiveSelection(cursorPhysical, includeBounds: false);

    public UiaSelectionResult QueryActiveSelection(PhysicalPoint? cursorPhysical, bool includeBounds)
    {
        nint fg = NativeMethods.GetForegroundWindow();
        string fgClass = NativeMethods.GetWindowClassName(fg);
        uint fgPid = 0;
        if (fg != 0)
        {
            _ = NativeMethods.GetWindowThreadProcessId(fg, out fgPid);
        }

        try
        {
            string focusedClass = string.Empty;
            bool sawTextPattern = false;
            bool sawNonEmptyDocument = false;
            bool hitCustomOrCanvas = false;
            bool hitAuthoritativeDomText = false;

            AutomationElement? focused = AutomationElement.FocusedElement;
            if (focused is not null)
            {
                var probe = ProbeElementAndAncestors(focused, fgPid, maxDepth: 48, includeBounds);
                if (probe.IsPassword)
                {
                    return new UiaSelectionResult(UiaSelectionStatus.PasswordProtected);
                }

                if (!string.IsNullOrEmpty(probe.SelectedText))
                {
                    return new UiaSelectionResult(UiaSelectionStatus.SelectedTextFound, probe.SelectedText, probe.SelectionBounds);
                }

                focusedClass = probe.LeafClassName;
                sawTextPattern |= probe.SawTextPattern;
                sawNonEmptyDocument |= probe.SawNonEmptyDocument;
                hitCustomOrCanvas |= probe.HitCustomSurface;
            }

            nint hitHwnd = 0;
            string hitClass = string.Empty;
            if (cursorPhysical is { } ptPhys)
            {
                var nativePt = new NativeMethods.POINT { X = ptPhys.X, Y = ptPhys.Y };
                hitHwnd = NativeMethods.WindowFromPoint(nativePt);
                if (hitHwnd != 0)
                {
                    hitClass = NativeMethods.GetWindowClassName(hitHwnd);
                    nint rootHwnd = NativeMethods.GetAncestor(hitHwnd, GA_ROOT);
                    if (rootHwnd == 0) rootHwnd = hitHwnd;
                    _ = NativeMethods.GetWindowThreadProcessId(hitHwnd, out uint hitPid);

                    // WHY: Only inspect the element under the pointer when it belongs to the active foreground window/process.
                    if (fg == 0 || rootHwnd == fg || (fgPid != 0 && hitPid == fgPid))
                    {
                        var pt = new System.Windows.Point(ptPhys.X, ptPhys.Y);
                        AutomationElement? atPoint = AutomationElement.FromPoint(pt);
                        if (atPoint is not null)
                        {
                            var pointProbe = ProbeElementAndAncestors(atPoint, hitPid != 0 ? hitPid : fgPid, maxDepth: 48, includeBounds);
                            if (pointProbe.IsPassword)
                            {
                                return new UiaSelectionResult(UiaSelectionStatus.PasswordProtected);
                            }

                            if (!string.IsNullOrEmpty(pointProbe.SelectedText))
                            {
                                return new UiaSelectionResult(UiaSelectionStatus.SelectedTextFound, pointProbe.SelectedText, pointProbe.SelectionBounds);
                            }

                            sawTextPattern |= pointProbe.SawTextPattern;
                            sawNonEmptyDocument |= pointProbe.SawNonEmptyDocument;
                            hitCustomOrCanvas |= pointProbe.HitCustomSurface;
                            hitAuthoritativeDomText |= pointProbe.HitAuthoritativeDomText;
                        }
                    }
                }
            }

            if (SelectionTextReader.IsTerminalWindowClass(focusedClass) ||
                SelectionTextReader.IsTerminalWindowClass(fgClass) ||
                SelectionTextReader.IsTerminalWindowClass(hitClass))
            {
                return new UiaSelectionResult(UiaSelectionStatus.EmptySelectionInNativeControl);
            }

            bool isBrowserOrCustomHost =
                IsCustomSelectionCapableHost(focusedClass) ||
                IsCustomSelectionCapableHost(fgClass) ||
                IsCustomSelectionCapableHost(hitClass);

            if (!sawTextPattern)
            {
                // WHY: Wake up Chromium's lazy accessibility tree so subsequent selections resolve in <3 ms without Ctrl+C.
                if (Win32UiaPointerBackend.IsChromiumWindowClass(fgClass) ||
                    Win32UiaPointerBackend.IsChromiumWindowClass(hitClass))
                {
                    WarmupAccessibilityTree(hitHwnd != 0 ? hitHwnd : fg);
                }

                return new UiaSelectionResult(
                    focused is null && hitHwnd == 0
                        ? UiaSelectionStatus.Unavailable
                        : (isBrowserOrCustomHost ? UiaSelectionStatus.EmptySelectionNeedsFallback : UiaSelectionStatus.Unavailable));
            }

            // WHY: Chromium / Electron / WebView2 editors can draw custom canvas selections (e.g. PDF.js, Canvas)
            // while reporting an empty TextPattern selection. Never include terminals here: sending Ctrl+C
            // without a selection sends SIGINT (^C) to the user's running shell process!
            if (isBrowserOrCustomHost)
            {
                if (sawNonEmptyDocument && !hitCustomOrCanvas && hitAuthoritativeDomText)
                {
                    // WHY: An awake DOM text node inside a Document with an empty TextPattern selection has no hidden canvas selection; skip Ctrl+C.
                    return new UiaSelectionResult(UiaSelectionStatus.EmptySelectionInNativeControl);
                }

                return new UiaSelectionResult(
                    sawNonEmptyDocument && !hitCustomOrCanvas
                        ? UiaSelectionStatus.EmptySelectionInWebDocument
                        : UiaSelectionStatus.EmptySelectionNeedsFallback);
            }

            return new UiaSelectionResult(UiaSelectionStatus.EmptySelectionInNativeControl);
        }
        catch
        {
            return new UiaSelectionResult(UiaSelectionStatus.Unavailable);
        }
    }

    public UiaSelectionResult QuerySelectionAtPoint(PhysicalPoint pointPhysical, uint expectedPid, bool includeBounds = false)
    {
        try
        {
            var pt = new System.Windows.Point(pointPhysical.X, pointPhysical.Y);
            AutomationElement? atPoint = AutomationElement.FromPoint(pt);
            if (atPoint is null)
            {
                return new UiaSelectionResult(UiaSelectionStatus.Unavailable);
            }

            var probe = ProbeElementAndAncestors(atPoint, expectedPid, maxDepth: 48, includeBounds);
            if (probe.IsPassword)
            {
                return new UiaSelectionResult(UiaSelectionStatus.PasswordProtected);
            }

            if (!string.IsNullOrEmpty(probe.SelectedText))
            {
                return new UiaSelectionResult(UiaSelectionStatus.SelectedTextFound, probe.SelectedText, probe.SelectionBounds);
            }

            if (probe.SawNonEmptyDocument && !probe.HitCustomSurface && probe.HitAuthoritativeDomText)
            {
                return new UiaSelectionResult(UiaSelectionStatus.EmptySelectionInNativeControl);
            }

            return new UiaSelectionResult(probe.SawTextPattern
                ? UiaSelectionStatus.EmptySelectionInWebDocument
                : UiaSelectionStatus.EmptySelectionNeedsFallback);
        }
        catch
        {
            return new UiaSelectionResult(UiaSelectionStatus.Unavailable);
        }
    }

    public UiaSelectionResult QuerySelectionInWindow(nint windowHwnd, bool includeBounds = false, CancellationToken ct = default)
    {
        if (windowHwnd == 0 || ct.IsCancellationRequested)
        {
            return new UiaSelectionResult(UiaSelectionStatus.Unavailable);
        }

        try
        {
            var root = AutomationElement.FromHandle(windowHwnd);
            if (root is null || ct.IsCancellationRequested)
            {
                return new UiaSelectionResult(UiaSelectionStatus.Unavailable);
            }

            var docCond = new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Document);
            var docs = root.FindAll(TreeScope.Descendants, docCond);
            var sawAnyDoc = false;
            for (int i = 0; i < docs.Count; i++)
            {
                if (ct.IsCancellationRequested)
                {
                    return new UiaSelectionResult(UiaSelectionStatus.Unavailable);
                }

                var doc = docs[i];
                if (doc is not null &&
                    doc.TryGetCurrentPattern(TextPattern.Pattern, out object? patternObj) &&
                    patternObj is TextPattern textPattern)
                {
                    sawAnyDoc = true;
                    var (selected, bounds) = TryExtractSelection(textPattern, includeBounds);
                    if (!string.IsNullOrEmpty(selected))
                    {
                        return new UiaSelectionResult(UiaSelectionStatus.SelectedTextFound, selected, bounds);
                    }
                }
            }

            return new UiaSelectionResult(sawAnyDoc
                ? UiaSelectionStatus.EmptySelectionInWebDocument
                : UiaSelectionStatus.Unavailable);
        }
        catch
        {
            return new UiaSelectionResult(UiaSelectionStatus.Unavailable);
        }
    }

    private readonly record struct SelectionTreeProbe(
        bool IsPassword,
        string? SelectedText,
        bool SawTextPattern,
        bool SawNonEmptyDocument,
        bool HitCustomSurface,
        bool HitAuthoritativeDomText,
        string LeafClassName,
        IReadOnlyList<PixelRect>? SelectionBounds = null);

    private static SelectionTreeProbe ProbeElementAndAncestors(AutomationElement start, uint expectedPid, int maxDepth, bool includeBounds)
    {
        TreeWalker walker = TreeWalker.ControlViewWalker;
        AutomationElement? cursor = start;
        bool sawTextPattern = false;
        bool sawNonEmptyDoc = false;
        bool hitCustom = false;
        bool hitDomText = false;
        string leafClass = string.Empty;

        for (int depth = 0; depth < maxDepth && cursor is not null; depth++)
        {
            if (cursor == AutomationElement.RootElement)
            {
                break;
            }

            var current = cursor.Current;
            if (depth == 0)
            {
                leafClass = current.ClassName ?? string.Empty;
                hitCustom = current.ControlType == ControlType.Custom || current.ControlType == ControlType.Image;
                bool isCodeCanvas = leafClass.Contains("monaco", StringComparison.OrdinalIgnoreCase) ||
                                    leafClass.Contains("xterm", StringComparison.OrdinalIgnoreCase) ||
                                    leafClass.Contains("canvas", StringComparison.OrdinalIgnoreCase);
                hitDomText = !isCodeCanvas &&
                             ((current.ControlType == ControlType.Text && !string.IsNullOrWhiteSpace(current.Name)) ||
                              (current.ControlType == ControlType.Hyperlink && !string.IsNullOrWhiteSpace(current.Name)) ||
                              current.ControlType == ControlType.Edit);
            }

            if (expectedPid != 0 && current.ProcessId != 0 && (uint)current.ProcessId != expectedPid)
            {
                break;
            }

            if (current.IsPassword)
            {
                return new SelectionTreeProbe(true, null, sawTextPattern, sawNonEmptyDoc, hitCustom, hitDomText, leafClass);
            }

            if (cursor.TryGetCurrentPattern(TextPattern.Pattern, out object? patternObj) &&
                patternObj is TextPattern textPattern)
            {
                sawTextPattern = true;
                var (selected, bounds) = TryExtractSelection(textPattern, includeBounds);
                if (!string.IsNullOrEmpty(selected))
                {
                    return new SelectionTreeProbe(false, selected, true, true, hitCustom, hitDomText, leafClass, bounds);
                }

                if (current.ControlType == ControlType.Document)
                {
                    try
                    {
                        string sample = textPattern.DocumentRange?.GetText(64) ?? string.Empty;
                        if (!string.IsNullOrWhiteSpace(sample))
                        {
                            sawNonEmptyDoc = true;
                        }
                    }
                    catch
                    {
                    }
                }
            }

            cursor = walker.GetParent(cursor);
        }

        return new SelectionTreeProbe(false, null, sawTextPattern, sawNonEmptyDoc, hitCustom, hitDomText, leafClass);
    }

    internal static List<PixelRect>? CompactBoundingRects(IEnumerable<System.Windows.Rect> rawRects, int maxIndividual = 63)
    {
        List<PixelRect>? rects = null;
        PixelRect tailUnion = PixelRect.Empty;

        foreach (var r in rawRects)
        {
            if (!double.IsFinite(r.Left) || !double.IsFinite(r.Top) ||
                !double.IsFinite(r.Width) || !double.IsFinite(r.Height) ||
                r.Width <= 0 || r.Height <= 0)
            {
                continue;
            }

            var current = new PixelRect(
                (int)Math.Floor(r.Left),
                (int)Math.Floor(r.Top),
                Math.Max(1, (int)Math.Ceiling(r.Width)),
                Math.Max(1, (int)Math.Ceiling(r.Height)));

            rects ??= new List<PixelRect>(16);
            if (rects.Count < maxIndividual)
            {
                rects.Add(current);
            }
            else if (tailUnion.IsEmpty)
            {
                tailUnion = current;
            }
            else
            {
                var left = Math.Min(tailUnion.X, current.X);
                var top = Math.Min(tailUnion.Y, current.Y);
                var right = Math.Max(tailUnion.Right, current.Right);
                var bottom = Math.Max(tailUnion.Bottom, current.Bottom);
                tailUnion = new PixelRect(left, top, Math.Max(1, right - left), Math.Max(1, bottom - top));
            }
        }

        if (!tailUnion.IsEmpty)
        {
            rects ??= new List<PixelRect>(1);
            rects.Add(tailUnion);
        }

        return rects is { Count: > 0 } ? rects : null;
    }

    private static (string? Text, IReadOnlyList<PixelRect>? Bounds) TryExtractSelection(TextPattern textPattern, bool includeBounds)
    {
        TextPatternRange[]? ranges = textPattern.GetSelection();
        if (ranges is not { Length: > 0 })
        {
            return (null, null);
        }

        var sb = new StringBuilder();
        List<System.Windows.Rect>? collected = null;
        foreach (TextPatternRange range in ranges)
        {
            string piece = range.GetText(65536);
            if (!string.IsNullOrEmpty(piece))
            {
                if (sb.Length > 0) sb.Append('\n');
                sb.Append(piece);
                if (includeBounds)
                {
                    try
                    {
                        var rawRects = range.GetBoundingRectangles();
                        if (rawRects is { Length: > 0 })
                        {
                            collected ??= new List<System.Windows.Rect>(rawRects.Length);
                            collected.AddRange(rawRects);
                        }
                    }
                    catch
                    {
                    }
                }
            }
        }

        if (sb.Length == 0)
        {
            return (null, null);
        }

        var bounds = collected is not null ? CompactBoundingRects(collected) : null;
        return (sb.ToString(), bounds);
    }

    private static void WarmupAccessibilityTree(nint hwnd)
    {
        if (hwnd == 0) return;
        try
        {
            Guid iid = IidIAccessible;
            _ = NativeMethods.AccessibleObjectFromWindow(hwnd, NativeMethods.OBJID_CLIENT, ref iid, out _);
        }
        catch
        {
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
/// WHY: Coordinates lossless simulated Ctrl+C clipboard reads so a newer user copy always wins:
/// - Serializes consecutive invocations so late writes from a slow app never interleave with the next read.
/// - Snapshots all formats + records <c>GetClipboardSequenceNumber()</c> before <c>Ctrl+C</c>.
/// - Polls up to 180 ms; restores snapshot ONLY when <c>GetClipboardSequenceNumber()</c> changed once and matches atomically.
/// - Registers and writes Win11 <c>ExcludeClipboardContentFromMonitorProcessing</c>, <c>CanIncludeInClipboardHistory</c>,
///   and <c>CanUploadToCloudClipboard</c> markers so Win+V and Cloud Clipboard are never polluted.
/// </summary>
public sealed class SimulatedCopyCoordinator
{
    public static readonly TimeSpan DefaultTimeout = TimeSpan.FromMilliseconds(180);
    public static readonly TimeSpan FastWebProbeTimeout = TimeSpan.FromMilliseconds(55);
    public static readonly TimeSpan FastWebLateWriteWindow = TimeSpan.FromMilliseconds(160);
    public static readonly TimeSpan DefaultPollInterval = TimeSpan.FromMilliseconds(10);
    public static readonly TimeSpan FastInitialPollInterval = TimeSpan.FromMilliseconds(4);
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
            bool useAdaptiveFastPoll = delayAsync is null && pollInterval is null;
            while (waited < effectiveTimeout)
            {
                TimeSpan stepPoll = useAdaptiveFastPoll && waited < TimeSpan.FromMilliseconds(32)
                    ? FastInitialPollInterval
                    : effectivePoll;
                try
                {
                    await sleep(stepPoll, ct).ConfigureAwait(false);
                }
                catch (OperationCanceledException)
                {
                    // WHY: Still spawn late-write guard so a pending Ctrl+C that lands right after cancel is cleaned up safely.
                    StartLateWriteWatch(clipboard, snapshot, baselineSeq, target, effectivePoll, effectiveLateWindow, sleep, currentDone);
                    throw;
                }

                waited += stepPoll;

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
            bool matchesForeground = target.ProcessId != 0 && obs.OwnerProcessId == target.ProcessId;
            bool matchesFocusChild = target.FocusProcessId != 0 && obs.OwnerProcessId == target.FocusProcessId;
            if (!matchesForeground && !matchesFocusChild)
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

    public Task<SourceText?> ReadSelectedTextAsync(CancellationToken ct = default) =>
        ReadSelectedTextAsync(cursorPhysical: null, ct: ct);

    public async Task<SourceText?> ReadSelectedTextAsync(PhysicalPoint? cursorPhysical, CancellationToken ct = default)
    {
        ct.ThrowIfCancellationRequested();

        var target = _targetProvider();
        if (target.Hwnd != 0 && UipiInspector.IsBlockedByUipi(target.Hwnd))
        {
            throw new UipiBlockedException(target.Hwnd);
        }

        // WHY: Move cross-process UIA COM calls off the WPF UI thread so unresponsive target providers never block Glossa's dispatcher.
        var uia = System.Windows.Application.Current?.Dispatcher.CheckAccess() == true
            ? await Task.Run(() => _uiaBackend.QueryActiveSelection(cursorPhysical), ct).ConfigureAwait(false)
            : _uiaBackend.QueryActiveSelection(cursorPhysical);
        switch (uia.Status)
        {
            case UiaSelectionStatus.SelectedTextFound:
                return ToSelectionSourceText(uia.Text);

            case UiaSelectionStatus.PasswordProtected:
            case UiaSelectionStatus.EmptySelectionInNativeControl:
                return null;

            case UiaSelectionStatus.EmptySelectionInWebDocument:
                if (IsTerminalTarget(target))
                {
                    return null;
                }

                ct.ThrowIfCancellationRequested();
                string? webCopied = await _copyCoordinator.ReadSelectionViaCopyAsync(
                    clipboard: _clipboardBackend,
                    target: target,
                    sendCtrlC: _keyboardSender.SendCleanCtrlC,
                    timeout: SimulatedCopyCoordinator.FastWebProbeTimeout,
                    lateWriteWindow: SimulatedCopyCoordinator.FastWebLateWriteWindow,
                    delayAsync: _delayOverride,
                    ct: ct).ConfigureAwait(false);
                return ToSelectionSourceText(webCopied);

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
