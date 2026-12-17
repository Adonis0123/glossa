using System.Collections.ObjectModel;
using System.IO;
using System.Windows;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Glossa.App.Imaging;
using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.App.ViewModels;

public sealed class EditableParagraphRow : ObservableObject
{
    private string _sourceText;
    private string _translatedText;
    private bool _isPending;
    private string? _errorMessage;

    public EditableParagraphRow(int index, OcrParagraph paragraph, string sourceText, string translatedText)
    {
        Index = index;
        Paragraph = paragraph;
        _sourceText = sourceText;
        _translatedText = translatedText;
    }

    public int Index { get; }
    public OcrParagraph Paragraph { get; }

    public string SourceText
    {
        get => _sourceText;
        set => SetProperty(ref _sourceText, value);
    }

    public string TranslatedText
    {
        get => _translatedText;
        set => SetProperty(ref _translatedText, value);
    }

    public bool IsPending
    {
        get => _isPending;
        set => SetProperty(ref _isPending, value);
    }

    public string? ErrorMessage
    {
        get => _errorMessage;
        set => SetProperty(ref _errorMessage, value);
    }
}

public sealed record RetainedScreenshotSnapshot(
    BitmapSource OriginalBitmap,
    ImageCaptureMode Mode,
    ImageViewMode ViewMode,
    IReadOnlyList<ParagraphTranslationBlock> Blocks,
    IReadOnlyList<SampledParagraphStyle> SampledStyles,
    BitmapSource? TranslatedBitmap,
    string TargetLanguage,
    EngineKind ActiveEngine);

// WHY: Only the tray outlives workspace windows. Pasted images never replace the retained capture.
internal sealed class ScreenshotMemory
{
    public RetainedScreenshotSnapshot? Last { get; private set; }
    public event Action<bool>? AvailabilityChanged;

    public bool Enabled
    {
        get;
        set
        {
            field = value;
            if (!value) Replace(null);
        }
    } = true;

    public void Replace(RetainedScreenshotSnapshot? snapshot)
    {
        var wasAvailable = Last is not null;
        Last = Enabled ? snapshot : null;
        var available = Last is not null;
        if (available != wasAvailable) AvailabilityChanged?.Invoke(available);
    }
}

public delegate IAsyncEnumerable<ParagraphAnswer> WorkspaceBatchTranslateDelegate(
    IReadOnlyList<TranslationRequest> requests,
    EngineKind engineKind,
    CancellationToken ct);

public sealed class ImageWorkspaceViewModel : ObservableObject
{
    private readonly Func<string, string, EngineKind, CancellationToken, Task<string>> _translateSingleParagraphAsync;
    private readonly WorkspaceBatchTranslateDelegate? _translateBatchAsync;
    private readonly Dispatcher? _ownerDispatcher;

    private BitmapSource _originalBitmap;
    private byte[] _immutableOriginalHashPixels = [];
    private BitmapSource? _translatedBitmap;
    private IReadOnlyList<SampledParagraphStyle> _sampledStyles = [];

    private ImageCaptureMode _mode;
    private ImageViewMode _viewMode;
    private ImageViewMode _preferredTranslateViewMode = ImageViewMode.SideBySide;
    private double _zoomFactor = 1.0;
    private bool _showOriginalOverlay;
    private string _selectedText = string.Empty;
    private string? _inlineSelectionTranslation;
    private string _targetLanguage = "zh-Hans";
    private EngineKind _activeEngine = EngineKind.OnDevice;
    private readonly ScreenshotMemory _screenshots;
    private bool _isTextCopied;
    private bool _isImageCopied;
    private bool _isTranslatingDocument;
    private int _paragraphEngineRequestCount;
    private int _documentGeneration;
    private CancellationTokenSource? _activeDocumentCts;
    private CancellationTokenSource? _selectionCts;
    private string? _actionError;
    private bool _readingImage;

    public ObservableCollection<EditableParagraphRow> Paragraphs { get; } = [];

    public int ParagraphEngineRequestCount => _paragraphEngineRequestCount;
    public bool IsTranslatingDocument => _isTranslatingDocument;

    public ImageWorkspaceViewModel(
        BitmapSource initialBitmap,
        IReadOnlyList<OcrParagraph> ocrParagraphs,
        ImageCaptureMode mode = ImageCaptureMode.ImageTranslate,
        IReadOnlyDictionary<string, string>? pretranslated = null,
        Func<string, string, EngineKind, CancellationToken, Task<string>>? translateSingleParagraphAsync = null,
        bool isScreenCapture = true,
        WorkspaceBatchTranslateDelegate? translateBatchAsync = null,
        bool deferInitialTranslation = false,
        ImageViewMode defaultTranslateViewMode = ImageViewMode.SideBySide)
        : this(initialBitmap, new ScreenshotMemory(), translateSingleParagraphAsync,
            translateBatchAsync, defaultTranslateViewMode, pretranslated)
    {
        LoadDocument(initialBitmap, ocrParagraphs, mode, pretranslated,
            saveAsLastScreenshot: isScreenCapture, deferTranslation: deferInitialTranslation);
    }

