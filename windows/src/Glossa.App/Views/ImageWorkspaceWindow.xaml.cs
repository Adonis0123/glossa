using System.ComponentModel;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Shapes;
using Glossa.App.Imaging;
using Glossa.App.Services;
using Glossa.App.Interop;
using Glossa.App.Theming;
using Glossa.App.ViewModels;
using Glossa.Capture;
using Glossa.Core;
using Glossa.Core.Generated;
using Microsoft.Win32;

namespace Glossa.App.Views;

public partial class ImageWorkspaceWindow : Window
{
    private readonly ImageWorkspaceViewModel _vm;
    private readonly IAppClipboard _clipboard;
    private readonly Action<string, string, SpeechSide>? _speakCallback;
    private readonly Func<Task>? _pasteClipboardCallback;

    private OcrWordBox? _hoveredWord;
    private readonly HashSet<OcrWordBox> _selectedWords = [];
    private Point? _dragStart;
    private bool _isDraggingWords;

    public ImageWorkspaceViewModel ViewModel => _vm;

    public ImageWorkspaceWindow(
        ImageWorkspaceViewModel viewModel,
        IAppClipboard clipboard,
        Action<string, string, SpeechSide>? speakCallback = null,
        Func<Task>? pasteClipboardCallback = null)
    {
        InitializeComponent();
        _vm = viewModel;
        _clipboard = clipboard;
        _speakCallback = speakCallback;
        _pasteClipboardCallback = pasteClipboardCallback;
        DataContext = _vm;

        _vm.PropertyChanged += OnViewModelPropertyChanged;
        UpdateCanvasColumns();
        SourceInitialized += (_, _) =>
        {
            MonitorWorkArea.FitCenteredWindow(this);
            ThemeManager.Shared.ApplyWindowChrome(this);
        };
        Loaded += (_, _) =>
        {
            UpdateCanvasColumns();
            RedrawWordOverlay();
        };
        Closing += (_, _) => CommitPendingEdit();
        Closed += (_, _) =>
        {
            _vm.CancelActiveTranslation();
            _vm.PropertyChanged -= OnViewModelPropertyChanged;
        };
    }

