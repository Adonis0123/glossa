using Glossa.Core;
using Xunit;

namespace Glossa.Core.Tests;

public sealed class ReadingSizeTests
{
    [Theory]
    [InlineData(70, 70)]
    [InlineData(100, 100)]
    [InlineData(160, 160)]
    [InlineData(60, 100)]
    [InlineData(170, 100)]
    [InlineData(105, 100)]
    [InlineData(0, 100)]
    public void ReadingSize_NormalizesOutOfRangeOrNonMultipleOfTenToAutomatic(int input, int expected)
    {
        var size = new ReadingSize(input);
        Assert.Equal(expected, size.Percent);
        Assert.Equal(expected / 100.0, size.Scale, 6);
    }

    [Fact]
    public void ReadingSize_DefaultStructValueEqualsAutomatic()
    {
        ReadingSize defaulted = default;
        Assert.Equal(ReadingSize.Automatic, defaulted);
        Assert.Equal(100, defaulted.Percent);
        Assert.Equal(1.0, defaulted.Scale, 6);
        Assert.True(defaulted.IsAutomatic);
        Assert.Equal(110, defaulted.Stepped(10).Percent);
    }

    [Fact]
    public void ReadingSize_SteppedClampsAtMinAndMaxBoundaries()
    {
        var min = new ReadingSize(ReadingSize.MinPercent);
        Assert.False(min.CanDecrease);
        Assert.True(min.CanIncrease);
        Assert.Equal(min, min.Stepped(-10));
        Assert.Equal(80, min.Stepped(10).Percent);

        var max = new ReadingSize(ReadingSize.MaxPercent);
        Assert.True(max.CanDecrease);
        Assert.False(max.CanIncrease);
        Assert.Equal(max, max.Stepped(10));
        Assert.Equal(150, max.Stepped(-10).Percent);
    }

    [Fact]
    public void Settings_PersistsImageTextSizeAndPopoverTextSizeIndependently()
    {
        var defaults = Settings.FromJson("{}");
        Assert.Equal(100, defaults.ImageTextSize);
        Assert.Equal(100, defaults.PopoverTextSize);

        var customized = new Settings
        {
            ImageTextSize = 120,
            PopoverTextSize = 110
        };
        var reloaded = Settings.FromJson(customized.ToJson());
        Assert.Equal(120, reloaded.ImageTextSize);
        Assert.Equal(110, reloaded.PopoverTextSize);
        Assert.Equal(customized, reloaded);
        Assert.Equal(customized.GetHashCode(), reloaded.GetHashCode());

        var invalid = Settings.FromJson("{\"imageTextSize\":999,\"popoverTextSize\":15}");
        Assert.Equal(100, invalid.ImageTextSize);
        Assert.Equal(100, invalid.PopoverTextSize);
    }

    [Fact]
    public void ComputePopoverAdaptiveScale_GrowsWhenRoomyAndFallsBackToOneWhenLong()
    {
        static double FakeMeasureHeight(string text, double fontSize, double lineHeight, double maxWidth)
        {
            var charsPerLine = Math.Max(1.0, Math.Floor(maxWidth / Math.Max(1.0, fontSize * 0.6)));
            var lines = 0;
            foreach (var rawLine in text.Split('\n'))
            {
                lines += Math.Max(1, (int)Math.Ceiling(rawLine.Length / charsPerLine));
            }

            var effectiveLineH = lineHeight > 0 ? lineHeight : fontSize * 1.3;
            return lines * effectiveLineH;
        }

        var narrow = ReadingSize.ComputePopoverAdaptiveScale(
            432, 0, isSplit: false, isCompletedLookup: true, isActivelyEditing: false, isDraftSurface: false,
            "Hello world", "你好世界", FakeMeasureHeight);
        Assert.Equal(1.0, narrow, 4);

        var roomy = ReadingSize.ComputePopoverAdaptiveScale(
            790, 382, isSplit: true, isCompletedLookup: true, isActivelyEditing: false, isDraftSurface: false,
            "Alpha beta gamma", "阿尔法贝塔伽马", FakeMeasureHeight);
        Assert.True(roomy > 1.0);

        var twelveLines = string.Join('\n', Enumerable.Range(1, 12).Select(i => $"Line {i} with enough words to fill a line."));
        var crowded = ReadingSize.ComputePopoverAdaptiveScale(
            780, 152, isSplit: true, isCompletedLookup: true, isActivelyEditing: false, isDraftSurface: true,
            twelveLines, twelveLines, FakeMeasureHeight);
        Assert.Equal(1.0, crowded, 4);

        var huge = new string('a', 2100);
        var veryLong = ReadingSize.ComputePopoverAdaptiveScale(
            790, 382, isSplit: true, isCompletedLookup: true, isActivelyEditing: false, isDraftSurface: false,
            huge, "译文", FakeMeasureHeight);
        Assert.Equal(1.0, veryLong, 4);
    }
}