    internal ImageWorkspaceViewModel(
        BitmapSource initialBitmap,
        ScreenshotMemory screenshots,
        Func<string, string, EngineKind, CancellationToken, Task<string>>? translateSingleParagraphAsync,
        WorkspaceBatchTranslateDelegate? translateBatchAsync,
        ImageViewMode defaultTranslateViewMode,
        IReadOnlyDictionary<string, string>? pretranslated = null)
    {
        _originalBitmap = initialBitmap;
        _screenshots = screenshots;
        _ownerDispatcher = Thread.CurrentThread.GetApartmentState() == ApartmentState.STA
            ? Dispatcher.CurrentDispatcher
            : null;
        _preferredTranslateViewMode = defaultTranslateViewMode is ImageViewMode.SideBySide or ImageViewMode.TranslatedImage or ImageViewMode.TextComparison
            ? defaultTranslateViewMode
            : ImageViewMode.SideBySide;

        _translateBatchAsync = translateBatchAsync;
        _translateSingleParagraphAsync = translateSingleParagraphAsync ?? ((text, target, engine, _) =>
        {
            if (ImageLanguage.IsLiteral(text))
            {
                return Task.FromResult(text);
            }

            if (pretranslated is not null && pretranslated.TryGetValue(text, out var match))
            {
                return Task.FromResult(match);
            }

            return Task.FromResult($"[{engine.ToWireId()} → {target}] {text}");
        });
    }

    public static TranslationRequest BuildParagraphTranslationRequest(string text)
    {
        var analysis = TargetLanguageRule.Analyze(text);
        return new TranslationRequest(
            Text: text,
            SourceLanguage: null,
            TargetLanguage: analysis.Target,
            IsTermLookup: false)
        {
            Analysis = analysis
        };
    }

    public BitmapSource OriginalBitmap => _originalBitmap;
    public ReadOnlySpan<byte> OriginalBgraSnapshot => _immutableOriginalHashPixels;

    public BitmapSource? TranslatedBitmap
    {
        get => _translatedBitmap;
        private set
        {
            if (SetProperty(ref _translatedBitmap, value))
            {
                OnPropertyChanged(nameof(DisplayedRightBitmap));
            }
        }
    }

    public BitmapSource DisplayedRightBitmap =>
        _showOriginalOverlay || _translatedBitmap is null ? _originalBitmap : _translatedBitmap;

    public ImageCaptureMode Mode
    {
        get => _mode;
        private set
        {
            if (SetProperty(ref _mode, value))
            {
                OnPropertyChanged(nameof(IsCaptureTextMode));
                OnPropertyChanged(nameof(IsImageTranslateMode));
                OnPropertyChanged(nameof(CopyTextLabel));
                OnPropertyChanged(nameof(CopyTextActionLabel));
                OnPropertyChanged(nameof(WindowTitle));
                RaiseViewVisibility();
            }
        }
    }

    public bool IsCaptureTextMode => _mode == ImageCaptureMode.CaptureText;
    public bool IsImageTranslateMode => _mode == ImageCaptureMode.ImageTranslate;

    public ImageViewMode ViewMode
    {
        get => _viewMode;
        set
        {
            if (SetProperty(ref _viewMode, value))
            {
                RaiseViewVisibility();
                UpdateRetainedSnapshotIfCurrentIsRetained();
            }
        }
    }

    public ImageViewMode PreferredTranslateViewMode
    {
        get => _preferredTranslateViewMode;
        set => _preferredTranslateViewMode = value is ImageViewMode.SideBySide or ImageViewMode.TranslatedImage or ImageViewMode.TextComparison
            ? value
            : ImageViewMode.SideBySide;
    }

    public bool IsSideBySideSelected => _mode == ImageCaptureMode.ImageTranslate && _viewMode == ImageViewMode.SideBySide;
    public bool IsTranslatedOnlySelected => _mode == ImageCaptureMode.ImageTranslate && _viewMode == ImageViewMode.TranslatedImage;
    public bool IsTextComparisonSelected => _mode == ImageCaptureMode.ImageTranslate && _viewMode == ImageViewMode.TextComparison;
    public bool IsCaptureImageSelected => _mode == ImageCaptureMode.CaptureText && _viewMode == ImageViewMode.CaptureImage;
    public bool IsCaptureTextSelected => _mode == ImageCaptureMode.CaptureText && _viewMode == ImageViewMode.CaptureTextView;

