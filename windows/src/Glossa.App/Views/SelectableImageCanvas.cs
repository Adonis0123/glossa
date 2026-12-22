using System.Globalization;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Media.TextFormatting;
using Glossa.App.Imaging;
using Glossa.App.Theming;
using Glossa.App.ViewModels;
using Glossa.Capture;
using Glossa.Core;

namespace Glossa.App.Views;

public enum ImageCanvasPaneSide
{
    Original,
    Translated,
}

public sealed record CanvasSelectionEventArgs(
    ImageCanvasPaneSide Side,
    string SelectedText,
    Rect AnchorRectInCanvas,
    int? ParagraphIndex,
    bool IsDragging);

// WHY: Share one exact TextFormatter/TextLine geometry engine for live vector rendering and character-level drag selection across both panes.
public sealed class SelectableImageCanvas : FrameworkElement
{
    private sealed class SelectableLineRun
    {
        public required int BlockIndex { get; init; }
        public required string Text { get; init; }
        public required Rect BoundsDip { get; init; }
        public required int DocStart { get; init; }
        public int DocEnd => DocStart + Text.Length;
        public required bool JoinsPreviousWithSpace { get; init; }
        public bool PrecededByHardLineBreak { get; init; }
        public required bool StartsNewBlock { get; init; }
        public TextLine? FormattedLine { get; init; }
        public int LineTextSourceStart { get; init; }
        public Point DrawOriginDip { get; init; }
        public IReadOnlyList<RecognizedSegment>? OriginalSegments { get; init; }
        public IReadOnlyList<RecognizedSegment>? SmartWordSegments { get; init; }
        public double ScaleX { get; init; } = 1.0;
        public Rect? ClipRectDip { get; init; }
        public bool IsOverflowBlock { get; init; }
        public string? FullBlockText { get; init; }
    }

    private sealed class DrawnOverlayEntry
    {
        public required int BlockIndex { get; init; }
        public required Brush BackgroundBrush { get; init; }
        public required IReadOnlyList<Rect> ErasureRectsDip { get; init; }
        public required Rect PlacementRectDip { get; init; }
        public required bool Clip { get; init; }
        public required IReadOnlyList<(TextLine Line, Point Origin)> VectorLines { get; init; }
        public required string FullText { get; init; }
    }

    private readonly List<SelectableLineRun> _runs = [];
    private readonly List<DrawnOverlayEntry> _drawnEntries = [];
    private readonly List<Rect> _pendingSkeletonRectsDip = [];
    private readonly List<TextLine> _ownedLines = [];
    private readonly StringBuilder _fullDocText = new();

    private BitmapSource? _sourceBitmap;
    private IReadOnlyList<EditableParagraphRow> _paragraphs = [];
    private IReadOnlyList<PlacedTranslationText> _placedTexts = [];
    private bool _showOriginalOverlay;
    private bool _clickSelectsWord;
    private double _bitmapScaleX = 1.0;
    private double _bitmapScaleY = 1.0;
    private double _pixelsPerDip = 1.0;

    private int? _anchorIndex;
    private int? _focusIndex;
    private bool _isDragging;
    private Point _mouseDownPoint;
    private Rect? _hoveredWordDip;
    private string? _lastTooltipText;

    public ImageCanvasPaneSide PaneSide { get; set; } = ImageCanvasPaneSide.Original;

    public event Action<CanvasSelectionEventArgs>? SelectionChanged;

    public bool HasSelection => GetSelectionRange() is { Length: > 0 };
    public string SelectedText => ExtractSelectedText();

    public SelectableImageCanvas()
    {
        Focusable = true;
        Cursor = Cursors.IBeam;
        SnapsToDevicePixels = true;
        Unloaded += (_, _) => DisposeOwnedLines();
    }

    public void SetContent(
        BitmapSource? originalBitmap,
        IReadOnlyList<EditableParagraphRow> paragraphs,
        IReadOnlyList<PlacedTranslationText>? placedTexts = null,
        bool showOriginalOverlay = false,
        bool clickSelectsWord = false)
    {
        var bitmapChanged = !ReferenceEquals(_sourceBitmap, originalBitmap);
        _sourceBitmap = originalBitmap;
        _paragraphs = paragraphs;
        _placedTexts = placedTexts ?? [];
        _showOriginalOverlay = showOriginalOverlay;
        _clickSelectsWord = clickSelectsWord;

        if (_sourceBitmap is not null)
        {
            _bitmapScaleX = _sourceBitmap.DpiX > 0 ? _sourceBitmap.DpiX / 96.0 : 1.0;
            _bitmapScaleY = _sourceBitmap.DpiY > 0 ? _sourceBitmap.DpiY / 96.0 : 1.0;
        }
        else
        {
            _bitmapScaleX = 1.0;
            _bitmapScaleY = 1.0;
        }

        var prevSelection = !bitmapChanged ? CaptureSelectionSnapshot() : null;
        if (bitmapChanged)
        {
            _anchorIndex = null;
            _focusIndex = null;
            _hoveredWordDip = null;
            _isDragging = false;
        }

        RebuildLayoutRuns();
        var selectionCleared = false;
        if (!bitmapChanged && prevSelection is { } snap)
        {
            if (!TryRestoreSelectionSnapshot(snap))
            {
                _anchorIndex = null;
                _focusIndex = null;
                selectionCleared = true;
            }
        }

        InvalidateMeasure();
        InvalidateVisual();
        if (selectionCleared)
        {
            SelectionChanged?.Invoke(new CanvasSelectionEventArgs(PaneSide, string.Empty, Rect.Empty, null, false));
        }
    }

    private sealed record SelectionSnapshot(
        int AnchorBlock,
        int AnchorOffsetInBlock,
        int FocusBlock,
        int FocusOffsetInBlock,
        string SelectedText);

