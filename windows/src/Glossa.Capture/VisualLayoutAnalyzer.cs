using Glossa.Core;

namespace Glossa.Capture;

// WHY: Pure geometry cannot tell apart a wrapped paragraph from a vertical navigation list, tweet card boundary, or color-coded metadata stack.
public static class VisualLayoutAnalyzer
{
    public static bool ShouldPreventMerge(
        RecognizedLine previous,
        RecognizedLine next,
        CapturedBitmap? bitmap)
    {
        if (ShouldSeparateByTypography(previous, next))
        {
            return true;
        }

        if (bitmap is not null && HasVisualBarrierBetween(bitmap, previous.Box, next.Box))
        {
            return true;
        }

        return false;
    }

    public static bool ShouldSeparateByTypography(RecognizedLine previous, RecognizedLine next)
    {
        var prevText = previous.Text.Trim();
        var nextText = next.Text.Trim();
        if (prevText.Length == 0 || nextText.Length == 0)
        {
            return true;
        }

        // WHY: Social handles, hashtags, bullets, URLs, and numeric counters start distinct UI items rather than wrapping the previous line.
        var nextFirst = nextText[0];
        if (nextFirst is '@' or '#' or '•' or '·' or '▪' or '▸' or '▸' or '-' && nextText.Length > 1)
        {
            return true;
        }

        if (nextText.StartsWith("http://", StringComparison.OrdinalIgnoreCase) ||
            nextText.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
        {
            return true;
        }

        if (LooksLikeSocialHeader(prevText) || LooksLikeSocialHeader(nextText))
        {
            return true;
        }

        if (LooksLikeCodeOrFileIdentifier(prevText) || LooksLikeCodeOrFileIdentifier(nextText))
        {
            return true;
        }

        if (LooksLikeMetricOrCountLine(prevText) || LooksLikeMetricOrCountLine(nextText))
        {
            return true;
        }

        // WHY: Short standalone UI labels (e.g. sidebar menus or table cells) rarely wrap when the next line begins a new capitalized label.
        var prevWords = CountWords(prevText);
        var nextWords = CountWords(nextText);
        var prevEndsSentence = prevText[^1] is '.' or '!' or '?' or '。' or '！' or '？' or ':' or '：';
        var nextStartsLower = char.IsLower(nextFirst);
        if (!nextStartsLower && !prevEndsSentence &&
            prevText.Length <= 24 && nextText.Length <= 26 &&
            prevWords <= 3 && nextWords <= 3 &&
            !prevText.Contains(',') && !prevText.Contains('，'))
        {
            var maxH = Math.Max(previous.Box.Height, next.Box.Height);
            var gap = next.Box.MinY - previous.Box.MaxY;
            if (gap >= maxH * 0.20 || char.IsUpper(nextFirst) || char.IsDigit(nextFirst))
            {
                return true;
            }
        }

        return false;
    }

    public static bool HasVisualBarrierBetween(CapturedBitmap bitmap, ScreenRect a, ScreenRect b)
    {
        var w = bitmap.PixelWidth;
        var h = bitmap.PixelHeight;
        if (w <= 4 || h <= 4)
        {
            return false;
        }

        var bgra = bitmap.BgraPixels;

        var bgA = SampleBorderBackground(bgra, w, h, a);
        var bgB = SampleBorderBackground(bgra, w, h, b);
        if (ColorL1(bgA, bgB) > 42)
        {
            return true;
        }

        // WHY: Muted metadata (e.g. gray category/timestamp) vs primary black title or accent link signals distinct semantic roles.
        var fgA = SampleDominantForeground(bgra, w, h, a, bgA);
        var fgB = SampleDominantForeground(bgra, w, h, b, bgB);
        if (fgA is { } inkA && fgB is { } inkB && ColorL1(inkA, inkB) > 58)
        {
            return true;
        }

        // WHY: A card border or tweet separator line sitting between two rows must always split blocks.
        if (HasHorizontalDivider(bgra, w, h, a, b, bgA))
        {
            return true;
        }

        // WHY: Sidebar menus and explorer trees place an icon immediately left of each row; paired leading icons mark separate items.
        if (HasLeadingIcon(bgra, w, h, a, bgA) && HasLeadingIcon(bgra, w, h, b, bgB))
        {
            return true;
        }

        return false;
    }

    public static LayoutBlockKind ClassifyBlock(
        IReadOnlyList<RecognizedLine> lines,
        string joinedText,
        CapturedBitmap? bitmap)
    {
        var trimmed = joinedText.Trim();
        if (ImageLanguage.IsLiteral(trimmed))
        {
            return LayoutBlockKind.Literal;
        }

        if (lines.Count == 1)
        {
            var box = lines[0].Box;
            if (bitmap is not null && IsLikelySolidButton(bitmap, box))
            {
                return LayoutBlockKind.Button;
            }

            if (LooksLikeCodeOrFileIdentifier(trimmed))
            {
                return LayoutBlockKind.Code;
            }

            if (LooksLikeSocialHeader(trimmed) || LooksLikeMetricOrCountLine(trimmed))
            {
                return LayoutBlockKind.Metadata;
            }

            if (bitmap is not null)
            {
                var bg = SampleBorderBackground(bitmap.BgraPixels, bitmap.PixelWidth, bitmap.PixelHeight, box);
                if (HasLeadingIcon(bitmap.BgraPixels, bitmap.PixelWidth, bitmap.PixelHeight, box, bg))
                {
                    return LayoutBlockKind.ListItem;
                }
            }

            if (trimmed.Length <= 28 && CountWords(trimmed) <= 4 && trimmed[^1] is not ('.' or '。' or '!' or '?'))
            {
                return LayoutBlockKind.UiLabel;
            }
        }

        return LayoutBlockKind.Prose;
    }

    private static bool IsLikelySolidButton(CapturedBitmap bitmap, ScreenRect box)
    {
        var bgra = bitmap.BgraPixels;
        var w = bitmap.PixelWidth;
        var h = bitmap.PixelHeight;
        // WHY: Sample 2px outside the tight text bounds (still inside the pill interior) vs far outside the pill to detect solid buttons reliably.
        var expanded = new ScreenRect(
            Math.Max(0, box.MinX - 2),
            Math.Max(0, box.MinY - 2),
            Math.Min(w, box.MaxX + 2) - Math.Max(0, box.MinX - 2),
            Math.Min(h, box.MaxY + 2) - Math.Max(0, box.MinY - 2));
        var innerBg = SampleBorderBackground(bgra, w, h, expanded);
        var outerY = Math.Clamp((int)Math.Round(box.MinY - Math.Max(14, box.Height * 1.1)), 0, h - 1);
        var outerX = Math.Clamp((int)Math.Round(box.MidX), 0, w - 1);
        var idx = (outerY * w + outerX) * 4;
        var outer = (R: bgra[idx + 2], G: bgra[idx + 1], B: bgra[idx]);
        return ColorL1(innerBg, outer) > 90;
    }

    private static bool HasHorizontalDivider(
        byte[] bgra,
        int w,
        int h,
        ScreenRect a,
        ScreenRect b,
        (byte R, byte G, byte B) bg)
    {
        var yStart = Math.Clamp((int)Math.Ceiling(a.MaxY), 0, h - 1);
        var yEnd = Math.Clamp((int)Math.Floor(b.MinY), 0, h);
        if (yEnd - yStart < 2)
        {
            return false;
        }

        var x0 = Math.Clamp((int)Math.Floor(Math.Min(a.MinX, b.MinX)), 0, w - 1);
        var x1 = Math.Clamp((int)Math.Ceiling(Math.Max(a.MaxX, b.MaxX)), x0 + 1, w);
        var spanW = x1 - x0;
        if (spanW < 24)
        {
            return false;
        }

        var step = Math.Max(1, spanW / 48);
        for (var y = yStart; y < yEnd; y++)
        {
            var diffCount = 0;
            var samples = 0;
            var rowBase = y * w * 4;
            for (var x = x0; x < x1; x += step)
            {
                var i = rowBase + x * 4;
                var d = Math.Abs(bgra[i + 2] - bg.R) + Math.Abs(bgra[i + 1] - bg.G) + Math.Abs(bgra[i] - bg.B);
                if (d >= 12)
                {
                    diffCount++;
                }

                samples++;
            }

            if (samples >= 8 && diffCount >= samples * 0.72)
            {
                return true;
            }
        }

        return false;
    }

    private static bool HasLeadingIcon(
        byte[] bgra,
        int w,
        int h,
        ScreenRect box,
        (byte R, byte G, byte B) bg)
    {
        var lineH = Math.Max(8.0, box.Height);
        var xEnd = Math.Clamp((int)Math.Floor(box.MinX - 3), 0, w);
        var xStart = Math.Clamp((int)Math.Floor(box.MinX - lineH * 2.8), 0, xEnd);
        if (xEnd - xStart < 8)
        {
            return false;
        }

        var y0 = Math.Clamp((int)Math.Floor(box.MinY - lineH * 0.2), 0, h - 1);
        var y1 = Math.Clamp((int)Math.Ceiling(box.MaxY + lineH * 0.2), y0 + 1, h);

        var inkCols = 0;
        var inkPixels = 0;
        var totalCols = xEnd - xStart;
        var spanH = y1 - y0;
        for (var x = xStart; x < xEnd; x++)
        {
            var colInk = 0;
            for (var y = y0; y < y1; y++)
            {
                var i = (y * w + x) * 4;
                var d = Math.Abs(bgra[i + 2] - bg.R) + Math.Abs(bgra[i + 1] - bg.G) + Math.Abs(bgra[i] - bg.B);
                if (d > 48)
                {
                    colInk++;
                }
            }

            if (colInk >= 2)
            {
                inkCols++;
                inkPixels += colInk;
            }
        }

        var minCols = Math.Max(4, (int)(lineH * 0.35));
        return inkCols >= minCols && inkCols <= totalCols * 0.92 && inkPixels >= Math.Max(12, spanH);
    }

    internal static (byte R, byte G, byte B) SampleBorderBackground(byte[] bgra, int w, int h, ScreenRect box)
    {
        var left = Math.Clamp((int)Math.Floor(box.MinX), 0, w - 1);
        var top = Math.Clamp((int)Math.Floor(box.MinY), 0, h - 1);
        var right = Math.Clamp((int)Math.Ceiling(box.MaxX), left + 1, w);
        var bottom = Math.Clamp((int)Math.Ceiling(box.MaxY), top + 1, h);

        Span<int> rHist = stackalloc int[256];
        Span<int> gHist = stackalloc int[256];
        Span<int> bHist = stackalloc int[256];
        var count = 0;

        var stepX = Math.Max(1, (right - left) / 24);
        for (var x = left; x < right; x += stepX)
        {
            AddSample(bgra, w, x, top, rHist, gHist, bHist, ref count);
            AddSample(bgra, w, x, bottom - 1, rHist, gHist, bHist, ref count);
        }

        var stepY = Math.Max(1, (bottom - top) / 8);
        for (var y = top; y < bottom; y += stepY)
        {
            AddSample(bgra, w, left, y, rHist, gHist, bHist, ref count);
            AddSample(bgra, w, right - 1, y, rHist, gHist, bHist, ref count);
        }

        if (count == 0)
        {
            return (255, 255, 255);
        }

        var mid = count / 2;
        return (Median(rHist, mid), Median(gHist, mid), Median(bHist, mid));
    }

    private static (byte R, byte G, byte B)? SampleDominantForeground(
        byte[] bgra,
        int w,
        int h,
        ScreenRect box,
        (byte R, byte G, byte B) bg)
    {
        var left = Math.Clamp((int)Math.Floor(box.MinX), 0, w - 1);
        var top = Math.Clamp((int)Math.Floor(box.MinY), 0, h - 1);
        var right = Math.Clamp((int)Math.Ceiling(box.MaxX), left + 1, w);
        var bottom = Math.Clamp((int)Math.Ceiling(box.MaxY), top + 1, h);

        var candidates = new List<(int Dist, byte R, byte G, byte B)>(64);
        var stepX = Math.Max(1, (right - left) / 40);
        var stepY = Math.Max(1, (bottom - top) / 14);
        for (var y = top; y < bottom; y += stepY)
        {
            var rowBase = y * w * 4;
            for (var x = left; x < right; x += stepX)
            {
                var i = rowBase + x * 4;
                var b = bgra[i];
                var g = bgra[i + 1];
                var r = bgra[i + 2];
                var dist = Math.Abs(r - bg.R) + Math.Abs(g - bg.G) + Math.Abs(b - bg.B);
                if (dist > 60)
                {
                    candidates.Add((dist, r, g, b));
                }
            }
        }

        if (candidates.Count < 3)
        {
            return null;
        }

        candidates.Sort((x, y) => y.Dist.CompareTo(x.Dist));
        var take = Math.Max(3, candidates.Count / 3);
        long sr = 0, sg = 0, sb = 0;
        for (var i = 0; i < take; i++)
        {
            sr += candidates[i].R;
            sg += candidates[i].G;
            sb += candidates[i].B;
        }

        return ((byte)(sr / take), (byte)(sg / take), (byte)(sb / take));
    }

    private static void AddSample(
        byte[] bgra,
        int w,
        int x,
        int y,
        Span<int> rHist,
        Span<int> gHist,
        Span<int> bHist,
        ref int count)
    {
        var i = (y * w + x) * 4;
        bHist[bgra[i]]++;
        gHist[bgra[i + 1]]++;
        rHist[bgra[i + 2]]++;
        count++;
    }

    private static byte Median(ReadOnlySpan<int> hist, int mid)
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

        return 0;
    }