    public bool IsCanvasAreaVisible => IsSideBySideSelected || IsTranslatedOnlySelected || IsCaptureImageSelected;
    public bool IsLeftOriginalCanvasVisible => IsSideBySideSelected || IsCaptureImageSelected;
    public bool IsRightTranslatedCanvasVisible => IsSideBySideSelected || IsTranslatedOnlySelected;
    public bool IsTranscriptAreaVisible => IsTextComparisonSelected || IsCaptureTextSelected;

    public double ZoomFactor
    {
        get => _zoomFactor;
        set
        {
            var clamped = Math.Clamp(Math.Round(value, 2), 0.4, 3.0);
            if (SetProperty(ref _zoomFactor, clamped))
            {
                OnPropertyChanged(nameof(ZoomPercentageText));
            }
        }
    }

    public string ZoomPercentageText => $"{(int)Math.Round(_zoomFactor * 100)}%";

    public bool ShowOriginalOverlay
    {
        get => _showOriginalOverlay;
        set
        {
            if (SetProperty(ref _showOriginalOverlay, value))
            {
                OnPropertyChanged(nameof(DisplayedRightBitmap));
            }
        }
    }

    public string SelectedText
    {
        get => _selectedText;
        set
        {
            if (SetProperty(ref _selectedText, value))
            {
                _selectionCts?.Cancel();
                _selectionCts = null;
                _actionError = null;
                _isTextCopied = false;
                InlineSelectionTranslation = null;
                OnPropertyChanged(nameof(HasSelection));
                OnPropertyChanged(nameof(CopyTextLabel));
                OnPropertyChanged(nameof(CopyTextActionLabel));
                RefreshStatus();
                OnPropertyChanged(nameof(IsTextCopied));
            }
        }
    }

    public bool HasSelection => !string.IsNullOrWhiteSpace(_selectedText);

    public string? InlineSelectionTranslation
    {
        get => _inlineSelectionTranslation;
        private set
        {
            if (SetProperty(ref _inlineSelectionTranslation, value))
            {
                OnPropertyChanged(nameof(HasInlineSelectionTranslation));
            }
        }
    }

    public bool HasInlineSelectionTranslation => !string.IsNullOrWhiteSpace(_inlineSelectionTranslation);

    public bool IsTextCopied
    {
        get => _isTextCopied;
        set
        {
            if (SetProperty(ref _isTextCopied, value))
            {
                OnPropertyChanged(nameof(CopyTextActionLabel));
            }
        }
    }

    public bool IsImageCopied
    {
        get => _isImageCopied;
        set
        {
            if (SetProperty(ref _isImageCopied, value))
            {
                OnPropertyChanged(nameof(CopyTranslatedImageLabel));
            }
        }
    }

    public bool KeepLastScreenshot
    {
        get => _screenshots.Enabled;
        set
        {
            if (_screenshots.Enabled == value) return;
            _screenshots.Enabled = value;
            if (!value) IsCurrentDocumentRetained = false;
            OnPropertyChanged();
            OnPropertyChanged(nameof(HasLastScreenshot));
        }
    }

    public bool HasLastScreenshot => _screenshots.Last is not null;

    public EngineKind ActiveEngine
    {
        get => _activeEngine;
        set => SetProperty(ref _activeEngine, value);
    }

    public string FullOriginalTranscript => string.Join(Environment.NewLine + Environment.NewLine, Paragraphs.Select(p => p.SourceText));
    public string FullTranslatedTranscript => string.Join(Environment.NewLine + Environment.NewLine, Paragraphs.Select(p => p.TranslatedText).Where(t => !string.IsNullOrWhiteSpace(t)));

    public string WindowTitle => _mode == ImageCaptureMode.CaptureText ? UIStrings.Image.SelectText : UIStrings.Image.WindowTitle;
    public string SideBySideLabel => UIStrings.Image.SideBySideView;
    public string TranslatedViewLabel => UIStrings.Image.TranslatedImageView;
    public string TextComparisonLabel => UIStrings.Image.TextComparisonView;
    public string CaptureImageLabel => UIStrings.Image.ImageCanvasView;
    public string CaptureTextLabel => UIStrings.Image.TranscriptView;
    public string ZoomOutLabel => UIStrings.Image.ZoomOut;
    public string ZoomInLabel => UIStrings.Image.ZoomIn;
    public string FitLabel => UIStrings.Image.Fit;
    public string ShowOriginalLabel => UIStrings.Image.ShowOriginal;
    public string SaveImageLabel => UIStrings.Image.SaveImage;
    public string PasteImageLabel => UIStrings.Image.PasteImage;
    public string OriginalHeader => UIStrings.Popover.Original;
    public string TranslationHeader => UIStrings.Popover.Translation;
    public string ReadAloudLabel => UIStrings.Popover.ReadAloud;
    public string ParagraphFailureLabel => UIStrings.Errors.Incomplete;
    public string RetranslateParagraphLabel => UIStrings.Image.RetranslateParagraph;

