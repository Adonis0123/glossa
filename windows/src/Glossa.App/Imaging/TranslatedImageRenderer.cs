using System.Globalization;
using System.IO;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Glossa.Core;

namespace Glossa.App.Imaging;

public readonly record struct RgbPixel(byte R, byte G, byte B)
{
    public static readonly RgbPixel Black = new(0, 0, 0);
    public static readonly RgbPixel White = new(255, 255, 255);

    private static readonly double[] LinearLut = CreateLut();

    private static double[] CreateLut()
    {
        var table = new double[256];
        for (var i = 0; i < 256; i++)
        {
            var c = i / 255.0;
            table[i] = c <= 0.03928 ? c / 12.92 : Math.Pow((c + 0.055) / 1.055, 2.4);
        }

        return table;
    }

    public double Luminance => (0.2126 * LinearLut[R]) + (0.7152 * LinearLut[G]) + (0.0722 * LinearLut[B]);

    public double ContrastWith(RgbPixel other)
    {
        var a = Luminance;
        var b = other.Luminance;
        return (Math.Max(a, b) + 0.05) / (Math.Min(a, b) + 0.05);
    }

    public int DistanceL1(RgbPixel other) =>
        Math.Abs(R - other.R) + Math.Abs(G - other.G) + Math.Abs(B - other.B);

    public Color ToMediaColor() => Color.FromRgb(R, G, B);
}

public sealed record SampledParagraphStyle(
    RgbPixel Background,
    RgbPixel Foreground,
    bool IsBold,
    double FontSize,
    double LineHeight = 14.0,
    int LineCount = 1,
    RgbPixel? BackgroundEnd = null);

public sealed record ParagraphTranslationBlock(
    OcrParagraph Paragraph,
    string SourceText,
    string? TranslatedText,
    bool IsPending = false,
    string? ErrorMessage = null,
    bool IsSourceCorrected = false);

public sealed record TextLayoutItem(
    Rect Box,
    double LineHeight,
    string Text,
    bool IsBold,
    int LineCount = 1,
    LayoutBlockKind BlockKind = LayoutBlockKind.Auto);

public sealed record TextLayoutPlacement(
    Rect Rect,
    double FontSize,
    bool IsBold,
    double LineSpacing,
    bool Overflows,
    bool Limited = false);

public sealed record PlacedTranslationText(
    int BlockIndex,
    string Text,
    TextLayoutPlacement Placement,
    bool IsPreserved = false,
    SampledParagraphStyle? Style = null,
    IReadOnlyList<Rect>? ErasureRects = null);

public sealed record ComputedTranslationLayout(
    IReadOnlyList<SampledParagraphStyle> SampledStyles,
    IReadOnlyList<PlacedTranslationText> PlacedTexts,
    IReadOnlyList<Rect> VisualObstacles);

public sealed record RenderedTranslationImage(
    BitmapSource Image,
    IReadOnlyList<SampledParagraphStyle> SampledStyles,
    IReadOnlyList<PlacedTranslationText>? Placements = null)
{
    public IReadOnlyList<PlacedTranslationText> PlacedTexts => Placements ?? [];
    public bool HasOverflow => PlacedTexts.Any(p => !p.IsPreserved && p.Placement.Overflows);
    public bool HasLimitedSize => PlacedTexts.Any(p => !p.IsPreserved && p.Placement.Limited);
}

public static class TranslatedTextLayout
{
    public const double MinimumFontSize = 10.0;
    public const double GroupTolerance = 0.1;
    public const double Margin = 4.0;
    public const double Padding = 2.0;

    public static double OriginalSize(double lineHeight) => Math.Max(MinimumFontSize, lineHeight * 0.78);

    public static Rect? Padded(Rect box, Rect bounds, IReadOnlyList<Rect>? obstacles = null)
    {
        if (box.IsEmpty || bounds.IsEmpty || box.Width <= 0 || box.Height <= 0 || bounds.Width <= 0 || bounds.Height <= 0)
        {
            return null;
        }

        var expanded = Rect.Intersect(
            new Rect(box.X - Padding, box.Y - Padding, box.Width + (Padding * 2), box.Height + (Padding * 2)),
            bounds);
        if (expanded.IsEmpty || expanded.Width <= 0 || expanded.Height <= 0)
        {
            return null;
        }

        var left = expanded.Left;
        var right = expanded.Right;
        var top = expanded.Top;
        var bottom = expanded.Bottom;

        if (obstacles is { Count: > 0 })
        {
            var nearby = new Rect(
                expanded.X - Padding,
                expanded.Y - Padding,
                expanded.Width + (Padding * 2),
                expanded.Height + (Padding * 2));

            foreach (var other in obstacles)
            {
                if (!nearby.IntersectsWith(other))
                {
                    continue;
                }

                if (other.Right <= box.Left) left = Math.Max(left, (other.Right + box.Left) / 2.0);
                if (other.Left >= box.Right) right = Math.Min(right, (other.Left + box.Right) / 2.0);
                if (other.Bottom <= box.Top) top = Math.Max(top, (other.Bottom + box.Top) / 2.0);
                if (other.Top >= box.Bottom) bottom = Math.Min(bottom, (other.Top + box.Bottom) / 2.0);
            }
        }

        return right > left && bottom > top
            ? new Rect(left, top, right - left, bottom - top)
            : null;
    }