    private SelectionSnapshot? CaptureSelectionSnapshot()
    {
        if (_anchorIndex is not { } a || _focusIndex is not { } f || a == f)
        {
            return null;
        }

        var text = ExtractSelectedText();
        if (string.IsNullOrEmpty(text))
        {
            return null;
        }

        if (!TryMapDocIndexToBlockOffset(a, out var aBlock, out var aOffset) ||
            !TryMapDocIndexToBlockOffset(f, out var fBlock, out var fOffset))
        {
            return null;
        }

        return new SelectionSnapshot(aBlock, aOffset, fBlock, fOffset, text);
    }

    private bool TryMapDocIndexToBlockOffset(int docIndex, out int blockIndex, out int offsetInBlock)
    {
        blockIndex = -1;
        offsetInBlock = 0;
        var clamped = Math.Clamp(docIndex, 0, _fullDocText.Length);
        var perBlockOffset = new Dictionary<int, int>();

        foreach (var run in _runs)
        {
            var curOffset = perBlockOffset.GetValueOrDefault(run.BlockIndex, 0);
            if (clamped >= run.DocStart && clamped <= run.DocEnd)
            {
                blockIndex = run.BlockIndex;
                offsetInBlock = curOffset + (clamped - run.DocStart);
                return true;
            }

            perBlockOffset[run.BlockIndex] = curOffset + run.Text.Length;
        }

        return false;
    }

    // WHY: Remap selection by (BlockIndex, offset) when earlier paragraphs finish streaming out-of-order so highlights and Ctrl+C never diverge.
    private bool TryRestoreSelectionSnapshot(SelectionSnapshot snap)
    {
        if (!TryMapBlockOffsetToDocIndex(snap.AnchorBlock, snap.AnchorOffsetInBlock, out var newAnchor) ||
            !TryMapBlockOffsetToDocIndex(snap.FocusBlock, snap.FocusOffsetInBlock, out var newFocus))
        {
            return false;
        }

        _anchorIndex = newAnchor;
        _focusIndex = newFocus;
        return string.Equals(ExtractSelectedText(), snap.SelectedText, StringComparison.Ordinal);
    }

    private bool TryMapBlockOffsetToDocIndex(int blockIndex, int offsetInBlock, out int docIndex)
    {
        docIndex = 0;
        var seen = 0;
        foreach (var run in _runs)
        {
            if (run.BlockIndex != blockIndex)
            {
                continue;
            }

            if (offsetInBlock >= seen && offsetInBlock <= seen + run.Text.Length)
            {
                docIndex = run.DocStart + (offsetInBlock - seen);
                return true;
            }

            seen += run.Text.Length;
        }

        return false;
    }

    public void ClearSelection(bool notify = true)
    {
        if (_anchorIndex is null && _focusIndex is null)
        {
            return;
        }

        _anchorIndex = null;
        _focusIndex = null;
        InvalidateVisual();
        if (notify)
        {
            SelectionChanged?.Invoke(new CanvasSelectionEventArgs(PaneSide, string.Empty, Rect.Empty, null, false));
        }
    }

    public void SelectAll()
    {
        if (_fullDocText.Length == 0)
        {
            return;
        }

        _anchorIndex = 0;
        _focusIndex = _fullDocText.Length;
        InvalidateVisual();
        EmitSelectionChanged(isDragging: false);
    }

    internal (int Start, int Length)? GetSelectionRange()
    {
        if (_anchorIndex is not { } a || _focusIndex is not { } f || _fullDocText.Length == 0)
        {
            return null;
        }

        var lo = Math.Clamp(Math.Min(a, f), 0, _fullDocText.Length);
        var hi = Math.Clamp(Math.Max(a, f), 0, _fullDocText.Length);
        return hi > lo ? (lo, hi - lo) : null;
    }

    internal int? GetParagraphIndexAtPoint(Point dipPoint)
    {
        var run = FindClosestRun(dipPoint, maxVerticalDistance: 12.0);
        return run?.BlockIndex;
    }

    internal int GetCharacterIndexAtPoint(Point dipPoint)
    {
        if (_runs.Count == 0)
        {
            return 0;
        }

        var run = FindClosestRun(dipPoint, maxVerticalDistance: double.PositiveInfinity);
        if (run is null)
        {
            return 0;
        }

        var localIdx = HitTestLocalCharacterIndex(run, dipPoint.X);
        return Math.Clamp(run.DocStart + localIdx, run.DocStart, run.DocEnd);
    }

    internal Rect GetSelectionAnchorRectDip()
    {
        var range = GetSelectionRange();
        if (range is not { Length: > 0 } sel)
        {
            return Rect.Empty;
        }

        var bounds = Rect.Empty;
        var selStart = sel.Start;
        var selEnd = sel.Start + sel.Length;
        foreach (var run in _runs)
        {
            var ovStart = Math.Max(selStart, run.DocStart);
            var ovEnd = Math.Min(selEnd, run.DocEnd);
            if (ovEnd <= ovStart)
            {
                continue;
            }

            foreach (var r in ComputeHighlightRects(run, ovStart - run.DocStart, ovEnd - ovStart))
            {
                bounds = bounds.IsEmpty ? r : Rect.Union(bounds, r);
            }
        }

        return bounds;
    }

    protected override void OnDpiChanged(DpiScale oldDpi, DpiScale newDpi)
    {
        base.OnDpiChanged(oldDpi, newDpi);
        _pixelsPerDip = newDpi.PixelsPerDip > 0 ? newDpi.PixelsPerDip : 1.0;
        RebuildLayoutRuns();
        InvalidateVisual();
    }