    public string CaptureHelp => UIStrings.Image.FirstCapture;

    public string? ActionError
    {
        get => _actionError;
        set
        {
            if (SetProperty(ref _actionError, value)) RefreshStatus();
        }
    }

    public bool ReadingImage
    {
        get => _readingImage;
        set
        {
            if (SetProperty(ref _readingImage, value)) RefreshStatus();
        }
    }

    public bool HasActionError => _actionError is not null;
    public bool CanPaste => !_readingImage;
    public bool ShowTranslationAction => HasSelection || (IsCaptureTextMode
        ? HasOriginalText : !IsTranslating && Paragraphs.Any(p => p.ErrorMessage is not null));
    public bool CanTranslate => _selectionCts is null && !_readingImage;
    public bool CanCopyText => HasSelection || (IsCaptureTextMode ? HasOriginalText : HasTranslatedText);
    public bool CanExportImage => IsImageTranslateMode && TranslatedBitmap is not null && !IsTranslating && HasTranslatedText;
    public bool HasOriginalText => Paragraphs.Any(row => !string.IsNullOrWhiteSpace(row.SourceText));
    public bool HasTranslatedText => Paragraphs.Any(row => !string.IsNullOrWhiteSpace(row.TranslatedText));
    private bool IsTranslating => _isTranslatingDocument || Paragraphs.Any(row => row.IsPending);

    private void RefreshStatus()
    {
        OnPropertyChanged(nameof(StatusSummary));
        OnPropertyChanged(nameof(HasActionError));
        OnPropertyChanged(nameof(ShowTranslationAction));
        OnPropertyChanged(nameof(CanTranslate));
        OnPropertyChanged(nameof(CanPaste));
        OnPropertyChanged(nameof(HasOriginalText));
        OnPropertyChanged(nameof(HasTranslatedText));
        OnPropertyChanged(nameof(CanCopyText));
        OnPropertyChanged(nameof(CanExportImage));
        OnPropertyChanged(nameof(TranslateActionLabel));
    }

    public string StatusSummary
    {
        get
        {
            if (_actionError is not null) return _actionError;
            if (_readingImage) return UIStrings.Image.Analyzing;
            if (_selectionCts is not null) return UIStrings.Popover.Translating;
            if (Paragraphs.Count == 0)
            {
                return UIStrings.Image.NoTextHint;
            }

            if (_mode == ImageCaptureMode.CaptureText)
            {
                return UIStrings.Image.SelectHint;
            }

            var total = Paragraphs.Count;
            var pending = Paragraphs.Count(p => p.IsPending);
            var failed = Paragraphs.Count(p => !string.IsNullOrWhiteSpace(p.ErrorMessage));
            var done = Paragraphs.Count(p => !p.IsPending && p.ErrorMessage is null && !string.IsNullOrWhiteSpace(p.TranslatedText));

            if (pending > 0 || _isTranslatingDocument)
            {
                return UIStrings.Image.TranslatingBlocks(done, total);
            }

            if (failed > 0)
            {
                return UIStrings.Image.Failed(failed, total);
            }

            return UIStrings.Image.TranslatedBlocks(done);
        }
    }

    public string CopyTextLabel => HasSelection
        ? UIStrings.Image.CopySelection(_selectedText.Trim().Length)
        : IsCaptureTextMode ? UIStrings.Image.CopyAll : UIStrings.Popover.CopyTranslation;
    public string CopyTextActionLabel => IsTextCopied ? $"✓ {UIStrings.Popover.Copied}" : CopyTextLabel;
    public string CopyImageLabel => UIStrings.Image.CopyTranslatedImage;
    public string CopyTranslatedImageLabel => IsImageCopied ? $"✓ {UIStrings.Popover.Copied}" : CopyImageLabel;

    public string TranslateActionLabel => HasSelection ? UIStrings.Image.TranslateSelection
        : IsCaptureTextMode ? UIStrings.Image.TranslateAll : UIStrings.Image.RetryFailed;

    public bool IsCurrentDocumentRetained { get; private set; }

    private void ResetDocumentActions()
    {
        SelectedText = string.Empty;
        InlineSelectionTranslation = null;
        ShowOriginalOverlay = false;
        IsImageCopied = false;
        IsTextCopied = false;
    }

