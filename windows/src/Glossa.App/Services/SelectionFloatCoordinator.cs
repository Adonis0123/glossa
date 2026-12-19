using System.Runtime.InteropServices;
using System.Windows.Automation;
using Glossa.App.Interop;
using Glossa.Capture;

namespace Glossa.App.Services;

public readonly record struct SelectionPointHit(
    nint Hwnd,
    uint ProcessId,
    int NcHitTest,
    PixelRect WindowBounds,
    string? ControlTypeName);

public static class SelectionFloatPolicy
{
    public const int MaxSelectionLength = 16_384;
    public const int HtClient = 1;

    private const uint WM_NCHITTEST = 0x0084;
    private const uint SMTO_ABORTIFHUNG = 0x0002;
    private const uint GA_ROOT = 2;

    private static readonly TimeSpan[] ChromiumRetryDelays =
    [
        TimeSpan.FromMilliseconds(65),
        TimeSpan.FromMilliseconds(120),
    ];

    private static readonly HashSet<string> IgnoredChromeControlTypes = new(StringComparer.OrdinalIgnoreCase)
    {
        "ControlType.ScrollBar",
        "ControlType.Thumb",
        "ControlType.TitleBar",
        "ControlType.Tab",
        "ControlType.TabItem",
        "ControlType.Button",
        "ControlType.MenuItem",
        "ControlType.MenuBar",
        "ControlType.Menu",
        "ControlType.ToolBar",
        "ControlType.Slider",
        "ControlType.Header",
        "ControlType.HeaderItem",
        "ControlType.SplitButton",
        "ControlType.CheckBox",
        "ControlType.RadioButton",
        "ControlType.Spinner",
    };

