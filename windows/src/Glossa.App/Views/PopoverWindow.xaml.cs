using System.ComponentModel;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using Glossa.App.Interop;
using Glossa.App.Services;
using Glossa.App.Theming;
using Glossa.App.ViewModels;
using Glossa.Capture;
using Glossa.Core;

namespace Glossa.App.Views;

public partial class PopoverWindow : Window
{
    private const double WorkAreaMargin = 8;

    private readonly PopoverViewModel _vm;
    private readonly IAppClipboard _clipboard;
    private readonly Action<string, string, SpeechSide>? _speakCallback;
    private readonly DispatcherTimer _offlineDraftDebounceTimer;
    private HwndSource? _hwndSource;
    private bool _isTransientLookup;
    private bool _isImeComposing;
    private string? _lastSubmittedDraft;
    private (PhysicalPoint Cursor, MonitorWorkArea Monitor)? _lookupAnchor;

    public PopoverViewModel ViewModel => _vm;
    internal bool ReuseOnDismiss { get; init; }
    internal event Action<bool>? TransientLookupChanged;

    public PopoverWindow(
        PopoverViewModel viewModel,
        IAppClipboard clipboard,
        Action<string, string, SpeechSide>? speakCallback = null)
    {
        InitializeComponent();
        _vm = viewModel;
        _clipboard = clipboard;
        _speakCallback = speakCallback;
        DataContext = _vm;

        _offlineDraftDebounceTimer = new DispatcherTimer(
            TimeSpan.FromMilliseconds(250),
            DispatcherPriority.Normal,
            OnOfflineDraftDebounceTick,
            Dispatcher);
        _offlineDraftDebounceTimer.Stop();

        TextCompositionManager.AddPreviewTextInputStartHandler(DraftInputBox, OnDraftImeStart);
        TextCompositionManager.AddPreviewTextInputUpdateHandler(DraftInputBox, OnDraftImeUpdate);
        TextCompositionManager.AddPreviewTextInputHandler(DraftInputBox, OnDraftImeComplete);

        _vm.PropertyChanged += OnViewModelPropertyChanged;
        _vm.StreamPieceAppended += OnStreamPieceAppended;
        _vm.StreamReset += OnStreamReset;
        _vm.FocusableModeChanged += OnFocusableModeChanged;
        ThemeManager.Shared.ThemeChanged += OnThemeChanged;

        SourceInitialized += OnWindowSourceInitialized;
        IsVisibleChanged += (_, _) => SyncTransientLookup();
        Loaded += (_, _) => UpdateManualMinimumHeight();
        Closed += OnWindowClosed;

        Width = _vm.WindowWidth;
        SyncSourceRichDocument();
        TranslationResultBox.Text = _vm.TranslationText;
    }

    public nint Handle => new WindowInteropHelper(this).Handle;

    private void OnWindowSourceInitialized(object? sender, EventArgs e)
    {
        var hwnd = Handle;
        _hwndSource = HwndSource.FromHwnd(hwnd);
        _hwndSource?.AddHook(WndProc);
        Win32Interop.ApplyNonActivatingStyle(hwnd, _vm.IsNonActivatingLookup);
        SyncTransientLookup();
    }

    internal nint ProcessWindowMessage(int msg, out bool handled)
    {
        if (msg == Win32Interop.WM_MOUSEACTIVATE && _vm.IsNonActivatingLookup)
        {
            handled = true;
            return Win32Interop.MA_NOACTIVATE;
        }

        handled = false;
        return Win32Interop.MA_ACTIVATE;
    }

    private nint WndProc(nint hwnd, int msg, nint wParam, nint lParam, ref bool handled)
    {
        if (msg == LookupMouseInput.WM_INPUT && _isTransientLookup &&
            LookupMouseInput.ReadPressTarget(lParam) is { } pressedWindow)
        {
            DismissTransientLookup(pressedWindow);
        }

        var result = ProcessWindowMessage(msg, out var msgHandled);
        if (msgHandled)
        {
            handled = true;
            return result;
        }

        return 0;
    }

    private void OnFocusableModeChanged(bool isFocusableInput)
    {
        var hwnd = Handle;
        if (hwnd != 0)
        {
            Win32Interop.ApplyNonActivatingStyle(hwnd, nonActivating: !isFocusableInput);
        }

        if (isFocusableInput && IsVisible)
        {
            ShowActivated = true;
            Activate();
            DraftInputBox.Focus();
            DraftInputBox.CaretIndex = DraftInputBox.Text.Length;
        }
        else
        {
            ShowActivated = false;
        }
    }