    public void CancelActiveTranslation()
    {
        _selectionCts?.Cancel();
        _selectionCts = null;
        _actionError = null;
        Interlocked.Increment(ref _documentGeneration);
        var prev = Interlocked.Exchange(ref _activeDocumentCts, null);
        if (prev is not null)
        {
            try { prev.Cancel(); } catch (ObjectDisposedException) { }
            prev.Dispose();
        }

        if (_isTranslatingDocument)
        {
            _isTranslatingDocument = false;
            OnPropertyChanged(nameof(IsTranslatingDocument));
            RefreshStatus();
        }
    }

    public void LoadDocument(
        BitmapSource bitmap,
        IReadOnlyList<OcrParagraph> ocrParagraphs,
        ImageCaptureMode mode,
        IReadOnlyDictionary<string, string>? pretranslated = null,
        bool saveAsLastScreenshot = true,
        bool deferTranslation = false)
    {
        CancelActiveTranslation();

        // WHY: ViewMode changes save edits. Detach the outgoing capture before swapping in a clipboard image.
        IsCurrentDocumentRetained = false;
        _originalBitmap = bitmap;
        _immutableOriginalHashPixels = TranslatedImageRenderer.ExtractBgraPixels(bitmap, out var pxW, out var pxH, out _);
        _sampledStyles = TranslatedImageRenderer.SampleStylesOffThread(_immutableOriginalHashPixels, pxW, pxH, ocrParagraphs);

        Mode = mode;
        ViewMode = mode == ImageCaptureMode.CaptureText
            ? ImageViewMode.CaptureImage
            : _preferredTranslateViewMode;
        ResetDocumentActions();

        var useDeferredAsync = mode == ImageCaptureMode.ImageTranslate &&
                               pretranslated is null &&
                               (deferTranslation || _translateBatchAsync is not null);

        Paragraphs.Clear();
        for (var i = 0; i < ocrParagraphs.Count; i++)
        {
            var p = ocrParagraphs[i];
            var translated = string.Empty;
            var isPending = false;

            if (mode == ImageCaptureMode.ImageTranslate)
            {
                if (pretranslated is not null && pretranslated.TryGetValue(p.Text, out var t))
                {
                    translated = t;
                }
                else if (ImageLanguage.IsLiteral(p.Text))
                {
                    translated = p.Text;
                }
                else if (useDeferredAsync)
                {
                    translated = string.Empty;
                    isPending = true;
                }
                else
                {
                    var target = TargetLanguageRule.Analyze(p.Text).Target;
                    translated = $"[{_activeEngine.ToWireId()} → {target}] {p.Text}";
                }
            }

            Paragraphs.Add(new EditableParagraphRow(i, p, p.Text, translated)
            {
                IsPending = isPending
            });
        }

        if (mode == ImageCaptureMode.ImageTranslate)
        {
            RepaintTranslatedBitmap();
        }
        else
        {
            TranslatedBitmap = null;
        }

        IsCurrentDocumentRetained = saveAsLastScreenshot && KeepLastScreenshot;
        if (IsCurrentDocumentRetained)
        {
            SaveToRetainedSnapshot();
        }

        OnPropertyChanged(nameof(OriginalBitmap));
        OnPropertyChanged(nameof(DisplayedRightBitmap));
        OnPropertyChanged(nameof(FullOriginalTranscript));
        OnPropertyChanged(nameof(FullTranslatedTranscript));
        RefreshStatus();
    }