    public static Rect FreeSpace(TextLayoutItem item, IReadOnlyList<Rect> obstacles, Rect bounds)
    {
        var box = item.Box;
        // WHY: Solid buttons stay inside their pill interior instead of spilling across button edges.
        if (item.BlockKind == LayoutBlockKind.Button)
        {
            var maxBtnExpand = Math.Min(16.0, box.Height * 0.65);
            var btnRight = Math.Min(bounds.Right, box.Right + maxBtnExpand);
            foreach (var o in obstacles)
            {
                if (o == box) continue;
                if (o.Top < box.Bottom && o.Bottom > box.Top && o.Left >= box.Right - 1 && o.Left < btnRight)
                {
                    btnRight = Math.Max(box.Right, o.Left - Margin);
                }
            }

            return new Rect(box.Left, box.Top, Math.Max(1.0, btnRight - box.Left), Math.Max(1.0, box.Height));
        }

        var clearance = item.LineCount > 1 ? Math.Max(Margin, item.LineHeight * 0.45) : Margin;

        var rightEdge = bounds.Right;
        foreach (var o in obstacles)
        {
            if (o == box) continue;
            if (o.Top < box.Bottom && o.Bottom > box.Top && o.Left > box.Left && o.Right > box.Right)
            {
                if (o.Left < rightEdge) rightEdge = o.Left;
            }
        }

        // WHY: Keep translated blocks inside their natural column/card width instead of overflowing into adjacent columns or page margins.
        var maxHorizontalExpand = item.LineCount > 1
            ? Math.Max(box.Width * 1.12, box.Width + item.LineHeight * 1.5)
            : (item.BlockKind is LayoutBlockKind.UiLabel or LayoutBlockKind.ListItem or LayoutBlockKind.Metadata
                ? Math.Max(box.Width * 1.30, box.Width + item.LineHeight * 3.0)
                : Math.Max(box.Width * 1.28, box.Width + item.LineHeight * 3.5));
        var right = Math.Min(box.Left + maxHorizontalExpand, Math.Max(box.Right, rightEdge - clearance));
        right = Math.Min(bounds.Right, Math.Max(box.Right, right));

        var bottomEdge = bounds.Bottom;
        foreach (var o in obstacles)
        {
            if (o == box) continue;
            if (o.Left < right && o.Right > box.Left && o.Top > box.Top && o.Bottom > box.Bottom)
            {
                if (o.Top < bottomEdge) bottomEdge = o.Top;
            }
        }

        var maxVerticalExpand = item.LineCount <= 1
            ? box.Height * 1.35
            : Math.Max(box.Height, box.Height + item.LineHeight * 1.5);
        var bottom = Math.Min(box.Top + maxVerticalExpand, Math.Max(box.Bottom, bottomEdge - clearance));
        bottom = Math.Min(bounds.Bottom, Math.Max(box.Bottom, bottom));
        return new Rect(box.Left, box.Top, Math.Max(1.0, right - box.Left), Math.Max(1.0, bottom - box.Top));
    }

    public static IReadOnlyList<TextLayoutPlacement> Plan(
        IReadOnlyList<TextLayoutItem> items,
        IReadOnlyList<Rect> obstacles,
        Rect bounds,
        ReadingSize size,
        Func<string, double, bool, double, double, Size> measureTextPx)
    {
        if (items.Count == 0)
        {
            return [];
        }

        var free = new Rect[items.Count];
        var automatic = new TextLayoutPlacement[items.Count];

        for (var i = 0; i < items.Count; i++)
        {
            var item = items[i];
            free[i] = FreeSpace(item, obstacles, bounds);
            var baseSize = OriginalSize(item.LineHeight);
            // WHY: Allow modest growth only for short prose paragraphs with ample slack, capped at 120% so UI chrome never shouts.
            if (item.LineCount > 1 && item.BlockKind is LayoutBlockKind.Auto or LayoutBlockKind.Prose)
            {
                var maxCap = Math.Min(baseSize * 1.20, item.Box.Height * 0.55);
                if (maxCap > baseSize + 0.5)
                {
                    var growPercent = Math.Clamp((int)Math.Floor(maxCap / baseSize * 100.0), 100, 120);
                    var grown = Fit(item, baseSize, growPercent, item.Box, baseSize, measureTextPx);
                    if (!grown.Overflows)
                    {
                        automatic[i] = grown;
                        continue;
                    }
                }
            }

            automatic[i] = Fit(item, baseSize, 100, free[i], MinimumFontSize, measureTextPx);
        }

        var groups = AssignGroups(items);
        var groupSizes = new Dictionary<int, List<double>>();
        for (var i = 0; i < items.Count; i++)
        {
            var g = groups[i];
            if (!groupSizes.TryGetValue(g, out var list))
            {
                list = [];
                groupSizes[g] = list;
            }

            list.Add(automatic[i].FontSize);
        }

        var medians = new Dictionary<int, double>(groupSizes.Count);
        foreach (var (g, list) in groupSizes)
        {
            list.Sort();
            medians[g] = list[list.Count / 2];
        }

        // WHY: Track already-placed rects as live obstacles so no two translated paragraphs can ever expand into each other.
        var activeObstacles = new List<Rect>(obstacles.Count + items.Count);
        activeObstacles.AddRange(obstacles);

        var planned = new TextLayoutPlacement[items.Count];
        for (var i = 0; i < items.Count; i++)
        {
            var item = items[i];
            var fitted = automatic[i];
            var baseline = Math.Min(fitted.FontSize, medians.GetValueOrDefault(groups[i], fitted.FontSize));
            var target = baseline * size.Scale;
            var liveSpace = FreeSpace(item, activeObstacles, bounds);

            var collides = IntersectsAnyPlaced(fitted.Rect, planned, i);
            if (!collides && Math.Abs(target - fitted.FontSize) < 1e-6 &&
                fitted.Rect.Right <= liveSpace.Right + 0.5 && fitted.Rect.Bottom <= liveSpace.Bottom + 0.5)
            {
                planned[i] = fitted;
                activeObstacles.Add(fitted.Rect);
                continue;
            }

            var minimum = size.Percent > 100 ? Math.Min(baseline, Math.Max(MinimumFontSize, liveSpace.Height * 0.72)) : MinimumFontSize;
            var result = Fit(item, baseline, size.Percent, liveSpace, minimum, measureTextPx);
            if (IntersectsAnyPlaced(result.Rect, planned, i))
            {
                var safeSpace = TrimSpaceAgainstPlaced(liveSpace, planned, i);
                result = Fit(item, baseline, size.Percent, safeSpace, MinimumFontSize, measureTextPx);
            }

            planned[i] = result with { Limited = Math.Abs(result.FontSize - target) > 0.25 };
            activeObstacles.Add(planned[i].Rect);
        }

        return planned;
    }

    private static Rect TrimSpaceAgainstPlaced(Rect space, TextLayoutPlacement[] placed, int count)
    {
        var left = space.Left;
        var top = space.Top;
        var right = space.Right;
        var bottom = space.Bottom;

        for (var j = 0; j < count; j++)
        {
            var cur = new Rect(left, top, Math.Max(1.0, right - left), Math.Max(1.0, bottom - top));
            var o = placed[j].Rect;
            var inter = Rect.Intersect(cur, o);
            if (inter.IsEmpty || inter.Width <= 0.5 || inter.Height <= 0.5)
            {
                continue;
            }

            // WHY: Resolve residual overlap along whichever axis cuts less space away from the incoming block.
            var penLeft = o.Right - left;
            var penRight = right - o.Left;
            var penTop = o.Bottom - top;
            var penBottom = bottom - o.Top;
            var minHoriz = Math.Min(penLeft, penRight);
            var minVert = Math.Min(penTop, penBottom);

            if (minVert <= minHoriz)
            {
                if (penTop <= penBottom && bottom - (o.Bottom + 1.0) >= 8.0) top = o.Bottom + 1.0;
                else if (o.Top - 1.0 - top >= 8.0) bottom = o.Top - 1.0;
            }
            else
            {
                if (penLeft <= penRight && right - (o.Right + 1.0) >= 12.0) left = o.Right + 1.0;
                else if (o.Left - 1.0 - left >= 12.0) right = o.Left - 1.0;
            }
        }

        return new Rect(left, top, Math.Max(1.0, right - left), Math.Max(1.0, bottom - top));
    }

