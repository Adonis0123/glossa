using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using Glossa.App.Interop;
using Glossa.App.Services;
using Glossa.Capture;
using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.App.Views;

public enum WritingToastCopyKind
{
    None,
    Original,
    Translation,
}

public enum WritingToastKind
{
    Working,
    Replaced,
    Restored,
    Hint,
    Kept,
    Failed,
}

public sealed record WritingToastState(
    WritingToastKind Kind,
    string? Message = null,
    EngineKind ActiveEngine = EngineKind.OnDevice,
    IReadOnlyList<EngineKind>? ReadyEngines = null,
    WritingToastCopyKind CopyKind = WritingToastCopyKind.None,
    string? CopyText = null)
{
    public static readonly WritingToastState Working = new(WritingToastKind.Working);
    public static readonly WritingToastState Restored = new(WritingToastKind.Restored);

    public static WritingToastState Replaced(EngineKind activeEngine, IReadOnlyList<EngineKind> readyEngines) =>
        new(WritingToastKind.Replaced, ActiveEngine: activeEngine, ReadyEngines: readyEngines);

    public static WritingToastState Hint(string message) =>
        new(WritingToastKind.Hint, Message: message);

    public static WritingToastState Kept(string message, WritingToastCopyKind copyKind, string copyText) =>
        new(WritingToastKind.Kept, Message: message, CopyKind: copyKind, CopyText: copyText);

    public static WritingToastState Failed(string message) =>
        new(WritingToastKind.Failed, Message: message);

    public string Title => Kind switch
    {
        WritingToastKind.Working => UIStrings.Writing.Working,
        WritingToastKind.Replaced => UIStrings.Writing.Replaced,
        WritingToastKind.Restored => UIStrings.Writing.Restored,
        _ => Message ?? string.Empty,
    };
}

public partial class WritingToastWindow : Window
{
    private const int MarginLeftDip = 10;
    private const int MarginTopDip = 8;
    private const int MarginRightDip = 10;
    private const int MarginBottomDip = 12;
    private const int AnchorGapDip = 8;
    private const int WorkAreaMarginDip = 8;

    private readonly IAppClipboard _clipboard;
    private readonly DispatcherTimer _autoHideTimer;
    private nint _hwnd;
    private WritingToastState _state = WritingToastState.Working;
    private Action<EngineKind>? _onChooseEngine;
    private Action? _onOpenEngines;
    private bool _isCopied;
    private bool _isEngineMenuOpen;

