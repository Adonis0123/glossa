using System.Windows;
using System.Windows.Interop;
using System.Windows.Threading;
using Glossa.App.Interop;
using Glossa.App.Services;
using Glossa.Capture;
using Glossa.Core.Generated;

namespace Glossa.App.Views;

public partial class SelectionFloatWindow : Window
{
    private const int MenuDockGapDip = 6;
    private const int FallbackOffsetXDip = 4;
    private const int FallbackOffsetYDip = 12;
    private const int WorkAreaMarginDip = 8;
    private const int ShadowMarginLeftDip = 8;
    private const int ShadowMarginTopDip = 6;
    private const int ShadowMarginRightDip = 8;
    private const int ShadowMarginBottomDip = 10;

    private readonly DispatcherTimer _autoHideTimer;
    private readonly DispatcherTimer _menuWatchTimer;
    private string _capturedText = string.Empty;
    private Win32Interop.POINT _anchorPoint;
    private nint _hwnd;
    private nint _dockedMenuHwnd;

    public Func<bool>? IsPointerHeldProvider { get; set; }
    public event Action<string, Win32Interop.POINT>? TranslateRequested;
    public event Action<nint, PixelRect>? VisibleBarStateChanged;

    public nint WindowHandle => _hwnd;

    public SelectionFloatWindow()
    {
        InitializeComponent();
        RefreshLocalization();

        _autoHideTimer = new DispatcherTimer
        {
            Interval = TimeSpan.FromSeconds(12)
        };
        _autoHideTimer.Tick += (_, _) => HideFloat();

        _menuWatchTimer = new DispatcherTimer
        {
            Interval = TimeSpan.FromMilliseconds(120)
        };
        _menuWatchTimer.Tick += OnMenuWatchTick;

        SourceInitialized += (_, _) =>
        {
            _hwnd = new WindowInteropHelper(this).Handle;
            if (_hwnd != 0)
            {
                Win32Interop.ApplyNonActivatingStyle(_hwnd, nonActivating: true);
                HwndSource.FromHwnd(_hwnd)?.AddHook(WndProc);
            }
        };
    }

    public void RefreshLocalization()
    {
        var preview = SelectionFloatPolicy.FormatActionPreview(_capturedText);
        ActionLabel.Text = string.IsNullOrEmpty(preview)
            ? UIStrings.Popover.RightClickTranslateAction
            : UIStrings.Popover.RightClickTranslatePreview(preview);
        TranslatePillButton.ToolTip = UIStrings.Popover.RightClickTranslateTooltip;
    }

    internal void SetPreviewText(string sampleText)
    {
        _capturedText = sampleText;
        RefreshLocalization();
    }

    public static (int PhysicalX, int PhysicalY, PixelRect VisibleBarPhysical) ComputeDockedPhysicalPlacement(
        PhysicalPoint clickPoint,
        PixelRect? menuBounds,
        PixelRect workAreaPhysical,
        double dpiScale,
        double windowWidthDip,
        double windowHeightDip)
    {
        var scale = dpiScale > 0 ? dpiScale : 1.0;
        var barWidthDip = Math.Max(120.0, windowWidthDip - ShadowMarginLeftDip - ShadowMarginRightDip);
        var barHeightDip = Math.Max(30.0, windowHeightDip - ShadowMarginTopDip - ShadowMarginBottomDip);

        var gapPx = (int)Math.Round(MenuDockGapDip * scale);
        var margin = (int)Math.Round(WorkAreaMarginDip * scale);
        var shadowLeft = (int)Math.Round(ShadowMarginLeftDip * scale);
        var shadowTop = (int)Math.Round(ShadowMarginTopDip * scale);
        var barWidthPx = (int)Math.Round(barWidthDip * scale);
        var barHeightPx = (int)Math.Round(barHeightDip * scale);

        int barX;
        int barY;

        if (menuBounds is { IsEmpty: false } menu)
        {
            barX = menu.X;
            var aboveY = menu.Y - barHeightPx - gapPx;
            var belowY = menu.Bottom + gapPx;

            if (workAreaPhysical.IsEmpty || aboveY >= workAreaPhysical.Y + margin)
            {
                barY = aboveY;
            }
            else if (belowY + barHeightPx <= workAreaPhysical.Bottom - margin)
            {
                barY = belowY;
            }
            else
            {
                barY = menu.Y;
                var rightX = menu.Right + gapPx;
                barX = rightX + barWidthPx <= workAreaPhysical.Right - margin
                    ? rightX
                    : menu.X - barWidthPx - gapPx;
            }
        }
        else
        {
            var offsetX = (int)Math.Round(FallbackOffsetXDip * scale);
            var offsetY = (int)Math.Round(FallbackOffsetYDip * scale);
            barX = clickPoint.X + offsetX;
            barY = clickPoint.Y - barHeightPx - offsetY;
            if (!workAreaPhysical.IsEmpty && barY < workAreaPhysical.Y + margin)
            {
                barY = clickPoint.Y + offsetY;
            }
        }

        if (!workAreaPhysical.IsEmpty)
        {
            var minX = workAreaPhysical.X + margin;
            var maxX = Math.Max(minX, workAreaPhysical.Right - barWidthPx - margin);
            var minY = workAreaPhysical.Y + margin;
            var maxY = Math.Max(minY, workAreaPhysical.Bottom - barHeightPx - margin);
            barX = Math.Clamp(barX, minX, maxX);
            barY = Math.Clamp(barY, minY, maxY);
        }

        var visibleRect = new PixelRect(barX, barY, barWidthPx, barHeightPx);
        return (barX - shadowLeft, barY - shadowTop, visibleRect);
    }

