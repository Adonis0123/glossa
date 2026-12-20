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

    public Color ToMediaColor() => Color.FromRgb(R, G, B);
}

public sealed record SampledParagraphStyle(
    RgbPixel Background,
    RgbPixel Foreground,
    bool IsBold,
    double FontSize,
    double LineHeight = 14.0,
    int LineCount = 1);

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
    int LineCount = 1);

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
    bool IsPreserved = false);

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
    public const double MinimumFontSize = 11.0;
    public const double GroupTolerance = 0.1;
    public const double Margin = 4.0;
    public const double Padding = 2.0;

    public static double OriginalSize(double lineHeight) => Math.Max(MinimumFontSize, lineHeight * 0.8);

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
        var clearance = item.LineCount > 1 ? Math.Max(Margin, item.LineHeight * 0.75) : Margin;

        var rightEdge = bounds.Right;
        foreach (var o in obstacles)
        {
            if (o == box) continue;
            if (o.Top < box.Bottom && o.Bottom > box.Top && o.Left > box.Left && o.Right > box.Right)
            {
                if (o.Left < rightEdge) rightEdge = o.Left;
            }
        }

        var right = Math.Max(box.Right, rightEdge - clearance);

        var bottomEdge = bounds.Bottom;
        foreach (var o in obstacles)
        {
            if (o == box) continue;
            if (o.Left < right && o.Right > box.Left && o.Top > box.Top && o.Bottom > box.Bottom)
            {
                if (o.Top < bottomEdge) bottomEdge = o.Top;
            }
        }

        var bottom = Math.Max(box.Bottom, bottomEdge - clearance);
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
            if (item.LineCount > 1)
            {
                var grown = Fit(item, baseSize, 150, item.Box, baseSize, measureTextPx);
                if (!grown.Overflows)
                {
                    automatic[i] = grown;
                    continue;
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

        var planned = new TextLayoutPlacement[items.Count];
        for (var i = 0; i < items.Count; i++)
        {
            var fitted = automatic[i];
            var baseline = Math.Min(fitted.FontSize, medians.GetValueOrDefault(groups[i], fitted.FontSize));
            var target = baseline * size.Scale;
            if (Math.Abs(target - fitted.FontSize) < 1e-6)
            {
                planned[i] = fitted;
                continue;
            }

            var minimum = size.Percent > 100 ? baseline : MinimumFontSize;
            var result = Fit(items[i], baseline, size.Percent, free[i], minimum, measureTextPx);
            planned[i] = result with { Limited = Math.Abs(result.FontSize - target) > 1e-6 };
        }

        return planned;
    }

    private static TextLayoutPlacement Fit(
        TextLayoutItem item,
        double baseSize,
        int percent,
        Rect space,
        double minimum,
        Func<string, double, bool, double, double, Size> measureTextPx)
    {
        var target = Math.Max(minimum, baseSize * (percent / 100.0));
        var desired = Place(item, target, space, measureTextPx);
        if (!desired.Overflows || target <= minimum)
        {
            return desired;
        }

        var best = Place(item, minimum, space, measureTextPx);
        if (best.Overflows)
        {
            return best;
        }

        var lower = (int)Math.Ceiling(minimum / baseSize * 100.0);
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
        var spacing = item.LineCount > 1 ? fontSize * 0.15 : 0.0;
        var box = item.Box;
        var width = box.Width;
        var used = measureTextPx(item.Text, fontSize, item.IsBold, spacing, width);
        var heightLimit = item.LineCount > 1 ? space.Height : box.Height;

        if ((used.Height > heightLimit || used.Width > width) && space.Width > width)
        {
            var wide = measureTextPx(item.Text, fontSize, item.IsBold, spacing, space.Width);
            width = Math.Min(space.Width, Math.Max(width, Math.Ceiling(wide.Width)));
            used = Math.Abs(width - space.Width) < 1e-6
                ? wide
                : measureTextPx(item.Text, fontSize, item.IsBold, spacing, width);
        }

        var rect = new Rect(
            box.X,
            box.Y,
            width,
            Math.Min(space.Height, Math.Max(box.Height, used.Height)));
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

        var styles = new SampledParagraphStyle[paragraphs.Count];
        for (var i = 0; i < paragraphs.Count; i++)
        {
            var p = paragraphs[i];
            var lineHeight = EstimateLineHeight(p);
            var lineCount = EstimateLineCount(p, lineHeight);
            var bg = SampleRingMedianBackground(bgraPixels, pixelWidth, pixelHeight, p.X, p.Y, p.Width, p.Height);
            var fg = SampleHighContrastForeground(bgraPixels, pixelWidth, pixelHeight, p.X, p.Y, p.Width, p.Height, bg);
            var strokeRatio = EstimateStrokeRatio(bgraPixels, pixelWidth, pixelHeight, p.X, p.Y, p.Width, p.Height, bg, lineHeight);
            var isBold = strokeRatio > 0.155 || (typicalHeight > 0 && lineHeight >= 1.28 * typicalHeight);
            var fontSize = TranslatedTextLayout.OriginalSize(lineHeight);
            styles[i] = new SampledParagraphStyle(bg, fg, isBold, fontSize, lineHeight, lineCount);
        }

        return styles;
    }

    public static RenderedTranslationImage Render(
        BitmapSource immutableOriginal,
        IReadOnlyList<ParagraphTranslationBlock> blocks,
        IReadOnlyList<SampledParagraphStyle>? preSampledStyles = null,
        ReadingSize? textSize = null)
    {
        var width = immutableOriginal.PixelWidth;
        var height = immutableOriginal.PixelHeight;
        var styles = preSampledStyles;
        if (styles is null || styles.Count != blocks.Count)
        {
            var pixels = ExtractBgraPixels(immutableOriginal, out _, out _, out _);
            styles = SampleStylesOffThread(pixels, width, height, blocks.Select(b => b.Paragraph).ToList());
        }

        var dpiX = immutableOriginal.DpiX > 0 ? immutableOriginal.DpiX : 96.0;
        var dpiY = immutableOriginal.DpiY > 0 ? immutableOriginal.DpiY : 96.0;
        var scaleX = dpiX / 96.0;
        var scaleY = dpiY / 96.0;
        var dipWidth = width / scaleX;
        var dipHeight = height / scaleY;
        var boundsPx = new Rect(0, 0, width, height);
        var readingSize = textSize ?? ReadingSize.Automatic;

        var typefaceRegular = new Typeface(new FontFamily("Microsoft YaHei UI, Segoe UI"), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
        var typefaceBold = new Typeface(new FontFamily("Microsoft YaHei UI, Segoe UI"), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);

        var originalBoxes = blocks.Select(b => new Rect(b.Paragraph.X, b.Paragraph.Y, Math.Max(0, b.Paragraph.Width), Math.Max(0, b.Paragraph.Height))).ToList();
        var paddedBoxes = new Rect?[blocks.Count];
        var obstacles = new List<Rect>(blocks.Count);
        for (var i = 0; i < blocks.Count; i++)
        {
            paddedBoxes[i] = TranslatedTextLayout.Padded(originalBoxes[i], boundsPx, originalBoxes);
            if (paddedBoxes[i] is { } padded)
            {
                obstacles.Add(padded);
            }
        }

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
            layoutItems.Add(new TextLayoutItem(box, lineHeight, block.TranslatedText, style.IsBold, lineCount));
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

        var visual = new DrawingVisual();
        using (var dc = visual.RenderOpen())
        {
            dc.DrawImage(immutableOriginal, new Rect(0, 0, dipWidth, dipHeight));

            var labels = new List<(FormattedText Text, Point Origin, Rect ClipRect, bool Clip)>(drawnEntries.Count);

            for (var i = 0; i < drawnEntries.Count; i++)
            {
                var (blockIndex, translatedText) = drawnEntries[i];
                var block = blocks[blockIndex];
                var placement = placements[i];

                if (!block.IsSourceCorrected && string.Equals(translatedText, block.Paragraph.Text, StringComparison.Ordinal))
                {
                    placedTexts.Add(new PlacedTranslationText(blockIndex, translatedText, placement, IsPreserved: true));
                    continue;
                }

                placedTexts.Add(new PlacedTranslationText(blockIndex, translatedText, placement, IsPreserved: false));

                var style = styles[blockIndex];
                var bgBrush = new SolidColorBrush(style.Background.ToMediaColor());
                bgBrush.Freeze();
                var fgBrush = new SolidColorBrush(style.Foreground.ToMediaColor());
                fgBrush.Freeze();

                var rectDip = new Rect(
                    placement.Rect.X / scaleX,
                    placement.Rect.Y / scaleY,
                    Math.Max(1.0, placement.Rect.Width / scaleX),
                    Math.Max(1.0, placement.Rect.Height / scaleY));

                var fontSizeDip = Math.Max(1.0, placement.FontSize / scaleY);
                var typeface = placement.IsBold ? typefaceBold : typefaceRegular;
                var lineHeightDip = placement.LineSpacing > 0
                    ? MeasureNaturalLineHeightDip(fontSizeDip, placement.IsBold) + (placement.LineSpacing / scaleY)
                    : 0;
                var formatted = CreateFormattedText(
                    translatedText,
                    typeface,
                    fontSizeDip,
                    fgBrush,
                    rectDip.Width,
                    lineHeightDip,
                    scaleX);

                dc.DrawRoundedRectangle(bgBrush, null, rectDip, 2.0, 2.0);
                var verticalOffset = layoutItems[i].LineCount <= 1
                    ? Math.Max(0, (rectDip.Height - formatted.Height) * 0.5)
                    : 0;
                labels.Add((formatted, new Point(rectDip.X, rectDip.Y + verticalOffset), rectDip, placement.Overflows));
            }

            // WHY: Neighboring OCR boxes can overlap. No later background may erase an earlier glyph.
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
        return new RenderedTranslationImage(rtb, styles, placedTexts);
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
        if (paragraph.Words.Count > 0)
        {
            var heights = paragraph.Words.Select(w => w.Height).Where(h => h > 2).OrderBy(h => h).ToArray();
            if (heights.Length > 0)
            {
                return heights[heights.Length / 2];
            }
        }

        var lines = Math.Max(1, paragraph.Text.Split('\n').Length);
        return Math.Max(14.0, paragraph.Height / lines);
    }

    internal static int EstimateLineCount(OcrParagraph paragraph, double lineHeight)
    {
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

                var idx = ((y * width) + x) * 4;
                bHist[bgra[idx]]++;
                gHist[bgra[idx + 1]]++;
                rHist[bgra[idx + 2]]++;
                count++;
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
