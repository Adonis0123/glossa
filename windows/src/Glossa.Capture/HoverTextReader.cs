using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Text;
using Glossa.Core;

namespace Glossa.Capture;

public interface IHoverTextReader
{
    Task<SourceText> ReadHoverTextAsync(PhysicalPoint cursorPhysical, CancellationToken ct = default);
}

public enum UiaPointLookupStatus
{
    TextLocated,
    NoTextPattern,
    PasswordProtected,
    ElevatedTargetBlocked,
}

public readonly record struct UiaPointLookupResult(
    UiaPointLookupStatus Status,
    SourceText? SourceText = null,
    nint TargetHwnd = 0,
    string? WindowClassName = null);

public interface IUiaPointerBackend
{
    UiaPointLookupResult QueryTextAtPoint(PhysicalPoint cursorPhysical);
    void TriggerChromiumAccessibilityWarmup(nint hwnd);
}

public sealed class Win32UiaPointerBackend : IUiaPointerBackend
{
    private const uint GA_ROOT = 2;
    private static readonly Guid IidIAccessible = new("618736E0-3C3D-11CF-810C-00AA00389B71");

    public UiaPointLookupResult QueryTextAtPoint(PhysicalPoint cursorPhysical)
    {
        var nativePt = new NativeMethods.POINT { X = cursorPhysical.X, Y = cursorPhysical.Y };
        nint hitHwnd = NativeMethods.WindowFromPoint(nativePt);
        nint rootHwnd = hitHwnd != 0 ? NativeMethods.GetAncestor(hitHwnd, GA_ROOT) : 0;
        if (rootHwnd == 0) rootHwnd = hitHwnd;

        if (rootHwnd != 0 && UipiInspector.IsBlockedByUipi(rootHwnd))
        {
            return new UiaPointLookupResult(
                UiaPointLookupStatus.ElevatedTargetBlocked,
                TargetHwnd: rootHwnd);
        }

        string windowClass = ResolveRelevantWindowClass(hitHwnd, rootHwnd);

        try
        {
            var pt = new Point(cursorPhysical.X, cursorPhysical.Y);
            AutomationElement? element = AutomationElement.FromPoint(pt);
            if (element is null)
            {
                return new UiaPointLookupResult(
                    UiaPointLookupStatus.NoTextPattern,
                    TargetHwnd: hitHwnd != 0 ? hitHwnd : rootHwnd,
                    WindowClassName: windowClass);
            }

            var current = element.Current;
            if (current.IsPassword)
            {
                return new UiaPointLookupResult(
                    UiaPointLookupStatus.PasswordProtected,
                    TargetHwnd: hitHwnd,
                    WindowClassName: windowClass);
            }

            if (string.IsNullOrEmpty(windowClass) && !string.IsNullOrEmpty(current.ClassName))
            {
                windowClass = current.ClassName;
            }

            SourceText? fromTextPattern = TryLocateViaTextPattern(element, pt);
            if (fromTextPattern is not null)
            {
                return new UiaPointLookupResult(
                    UiaPointLookupStatus.TextLocated,
                    SourceText: fromTextPattern,
                    TargetHwnd: hitHwnd,
                    WindowClassName: windowClass);
            }

            // WHY: A multi-word static label without text ranges cannot identify the word under the pointer.
            if (current.ControlType == ControlType.Text && !string.IsNullOrWhiteSpace(current.Name))
            {
                string trimmedName = current.Name.Trim();
                if (!trimmedName.Any(char.IsWhiteSpace) && trimmedName.Length <= 64)
                {
                    SourceText? single = SentenceLocator.Locate(trimmedName, 0);
                    if (single is not null)
                    {
                        return new UiaPointLookupResult(
                            UiaPointLookupStatus.TextLocated,
                            SourceText: single,
                            TargetHwnd: hitHwnd,
                            WindowClassName: windowClass);
                    }
                }
            }

            return new UiaPointLookupResult(
                UiaPointLookupStatus.NoTextPattern,
                TargetHwnd: hitHwnd != 0 ? hitHwnd : rootHwnd,
                WindowClassName: windowClass);
        }
        catch
        {
            return new UiaPointLookupResult(
                UiaPointLookupStatus.NoTextPattern,
                TargetHwnd: hitHwnd != 0 ? hitHwnd : rootHwnd,
                WindowClassName: windowClass);
        }
    }

    public void TriggerChromiumAccessibilityWarmup(nint hwnd)
    {
        if (hwnd == 0)
        {
            return;
        }

        try
        {
            Guid iid = IidIAccessible;
            _ = NativeMethods.AccessibleObjectFromWindow(hwnd, NativeMethods.OBJID_CLIENT, ref iid, out _);
            var rootEl = AutomationElement.FromHandle(hwnd);
            _ = rootEl?.Current.Name;
        }
        catch
        {
        }
    }

