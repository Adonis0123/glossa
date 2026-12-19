using System.Windows;
using System.Windows.Interop;
using System.Windows.Threading;
using Glossa.App.Interop;
using Glossa.Capture;
using Glossa.Core.Generated;

namespace Glossa.App.Views;

public partial class SelectionFloatWindow : Window
{
    private const int OffsetXDip = 8;
    private const int OffsetYDip = 12;
    private const int WorkAreaMarginDip = 8;
    private const int ShadowMarginLeftDip = 8;
    private const int ShadowMarginTopDip = 6;
    private const int ShadowMarginRightDip = 8;
    private const int ShadowMarginBottomDip = 10;

    private readonly DispatcherTimer _autoHideTimer;
    private string _capturedText = string.Empty;
    private Win32Interop.POINT _anchorPoint;
    private nint _hwnd;

    public event Action<string, Win32Interop.POINT>? TranslateRequested;
    public event Action<nint>? VisibleHwndChanged;

    public nint WindowHandle => _hwnd;

    public SelectionFloatWindow()
    {
        InitializeComponent();
        RefreshLocalization();

        _autoHideTimer = new DispatcherTimer
        {
            Interval = TimeSpan.FromSeconds(4.5)
        };
        _autoHideTimer.Tick += (_, _) => HideFloat();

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
        ActionLabel.Text = UIStrings.Popover.SelectionFloatAction;
        TranslatePillButton.ToolTip = UIStrings.Popover.SelectionFloatTooltip;
    }

    public static (int PhysicalX, int PhysicalY) ComputeClampedPhysicalOrigin(
        PhysicalPoint releasePoint,
        PixelRect workAreaPhysical,
        double dpiScale,
        double windowWidthDip,
        double windowHeightDip)
    {
        var scale = dpiScale > 0 ? dpiScale : 1.0;
        var pillWidthDip = Math.Max(48.0, windowWidthDip - ShadowMarginLeftDip - ShadowMarginRightDip);
        var pillHeightDip = Math.Max(26.0, windowHeightDip - ShadowMarginTopDip - ShadowMarginBottomDip);

        var offsetX = (int)Math.Round(OffsetXDip * scale);
        var offsetY = (int)Math.Round(OffsetYDip * scale);
        var margin = (int)Math.Round(WorkAreaMarginDip * scale);
        var shadowLeft = (int)Math.Round(ShadowMarginLeftDip * scale);
        var shadowTop = (int)Math.Round(ShadowMarginTopDip * scale);
        var pillWidthPx = (int)Math.Round(pillWidthDip * scale);
        var pillHeightPx = (int)Math.Round(pillHeightDip * scale);

        var pillX = releasePoint.X + offsetX;
        var pillY = releasePoint.Y + offsetY;

        if (!workAreaPhysical.IsEmpty)
        {
            var minX = workAreaPhysical.X + margin;
            var maxX = Math.Max(minX, workAreaPhysical.Right - pillWidthPx - margin);
            var minY = workAreaPhysical.Y + margin;
            var maxY = Math.Max(minY, workAreaPhysical.Bottom - pillHeightPx - margin);

            if (pillY > maxY)
            {
                pillY = Math.Max(minY, releasePoint.Y - pillHeightPx - offsetY);
            }

            pillX = Math.Clamp(pillX, minX, maxX);
            pillY = Math.Clamp(pillY, minY, maxY);
        }

        return (pillX - shadowLeft, pillY - shadowTop);
    }

    public void ShowNearSelection(string selectedText, PhysicalPoint releasePoint)
    {
        _capturedText = selectedText;
        _anchorPoint = new Win32Interop.POINT { X = releasePoint.X, Y = releasePoint.Y };
        RefreshLocalization();

        var monitor = MonitorWorkArea.Near(_anchorPoint);
        var scale = monitor.Scale > 0 ? monitor.Scale : 1.0;

        Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        var widthDip = ActualWidth > 1 ? ActualWidth : (DesiredSize.Width > 1 ? DesiredSize.Width : 90);
        var heightDip = ActualHeight > 1 ? ActualHeight : (DesiredSize.Height > 1 ? DesiredSize.Height : 46);

        var (physX, physY) = ComputeClampedPhysicalOrigin(releasePoint, monitor.Bounds, scale, widthDip, heightDip);
        Left = physX / scale;
        Top = physY / scale;

        ShowActivated = false;
        if (!IsVisible)
        {
            Show();
        }

        if (_hwnd != 0)
        {
            var finalWidth = ActualWidth > 1 ? ActualWidth : widthDip;
            var finalHeight = ActualHeight > 1 ? ActualHeight : heightDip;
            var (finalX, finalY) = ComputeClampedPhysicalOrigin(releasePoint, monitor.Bounds, scale, finalWidth, finalHeight);
            Win32Interop.SetWindowPos(
                _hwnd,
                Win32Interop.HWND_TOPMOST,
                finalX,
                finalY,
                0,
                0,
                Win32Interop.SWP_NOSIZE | Win32Interop.SWP_NOACTIVATE);
            VisibleHwndChanged?.Invoke(_hwnd);
        }

        _autoHideTimer.Stop();
        _autoHideTimer.Interval = TimeSpan.FromSeconds(4.5);
        _autoHideTimer.Start();
    }

    public void HideFloat()
    {
        _autoHideTimer.Stop();
        _capturedText = string.Empty;
        if (IsVisible)
        {
            Hide();
        }

        VisibleHwndChanged?.Invoke(0);
    }

    private void OnTranslatePillClick(object sender, RoutedEventArgs e)
    {
        var text = _capturedText;
        var pt = _anchorPoint;
        HideFloat();
        if (!string.IsNullOrWhiteSpace(text))
        {
            TranslateRequested?.Invoke(text, pt);
        }
    }

    private void OnWindowMouseEnter(object sender, System.Windows.Input.MouseEventArgs e)
    {
        _autoHideTimer.Stop();
    }

    private void OnWindowMouseLeave(object sender, System.Windows.Input.MouseEventArgs e)
    {
        if (IsVisible)
        {
            _autoHideTimer.Interval = TimeSpan.FromSeconds(1.5);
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
