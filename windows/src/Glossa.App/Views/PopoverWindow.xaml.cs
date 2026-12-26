using System.ComponentModel;
using System.Globalization;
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
using Glossa.Core.Generated;

namespace Glossa.App.Views;

public partial class PopoverWindow : Window
{
    private const double WorkAreaMargin = 8;

    private readonly PopoverViewModel _vm;
    private readonly IAppClipboard _clipboard;
    private readonly Action<string, string, SpeechSide>? _speakCallback;
    private readonly Action? _toggleSlowSpeechCallback;
    private readonly DispatcherTimer _offlineDraftDebounceTimer;
    private HwndSource? _hwndSource;
    private bool _isTransientLookup;
    private bool _isImeComposing;
    private bool _isHeaderPopupOpen;
    private bool _suppressSelectionNotification;
    private string? _lastSubmittedDraft;
    private (PhysicalPoint Cursor, MonitorWorkArea Monitor)? _lookupAnchor;

    public PopoverViewModel ViewModel => _vm;
    internal bool ReuseOnDismiss { get; init; }
    internal event Action<bool>? TransientLookupChanged;

    public PopoverWindow(
        PopoverViewModel viewModel,
        IAppClipboard clipboard,
        Action<string, string, SpeechSide>? speakCallback = null,
        Action? toggleSlowSpeechCallback = null)
    {
        InitializeComponent();
        _vm = viewModel;
        _clipboard = clipboard;
        _speakCallback = speakCallback;
        _toggleSlowSpeechCallback = toggleSlowSpeechCallback;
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
        Loaded += (_, _) =>
        {
            UpdateManualMinimumHeight();
            RefreshAdaptiveTextSizing();
        };
        Closed += OnWindowClosed;

        Width = _vm.WindowWidth;
        RefreshAdaptiveTextSizing();
        SyncSourceRichDocument();
        ApplyScaledFontSizingInPlace();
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
        RefreshAdaptiveTextSizing();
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

        if (e.PropertyName is nameof(PopoverViewModel.SourceFontSize) or nameof(PopoverViewModel.SourceLineHeight)
            or nameof(PopoverViewModel.DraftFontSize) or "")
        {
            ApplyScaledFontSizingInPlace();
        }

        if (e.PropertyName is nameof(PopoverViewModel.Phase) or nameof(PopoverViewModel.SourceText)
            or nameof(PopoverViewModel.DraftText) or nameof(PopoverViewModel.TranslationText)
            or nameof(PopoverViewModel.IsEditableMode) or nameof(PopoverViewModel.WindowWidth)
            or nameof(PopoverViewModel.HasFallbackNotice) or nameof(PopoverViewModel.HasOfflinePreview)
            or nameof(PopoverViewModel.HasCaptureNotice) or nameof(PopoverViewModel.HasPasteBackFailedNotice)
            or nameof(PopoverViewModel.HasCommandMeaning)
            or nameof(PopoverViewModel.HasUnchangedTermNotice) or "")
        {
            RefreshAdaptiveTextSizing();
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
        ApplyScaledFontSizingInPlace();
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
        _suppressSelectionNotification = true;
        try
        {
            var doc = new FlowDocument
            {
                PagePadding = new Thickness(0),
                FontFamily = (FontFamily)FindResource("Font.Sans"),
                FontSize = _vm.SourceFontSize,
                Foreground = (Brush)FindResource("Brush.Foreground")
            };

            var paragraph = new Paragraph { Margin = new Thickness(0), LineHeight = _vm.SourceLineHeight };
            var text = _vm.SourceText ?? string.Empty;
            Run? highlightedRun = null;

            if (_vm.FocusRange is { } r && r.Start >= 0 && r.Length > 0 && r.Start + r.Length <= text.Length)
            {
                if (r.Start > 0)
                {
                    AppendTextWithLineBreaks(paragraph, text[..r.Start]);
                }

                highlightedRun = new Run(text.Substring(r.Start, r.Length))
                {
                    Background = (Brush)FindResource("Brush.Selected"),
                    Foreground = (Brush)FindResource("Brush.AccentForeground"),
                    FontWeight = FontWeights.SemiBold
                };
                paragraph.Inlines.Add(highlightedRun);

                var after = r.Start + r.Length;
                if (after < text.Length)
                {
                    AppendTextWithLineBreaks(paragraph, text[after..]);
                }
            }
            else
            {
                AppendTextWithLineBreaks(paragraph, text);
            }

            doc.Blocks.Add(paragraph);
            SourceRichBox.Document = doc;

            if (highlightedRun is not null)
            {
                var targetRun = highlightedRun;
                Dispatcher.BeginInvoke(DispatcherPriority.Loaded, () =>
                {
                    try { targetRun.BringIntoView(); } catch { }
                });
            }
        }
        finally
        {
            _suppressSelectionNotification = false;
        }
    }

    private static void AppendTextWithLineBreaks(Paragraph paragraph, string segment)
    {
        if (string.IsNullOrEmpty(segment))
        {
            return;
        }

        var normalized = segment.Replace("\r\n", "\n", StringComparison.Ordinal).Replace('\r', '\n');
        var lines = normalized.Split('\n');
        for (var i = 0; i < lines.Length; i++)
        {
            if (i > 0)
            {
                paragraph.Inlines.Add(new LineBreak());
            }

            if (lines[i].Length > 0)
            {
                paragraph.Inlines.Add(new Run(lines[i]));
            }
        }
    }

    private void ApplyScaledFontSizingInPlace()
    {
        if (SourceRichBox.Document is { } doc)
        {
            doc.FontSize = _vm.SourceFontSize;
            foreach (var block in doc.Blocks)
            {
                if (block is Paragraph p)
                {
                    p.LineHeight = _vm.SourceLineHeight;
                }
            }
        }

        if (!_isImeComposing)
        {
            DraftInputBox.FontSize = _vm.DraftFontSize;
        }
    }

    private void RefreshAdaptiveTextSizing()
    {
        var paneHeight = EstimateAdaptivePaneHeight();
        _vm.UpdateAdaptiveScale(
            paneHeight,
            SizeToContent == SizeToContent.Manual,
            MeasureAdaptiveTextHeight);
        ApplyScaledFontSizingInPlace();
    }

    private double EstimateAdaptivePaneHeight()
    {
        if (SizeToContent == SizeToContent.Manual)
        {
            if (ContentPanes.ActualHeight > 60)
            {
                return Math.Max(0, ContentPanes.ActualHeight - 40);
            }

            if (ActualHeight > 120)
            {
                return Math.Max(0, ActualHeight - 130);
            }
        }

        if (_vm.IsTwoPaneLayout)
        {
            return (_vm.SourceText.Length > 200 || _vm.DraftText.Length > 200) ? 280.0 : 152.0;
        }

        return 0.0;
    }

    private double MeasureAdaptiveTextHeight(string text, double fontSizeDip, double lineHeightDip, double maxWidthDip)
    {
        var dpi = VisualTreeHelper.GetDpi(this);
        var pixelsPerDip = dpi.PixelsPerDip > 0 ? dpi.PixelsPerDip : 1.0;
        var family = TryFindResource("Font.Sans") as FontFamily ?? FontFamily;
        var typeface = new Typeface(family, FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
        var formatted = new FormattedText(
            text,
            CultureInfo.CurrentUICulture,
            FlowDirection.LeftToRight,
            typeface,
            Math.Max(1.0, fontSizeDip),
            Brushes.Black,
            pixelsPerDip)
        {
            MaxTextWidth = Math.Max(16.0, maxWidthDip),
            Trimming = TextTrimming.None
        };
        if (lineHeightDip > 0)
        {
            formatted.LineHeight = lineHeightDip;
        }

        return formatted.Height;
    }

    private void OnContentPanesSizeChanged(object sender, SizeChangedEventArgs e)
    {
        if (e.WidthChanged || (e.HeightChanged && SizeToContent == SizeToContent.Manual))
        {
            RefreshAdaptiveTextSizing();
        }
    }

    private void OnWindowSizeChanged(object sender, SizeChangedEventArgs e)
    {
        _vm.WindowWidth = e.NewSize.Width;
        if (e.WidthChanged) UpdateManualMinimumHeight();
        if (e.WidthChanged || (e.HeightChanged && SizeToContent == SizeToContent.Manual))
        {
            RefreshAdaptiveTextSizing();
        }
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
        if (pressedWindow is { } clicked && (clicked == Handle || IsHeaderPopupWindow(clicked)))
        {
            return;
        }

        if (IsAnyHeaderPopupOpen)
        {
            CloseHeaderPopups();
            if (pressedWindow is null)
            {
                return;
            }
        }

        if (_isTransientLookup && pressedWindow != Handle) CloseOrHide();
    }

    private void OnWindowDeactivated(object? sender, EventArgs e)
    {
        if (IsAnyHeaderPopupOpen) return;
        DismissTransientLookup();
    }

    private bool IsAnyHeaderPopupOpen =>
        _isHeaderPopupOpen || LanguageMenuPopup.IsOpen || TextSizeMenuPopup.IsOpen;

    private bool IsHeaderPopupWindow(nint hwnd)
    {
        if (hwnd == 0) return false;
        return MatchesPopupHwnd(LanguageMenuPopup, hwnd) || MatchesPopupHwnd(TextSizeMenuPopup, hwnd);
    }

    private static bool MatchesPopupHwnd(Popup popup, nint hwnd) =>
        popup.IsOpen &&
        popup.Child is Visual visual &&
        PresentationSource.FromVisual(visual) is HwndSource source &&
        source.Handle == hwnd;

    private void CloseHeaderPopups()
    {
        LanguageMenuPopup.IsOpen = false;
        TextSizeMenuPopup.IsOpen = false;
        _isHeaderPopupOpen = false;
    }

    private void OnWindowPreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape)
        {
            e.Handled = true;
            if (LanguageMenuPopup.IsOpen || TextSizeMenuPopup.IsOpen)
            {
                CloseHeaderPopups();
                return;
            }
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
        else if (!_isImeComposing && _vm.ShowTextSizeControls)
        {
            var mods = Keyboard.Modifiers;
            if ((mods == ModifierKeys.Control || mods == (ModifierKeys.Control | ModifierKeys.Shift)) &&
                e.Key is Key.OemPlus or Key.Add)
            {
                e.Handled = true;
                _vm.IncreaseTextSize();
            }
            else if (mods == ModifierKeys.Control && e.Key is Key.OemMinus or Key.Subtract)
            {
                e.Handled = true;
                _vm.DecreaseTextSize();
            }
            else if (mods == ModifierKeys.Control && e.Key is Key.D0 or Key.NumPad0)
            {
                e.Handled = true;
                _vm.ResetTextSize();
            }
            else if (e.Key == Key.L)
            {
                if (mods == ModifierKeys.Control)
                {
                    e.Handled = true;
                    if (!string.IsNullOrWhiteSpace(TranslationResultBox.SelectedText) &&
                        string.IsNullOrWhiteSpace(_vm.IsEditableMode ? DraftInputBox.SelectedText : SourceRichBox.Selection.Text))
                    {
                        OnReadTranslationClick(this, new RoutedEventArgs());
                    }
                    else
                    {
                        OnReadOriginalClick(this, new RoutedEventArgs());
                    }
                }
                else if (mods == (ModifierKeys.Control | ModifierKeys.Shift))
                {
                    e.Handled = true;
                    OnReadTranslationClick(this, new RoutedEventArgs());
                }
                else if (mods == (ModifierKeys.Control | ModifierKeys.Alt))
                {
                    e.Handled = true;
                    _toggleSlowSpeechCallback?.Invoke();
                }
            }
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

    private void OnDecreaseTextSizeClick(object sender, RoutedEventArgs e) => _vm.DecreaseTextSize();

    private void OnResetTextSizeClick(object sender, RoutedEventArgs e) => _vm.ResetTextSize();

    private void OnIncreaseTextSizeClick(object sender, RoutedEventArgs e) => _vm.IncreaseTextSize();

    private void OnCompactTextSizeButtonClick(object sender, RoutedEventArgs e) => BuildAndOpenTextSizeMenu();

    private void BuildAndOpenTextSizeMenu()
    {
        TextSizeMenuItemsPanel.Children.Clear();
        TextSizeMenuItemsPanel.Children.Add(new TextBlock
        {
            Text = _vm.TextSizeMenuHeader,
            FontSize = 11.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = (Brush)FindResource("Brush.MutedForeground"),
            Margin = new Thickness(10, 4, 10, 4)
        });

        var largerBtn = CreateLanguageMenuItem(_vm.LargerTextTooltip, isSelected: false, onClick: () =>
        {
            TextSizeMenuPopup.IsOpen = false;
            _vm.IncreaseTextSize();
        });
        largerBtn.IsEnabled = _vm.CanIncreaseTextSize;
        TextSizeMenuItemsPanel.Children.Add(largerBtn);

        var smallerBtn = CreateLanguageMenuItem(_vm.SmallerTextTooltip, isSelected: false, onClick: () =>
        {
            TextSizeMenuPopup.IsOpen = false;
            _vm.DecreaseTextSize();
        });
        smallerBtn.IsEnabled = _vm.CanDecreaseTextSize;
        TextSizeMenuItemsPanel.Children.Add(smallerBtn);

        TextSizeMenuItemsPanel.Children.Add(CreateMenuDivider());

        var resetBtn = CreateLanguageMenuItem(_vm.ResetTextSizeTooltip, isSelected: _vm.IsTextSizeAuto, onClick: () =>
        {
            TextSizeMenuPopup.IsOpen = false;
            _vm.ResetTextSize();
        });
        TextSizeMenuItemsPanel.Children.Add(resetBtn);

        TextSizeMenuPopup.PlacementTarget = CompactTextSizeButton;
        TextSizeMenuPopup.IsOpen = true;
    }

    private void OnCloseClick(object sender, RoutedEventArgs e) => CloseOrHide();

    private void OnWordLookupChipClick(object sender, RoutedEventArgs e) => _vm.ToggleWordLookup();

    private void OnEditOriginalClick(object sender, RoutedEventArgs e) => _vm.BeginEditOriginal();

    private void OnSubmitDraftClick(object sender, RoutedEventArgs e)
    {
        _offlineDraftDebounceTimer.Stop();
        _lastSubmittedDraft = _vm.DraftText.Trim();
        _vm.SubmitDraft();
    }

    public void UpdateSpeechSpeedLabel(bool slowShadowing)
    {
        SpeechSpeedButton.Content = slowShadowing ? "0.75×" : "1.0×";
        SpeechSpeedButton.ToolTip = slowShadowing
            ? $"{UIStrings.Popover.SlowSpeech} · Ctrl+Alt+L"
            : $"{UIStrings.Popover.NormalSpeech} · Ctrl+Alt+L";
    }

    private void OnToggleSpeechSpeedClick(object sender, RoutedEventArgs e) => _toggleSlowSpeechCallback?.Invoke();

    private void OnReadOriginalClick(object sender, RoutedEventArgs e)
    {
        var selected = _vm.IsEditableMode ? DraftInputBox.SelectedText : SourceRichBox.Selection.Text;
        var text = !string.IsNullOrWhiteSpace(selected)
            ? selected
            : (_vm.IsEditableMode ? _vm.DraftText : _vm.SourceText);
        if (!string.IsNullOrWhiteSpace(text))
        {
            _speakCallback?.Invoke(text, _vm.PickedSourceLanguage ?? TargetLanguageRule.Detect(text) ?? "en", SpeechSide.Original);
        }
    }

    private void OnReadTranslationClick(object sender, RoutedEventArgs e)
    {
        var selected = TranslationResultBox.SelectedText;
        var text = !string.IsNullOrWhiteSpace(selected) ? selected : _vm.TranslationText;
        if (!string.IsNullOrWhiteSpace(text) && (_vm.CanReadTranslation || !string.IsNullOrWhiteSpace(selected)))
        {
            _speakCallback?.Invoke(text, _vm.TargetLanguage, SpeechSide.Translation);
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
        var selected = !string.IsNullOrWhiteSpace(TranslationResultBox.SelectedText)
            ? TranslationResultBox.SelectedText
            : (!_vm.IsEditableMode ? SourceRichBox.Selection.Text : null);
        var textToCopy = !string.IsNullOrWhiteSpace(selected) ? selected : _vm.TranslationText;
        if (!string.IsNullOrEmpty(textToCopy))
        {
            _vm.IsTranslationCopied = _clipboard.TrySetText(textToCopy);
            CopyFailure.Visibility = _vm.IsTranslationCopied ? Visibility.Collapsed : Visibility.Visible;
        }
    }

    private void OnCopyCommandMeaningClick(object sender, RoutedEventArgs e)
    {
        if (!string.IsNullOrWhiteSpace(_vm.CommandMeaning))
        {
            _vm.IsCommandMeaningCopied = _clipboard.TrySetText(_vm.CommandMeaning);
            _vm.IsTranslationCopied = _vm.IsCommandMeaningCopied;
            CopyFailure.Visibility = _vm.IsCommandMeaningCopied ? Visibility.Collapsed : Visibility.Visible;
        }
    }

    private void OnSourceRichBoxSelectionChanged(object sender, RoutedEventArgs e)
    {
        if (_suppressSelectionNotification)
        {
            return;
        }

        _vm.SelectedSourcePhrase = SourceRichBox.Selection?.Text;
    }

    private void OnTranslationResultBoxSelectionChanged(object sender, RoutedEventArgs e)
    {
        _vm.SelectedTranslationPhrase = TranslationResultBox.SelectedText;
    }

    private void OnSourceLanguageButtonClick(object sender, RoutedEventArgs e)
    {
        BuildAndOpenLanguageMenu(isSourceMenu: true, SourceLanguageButton);
    }

    private void OnTargetLanguageButtonClick(object sender, RoutedEventArgs e)
    {
        BuildAndOpenLanguageMenu(isSourceMenu: false, TargetLanguageButton);
    }

    private void OnLanguagePopupOpened(object? sender, EventArgs e) => _isHeaderPopupOpen = true;

    private void OnLanguagePopupClosed(object? sender, EventArgs e)
    {
        Dispatcher.BeginInvoke(DispatcherPriority.Background, () =>
        {
            if (!LanguageMenuPopup.IsOpen && !TextSizeMenuPopup.IsOpen)
            {
                _isHeaderPopupOpen = false;
            }
        });
    }

    private void BuildAndOpenLanguageMenu(bool isSourceMenu, UIElement placementTarget)
    {
        LanguageMenuItemsPanel.Children.Clear();

        if (isSourceMenu)
        {
            var isAuto = _vm.PickedSourceLanguage is null;
            LanguageMenuItemsPanel.Children.Add(CreateLanguageMenuItem(
                UIStrings.Popover.AutoDetect,
                isSelected: isAuto,
                onClick: () => _vm.PickSourceLanguage(null)));
            LanguageMenuItemsPanel.Children.Add(CreateMenuDivider());

            foreach (var code in LanguageCatalog.All)
            {
                var selected = !isAuto && string.Equals(
                    TargetLanguageRule.NormalizeLanguageId(_vm.PickedSourceLanguage!),
                    TargetLanguageRule.NormalizeLanguageId(code),
                    StringComparison.OrdinalIgnoreCase);
                var captured = code;
                LanguageMenuItemsPanel.Children.Add(CreateLanguageMenuItem(
                    PopoverViewModel.FormatLanguageDisplayName(code),
                    isSelected: selected,
                    onClick: () => _vm.PickSourceLanguage(captured)));
            }
        }
        else
        {
            var recents = _vm.RecentTargets;
            var recentSet = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var recent in recents)
            {
                var norm = TargetLanguageRule.NormalizeLanguageId(recent);
                if (string.IsNullOrEmpty(norm) || !recentSet.Add(norm))
                {
                    continue;
                }

                var selected = string.Equals(
                    TargetLanguageRule.NormalizeLanguageId(_vm.TargetLanguage),
                    norm,
                    StringComparison.OrdinalIgnoreCase);
                var captured = norm;
                LanguageMenuItemsPanel.Children.Add(CreateLanguageMenuItem(
                    PopoverViewModel.FormatLanguageDisplayName(norm),
                    isSelected: selected,
                    onClick: () => _vm.PickTargetLanguage(captured)));
            }

            if (recentSet.Count > 0)
            {
                LanguageMenuItemsPanel.Children.Add(CreateMenuDivider());
            }

            foreach (var code in LanguageCatalog.All)
            {
                var norm = TargetLanguageRule.NormalizeLanguageId(code);
                if (recentSet.Contains(norm))
                {
                    continue;
                }

                var selected = string.Equals(
                    TargetLanguageRule.NormalizeLanguageId(_vm.TargetLanguage),
                    norm,
                    StringComparison.OrdinalIgnoreCase);
                var captured = norm;
                LanguageMenuItemsPanel.Children.Add(CreateLanguageMenuItem(
                    PopoverViewModel.FormatLanguageDisplayName(norm),
                    isSelected: selected,
                    onClick: () => _vm.PickTargetLanguage(captured)));
            }
        }

        LanguageMenuPopup.PlacementTarget = placementTarget;
        LanguageMenuPopup.IsOpen = true;
    }

    private Button CreateLanguageMenuItem(string label, bool isSelected, Action onClick)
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
                Foreground = (Brush)FindResource("Brush.AccentForeground")
            };
            Grid.SetColumn(check, 0);
            row.Children.Add(check);
        }

        var text = new TextBlock
        {
            Text = label,
            FontSize = 12.5,
            FontWeight = isSelected ? FontWeights.SemiBold : FontWeights.Normal,
            VerticalAlignment = VerticalAlignment.Center,
            Foreground = (Brush)FindResource(isSelected ? "Brush.AccentForeground" : "Brush.Foreground")
        };
        Grid.SetColumn(text, 1);
        row.Children.Add(text);

        var btn = new Button
        {
            Style = (Style)FindResource("ToolButtonStyle"),
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(6, 4, 10, 4),
            MinHeight = 28,
            Content = row,
            Background = isSelected ? (Brush)FindResource("Brush.Selected") : Brushes.Transparent
        };
        btn.Click += (_, _) =>
        {
            LanguageMenuPopup.IsOpen = false;
            onClick();
        };
        return btn;
    }

    private Border CreateMenuDivider() => new()
    {
        Height = 1,
        Margin = new Thickness(4, 3, 4, 3),
        Background = (Brush)FindResource("Brush.Border")
    };

    private void OnMakeDefaultEngineClick(object sender, RoutedEventArgs e) => _vm.MakeActiveEngineDefault();

    private void OnSwitchToOfflineClick(object sender, RoutedEventArgs e) => _vm.SwitchToOffline();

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

    internal void ShowAgain()
    {
        Show();
        if (_vm.IsEditableMode)
        {
            Activate();
            DraftInputBox.Focus();
        }
    }

    internal void DismissPopover() => CloseOrHide();

    private void CloseOrHide()
    {
        CloseHeaderPopups();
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