    private static SourceText? TryLocateViaTextPattern(AutomationElement hitElement, Point screenPt)
    {
        AutomationElement? cursor = hitElement;
        TreeWalker walker = TreeWalker.ControlViewWalker;

        for (int depth = 0; depth < 6 && cursor is not null; depth++)
        {
            if (cursor.TryGetCurrentPattern(TextPattern.Pattern, out object? patternObj) &&
                patternObj is TextPattern textPattern)
            {
                SourceText? located = ExtractSentenceFromTextPattern(textPattern, screenPt);
                if (located is not null)
                {
                    return located;
                }
            }

            cursor = walker.GetParent(cursor);
        }

        return null;
    }

    private static SourceText? ExtractSentenceFromTextPattern(TextPattern textPattern, Point screenPt)
    {
        TextPatternRange? pointRange = textPattern.RangeFromPoint(screenPt);
        if (pointRange is null)
        {
            return null;
        }

        // WHY: UI Automation can return a distant text range when the pointer is over an empty margin.
        TextPatternRange charCheck = pointRange.Clone();
        charCheck.ExpandToEnclosingUnit(TextUnit.Character);
        Rect[] charRects = charCheck.GetBoundingRectangles();
        if (charRects is { Length: > 0 })
        {
            bool nearAny = false;
            foreach (Rect r in charRects)
            {
                double pad = Math.Max(12.0, r.Height);
                Rect inflated = new(r.X - pad, r.Y - pad * 0.5, r.Width + pad * 2, r.Height + pad);
                if (inflated.Contains(screenPt))
                {
                    nearAny = true;
                    break;
                }
            }

            if (!nearAny)
            {
                return null;
            }
        }

        TextPatternRange paragraphRange = pointRange.Clone();
        paragraphRange.ExpandToEnclosingUnit(TextUnit.Paragraph);
        string paragraphText = paragraphRange.GetText(4096);
        if (string.IsNullOrWhiteSpace(paragraphText))
        {
            return null;
        }

        TextPatternRange prefixRange = paragraphRange.Clone();
        prefixRange.MoveEndpointByRange(
            TextPatternRangeEndpoint.End,
            pointRange,
            TextPatternRangeEndpoint.Start);

        string prefixText = prefixRange.GetText(4096);
        if (prefixText.Length > paragraphText.Length)
        {
            return null;
        }

        int charIndex = Math.Clamp(prefixText.Length, 0, paragraphText.Length - 1);
        return SentenceLocator.Locate(paragraphText, charIndex);
    }

    private static string ResolveRelevantWindowClass(nint hitHwnd, nint rootHwnd)
    {
        string hitClass = NativeMethods.GetWindowClassName(hitHwnd);
        if (IsChromiumWindowClass(hitClass))
        {
            return hitClass;
        }

        string rootClass = NativeMethods.GetWindowClassName(rootHwnd);
        if (IsChromiumWindowClass(rootClass))
        {
            return rootClass;
        }

        return !string.IsNullOrEmpty(hitClass) ? hitClass : rootClass;
    }

    public static bool IsChromiumWindowClass(string? className) =>
        !string.IsNullOrEmpty(className) &&
        className.Contains("Chrome_WidgetWin_1", StringComparison.OrdinalIgnoreCase);
}

public sealed class HoverTextReader : IHoverTextReader
{
    public static readonly TimeSpan ChromiumLazyAxRetryDelay = TimeSpan.FromMilliseconds(60);

    private readonly IUiaPointerBackend _uiaBackend;
    private readonly IScreenCaptureService _screenCapture;
    private readonly IImageTextReader _ocrReader;
    private readonly HoverRegionCache _regionCache;
    private readonly Func<TimeSpan, CancellationToken, Task> _delayAsync;

    public HoverTextReader(
        IUiaPointerBackend? uiaBackend = null,
        IScreenCaptureService? screenCapture = null,
        IImageTextReader? ocrReader = null,
        HoverRegionCache? regionCache = null,
        Func<TimeSpan, CancellationToken, Task>? delayAsync = null)
    {
        _uiaBackend = uiaBackend ?? new Win32UiaPointerBackend();
        _screenCapture = screenCapture ?? new ScreenCaptureService();
        _ocrReader = ocrReader ?? new LocalOcrReader();
        _regionCache = regionCache ?? new HoverRegionCache();
        _delayAsync = delayAsync ?? ((span, token) => Task.Delay(span, token));
    }