    public static string? NormalizeCandidateText(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw))
        {
            return null;
        }

        var trimmed = raw.Trim();
        if (trimmed.Length == 0 || trimmed.Length > MaxSelectionLength)
        {
            return null;
        }

        // WHY: Require at least one letter/CJK rune so dragging over whitespace, pure numbers, or UI separators never pops a float pill.
        var hasLetter = false;
        foreach (var rune in trimmed.EnumerateRunes())
        {
            if (System.Text.Rune.IsLetter(rune))
            {
                hasLetter = true;
                break;
            }
        }

        return hasLetter ? trimmed : null;
    }

    public static bool IsIgnoredChromeControlType(string? controlTypeName) =>
        !string.IsNullOrWhiteSpace(controlTypeName) && IgnoredChromeControlTypes.Contains(controlTypeName);

    public static bool IsLikelyRightEdgeScrollbarDrag(SelectionGesture gesture, PixelRect windowBounds, double dpiScale)
    {
        if (gesture.IsMultiClick || windowBounds.IsEmpty)
        {
            return false;
        }

        var scale = dpiScale > 0 ? dpiScale : 1.0;
        if (windowBounds.Width < (int)Math.Round(80 * scale))
        {
            return false;
        }

        var stripWidth = (int)Math.Round(24 * scale);
        var inRightStrip = gesture.DownPoint.X >= windowBounds.Right - stripWidth &&
                           gesture.DownPoint.X <= windowBounds.Right;
        if (!inRightStrip)
        {
            return false;
        }

        var dx = Math.Abs(gesture.ReleasePoint.X - gesture.DownPoint.X);
        var dy = Math.Abs(gesture.ReleasePoint.Y - gesture.DownPoint.Y);
        return dy >= (int)Math.Round(16 * scale) && dx < (int)Math.Round(28 * scale);
    }

    public static bool ShouldAllowGesture(
        SelectionGesture gesture,
        uint ownProcessId,
        SelectionPointHit downHit,
        SelectionPointHit releaseHit,
        double dpiScale)
    {
        if (downHit.ProcessId == ownProcessId || releaseHit.ProcessId == ownProcessId)
        {
            return false;
        }

        if ((downHit.Hwnd != 0 && downHit.NcHitTest != HtClient) ||
            (releaseHit.Hwnd != 0 && releaseHit.NcHitTest != HtClient))
        {
            return false;
        }

        if (IsIgnoredChromeControlType(releaseHit.ControlTypeName) ||
            IsIgnoredChromeControlType(downHit.ControlTypeName))
        {
            return false;
        }

        var bounds = !downHit.WindowBounds.IsEmpty ? downHit.WindowBounds : releaseHit.WindowBounds;
        return !IsLikelyRightEdgeScrollbarDrag(gesture, bounds, dpiScale);
    }

    public static bool IsGestureNearSelectionBounds(
        SelectionGesture gesture,
        IReadOnlyList<PixelRect>? selectionBounds,
        double dpiScale)
    {
        if (selectionBounds is not { Count: > 0 })
        {
            return true;
        }

        var scale = dpiScale > 0 ? dpiScale : 1.0;
        var padX = (int)Math.Round(240 * scale);
        var padY = (int)Math.Round(120 * scale);

        var minTop = int.MaxValue;
        var maxBottom = int.MinValue;
        var minLeft = int.MaxValue;
        var maxRight = int.MinValue;

        foreach (var rect in selectionBounds)
        {
            if (rect.IsEmpty)
            {
                continue;
            }

            if (PointWithin(gesture.ReleasePoint, rect, padX, padY) ||
                PointWithin(gesture.DownPoint, rect, padX, padY))
            {
                return true;
            }

            minTop = Math.Min(minTop, rect.Y);
            maxBottom = Math.Max(maxBottom, rect.Bottom);
            minLeft = Math.Min(minLeft, rect.X);
            maxRight = Math.Max(maxRight, rect.Right);
        }

        if (minTop == int.MaxValue)
        {
            return true;
        }

        var union = new PixelRect(minLeft, minTop, Math.Max(1, maxRight - minLeft), Math.Max(1, maxBottom - minTop));
        return PointWithin(gesture.ReleasePoint, union, padX, padY) ||
               PointWithin(gesture.DownPoint, union, padX, padY);
    }

    private static bool PointWithin(PhysicalPoint pt, PixelRect rect, int padX, int padY) =>
        pt.X >= rect.X - padX &&
        pt.X <= rect.Right + padX &&
        pt.Y >= rect.Y - padY &&
        pt.Y <= rect.Bottom + padY;

    internal static nint MakeScreenPointLParam(PhysicalPoint point) =>
        (nint)(uint)(((point.Y & 0xFFFF) << 16) | (point.X & 0xFFFF));

    public static SelectionPointHit InspectLivePoint(PhysicalPoint point)
    {
        var nativePt = new Win32Interop.POINT { X = point.X, Y = point.Y };
        var hwnd = WindowFromPoint(nativePt);
        uint pid = 0;
        var ncHitTest = HtClient;
        var windowBounds = PixelRect.Empty;

        if (hwnd != 0)
        {
            _ = GetWindowThreadProcessId(hwnd, out pid);
            var root = GetAncestor(hwnd, GA_ROOT);
            if (root == 0) root = hwnd;
            if (Win32Interop.GetWindowRect(root, out var rc) && rc.Width > 0 && rc.Height > 0)
            {
                windowBounds = new PixelRect(rc.Left, rc.Top, rc.Width, rc.Height);
            }

            var lParam = MakeScreenPointLParam(point);
            if (SendMessageTimeout(hwnd, WM_NCHITTEST, 0, lParam, SMTO_ABORTIFHUNG, 30, out var hitResult) != 0)
            {
                ncHitTest = (int)hitResult;
            }
        }

        string? controlType = null;
        try
        {
            var el = AutomationElement.FromPoint(new System.Windows.Point(point.X, point.Y));
            controlType = el?.Current.ControlType?.ProgrammaticName;
        }
        catch
        {
        }

        return new SelectionPointHit(hwnd, pid, ncHitTest, windowBounds, controlType);
    }

    public static Task<string?> ProbeUiaSelectionAsync(
        IUiaSelectionBackend uiaBackend,
        PhysicalPoint releasePoint,
        bool isChromiumHost,
        Func<TimeSpan, CancellationToken, Task>? delayAsync = null,
        CancellationToken ct = default) =>
        ProbeUiaSelectionAsync(
            uiaBackend,
            new SelectionGesture(releasePoint, releasePoint, IsMultiClick: false),
            isChromiumHost,
            dpiScale: 1.0,
            delayAsync: delayAsync,
            ct: ct);

    public static async Task<string?> ProbeUiaSelectionAsync(
        IUiaSelectionBackend uiaBackend,
        SelectionGesture gesture,
        bool isChromiumHost,
        double dpiScale = 1.0,
        Func<TimeSpan, CancellationToken, Task>? delayAsync = null,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(uiaBackend);
        var sleep = delayAsync ?? ((span, token) => Task.Delay(span, token));

        var first = uiaBackend.QueryActiveSelection(gesture.ReleasePoint, includeBounds: true);
        if (first.Status == UiaSelectionStatus.SelectedTextFound)
        {
            return IsGestureNearSelectionBounds(gesture, first.SelectionBounds, dpiScale)
                ? NormalizeCandidateText(first.Text)
                : null;
        }

        if (first.Status is UiaSelectionStatus.PasswordProtected or UiaSelectionStatus.EmptySelectionInNativeControl)
        {
            return null;
        }

        // WHY: Chromium warms up its accessibility tree lazily; progressive read-only retries resolve cold Chrome tabs with zero Ctrl+C.
        if (isChromiumHost &&
            first.Status is UiaSelectionStatus.EmptySelectionNeedsFallback or
                UiaSelectionStatus.EmptySelectionInWebDocument or
                UiaSelectionStatus.Unavailable)
        {
            foreach (var retryDelay in ChromiumRetryDelays)
            {
                await sleep(retryDelay, ct).ConfigureAwait(false);
                ct.ThrowIfCancellationRequested();
                var retry = uiaBackend.QueryActiveSelection(gesture.ReleasePoint, includeBounds: true);
                if (retry.Status == UiaSelectionStatus.SelectedTextFound)
                {
                    return IsGestureNearSelectionBounds(gesture, retry.SelectionBounds, dpiScale)
                        ? NormalizeCandidateText(retry.Text)
                        : null;
                }

                if (retry.Status is UiaSelectionStatus.PasswordProtected or UiaSelectionStatus.EmptySelectionInNativeControl)
                {
                    return null;
                }
            }
        }

        return null;
    }

    [DllImport("user32.dll")]
    private static extern nint WindowFromPoint(Win32Interop.POINT point);

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(nint hWnd, out uint lpdwProcessId);

    [DllImport("user32.dll")]
    private static extern nint GetAncestor(nint hwnd, uint flags);

    [DllImport("user32.dll", EntryPoint = "SendMessageTimeoutW", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern nint SendMessageTimeout(
        nint hWnd,
        uint msg,
        nuint wParam,
        nint lParam,
        uint fuFlags,
        uint uTimeout,
        out nint lpdwResult);
}