    private static bool IntersectsAnyPlaced(Rect candidate, TextLayoutPlacement[] placed, int count)
    {
        for (var j = 0; j < count; j++)
        {
            var inter = Rect.Intersect(candidate, placed[j].Rect);
            if (!inter.IsEmpty && inter.Width > 1.0 && inter.Height > 1.0)
            {
                return true;
            }
        }

        return false;
    }

    private static TextLayoutPlacement Fit(
        TextLayoutItem item,
        double baseSize,
        int percent,
        Rect space,
        double minimum,
        Func<string, double, bool, double, double, Size> measureTextPx)
    {
        // WHY: On small or compressed screenshots where line boxes are under 13px tall, forcing 10px YaHei causes vertical overlap into adjacent lines.
        var effectiveMin = space.Height < minimum * 1.35
            ? Math.Min(minimum, Math.Max(7.0, space.Height * 0.72))
            : minimum;
        var target = Math.Max(effectiveMin, baseSize * (percent / 100.0));
        var desired = Place(item, target, space, measureTextPx);
        if (!desired.Overflows || target <= effectiveMin)
        {
            return desired;
        }

        var best = Place(item, effectiveMin, space, measureTextPx);
        if (best.Overflows)
        {
            return best;
        }

        var lower = (int)Math.Ceiling(effectiveMin / Math.Max(1.0, baseSize) * 100.0);
        var upper = percent - 1;
        while (lower <= upper)
        {
            var middle = (lower + upper) / 2;
            var candidate = Place(item, baseSize * (middle / 100.0), space, measureTextPx);
            if (candidate.Overflows)
            {
                upper = middle - 1;
            }
            else
            {
                best = candidate;
                lower = middle + 1;
            }
        }

        return best;
    }

    private static TextLayoutPlacement Place(
        TextLayoutItem item,
        double fontSize,
        Rect space,
        Func<string, double, bool, double, double, Size> measureTextPx)
    {
        var spacing = item.LineCount > 1 ? fontSize * 0.14 : 0.0;
        var box = item.Box;
        var width = Math.Min(box.Width, space.Width);
        var used = measureTextPx(item.Text, fontSize, item.IsBold, spacing, width);
        var heightLimit = item.LineCount > 1 ? space.Height : Math.Min(box.Height, space.Height);

        if ((used.Height > heightLimit || used.Width > width) && space.Width > width)
        {
            var wide = measureTextPx(item.Text, fontSize, item.IsBold, spacing, space.Width);
            width = Math.Min(space.Width, Math.Max(width, Math.Ceiling(wide.Width)));
            used = Math.Abs(width - space.Width) < 1e-6
                ? wide
                : measureTextPx(item.Text, fontSize, item.IsBold, spacing, width);
        }

        var rect = new Rect(
            space.X,
            space.Y,
            Math.Max(1.0, width),
            Math.Min(space.Height, Math.Max(Math.Min(box.Height, space.Height), used.Height)));
        var overflows = used.Width > width + 0.5 || used.Height > space.Height + 0.5;
        return new TextLayoutPlacement(rect, fontSize, item.IsBold, spacing, overflows);
    }

    private static int[] AssignGroups(IReadOnlyList<TextLayoutItem> items)
    {
        var result = new int[items.Count];
        var nextGroup = -1;
        var buckets = new Dictionary<(bool IsBold, bool Multiline), List<int>>();
        for (var i = 0; i < items.Count; i++)
        {
            var key = (items[i].IsBold, items[i].LineCount > 1);
            if (!buckets.TryGetValue(key, out var list))
            {
                list = [];
                buckets[key] = list;
            }

            list.Add(i);
        }

        foreach (var members in buckets.Values)
        {
            members.Sort((a, b) => items[a].LineHeight.CompareTo(items[b].LineHeight));
            var baseHeight = -1.0;
            foreach (var index in members)
            {
                var height = items[index].LineHeight;
                if (baseHeight < 0 || height > baseHeight * (1.0 + GroupTolerance))
                {
                    nextGroup++;
                    baseHeight = height;
                }

                result[index] = nextGroup;
            }
        }

        return result;
    }
}

public static class TranslatedImageRenderer
{
    public const double MinimumContrast = 3.0;
    public const double BoxPadding = TranslatedTextLayout.Padding;
    public static readonly FontFamily TranslationFontFamily = new("Microsoft YaHei UI, Segoe UI");

    public static byte[] ExtractBgraPixels(BitmapSource source, out int width, out int height, out int stride)
    {
        var converted = source.Format == PixelFormats.Bgra32
            ? source
            : new FormatConvertedBitmap(source, PixelFormats.Bgra32, null, 0);

        width = converted.PixelWidth;
        height = converted.PixelHeight;
        stride = width * 4;
        var pixels = new byte[height * stride];
        converted.CopyPixels(pixels, stride, 0);
        return pixels;
    }