    public async Task TranslatePendingParagraphsAsync(CancellationToken externalCt = default)
    {
        if (_mode != ImageCaptureMode.ImageTranslate || Paragraphs.Count == 0)
        {
            return;
        }

        var pendingIndices = new List<int>();
        var requests = new List<TranslationRequest>();
        for (var i = 0; i < Paragraphs.Count; i++)
        {
            var row = Paragraphs[i];
            if (ImageLanguage.IsLiteral(row.SourceText))
            {
                row.TranslatedText = row.SourceText;
                row.IsPending = false;
                row.ErrorMessage = null;
                continue;
            }

            if (row.IsPending || row.ErrorMessage is not null || string.IsNullOrWhiteSpace(row.TranslatedText))
            {
                row.IsPending = true;
                row.ErrorMessage = null;
                pendingIndices.Add(i);
                requests.Add(BuildParagraphTranslationRequest(row.SourceText));
            }
        }

        if (requests.Count == 0)
        {
            RepaintTranslatedBitmap();
            UpdateRetainedSnapshotIfCurrentIsRetained();
            RefreshStatus();
            OnPropertyChanged(nameof(FullTranslatedTranscript));
            return;
        }

        var generation = Interlocked.Increment(ref _documentGeneration);
        var cts = CancellationTokenSource.CreateLinkedTokenSource(externalCt);
        var prev = Interlocked.Exchange(ref _activeDocumentCts, cts);
        if (prev is not null)
        {
            try { prev.Cancel(); } catch (ObjectDisposedException) { }
            prev.Dispose();
        }

        _isTranslatingDocument = true;
        OnPropertyChanged(nameof(IsTranslatingDocument));
        RefreshStatus();

        Exception? batchFailure = null;
        try
        {
            if (_translateBatchAsync is not null)
            {
                _paragraphEngineRequestCount++;
                await foreach (var answer in _translateBatchAsync(requests, _activeEngine, cts.Token))
                {
                    if (generation != Volatile.Read(ref _documentGeneration) || cts.Token.IsCancellationRequested)
                    {
                        return;
                    }

                    if (answer.Index < 0 || answer.Index >= pendingIndices.Count)
                    {
                        continue;
                    }

                    var rowIndex = pendingIndices[answer.Index];
                    ApplyProgressiveAnswerOnUi(generation, rowIndex, answer.Text);
                }
            }
            else
            {
                for (var reqIdx = 0; reqIdx < requests.Count; reqIdx++)
                {
                    cts.Token.ThrowIfCancellationRequested();
                    if (generation != Volatile.Read(ref _documentGeneration))
                    {
                        return;
                    }

                    var req = requests[reqIdx];
                    var rowIndex = pendingIndices[reqIdx];
                    _paragraphEngineRequestCount++;
                    var translated = await _translateSingleParagraphAsync(req.Text, req.TargetLanguage, _activeEngine, cts.Token);
                    ApplyProgressiveAnswerOnUi(generation, rowIndex, translated);
                }
            }
        }
        catch (OperationCanceledException)
        {
            return;
        }
        catch (Exception ex)
        {
            batchFailure = ex;
        }
        finally
        {
            Interlocked.CompareExchange(ref _activeDocumentCts, null, cts);
            cts.Dispose();

            if (generation == Volatile.Read(ref _documentGeneration))
            {
                RunOnUi(() =>
                {
                    if (generation != Volatile.Read(ref _documentGeneration))
                    {
                        return;
                    }

                    foreach (var rowIndex in pendingIndices)
                    {
                        if (rowIndex >= 0 && rowIndex < Paragraphs.Count && Paragraphs[rowIndex].IsPending)
                        {
                            Paragraphs[rowIndex].IsPending = false;
                            Paragraphs[rowIndex].ErrorMessage = batchFailure?.Message ?? UIStrings.Errors.Incomplete;
                        }
                    }

                    _isTranslatingDocument = false;
                    RepaintTranslatedBitmap();
                    UpdateRetainedSnapshotIfCurrentIsRetained();
                    OnPropertyChanged(nameof(IsTranslatingDocument));
                    RefreshStatus();
                    OnPropertyChanged(nameof(FullTranslatedTranscript));
                });
            }
        }
    }

    private void ApplyProgressiveAnswerOnUi(int expectedGeneration, int rowIndex, string translatedText)
    {
        RunOnUi(() =>
        {
            if (expectedGeneration != Volatile.Read(ref _documentGeneration) ||
                rowIndex < 0 ||
                rowIndex >= Paragraphs.Count)
            {
                return;
            }

            var row = Paragraphs[rowIndex];
            row.TranslatedText = translatedText;
            row.IsPending = false;
            row.ErrorMessage = null;

            RepaintTranslatedBitmap();
            UpdateRetainedSnapshotIfCurrentIsRetained();
            RefreshStatus();
            OnPropertyChanged(nameof(FullTranslatedTranscript));
        });
    }

    private void RunOnUi(Action action)
    {
        if (_ownerDispatcher is null ||
            _ownerDispatcher.CheckAccess() ||
            !_ownerDispatcher.Thread.IsAlive ||
            _ownerDispatcher.HasShutdownStarted ||
            _ownerDispatcher.HasShutdownFinished)
        {
            action();
        }
        else
        {
            _ownerDispatcher.Invoke(action);
        }
    }

    public async Task UpgradeToImageTranslateAsync(CancellationToken ct = default)
    {
        Mode = ImageCaptureMode.ImageTranslate;
        ViewMode = _preferredTranslateViewMode;

        foreach (var row in Paragraphs)
        {
            if (string.IsNullOrWhiteSpace(row.TranslatedText))
            {
                if (ImageLanguage.IsLiteral(row.SourceText))
                {
                    row.TranslatedText = row.SourceText;
                    row.IsPending = false;
                }
                else
                {
                    row.IsPending = true;
                }
            }
        }

        await TranslatePendingParagraphsAsync(ct);
    }