    private void OnViewModelPropertyChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(ImageWorkspaceViewModel.OriginalBitmap))
        {
            _selectedWords.Clear();
            _hoveredWord = null;
            RedrawWordOverlay();
        }
        if (e.PropertyName is nameof(ImageWorkspaceViewModel.ViewMode) or nameof(ImageWorkspaceViewModel.Mode))
        {
            UpdateCanvasColumns();
            RedrawWordOverlay();
        }
    }

    private void OnViewportScrollChanged(object sender, ScrollChangedEventArgs e)
    {
        if (!_vm.IsSideBySideSelected || sender is not ScrollViewer source || source != e.OriginalSource)
        {
            return;
        }

        var other = source == OriginalViewport ? TranslatedViewport : OriginalViewport;
        if (e.HorizontalChange != 0 && Math.Abs(source.HorizontalOffset - other.HorizontalOffset) > 0.5)
        {
            other.ScrollToHorizontalOffset(source.HorizontalOffset);
        }

        if (e.VerticalChange != 0 && Math.Abs(source.VerticalOffset - other.VerticalOffset) > 0.5)
        {
            other.ScrollToVerticalOffset(source.VerticalOffset);
        }
    }

    private void UpdateCanvasColumns()
    {
        if (_vm.IsTranslatedOnlySelected)
        {
            LeftCanvasCol.Width = new GridLength(0);
            CanvasGapCol.Width = new GridLength(0);
            RightCanvasCol.Width = new GridLength(1, GridUnitType.Star);
        }
        else if (_vm.IsCaptureImageSelected)
        {
            LeftCanvasCol.Width = new GridLength(1, GridUnitType.Star);
            CanvasGapCol.Width = new GridLength(0);
            RightCanvasCol.Width = new GridLength(0);
        }
        else
        {
            LeftCanvasCol.Width = new GridLength(1, GridUnitType.Star);
            CanvasGapCol.Width = new GridLength(14);
            RightCanvasCol.Width = new GridLength(1, GridUnitType.Star);
        }
    }

    private (double ScaleX, double ScaleY) GetBitmapToStageScale()
    {
        var bmp = _vm.OriginalBitmap;
        var stageW = OriginalCanvasImage.ActualWidth > 1 ? OriginalCanvasImage.ActualWidth : bmp.Width;
        var stageH = OriginalCanvasImage.ActualHeight > 1 ? OriginalCanvasImage.ActualHeight : bmp.Height;
        return (stageW / Math.Max(1.0, bmp.PixelWidth), stageH / Math.Max(1.0, bmp.PixelHeight));
    }

    private void RedrawWordOverlay()
    {
        WordOverlayCanvas.Children.Clear();
        var (sx, sy) = GetBitmapToStageScale();
        var ringBrush = (Brush)FindResource("Brush.Ring");
        var selectedFill = new SolidColorBrush(ThemeManager.ToMediaColor(ThemeManager.Shared.CurrentVariants.Primary, 0x3A));

        foreach (var row in _vm.Paragraphs)
        {
            foreach (var w in row.Paragraph.Words)
            {
                var isSelected = _selectedWords.Contains(w);
                var isHovered = ReferenceEquals(_hoveredWord, w) || _hoveredWord == w;
                if (!isSelected && !isHovered)
                {
                    continue;
                }

                var rect = new Rectangle
                {
                    Width = Math.Max(4, (w.Width * sx) + 4),
                    Height = Math.Max(6, (w.Height * sy) + 4),
                    RadiusX = 3,
                    RadiusY = 3,
                    Stroke = ringBrush,
                    StrokeThickness = isSelected ? 1.6 : 1.2,
                    Fill = isSelected ? selectedFill : Brushes.Transparent,
                    IsHitTestVisible = false
                };
                Canvas.SetLeft(rect, (w.X * sx) - 2);
                Canvas.SetTop(rect, (w.Y * sy) - 2);
                WordOverlayCanvas.Children.Add(rect);
            }
        }
    }

    private OcrWordBox? HitTestWord(Point stagePoint)
    {
        var (sx, sy) = GetBitmapToStageScale();
        var px = stagePoint.X / Math.Max(0.01, sx);
        var py = stagePoint.Y / Math.Max(0.01, sy);

        foreach (var row in _vm.Paragraphs)
        {
            foreach (var w in row.Paragraph.Words)
            {
                if (px >= w.X - 3 && px <= w.X + w.Width + 3 &&
                    py >= w.Y - 3 && py <= w.Y + w.Height + 3)
                {
                    return w;
                }
            }
        }

        return null;
    }

    private void OnOriginalCanvasMouseMove(object sender, MouseEventArgs e)
    {
        var pos = e.GetPosition(InteractiveImageStage);
        if (_isDraggingWords && _dragStart is { } start)
        {
            var (sx, sy) = GetBitmapToStageScale();
            var rectPx = new Rect(
                new Point(start.X / sx, start.Y / sy),
                new Point(pos.X / sx, pos.Y / sy));

            _selectedWords.Clear();
            var orderedTokens = new List<string>();
            foreach (var row in _vm.Paragraphs)
            {
                foreach (var w in row.Paragraph.Words)
                {
                    var wordRect = new Rect(w.X, w.Y, Math.Max(1, w.Width), Math.Max(1, w.Height));
                    if (rectPx.IntersectsWith(wordRect))
                    {
                        _selectedWords.Add(w);
                        orderedTokens.Add(w.Text);
                    }
                }
            }

            _vm.SelectedText = string.Join(" ", orderedTokens);
            RedrawWordOverlay();
            return;
        }

        var hit = HitTestWord(pos);
        if (hit != _hoveredWord)
        {
            _hoveredWord = hit;
            RedrawWordOverlay();
        }
    }

    private void OnOriginalCanvasMouseDown(object sender, MouseButtonEventArgs e)
    {
        var pos = e.GetPosition(InteractiveImageStage);
        _dragStart = pos;
        _isDraggingWords = true;
        InteractiveImageStage.CaptureMouse();

        var hit = HitTestWord(pos);
        _selectedWords.Clear();
        if (hit is not null)
        {
            _selectedWords.Add(hit);
            _vm.SelectedText = hit.Text;
        }
        else
        {
            _vm.SelectedText = string.Empty;
        }

        RedrawWordOverlay();
    }

    private void OnOriginalCanvasMouseUp(object sender, MouseButtonEventArgs e)
    {
        _isDraggingWords = false;
        _dragStart = null;
        InteractiveImageStage.ReleaseMouseCapture();
    }

    private void OnTranscriptTextBoxSelectionChanged(object sender, RoutedEventArgs e)
    {
        if (sender is not TextBox { IsKeyboardFocused: true } tb) return;
        _selectedWords.Clear();
        _vm.SelectedText = tb.SelectedText;
    }

    private async void OnRetranslateParagraphClick(object sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: EditableParagraphRow row })
        {
            await _vm.UpdateSourceParagraphAndRetranslateAsync(row.Index, row.SourceText);
        }
    }

    internal void CommitPendingEdit() => CommitTranscriptEdit(FocusManager.GetFocusedElement(this));

    private void OnTranscriptLostFocus(object sender, RoutedEventArgs e) => CommitTranscriptEdit(sender);

    private void CommitTranscriptEdit(object? sender)
    {
        if (sender is not TextBox { DataContext: EditableParagraphRow row } editor || row.IsPending ||
            row.Index >= _vm.Paragraphs.Count || _vm.Paragraphs[row.Index] != row) return;

        if (editor.Name == "SourceEditor" && row.SourceText != editor.Text)
        {
            _vm.UpdateSourceParagraphLocally(row.Index, editor.Text);
        }
        else if (editor.Name == "TranslationEditor" && row.TranslatedText != editor.Text)
        {
            _vm.UpdateTranslatedParagraphLocally(row.Index, editor.Text);
        }
    }

    private async void OnTranslateSelectionOrAllClick(object sender, RoutedEventArgs e)
    {
        await _vm.TranslateActiveSelectionAsync();
    }

    private void OnCopySelectionOrAllClick(object sender, RoutedEventArgs e) => CopySelectionOrAll();

    private bool CopySelectionOrAll()
    {
        if (!_vm.CanCopyText) return false;
        var text = _vm.HasSelection
            ? _vm.SelectedText
            : (_vm.IsCaptureTextMode ? _vm.FullOriginalTranscript : _vm.FullTranslatedTranscript);

        _vm.IsTextCopied = !string.IsNullOrWhiteSpace(text) && _clipboard.TrySetText(text);
        _vm.ActionError = _vm.IsTextCopied ? null : UIStrings.Popover.CopyFailed;
        return _vm.IsTextCopied;
    }

    private async Task PasteClipboardImageCoreAsync()
    {
        if (!_vm.CanPaste) return;
        if (_pasteClipboardCallback is not null)
        {
            await _pasteClipboardCallback();
            return;
        }

        if (_clipboard.GetImage() is not { } clipImg)
        {
            _vm.ActionError = UIStrings.Image.ClipboardEmpty;
            return;
        }
        var fixture = SampleFixtures.CreatePracticeTicket();
        _vm.PasteClipboardDocument(clipImg, fixture.Paragraphs, fixture.StubTranslations);
    }

    private async void OnPasteClipboardImageClick(object sender, RoutedEventArgs e)
    {
        await PasteClipboardImageCoreAsync();
    }

    private void OnCopyTranslatedImageClick(object sender, RoutedEventArgs e)
    {
        CommitTranscriptEdit(Keyboard.FocusedElement);
        if (!_vm.CanExportImage || _vm.TranslatedBitmap is not { } img) return;
        _vm.IsImageCopied = _clipboard.TrySetImage(img);
        _vm.ActionError = _vm.IsImageCopied ? null : UIStrings.Popover.CopyFailed;
    }

    private void OnSavePngClick(object sender, RoutedEventArgs e)
    {
        CommitTranscriptEdit(Keyboard.FocusedElement);
        if (!_vm.CanExportImage) return;
        var dlg = new SaveFileDialog
        {
            FileName = UIStrings.Image.SaveFileName,
            DefaultExt = ".png",
            Filter = "PNG Image (*.png)|*.png"
        };
        if (dlg.ShowDialog(this) == true)
        {
            try
            {
                _vm.SaveTranslatedPngToFile(dlg.FileName);
                _vm.ActionError = null;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or NotSupportedException or
                                       System.Runtime.InteropServices.ExternalException)
            {
                _vm.ActionError = UIStrings.Image.SaveFailed;
            }
        }
    }

    private void OnReadOriginalAllClick(object sender, RoutedEventArgs e)
    {
        var text = _vm.FullOriginalTranscript;
        if (!string.IsNullOrWhiteSpace(text))
        {
            _speakCallback?.Invoke(text, TargetLanguageRule.Detect(text) ?? "en", SpeechSide.Original);
        }
    }

    private void OnReadTranslatedAllClick(object sender, RoutedEventArgs e)
    {
        var text = _vm.FullTranslatedTranscript;
        if (!string.IsNullOrWhiteSpace(text))
        {
            _speakCallback?.Invoke(text, TargetLanguageRule.Detect(text) ?? "zh-Hans", SpeechSide.Translation);
        }
    }

    private void OnSideBySideClick(object sender, RoutedEventArgs e) => _vm.ViewMode = ImageViewMode.SideBySide;
    private void OnTranslatedOnlyClick(object sender, RoutedEventArgs e) => _vm.ViewMode = ImageViewMode.TranslatedImage;
    private void OnTextComparisonClick(object sender, RoutedEventArgs e) => _vm.ViewMode = ImageViewMode.TextComparison;
    private void OnCaptureImageViewClick(object sender, RoutedEventArgs e) => _vm.ViewMode = ImageViewMode.CaptureImage;
    private void OnCaptureTextViewClick(object sender, RoutedEventArgs e) => _vm.ViewMode = ImageViewMode.CaptureTextView;
    private void OnZoomInClick(object sender, RoutedEventArgs e) => _vm.ZoomIn();
    private void OnZoomOutClick(object sender, RoutedEventArgs e) => _vm.ZoomOut();
    private void OnZoomResetClick(object sender, RoutedEventArgs e) => _vm.ResetZoom();

    private async void OnWindowPreviewKeyDown(object sender, KeyEventArgs e)
    {
        var mods = Keyboard.Modifiers;
        var inTextEditor = Keyboard.FocusedElement is TextBox;

        if (mods == ModifierKeys.Control)
        {
            if (e.Key is Key.D1 or Key.D2 or Key.D3 or Key.NumPad1 or Key.NumPad2 or Key.NumPad3)
                CommitTranscriptEdit(Keyboard.FocusedElement);
            switch (e.Key)
            {
                case Key.D1 or Key.NumPad1:
                    e.Handled = true;
                    _vm.SwitchShortcutSlot(1);
                    return;
                case Key.D2 or Key.NumPad2:
                    e.Handled = true;
                    _vm.SwitchShortcutSlot(2);
                    return;
                case Key.D3 or Key.NumPad3:
                    if (_vm.IsImageTranslateMode)
                    {
                        e.Handled = true;
                        _vm.SwitchShortcutSlot(3);
                    }

                    return;
                case Key.OemPlus or Key.Add:
                    e.Handled = true;
                    _vm.ZoomIn();
                    return;
                case Key.OemMinus or Key.Subtract:
                    e.Handled = true;
                    _vm.ZoomOut();
                    return;
                case Key.D0 or Key.NumPad0:
                    e.Handled = true;
                    _vm.ResetZoom();
                    return;
                case Key.S:
                    if (_vm.IsImageTranslateMode)
                    {
                        e.Handled = true;
                        OnSavePngClick(this, new RoutedEventArgs());
                    }

                    return;
                case Key.V:
                    if (!inTextEditor)
                    {
                        e.Handled = true;
                        await PasteClipboardImageCoreAsync();
                    }

                    return;
                case Key.C:
                    if (!inTextEditor)
                    {
                        e.Handled = true;
                        OnCopySelectionOrAllClick(this, new RoutedEventArgs());
                    }

                    return;
            }
        }
        else if (mods == (ModifierKeys.Control | ModifierKeys.Shift) && e.Key == Key.C)
        {
            if (_vm.IsImageTranslateMode)
            {
                e.Handled = true;
                OnCopyTranslatedImageClick(this, new RoutedEventArgs());
            }
        }
        else if (mods == ModifierKeys.None && e.Key == Key.F7 && !inTextEditor)
        {
            if (_vm.ReopenLastScreenshot())
            {
                e.Handled = true;
                RedrawWordOverlay();
            }
        }
        else if (mods == ModifierKeys.None && e.Key == Key.Enter && _vm.IsCaptureTextMode &&
                 !inTextEditor && Keyboard.FocusedElement is not System.Windows.Controls.Primitives.ButtonBase)
        {
            e.Handled = true;
            if (CopySelectionOrAll()) Close();
        }
        else if (mods == ModifierKeys.None && e.Key == Key.Escape && !inTextEditor)
        {
            e.Handled = true;
            if (_vm.HasSelection)
            {
                _selectedWords.Clear();
                _vm.SelectedText = string.Empty;
                RedrawWordOverlay();
            }
            else
            {
                Close();
            }
        }
    }
}