    public static (int PhysicalX, int PhysicalY) ComputeClampedPhysicalOrigin(
        PhysicalPoint cursor,
        PixelRect workAreaPhysical,
        double dpiScale,
        double logicalWidth,
        double logicalHeight)
    {
        var scale = dpiScale > 0 ? dpiScale : 1.0;
        var offsetX = (int)Math.Round(12.0 * scale);
        var offsetY = (int)Math.Round(16.0 * scale);
        var margin = (int)Math.Round(WorkAreaMargin * scale);
        var physWidth = (int)Math.Round(Math.Max(200.0, logicalWidth) * scale);
        var physHeight = (int)Math.Round(Math.Max(160.0, logicalHeight) * scale);

        var targetX = cursor.X + offsetX;
        var targetY = cursor.Y + offsetY;

        if (workAreaPhysical.IsEmpty)
        {
            return (Math.Max(20, targetX), Math.Max(20, targetY));
        }

        var minX = workAreaPhysical.X + margin;
        var maxX = Math.Max(minX, workAreaPhysical.Right - physWidth - margin);
        var minY = workAreaPhysical.Y + margin;
        var maxY = Math.Max(minY, workAreaPhysical.Bottom - physHeight - margin);

        return (
            Math.Clamp(targetX, minX, maxX),
            Math.Clamp(targetY, minY, maxY));
    }

    public static (int PhysicalX, int PhysicalY) ComputeClampedMovedPhysicalOrigin(
        PixelRect windowPhysical,
        PixelRect workAreaPhysical,
        double dpiScale)
    {
        if (workAreaPhysical.IsEmpty)
        {
            return (windowPhysical.X, windowPhysical.Y);
        }

        var scale = dpiScale > 0 ? dpiScale : 1.0;
        var margin = (int)Math.Round(WorkAreaMargin * scale);
        var minX = workAreaPhysical.X + margin;
        var maxX = Math.Max(minX, workAreaPhysical.Right - windowPhysical.Width - margin);
        var minY = workAreaPhysical.Y + margin;
        var maxY = Math.Max(minY, workAreaPhysical.Bottom - windowPhysical.Height - margin);

        return (
            Math.Clamp(windowPhysical.X, minX, maxX),
            Math.Clamp(windowPhysical.Y, minY, maxY));
    }

    private void FitToMonitor(MonitorWorkArea monitor)
    {
        MaxWidth = Math.Max(MinWidth, monitor.Bounds.Width / monitor.Scale - 2 * WorkAreaMargin);
        var height = monitor.Bounds.Height / monitor.Scale - 2 * WorkAreaMargin;
        MaxHeight = Math.Max(MinHeight, SizeToContent == SizeToContent.Height ? Math.Min(680, height) : height);
    }

    public void ShowNearCursor(Win32Interop.POINT? cursorOverride = null)
    {
        ShowActivated = !_vm.IsNonActivatingLookup;

        if (cursorOverride is not { } pt) Win32Interop.GetCursorPos(out pt);
        var monitor = MonitorWorkArea.Near(pt);
        var cursor = new PhysicalPoint(pt.X, pt.Y);
        _lookupAnchor = (cursor, monitor);
        FitToMonitor(monitor);
        if (_vm.IsNonActivatingLookup && SizeToContent == SizeToContent.Height)
        {
            _vm.WindowWidth = Math.Min(MaxWidth, _vm.SourceText.Length > 200 ? 760 : 432);
        }
        Width = _vm.WindowWidth;
        var (x, y) = ComputeClampedPhysicalOrigin(cursor, monitor.Bounds, monitor.Scale, Width, ActualHeight);
        Left = x / monitor.Scale;
        Top = y / monitor.Scale;
        Show();
        PositionAtAnchor(RenderSize);

        if (_vm.IsEditableMode)
        {
            Activate();
            DraftInputBox.Focus();
        }
    }