    private static int ColorL1((byte R, byte G, byte B) a, (byte R, byte G, byte B) b) =>
        Math.Abs(a.R - b.R) + Math.Abs(a.G - b.G) + Math.Abs(a.B - b.B);

    private static bool LooksLikeSocialHeader(string text) =>
        text.Contains(" @", StringComparison.Ordinal) ||
        text.StartsWith('@') ||
        text.Contains("· ", StringComparison.Ordinal) ||
        text.Contains(" ·", StringComparison.Ordinal);

    private static bool LooksLikeCodeOrFileIdentifier(string text)
    {
        if (text.StartsWith("//", StringComparison.Ordinal) ||
            text.StartsWith("/*", StringComparison.Ordinal) ||
            text.StartsWith("public ", StringComparison.Ordinal) ||
            text.StartsWith("private ", StringComparison.Ordinal) ||
            text.StartsWith("var ", StringComparison.Ordinal) ||
            text.StartsWith("return ", StringComparison.Ordinal))
        {
            return true;
        }

        if (!text.Contains(' ') && text.Contains('.') && text.Length <= 48)
        {
            var dot = text.LastIndexOf('.');
            var extLen = text.Length - dot - 1;
            if (extLen is >= 1 and <= 6 && text[(dot + 1)..].All(char.IsLetterOrDigit))
            {
                return true;
            }
        }

        return false;
    }

    private static bool LooksLikeMetricOrCountLine(string text)
    {
        if (text.Length > 26 || !text.Any(char.IsDigit))
        {
            return false;
        }

        var lower = text.ToLowerInvariant();
        return lower.Contains("posts", StringComparison.Ordinal) ||
               lower.Contains("req/s", StringComparison.Ordinal) ||
               lower.EndsWith("ms", StringComparison.Ordinal) ||
               lower.EndsWith('%') ||
               text.StartsWith('$') ||
               text.StartsWith('¥') ||
               text.StartsWith('€');
    }

    private static int CountWords(string text)
    {
        var count = 0;
        var inWord = false;
        foreach (var ch in text)
        {
            if (char.IsWhiteSpace(ch))
            {
                inWord = false;
            }
            else if (!inWord)
            {
                count++;
                inWord = true;
            }
        }

        return count;
    }
}