    public async Task TranslateActiveSelectionAsync(CancellationToken ct = default)
    {
        if (!ShowTranslationAction || !CanTranslate) return;
        ActionError = null;
        if (!HasSelection)
        {
            if (IsCaptureTextMode) await UpgradeToImageTranslateAsync(ct);
            else await TranslatePendingParagraphsAsync(ct);
            return;
        }

        var trimmed = _selectedText.Trim();
        if (ImageLanguage.IsLiteral(trimmed))
        {
            InlineSelectionTranslation = trimmed;
            return;
        }

        using var request = CancellationTokenSource.CreateLinkedTokenSource(ct);
        _selectionCts = request;
        RefreshStatus();
        try
        {
            var target = TargetLanguageRule.Analyze(trimmed).Target;
            _paragraphEngineRequestCount++;
            var translation = await _translateSingleParagraphAsync(trimmed, target, _activeEngine, request.Token);
            if (_selectionCts == request && !request.IsCancellationRequested)
                InlineSelectionTranslation = translation;
        }
        catch (OperationCanceledException) when (request.IsCancellationRequested) { }
        catch (Exception)
        {
            if (_selectionCts == request) ActionError = UIStrings.Errors.Incomplete;
        }
        finally
        {
            if (_selectionCts == request)
            {
                _selectionCts = null;
                RefreshStatus();
            }
        }
    }

    public async Task UpdateSourceParagraphAndRetranslateAsync(int paragraphIndex, string updatedSource, CancellationToken ct = default)
    {
        if (paragraphIndex < 0 || paragraphIndex >= Paragraphs.Count || string.IsNullOrWhiteSpace(updatedSource))
        {
            return;
        }

        var row = Paragraphs[paragraphIndex];
        if (row.IsPending || _isTranslatingDocument) return;
        var generation = _documentGeneration;
        row.SourceText = updatedSource.Trim();
        row.ErrorMessage = null;

        if (ImageLanguage.IsLiteral(row.SourceText))
        {
            row.TranslatedText = row.SourceText;
            row.IsPending = false;
        }
        else
        {
            row.IsPending = true;
            RefreshStatus();
            try
            {
                var target = TargetLanguageRule.Analyze(row.SourceText).Target;
                _paragraphEngineRequestCount++;
                var text = row.SourceText;
                var translated = await _translateSingleParagraphAsync(text, target, _activeEngine, ct);
                if (generation == _documentGeneration && text == row.SourceText) row.TranslatedText = translated;
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested) { }
            catch (Exception)
            {
                row.ErrorMessage = UIStrings.Errors.Incomplete;
            }
            finally
            {
                row.IsPending = false;
            }
        }

        if (generation != _documentGeneration) return;
        if (_mode == ImageCaptureMode.ImageTranslate)
        {
            RepaintTranslatedBitmap();
        }

        UpdateRetainedSnapshotIfCurrentIsRetained();
        RefreshStatus();
        OnPropertyChanged(nameof(FullOriginalTranscript));
        OnPropertyChanged(nameof(FullTranslatedTranscript));
    }

    public void UpdateSourceParagraphLocally(int paragraphIndex, string updatedSource)
    {
        if (paragraphIndex < 0 || paragraphIndex >= Paragraphs.Count) return;

        Paragraphs[paragraphIndex].SourceText = updatedSource;
        if (IsCaptureTextMode) IsTextCopied = false;
        UpdateRetainedSnapshotIfCurrentIsRetained();
        RefreshStatus();
        OnPropertyChanged(nameof(FullOriginalTranscript));
    }

    public void UpdateTranslatedParagraphLocally(int paragraphIndex, string updatedTranslation)
    {
        if (paragraphIndex < 0 || paragraphIndex >= Paragraphs.Count)
        {
            return;
        }

        Paragraphs[paragraphIndex].TranslatedText = updatedTranslation;
        Paragraphs[paragraphIndex].ErrorMessage = null;
        if (_mode == ImageCaptureMode.ImageTranslate)
        {
            RepaintTranslatedBitmap();
        }

        UpdateRetainedSnapshotIfCurrentIsRetained();
        RefreshStatus();
        OnPropertyChanged(nameof(FullTranslatedTranscript));
    }

    public void PasteClipboardDocument(
        BitmapSource clipboardBitmap,
        IReadOnlyList<OcrParagraph> ocrParagraphs,
        IReadOnlyDictionary<string, string>? pretranslated = null,
        bool deferTranslation = false)
    {
        LoadDocument(
            clipboardBitmap,
            ocrParagraphs,
            _mode,
            pretranslated,
            saveAsLastScreenshot: false,
            deferTranslation: deferTranslation);
    }