    private void OnViewModelPropertyChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(PopoverViewModel.IsPinned) or nameof(PopoverViewModel.IsEditableMode))
        {
            if (e.PropertyName == nameof(PopoverViewModel.IsEditableMode) && _vm.IsEditableMode)
            {
                _offlineDraftDebounceTimer.Stop();
                _lastSubmittedDraft = _vm.DraftText.Trim();
            }
            SyncTransientLookup();
        }

        if (e.PropertyName is nameof(PopoverViewModel.SourceText) or nameof(PopoverViewModel.FocusRange) or "")
        {
            SyncSourceRichDocument();
        }

        if ((e.PropertyName is nameof(PopoverViewModel.WindowWidth) or "") &&
            Math.Abs(Width - _vm.WindowWidth) > 0.5)
        {
            Width = _vm.WindowWidth;
        }

        if (e.PropertyName == nameof(PopoverViewModel.DraftText))
        {
            if (_lastSubmittedDraft != _vm.DraftText.Trim()) _lastSubmittedDraft = null;
            ScheduleOfflineDraftAutoTranslate();
        }
    }

    private void OnDraftImeStart(object sender, TextCompositionEventArgs e)
    {
        _isImeComposing = true;
        _offlineDraftDebounceTimer.Stop();
    }

    private void OnDraftImeUpdate(object sender, TextCompositionEventArgs e)
    {
        _isImeComposing = true;
        _offlineDraftDebounceTimer.Stop();
    }

    private void OnDraftImeComplete(object sender, TextCompositionEventArgs e)
    {
        _isImeComposing = false;
        ScheduleOfflineDraftAutoTranslate();
    }

    private void ScheduleOfflineDraftAutoTranslate()
    {
        _offlineDraftDebounceTimer.Stop();
        if (!_vm.CanAutoTranslateOfflineDraft ||
            _isImeComposing ||
            !IsVisible)
        {
            return;
        }

        var draft = _vm.DraftText;
        if (string.IsNullOrWhiteSpace(draft))
        {
            _lastSubmittedDraft = null;
            return;
        }

        if (Encoding.UTF8.GetByteCount(draft) <= 4096)
        {
            _offlineDraftDebounceTimer.Start();
        }
    }

    private void OnOfflineDraftDebounceTick(object? sender, EventArgs e)
    {
        _offlineDraftDebounceTimer.Stop();
        if (!_vm.CanAutoTranslateOfflineDraft ||
            _isImeComposing ||
            !_vm.CanSubmitDraft)
        {
            return;
        }

        var trimmed = _vm.DraftText.Trim();
        if (Encoding.UTF8.GetByteCount(trimmed) > 4096 ||
            string.Equals(trimmed, _lastSubmittedDraft, StringComparison.Ordinal) ||
            (string.Equals(trimmed, _vm.SourceText.Trim(), StringComparison.Ordinal) &&
             _vm.Phase is PopoverPhase.Result or PopoverPhase.FallbackResult))
        {
            return;
        }

        _lastSubmittedDraft = trimmed;
        _vm.SubmitOfflineDraftAutomatically();
    }

    private void OnThemeChanged(object? sender, EventArgs e)
    {
        SyncSourceRichDocument();
    }

    // WHY: Replacing the whole result during streaming would reset selection and scroll position.
    private void OnStreamPieceAppended(string piece)
    {
        var selStart = TranslationResultBox.SelectionStart;
        var selLength = TranslationResultBox.SelectionLength;
        TranslationResultBox.AppendText(piece);
        if (selLength > 0)
        {
            TranslationResultBox.Select(selStart, selLength);
        }
    }

    private void OnStreamReset()
    {
        CopyFailure.Visibility = Visibility.Collapsed;
        TranslationResultBox.Text = _vm.TranslationText;
    }

    private void SyncSourceRichDocument()
    {
        var doc = new FlowDocument
        {
            PagePadding = new Thickness(0),
            FontFamily = (FontFamily)FindResource("Font.Sans"),
            FontSize = 14,
            Foreground = (Brush)FindResource("Brush.Foreground")
        };

        var paragraph = new Paragraph { Margin = new Thickness(0), LineHeight = 21 };
        var text = _vm.SourceText ?? string.Empty;
        if (_vm.FocusRange is { } r && r.Start >= 0 && r.Length > 0 && r.Start + r.Length <= text.Length)
        {
            if (r.Start > 0)
            {
                paragraph.Inlines.Add(new Run(text[..r.Start]));
            }

            var highlightedRun = new Run(text.Substring(r.Start, r.Length))
            {
                Background = (Brush)FindResource("Brush.Selected"),
                Foreground = (Brush)FindResource("Brush.AccentForeground"),
                FontWeight = FontWeights.SemiBold
            };
            paragraph.Inlines.Add(highlightedRun);

            var after = r.Start + r.Length;
            if (after < text.Length)
            {
                paragraph.Inlines.Add(new Run(text[after..]));
            }
        }
        else
        {
            paragraph.Inlines.Add(new Run(text));
        }

        doc.Blocks.Add(paragraph);
        SourceRichBox.Document = doc;
    }

    private void OnWindowSizeChanged(object sender, SizeChangedEventArgs e)
    {
        _vm.WindowWidth = e.NewSize.Width;
        if (e.WidthChanged) UpdateManualMinimumHeight();
        if (IsVisible)
        {
            if (_lookupAnchor is not null) PositionAtAnchor(e.NewSize);
            else ClampCurrentWindowToMonitorWorkArea();
        }
    }

    private void OnStatusMessagesSizeChanged(object sender, SizeChangedEventArgs e)
    {
        if (e.HeightChanged) UpdateManualMinimumHeight();
    }

    private void UpdateManualMinimumHeight()
    {
        if (!IsLoaded || SizeToContent != SizeToContent.Manual) return;

        // WHY: Stacked panes share the height equally when both scroll. Notices must not displace the last line.
        var notices = StatusMessages.ActualHeight;
        var minimum = _vm.IsTwoPaneLayout
            ? Math.Max(240, 180 + notices)
            : Math.Max(304, 240 + 2 * notices);
        MinHeight = Math.Min(minimum, MaxHeight);
    }

    private void PositionAtAnchor(Size size)
    {
        // WHY: The result can grow after Show(). Follow the lookup monitor until the user moves the window.
        if (_lookupAnchor is not { } anchor || size.Width <= 0 || size.Height <= 0) return;
        var (x, y) = ComputeClampedPhysicalOrigin(anchor.Cursor, anchor.Monitor.Bounds,
            anchor.Monitor.Scale, size.Width, size.Height);
        Win32Interop.SetWindowPos(Handle, 0, x, y, 0, 0,
            Win32Interop.SWP_NOSIZE | Win32Interop.SWP_NOZORDER | Win32Interop.SWP_NOACTIVATE);
    }

    private void OnResizeGripDragStarted(object sender, DragStartedEventArgs e)
    {
        _lookupAnchor = null;
        SizeToContent = SizeToContent.Manual;
        Win32Interop.GetCursorPos(out var point);
        FitToMonitor(MonitorWorkArea.Near(point));
        UpdateManualMinimumHeight();
    }

    private void OnResizeGripDragDelta(object sender, DragDeltaEventArgs e)
    {
        Width = Math.Clamp(ActualWidth + e.HorizontalChange, MinWidth, MaxWidth);
        Height = Math.Clamp(ActualHeight + e.VerticalChange, MinHeight, MaxHeight);
        _vm.WindowWidth = Width;
    }

    private void OnDragAreaMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ButtonState == MouseButtonState.Pressed)
        {
            try
            {
                _lookupAnchor = null;
                DragMove();
                ClampCurrentWindowToMonitorWorkArea();
            }
            catch (InvalidOperationException)
            {
            }
        }
    }

    private void ClampCurrentWindowToMonitorWorkArea()
    {
        var hwnd = Handle;
        if (hwnd == 0 || !Win32Interop.GetWindowRect(hwnd, out var rect) || rect.Width <= 0 || rect.Height <= 0)
        {
            return;
        }

        var monitor = MonitorWorkArea.ForWindow(hwnd);
        FitToMonitor(monitor);
        var windowPhysical = new PixelRect(rect.Left, rect.Top, rect.Width, rect.Height);
        var (clampedX, clampedY) = ComputeClampedMovedPhysicalOrigin(windowPhysical, monitor.Bounds, monitor.Scale);
        if (clampedX != rect.Left || clampedY != rect.Top)
        {
            Win32Interop.SetWindowPos(hwnd, 0, clampedX, clampedY, 0, 0,
                Win32Interop.SWP_NOSIZE | Win32Interop.SWP_NOZORDER | Win32Interop.SWP_NOACTIVATE);
        }
    }

    private void SyncTransientLookup()
    {
        bool transient = _hwndSource is not null && IsVisible && _vm.IsNonActivatingLookup && !_vm.IsPinned &&
            Application.Current is not App { IsPreviewMode: true };
        if (_isTransientLookup == transient) return;

        _isTransientLookup = transient;
        LookupMouseInput.SetTarget(transient ? Handle : 0);
        TransientLookupChanged?.Invoke(transient);
    }

    internal void DismissTransientLookup(nint? pressedWindow = null)
    {
        if (_isTransientLookup && pressedWindow != Handle) CloseOrHide();
    }

    private void OnWindowDeactivated(object? sender, EventArgs e) => DismissTransientLookup();

    private void OnWindowPreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape)
        {
            e.Handled = true;
            if (_vm.IsEditableMode && !string.IsNullOrWhiteSpace(_vm.SourceText))
            {
                _vm.CancelEditOriginal();
            }
            else
            {
                CloseOrHide();
            }
        }
        else if (e.Key == Key.W && Keyboard.Modifiers == ModifierKeys.Control)
        {
            e.Handled = true;
            CloseOrHide();
        }
    }

    private void OnDraftInputPreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter && Keyboard.Modifiers == ModifierKeys.None)
        {
            e.Handled = true;
            _offlineDraftDebounceTimer.Stop();
            _lastSubmittedDraft = _vm.DraftText.Trim();
            _vm.SubmitDraft();
        }
    }

    private void OnSwapLanguagesClick(object sender, RoutedEventArgs e) => _vm.SwapLanguages();

    private void OnCloseClick(object sender, RoutedEventArgs e) => CloseOrHide();

    private void OnWordLookupChipClick(object sender, RoutedEventArgs e) => _vm.ToggleWordLookup();

    private void OnEditOriginalClick(object sender, RoutedEventArgs e) => _vm.BeginEditOriginal();

    private void OnSubmitDraftClick(object sender, RoutedEventArgs e)
    {
        _offlineDraftDebounceTimer.Stop();
        _lastSubmittedDraft = _vm.DraftText.Trim();
        _vm.SubmitDraft();
    }

    private void OnReadOriginalClick(object sender, RoutedEventArgs e)
    {
        var text = _vm.IsEditableMode ? _vm.DraftText : _vm.SourceText;
        if (!string.IsNullOrWhiteSpace(text))
        {
            _speakCallback?.Invoke(text, _vm.PickedSourceLanguage ?? TargetLanguageRule.Detect(text) ?? "en", SpeechSide.Original);
        }
    }

    private void OnReadTranslationClick(object sender, RoutedEventArgs e)
    {
        if (_vm.CanReadTranslation)
        {
            _speakCallback?.Invoke(_vm.TranslationText, _vm.TargetLanguage, SpeechSide.Translation);
        }
    }

    private void OnCopyOriginalClick(object sender, RoutedEventArgs e)
    {
        var selected = _vm.IsEditableMode
            ? DraftInputBox.SelectedText
            : SourceRichBox.Selection.Text;
        var textToCopy = !string.IsNullOrWhiteSpace(selected)
            ? selected
            : (_vm.IsEditableMode ? _vm.DraftText : _vm.SourceText);

        if (!string.IsNullOrEmpty(textToCopy))
        {
            _vm.IsOriginalCopied = _clipboard.TrySetText(textToCopy);
            CopyFailure.Visibility = _vm.IsOriginalCopied ? Visibility.Collapsed : Visibility.Visible;
        }
    }

    private void OnCopyTranslationClick(object sender, RoutedEventArgs e)
    {
        var selected = TranslationResultBox.SelectedText;
        var textToCopy = !string.IsNullOrWhiteSpace(selected) ? selected : _vm.TranslationText;
        if (!string.IsNullOrEmpty(textToCopy))
        {
            _vm.IsTranslationCopied = _clipboard.TrySetText(textToCopy);
            CopyFailure.Visibility = _vm.IsTranslationCopied ? Visibility.Collapsed : Visibility.Visible;
        }
    }

    private void OnEngineChipClick(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement { Tag: EngineKind kind })
        {
            _vm.SwitchEngine(kind);
        }
    }

    private void OnCaptureNoticeClick(object sender, RoutedEventArgs e) => _vm.RequestScreenCapture();

    private void OnDismissCaptureNoticeClick(object sender, RoutedEventArgs e) => _vm.DismissCaptureNotice();

    private void OnErrorPrimaryActionClick(object sender, RoutedEventArgs e) => _vm.TriggerErrorAction();

    private void OnRetranslateClick(object sender, RoutedEventArgs e) => _vm.Retranslate();

    private void OnRetryClick(object sender, RoutedEventArgs e) => _vm.Retry();

    private void CloseOrHide()
    {
        if (ReuseOnDismiss) Hide();
        else Close();
    }

    private void OnWindowClosed(object? sender, EventArgs e)
    {
        _offlineDraftDebounceTimer.Stop();
        TextCompositionManager.RemovePreviewTextInputStartHandler(DraftInputBox, OnDraftImeStart);
        TextCompositionManager.RemovePreviewTextInputUpdateHandler(DraftInputBox, OnDraftImeUpdate);
        TextCompositionManager.RemovePreviewTextInputHandler(DraftInputBox, OnDraftImeComplete);
        _vm.PropertyChanged -= OnViewModelPropertyChanged;
        _vm.StreamPieceAppended -= OnStreamPieceAppended;
        _vm.StreamReset -= OnStreamReset;
        _vm.FocusableModeChanged -= OnFocusableModeChanged;
        ThemeManager.Shared.ThemeChanged -= OnThemeChanged;
        _hwndSource?.RemoveHook(WndProc);
        _hwndSource = null;
        SyncTransientLookup();
    }
}
