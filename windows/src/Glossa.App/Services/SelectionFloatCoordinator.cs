using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Automation;
using Glossa.App.Interop;
using Glossa.Capture;

namespace Glossa.App.Services;

public readonly record struct SelectionPointHit(
    nint Hwnd,
    uint ProcessId,
    int NcHitTest,
    PixelRect WindowBounds,
    string? ControlTypeName,
    nint RootHwnd = 0,
    string? RootClassName = null);

public readonly record struct RightClickProbeResult(
    string? Text,
    bool ShouldTryWindowDocumentFallback);

public readonly record struct ContextMenuPopupMatch(nint Hwnd, PixelRect Bounds);

public readonly record struct ContextMenuWindowCandidate(
    nint Hwnd,
    uint ProcessId,
    string ClassName,
    PixelRect Bounds,
    bool IsPopupOrTopmost);

public static class SelectionFloatPolicy
{
    public const int MaxSelectionLength = 16_384;
    public const int HtClient = 1;

    private const uint WM_NCHITTEST = 0x0084;
    private const uint SMTO_ABORTIFHUNG = 0x0002;
    private const uint GA_ROOT = 2;
    private const int GWL_STYLE = -16;
    private const long WS_POPUP = 0x80000000L;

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

        // WHY: Require at least one letter/CJK rune so right-clicking whitespace, pure numbers, or UI separators never shows a translate bar.
        var hasLetter = false;
        foreach (var rune in trimmed.EnumerateRunes())
        {
            if (Rune.IsLetter(rune))
            {
                hasLetter = true;
                break;
            }
        }

