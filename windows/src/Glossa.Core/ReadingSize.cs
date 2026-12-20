using System;

namespace Glossa.Core;

public readonly record struct ReadingSize
{
    public const int MinPercent = 70;
    public const int MaxPercent = 160;
    public const int StepPercent = 10;
    public const int DefaultPercent = 100;

    public static readonly ReadingSize Automatic = new(DefaultPercent);

    private readonly int _offset;

    public int Percent => DefaultPercent + _offset;

    public ReadingSize(int percent)
    {
        _offset = NormalizePercent(percent) - DefaultPercent;
    }

    public double Scale => Percent / 100.0;
    public bool IsAutomatic => Percent == DefaultPercent;
    public bool CanDecrease => Percent > MinPercent;
    public bool CanIncrease => Percent < MaxPercent;

    public ReadingSize Stepped(int amount)
    {
        var next = Percent + amount;
        return next is >= MinPercent and <= MaxPercent && next % StepPercent == 0
            ? new ReadingSize(next)
            : this;
    }

    public static int NormalizePercent(int percent) =>
        percent is >= MinPercent and <= MaxPercent && percent % StepPercent == 0
            ? percent
            : DefaultPercent;

    public static double ComputePopoverAdaptiveScale(
        double panelWidth,
        double paneHeight,
        bool isSplit,
        bool isCompletedLookup,
        bool isActivelyEditing,
        bool isDraftSurface,
        string sourceText,
        string translationText,
        Func<string, double, double, double, double> measureTextHeight,
        double baseWidth = 420.0,
        double basePaneHeight = 152.0,
        double sourceBaseSize = 14.0,
        double sourceBaseLineHeight = 21.0,
        double editableSourceBaseSize = 14.0,
        double translationBaseSize = 15.0,
        double translationBaseLineHeight = 22.0,
        double adaptiveDivisor = 16.0,
        double maxExtraSteps = 6.0)
    {
        var wider = Math.Max(0.0, panelWidth - baseWidth) / 160.0;
        var taller = Math.Max(0.0, paneHeight - basePaneHeight) / 72.0;
        var extra = Math.Min(maxExtraSteps, Math.Round(wider + taller, MidpointRounding.AwayFromZero));
        var preferred = 1.0 + (extra / adaptiveDivisor);

        if (extra <= 0 || !isSplit || !isCompletedLookup || isActivelyEditing || string.IsNullOrEmpty(sourceText))
        {
            return preferred;
        }

        if (sourceText.Length > 2048 || translationText.Length > 2048)
        {
            return 1.0;
        }

        var availableHeight = Math.Max(0.0, paneHeight);
        if (availableHeight <= 0)
        {
            return preferred;
        }

        var halfWidth = panelWidth / 2.0;
        var sourceInset = isDraftSurface ? 48.0 : 36.0;
        var sourceWidth = Math.Max(40.0, halfWidth - sourceInset);
        var translationWidth = Math.Max(40.0, halfWidth - 36.0);
        var srcBase = isDraftSurface ? editableSourceBaseSize : sourceBaseSize;

        for (var step = (int)extra; step >= 1; step--)
        {
            var factor = 1.0 + (step / adaptiveDivisor);
            var srcLineHeight = isDraftSurface ? 0.0 : Math.Round(sourceBaseLineHeight * factor, 1);
            var dstLineHeight = Math.Round(translationBaseLineHeight * factor, 1);
            var sourceFits = string.IsNullOrEmpty(sourceText) ||
                             Math.Ceiling(measureTextHeight(sourceText, Math.Round(srcBase * factor, 1), srcLineHeight, sourceWidth)) <= availableHeight;
            var translationFits = string.IsNullOrEmpty(translationText) ||
                                  Math.Ceiling(measureTextHeight(translationText, Math.Round(translationBaseSize * factor, 1), dstLineHeight, translationWidth)) <= availableHeight;
            if (sourceFits && translationFits)
            {
                return factor;
            }
        }

        return 1.0;
    }
}
