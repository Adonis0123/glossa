using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Glossa.App.ViewModels;
using Glossa.Core;

namespace Glossa.App.Views;

public partial class RegionPickerOverlay : Window
{
    private readonly BitmapSource _frozenDesktop;
    private readonly RegionPickerController _controller;

    public RegionPickerController Controller => _controller;

    public RegionPickerOverlay(
        BitmapSource frozenDesktop,
        Rect virtualDesktopDipBounds,
        ImageCaptureMode initialMode,
        double dpiScale = 1.0)
    {
        InitializeComponent();
        _frozenDesktop = frozenDesktop;
        Left = virtualDesktopDipBounds.Left;
        Top = virtualDesktopDipBounds.Top;
        Width = virtualDesktopDipBounds.Width;
        Height = virtualDesktopDipBounds.Height;

        FrozenBackgroundImage.Source = _frozenDesktop;
        FrozenBackgroundImage.Width = Width;
        FrozenBackgroundImage.Height = Height;

        _controller = new RegionPickerController(new Rect(0, 0, Width, Height), initialMode, dpiScale);
        DataContext = _controller;

        _controller.SelectionCommitted += (_, _) => Close();
        _controller.SelectionCanceled += Close;
        // WHY: Canvas positions children before the first visible badge has a measured size.
        SelectionBadge.SizeChanged += (_, _) => PositionSelectionBadge();
        TopHintPill.SizeChanged += (_, _) => PositionHint();

        UpdateSelectionGeometry();
        Loaded += (_, _) =>
        {
            Activate();
            Focus();
        };
    }

    public CroppedBitmap? CropCommittedSelection()
    {
        if (!_controller.IsCommitted)
        {
            return null;
        }

        var rect = _controller.SelectionRect;
        var scaleX = _frozenDesktop.PixelWidth / Math.Max(1.0, Width);
        var scaleY = _frozenDesktop.PixelHeight / Math.Max(1.0, Height);

        var px = Math.Clamp((int)Math.Round(rect.X * scaleX), 0, _frozenDesktop.PixelWidth - 1);
        var py = Math.Clamp((int)Math.Round(rect.Y * scaleY), 0, _frozenDesktop.PixelHeight - 1);
        var pw = Math.Clamp((int)Math.Round(rect.Width * scaleX), 1, _frozenDesktop.PixelWidth - px);
        var ph = Math.Clamp((int)Math.Round(rect.Height * scaleY), 1, _frozenDesktop.PixelHeight - py);

        var cropped = new CroppedBitmap(_frozenDesktop, new Int32Rect(px, py, pw, ph));
        cropped.Freeze();
        return cropped;
    }

    private void UpdateSelectionGeometry()
    {
        if (_controller.IsAltMagnifierVisible)
        {
            UpdateMagnifier(_controller.LastPointer);
        }

        if (!_controller.HasSelection || _controller.SelectionRect.IsEmpty)
        {
            TopHintPill.Visibility = Visibility.Visible;
            PositionHint();
            DimTop.Width = Width;
            DimTop.Height = Height;
            Canvas.SetLeft(DimTop, 0);
            Canvas.SetTop(DimTop, 0);
            DimBottom.Width = 0;
            DimLeft.Width = 0;
            DimRight.Width = 0;
            SelectionBorder.Visibility = Visibility.Collapsed;
            SelectionBadge.Visibility = Visibility.Collapsed;
            return;
        }

        TopHintPill.Visibility = Visibility.Collapsed;
        var r = _controller.SelectionRect;

        Canvas.SetLeft(DimTop, 0);
        Canvas.SetTop(DimTop, 0);
        DimTop.Width = Width;
        DimTop.Height = Math.Max(0, r.Top);

        Canvas.SetLeft(DimBottom, 0);
        Canvas.SetTop(DimBottom, r.Bottom);
        DimBottom.Width = Width;
        DimBottom.Height = Math.Max(0, Height - r.Bottom);

        Canvas.SetLeft(DimLeft, 0);
        Canvas.SetTop(DimLeft, r.Top);
        DimLeft.Width = Math.Max(0, r.Left);
        DimLeft.Height = Math.Max(0, r.Height);

        Canvas.SetLeft(DimRight, r.Right);
        Canvas.SetTop(DimRight, r.Top);
        DimRight.Width = Math.Max(0, Width - r.Right);
        DimRight.Height = Math.Max(0, r.Height);

        SelectionBorder.Visibility = Visibility.Visible;
        Canvas.SetLeft(SelectionBorder, r.Left);
        Canvas.SetTop(SelectionBorder, r.Top);
        SelectionBorder.Width = r.Width;
        SelectionBorder.Height = r.Height;

        SelectionBadge.Visibility = Visibility.Visible;
        PositionSelectionBadge();
    }

