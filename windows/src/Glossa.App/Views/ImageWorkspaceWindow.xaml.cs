using System.ComponentModel;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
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
    private readonly Func<string?, Task>? _openImageCallback;
    private readonly Action? _reopenLastScreenshotCallback;

    private OcrWordBox? _hoveredWord;
    private readonly HashSet<OcrWordBox> _selectedWords = [];
    private Point? _dragStart;
    private bool _isDraggingWords;
    private Window? _activeConfirmDialog;

    public ImageWorkspaceViewModel ViewModel => _vm;

    internal bool HasOpenDraftOrEdits => HasUncommittedTranscriptEdit() || _vm.HasManualEdits;

    public ImageWorkspaceWindow(
        ImageWorkspaceViewModel viewModel,
        IAppClipboard clipboard,
        Action<string, string, SpeechSide>? speakCallback = null,
        Func<Task>? pasteClipboardCallback = null,
        Func<string?, Task>? openImageCallback = null,
        Action? reopenLastScreenshotCallback = null)
    {
        InitializeComponent();
        _vm = viewModel;
        _clipboard = clipboard;
        _speakCallback = speakCallback;
        _pasteClipboardCallback = pasteClipboardCallback;
        _openImageCallback = openImageCallback;
        _reopenLastScreenshotCallback = reopenLastScreenshotCallback;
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
            DismissActiveConfirmDialog();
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

    private void DismissActiveConfirmDialog()
    {
        if (_activeConfirmDialog is { IsLoaded: true } dlg)
        {
            try { dlg.DialogResult = false; }
            catch (InvalidOperationException) { dlg.Close(); }
        }
    }

    private RetranslateConfirmationChoice ConfirmReplaceEdits(bool canKeepEdits) =>
        RetranslateConfirmDialog.Show(this, canKeepEdits, dlg => _activeConfirmDialog = dlg);

    private async void OnRetranslateParagraphClick(object sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: EditableParagraphRow row })
        {
            await RetranslateRowWithConfirmationAsync(row);
        }
    }

    private async void OnRetranslateTranslationParagraphClick(object sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: EditableParagraphRow row })
        {
            await RetranslateRowWithConfirmationAsync(row);
        }
    }

    internal async Task RetranslateRowWithConfirmationAsync(
        EditableParagraphRow row,
        Func<bool, RetranslateConfirmationChoice>? confirm = null)
    {
        CommitPendingEdit();
        if (!_vm.CanRetranslateAnyParagraph || row.IsPending || string.IsNullOrWhiteSpace(row.SourceText))
        {
            return;
        }

        var version = _vm.DocumentVersion;
        var mode = _vm.Mode;
        var replaceEdited = false;
        if (row.IsTranslationEdited)
        {
            var choice = (confirm ?? ConfirmReplaceEdits)(false);
            if (choice != RetranslateConfirmationChoice.ReplaceAndRetranslate)
            {
                return;
            }
            replaceEdited = true;
        }

        if (!_vm.CanRetranslateAnyParagraph || _vm.DocumentVersion != version || _vm.Mode != mode ||
            row.Index < 0 || row.Index >= _vm.Paragraphs.Count || !ReferenceEquals(_vm.Paragraphs[row.Index], row))
        {
            return;
        }

        await _vm.RetranslateParagraphAsync(row.Index, replaceEditedTranslation: replaceEdited);
    }

    private void OnMakeDefaultEngineClick(object sender, RoutedEventArgs e)
    {
        WorkspaceMenuPopup.IsOpen = false;
        _vm.MakeActiveEngineDefault();
    }

    private void OnEngineMenuButtonClick(object sender, RoutedEventArgs e)
    {
        if (!_vm.CanSwitchEngineOrModel)
        {
            return;
        }

        WorkspaceMenuItemsPanel.Children.Clear();
        foreach (var item in _vm.EngineChoices)
        {
            var badge = item.IsDefault
                ? _vm.DefaultBadgeLabel
                : (!item.IsConfigured ? _vm.NeedsSetupLabel : null);
            var captured = item;
            WorkspaceMenuItemsPanel.Children.Add(CreateWorkspaceMenuItem(
                item.Label,
                badge,
                isSelected: item.IsSelected,
                isMuted: !item.IsConfigured && !item.IsSelected,
                onClick: () => _ = SwitchEngineWithConfirmationAsync(captured.Kind)));
        }

        WorkspaceMenuItemsPanel.Children.Add(CreateMenuDivider());
        WorkspaceMenuItemsPanel.Children.Add(CreateWorkspaceMenuItem(
            _vm.EngineSettingsLabel,
            badge: null,
            isSelected: false,
            isMuted: false,
            onClick: () => _vm.RequestOpenEngineSettings(_vm.ActiveEngine)));

        WorkspaceMenuPopup.PlacementTarget = EngineMenuButton;
        WorkspaceMenuPopup.IsOpen = true;
    }

    private void OnModelMenuButtonClick(object sender, RoutedEventArgs e)
    {
        if (!_vm.CanSwitchEngineOrModel || !_vm.HasModelChoices)
        {
            return;
        }

        WorkspaceMenuItemsPanel.Children.Clear();
        foreach (var choice in _vm.ModelChoices)
        {
            var captured = choice;
            WorkspaceMenuItemsPanel.Children.Add(CreateWorkspaceMenuItem(
                choice.DisplayLabel,
                badge: choice.IsDefaultSaved && !choice.IsSelected ? _vm.DefaultBadgeLabel : null,
                isSelected: choice.IsSelected,
                isMuted: false,
                onClick: () => _ = SwitchModelWithConfirmationAsync(captured.Value)));
        }

        if (_vm.ModelChoices.Count > 0)
        {
            WorkspaceMenuItemsPanel.Children.Add(CreateMenuDivider());
        }

        WorkspaceMenuItemsPanel.Children.Add(CreateWorkspaceMenuItem(
            _vm.MoreModelsLabel,
            badge: null,
            isSelected: false,
            isMuted: false,
            onClick: () => _vm.RequestOpenEngineSettings(_vm.ActiveEngine)));

        WorkspaceMenuPopup.PlacementTarget = ModelMenuButton;
        WorkspaceMenuPopup.IsOpen = true;
    }

    private async void OnVisionAssistToggleClick(object sender, RoutedEventArgs e)
    {
        var desired = !_vm.UseVisionAssist;
        CommitPendingEdit();
        if (!_vm.CanSwitchEngineOrModel)
        {
            VisionAssistToggle.SetCurrentValue(ToggleButton.IsCheckedProperty, _vm.UseVisionAssist);
            return;
        }

        var version = _vm.DocumentVersion;
        var mode = _vm.Mode;
        var replaceEdited = false;
        if (_vm.IsImageTranslateMode && _vm.SupportsVisionForCurrentSelection && _vm.HasEditedTranslations)
        {
            var choice = ConfirmReplaceEdits(canKeepEdits: _vm.HasUneditedTranslations);
            if (choice == RetranslateConfirmationChoice.Cancel ||
                _vm.DocumentVersion != version || _vm.Mode != mode)
            {
                VisionAssistToggle.SetCurrentValue(ToggleButton.IsCheckedProperty, _vm.UseVisionAssist);
                return;
            }
            replaceEdited = choice == RetranslateConfirmationChoice.ReplaceAndRetranslate;
        }

        await _vm.ToggleVisionAssistAsync(desired, replaceEditedTranslations: replaceEdited);
        VisionAssistToggle.SetCurrentValue(ToggleButton.IsCheckedProperty, _vm.UseVisionAssist);
    }

    private async Task SwitchEngineWithConfirmationAsync(EngineKind kind)
    {
        CommitPendingEdit();
        if (!_vm.CanSwitchEngineOrModel)
        {
            return;
        }

        if (_vm.ConfiguredEngines is not null && !_vm.ConfiguredEngines.Contains(kind))
        {
            _vm.RequestOpenEngineSettings(kind);
            return;
        }

        if (_vm.ActiveEngine == kind && _vm.ActiveModelOverride is null && !_vm.HasFailedParagraphs)
        {
            return;
        }

        var version = _vm.DocumentVersion;
        var mode = _vm.Mode;
        var replaceEdited = false;
        if (_vm.IsImageTranslateMode && _vm.HasEditedTranslations)
        {
            var choice = ConfirmReplaceEdits(canKeepEdits: _vm.HasUneditedTranslations);
            if (choice == RetranslateConfirmationChoice.Cancel ||
                _vm.DocumentVersion != version || _vm.Mode != mode)
            {
                return;
            }
            replaceEdited = choice == RetranslateConfirmationChoice.ReplaceAndRetranslate;
        }

        await _vm.SwitchEngineAsync(kind, replaceEditedTranslations: replaceEdited);
    }

    private async Task SwitchModelWithConfirmationAsync(string modelId)
    {
        CommitPendingEdit();
        if (!_vm.CanSwitchEngineOrModel || !_vm.HasModelChoices)
        {
            return;
        }

        var currentEffective = ModelCatalog.EffectiveModelId(_vm.ActiveEngine, _vm.EffectiveActiveModel);
        var nextEffective = ModelCatalog.EffectiveModelId(_vm.ActiveEngine, modelId);
        if (string.Equals(currentEffective, nextEffective, StringComparison.OrdinalIgnoreCase) && !_vm.HasFailedParagraphs)
        {
            return;
        }

        var version = _vm.DocumentVersion;
        var mode = _vm.Mode;
        var replaceEdited = false;
        if (_vm.IsImageTranslateMode && _vm.HasEditedTranslations)
        {
            var choice = ConfirmReplaceEdits(canKeepEdits: _vm.HasUneditedTranslations);
            if (choice == RetranslateConfirmationChoice.Cancel ||
                _vm.DocumentVersion != version || _vm.Mode != mode)
            {
                return;
            }
            replaceEdited = choice == RetranslateConfirmationChoice.ReplaceAndRetranslate;
        }

        await _vm.SwitchModelAsync(modelId, replaceEditedTranslations: replaceEdited);
    }

    private Button CreateWorkspaceMenuItem(
        string label,
        string? badge,
        bool isSelected,
        bool isMuted,
        Action onClick)
    {
        var row = new Grid();
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(18) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        if (!string.IsNullOrWhiteSpace(badge))
        {
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        }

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
            TextTrimming = TextTrimming.CharacterEllipsis,
            Foreground = (Brush)FindResource(isSelected
                ? "Brush.AccentForeground"
                : (isMuted ? "Brush.MutedForeground" : "Brush.Foreground"))
        };
        Grid.SetColumn(text, 1);
        row.Children.Add(text);

        if (!string.IsNullOrWhiteSpace(badge))
        {
            var badgeText = new TextBlock
            {
                Text = badge,
                FontSize = 11,
                Margin = new Thickness(10, 0, 0, 0),
                VerticalAlignment = VerticalAlignment.Center,
                Foreground = (Brush)FindResource("Brush.MutedForeground")
            };
            Grid.SetColumn(badgeText, 2);
            row.Children.Add(badgeText);
        }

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
            WorkspaceMenuPopup.IsOpen = false;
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

    private async void OnRetranslateImageClick(object sender, RoutedEventArgs e)
    {
        CommitPendingEdit();
        if (!_vm.CanRetranslateImage)
        {
            return;
        }

        var version = _vm.DocumentVersion;
        var mode = _vm.Mode;
        var replaceEdited = false;
        if (_vm.HasEditedTranslations)
        {
            var choice = ConfirmReplaceEdits(canKeepEdits: _vm.HasUneditedTranslations);
            if (choice == RetranslateConfirmationChoice.Cancel)
            {
                return;
            }
            replaceEdited = choice == RetranslateConfirmationChoice.ReplaceAndRetranslate;
        }

        if (_vm.DocumentVersion != version || _vm.Mode != mode || !_vm.CanRetranslateImage)
        {
            return;
        }

        await _vm.RetranslateImageAsync(replaceEditedTranslations: replaceEdited);
    }

    private bool HasUncommittedTranscriptEdit()
    {
        if (FocusManager.GetFocusedElement(this) is not TextBox { DataContext: EditableParagraphRow row } editor ||
            row.IsPending || row.Index >= _vm.Paragraphs.Count || _vm.Paragraphs[row.Index] != row)
        {
            return false;
        }

        return (editor.Name == "SourceEditor" && row.SourceText != editor.Text) ||
               (editor.Name == "TranslationEditor" && row.TranslatedText != editor.Text);
    }

    internal bool CommitPendingEdit() => CommitTranscriptEdit(FocusManager.GetFocusedElement(this));

    private void OnTranscriptLostFocus(object sender, RoutedEventArgs e) => CommitTranscriptEdit(sender);

    private bool CommitTranscriptEdit(object? sender)
    {
        if (sender is not TextBox { DataContext: EditableParagraphRow row } editor || row.IsPending ||
            row.Index >= _vm.Paragraphs.Count || _vm.Paragraphs[row.Index] != row) return false;

        if (editor.Name == "SourceEditor" && row.SourceText != editor.Text)
        {
            _vm.UpdateSourceParagraphLocally(row.Index, editor.Text);
            return true;
        }
        else if (editor.Name == "TranslationEditor" && row.TranslatedText != editor.Text)
        {
            _vm.UpdateTranslatedParagraphLocally(row.Index, editor.Text);
        }

        return false;
    }

    private async void OnTranslateSelectionOrAllClick(object sender, RoutedEventArgs e)
    {
        CommitPendingEdit();
        if (!_vm.HasSelection && _vm.IsImageTranslateMode && _vm.HasFailedEditedTranslations)
        {
            var version = _vm.DocumentVersion;
            var mode = _vm.Mode;
            var choice = ConfirmReplaceEdits(canKeepEdits: _vm.HasFailedUneditedTranslations);
            if (choice == RetranslateConfirmationChoice.Cancel ||
                _vm.DocumentVersion != version || _vm.Mode != mode)
            {
                return;
            }

            await _vm.RetryFailedParagraphsAsync(
                replaceEditedTranslations: choice == RetranslateConfirmationChoice.ReplaceAndRetranslate);
            return;
        }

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

    private async void OnOpenImageClick(object sender, RoutedEventArgs e)
    {
        await OpenImageFileCoreAsync(null);
    }

    private async Task OpenImageFileCoreAsync(string? path)
    {
        if (!_vm.CanOpenImage) return;
        CommitPendingEdit();
        if (_openImageCallback is not null)
        {
            await _openImageCallback(path);
            return;
        }

        var selectedPath = path;
        if (string.IsNullOrWhiteSpace(selectedPath))
        {
            var dlg = new OpenFileDialog
            {
                Title = UIStrings.Menu.OpenImage,
                Filter = ImageFileLoader.OpenFileDialogFilter,
                CheckFileExists = true
            };
            if (dlg.ShowDialog(this) != true) return;
            selectedPath = dlg.FileName;
        }

        var loaded = await ImageFileLoader.LoadAsync(selectedPath);
        if (loaded is null)
        {
            _vm.ActionError = UIStrings.Text(
                "Choose a readable image up to 256 MB and 64 megapixels.",
                "请选择可读取的图片，文件不超过 256 MB，像素不超过 6400 万。");
            return;
        }

        var fixture = SampleFixtures.CreatePracticeTicket();
        _vm.LoadDocument(loaded, fixture.Paragraphs, ImageCaptureMode.CaptureText, saveAsLastScreenshot: false);
    }

    private void OnWindowPreviewDragOver(object sender, DragEventArgs e)
    {
        if (_vm.CanOpenImage &&
            e.Data.GetDataPresent(DataFormats.FileDrop) &&
            e.Data.GetData(DataFormats.FileDrop) is string[] { Length: > 0 } files &&
            ImageFileLoader.IsSupportedImageExtension(files[0]))
        {
            e.Effects = DragDropEffects.Copy;
            e.Handled = true;
            return;
        }

        e.Effects = DragDropEffects.None;
    }

    private async void OnWindowDrop(object sender, DragEventArgs e)
    {
        if (!_vm.CanOpenImage ||
            !e.Data.GetDataPresent(DataFormats.FileDrop) ||
            e.Data.GetData(DataFormats.FileDrop) is not string[] { Length: > 0 } files ||
            !ImageFileLoader.IsSupportedImageExtension(files[0]))
        {
            return;
        }

        e.Handled = true;
        await OpenImageFileCoreAsync(files[0]);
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
        if (!_vm.CanReadTranslation) return;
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
    private void OnDecreaseImageTextSizeClick(object sender, RoutedEventArgs e) => _vm.DecreaseImageTextSize();
    private void OnResetImageTextSizeClick(object sender, RoutedEventArgs e) => _vm.ResetImageTextSize();
    private void OnIncreaseImageTextSizeClick(object sender, RoutedEventArgs e) => _vm.IncreaseImageTextSize();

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
                case Key.O:
                    if (!inTextEditor)
                    {
                        e.Handled = true;
                        await OpenImageFileCoreAsync(null);
                    }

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
            if (_reopenLastScreenshotCallback is not null)
            {
                if (_vm.HasLastScreenshot)
                {
                    e.Handled = true;
                    _reopenLastScreenshotCallback();
                    RedrawWordOverlay();
                }
            }
            else if (_vm.ReopenLastScreenshot())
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
            if (WorkspaceMenuPopup.IsOpen)
            {
                WorkspaceMenuPopup.IsOpen = false;
                return;
            }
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