    public static IReadOnlyList<SampledParagraphStyle> SampleStylesOffThread(
        byte[] bgraPixels,
        int pixelWidth,
        int pixelHeight,
        IReadOnlyList<OcrParagraph> paragraphs)
    {
        if (paragraphs.Count == 0 || pixelWidth <= 0 || pixelHeight <= 0)
        {
            return [];
        }

        var lineHeights = paragraphs.Select(EstimateLineHeight).OrderBy(h => h).ToArray();
        var typicalHeight = lineHeights[lineHeights.Length / 2];

        var sampled = new (RgbPixel Bg, RgbPixel? BgEnd, RgbPixel Fg, double LineHeight, int LineCount, double StrokeRatio)[paragraphs.Count];
        for (var i = 0; i < paragraphs.Count; i++)
        {
            var p = paragraphs[i];
            var lineHeight = EstimateLineHeight(p);
            var lineCount = EstimateLineCount(p, lineHeight);
            var (bg, bgEnd) = SampleInteriorAwareBackground(bgraPixels, pixelWidth, pixelHeight, p);
            var fg = SampleHighContrastForeground(bgraPixels, pixelWidth, pixelHeight, p.X, p.Y, p.Width, p.Height, bg);
            var strokeRatio = EstimateStrokeRatio(bgraPixels, pixelWidth, pixelHeight, p.X, p.Y, p.Width, p.Height, bg, lineHeight);
            sampled[i] = (bg, bgEnd, fg, lineHeight, lineCount, strokeRatio);
        }

        var sortedStrokes = sampled.Select(s => s.StrokeRatio).Where(r => r > 0.01).OrderBy(r => r).ToArray();
        var medianStroke = sortedStrokes.Length >= 4 ? sortedStrokes[sortedStrokes.Length / 2] : 0.21;

        var styles = new SampledParagraphStyle[paragraphs.Count];
        for (var i = 0; i < paragraphs.Count; i++)
        {
            var s = sampled[i];
            // WHY: Compare each block against both an absolute stroke floor and the page median so regular UI copy never flickers half-bold.
            var isBold = (s.StrokeRatio >= 0.255 && s.StrokeRatio >= medianStroke * 1.18) ||
                         (typicalHeight > 0 && s.LineHeight >= 1.38 * typicalHeight);
            var fontSize = TranslatedTextLayout.OriginalSize(s.LineHeight);
            styles[i] = new SampledParagraphStyle(s.Bg, s.Fg, isBold, fontSize, s.LineHeight, s.LineCount, s.BgEnd);
        }

        return styles;
    }

    // WHY: Find compact high-contrast non-text islands (avatars, icons, solid dark pills) so expanded translations never paint over them.
    public static IReadOnlyList<Rect> DetectVisualObstacles(
        byte[] bgraPixels,
        int pixelWidth,
        int pixelHeight,
        IReadOnlyList<OcrParagraph> paragraphs)
    {
        if (pixelWidth < 64 || pixelHeight < 64 || bgraPixels.Length < pixelWidth * pixelHeight * 4)
        {
            return [];
        }

        const int step = 2;
        var gw = pixelWidth / step;
        var gh = pixelHeight / step;
        if (gw < 16 || gh < 16)
        {
            return [];
        }

        // WHY: Exclude every OCR line box so text glyphs themselves are never flagged as external graphic obstacles.
        var textBoxes = new List<Rect>(paragraphs.Count * 2);
        foreach (var p in paragraphs)
        {
            foreach (var line in p.EffectiveLines)
            {
                textBoxes.Add(new Rect(line.Box.X - 2, line.Box.Y - 2, line.Box.Width + 4, line.Box.Height + 4));
            }
        }

        var pageBg = SampleDominantCanvasBackground(bgraPixels, pixelWidth, pixelHeight);
        var mask = new bool[gw * gh];
        for (var gy = 0; gy < gh; gy++)
        {
            var py = gy * step;
            var rowBase = py * pixelWidth * 4;
            var gRow = gy * gw;
            for (var gx = 0; gx < gw; gx++)
            {
                var px = gx * step;
                var idx = rowBase + px * 4;
                var diff = Math.Abs(bgraPixels[idx + 2] - pageBg.R) +
                           Math.Abs(bgraPixels[idx + 1] - pageBg.G) +
                           Math.Abs(bgraPixels[idx] - pageBg.B);
                if (diff > 95)
                {
                    mask[gRow + gx] = true;
                }
            }
        }

        var visited = new bool[gw * gh];
        var queue = new Queue<(int X, int Y)>(64);
        var obstacles = new List<Rect>();
        ReadOnlySpan<(int Dx, int Dy)> dirs = [(-1, 0), (1, 0), (0, -1), (0, 1)];

        for (var gy = 0; gy < gh; gy++)
        {
            var gRow = gy * gw;
            for (var gx = 0; gx < gw; gx++)
            {
                var flat = gRow + gx;
                if (visited[flat] || !mask[flat])
                {
                    continue;
                }

                int minX = gx, maxX = gx, minY = gy, maxY = gy, area = 0;
                visited[flat] = true;
                queue.Enqueue((gx, gy));
                while (queue.Count > 0)
                {
                    var (cx, cy) = queue.Dequeue();
                    area++;
                    if (cx < minX) minX = cx;
                    if (cx > maxX) maxX = cx;
                    if (cy < minY) minY = cy;
                    if (cy > maxY) maxY = cy;

                    foreach (var (dx, dy) in dirs)
                    {
                        var nx = cx + dx;
                        var ny = cy + dy;
                        if ((uint)nx < (uint)gw && (uint)ny < (uint)gh)
                        {
                            var nf = ny * gw + nx;
                            if (!visited[nf] && mask[nf])
                            {
                                visited[nf] = true;
                                queue.Enqueue((nx, ny));
                            }
                        }
                    }
                }

                var rect = new Rect(minX * step, minY * step, (maxX - minX + 1) * step, (maxY - minY + 1) * step);
                var fillRatio = (double)(area * step * step) / Math.Max(1.0, rect.Width * rect.Height);
                // WHY: Avatars, icons, and solid buttons have compact dimensions and noticeable pixel density, unlike thin divider rules or page banners.
                if (rect.Width < 12 || rect.Height < 12 || rect.Width > 320 || rect.Height > 120 || fillRatio < 0.22)
                {
                    continue;
                }

                var isTextBox = false;
                foreach (var tb in textBoxes)
                {
                    var inter = Rect.Intersect(rect, tb);
                    if (!inter.IsEmpty && inter.Width * inter.Height > tb.Width * tb.Height * 0.45)
                    {
                        isTextBox = true;
                        break;
                    }
                }

                if (!isTextBox)
                {
                    obstacles.Add(rect);
                }
            }
        }

        return obstacles;
    }

