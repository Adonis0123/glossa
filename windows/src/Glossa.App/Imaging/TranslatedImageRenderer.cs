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
    double FontSize);

public sealed record ParagraphTranslationBlock(
    OcrParagraph Paragraph,
    string SourceText,
    string? TranslatedText,
    bool IsPending = false,
    string? ErrorMessage = null);

public sealed record RenderedTranslationImage(
    BitmapSource Image,
    IReadOnlyList<SampledParagraphStyle> SampledStyles);

public static class TranslatedImageRenderer
{
    public const double MinimumContrast = 3.0;
    public const double BoxPadding = 3.0;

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
            var bg = SampleRingMedianBackground(bgraPixels, pixelWidth, pixelHeight, p.X, p.Y, p.Width, p.Height);
            var fg = SampleHighContrastForeground(bgraPixels, pixelWidth, pixelHeight, p.X, p.Y, p.Width, p.Height, bg);
            var strokeRatio = EstimateStrokeRatio(bgraPixels, pixelWidth, pixelHeight, p.X, p.Y, p.Width, p.Height, bg, lineHeight);
            var isBold = strokeRatio > 0.155 || (typicalHeight > 0 && lineHeight >= 1.28 * typicalHeight);
            var fontSize = Math.Max(11.0, Math.Round(lineHeight * 0.78));
            styles[i] = new SampledParagraphStyle(bg, fg, isBold, fontSize);
        }

        return styles;
    }

    public static RenderedTranslationImage Render(
        BitmapSource immutableOriginal,
        IReadOnlyList<ParagraphTranslationBlock> blocks,
        IReadOnlyList<SampledParagraphStyle>? preSampledStyles = null)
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

        var visual = new DrawingVisual();
        using (var dc = visual.RenderOpen())
        {
            dc.DrawImage(immutableOriginal, new Rect(0, 0, dipWidth, dipHeight));

            var typefaceRegular = new Typeface(new FontFamily("Microsoft YaHei UI, Segoe UI"), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            var typefaceBold = new Typeface(new FontFamily("Microsoft YaHei UI, Segoe UI"), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
            var labels = new List<(FormattedText Text, Point Origin)>(blocks.Count);

            for (var i = 0; i < blocks.Count; i++)
            {
                var block = blocks[i];
                if (string.IsNullOrWhiteSpace(block.TranslatedText) || block.TranslatedText == block.Paragraph.Text)
                {
                    continue;
                }

                var style = styles[i];
                var p = block.Paragraph;
                var rectDip = new Rect(
                    Math.Max(0, (p.X - BoxPadding) / scaleX),
                    Math.Max(0, (p.Y - BoxPadding) / scaleY),
                    Math.Min(dipWidth, (p.Width + (BoxPadding * 2)) / scaleX),
                    Math.Min(dipHeight, (p.Height + (BoxPadding * 2)) / scaleY));

                if (rectDip.Width < 4 || rectDip.Height < 4)
                {
                    continue;
                }

                var bgBrush = new SolidColorBrush(style.Background.ToMediaColor());
                bgBrush.Freeze();
                var fgBrush = new SolidColorBrush(style.Foreground.ToMediaColor());
                fgBrush.Freeze();

                var typeface = style.IsBold ? typefaceBold : typefaceRegular;
                var targetFontDip = style.FontSize / scaleY;
                FormattedText formatted = CreateFormattedText(block.TranslatedText, typeface, targetFontDip, fgBrush, rectDip.Width, scaleX);

                var minFontDip = Math.Min(targetFontDip, Math.Max(8.0 / scaleY, targetFontDip * 0.5));
                while (formatted.Height > rectDip.Height && targetFontDip > minFontDip)
                {
                    targetFontDip = Math.Max(minFontDip, Math.Floor(targetFontDip * 0.92));
                    formatted = CreateFormattedText(block.TranslatedText, typeface, targetFontDip, fgBrush, rectDip.Width, scaleX);
                }

                var fillRect = new Rect(
                    rectDip.X,
                    rectDip.Y,
                    Math.Min(dipWidth - rectDip.X, Math.Max(rectDip.Width, formatted.Width + 4)),
                    Math.Min(dipHeight - rectDip.Y, Math.Max(rectDip.Height, formatted.Height + 2)));

                dc.DrawRoundedRectangle(bgBrush, null, fillRect, 2.5, 2.5);
                var textOriginY = fillRect.Y + Math.Max(0, (fillRect.Height - formatted.Height) * 0.5);
                labels.Add((formatted, new Point(fillRect.X + 2, textOriginY)));
            }

            // WHY: Neighboring OCR boxes can overlap. No later background may erase an earlier glyph.
            foreach (var (text, origin) in labels) dc.DrawText(text, origin);
        }

        var rtb = new RenderTargetBitmap(width, height, dpiX, dpiY, PixelFormats.Pbgra32);
        rtb.Render(visual);
        rtb.Freeze();
        return new RenderedTranslationImage(rtb, styles);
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
        double pixelsPerDip)
    {
        return new FormattedText(
            text,
            CultureInfo.CurrentUICulture,
            FlowDirection.LeftToRight,
            typeface,
            fontSizeDip,
            brush,
            pixelsPerDip)
        {
            MaxTextWidth = Math.Max(16, maxWidthDip - 4),
            Trimming = TextTrimming.None
        };
    }

    private static double EstimateLineHeight(OcrParagraph paragraph)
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