    public WritingToastWindow(IAppClipboard clipboard)
    {
        InitializeComponent();
        _clipboard = clipboard ?? throw new ArgumentNullException(nameof(clipboard));

        _autoHideTimer = new DispatcherTimer
        {
            Interval = TimeSpan.FromSeconds(6),
        };
        _autoHideTimer.Tick += (_, _) => HideToast();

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

    public static (int PhysicalX, int PhysicalY) ComputePhysicalPlacement(
        PixelRect anchorPhysical,
        PixelRect workAreaPhysical,
        double dpiScale,
        double windowWidthDip,
        double windowHeightDip)
    {
        var scale = dpiScale > 0 ? dpiScale : 1.0;
        var pillWidthPx = (int)Math.Round(Math.Max(120.0, windowWidthDip - MarginLeftDip - MarginRightDip) * scale);
        var pillHeightPx = (int)Math.Round(Math.Max(32.0, windowHeightDip - MarginTopDip - MarginBottomDip) * scale);
        var gapPx = (int)Math.Round(AnchorGapDip * scale);
        var marginPx = (int)Math.Round(WorkAreaMarginDip * scale);
        var shadowLeftPx = (int)Math.Round(MarginLeftDip * scale);
        var shadowTopPx = (int)Math.Round(MarginTopDip * scale);

        int anchorMidX = anchorPhysical.X + Math.Max(1, anchorPhysical.Width) / 2;
        int pillX = anchorMidX - pillWidthPx / 2;
        int aboveY = anchorPhysical.Y - pillHeightPx - gapPx;
        int belowY = anchorPhysical.Bottom + gapPx;

        int pillY;
        if (workAreaPhysical.IsEmpty || aboveY >= workAreaPhysical.Y + marginPx)
        {
            pillY = aboveY;
        }
        else if (belowY + pillHeightPx <= workAreaPhysical.Bottom - marginPx)
        {
            pillY = belowY;
        }
        else
        {
            pillY = Math.Max(workAreaPhysical.Y + marginPx, aboveY);
        }

        if (!workAreaPhysical.IsEmpty)
        {
            int minX = workAreaPhysical.X + marginPx;
            int maxX = Math.Max(minX, workAreaPhysical.Right - pillWidthPx - marginPx);
            int minY = workAreaPhysical.Y + marginPx;
            int maxY = Math.Max(minY, workAreaPhysical.Bottom - pillHeightPx - marginPx);
            pillX = Math.Clamp(pillX, minX, maxX);
            pillY = Math.Clamp(pillY, minY, maxY);
        }

        return (pillX - shadowLeftPx, pillY - shadowTopPx);
    }

    internal void SetPreviewState(
        WritingToastState state,
        Action<EngineKind>? chooseEngine = null,
        Action? openEngines = null)
    {
        _autoHideTimer.Stop();
        ApplyState(state, chooseEngine, openEngines);
    }

    public void ShowState(
        WritingToastState state,
        PixelRect anchorPhysical,
        Action<EngineKind>? chooseEngine = null,
        Action? openEngines = null)
    {
        _autoHideTimer.Stop();
        EngineMenuPopup.IsOpen = false;
        ApplyState(state, chooseEngine, openEngines);

        var pt = new Win32Interop.POINT
        {
            X = anchorPhysical.X + Math.Max(1, anchorPhysical.Width) / 2,
            Y = anchorPhysical.Y + Math.Max(1, anchorPhysical.Height) / 2,
        };
        var monitor = MonitorWorkArea.Near(pt);
        var scale = monitor.Scale > 0 ? monitor.Scale : 1.0;

        Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        var widthDip = DesiredSize.Width > 1 ? DesiredSize.Width : 280;
        var heightDip = DesiredSize.Height > 1 ? DesiredSize.Height : 60;

        var (physX, physY) = ComputePhysicalPlacement(anchorPhysical, monitor.Bounds, scale, widthDip, heightDip);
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
            var (finalX, finalY) = ComputePhysicalPlacement(anchorPhysical, monitor.Bounds, scale, finalWidth, finalHeight);
            Win32Interop.SetWindowPos(
                _hwnd,
                Win32Interop.HWND_TOPMOST,
                finalX,
                finalY,
                0,
                0,
                Win32Interop.SWP_NOSIZE | Win32Interop.SWP_NOACTIVATE);
        }

        if (state.Kind != WritingToastKind.Working)
        {
            _autoHideTimer.Interval = TimeSpan.FromSeconds(6);
            _autoHideTimer.Start();
        }
    }

    public void HideToast()
    {
        _autoHideTimer.Stop();
        EngineMenuPopup.IsOpen = false;
        _isEngineMenuOpen = false;
        // WHY: The toast may hold the user's original or translated text; release it as soon as the window hides.
        _state = WritingToastState.Working;
        _onChooseEngine = null;
        _onOpenEngines = null;
        _isCopied = false;
        if (IsVisible)
        {
            Hide();
        }
    }