    public bool ReopenLastScreenshot()
    {
        if (_screenshots.Last is not { } snap)
        {
            return false;
        }

        CancelActiveTranslation();

        IsCurrentDocumentRetained = false;
        _originalBitmap = snap.OriginalBitmap;
        _immutableOriginalHashPixels = TranslatedImageRenderer.ExtractBgraPixels(_originalBitmap, out _, out _, out _);
        _sampledStyles = snap.SampledStyles;
        _targetLanguage = snap.TargetLanguage;
        // WHY: A retry must use the current preference, even if this capture used a cloud engine.
        Mode = snap.Mode;
        ViewMode = snap.ViewMode;
        ResetDocumentActions();

        Paragraphs.Clear();
        for (var i = 0; i < snap.Blocks.Count; i++)
        {
            var b = snap.Blocks[i];
            Paragraphs.Add(new EditableParagraphRow(i, b.Paragraph, b.SourceText, b.TranslatedText ?? string.Empty)
            {
                // WHY: The saved request no longer exists. Let the user explicitly retry unfinished rows.
                ErrorMessage = b.IsPending ? UIStrings.Errors.Incomplete : b.ErrorMessage
            });
        }

        TranslatedBitmap = snap.TranslatedBitmap;
        IsCurrentDocumentRetained = true;
        OnPropertyChanged(nameof(OriginalBitmap));
        OnPropertyChanged(nameof(DisplayedRightBitmap));
        OnPropertyChanged(nameof(FullOriginalTranscript));
        OnPropertyChanged(nameof(FullTranslatedTranscript));
        RefreshStatus();
        return true;
    }

    public void ForgetLastScreenshot()
    {
        _screenshots.Replace(null);
        IsCurrentDocumentRetained = false;
        OnPropertyChanged(nameof(HasLastScreenshot));
    }

    public void SaveTranslatedPngToFile(string filePath)
    {
        var target = _translatedBitmap ?? _originalBitmap;
        var png = TranslatedImageRenderer.EncodePng(target);
        var dir = Path.GetDirectoryName(filePath);
        if (!string.IsNullOrWhiteSpace(dir))
        {
            Directory.CreateDirectory(dir);
        }

        File.WriteAllBytes(filePath, png);
    }

    public void ZoomIn() => ZoomFactor += 0.2;
    public void ZoomOut() => ZoomFactor -= 0.2;
    public void ResetZoom() => ZoomFactor = 1.0;

    public void SwitchShortcutSlot(int slot)
    {
        if (_mode == ImageCaptureMode.CaptureText)
        {
            ViewMode = slot == 2 ? ImageViewMode.CaptureTextView : ImageViewMode.CaptureImage;
        }
        else
        {
            ViewMode = slot switch
            {
                2 => ImageViewMode.TranslatedImage,
                3 => ImageViewMode.TextComparison,
                _ => ImageViewMode.SideBySide
            };
        }
    }

    private void RepaintTranslatedBitmap()
    {
        IsImageCopied = false;
        if (!HasSelection) IsTextCopied = false;
        var blocks = Paragraphs.Select(r => new ParagraphTranslationBlock(
            r.Paragraph,
            r.SourceText,
            r.TranslatedText,
            r.IsPending,
            r.ErrorMessage)).ToList();

        var rendered = TranslatedImageRenderer.Render(_originalBitmap, blocks, _sampledStyles);
        _sampledStyles = rendered.SampledStyles;
        TranslatedBitmap = rendered.Image;
    }

    private void SaveToRetainedSnapshot()
    {
        if (!KeepLastScreenshot)
        {
            return;
        }

        var blocks = Paragraphs.Select(r => new ParagraphTranslationBlock(
            r.Paragraph,
            r.SourceText,
            r.TranslatedText,
            r.IsPending,
            r.ErrorMessage)).ToList();

        _screenshots.Replace(new RetainedScreenshotSnapshot(
            _originalBitmap,
            _mode,
            _viewMode,
            blocks,
            _sampledStyles,
            _translatedBitmap,
            _targetLanguage,
            _activeEngine));
        OnPropertyChanged(nameof(HasLastScreenshot));
    }

    private void UpdateRetainedSnapshotIfCurrentIsRetained()
    {
        if (IsCurrentDocumentRetained && KeepLastScreenshot)
        {
            SaveToRetainedSnapshot();
        }
    }

    private void RaiseViewVisibility()
    {
        OnPropertyChanged(nameof(IsSideBySideSelected));
        OnPropertyChanged(nameof(IsTranslatedOnlySelected));
        OnPropertyChanged(nameof(IsTextComparisonSelected));
        OnPropertyChanged(nameof(IsCaptureImageSelected));
        OnPropertyChanged(nameof(IsCaptureTextSelected));
        OnPropertyChanged(nameof(IsCanvasAreaVisible));
        OnPropertyChanged(nameof(IsLeftOriginalCanvasVisible));
        OnPropertyChanged(nameof(IsRightTranslatedCanvasVisible));
        OnPropertyChanged(nameof(IsTranscriptAreaVisible));
    }
}