    public void ShowDockedNearContextMenu(
        string selectedText,
        PhysicalPoint clickPoint,
        ContextMenuPopupMatch? menuMatch)
    {
        _capturedText = selectedText;
        _anchorPoint = new Win32Interop.POINT { X = clickPoint.X, Y = clickPoint.Y };
        _dockedMenuHwnd = menuMatch?.Hwnd ?? 0;
        RefreshLocalization();

        var monitor = MonitorWorkArea.Near(_anchorPoint);
        var scale = monitor.Scale > 0 ? monitor.Scale : 1.0;

        Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        var widthDip = DesiredSize.Width > 1 ? DesiredSize.Width : 180;
        var heightDip = DesiredSize.Height > 1 ? DesiredSize.Height : 48;

        var (physX, physY, visibleRect) = ComputeDockedPhysicalPlacement(
            clickPoint, menuMatch?.Bounds, monitor.Bounds, scale, widthDip, heightDip);
        Left = physX / scale;
        Top = physY / scale;

        ShowActivated = false;
        if (!IsVisible)
        {
            Show();
        }

        UpdateLayout();
        if (_hwnd != 0)
        {
            var finalWidth = ActualWidth > 1 ? ActualWidth : widthDip;
            var finalHeight = ActualHeight > 1 ? ActualHeight : heightDip;
            var (finalX, finalY, finalVisible) = ComputeDockedPhysicalPlacement(
                clickPoint, menuMatch?.Bounds, monitor.Bounds, scale, finalWidth, finalHeight);
            visibleRect = finalVisible;
            Win32Interop.SetWindowPos(
                _hwnd,
                Win32Interop.HWND_TOPMOST,
                finalX,
                finalY,
                0,
                0,
                Win32Interop.SWP_NOSIZE | Win32Interop.SWP_NOACTIVATE);
            VisibleBarStateChanged?.Invoke(_hwnd, visibleRect);
        }

        _menuWatchTimer.Stop();
        if (_dockedMenuHwnd != 0)
        {
            _menuWatchTimer.Start();
        }

        _autoHideTimer.Stop();
        _autoHideTimer.Interval = TimeSpan.FromSeconds(_dockedMenuHwnd != 0 ? 12 : 6);
        _autoHideTimer.Start();
    }

    public void TryInvokeTranslateFromHook() => ExecuteTranslateOnce();

    public void HideFloat()
    {
        _autoHideTimer.Stop();
        _menuWatchTimer.Stop();
        _dockedMenuHwnd = 0;
        _capturedText = string.Empty;
        if (IsVisible)
        {
            Hide();
        }

        VisibleBarStateChanged?.Invoke(0, PixelRect.Empty);
    }

    private void OnMenuWatchTick(object? sender, EventArgs e)
    {
        if (!IsVisible || IsPointerHeldProvider?.Invoke() == true)
        {
            return;
        }

        if (_dockedMenuHwnd != 0 && !Win32Interop.IsWindowVisible(_dockedMenuHwnd))
        {
            HideFloat();
        }
    }

    private void ExecuteTranslateOnce()
    {
        var text = _capturedText;
        var pt = _anchorPoint;
        if (string.IsNullOrWhiteSpace(text))
        {
            return;
        }

        HideFloat();
        TranslateRequested?.Invoke(text, pt);
    }

    private void OnTranslatePillClick(object sender, RoutedEventArgs e) => ExecuteTranslateOnce();

    private void OnWindowMouseEnter(object sender, System.Windows.Input.MouseEventArgs e)
    {
        _autoHideTimer.Stop();
    }

    private void OnWindowMouseLeave(object sender, System.Windows.Input.MouseEventArgs e)
    {
        if (IsVisible && IsPointerHeldProvider?.Invoke() != true)
        {
            _autoHideTimer.Interval = TimeSpan.FromSeconds(_dockedMenuHwnd != 0 ? 12 : 3);
            _autoHideTimer.Start();
        }
    }

    private nint WndProc(nint hwnd, int msg, nint wParam, nint lParam, ref bool handled)
    {
        if (msg == Win32Interop.WM_MOUSEACTIVATE)
        {
            handled = true;
            return new nint(Win32Interop.MA_NOACTIVATE);
        }

        return 0;
    }
}