    private void ApplyState(
        WritingToastState state,
        Action<EngineKind>? chooseEngine,
        Action? openEngines)
    {
        _state = state;
        _onChooseEngine = chooseEngine;
        _onOpenEngines = openEngines;
        _isCopied = false;

        TitleText.Text = state.Title;
        DismissButton.ToolTip = UIStrings.Writing.Dismiss;
        System.Windows.Automation.AutomationProperties.SetName(DismissButton, UIStrings.Writing.Dismiss);

        WorkingSpinner.Visibility = Visibility.Collapsed;
        StatusGlyph.Visibility = Visibility.Collapsed;
        SecondaryHintText.Visibility = Visibility.Collapsed;
        EnginePickerButton.Visibility = Visibility.Collapsed;
        CopyActionButton.Visibility = Visibility.Collapsed;
        DismissButton.Visibility = state.Kind == WritingToastKind.Working ? Visibility.Collapsed : Visibility.Visible;
        CapsuleBorder.Padding = state.Kind == WritingToastKind.Working
            ? new Thickness(14, 0, 14, 0)
            : new Thickness(14, 0, 8, 0);

        ResetCopyButtonAppearance();

        switch (state.Kind)
        {
            case WritingToastKind.Working:
                WorkingSpinner.Visibility = Visibility.Visible;
                SecondaryHintText.Text = UIStrings.Writing.Escape;
                SecondaryHintText.Visibility = Visibility.Visible;
                break;

            case WritingToastKind.Replaced:
                StatusGlyph.Text = "\uE73E";
                StatusGlyph.SetResourceReference(TextBlock.ForegroundProperty, "Brush.Success");
                StatusGlyph.Visibility = Visibility.Visible;
                EnginePickerLabel.Text = UIStrings.Engines.Name(state.ActiveEngine.ToWireId());
                EnginePickerButton.ToolTip = UIStrings.Popover.Using(EnginePickerLabel.Text);
                EnginePickerButton.Visibility = Visibility.Visible;
                break;

            case WritingToastKind.Restored:
                StatusGlyph.Text = "\uE73E";
                StatusGlyph.SetResourceReference(TextBlock.ForegroundProperty, "Brush.Success");
                StatusGlyph.Visibility = Visibility.Visible;
                break;

            case WritingToastKind.Hint:
                StatusGlyph.Text = "\uE946";
                StatusGlyph.SetResourceReference(TextBlock.ForegroundProperty, "Brush.MutedForeground");
                StatusGlyph.Visibility = Visibility.Visible;
                break;

            case WritingToastKind.Kept:
                StatusGlyph.Text = "\uE7BA";
                StatusGlyph.SetResourceReference(TextBlock.ForegroundProperty, "Brush.WarningText");
                StatusGlyph.Visibility = Visibility.Visible;
                if (state.CopyKind != WritingToastCopyKind.None && !string.IsNullOrEmpty(state.CopyText))
                {
                    CopyActionButton.Content = state.CopyKind == WritingToastCopyKind.Original
                        ? UIStrings.Popover.CopyOriginal
                        : UIStrings.Popover.CopyTranslation;
                    CopyActionButton.Visibility = Visibility.Visible;
                }

                break;

            case WritingToastKind.Failed:
                StatusGlyph.Text = "\uE7BA";
                StatusGlyph.SetResourceReference(TextBlock.ForegroundProperty, "Brush.WarningText");
                StatusGlyph.Visibility = Visibility.Visible;
                break;
        }
    }

    private void ResetCopyButtonAppearance()
    {
        CopyActionButton.ClearValue(Button.ForegroundProperty);
        CopyActionButton.ClearValue(Button.BackgroundProperty);
        CopyActionButton.ClearValue(Button.BorderBrushProperty);
        CopyActionButton.ClearValue(Button.FontWeightProperty);
    }

    private void OnCopyActionClick(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrEmpty(_state.CopyText))
        {
            return;
        }