    public static ComputedTranslationLayout ComputeLayout(
        BitmapSource immutableOriginal,
        IReadOnlyList<ParagraphTranslationBlock> blocks,
        IReadOnlyList<SampledParagraphStyle>? preSampledStyles = null,
        ReadingSize? textSize = null,
        IReadOnlyList<Rect>? preDetectedObstacles = null,
        byte[]? bgraPixels = null)
    {
        var width = immutableOriginal.PixelWidth;
        var height = immutableOriginal.PixelHeight;
        byte[]? pixels = bgraPixels;

        var styles = preSampledStyles;
        if (styles is null || styles.Count != blocks.Count)
        {
            pixels ??= ExtractBgraPixels(immutableOriginal, out _, out _, out _);
            styles = SampleStylesOffThread(pixels, width, height, blocks.Select(b => b.Paragraph).ToList());
        }

        var visualObstacles = preDetectedObstacles;
        if (visualObstacles is null)
        {
            pixels ??= ExtractBgraPixels(immutableOriginal, out _, out _, out _);
            visualObstacles = DetectVisualObstacles(pixels, width, height, blocks.Select(b => b.Paragraph).ToList());
        }

        var dpiX = immutableOriginal.DpiX > 0 ? immutableOriginal.DpiX : 96.0;
        var dpiY = immutableOriginal.DpiY > 0 ? immutableOriginal.DpiY : 96.0;
        var scaleX = dpiX / 96.0;
        var scaleY = dpiY / 96.0;
        var boundsPx = new Rect(0, 0, width, height);
        var readingSize = textSize ?? ReadingSize.Automatic;

        var typefaceRegular = new Typeface(TranslationFontFamily, FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
        var typefaceBold = new Typeface(TranslationFontFamily, FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);

        var originalBoxes = blocks.Select(b => new Rect(b.Paragraph.X, b.Paragraph.Y, Math.Max(0, b.Paragraph.Width), Math.Max(0, b.Paragraph.Height))).ToList();
        var paddedBoxes = new Rect?[blocks.Count];
        var obstacles = new List<Rect>(blocks.Count + visualObstacles.Count);
        for (var i = 0; i < blocks.Count; i++)
        {
            paddedBoxes[i] = TranslatedTextLayout.Padded(originalBoxes[i], boundsPx, originalBoxes);
            if (paddedBoxes[i] is { } padded)
            {
                obstacles.Add(padded);
            }
        }

        obstacles.AddRange(visualObstacles);

        var layoutItems = new List<TextLayoutItem>(blocks.Count);
        var drawnEntries = new List<(int Index, string Text)>(blocks.Count);
        for (var i = 0; i < blocks.Count; i++)
        {
            var block = blocks[i];
            if (string.IsNullOrWhiteSpace(block.TranslatedText) || paddedBoxes[i] is not { } box)
            {
                continue;
            }

            if (box.Width < 4 || box.Height < 4)
            {
                continue;
            }

            var style = styles[i];
            var lineHeight = style.LineHeight > 0 ? style.LineHeight : EstimateLineHeight(block.Paragraph);
            var lineCount = style.LineCount > 0 ? style.LineCount : EstimateLineCount(block.Paragraph, lineHeight);
            layoutItems.Add(new TextLayoutItem(box, lineHeight, block.TranslatedText, style.IsBold, lineCount, block.Paragraph.BlockKind));
            drawnEntries.Add((i, block.TranslatedText));
        }

        var lineHeightCache = new Dictionary<(double FontSizeDip, bool IsBold), double>();
        double MeasureNaturalLineHeightDip(double fontSizeDip, bool isBold)
        {
            var key = (Math.Round(fontSizeDip, 3), isBold);
            if (lineHeightCache.TryGetValue(key, out var cached))
            {
                return cached;
            }

            var probe = new FormattedText(
                "国Ag",
                CultureInfo.CurrentUICulture,
                FlowDirection.LeftToRight,
                isBold ? typefaceBold : typefaceRegular,
                fontSizeDip,
                Brushes.Black,
                scaleX);
            lineHeightCache[key] = probe.Height;
            return probe.Height;
        }

        Size MeasureTextPx(string text, double fontSizePx, bool isBold, double lineSpacingPx, double maxWidthPx)
        {
            var fontSizeDip = Math.Max(1.0, fontSizePx / scaleY);
            var maxWidthDip = Math.Max(1.0, maxWidthPx / scaleX);
            var formatted = CreateFormattedText(
                text,
                isBold ? typefaceBold : typefaceRegular,
                fontSizeDip,
                Brushes.Black,
                maxWidthDip,
                lineSpacingPx > 0 ? MeasureNaturalLineHeightDip(fontSizeDip, isBold) + (lineSpacingPx / scaleY) : 0,
                scaleX);
            var usedW = formatted.Width * scaleX;
            var usedH = formatted.Height * scaleY;
            return new Size(usedW, usedH);
        }

        var placements = TranslatedTextLayout.Plan(layoutItems, obstacles, boundsPx, readingSize, MeasureTextPx);
        var placedTexts = new List<PlacedTranslationText>(drawnEntries.Count);

        for (var i = 0; i < drawnEntries.Count; i++)
        {
            var (blockIndex, translatedText) = drawnEntries[i];
            var block = blocks[blockIndex];
            var placement = placements[i];
            var isPreserved = !block.IsSourceCorrected && string.Equals(translatedText, block.Paragraph.Text, StringComparison.Ordinal);

            IReadOnlyList<Rect>? erasureRects = null;
            if (!isPreserved)
            {
                var lines = block.Paragraph.EffectiveLines;
                if (lines.Count > 1)
                {
                    var masks = new List<Rect>(lines.Count + 1);
                    foreach (var ln in lines)
                    {
                        var lr = new Rect(ln.Box.X, ln.Box.Y, Math.Max(1, ln.Box.Width), Math.Max(1, ln.Box.Height));
                        var paddedLine = TranslatedTextLayout.Padded(lr, boundsPx, visualObstacles) ?? lr;
                        masks.Add(paddedLine);
                    }

                    masks.Add(placement.Rect);
                    erasureRects = masks;
                }
                else
                {
                    var orig = paddedBoxes[blockIndex] ?? placement.Rect;
                    erasureRects = orig == placement.Rect ? [placement.Rect] : [orig, placement.Rect];
                }
            }

            placedTexts.Add(new PlacedTranslationText(
                blockIndex,
                translatedText,
                placement,
                IsPreserved: isPreserved,
                Style: styles[blockIndex],
                ErasureRects: erasureRects));
        }

        return new ComputedTranslationLayout(styles, placedTexts, visualObstacles);
    }

    public static Brush CreateBackgroundBrush(SampledParagraphStyle style)
    {
        if (style.BackgroundEnd is { } end && style.Background.DistanceL1(end) > 18)
        {
            var grad = new LinearGradientBrush(
                style.Background.ToMediaColor(),
                end.ToMediaColor(),
                new Point(0, 0.5),
                new Point(1, 0.5));
            grad.Freeze();
            return grad;
        }

        var solid = new SolidColorBrush(style.Background.ToMediaColor());
        solid.Freeze();
        return solid;
    }

    public static RenderedTranslationImage Render(
        BitmapSource immutableOriginal,
        IReadOnlyList<ParagraphTranslationBlock> blocks,
        IReadOnlyList<SampledParagraphStyle>? preSampledStyles = null,
        ReadingSize? textSize = null,
        IReadOnlyList<Rect>? preDetectedObstacles = null,
        byte[]? bgraPixels = null)
    {
        var computed = ComputeLayout(immutableOriginal, blocks, preSampledStyles, textSize, preDetectedObstacles, bgraPixels);
        return RenderFromLayout(immutableOriginal, blocks, computed);
    }

    public static RenderedTranslationImage RenderFromLayout(
        BitmapSource immutableOriginal,
        IReadOnlyList<ParagraphTranslationBlock> blocks,
        ComputedTranslationLayout computed)
    {
        var width = immutableOriginal.PixelWidth;
        var height = immutableOriginal.PixelHeight;
        var dpiX = immutableOriginal.DpiX > 0 ? immutableOriginal.DpiX : 96.0;
        var dpiY = immutableOriginal.DpiY > 0 ? immutableOriginal.DpiY : 96.0;
        var scaleX = dpiX / 96.0;
        var scaleY = dpiY / 96.0;
        var dipWidth = width / scaleX;
        var dipHeight = height / scaleY;

        var typefaceRegular = new Typeface(TranslationFontFamily, FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
        var typefaceBold = new Typeface(TranslationFontFamily, FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
        var lineHeightCache = new Dictionary<(double FontSizeDip, bool IsBold), double>();

        double MeasureNaturalLineHeightDip(double fontSizeDip, bool isBold)
        {
            var key = (Math.Round(fontSizeDip, 3), isBold);
            if (lineHeightCache.TryGetValue(key, out var cached))
            {
                return cached;
            }

            var probe = new FormattedText(
                "国Ag",
                CultureInfo.CurrentUICulture,
                FlowDirection.LeftToRight,
                isBold ? typefaceBold : typefaceRegular,
                fontSizeDip,
                Brushes.Black,
                scaleX);
            lineHeightCache[key] = probe.Height;
            return probe.Height;
        }

        var visual = new DrawingVisual();
        using (var dc = visual.RenderOpen())
        {
            dc.DrawImage(immutableOriginal, new Rect(0, 0, dipWidth, dipHeight));

            var labels = new List<(FormattedText Text, Point Origin, Rect ClipRect, bool Clip)>(computed.PlacedTexts.Count);

            foreach (var placed in computed.PlacedTexts)
            {
                if (placed.IsPreserved)
                {
                    continue;
                }

                var style = placed.Style ?? computed.SampledStyles[placed.BlockIndex];
                var bgBrush = CreateBackgroundBrush(style);
                var fgBrush = new SolidColorBrush(style.Foreground.ToMediaColor());
                fgBrush.Freeze();

                var masks = placed.ErasureRects ?? [placed.Placement.Rect];
                foreach (var maskPx in masks)
                {
                    var maskDip = new Rect(
                        maskPx.X / scaleX,
                        maskPx.Y / scaleY,
                        Math.Max(1.0, maskPx.Width / scaleX),
                        Math.Max(1.0, maskPx.Height / scaleY));
                    dc.DrawRoundedRectangle(bgBrush, null, maskDip, 2.0, 2.0);
                }

                var rectDip = new Rect(
                    placed.Placement.Rect.X / scaleX,
                    placed.Placement.Rect.Y / scaleY,
                    Math.Max(1.0, placed.Placement.Rect.Width / scaleX),
                    Math.Max(1.0, placed.Placement.Rect.Height / scaleY));

                var fontSizeDip = Math.Max(1.0, placed.Placement.FontSize / scaleY);
                var typeface = placed.Placement.IsBold ? typefaceBold : typefaceRegular;
                var lineHeightDip = placed.Placement.LineSpacing > 0
                    ? MeasureNaturalLineHeightDip(fontSizeDip, placed.Placement.IsBold) + (placed.Placement.LineSpacing / scaleY)
                    : 0;
                var formatted = CreateFormattedText(
                    placed.Text,
                    typeface,
                    fontSizeDip,
                    fgBrush,
                    rectDip.Width,
                    lineHeightDip,
                    scaleX);

                var verticalOffset = style.LineCount <= 1
                    ? Math.Max(0, (rectDip.Height - formatted.Height) * 0.5)
                    : 0;
                labels.Add((formatted, new Point(rectDip.X, rectDip.Y + verticalOffset), rectDip, placed.Placement.Overflows));
            }

            // WHY: Paint all background masks before drawing glyphs so no adjacent patch ever erases an already-rendered glyph.
            foreach (var (text, origin, clipRect, clip) in labels)
            {
                if (clip)
                {
                    dc.PushClip(new RectangleGeometry(clipRect));
                    dc.DrawText(text, origin);
                    dc.Pop();
                }
                else
                {
                    dc.DrawText(text, origin);
                }
            }
        }

        var rtb = new RenderTargetBitmap(width, height, dpiX, dpiY, PixelFormats.Pbgra32);
        rtb.Render(visual);
        rtb.Freeze();
        return new RenderedTranslationImage(rtb, computed.SampledStyles, computed.PlacedTexts);
    }

    public static byte[] EncodePng(BitmapSource bitmap)
    {
        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(bitmap));
        using var ms = new MemoryStream();
        encoder.Save(ms);
        return ms.ToArray();
    }

    public static ImagePayload EncodeForVision(BitmapSource bitmap)
    {
        const int MaxLongestEdge = 1600;
        const int MaxInlinePngBytes = 512 * 1024;
        const int MaxVisionBytes = 3 * 1024 * 1024;

        var origW = Math.Max(1, bitmap.PixelWidth);
        var origH = Math.Max(1, bitmap.PixelHeight);
        var prepared = ScaleForVision(bitmap, MaxLongestEdge);

        if ((long)prepared.PixelWidth * prepared.PixelHeight <= 1_200_000)
        {
            var png = EncodePng(prepared);
            if (png.Length <= MaxInlinePngBytes)
            {
                return new ImagePayload(png, "image/png", origW, origH);
            }
        }

        var jpeg = EncodeJpeg(prepared, qualityLevel: 88);
        if (jpeg.Length > MaxVisionBytes)
        {
            var smaller = ScaleForVision(bitmap, 1200);
            jpeg = EncodeJpeg(smaller, qualityLevel: 80);
        }

        return new ImagePayload(jpeg, "image/jpeg", origW, origH);
    }

    private static BitmapSource ScaleForVision(BitmapSource source, int maxEdge)
    {
        var longest = Math.Max(source.PixelWidth, source.PixelHeight);
        if (longest <= maxEdge)
        {
            return source;
        }

        var scale = (double)maxEdge / longest;
        var scaled = new TransformedBitmap(source, new ScaleTransform(scale, scale));
        scaled.Freeze();
        return scaled;
    }

    private static byte[] EncodeJpeg(BitmapSource bitmap, int qualityLevel)
    {
        var encoder = new JpegBitmapEncoder { QualityLevel = qualityLevel };
        encoder.Frames.Add(BitmapFrame.Create(bitmap));
        using var ms = new MemoryStream();
        encoder.Save(ms);
        return ms.ToArray();
    }

    private static FormattedText CreateFormattedText(
        string text,
        Typeface typeface,
        double fontSizeDip,
        Brush brush,
        double maxWidthDip,
        double lineHeightDip,
        double pixelsPerDip)
    {
        var formatted = new FormattedText(
            text,
            CultureInfo.CurrentUICulture,
            FlowDirection.LeftToRight,
            typeface,
            fontSizeDip,
            brush,
            pixelsPerDip)
        {
            MaxTextWidth = Math.Max(1.0, maxWidthDip),
            Trimming = TextTrimming.None
        };

        if (lineHeightDip > 0)
        {
            formatted.LineHeight = lineHeightDip;
        }

        return formatted;
    }

    internal static double EstimateLineHeight(OcrParagraph paragraph)
    {
        if (paragraph.Lines is { Count: > 0 } lines)
        {
            var heights = lines.Select(l => l.Box.Height).Where(h => h > 2).OrderBy(h => h).ToArray();
            if (heights.Length > 0)
            {
                return heights[heights.Length / 2];
            }
        }

        if (paragraph.Words.Count > 0)
        {
            var heights = paragraph.Words.Select(w => w.Height).Where(h => h > 2).OrderBy(h => h).ToArray();
            if (heights.Length > 0)
            {
                return heights[heights.Length / 2];
            }
        }

        var lineCount = Math.Max(1, paragraph.Text.Split('\n').Length);
        return Math.Max(14.0, paragraph.Height / lineCount);
    }

    internal static int EstimateLineCount(OcrParagraph paragraph, double lineHeight)
    {
        if (paragraph.Lines is { Count: > 0 } lines)
        {
            return lines.Count;
        }

        var explicitLines = Math.Max(1, paragraph.Text.Split('\n').Length);
        if (paragraph.Words.Count > 0)
        {
            var orderedY = paragraph.Words
                .Select(w => w.Y + (w.Height * 0.5))
                .OrderBy(y => y)
                .ToArray();
            var threshold = Math.Max(lineHeight * 0.55, 6.0);
            var rowCount = 1;
            var currentRowY = orderedY[0];
            for (var i = 1; i < orderedY.Length; i++)
            {
                if (orderedY[i] - currentRowY > threshold)
                {
                    rowCount++;
                    currentRowY = orderedY[i];
                }
            }

            return Math.Max(explicitLines, rowCount);
        }

        if (lineHeight > 0 && paragraph.Height >= lineHeight * 1.65)
        {
            return Math.Max(explicitLines, (int)Math.Round(paragraph.Height / (lineHeight * 1.15)));
        }

        return explicitLines;
    }

    // WHY: Solid buttons (such as black Post/Follow pills) can leak white outer-page pixels into a 2px ring; checking the tight inner box perimeter keeps button fills accurate.
    private static (RgbPixel Start, RgbPixel? End) SampleInteriorAwareBackground(
        byte[] bgra,
        int width,
        int height,
        OcrParagraph p)
    {
        var outer = SampleRingMedianBackground(bgra, width, height, p.X, p.Y, p.Width, p.Height, thickness: 2);
        var inner = SampleInnerPerimeterMedian(bgra, width, height, p.X, p.Y, p.Width, p.Height);
        var chosen = inner is { } inBg && inBg.DistanceL1(outer) > 75 && p.Width < 320 && p.Height < 80
            ? inBg
            : outer;

        RgbPixel? endColor = null;
        if (p.Width >= 140)
        {
            var leftBg = SampleRingMedianBackground(bgra, width, height, p.X, p.Y, Math.Max(16, p.Width * 0.2), p.Height, thickness: 2);
            var rightBg = SampleRingMedianBackground(bgra, width, height, p.X + p.Width * 0.8, p.Y, Math.Max(16, p.Width * 0.2), p.Height, thickness: 2);
            if (leftBg.DistanceL1(rightBg) > 18 && leftBg.DistanceL1(chosen) < 75 && rightBg.DistanceL1(chosen) < 75)
            {
                chosen = leftBg;
                endColor = rightBg;
            }
        }

        return (chosen, endColor);
    }

    private static RgbPixel? SampleInnerPerimeterMedian(
        byte[] bgra,
        int width,
        int height,
        double boxX,
        double boxY,
        double boxW,
        double boxH)
    {
        var left = Math.Clamp((int)Math.Floor(boxX) + 1, 0, width - 1);
        var top = Math.Clamp((int)Math.Floor(boxY) + 1, 0, height - 1);
        var right = Math.Clamp((int)Math.Ceiling(boxX + boxW) - 1, left + 1, width);
        var bottom = Math.Clamp((int)Math.Ceiling(boxY + boxH) - 1, top + 1, height);
        if (right - left < 4 || bottom - top < 4)
        {
            return null;
        }

        Span<int> rHist = stackalloc int[256];
        Span<int> gHist = stackalloc int[256];
        Span<int> bHist = stackalloc int[256];
        var count = 0;

        for (var x = left; x < right; x++)
        {
            Accumulate(bgra, width, x, top, rHist, gHist, bHist, ref count);
            Accumulate(bgra, width, x, bottom - 1, rHist, gHist, bHist, ref count);
        }

        for (var y = top + 1; y < bottom - 1; y++)
        {
            Accumulate(bgra, width, left, y, rHist, gHist, bHist, ref count);
            Accumulate(bgra, width, right - 1, y, rHist, gHist, bHist, ref count);
        }

        if (count < 8)
        {
            return null;
        }

        var mid = count / 2;
        return new RgbPixel(FindMedianChannel(rHist, mid), FindMedianChannel(gHist, mid), FindMedianChannel(bHist, mid));
    }

    private static RgbPixel SampleDominantCanvasBackground(byte[] bgra, int width, int height)
    {
        Span<int> rHist = stackalloc int[256];
        Span<int> gHist = stackalloc int[256];
        Span<int> bHist = stackalloc int[256];
        var count = 0;
        var stepX = Math.Max(4, width / 32);
        var stepY = Math.Max(4, height / 24);
        for (var y = 0; y < height; y += stepY)
        {
            for (var x = 0; x < width; x += stepX)
            {
                Accumulate(bgra, width, x, y, rHist, gHist, bHist, ref count);
            }
        }

        if (count == 0)
        {
            return RgbPixel.White;
        }

        var mid = count / 2;
        return new RgbPixel(FindMedianChannel(rHist, mid), FindMedianChannel(gHist, mid), FindMedianChannel(bHist, mid));
    }

    private static void Accumulate(
        byte[] bgra,
        int width,
        int x,
        int y,
        Span<int> rHist,
        Span<int> gHist,
        Span<int> bHist,
        ref int count)
    {
        var idx = ((y * width) + x) * 4;
        bHist[bgra[idx]]++;
        gHist[bgra[idx + 1]]++;
        rHist[bgra[idx + 2]]++;
        count++;
    }

    public static RgbPixel SampleRingMedianBackground(
        byte[] bgra,
        int width,
        int height,
        double boxX,
        double boxY,
        double boxW,
        double boxH,
        int thickness = 2)
    {
        var left = Math.Clamp((int)Math.Floor(boxX), 0, width);
        var top = Math.Clamp((int)Math.Floor(boxY), 0, height);
        var right = Math.Clamp((int)Math.Ceiling(boxX + boxW), 0, width);
        var bottom = Math.Clamp((int)Math.Ceiling(boxY + boxH), 0, height);

        var x0 = Math.Max(0, left - thickness);
        var y0 = Math.Max(0, top - thickness);
        var x1 = Math.Min(width, right + thickness);
        var y1 = Math.Min(height, bottom + thickness);

        if (x0 >= x1 || y0 >= y1)
        {
            return RgbPixel.White;
        }

        Span<int> rHist = stackalloc int[256];
        Span<int> gHist = stackalloc int[256];
        Span<int> bHist = stackalloc int[256];
        var count = 0;

        for (var y = y0; y < y1; y++)
        {
            var outerRow = y < top || y >= bottom;
            for (var x = x0; x < x1; x++)
            {
                if (!outerRow && x >= left && x < right)
                {
                    continue;
                }

                Accumulate(bgra, width, x, y, rHist, gHist, bHist, ref count);
            }
        }

        if (count == 0)
        {
            return RgbPixel.White;
        }

        var mid = count / 2;
        return new RgbPixel(FindMedianChannel(rHist, mid), FindMedianChannel(gHist, mid), FindMedianChannel(bHist, mid));
    }

    public static RgbPixel SampleHighContrastForeground(
        byte[] bgra,
        int width,
        int height,
        double boxX,
        double boxY,
        double boxW,
        double boxH,
        RgbPixel background)
    {
        var x0 = Math.Clamp((int)Math.Floor(boxX), 0, width);
        var y0 = Math.Clamp((int)Math.Floor(boxY), 0, height);
        var x1 = Math.Clamp((int)Math.Ceiling(boxX + boxW), 0, width);
        var y1 = Math.Clamp((int)Math.Ceiling(boxY + boxH), 0, height);

        if (x0 >= x1 || y0 >= y1)
        {
            return RgbPixel.Black.ContrastWith(background) >= RgbPixel.White.ContrastWith(background)
                ? RgbPixel.Black
                : RgbPixel.White;
        }

        var area = (double)(x1 - x0) * (y1 - y0);
        var step = Math.Max(1, (int)Math.Sqrt(area / 2000.0));
        var best = RgbPixel.Black;
        var bestContrast = 0.0;

        for (var y = y0; y < y1; y += step)
        {
            for (var x = x0; x < x1; x += step)
            {
                var idx = ((y * width) + x) * 4;
                var candidate = new RgbPixel(bgra[idx + 2], bgra[idx + 1], bgra[idx]);
                var contrast = candidate.ContrastWith(background);
                if (contrast > bestContrast)
                {
                    bestContrast = contrast;
                    best = candidate;
                }
            }
        }

        if (bestContrast >= MinimumContrast)
        {
            return best;
        }

        return RgbPixel.Black.ContrastWith(background) >= RgbPixel.White.ContrastWith(background)
            ? RgbPixel.Black
            : RgbPixel.White;
    }

    private static double EstimateStrokeRatio(
        byte[] bgra,
        int width,
        int height,
        double boxX,
        double boxY,
        double boxW,
        double boxH,
        RgbPixel background,
        double lineHeight)
    {
        var x0 = Math.Clamp((int)Math.Floor(boxX), 0, width);
        var y0 = Math.Clamp((int)Math.Floor(boxY), 0, height);
        var x1 = Math.Clamp((int)Math.Ceiling(boxX + boxW), 0, width);
        var y1 = Math.Clamp((int)Math.Ceiling(boxY + boxH), 0, height);
        if (x0 >= x1 || y0 >= y1 || lineHeight <= 0)
        {
            return 0;
        }

        var backdrop = background.Luminance + 0.05;
        var lower = backdrop / 1.8;
        var upper = backdrop * 1.8;
        var inkPixels = 0;
        var runs = 0;

        for (var y = y0; y < y1; y++)
        {
            var inRun = false;
            for (var x = x0; x < x1; x++)
            {
                var idx = ((y * width) + x) * 4;
                var lum = new RgbPixel(bgra[idx + 2], bgra[idx + 1], bgra[idx]).Luminance + 0.05;
                var isInk = lum <= lower || lum >= upper;
                if (isInk)
                {
                    inkPixels++;
                    if (!inRun)
                    {
                        runs++;
                    }
                }

                inRun = isInk;
            }
        }

        return runs > 0 ? (double)inkPixels / runs / lineHeight : 0;
    }

    private static byte FindMedianChannel(ReadOnlySpan<int> hist, int mid)
    {
        var acc = 0;
        for (var i = 0; i < 256; i++)
        {
            acc += hist[i];
            if (acc > mid)
            {
                return (byte)i;
            }
        }

        return 255;
    }
}
