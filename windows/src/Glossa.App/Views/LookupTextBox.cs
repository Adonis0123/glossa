using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;

namespace Glossa.App.Views;

// WHY: Use the same UTF-16 coordinates for hit testing, native selection and
// alignment. Drawing behind the text leaves selection, copy and wrapping intact.
internal sealed class LookupTextBox : TextBox
{
    public static readonly DependencyProperty WordRangeProperty = DependencyProperty.Register(
        nameof(WordRange), typeof((int, int)?), typeof(LookupTextBox),
        new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.AffectsRender,
            (sender, _) => ((LookupTextBox)sender).RevealWord()));

    public (int Start, int Length)? WordRange
    {
        get => ((int, int)?)GetValue(WordRangeProperty);
        set => SetValue(WordRangeProperty, value);
    }

    public LookupTextBox()
    {
        AddHandler(ScrollViewer.ScrollChangedEvent, new ScrollChangedEventHandler((_, _) =>
        {
            if (WordRange is not null || SelectionLength > 0) InvalidateVisual();
        }));
        Loaded += (_, _) => RevealWord();
    }

    private void RevealWord()
    {
        if (!IsLoaded || WordRange is not { } range) return;
        Dispatcher.BeginInvoke(DispatcherPriority.Loaded, () =>
        {
            if (!IsVisible || WordRange != range || (uint)range.Start >= Text.Length) return;
            var line = GetLineIndexFromCharacterIndex(range.Start);
            if (line >= 0 && (line < GetFirstVisibleLineIndex() || line > GetLastVisibleLineIndex()))
                ScrollToLine(line);
        });
    }

    protected override void OnSelectionChanged(RoutedEventArgs e)
    {
        base.OnSelectionChanged(e);
        InvalidateVisual();
    }

    protected override void OnRender(DrawingContext drawing)
    {
        base.OnRender(drawing);
        // WHY: A non-activating window need not own keyboard focus while
        // dragging. Keep the selected phrase visible in that case too.
        var highlight = SelectionLength == 0 ? WordRange :
            IsSelectionActive || SelectionLength > 2048 ? null : (SelectionStart, SelectionLength);
        if (highlight is not { } range ||
            range.Start < 0 || range.Length <= 0 || range.Start > Text.Length - range.Length) return;

        var start = range.Start;
        var end = start + range.Length;
        var line = GetLineIndexFromCharacterIndex(start);
        var last = GetLineIndexFromCharacterIndex(end - 1);
        if (line < 0 || last < line) return;
        var fill = (Brush)FindResource("Brush.Selected");
        var accent = (Brush)FindResource("Brush.AccentForeground");
        drawing.PushClip(new RectangleGeometry(new Rect(RenderSize)));
        for (; line <= last; line++)
        {
            int next = line == last ? end : GetCharacterIndexFromLineIndex(line + 1);
            if (next <= start) break;
            var leading = GetRectFromCharacterIndex(start);
            var trailing = GetRectFromCharacterIndex(next - 1, trailingEdge: true);
            if (!leading.IsEmpty && !trailing.IsEmpty)
            {
                var rect = Rect.Union(leading, trailing);
                drawing.DrawRectangle(fill, null, rect);
                drawing.DrawRectangle(accent, null, new Rect(rect.Left, rect.Bottom - 1.5, rect.Width, 1.5));
            }
            start = next;
        }
        drawing.Pop();
    }
}
