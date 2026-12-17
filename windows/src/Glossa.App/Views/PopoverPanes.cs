using System.Windows;
using System.Windows.Controls;

namespace Glossa.App.Views;

internal sealed class PopoverPanes : Panel
{
    private const double ColumnGap = 27;
    private const double RowGap = 17;

    private UIElement Source => InternalChildren[0];
    private UIElement Divider => InternalChildren[1];
    private UIElement Translation => InternalChildren[2];

    public static readonly DependencyProperty SideBySideProperty = DependencyProperty.Register(
        nameof(SideBySide), typeof(bool), typeof(PopoverPanes),
        new FrameworkPropertyMetadata(false, FrameworkPropertyMetadataOptions.AffectsMeasure));

    public bool SideBySide
    {
        get => (bool)GetValue(SideBySideProperty);
        set => SetValue(SideBySideProperty, value);
    }

    protected override Size MeasureOverride(Size available)
    {
        if (SideBySide)
        {
            var pane = new Size(Math.Max(0, available.Width - ColumnGap) / 2, available.Height);
            Source.Measure(pane);
            Translation.Measure(pane);
            Divider.Measure(new Size(1, available.Height));
            return new Size(2 * Math.Max(Source.DesiredSize.Width, Translation.DesiredSize.Width) + ColumnGap,
                Math.Max(Source.DesiredSize.Height, Translation.DesiredSize.Height));
        }

        var space = Math.Max(0, available.Height - RowGap);
        var limit = new Size(available.Width, space);
        Source.Measure(limit);
        Translation.Measure(limit);
        Divider.Measure(new Size(available.Width, 1));
        var height = Source.DesiredSize.Height + Translation.DesiredSize.Height;
        if (height > space)
        {
            // WHY: A ScrollViewer only gets a usable scroll range when measured with its final height.
            var top = SourceHeight(space);
            Source.Measure(new Size(available.Width, top));
            Translation.Measure(new Size(available.Width, space - top));
        }

        return new Size(Math.Max(Source.DesiredSize.Width, Translation.DesiredSize.Width),
            Math.Min(height, space) + RowGap);
    }

    protected override Size ArrangeOverride(Size size)
    {
        if (SideBySide)
        {
            var width = Math.Max(0, size.Width - ColumnGap) / 2;
            Source.Arrange(new Rect(0, 0, width, size.Height));
            Divider.Arrange(new Rect(width + (ColumnGap - 1) / 2, 0, 1, size.Height));
            Translation.Arrange(new Rect(width + ColumnGap, 0, width, size.Height));
        }
        else
        {
            var space = Math.Max(0, size.Height - RowGap);
            var top = SourceHeight(space);
            Source.Arrange(new Rect(0, 0, size.Width, top));
            Divider.Arrange(new Rect(0, top + (RowGap - 1) / 2, size.Width, 1));
            Translation.Arrange(new Rect(0, top + RowGap, size.Width, space - top));
        }

        return size;
    }

    private double SourceHeight(double space)
    {
        // WHY: Split evenly only when both panes need the room. A short pane yields to the longer one.
        var source = Source.DesiredSize.Height;
        var remaining = space - Translation.DesiredSize.Height;
        return Math.Clamp(space / 2, Math.Min(source, remaining), Math.Max(source, remaining));
    }
}