    protected override Size MeasureOverride(Size availableSize)
    {
        if (_sourceBitmap is null)
        {
            return Size.Empty;
        }

        return new Size(
            Math.Max(1.0, _sourceBitmap.PixelWidth / _bitmapScaleX),
            Math.Max(1.0, _sourceBitmap.PixelHeight / _bitmapScaleY));
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        if (_sourceBitmap is null)
        {
            return Size.Empty;
        }

        return new Size(
            Math.Max(1.0, _sourceBitmap.PixelWidth / _bitmapScaleX),
            Math.Max(1.0, _sourceBitmap.PixelHeight / _bitmapScaleY));
    }

    protected override void OnRender(DrawingContext dc)
    {
        base.OnRender(dc);
        if (_sourceBitmap is null)
        {
            return;
        }

        var dipW = Math.Max(1.0, _sourceBitmap.PixelWidth / _bitmapScaleX);
        var dipH = Math.Max(1.0, _sourceBitmap.PixelHeight / _bitmapScaleY);
        dc.DrawImage(_sourceBitmap, new Rect(0, 0, dipW, dipH));

        if (PaneSide == ImageCanvasPaneSide.Translated && !_showOriginalOverlay)
        {
            RenderTranslatedVectorOverlay(dc);
        }

        RenderHoverAndSelection(dc);
    }

    private void RenderTranslatedVectorOverlay(DrawingContext dc)
    {
        if (_pendingSkeletonRectsDip.Count > 0)
        {
            var pendingFill = new SolidColorBrush(ThemeManager.ToMediaColor(ThemeManager.Shared.CurrentVariants.Primary, 0x18));
            pendingFill.Freeze();
            var pendingBorder = new Pen(new SolidColorBrush(ThemeManager.ToMediaColor(ThemeManager.Shared.CurrentVariants.Primary, 0x40)), 0.8);
            pendingBorder.Freeze();
            foreach (var r in _pendingSkeletonRectsDip)
            {
                dc.DrawRoundedRectangle(pendingFill, pendingBorder, r, 3.0, 3.0);
            }
        }

        // WHY: Paint all background masks before vector glyphs so neighboring masks never clip rendered characters.
        foreach (var entry in _drawnEntries)
        {
            foreach (var mask in entry.ErasureRectsDip)
            {
                dc.DrawRoundedRectangle(entry.BackgroundBrush, null, mask, 2.0, 2.0);
            }
        }

        foreach (var entry in _drawnEntries)
        {
            if (entry.Clip)
            {
                dc.PushClip(new RectangleGeometry(entry.PlacementRectDip));
            }

            foreach (var (line, origin) in entry.VectorLines)
            {
                line.Draw(dc, origin, InvertAxes.None);
            }

            if (entry.Clip)
            {
                dc.Pop();
            }
        }
    }

    private void RenderHoverAndSelection(DrawingContext dc)
    {
        var variants = ThemeManager.Shared.CurrentVariants;
        if (_hoveredWordDip is { IsEmpty: false } hover && !_isDragging)
        {
            var hoverFill = new SolidColorBrush(ThemeManager.ToMediaColor(variants.Primary, 0x1E));
            var hoverPen = new Pen(new SolidColorBrush(ThemeManager.ToMediaColor(variants.Primary, 0x90)), 1.0);
            hoverFill.Freeze();
            hoverPen.Freeze();
            var padded = new Rect(hover.X - 1.5, hover.Y - 1.0, hover.Width + 3.0, hover.Height + 2.0);
            dc.DrawRoundedRectangle(hoverFill, hoverPen, padded, 2.5, 2.5);
        }

        var range = GetSelectionRange();
        if (range is not { Length: > 0 } sel)
        {
            return;
        }

        // WHY: Semi-transparent primary highlight keeps both original bitmap glyphs and vector translated glyphs legible while selected.
        var selFill = new SolidColorBrush(ThemeManager.ToMediaColor(variants.Primary, 0x4A));
        selFill.Freeze();
        var selStart = sel.Start;
        var selEnd = sel.Start + sel.Length;

        foreach (var run in _runs)
        {
            var ovStart = Math.Max(selStart, run.DocStart);
            var ovEnd = Math.Min(selEnd, run.DocEnd);
            if (ovEnd <= ovStart)
            {
                continue;
            }

            foreach (var rect in ComputeHighlightRects(run, ovStart - run.DocStart, ovEnd - ovStart))
            {
                dc.DrawRoundedRectangle(selFill, null, rect, 2.0, 2.0);
            }
        }
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonDown(e);
        Focus();
        var pos = e.GetPosition(this);
        _mouseDownPoint = pos;

        if (_runs.Count == 0)
        {
            ClearSelection();
            return;
        }

        if (e.ClickCount >= 3)
        {
            var hitRun = FindClosestRun(pos, maxVerticalDistance: 14.0);
            if (hitRun is not null)
            {
                SelectBlock(hitRun.BlockIndex);
                e.Handled = true;
                return;
            }
        }

        if (e.ClickCount == 2)
        {
            if (TrySelectWordAt(pos))
            {
                e.Handled = true;
                return;
            }
        }

        if ((Keyboard.Modifiers & ModifierKeys.Shift) == ModifierKeys.Shift && _anchorIndex is { } existingAnchor)
        {
            _focusIndex = GetCharacterIndexAtPoint(pos);
            InvalidateVisual();
            EmitSelectionChanged(isDragging: false);
            e.Handled = true;
            return;
        }

        var hitIndex = GetCharacterIndexAtPoint(pos);
        _anchorIndex = hitIndex;
        _focusIndex = hitIndex;
        _isDragging = true;
        _hoveredWordDip = null;
        CaptureMouse();
        InvalidateVisual();
        e.Handled = true;
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        base.OnMouseMove(e);
        var pos = e.GetPosition(this);

        if (_isDragging && _anchorIndex is not null)
        {
            var nextFocus = GetCharacterIndexAtPoint(pos);
            if (nextFocus != _focusIndex)
            {
                _focusIndex = nextFocus;
                InvalidateVisual();
                EmitSelectionChanged(isDragging: true);
            }

            e.Handled = true;
            return;
        }

        UpdateHoverAndOverflowTooltip(pos);
    }

    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        base.OnMouseLeftButtonUp(e);
        if (!_isDragging)
        {
            return;
        }

