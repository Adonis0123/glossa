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

    public void ShowNearSelection(string selectedText, PhysicalPoint releasePoint)
    {
        _capturedText = selectedText;
        _anchorPoint = new Win32Interop.POINT { X = releasePoint.X, Y = releasePoint.Y };
        RefreshLocalization();

        var monitor = MonitorWorkArea.Near(_anchorPoint);
        var scale = monitor.Scale > 0 ? monitor.Scale : 1.0;

        Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        var widthDip = DesiredSize.Width > 1 ? DesiredSize.Width : 74;
        var heightDip = DesiredSize.Height > 1 ? DesiredSize.Height : 30;

        var leftDip = (releasePoint.X / scale) + OffsetXDip;
        var topDip = (releasePoint.Y / scale) + OffsetYDip;

        var minX = (monitor.Bounds.X / scale) + WorkAreaMarginDip;
        var maxX = Math.Max(minX, (monitor.Bounds.Right / scale) - widthDip - WorkAreaMarginDip);
        var minY = (monitor.Bounds.Y / scale) + WorkAreaMarginDip;
        var maxY = Math.Max(minY, (monitor.Bounds.Bottom / scale) - heightDip - WorkAreaMarginDip);

        if (topDip > maxY)
        {
            topDip = Math.Max(minY, (releasePoint.Y / scale) - heightDip - OffsetYDip);
        }

        Left = Math.Clamp(leftDip, minX, maxX);
        Top = Math.Clamp(topDip, minY, maxY);

        ShowActivated = false;
        if (!IsVisible)
        {
            Show();
        }

        if (_hwnd != 0)
        {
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
