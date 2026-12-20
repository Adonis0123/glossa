using System.Windows;
using Glossa.App.Imaging;
using Glossa.App.ViewModels;
using Glossa.Core;
using Glossa.Core.Generated;
using Xunit;

namespace Glossa.App.Tests;

public sealed class TextSizingAndLayoutTests
{
    private static Size SyntheticMeasurePx(string text, double fontSize, bool isBold, double lineSpacing, double maxWidth)
    {
        var charWidth = fontSize * (isBold ? 0.62 : 0.56);
        var charsPerLine = Math.Max(1.0, Math.Floor(maxWidth / Math.Max(1.0, charWidth)));
        var lines = 0;
        var longestLineWidth = 0.0;

        foreach (var raw in text.Split('\n'))
        {
            var lineCount = Math.Max(1, (int)Math.Ceiling(raw.Length / charsPerLine));
            lines += lineCount;
            longestLineWidth = Math.Max(longestLineWidth, Math.Min(maxWidth, raw.Length * charWidth));
        }

        var lineH = fontSize * 1.25;
        var height = (lines * lineH) + (Math.Max(0, lines - 1) * lineSpacing);
        var width = lines > 1 ? maxWidth : Math.Max(longestLineWidth, charWidth);
        return new Size(width, height);
    }

    [Fact]
    public void TranslatedTextLayout_PaddedReturnsNullOnEmptyRects()
    {
        Assert.Null(TranslatedTextLayout.Padded(Rect.Empty, new Rect(0, 0, 100, 100)));
        Assert.Null(TranslatedTextLayout.Padded(new Rect(10, 10, 20, 20), Rect.Empty));
    }

    [Fact]
    public void TranslatedTextLayout_GrowsShortMultilineWithoutCrossingNeighborAndSplitsNarrowGaps()
    {
        var bounds = new Rect(0, 0, 500, 300);
        var boxA = new Rect(20, 20, 260, 84);
        var boxB = new Rect(20, 106, 260, 28);

        var paddedA = TranslatedTextLayout.Padded(boxA, bounds, [boxA, boxB]);
        var paddedB = TranslatedTextLayout.Padded(boxB, bounds, [boxA, boxB]);
        Assert.NotNull(paddedA);
        Assert.NotNull(paddedB);
        Assert.True(paddedA!.Value.Bottom <= paddedB!.Value.Top + 0.01);

        var items = new[]
        {
            new TextLayoutItem(paddedA.Value, LineHeight: 20, Text: "简短译文", IsBold: false, LineCount: 3),
            new TextLayoutItem(paddedB.Value, LineHeight: 20, Text: "第二行标签", IsBold: false, LineCount: 1)
        };

        var planned = TranslatedTextLayout.Plan(items, [paddedA.Value, paddedB.Value], bounds, ReadingSize.Automatic, SyntheticMeasurePx);
        Assert.Equal(2, planned.Count);
        Assert.True(planned[0].FontSize > TranslatedTextLayout.OriginalSize(20));
        Assert.False(planned[0].Overflows);
        Assert.True(planned[0].Rect.Bottom <= paddedB.Value.Top + 0.01);
    }

    [Fact]
    public void TranslatedTextLayout_MarksLimitedAndOverflowsWhenSpaceIsTight()
    {
        var bounds = new Rect(0, 0, 200, 90);
        var boxA = new Rect(10, 10, 160, 32);
        var boxB = new Rect(10, 48, 160, 24);
        var items = new[]
        {
            new TextLayoutItem(boxA, LineHeight: 20, Text: "这是一段在放大后会被空间限制的较长译文内容", IsBold: false, LineCount: 2),
            new TextLayoutItem(boxB, LineHeight: 16, Text: "固定下方邻居", IsBold: false, LineCount: 1)
        };

        var enlarged = TranslatedTextLayout.Plan(items, [boxA, boxB], bounds, new ReadingSize(160), SyntheticMeasurePx);
        Assert.True(enlarged[0].Limited || enlarged[0].Overflows);

        var tinyBox = new Rect(10, 10, 40, 16);
        var overflowPlan = TranslatedTextLayout.Plan(
            [new TextLayoutItem(tinyBox, LineHeight: 14, Text: new string('译', 80), IsBold: false, LineCount: 1)],
            [tinyBox],
            new Rect(0, 0, 55, 28),
            ReadingSize.Automatic,
            SyntheticMeasurePx);
        Assert.True(overflowPlan[0].Overflows);
    }