        return hasLetter ? trimmed : null;
    }

    public static string FormatActionPreview(string text, int maxRunes = 18)
    {
        if (string.IsNullOrWhiteSpace(text))
        {
            return string.Empty;
        }

        var sb = new StringBuilder();
        var runeCount = 0;
        var prevSpace = false;
        var truncated = false;

        foreach (var rune in text.Trim().EnumerateRunes())
        {
            if (Rune.IsWhiteSpace(rune))
            {
                if (!prevSpace && sb.Length > 0)
                {
                    if (runeCount >= maxRunes)
                    {
                        truncated = true;
                        break;
                    }

                    sb.Append(' ');
                    runeCount++;
                    prevSpace = true;
                }
                continue;
            }

            if (runeCount >= maxRunes)
            {
                truncated = true;
                break;
            }

            sb.Append(rune);
            runeCount++;
            prevSpace = false;
        }

        var preview = sb.ToString().TrimEnd();
        return truncated ? preview + "…" : preview;
    }

    public static bool IsIgnoredChromeControlType(string? controlTypeName) =>
        !string.IsNullOrWhiteSpace(controlTypeName) && IgnoredChromeControlTypes.Contains(controlTypeName);

    public static bool ShouldAllowRightClick(uint ownProcessId, SelectionPointHit clickHit)
    {
        if (clickHit.ProcessId == ownProcessId)
        {
            return false;
        }

        if (clickHit.Hwnd != 0 && clickHit.NcHitTest != HtClient)
        {
            return false;
        }

        return !IsIgnoredChromeControlType(clickHit.ControlTypeName);
    }

    public static bool IsRightClickNearSelectionBounds(
        PhysicalPoint clickPoint,
        IReadOnlyList<PixelRect>? selectionBounds,
        double dpiScale)
    {
        if (selectionBounds is not { Count: > 0 })
        {
            return true;
        }

        var scale = dpiScale > 0 ? dpiScale : 1.0;
        var padX = (int)Math.Round(64 * scale);
        var padY = (int)Math.Round(36 * scale);
        var unionPad = (int)Math.Round(24 * scale);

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

            if (PointWithin(clickPoint, rect, padX, padY))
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
        return PointWithin(clickPoint, union, unionPad, unionPad);
    }

    public static ContextMenuPopupMatch? SelectBestContextMenuPopup(
        PhysicalPoint clickPoint,
        IReadOnlyList<ContextMenuWindowCandidate> candidates,
        PixelRect mainWindowBounds,
        double dpiScale)
    {
        var scale = dpiScale > 0 ? dpiScale : 1.0;
        var minW = (int)Math.Round(80 * scale);
        var maxW = (int)Math.Round(900 * scale);
        var minH = (int)Math.Round(40 * scale);
        var maxH = (int)Math.Round(1600 * scale);
        var nearPad = (int)Math.Round(96 * scale);
        var clampUpPad = (int)Math.Round(420 * scale);

        ContextMenuPopupMatch? best = null;
        var bestScore = double.MaxValue;

        foreach (var c in candidates)
        {
            var b = c.Bounds;
            if (b.Width < minW || b.Width > maxW || b.Height < minH || b.Height > maxH)
            {
                continue;
            }

            if (!mainWindowBounds.IsEmpty &&
                b.Width >= mainWindowBounds.Width - 40 &&
                b.Height >= mainWindowBounds.Height - 40)
            {
                continue;
            }

            var isKnownMenuClass = IsKnownContextMenuClass(c.ClassName);
            if (!isKnownMenuClass && !c.IsPopupOrTopmost)
            {
                continue;
            }

            var inNearBox = PointWithin(clickPoint, b, nearPad, nearPad);
            var inClampedVerticalMenu =
                clickPoint.X >= b.X - nearPad &&
                clickPoint.X <= b.Right + nearPad &&
                clickPoint.Y >= b.Y - nearPad &&
                clickPoint.Y <= b.Bottom + clampUpPad;
            if (!inNearBox && !inClampedVerticalMenu)
            {
                continue;
            }

            var dx = clickPoint.X < b.X ? b.X - clickPoint.X : (clickPoint.X > b.Right ? clickPoint.X - b.Right : 0);
            var dy = clickPoint.Y < b.Y ? b.Y - clickPoint.Y : (clickPoint.Y > b.Bottom ? clickPoint.Y - b.Bottom : 0);
            var cornerDx = Math.Min(Math.Abs(clickPoint.X - b.X), Math.Abs(clickPoint.X - b.Right));
            var cornerDy = Math.Min(Math.Abs(clickPoint.Y - b.Y), Math.Abs(clickPoint.Y - b.Bottom));
            var score = (dx + dy) * 3.0 + (cornerDx + cornerDy) * 0.25 - (isKnownMenuClass ? 500.0 : 0.0);

            if (score < bestScore)
            {
                bestScore = score;
                best = new ContextMenuPopupMatch(c.Hwnd, b);
            }
        }

        return best;
    }

    public static ContextMenuPopupMatch? FindOpenContextMenuNear(
        PhysicalPoint clickPoint,
        uint targetPid,
        uint ownPid,
        nint mainHwnd,
        nint ownFloatHwnd,
        double dpiScale)
    {
        var mainBounds = PixelRect.Empty;
        if (mainHwnd != 0 && Win32Interop.GetWindowRect(mainHwnd, out var mrc) && mrc.Width > 0 && mrc.Height > 0)
        {
            mainBounds = new PixelRect(mrc.Left, mrc.Top, mrc.Width, mrc.Height);
        }

        var candidates = new List<ContextMenuWindowCandidate>();
        var sb = new StringBuilder(128);
        _ = EnumWindows((hwnd, lParam) =>
        {
            if (hwnd == mainHwnd)
            {
                return false;
            }

            if (hwnd == 0 || hwnd == ownFloatHwnd || !Win32Interop.IsWindowVisible(hwnd))
            {
                return true;
            }

            _ = GetWindowThreadProcessId(hwnd, out var pid);
            if (pid == 0 || pid == ownPid)
            {
                return true;
            }

            sb.Clear();
            _ = GetClassName(hwnd, sb, sb.Capacity);
            var className = sb.ToString();
            var isWin32Menu = string.Equals(className, "#32768", StringComparison.Ordinal);
            if (pid != targetPid && !isWin32Menu)
            {
                return true;
            }

            if (!Win32Interop.GetWindowRect(hwnd, out var rc) || rc.Width <= 0 || rc.Height <= 0)
            {
                return true;
            }

            var style = (long)Win32Interop.GetWindowLongPtr(hwnd, GWL_STYLE);
            var exStyle = (long)Win32Interop.GetWindowLongPtr(hwnd, Win32Interop.GWL_EXSTYLE);
            var isPopupOrTopmost = (style & WS_POPUP) != 0 || (exStyle & Win32Interop.WS_EX_TOPMOST) != 0;

            candidates.Add(new ContextMenuWindowCandidate(
                hwnd,
                pid,
                className,
                new PixelRect(rc.Left, rc.Top, rc.Width, rc.Height),
                isPopupOrTopmost));
            return true;
        }, 0);

        return SelectBestContextMenuPopup(clickPoint, candidates, mainBounds, dpiScale);
    }

    private static bool IsKnownContextMenuClass(string? className) =>
        !string.IsNullOrWhiteSpace(className) &&
        (string.Equals(className, "Chrome_WidgetWin_2", StringComparison.OrdinalIgnoreCase) ||
         string.Equals(className, "#32768", StringComparison.Ordinal) ||
         string.Equals(className, "Xaml_WindowedPopupClass", StringComparison.OrdinalIgnoreCase) ||
         string.Equals(className, "MozillaDropShadowWindowClass", StringComparison.OrdinalIgnoreCase));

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
        nint rootHwnd = 0;
        string? rootClass = null;
        uint pid = 0;
        var ncHitTest = HtClient;
        var windowBounds = PixelRect.Empty;

        if (hwnd != 0)
        {
            _ = GetWindowThreadProcessId(hwnd, out pid);
            rootHwnd = GetAncestor(hwnd, GA_ROOT);
            if (rootHwnd == 0) rootHwnd = hwnd;
            if (Win32Interop.GetWindowRect(rootHwnd, out var rc) && rc.Width > 0 && rc.Height > 0)
            {
                windowBounds = new PixelRect(rc.Left, rc.Top, rc.Width, rc.Height);
            }

            var sb = new StringBuilder(128);
            if (GetClassName(rootHwnd, sb, sb.Capacity) > 0)
            {
                rootClass = sb.ToString();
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

        return new SelectionPointHit(hwnd, pid, ncHitTest, windowBounds, controlType, rootHwnd, rootClass);
    }

    public static async Task<string?> ProbeUiaSelectionAsync(
        IUiaSelectionBackend uiaBackend,
        PhysicalPoint clickPoint,
        bool isChromiumHost,
        double dpiScale = 1.0,
        Func<TimeSpan, CancellationToken, Task>? delayAsync = null,
        CancellationToken ct = default)
    {
        var res = await ProbeRightClickSelectionAsync(uiaBackend, clickPoint, isChromiumHost, dpiScale, delayAsync, ct).ConfigureAwait(false);
        return res.Text;
    }

    public static async Task<RightClickProbeResult> ProbeRightClickSelectionAsync(
        IUiaSelectionBackend uiaBackend,
        PhysicalPoint clickPoint,
        bool isChromiumHost,
        double dpiScale = 1.0,
        Func<TimeSpan, CancellationToken, Task>? delayAsync = null,
        CancellationToken ct = default,
        Func<UiaSelectionResult>? queryOverride = null)
    {
        ArgumentNullException.ThrowIfNull(uiaBackend);
        var sleep = delayAsync ?? ((span, token) => Task.Delay(span, token));
        var query = queryOverride ?? (() => uiaBackend.QueryActiveSelection(clickPoint, includeBounds: true));

        var first = query();
        if (first.Status == UiaSelectionStatus.SelectedTextFound)
        {
            var text = IsRightClickNearSelectionBounds(clickPoint, first.SelectionBounds, dpiScale)
                ? NormalizeCandidateText(first.Text)
                : null;
            return new RightClickProbeResult(text, ShouldTryWindowDocumentFallback: false);
        }

        if (first.Status is UiaSelectionStatus.PasswordProtected or UiaSelectionStatus.EmptySelectionInNativeControl)
        {
            return new RightClickProbeResult(null, ShouldTryWindowDocumentFallback: false);
        }

        // WHY: Chromium warms up its accessibility tree lazily; progressive read-only retries resolve cold Chrome tabs with zero Ctrl+C.
        if (isChromiumHost &&
            first.Status is UiaSelectionStatus.EmptySelectionNeedsFallback or
                UiaSelectionStatus.EmptySelectionInWebDocument or
                UiaSelectionStatus.Unavailable)
        {
            var lastStatus = first.Status;
            foreach (var retryDelay in ChromiumRetryDelays)
            {
                await sleep(retryDelay, ct).ConfigureAwait(false);
                ct.ThrowIfCancellationRequested();
                var retry = query();
                lastStatus = retry.Status;
                if (retry.Status == UiaSelectionStatus.SelectedTextFound)
                {
                    var text = IsRightClickNearSelectionBounds(clickPoint, retry.SelectionBounds, dpiScale)
                        ? NormalizeCandidateText(retry.Text)
                        : null;
                    return new RightClickProbeResult(text, ShouldTryWindowDocumentFallback: false);
                }

                if (retry.Status is UiaSelectionStatus.PasswordProtected or UiaSelectionStatus.EmptySelectionInNativeControl)
                {
                    return new RightClickProbeResult(null, ShouldTryWindowDocumentFallback: false);
                }
            }

            return new RightClickProbeResult(
                null,
                ShouldTryWindowDocumentFallback: lastStatus is UiaSelectionStatus.EmptySelectionNeedsFallback or UiaSelectionStatus.Unavailable);
        }

        return new RightClickProbeResult(null, ShouldTryWindowDocumentFallback: false);
    }

    private delegate bool EnumWindowsProc(nint hWnd, nint lParam);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, nint lParam);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetClassName(nint hWnd, StringBuilder lpClassName, int nMaxCount);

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