    private void PositionHint()
    {
        var hintBottom = TopHintPill.ActualHeight + 40;
        var magnifierOverlaps = _controller.IsAltMagnifierVisible && Canvas.GetTop(MagnifierLoupe) < hintBottom;
        TopHintPill.VerticalAlignment = _controller.LastPointer.Y < hintBottom || magnifierOverlaps
            ? VerticalAlignment.Bottom : VerticalAlignment.Top;
    }

    private void PositionSelectionBadge()
    {
        if (!_controller.HasSelection) return;
        var r = _controller.SelectionRect;
        var badgeWidth = SelectionBadge.ActualWidth;
        var badgeHeight = SelectionBadge.ActualHeight;
        Canvas.SetLeft(SelectionBadge, Math.Clamp(r.Left, 0, Math.Max(0, Width - badgeWidth)));
        var above = r.Top - badgeHeight - 6;
        Canvas.SetTop(SelectionBadge, above >= 0 ? above : Math.Max(0, Math.Min(r.Bottom + 6, Height - badgeHeight)));
    }

    private void UpdateMagnifier(Point pt)
    {
        var lx = pt.X + 20 + 124 > Width ? pt.X - 144 : pt.X + 20;
        var ly = pt.Y + 20 + 124 > Height ? pt.Y - 144 : pt.Y + 20;
        Canvas.SetLeft(MagnifierLoupe, Math.Max(4, lx));
        Canvas.SetTop(MagnifierLoupe, Math.Max(4, ly));

        var viewW = 31.0 / Math.Max(1.0, Width);
        var viewH = 31.0 / Math.Max(1.0, Height);
        var vx = (pt.X / Math.Max(1.0, Width)) - (viewW * 0.5);
        var vy = (pt.Y / Math.Max(1.0, Height)) - (viewH * 0.5);

        MagnifierBrushTarget.Fill = new ImageBrush(_frozenDesktop)
        {
            Viewbox = new Rect(vx, vy, viewW, viewH),
            ViewboxUnits = BrushMappingMode.RelativeToBoundingBox,
            Stretch = Stretch.Fill
        };
    }

    private void OnOverlayMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        CaptureMouse();
        _controller.BeginDrag(e.GetPosition(RootCanvas));
        UpdateSelectionGeometry();
    }

    private void OnOverlayMouseMove(object sender, MouseEventArgs e)
    {
        _controller.MovePointer(e.GetPosition(RootCanvas));
        UpdateSelectionGeometry();
    }

    private void OnOverlayMouseLeftButtonUp(object sender, MouseButtonEventArgs e)
    {
        ReleaseMouseCapture();
        _controller.EndDrag();
    }

    private void OnOverlayMouseRightButtonUp(object sender, MouseButtonEventArgs e)
    {
        _controller.HandleRightClick();
    }

    private void OnOverlayPreviewKeyDown(object sender, KeyEventArgs e)
    {
        e.Handled = true;
        _controller.HandleKeyDown(e.Key == Key.System ? e.SystemKey : e.Key, Keyboard.Modifiers);
        UpdateSelectionGeometry();
    }

    private void OnOverlayPreviewKeyUp(object sender, KeyEventArgs e)
    {
        _controller.HandleKeyUp(e.Key == Key.System ? e.SystemKey : e.Key, Keyboard.Modifiers);
        UpdateSelectionGeometry();
    }
}
