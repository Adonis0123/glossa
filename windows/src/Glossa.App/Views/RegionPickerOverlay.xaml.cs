using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Glossa.App.Interop;
using Glossa.App.ViewModels;
using Glossa.Capture;
using Glossa.Core;

namespace Glossa.App.Views;

public partial class RegionPickerOverlay : Window
{
    private readonly BitmapSource _frozenDesktop;
    private readonly RegionPickerController _controller;
    private readonly PixelRect? _virtualPhysicalBounds;

    public RegionPickerController Controller => _controller;

    public RegionPickerOverlay(
        BitmapSource frozenDesktop,
        Rect virtualDesktopDipBounds,
        ImageCaptureMode initialMode,
        double dpiScale = 1.0,
        PixelRect? virtualPhysicalBounds = null,
        IReadOnlyList<MonitorInfo>? monitors = null)
    {
        InitializeComponent();
        _frozenDesktop = frozenDesktop;
        _virtualPhysicalBounds = virtualPhysicalBounds;
        Left = virtualDesktopDipBounds.Left;
        Top = virtualDesktopDipBounds.Top;
        Width = virtualDesktopDipBounds.Width;
        Height = virtualDesktopDipBounds.Height;

        FrozenBackgroundImage.Source = _frozenDesktop;
        FrozenBackgroundImage.Width = Width;
        FrozenBackgroundImage.Height = Height;

        var physicalBounds = virtualPhysicalBounds is { IsEmpty: false } pb
            ? pb
            : new PixelRect(0, 0, frozenDesktop.PixelWidth, frozenDesktop.PixelHeight);
        _controller = new RegionPickerController(new Rect(0, 0, Width, Height), initialMode, dpiScale, physicalBounds, monitors);
        DataContext = _controller;

        _controller.SelectionCommitted += (_, _) => Close();
        _controller.SelectionCanceled += Close;
        // WHY: Canvas positions children before the first visible badge has a measured size.
        SelectionBadge.SizeChanged += (_, _) => PositionSelectionBadge();
        TopHintPill.SizeChanged += (_, _) => PositionHint();

        SourceInitialized += (_, _) =>
        {
            if (_virtualPhysicalBounds is { IsEmpty: false } bounds)
            {
                // WHY: Position the multi-monitor overlay in exact virtual physical pixels so PerMonitorV2 never mis-scales mixed-DPI monitors.
                var hwnd = new WindowInteropHelper(this).Handle;
                if (hwnd != 0)
                {
                    Win32Interop.SetWindowPos(
                        hwnd,
                        Win32Interop.HWND_TOPMOST,
                        bounds.X,
                        bounds.Y,
                        bounds.Width,
                        bounds.Height,
                        Win32Interop.SWP_SHOWWINDOW);
                }
            }
        };
        SizeChanged += (_, e) =>
        {
            if (e.NewSize.Width > 0 && e.NewSize.Height > 0)
            {
                FrozenBackgroundImage.Width = e.NewSize.Width;
                FrozenBackgroundImage.Height = e.NewSize.Height;
                _controller.UpdateDesktopBounds(new Rect(0, 0, e.NewSize.Width, e.NewSize.Height));
                UpdateSelectionGeometry();
            }
        };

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

        var phys = _controller.SelectionPhysicalRect;
        if (phys.IsEmpty)
        {
            return null;
        }

        var origin = _controller.PhysicalBounds;
        var px = Math.Clamp(phys.X - origin.X, 0, Math.Max(0, _frozenDesktop.PixelWidth - 1));
        var py = Math.Clamp(phys.Y - origin.Y, 0, Math.Max(0, _frozenDesktop.PixelHeight - 1));
        var pw = Math.Clamp(phys.Width, 1, Math.Max(1, _frozenDesktop.PixelWidth - px));
        var ph = Math.Clamp(phys.Height, 1, Math.Max(1, _frozenDesktop.PixelHeight - py));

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
        var pos = ComputeSelectionBadgePosition(
            _controller.SelectionRect,
            new Size(SelectionBadge.ActualWidth, SelectionBadge.ActualHeight),
            new Size(Width, Height),
            _controller.LastPointer,
            _controller.GetMonitorOverlayRects());
        Canvas.SetLeft(SelectionBadge, pos.X);
        Canvas.SetTop(SelectionBadge, pos.Y);
    }

    // WHY: Staggered multi-monitor virtual bounds contain dead gaps; anchor the badge inside an actual display so
    // size readouts and >64 MP warnings never fall off-screen.
    internal static Point ComputeSelectionBadgePosition(
        Rect selectionRect,
        Size badgeSize,
        Size overlaySize,
        Point pointer,
        IReadOnlyList<Rect>? monitorOverlayRects = null)
    {
        var fallbackBounds = new Rect(0, 0, Math.Max(0, overlaySize.Width), Math.Max(0, overlaySize.Height));
        var bounds = SelectBadgeMonitorBounds(selectionRect, pointer, monitorOverlayRects, fallbackBounds);

        var visibleSelection = Rect.Intersect(selectionRect, bounds);
        if (visibleSelection.IsEmpty)
        {
            visibleSelection = selectionRect;
        }

        var badgeWidth = Math.Max(0, badgeSize.Width);
        var badgeHeight = Math.Max(0, badgeSize.Height);

        var maxX = Math.Max(bounds.Left, bounds.Right - badgeWidth);
        var x = Math.Clamp(visibleSelection.Left, bounds.Left, maxX);

        var above = visibleSelection.Top - badgeHeight - 6;
        var below = visibleSelection.Bottom + 6;
        double y;
        if (above >= bounds.Top && above + badgeHeight <= bounds.Bottom)
        {
            y = above;
        }
        else if (below >= bounds.Top && below + badgeHeight <= bounds.Bottom)
        {
            y = below;
        }
        else
        {
            var maxY = Math.Max(bounds.Top, bounds.Bottom - badgeHeight);
            y = Math.Clamp(visibleSelection.Top + 8, bounds.Top, maxY);
        }

        return new Point(x, y);
    }

    private static Rect SelectBadgeMonitorBounds(
        Rect selectionRect,
        Point pointer,
        IReadOnlyList<Rect>? monitorOverlayRects,
        Rect fallbackBounds)
    {
        if (monitorOverlayRects is not { Count: > 0 })
        {
            return fallbackBounds;
        }

        var candidates = new List<Rect>();
        foreach (var mon in monitorOverlayRects)
        {
            if (mon.IsEmpty || mon.Width <= 0 || mon.Height <= 0) continue;
            var hit = Rect.Intersect(selectionRect, mon);
            if (!hit.IsEmpty && hit.Width > 0 && hit.Height > 0)
            {
                candidates.Add(mon);
            }
        }

        var pool = candidates.Count > 0 ? candidates : monitorOverlayRects;
        Rect best = fallbackBounds;
        var bestDistSq = double.PositiveInfinity;
        foreach (var mon in pool)
        {
            if (mon.IsEmpty || mon.Width <= 0 || mon.Height <= 0) continue;
            if (mon.Contains(pointer))
            {
                return mon;
            }

            var dx = pointer.X < mon.Left ? mon.Left - pointer.X : (pointer.X > mon.Right ? pointer.X - mon.Right : 0);
            var dy = pointer.Y < mon.Top ? mon.Top - pointer.Y : (pointer.Y > mon.Bottom ? pointer.Y - mon.Bottom : 0);
            var distSq = dx * dx + dy * dy;
            if (distSq < bestDistSq)
            {
                bestDistSq = distSq;
                best = mon;
            }
        }

        return best;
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