        if (_clipboard.TrySetText(_state.CopyText))
        {
            _isCopied = true;
            CopyActionButton.Content = $"✓ {UIStrings.Popover.Copied}";
            CopyActionButton.SetResourceReference(Button.ForegroundProperty, "Brush.SuccessText");
            CopyActionButton.SetResourceReference(Button.BackgroundProperty, "Brush.SuccessSoft");
            CopyActionButton.SetResourceReference(Button.BorderBrushProperty, "Brush.Success");
            CopyActionButton.FontWeight = FontWeights.SemiBold;
            _autoHideTimer.Stop();
            _autoHideTimer.Interval = TimeSpan.FromSeconds(2);
            _autoHideTimer.Start();
        }
    }

    private void OnEnginePickerClick(object sender, RoutedEventArgs e)
    {
        if (_state.Kind != WritingToastKind.Replaced)
        {
            return;
        }

        EngineMenuPanel.Children.Clear();
        var choices = _state.ReadyEngines is { Count: > 0 } ready
            ? ready
            : [_state.ActiveEngine];

        foreach (var kind in choices)
        {
            var isSelected = kind == _state.ActiveEngine;
            var captured = kind;
            EngineMenuPanel.Children.Add(CreateEngineMenuItem(
                UIStrings.Engines.Name(kind.ToWireId()),
                isSelected,
                () =>
                {
                    EngineMenuPopup.IsOpen = false;
                    if (captured != _state.ActiveEngine)
                    {
                        _onChooseEngine?.Invoke(captured);
                    }
                }));
        }

        if (_onOpenEngines is not null)
        {
            var divider = new Border { Height = 1, Margin = new Thickness(4, 3, 4, 3) };
            divider.SetResourceReference(Border.BackgroundProperty, "Brush.Border");
            EngineMenuPanel.Children.Add(divider);
            EngineMenuPanel.Children.Add(CreateEngineMenuItem(
                UIStrings.Errors.OpenEngineSettings,
                isSelected: false,
                () =>
                {
                    var openEngines = _onOpenEngines;
                    EngineMenuPopup.IsOpen = false;
                    HideToast();
                    openEngines?.Invoke();
                }));
        }

        EngineMenuPopup.PlacementTarget = EnginePickerButton;
        EngineMenuPopup.IsOpen = true;
    }

    private Button CreateEngineMenuItem(string label, bool isSelected, Action onClick)
    {
        var row = new Grid();
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(18) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        if (isSelected)
        {
            var check = new TextBlock
            {
                Text = "✓",
                FontSize = 12,
                FontWeight = FontWeights.SemiBold,
                VerticalAlignment = VerticalAlignment.Center,
            };
            check.SetResourceReference(TextBlock.ForegroundProperty, "Brush.AccentForeground");
            Grid.SetColumn(check, 0);
            row.Children.Add(check);
        }

        var text = new TextBlock
        {
            Text = label,
            FontSize = 12.5,
            FontWeight = isSelected ? FontWeights.SemiBold : FontWeights.Normal,
            VerticalAlignment = VerticalAlignment.Center,
        };
        text.SetResourceReference(TextBlock.ForegroundProperty, isSelected ? "Brush.AccentForeground" : "Brush.Foreground");
        Grid.SetColumn(text, 1);
        row.Children.Add(text);

        var btn = new Button
        {
            Style = (Style)FindResource("ToolButtonStyle"),
            Focusable = false,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(6, 4, 10, 4),
            MinHeight = 28,
            Content = row,
        };
        if (isSelected)
        {
            btn.SetResourceReference(Button.BackgroundProperty, "Brush.Selected");
        }
        else
        {
            btn.Background = Brushes.Transparent;
        }

        btn.Click += (_, _) => onClick();
        return btn;
    }

    private void OnEnginePopupOpened(object? sender, EventArgs e)
    {
        _isEngineMenuOpen = true;
        _autoHideTimer.Stop();
        // WHY: WPF Popup creates its own Win32 HWND; apply WS_EX_NOACTIVATE + MA_NOACTIVATE so picking an engine never steals focus from the target input field.
        if (EngineMenuPopup.Child is Visual visual &&
            PresentationSource.FromVisual(visual) is HwndSource popupSource &&
            popupSource.Handle != 0)
        {
            Win32Interop.ApplyNonActivatingStyle(popupSource.Handle, nonActivating: true);
            popupSource.RemoveHook(WndProc);
            popupSource.AddHook(WndProc);
        }
    }

    private void OnEnginePopupClosed(object? sender, EventArgs e)
    {
        _isEngineMenuOpen = false;
        if (IsVisible && _state.Kind != WritingToastKind.Working && !IsMouseOver)
        {
            _autoHideTimer.Interval = TimeSpan.FromSeconds(4);
            _autoHideTimer.Start();
        }
    }

    private void OnDismissClick(object sender, RoutedEventArgs e)
    {
        if (Application.Current is App { IsPreviewMode: true })
        {
            Close();
        }
        else
        {
            HideToast();
        }
    }

    private void OnWindowMouseEnter(object sender, System.Windows.Input.MouseEventArgs e)
    {
        _autoHideTimer.Stop();
    }

    private void OnWindowMouseLeave(object sender, System.Windows.Input.MouseEventArgs e)
    {
        if (IsVisible && _state.Kind != WritingToastKind.Working && !_isEngineMenuOpen)
        {
            _autoHideTimer.Interval = TimeSpan.FromSeconds(_isCopied ? 2 : 4);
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