        var pos = e.GetPosition(this);
        _isDragging = false;
        ReleaseMouseCapture();

        var dx = pos.X - _mouseDownPoint.X;
        var dy = pos.Y - _mouseDownPoint.Y;
        var moved = Math.Sqrt((dx * dx) + (dy * dy));
        if (moved < 3.0)
        {
            if (_clickSelectsWord && TrySelectWordAt(pos))
            {
                e.Handled = true;
                return;
            }

            ClearSelection();
            e.Handled = true;
            return;
        }

        _focusIndex = GetCharacterIndexAtPoint(pos);
        InvalidateVisual();
        EmitSelectionChanged(isDragging: false);
        e.Handled = true;
    }

    protected override void OnMouseLeave(MouseEventArgs e)
    {
        base.OnMouseLeave(e);
        if (_hoveredWordDip is not null)
        {
            _hoveredWordDip = null;
            InvalidateVisual();
        }
    }

    private void UpdateHoverAndOverflowTooltip(Point pos)
    {
        Rect? nextHover = null;
        string? nextTip = null;

        var hitRun = FindClosestRun(pos, maxVerticalDistance: 8.0);
        if (hitRun is not null)
        {
            if (PaneSide == ImageCanvasPaneSide.Translated && hitRun.IsOverflowBlock && !string.IsNullOrWhiteSpace(hitRun.FullBlockText))
            {
                nextTip = hitRun.FullBlockText;
            }

            var hoverSegs = hitRun.SmartWordSegments ?? hitRun.OriginalSegments;
            if (_clickSelectsWord && PaneSide == ImageCanvasPaneSide.Original && hoverSegs is { Count: > 0 } segs)
            {
                var pxX = pos.X * _bitmapScaleX;
                foreach (var seg in segs)
                {
                    if (pxX >= seg.Box.MinX - 2 && pxX <= seg.Box.MaxX + 2)
                    {
                        nextHover = new Rect(
                            seg.Box.MinX / _bitmapScaleX,
                            seg.Box.MinY / _bitmapScaleY,
                            Math.Max(2.0, seg.Box.Width / _bitmapScaleX),
                            Math.Max(2.0, seg.Box.Height / _bitmapScaleY));
                        break;
                    }
                }
            }
        }

        if (nextTip != _lastTooltipText)
        {
            _lastTooltipText = nextTip;
            ToolTip = nextTip;
        }

        if (nextHover != _hoveredWordDip)
        {
            _hoveredWordDip = nextHover;
            InvalidateVisual();
        }
    }

    private bool TrySelectWordAt(Point pos)
    {
        var run = FindClosestRun(pos, maxVerticalDistance: 10.0);
        if (run is null || run.Text.Length == 0)
        {
            return false;
        }

        // WHY: Use merged smart-token word bounds on original pixels so emails, times, and ticket-42 select whole on click or double-click.
        var wordSegs = run.SmartWordSegments ?? run.OriginalSegments;
        if (wordSegs is { Count: > 0 } segs)
        {
            var pxX = pos.X * _bitmapScaleX;
            foreach (var seg in segs)
            {
                if (pxX >= seg.Box.MinX - 3 && pxX <= seg.Box.MaxX + 3)
                {
                    var s = Math.Clamp(seg.Start, 0, run.Text.Length);
                    var len = Math.Clamp(seg.Length, 0, run.Text.Length - s);
                    if (len > 0)
                    {
                        _anchorIndex = run.DocStart + s;
                        _focusIndex = run.DocStart + s + len;
                        InvalidateVisual();
                        EmitSelectionChanged(isDragging: false);
                        return true;
                    }
                }
            }
        }

        var local = Math.Clamp(HitTestLocalCharacterIndex(run, pos.X), 0, Math.Max(0, run.Text.Length - 1));
        var (wStart, wEnd) = ExpandWordRange(run.Text, local);
        if (wEnd <= wStart)
        {
            return false;
        }

        _anchorIndex = run.DocStart + wStart;
        _focusIndex = run.DocStart + wEnd;
        InvalidateVisual();
        EmitSelectionChanged(isDragging: false);
        return true;
    }

    private void SelectBlock(int blockIndex)
    {
        int start = -1, end = -1;
        foreach (var run in _runs)
        {
            if (run.BlockIndex != blockIndex)
            {
                continue;
            }

            if (start < 0) start = run.DocStart;
            end = run.DocEnd;
        }

        if (start >= 0 && end > start)
        {
            _anchorIndex = start;
            _focusIndex = end;
            InvalidateVisual();
            EmitSelectionChanged(isDragging: false);
        }
    }

    private static (int Start, int End) ExpandWordRange(string text, int index)
    {
        if (string.IsNullOrEmpty(text))
        {
            return (0, 0);
        }

        var i = Math.Clamp(index, 0, text.Length - 1);
        var ch = text[i];
        if (OcrGeometry.IsCjkChar(ch))
        {
            var s = i;
            var e = i + 1;
            while (s > 0 && OcrGeometry.IsCjkChar(text[s - 1])) s--;
            while (e < text.Length && OcrGeometry.IsCjkChar(text[e])) e++;
            return (s, e);
        }

        if (char.IsWhiteSpace(ch))
        {
            return (i, i + 1);
        }

        static bool IsWordTokenChar(char c) =>
            char.IsLetterOrDigit(c) || c is '_' or '-' or '@' or '#' or '.' or ':' or '\'' or '’';

        var start = i;
        var end = i + 1;
        while (start > 0 && IsWordTokenChar(text[start - 1])) start--;
        while (end < text.Length && IsWordTokenChar(text[end])) end++;
        return (start, end);
    }

    private void EmitSelectionChanged(bool isDragging)
    {
        var text = ExtractSelectedText();
        var anchorRect = GetSelectionAnchorRectDip();
        int? blockIdx = null;
        if (GetSelectionRange() is { Length: > 0 } sel)
        {
            foreach (var run in _runs)
            {
                if (sel.Start < run.DocEnd && sel.Start + sel.Length > run.DocStart)
                {
                    blockIdx = run.BlockIndex;
                    break;
                }
            }
        }

        SelectionChanged?.Invoke(new CanvasSelectionEventArgs(PaneSide, text, anchorRect, blockIdx, isDragging));
    }

    private string ExtractSelectedText()
    {
        var range = GetSelectionRange();
        if (range is not { Length: > 0 } sel)
        {
            return string.Empty;
        }

        var selStart = sel.Start;
        var selEnd = sel.Start + sel.Length;
        var sb = new StringBuilder(sel.Length + 16);
        int? lastBlock = null;
        string? lastSlice = null;

        foreach (var run in _runs)
        {
            var ovStart = Math.Max(selStart, run.DocStart);
            var ovEnd = Math.Min(selEnd, run.DocEnd);
            if (ovEnd <= ovStart)
            {
                continue;
            }

            var slice = run.Text.Substring(ovStart - run.DocStart, ovEnd - ovStart);
            if (sb.Length > 0 && lastSlice is not null)
            {
                if (lastBlock != run.BlockIndex)
                {
                    sb.Append(Environment.NewLine);
                    sb.Append(Environment.NewLine);
                }
                else if (run.PrecededByHardLineBreak)
                {
                    sb.Append(Environment.NewLine);
                }
                else if (run.JoinsPreviousWithSpace)
                {
                    var prevChar = lastSlice[^1];
                    var nextChar = slice[0];
                    if (prevChar == '-' && char.IsLower(nextChar) && lastSlice.Length > 1 && char.IsLetter(lastSlice[^2]))
                    {
                        sb.Length -= 1;
                    }
                    else if (!char.IsWhiteSpace(prevChar) && !char.IsWhiteSpace(nextChar) &&
                             !(OcrGeometry.IsCjkChar(prevChar) || OcrGeometry.IsCjkChar(nextChar)))
                    {
                        sb.Append(' ');
                    }
                }
            }

            sb.Append(slice);
            lastBlock = run.BlockIndex;
            lastSlice = slice;
        }

        return sb.ToString();
    }

    private SelectableLineRun? FindClosestRun(Point pt, double maxVerticalDistance)
    {
        SelectableLineRun? best = null;
        var bestVert = double.PositiveInfinity;
        var bestHoriz = double.PositiveInfinity;

        foreach (var run in _runs)
        {
            var b = run.BoundsDip;
            var dy = pt.Y < b.Top ? b.Top - pt.Y : (pt.Y > b.Bottom ? pt.Y - b.Bottom : 0.0);
            if (dy > maxVerticalDistance)
            {
                continue;
            }

            var dx = pt.X < b.Left ? b.Left - pt.X : (pt.X > b.Right ? pt.X - b.Right : 0.0);
            // WHY: Prefer a line beside the pointer over a slightly closer line vertically in another column.
            if (dy < bestVert - 0.5 || (Math.Abs(dy - bestVert) <= 0.5 && dx < bestHoriz))
            {
                bestVert = dy;
                bestHoriz = dx;
                best = run;
                if (dy == 0 && dx == 0)
                {
                    break;
                }
            }
        }

        return best;
    }

    private int HitTestLocalCharacterIndex(SelectableLineRun run, double dipX)
    {
        if (run.Text.Length == 0)
        {
            return 0;
        }

        var localX = dipX - run.DrawOriginDip.X;
        if (localX <= 0)
        {
            return 0;
        }

        if (run.FormattedLine is { } line)
        {
            var hit = line.GetCharacterHitFromDistance(localX);
            var localOffset = (hit.FirstCharacterIndex - run.LineTextSourceStart) + hit.TrailingLength;
            return Math.Clamp(localOffset, 0, run.Text.Length);
        }

        if (run.OriginalSegments is { Count: > 0 } segs)
        {
            var pxX = dipX * run.ScaleX;
            foreach (var seg in segs)
            {
                if (pxX <= seg.Box.MaxX)
                {
                    if (pxX <= seg.Box.MinX)
                    {
                        return Math.Clamp(seg.Start, 0, run.Text.Length);
                    }

                    var frac = (pxX - seg.Box.MinX) / Math.Max(1.0, seg.Box.Width);
                    var offset = (int)Math.Round(frac * seg.Length);
                    return Math.Clamp(seg.Start + offset, 0, run.Text.Length);
                }
            }

            return run.Text.Length;
        }

        var ratio = Math.Clamp(localX / Math.Max(1.0, run.BoundsDip.Width), 0.0, 1.0);
        return Math.Clamp((int)Math.Round(ratio * run.Text.Length), 0, run.Text.Length);
    }

    private IReadOnlyList<Rect> ComputeHighlightRects(SelectableLineRun run, int localStart, int localLength)
    {
        if (localLength <= 0 || run.Text.Length == 0)
        {
            return [];
        }

        if (run.FormattedLine is { } line)
        {
            var bounds = line.GetTextBounds(run.LineTextSourceStart + localStart, localLength);
            if (bounds is { Count: > 0 })
            {
                var rects = new List<Rect>(bounds.Count);
                foreach (var tb in bounds)
                {
                    var r = tb.Rectangle;
                    var moved = new Rect(
                        run.DrawOriginDip.X + r.X,
                        run.DrawOriginDip.Y + r.Y,
                        Math.Max(2.0, r.Width),
                        Math.Max(2.0, r.Height));
                    if (run.ClipRectDip is { } clip)
                    {
                        moved = Rect.Intersect(moved, clip);
                    }

                    if (!moved.IsEmpty && moved.Width > 0 && moved.Height > 0)
                    {
                        rects.Add(moved);
                    }
                }

                return rects;
            }
        }

        var localEnd = localStart + localLength;
        var x0 = EstimateCharXDip(run, localStart);
        var x1 = EstimateCharXDip(run, localEnd);
        if (x1 < x0) (x0, x1) = (x1, x0);
        return [new Rect(x0, run.BoundsDip.Top, Math.Max(3.0, x1 - x0), Math.Max(3.0, run.BoundsDip.Height))];
    }

    private double EstimateCharXDip(SelectableLineRun run, int localIndex)
    {
        var clamped = Math.Clamp(localIndex, 0, run.Text.Length);
        if (run.OriginalSegments is { Count: > 0 } segs)
        {
            foreach (var seg in segs)
            {
                if (clamped >= seg.Start && clamped <= seg.End)
                {
                    var frac = seg.Length > 0 ? (double)(clamped - seg.Start) / seg.Length : 0.0;
                    return (seg.Box.MinX + (frac * seg.Box.Width)) / run.ScaleX;
                }
            }

            if (clamped <= segs[0].Start)
            {
                return segs[0].Box.MinX / run.ScaleX;
            }

            return segs[^1].Box.MaxX / run.ScaleX;
        }

        var fracFallback = run.Text.Length > 0 ? (double)clamped / run.Text.Length : 0.0;
        return run.BoundsDip.Left + (fracFallback * run.BoundsDip.Width);
    }

    private void RebuildLayoutRuns()
    {
        DisposeOwnedLines();
        _runs.Clear();
        _drawnEntries.Clear();
        _pendingSkeletonRectsDip.Clear();
        _fullDocText.Clear();

        if (_sourceBitmap is null)
        {
            return;
        }

        var dpi = VisualTreeHelper.GetDpi(this);
        _pixelsPerDip = dpi.PixelsPerDip > 0 ? dpi.PixelsPerDip : _bitmapScaleX;

        if (PaneSide == ImageCanvasPaneSide.Original || _showOriginalOverlay)
        {
            BuildOriginalRuns();
            return;
        }

        BuildTranslatedRuns();
    }

    private void BuildOriginalRuns()
    {
        for (var bIdx = 0; bIdx < _paragraphs.Count; bIdx++)
        {
            var p = _paragraphs[bIdx].Paragraph;
            var lines = p.EffectiveLines;
            for (var lIdx = 0; lIdx < lines.Count; lIdx++)
            {
                var line = lines[lIdx];
                var text = line.Text.Trim();
                if (string.IsNullOrEmpty(text))
                {
                    continue;
                }

                var rectDip = new Rect(
                    line.Box.MinX / _bitmapScaleX,
                    line.Box.MinY / _bitmapScaleY,
                    Math.Max(2.0, line.Box.Width / _bitmapScaleX),
                    Math.Max(2.0, line.Box.Height / _bitmapScaleY));

                var segs = line.EffectiveSegments.Count > 0
                    ? RebaseSegmentsForTrimmed(line.Text, text, line.EffectiveSegments)
                    : OcrGeometry.BuildProportionalSegments(text, line.Box);
                var smartSegs = BuildSmartWordSegments(line, text);

                var docStart = _fullDocText.Length;
                _fullDocText.Append(text);
                _runs.Add(new SelectableLineRun
                {
                    BlockIndex = bIdx,
                    Text = text,
                    BoundsDip = rectDip,
                    DrawOriginDip = rectDip.TopLeft,
                    DocStart = docStart,
                    JoinsPreviousWithSpace = lIdx > 0,
                    StartsNewBlock = lIdx == 0,
                    OriginalSegments = segs,
                    SmartWordSegments = smartSegs,
                    ScaleX = _bitmapScaleX,
                });
            }
        }
    }

    private void BuildTranslatedRuns()
    {
        var formatter = TextFormatter.Create(TextFormattingMode.Ideal);
        var placedByBlock = new Dictionary<int, PlacedTranslationText>(_placedTexts.Count);
        foreach (var pt in _placedTexts)
        {
            placedByBlock[pt.BlockIndex] = pt;
        }

        for (var bIdx = 0; bIdx < _paragraphs.Count; bIdx++)
        {
            var row = _paragraphs[bIdx];
            if (!placedByBlock.TryGetValue(bIdx, out var placed))
            {
                if (row.IsPending)
                {
                    foreach (var ln in row.Paragraph.EffectiveLines)
                    {
                        _pendingSkeletonRectsDip.Add(new Rect(
                            ln.Box.MinX / _bitmapScaleX,
                            ln.Box.MinY / _bitmapScaleY,
                            Math.Max(4.0, ln.Box.Width / _bitmapScaleX),
                            Math.Max(4.0, ln.Box.Height / _bitmapScaleY)));
                    }
                }

                continue;
            }

            if (placed.IsPreserved)
            {
                var lines = row.Paragraph.EffectiveLines;
                for (var lIdx = 0; lIdx < lines.Count; lIdx++)
                {
                    var line = lines[lIdx];
                    var text = line.Text.Trim();
                    if (string.IsNullOrEmpty(text)) continue;

                    var rectDip = new Rect(
                        line.Box.MinX / _bitmapScaleX,
                        line.Box.MinY / _bitmapScaleY,
                        Math.Max(2.0, line.Box.Width / _bitmapScaleX),
                        Math.Max(2.0, line.Box.Height / _bitmapScaleY));
                    var segs = line.EffectiveSegments.Count > 0
                        ? RebaseSegmentsForTrimmed(line.Text, text, line.EffectiveSegments)
                        : OcrGeometry.BuildProportionalSegments(text, line.Box);
                    var smartSegs = BuildSmartWordSegments(line, text);

                    var docStart = _fullDocText.Length;
                    _fullDocText.Append(text);
                    _runs.Add(new SelectableLineRun
                    {
                        BlockIndex = bIdx,
                        Text = text,
                        BoundsDip = rectDip,
                        DrawOriginDip = rectDip.TopLeft,
                        DocStart = docStart,
                        JoinsPreviousWithSpace = lIdx > 0,
                        StartsNewBlock = lIdx == 0,
                        OriginalSegments = segs,
                        SmartWordSegments = smartSegs,
                        ScaleX = _bitmapScaleX,
                    });
                }

                continue;
            }

            var style = placed.Style ?? new SampledParagraphStyle(RgbPixel.White, RgbPixel.Black, placed.Placement.IsBold, placed.Placement.FontSize);
            var bgBrush = TranslatedImageRenderer.CreateBackgroundBrush(style);
            var fgBrush = new SolidColorBrush(style.Foreground.ToMediaColor());
            fgBrush.Freeze();

            var masksPx = placed.ErasureRects ?? [placed.Placement.Rect];
            var masksDip = new List<Rect>(masksPx.Count);
            foreach (var m in masksPx)
            {
                masksDip.Add(new Rect(
                    m.X / _bitmapScaleX,
                    m.Y / _bitmapScaleY,
                    Math.Max(1.0, m.Width / _bitmapScaleX),
                    Math.Max(1.0, m.Height / _bitmapScaleY)));
            }

            var rectDipPlaced = new Rect(
                placed.Placement.Rect.X / _bitmapScaleX,
                placed.Placement.Rect.Y / _bitmapScaleY,
                Math.Max(1.0, placed.Placement.Rect.Width / _bitmapScaleX),
                Math.Max(1.0, placed.Placement.Rect.Height / _bitmapScaleY));

            var fontSizeDip = Math.Max(1.0, placed.Placement.FontSize / _bitmapScaleY);
            var typeface = new Typeface(
                TranslatedImageRenderer.TranslationFontFamily,
                FontStyles.Normal,
                placed.Placement.IsBold ? FontWeights.SemiBold : FontWeights.Normal,
                FontStretches.Normal);
            var runProps = new SimpleTextRunProperties(typeface, fontSizeDip, fgBrush, _pixelsPerDip);
            var paraProps = new SimpleTextParagraphProperties(runProps, TextWrapping.Wrap);

            // WHY: Format translated text once with WPF TextFormatter so drawn glyphs and character-level selection bounds are guaranteed 1:1 identical.
            var textSource = new SimpleTextSource(placed.Text, runProps);
            var rawLines = new List<(TextLine Line, int Start, int Length)>();
            var textIndex = 0;
            double totalHeightDip = 0;
            var extraSpacingDip = placed.Placement.LineSpacing / _bitmapScaleY;

            while (textIndex < placed.Text.Length)
            {
                var tLine = formatter.FormatLine(textSource, textIndex, Math.Max(1.0, rectDipPlaced.Width), paraProps, null);
                if (tLine is null || tLine.Length <= 0)
                {
                    tLine?.Dispose();
                    break;
                }

                _ownedLines.Add(tLine);
                rawLines.Add((tLine, textIndex, tLine.Length));
                totalHeightDip += tLine.Height;
                if (rawLines.Count > 1 && extraSpacingDip > 0)
                {
                    totalHeightDip += extraSpacingDip;
                }

                textIndex += tLine.Length;
            }

            var vOffset = style.LineCount <= 1
                ? Math.Max(0, (rectDipPlaced.Height - totalHeightDip) * 0.5)
                : 0;
            var curY = rectDipPlaced.Y + vOffset;
            var vectorLines = new List<(TextLine Line, Point Origin)>(rawLines.Count);

            var prevEndedWithHardBreak = false;
            for (var li = 0; li < rawLines.Count; li++)
            {
                var (tLine, start, length) = rawLines[li];
                var origin = new Point(rectDipPlaced.X, curY);
                vectorLines.Add((tLine, origin));

                // WHY: WPF TextFormatter includes TextEndOfParagraph/TextEndOfLine in TextLine.Length; strip NewlineLength before slicing the source string.
                var visibleLen = Math.Clamp(length - tLine.NewlineLength, 0, Math.Max(0, placed.Text.Length - start));
                var slice = visibleLen > 0 ? placed.Text.Substring(start, visibleLen) : string.Empty;
                var endedWithExplicitNewline = start + visibleLen < placed.Text.Length && placed.Text[start + visibleLen] == '\n';

                if (slice.Length > 0)
                {
                    var lineBounds = new Rect(
                        origin.X,
                        origin.Y,
                        Math.Max(2.0, Math.Min(rectDipPlaced.Width, Math.Max(tLine.WidthIncludingTrailingWhitespace, tLine.Width))),
                        Math.Max(2.0, tLine.Height));

                    var docStart = _fullDocText.Length;
                    _fullDocText.Append(slice);
                    _runs.Add(new SelectableLineRun
                    {
                        BlockIndex = bIdx,
                        Text = slice,
                        BoundsDip = lineBounds,
                        DrawOriginDip = origin,
                        DocStart = docStart,
                        JoinsPreviousWithSpace = false,
                        PrecededByHardLineBreak = prevEndedWithHardBreak,
                        StartsNewBlock = li == 0,
                        FormattedLine = tLine,
                        LineTextSourceStart = start,
                        ClipRectDip = placed.Placement.Overflows ? rectDipPlaced : null,
                        IsOverflowBlock = placed.Placement.Overflows,
                        FullBlockText = placed.Text,
                    });
                }

                prevEndedWithHardBreak = endedWithExplicitNewline;
                curY += tLine.Height + extraSpacingDip;
            }

            _drawnEntries.Add(new DrawnOverlayEntry
            {
                BlockIndex = bIdx,
                BackgroundBrush = bgBrush,
                ErasureRectsDip = masksDip,
                PlacementRectDip = rectDipPlaced,
                Clip = placed.Placement.Overflows,
                VectorLines = vectorLines,
                FullText = placed.Text,
            });
        }
    }

    private static IReadOnlyList<RecognizedSegment>? BuildSmartWordSegments(RecognizedLine line, string trimmedText)
    {
        var smartWords = OcrGeometry.ExtractSmartWordsFromLine(line);
        if (smartWords.Count == 0)
        {
            return null;
        }

        var result = new List<RecognizedSegment>(smartWords.Count);
        var cursor = 0;
        foreach (var word in smartWords)
        {
            if (string.IsNullOrEmpty(word.Text))
            {
                continue;
            }

            var idx = trimmedText.IndexOf(word.Text, cursor, StringComparison.Ordinal);
            if (idx < 0)
            {
                idx = trimmedText.IndexOf(word.Text, StringComparison.Ordinal);
            }

            if (idx >= 0)
            {
                result.Add(new RecognizedSegment(idx, word.Text.Length, new ScreenRect(word.X, word.Y, word.Width, word.Height)));
                cursor = Math.Min(trimmedText.Length, idx + word.Text.Length);
            }
        }

        return result.Count > 0 ? result : null;
    }

    private static IReadOnlyList<RecognizedSegment> RebaseSegmentsForTrimmed(
        string raw,
        string trimmed,
        IReadOnlyList<RecognizedSegment> segments)
    {
        var skip = raw.IndexOf(trimmed, StringComparison.Ordinal);
        if (skip <= 0 && trimmed.Length == raw.Length)
        {
            return segments;
        }

        if (skip < 0) skip = 0;
        var rebased = new List<RecognizedSegment>(segments.Count);
        foreach (var s in segments)
        {
            var ns = s.Start - skip;
            var ne = s.End - skip;
            if (ns >= 0 && ne <= trimmed.Length && ne > ns)
            {
                rebased.Add(new RecognizedSegment(ns, ne - ns, s.Box));
            }
        }

        return rebased;
    }

    private void DisposeOwnedLines()
    {
        foreach (var line in _ownedLines)
        {
            line.Dispose();
        }

        _ownedLines.Clear();
    }

    private sealed class SimpleTextSource : TextSource
    {
        private readonly string _text;
        private readonly TextRunProperties _props;

        public SimpleTextSource(string text, TextRunProperties props)
        {
            _text = text;
            _props = props;
        }

        public override TextRun GetTextRun(int textSourceCharacterIndex)
        {
            if (textSourceCharacterIndex < 0 || textSourceCharacterIndex >= _text.Length)
            {
                return new TextEndOfParagraph(1);
            }

            var nl = _text.IndexOf('\n', textSourceCharacterIndex);
            if (nl == textSourceCharacterIndex)
            {
                return new TextEndOfLine(1);
            }

            var len = nl > textSourceCharacterIndex
                ? nl - textSourceCharacterIndex
                : _text.Length - textSourceCharacterIndex;
            return new TextCharacters(_text, textSourceCharacterIndex, len, _props);
        }

        public override TextSpan<CultureSpecificCharacterBufferRange> GetPrecedingText(int textSourceCharacterIndexLimit) =>
            new(0, new CultureSpecificCharacterBufferRange(CultureInfo.CurrentUICulture, new CharacterBufferRange(string.Empty, 0, 0)));

        public override int GetTextEffectCharacterIndexFromTextSourceCharacterIndex(int textSourceCharacterIndex) =>
            textSourceCharacterIndex;
    }

    private sealed class SimpleTextRunProperties : TextRunProperties
    {
        public SimpleTextRunProperties(Typeface typeface, double fontSize, Brush foreground, double pixelsPerDip)
        {
            Typeface = typeface;
            FontRenderingEmSize = fontSize;
            FontHintingEmSize = fontSize;
            ForegroundBrush = foreground;
            PixelsPerDip = pixelsPerDip;
        }

        public override Typeface Typeface { get; }
        public override double FontRenderingEmSize { get; }
        public override double FontHintingEmSize { get; }
        public override TextDecorationCollection TextDecorations => null!;
        public override Brush ForegroundBrush { get; }
        public override Brush BackgroundBrush => null!;
        public override CultureInfo CultureInfo => CultureInfo.CurrentUICulture;
        public override TextEffectCollection TextEffects => null!;
    }

    private sealed class SimpleTextParagraphProperties : TextParagraphProperties
    {
        public SimpleTextParagraphProperties(TextRunProperties defaultProps, TextWrapping wrapping)
        {
            DefaultTextRunProperties = defaultProps;
            TextWrapping = wrapping;
        }

        public override FlowDirection FlowDirection => FlowDirection.LeftToRight;
        public override TextAlignment TextAlignment => TextAlignment.Left;
        public override double LineHeight => 0;
        public override bool FirstLineInParagraph => false;
        public override TextRunProperties DefaultTextRunProperties { get; }
        public override TextWrapping TextWrapping { get; }
        public override TextMarkerProperties TextMarkerProperties => null!;
        public override double Indent => 0;
    }
}
