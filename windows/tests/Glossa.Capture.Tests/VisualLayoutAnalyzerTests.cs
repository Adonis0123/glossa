using Glossa.Core;
using Xunit;

namespace Glossa.Capture.Tests;

public sealed class VisualLayoutAnalyzerTests
{
    [Fact]
    public void GroupIntoParagraphs_WithBitmap_SeparatesSidebarIconsDividerLinesAndMutedMetadata()
    {
        const int width = 400;
        const int height = 320;
        var bgra = CreateFilledBgra(width, height, 255, 255, 255);

        FillRect(bgra, width, height, 20, 20, 18, 18, 20, 20, 20);
        FillRect(bgra, width, height, 52, 22, 60, 16, 20, 20, 20);

        FillRect(bgra, width, height, 20, 44, 18, 18, 20, 20, 20);
        FillRect(bgra, width, height, 52, 46, 68, 16, 20, 20, 20);

        FillRect(bgra, width, height, 40, 110, 180, 14, 120, 130, 140);
        FillRect(bgra, width, height, 40, 132, 220, 15, 15, 20, 25);

        FillRect(bgra, width, height, 40, 190, 200, 15, 15, 20, 25);
        FillRect(bgra, width, height, 20, 211, 340, 2, 215, 220, 225);
        FillRect(bgra, width, height, 40, 218, 200, 15, 15, 20, 25);

        FillRect(bgra, width, height, 40, 260, 120, 36, 15, 20, 25);
        FillRect(bgra, width, height, 72, 270, 56, 16, 255, 255, 255);

        var bitmap = new CapturedBitmap(bgra, width, height, 1.0);
        var lines = new List<RecognizedLine>
        {
            new("Home", new ScreenRect(52, 22, 60, 16)),
            new("Explore", new ScreenRect(52, 46, 68, 16)),
            new("Trending in Singapore", new ScreenRect(40, 110, 180, 14)),
            new("#RoundOneSeries", new ScreenRect(40, 132, 220, 15)),
            new("First card body text", new ScreenRect(40, 190, 200, 15)),
            new("Second card body text", new ScreenRect(40, 218, 200, 15)),
            new("Follow", new ScreenRect(72, 270, 56, 16)),
        };

        var paragraphs = OcrGeometry.GroupIntoParagraphs(lines, bitmap);
        Assert.Equal(7, paragraphs.Count);
        Assert.Equal("Home", paragraphs[0].Text);
        Assert.Equal("Explore", paragraphs[1].Text);
        Assert.Equal("Trending in Singapore", paragraphs[2].Text);
        Assert.Equal("#RoundOneSeries", paragraphs[3].Text);
        Assert.Equal("First card body text", paragraphs[4].Text);
        Assert.Equal("Second card body text", paragraphs[5].Text);

        var button = paragraphs[6];
        Assert.Equal("Follow", button.Text);
        Assert.Equal(LayoutBlockKind.Button, button.BlockKind);
        Assert.NotNull(button.Lines);
        Assert.Single(button.Lines!);
    }

    [Fact]
    public void MergeTileBoxes_MergesSeamSpanningFragments_AndDeduplicatesOverlapOnlyBox()
    {
        var tile0 = new PixelRect(0, 0, 1600, 1080);
        var tile1 = new PixelRect(1472, 0, 1088, 1080);

        var merged = RapidOcrOnnxEngine.MergeTileBoxes(
            [
                (tile0, [new PixelRect(1400, 200, 200, 24), new PixelRect(1500, 320, 60, 22)]),
                (tile1, [new PixelRect(1472, 200, 228, 24), new PixelRect(1500, 320, 60, 22)]),
            ],
            imageWidth: 2560,
            imageHeight: 1080);

        var seamLine = merged.Single(b => b.Top == 200);
        Assert.Equal(1400, seamLine.Left);
        Assert.Equal(1700, seamLine.Right);

        var overlapOnly = merged.Where(b => b.Top == 320).ToList();
        Assert.Single(overlapOnly);
    }

    [Fact]
    public void FrozenScreenTextSession_DetectsWordsCrossingCropBoundary()
    {
        var line = new RecognizedLine(
            "ConfidentialToken",
            new ScreenRect(100, 50, 100, 20),
            [new RecognizedSegment(0, 17, new ScreenRect(100, 50, 100, 20))]);
        var screenText = new ScreenText([line]);

        Assert.True(FrozenScreenTextSession.HasWordCrossingRegionBoundary(screenText, new ScreenRect(140, 40, 20, 40)));
        Assert.False(FrozenScreenTextSession.HasWordCrossingRegionBoundary(screenText, new ScreenRect(95, 40, 110, 40)));
    }

    private static byte[] CreateFilledBgra(int width, int height, byte r, byte g, byte b)
    {
        var buf = new byte[width * height * 4];
        for (var i = 0; i < buf.Length; i += 4)
        {
            buf[i] = b;
            buf[i + 1] = g;
            buf[i + 2] = r;
            buf[i + 3] = 255;
        }

        return buf;
    }

    private static void FillRect(byte[] bgra, int width, int height, int x0, int y0, int w, int h, byte r, byte g, byte b)
    {
        var x1 = Math.Min(width, x0 + w);
        var y1 = Math.Min(height, y0 + h);
        for (var y = Math.Max(0, y0); y < y1; y++)
        {
            for (var x = Math.Max(0, x0); x < x1; x++)
            {
                var idx = ((y * width) + x) * 4;
                bgra[idx] = b;
                bgra[idx + 1] = g;
                bgra[idx + 2] = r;
                bgra[idx + 3] = 255;
            }
        }
    }
}