    public HoverRegionCache RegionCache => _regionCache;

    public async Task<SourceText> ReadHoverTextAsync(PhysicalPoint cursorPhysical, CancellationToken ct = default)
    {
        ct.ThrowIfCancellationRequested();

        UiaPointLookupResult first = _uiaBackend.QueryTextAtPoint(cursorPhysical);
        switch (first.Status)
        {
            case UiaPointLookupStatus.ElevatedTargetBlocked:
                throw new UipiBlockedException(first.TargetHwnd);

            case UiaPointLookupStatus.PasswordProtected:
                // WHY: Password fields must never fall back to screen capture.
                throw new CaptureException(CaptureFailureKind.NoText, "Refusing to capture protected password input.");

            case UiaPointLookupStatus.TextLocated when first.SourceText is { Text.Length: > 0 }:
                return first.SourceText;
        }

        // WHY: Chromium may initialize its accessibility tree only after the first query.
        if (Win32UiaPointerBackend.IsChromiumWindowClass(first.WindowClassName))
        {
            ct.ThrowIfCancellationRequested();
            _uiaBackend.TriggerChromiumAccessibilityWarmup(first.TargetHwnd);
            await _delayAsync(ChromiumLazyAxRetryDelay, ct).ConfigureAwait(false);
            ct.ThrowIfCancellationRequested();

            UiaPointLookupResult retry = _uiaBackend.QueryTextAtPoint(cursorPhysical);
            switch (retry.Status)
            {
                case UiaPointLookupStatus.ElevatedTargetBlocked:
                    throw new UipiBlockedException(retry.TargetHwnd);

                case UiaPointLookupStatus.PasswordProtected:
                    throw new CaptureException(CaptureFailureKind.NoText, "Refusing to capture protected password input.");

                case UiaPointLookupStatus.TextLocated when retry.SourceText is { Text.Length: > 0 }:
                    return retry.SourceText;
            }
        }

        ct.ThrowIfCancellationRequested();
        return await ReadViaRegionOcrAsync(cursorPhysical, ct).ConfigureAwait(false);
    }

    private async Task<SourceText> ReadViaRegionOcrAsync(PhysicalPoint cursorPhysical, CancellationToken ct)
    {
        var monitors = _screenCapture.EnumerateMonitors();
        MonitorInfo? monitor = VirtualDesktopGeometry.FindMonitorForPhysicalPoint(cursorPhysical, monitors);
        if (monitor is null)
        {
            throw new CaptureException(CaptureFailureKind.NoText, "No monitor found for pointer location.");
        }

        PixelRect cropRegion = _regionCache.ResolveHoverRegion(
            cursorPhysical,
            monitor,
            OcrGeometry.DefaultHoverLogicalWidth,
            OcrGeometry.DefaultHoverLogicalHeight);

        if (cropRegion.IsEmpty)
        {
            throw new CaptureException(CaptureFailureKind.NoText, "Computed hover region was empty.");
        }

        CapturedBitmap cropBitmap = await _screenCapture.CapturePhysicalRegionAsync(cropRegion, ct).ConfigureAwait(false);
        ct.ThrowIfCancellationRequested();

        IReadOnlyList<RecognizedLine> lines = await _regionCache.GetOrRecognizeAsync(
            cropBitmap,
            cropRegion,
            (bmp, token) => _ocrReader.ReadLinesAsync(bmp, token),
            ct).ConfigureAwait(false);

        ct.ThrowIfCancellationRequested();

        SourceText? located = OcrGeometry.LocateHoverSentence(
            cursorPhysical,
            cropRegion,
            cropBitmap.PixelWidth,
            cropBitmap.PixelHeight,
            lines);

        if (located is null || string.IsNullOrWhiteSpace(located.Text))
        {
            throw new CaptureException(CaptureFailureKind.NoText, "No text found under the pointer.");
        }

        return located;
    }
}

public sealed class StubHoverTextReader : IHoverTextReader
{
    public const string SampleSentence = "Can I book a window seat?";
    public const string SampleFocusWord = "book";

    public SourceText CannedResponse { get; set; } = CreateDefaultSample();

    public static SourceText CreateDefaultSample()
    {
        int start = SampleSentence.IndexOf(SampleFocusWord, StringComparison.Ordinal);
        return new SourceText(
            SampleSentence,
            LookupOrigin.Hover,
            (start, SampleFocusWord.Length));
    }

    public Task<SourceText> ReadHoverTextAsync(PhysicalPoint cursorPhysical, CancellationToken ct = default)
    {
        ct.ThrowIfCancellationRequested();
        return Task.FromResult(CannedResponse);
    }
}