    [Fact]
    public void ImageWorkspace_SetImageTextSize_RedrawsLocallyWithoutRetranslatingAndPersists()
    {
        StaTestRunner.Run(() =>
        {
            var sample = SampleFixtures.CreateWorkspaceSample();
            var vm = new ImageWorkspaceViewModel(
                sample.Bitmap,
                sample.Paragraphs,
                ImageCaptureMode.ImageTranslate,
                sample.StubTranslations);

            var observed = new List<ReadingSize>();
            vm.ImageTextSizeChanged += observed.Add;

            var initialBitmap = vm.TranslatedBitmap;
            Assert.NotNull(initialBitmap);
            Assert.Equal(ReadingSize.Automatic, vm.ImageTextSize);
            Assert.Equal(UIStrings.Popover.TextSizeAuto, vm.ImageTextSizeDisplay);

            vm.ShowOriginalOverlay = true;
            vm.SetImageTextSize(new ReadingSize(120));

            Assert.Equal(120, vm.ImageTextSize.Percent);
            Assert.Equal("120%", vm.ImageTextSizeDisplay);
            Assert.False(vm.ShowOriginalOverlay);
            Assert.NotSame(initialBitmap, vm.TranslatedBitmap);
            Assert.Equal(0, vm.ParagraphEngineRequestCount);
            Assert.Equal(0, vm.VisionEngineRequestCount);
            Assert.Equal(16.8, vm.TranscriptTranslationFontSize, 1);

            vm.SetImageTextSize(new ReadingSize(90));
            Assert.Equal(90, vm.ImageTextSize.Percent);
            Assert.Equal([new ReadingSize(120), new ReadingSize(90)], observed);
            Assert.Equal(12.6, vm.TranscriptTranslationFontSize, 1);

            var literalOnly = new[] { new OcrParagraph("lit", "MAPLE42", 10, 10, 80, 24, []) };
            var literalVm = new ImageWorkspaceViewModel(
                sample.Bitmap,
                literalOnly,
                ImageCaptureMode.ImageTranslate,
                new Dictionary<string, string> { ["MAPLE42"] = "MAPLE42" });
            Assert.False(literalVm.CanResizeImageText);
            literalVm.ViewMode = ImageViewMode.TextComparison;
            Assert.True(literalVm.CanResizeImageText);
        });
    }

    [Fact]
    public void PopoverViewModel_TextSizeAndAdaptiveScale_RemainSteadyWhileEditingAndResetAcrossLookups()
    {
        var vm = new PopoverViewModel();
        var persisted = new List<ReadingSize>();
        vm.TextSizeChanged += persisted.Add;

        vm.WindowWidth = 432;
        vm.ConfigureHoverLookup("Hello world", null, "你好世界");
        Assert.True(vm.ShowTextSizeControls);
        Assert.True(vm.IsCompactTextSizeVisible);
        Assert.False(vm.IsInlineTextSizeVisible);

        vm.WindowWidth = 760;
        Assert.True(vm.IsInlineTextSizeVisible);
        Assert.False(vm.IsCompactTextSizeVisible);

        vm.IncreaseTextSize();
        Assert.Equal(110, vm.TextSize.Percent);
        Assert.Equal([new ReadingSize(110)], persisted);
        Assert.True(vm.TranslationFontSize > 15.0);

        static double FastMeasure(string text, double fontSize, double lineHeight, double maxWidth)
        {
            var charsPerLine = Math.Max(1.0, Math.Floor(maxWidth / Math.Max(1.0, fontSize * 0.6)));
            var lines = text.Split('\n').Sum(line => Math.Max(1, (int)Math.Ceiling(line.Length / charsPerLine)));
            return lines * (lineHeight > 0 ? lineHeight : fontSize * 1.3);
        }

        vm.ResetTextSize();
        vm.OpenEmptyDraft();
        vm.WindowWidth = 780;
        var longDraft = string.Join('\n', Enumerable.Range(1, 10).Select(i => $"Draft line {i} content"));
        vm.DraftText = longDraft;
        vm.SourceText = longDraft;
        vm.ResetTranslation(longDraft);
        vm.Phase = PopoverPhase.Result;
        vm.UpdateAdaptiveScale(152, isManualHeight: false, FastMeasure);
        Assert.Equal(1.0, vm.AdaptiveScale, 4);

        vm.DraftText = longDraft + "\nMore typing";
        vm.UpdateAdaptiveScale(152, isManualHeight: false, FastMeasure);
        Assert.Equal(1.0, vm.AdaptiveScale, 4);

        vm.ConfigureHoverLookup("Short phrase", null, "短语");
        vm.WindowWidth = 780;
        vm.BeginEditOriginal();
        vm.DraftText = "Short phrase!";
        vm.UpdateAdaptiveScale(260, isManualHeight: true, FastMeasure);
        Assert.True(vm.AdaptiveScale > 1.0);
    }
}
