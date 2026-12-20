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
    private string _baselineSourceText;
    private string _sourceText;
    private string _translatedText;
    private bool _isPending;
    private bool _isTranslationEdited;
    private string? _errorMessage;

    public EditableParagraphRow(
        int index,
        OcrParagraph paragraph,
        string sourceText,
        string translatedText,
        string? baselineSourceText = null)
    {
        Index = index;
        Paragraph = paragraph;
        _baselineSourceText = baselineSourceText ?? paragraph.Text;
        _sourceText = sourceText;
        _translatedText = translatedText;
    }

    public int Index { get; }
    public OcrParagraph Paragraph { get; }
    public string RecognizedText => _baselineSourceText;
    public bool IsSourceCorrected => !string.Equals(_sourceText, _baselineSourceText, StringComparison.Ordinal);

    // WHY: AI vision OCR corrections should refine recognized text without flagging it as a manual user edit.
    public void ApplyVisionSourceCorrection(string correctedText)
    {
        if (IsSourceCorrected || string.IsNullOrWhiteSpace(correctedText))
        {
            return;
        }

        var trimmed = correctedText.Trim();
        _baselineSourceText = trimmed;
        if (SetProperty(ref _sourceText, trimmed, nameof(SourceText)))
        {
            OnPropertyChanged(nameof(RecognizedText));
            OnPropertyChanged(nameof(IsSourceCorrected));
        }
    }

    public string SourceText
    {
        get => _sourceText;
        set
        {
            if (SetProperty(ref _sourceText, value))
            {
                OnPropertyChanged(nameof(IsSourceCorrected));
            }
        }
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

    public bool IsTranslationEdited
    {
        get => _isTranslationEdited;
        set => SetProperty(ref _isTranslationEdited, value);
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
    EngineKind ActiveEngine,
    IReadOnlySet<int>? EditedTranslationIndices = null,
    string? ActiveModelOverride = null,
    IReadOnlySet<int>? CorrectedSourceIndices = null,
    IReadOnlyList<PlacedTranslationText>? Placements = null,
    ReadingSize? RenderedTextSize = null);

public sealed record WorkspaceModelChoice(
    string Value,
    string DisplayLabel,
    bool IsSelected,
    bool IsDefaultSaved);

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

    public bool HasRetainedManualEdits =>
        Last is { } snap &&
        (snap.EditedTranslationIndices is { Count: > 0 } ||
         (snap.CorrectedSourceIndices is not null
             ? snap.CorrectedSourceIndices.Count > 0
             : snap.Blocks.Any(b => !string.Equals(b.SourceText, b.Paragraph.Text, StringComparison.Ordinal))));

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
    bool bypassCacheReads,
    CancellationToken ct);

public delegate Task<string> WorkspaceSingleTranslateDelegate(
    string text,
    string targetLanguage,
    EngineKind engineKind,
    bool bypassCacheReads,
    CancellationToken ct);

public delegate IAsyncEnumerable<ParagraphAnswer> WorkspaceModelBatchTranslateDelegate(
    IReadOnlyList<TranslationRequest> requests,
    EngineKind engineKind,
    string? modelOverride,
    bool bypassCacheReads,
    CancellationToken ct);

public delegate Task<string> WorkspaceModelSingleTranslateDelegate(
    string text,
    string targetLanguage,
    EngineKind engineKind,
    string? modelOverride,
    bool bypassCacheReads,
    CancellationToken ct);

public delegate Task<IReadOnlyList<ImageParagraphTranslation>> WorkspaceVisionTranslateDelegate(
    ImagePayload image,
    IReadOnlyList<ImageParagraphInput> paragraphs,
    EngineKind engineKind,
    string? modelOverride,
    CancellationToken ct);

public sealed class ImageWorkspaceViewModel : ObservableObject
{
    private readonly WorkspaceSingleTranslateDelegate _translateSingleParagraphAsync;
    private readonly WorkspaceBatchTranslateDelegate? _translateBatchAsync;
    private readonly Dispatcher? _ownerDispatcher;

    private BitmapSource _originalBitmap;
    private byte[] _immutableOriginalHashPixels = [];
    private BitmapSource? _translatedBitmap;
    private IReadOnlyList<SampledParagraphStyle> _sampledStyles = [];
    private IReadOnlyList<PlacedTranslationText> _placedTexts = [];
    private ReadingSize _imageTextSize = ReadingSize.Automatic;

    private ImageCaptureMode _mode;
    private ImageViewMode _viewMode;
    private ImageViewMode _preferredTranslateViewMode = ImageViewMode.SideBySide;
    private double _zoomFactor = 1.0;
    private bool _showOriginalOverlay;
    private string _selectedText = string.Empty;
    private string? _inlineSelectionTranslation;
    private string _targetLanguage = "zh-Hans";
    private EngineKind _activeEngine = EngineKind.OnDevice;
    private EngineKind _defaultEngine = EngineKind.OnDevice;
    private EngineSettings _engineSettingsSnapshot = new();
    private string? _activeModelOverride;
    private IReadOnlySet<EngineKind>? _configuredEngines;
    private bool _useVisionAssist = true;
    private bool _isRunningVisionBatch;
    private string? _visionFallbackNotice;
    private ImagePayload? _cachedVisionPayload;
    private readonly ScreenshotMemory _screenshots;
    private bool _isTextCopied;
    private bool _isImageCopied;
    private bool _isTranslatingDocument;
    private int _paragraphEngineRequestCount;
    private int _visionEngineRequestCount;
    private int _documentGeneration;
    private int _documentVersion;
    private CancellationTokenSource? _activeDocumentCts;
    private CancellationTokenSource? _activeParagraphCts;
    private CancellationTokenSource? _selectionCts;
    private string? _actionError;
    private bool _readingImage;

    public ObservableCollection<EditableParagraphRow> Paragraphs { get; } = [];

    public WorkspaceModelBatchTranslateDelegate? TranslateBatchWithModelAsync { get; set; }
    public WorkspaceModelSingleTranslateDelegate? TranslateSingleWithModelAsync { get; set; }
    public WorkspaceVisionTranslateDelegate? TranslateImageVisionAsync { get; set; }

    public event Action<EngineKind, string>? MakeDefaultRequested;
    public event Action<EngineKind>? OpenEngineSettingsRequested;
    public event Action<bool>? VisionAssistChanged;
    public event Action<ReadingSize>? ImageTextSizeChanged;

    public int ParagraphEngineRequestCount => _paragraphEngineRequestCount;
    public int VisionEngineRequestCount => _visionEngineRequestCount;
    public int DocumentVersion => Volatile.Read(ref _documentVersion);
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
        ImageViewMode defaultTranslateViewMode = ImageViewMode.SideBySide,
        WorkspaceSingleTranslateDelegate? translateSingleWithOptionsAsync = null)
        : this(initialBitmap, new ScreenshotMemory(),
            translateSingleWithOptionsAsync ?? (translateSingleParagraphAsync is null
                ? null
                : (text, target, engine, _, ct) => translateSingleParagraphAsync(text, target, engine, ct)),
            translateBatchAsync, defaultTranslateViewMode, pretranslated)
    {
        LoadDocument(initialBitmap, ocrParagraphs, mode, pretranslated,
            saveAsLastScreenshot: isScreenCapture, deferTranslation: deferInitialTranslation);
    }

    internal ImageWorkspaceViewModel(
        BitmapSource initialBitmap,
        ScreenshotMemory screenshots,
        WorkspaceSingleTranslateDelegate? translateSingleParagraphAsync,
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
        _translateSingleParagraphAsync = translateSingleParagraphAsync ?? ((text, target, engine, _, _) =>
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
                OnPropertyChanged(nameof(ShowVisionAssistToggle));
                OnPropertyChanged(nameof(CanUseVisionNow));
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
                OnPropertyChanged(nameof(SizeNotice));
                OnPropertyChanged(nameof(HasSizeNotice));
            }
        }
    }

    public ReadingSize ImageTextSize
    {
        get => _imageTextSize;
        set => SetImageTextSize(value);
    }

    public IReadOnlyList<PlacedTranslationText> PlacedTexts => _placedTexts;
    public bool CanResizeImageText =>
        IsImageTranslateMode && !_readingImage &&
        (IsTextComparisonSelected
            ? HasTranslatedText
            : _placedTexts.Any(p => !p.IsPreserved));
    public bool CanDecreaseImageTextSize => CanResizeImageText && _imageTextSize.CanDecrease;
    public bool CanIncreaseImageTextSize => CanResizeImageText && _imageTextSize.CanIncrease;
    public bool IsImageTextSizeAuto => _imageTextSize.IsAutomatic;
    public string ImageTextSizeDisplay => _imageTextSize.IsAutomatic ? UIStrings.Popover.TextSizeAuto : $"{_imageTextSize.Percent}%";
    public double TranscriptTranslationFontSize => Math.Round(14.0 * _imageTextSize.Scale, 1);

    public string? SizeNotice
    {
        get
        {
            if (!IsRightTranslatedCanvasVisible || _showOriginalOverlay)
            {
                return null;
            }

            if (_placedTexts.Any(p => !p.IsPreserved && p.Placement.Overflows))
            {
                return UIStrings.Image.TextClippedNotice;
            }

            if (_placedTexts.Any(p => !p.IsPreserved && p.Placement.Limited))
            {
                return UIStrings.Image.SizeLimitedNotice;
            }

            return null;
        }
    }

    public bool HasSizeNotice => !string.IsNullOrWhiteSpace(SizeNotice);

    public void SetInitialImageTextSize(ReadingSize size)
    {
        _imageTextSize = size;
        RaiseImageTextSizeProperties();
    }

    public void SetImageTextSize(ReadingSize size)
    {
        if (!CanResizeImageText || _imageTextSize == size)
        {
            return;
        }

        _imageTextSize = size;
        RaiseImageTextSizeProperties();
        ImageTextSizeChanged?.Invoke(size);

        ShowOriginalOverlay = false;
        RepaintTranslatedBitmap();
        UpdateRetainedSnapshotIfCurrentIsRetained();
    }

    public void DecreaseImageTextSize() => SetImageTextSize(_imageTextSize.Stepped(-ReadingSize.StepPercent));
    public void IncreaseImageTextSize() => SetImageTextSize(_imageTextSize.Stepped(ReadingSize.StepPercent));
    public void ResetImageTextSize() => SetImageTextSize(ReadingSize.Automatic);

    private void RaiseImageTextSizeProperties()
    {
        OnPropertyChanged(nameof(ImageTextSize));
        OnPropertyChanged(nameof(ImageTextSizeDisplay));
        OnPropertyChanged(nameof(CanResizeImageText));
        OnPropertyChanged(nameof(CanDecreaseImageTextSize));
        OnPropertyChanged(nameof(CanIncreaseImageTextSize));
        OnPropertyChanged(nameof(IsImageTextSizeAuto));
        OnPropertyChanged(nameof(TranscriptTranslationFontSize));
        OnPropertyChanged(nameof(SizeNotice));
        OnPropertyChanged(nameof(HasSizeNotice));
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
        set
        {
            if (SetProperty(ref _activeEngine, value))
            {
                RaiseEngineAndModelProperties();
            }
        }
    }

    public EngineKind DefaultEngine
    {
        get => _defaultEngine;
        set
        {
            if (SetProperty(ref _defaultEngine, value))
            {
                RaiseEngineAndModelProperties();
            }
        }
    }

    public EngineSettings EngineSettingsSnapshot
    {
        get => _engineSettingsSnapshot;
        set
        {
            _engineSettingsSnapshot = value ?? new EngineSettings();
            OnPropertyChanged();
            RaiseEngineAndModelProperties();
        }
    }

    public string? ActiveModelOverride
    {
        get => _activeModelOverride;
        set
        {
            var normalized = value is null ? null : value.Trim();
            if (SetProperty(ref _activeModelOverride, normalized))
            {
                RaiseEngineAndModelProperties();
            }
        }
    }

    public string EffectiveActiveModel =>
        _activeModelOverride ?? _engineSettingsSnapshot.GetModel(_activeEngine);

    public IReadOnlySet<EngineKind>? ConfiguredEngines
    {
        get => _configuredEngines;
        set
        {
            _configuredEngines = value;
            OnPropertyChanged();
            OnPropertyChanged(nameof(EngineChoices));
        }
    }

    public bool UseVisionAssist
    {
        get => _useVisionAssist;
        set
        {
            if (SetProperty(ref _useVisionAssist, value))
            {
                OnPropertyChanged(nameof(CanUseVisionNow));
            }
        }
    }

    public string? VisionFallbackNotice
    {
        get => _visionFallbackNotice;
        private set
        {
            if (SetProperty(ref _visionFallbackNotice, value))
            {
                OnPropertyChanged(nameof(HasVisionFallbackNotice));
                OnPropertyChanged(nameof(StatusSummary));
            }
        }
    }

    public bool HasVisionFallbackNotice => !string.IsNullOrWhiteSpace(_visionFallbackNotice);

    public string ActiveEngineDisplayName => UIStrings.Engines.Name(_activeEngine.ToWireId());
    public string ActiveEngineIconGlyph => _activeEngine == EngineKind.OnDevice ? "\uE770" : "\uE774";
    public bool HasModelChoices => _activeEngine.IsAi();
    public string ActiveModelDisplayName => ModelCatalog.FormatQuickModelLabel(
        _activeEngine,
        EffectiveActiveModel,
        _engineSettingsSnapshot.ApiKey.BaseUrl);

    public bool CanMakeActiveDefault
    {
        get
        {
            if (_activeEngine != _defaultEngine)
            {
                return true;
            }

            if (!_activeEngine.IsAi())
            {
                return false;
            }

            var saved = ModelCatalog.EffectiveModelId(_activeEngine, _engineSettingsSnapshot.GetModel(_activeEngine));
            var active = ModelCatalog.EffectiveModelId(_activeEngine, EffectiveActiveModel);
            return !string.Equals(saved, active, StringComparison.OrdinalIgnoreCase);
        }
    }

    public bool SupportsVisionForCurrentSelection => ModelCatalog.SupportsImageInput(
        _activeEngine,
        EffectiveActiveModel,
        _engineSettingsSnapshot.ApiKey.BaseUrl);

    public bool ShowVisionAssistToggle => IsImageTranslateMode && SupportsVisionForCurrentSelection;
    public bool CanUseVisionNow => ShowVisionAssistToggle && _useVisionAssist;
    public bool CanSwitchEngineOrModel => !_readingImage && _selectionCts is null;

    public IReadOnlyList<EngineChipItem> EngineChoices
    {
        get
        {
            EngineKind[] order =
            [
                EngineKind.OnDevice,
                EngineKind.ChatGpt,
                EngineKind.ApiKey,
                EngineKind.ClaudeCode,
                EngineKind.GoogleCloud,
                EngineKind.Gemini,
            ];

            var list = new List<EngineChipItem>(order.Length);
            foreach (var kind in order)
            {
                var configured = _configuredEngines is null || _configuredEngines.Contains(kind);
                list.Add(new EngineChipItem(
                    kind,
                    UIStrings.Engines.Name(kind.ToWireId()),
                    kind == _activeEngine,
                    kind == _defaultEngine,
                    configured));
            }
            return list;
        }
    }

    public IReadOnlyList<WorkspaceModelChoice> ModelChoices
    {
        get
        {
            if (!_activeEngine.IsAi())
            {
                return [];
            }

            var presets = ModelCatalog.GetQuickModelPresets(_activeEngine, _engineSettingsSnapshot.ApiKey.BaseUrl);
            var savedEffective = ModelCatalog.EffectiveModelId(_activeEngine, _engineSettingsSnapshot.GetModel(_activeEngine));
            var activeEffective = ModelCatalog.EffectiveModelId(_activeEngine, EffectiveActiveModel);
            var items = new List<WorkspaceModelChoice>(presets.Count + 2);
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            foreach (var preset in presets)
            {
                var presetEffective = ModelCatalog.EffectiveModelId(_activeEngine, preset.Id);
                items.Add(new WorkspaceModelChoice(
                    preset.Id,
                    ModelCatalog.FormatPresetLabel(preset),
                    string.Equals(presetEffective, activeEffective, StringComparison.OrdinalIgnoreCase),
                    string.Equals(presetEffective, savedEffective, StringComparison.OrdinalIgnoreCase)));
                seen.Add(presetEffective);
            }

            if (!string.IsNullOrEmpty(savedEffective) && seen.Add(savedEffective))
            {
                items.Insert(0, new WorkspaceModelChoice(
                    savedEffective,
                    savedEffective,
                    string.Equals(savedEffective, activeEffective, StringComparison.OrdinalIgnoreCase),
                    IsDefaultSaved: true));
            }

            if (!string.IsNullOrEmpty(activeEffective) && seen.Add(activeEffective))
            {
                items.Insert(0, new WorkspaceModelChoice(
                    activeEffective,
                    activeEffective,
                    IsSelected: true,
                    IsDefaultSaved: false));
            }

            return items;
        }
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
    public string OpenImageLabel => UIStrings.Menu.OpenImage;
    public string OriginalHeader => UIStrings.Popover.Original;
    public string TranslationHeader => UIStrings.Popover.Translation;
    public string ReadAloudLabel => UIStrings.Popover.ReadAloud;
    public string ParagraphFailureLabel => UIStrings.Errors.Incomplete;
    public string SwitchEngineTooltip => UIStrings.Image.SwitchEngine;
    public string SwitchModelTooltip => UIStrings.Image.SwitchModel;
    public string MakeDefaultLabel => UIStrings.Popover.MakeDefault;
    public string VisionAssistLabel => UIStrings.Image.VisionAssist;
    public string VisionAssistTooltip => UIStrings.Image.VisionAssistTooltip;
    public string MoreModelsLabel => UIStrings.Image.MoreModels;
    public string EngineSettingsLabel => UIStrings.Onboarding.EngineSettings;
    public string NeedsSetupLabel => UIStrings.Image.NeedsSetup;
    public string DefaultBadgeLabel => UIStrings.Image.DefaultBadge;
    public string RetranslateImageLabel => UIStrings.Image.RetranslateImage;
    public string RetranslateImageTooltip => HasModelChoices
        ? $"{UIStrings.Image.RetranslateImage} · {ActiveEngineDisplayName} · {ActiveModelDisplayName}"
        : $"{UIStrings.Image.RetranslateImage} · {ActiveEngineDisplayName}";
    public string RetranslateParagraphLabel => UIStrings.Image.RetranslateParagraph;
    public string RetranslateParagraphTooltip => HasModelChoices
        ? $"{UIStrings.Image.RetranslateParagraph} · {ActiveEngineDisplayName} · {ActiveModelDisplayName}"
        : $"{UIStrings.Image.RetranslateParagraph} · {ActiveEngineDisplayName}";
    public string EditedTranslationBadge => UIStrings.Text("Edited on this PC", "已在本机修改");
    public string ImageTextSizeTitle => UIStrings.Image.TranslationTextSize;
    public string SmallerImageTextTooltip => UIStrings.Image.SmallerTranslationText;
    public string LargerImageTextTooltip => UIStrings.Image.LargerTranslationText;
    public string ResetImageTextTooltip => UIStrings.Image.ResetTranslationTextSize;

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
    public bool CanOpenImage => !_readingImage;
    public bool HasFailedParagraphs => Paragraphs.Any(p => p.ErrorMessage is not null);
    public bool HasFailedEditedTranslations => Paragraphs.Any(p => p.ErrorMessage is not null && p.IsTranslationEdited);
    public bool HasFailedUneditedTranslations => Paragraphs.Any(p => p.ErrorMessage is not null && !p.IsTranslationEdited);
    public bool HasEditedTranslations => Paragraphs.Any(p => p.IsTranslationEdited);
    public bool HasUneditedTranslations => Paragraphs.Any(p => !p.IsTranslationEdited);
    public bool HasManualEdits => Paragraphs.Any(p => p.IsSourceCorrected || p.IsTranslationEdited);
    public bool CanRetranslateAnyParagraph =>
        IsImageTranslateMode && !_readingImage && !IsTranslating && _selectionCts is null;
    public bool CanRetranslateImage =>
        CanRetranslateAnyParagraph && Paragraphs.Count > 0 && HasOriginalText;
    public bool ShowRetranslateImage =>
        IsImageTranslateMode && !IsTranslating && !HasSelection && !HasFailedParagraphs && HasTranslatedText;
    public bool ShowTranslationAction => HasSelection || (IsCaptureTextMode
        ? HasOriginalText : !IsTranslating && HasFailedParagraphs);
    public bool CanTranslate => _selectionCts is null && !_readingImage;
    public bool CanCopyText => HasSelection || (IsCaptureTextMode ? HasOriginalText : HasTranslatedText);
    public bool CanExportImage => IsImageTranslateMode && TranslatedBitmap is not null && !IsTranslating && HasTranslatedText;
    public bool CanReadTranslation =>
        IsImageTranslateMode && !_readingImage && !IsTranslating && !HasFailedParagraphs && HasTranslatedText;
    public bool HasOriginalText => Paragraphs.Any(row => !string.IsNullOrWhiteSpace(row.SourceText));
    public bool HasTranslatedText => Paragraphs.Any(row => !string.IsNullOrWhiteSpace(row.TranslatedText));
    public bool IsTranslating => _isTranslatingDocument || Paragraphs.Any(row => row.IsPending);

    private void RefreshStatus()
    {
        OnPropertyChanged(nameof(StatusSummary));
        OnPropertyChanged(nameof(IsTranslating));
        OnPropertyChanged(nameof(HasActionError));
        OnPropertyChanged(nameof(HasFailedParagraphs));
        OnPropertyChanged(nameof(HasFailedEditedTranslations));
        OnPropertyChanged(nameof(HasFailedUneditedTranslations));
        OnPropertyChanged(nameof(HasEditedTranslations));
        OnPropertyChanged(nameof(HasUneditedTranslations));
        OnPropertyChanged(nameof(HasManualEdits));
        OnPropertyChanged(nameof(CanRetranslateAnyParagraph));
        OnPropertyChanged(nameof(CanRetranslateImage));
        OnPropertyChanged(nameof(ShowRetranslateImage));
        OnPropertyChanged(nameof(ShowTranslationAction));
        OnPropertyChanged(nameof(CanTranslate));
        OnPropertyChanged(nameof(CanPaste));
        OnPropertyChanged(nameof(CanOpenImage));
        OnPropertyChanged(nameof(HasOriginalText));
        OnPropertyChanged(nameof(HasTranslatedText));
        OnPropertyChanged(nameof(CanCopyText));
        OnPropertyChanged(nameof(CanExportImage));
        OnPropertyChanged(nameof(CanReadTranslation));
        OnPropertyChanged(nameof(CanSwitchEngineOrModel));
        OnPropertyChanged(nameof(TranslateActionLabel));
        OnPropertyChanged(nameof(CanResizeImageText));
        OnPropertyChanged(nameof(CanDecreaseImageTextSize));
        OnPropertyChanged(nameof(CanIncreaseImageTextSize));
        OnPropertyChanged(nameof(SizeNotice));
        OnPropertyChanged(nameof(HasSizeNotice));
    }

    private void RaiseEngineAndModelProperties()
    {
        OnPropertyChanged(nameof(EffectiveActiveModel));
        OnPropertyChanged(nameof(ActiveEngineDisplayName));
        OnPropertyChanged(nameof(ActiveEngineIconGlyph));
        OnPropertyChanged(nameof(HasModelChoices));
        OnPropertyChanged(nameof(ActiveModelDisplayName));
        OnPropertyChanged(nameof(CanMakeActiveDefault));
        OnPropertyChanged(nameof(SupportsVisionForCurrentSelection));
        OnPropertyChanged(nameof(ShowVisionAssistToggle));
        OnPropertyChanged(nameof(CanUseVisionNow));
        OnPropertyChanged(nameof(EngineChoices));
        OnPropertyChanged(nameof(ModelChoices));
        OnPropertyChanged(nameof(RetranslateImageTooltip));
        OnPropertyChanged(nameof(RetranslateParagraphTooltip));
        OnPropertyChanged(nameof(StatusSummary));
    }

    public void RefreshLocalization()
    {
        OnPropertyChanged(string.Empty);
    }

    public void MakeActiveEngineDefault()
    {
        if (!CanMakeActiveDefault)
        {
            return;
        }

        var chosenModel = EffectiveActiveModel;
        _defaultEngine = _activeEngine;
        _engineSettingsSnapshot = _engineSettingsSnapshot.WithModel(_activeEngine, chosenModel);
        _activeModelOverride = null;
        RaiseEngineAndModelProperties();
        MakeDefaultRequested?.Invoke(_activeEngine, chosenModel);
    }

    public void RequestOpenEngineSettings(EngineKind kind) => OpenEngineSettingsRequested?.Invoke(kind);

    public async Task SwitchEngineAsync(EngineKind engine, bool replaceEditedTranslations = false, CancellationToken ct = default)
    {
        if (!CanSwitchEngineOrModel)
        {
            return;
        }

        if (_configuredEngines is not null && !_configuredEngines.Contains(engine))
        {
            OpenEngineSettingsRequested?.Invoke(engine);
            return;
        }

        var unchanged = _activeEngine == engine && _activeModelOverride is null;
        if (unchanged && !HasFailedParagraphs)
        {
            return;
        }

        CancelActiveTranslation();
        _activeEngine = engine;
        _activeModelOverride = null;
        VisionFallbackNotice = null;
        ActionError = null;
        RaiseEngineAndModelProperties();
        UpdateRetainedSnapshotIfCurrentIsRetained();

        if (IsImageTranslateMode && Paragraphs.Count > 0 && HasOriginalText)
        {
            await RetranslateAllForSwitchAsync(replaceEditedTranslations, ct);
        }
    }

    public async Task SwitchModelAsync(string modelId, bool replaceEditedTranslations = false, CancellationToken ct = default)
    {
        if (!CanSwitchEngineOrModel || !_activeEngine.IsAi())
        {
            return;
        }

        var normalized = modelId?.Trim() ?? string.Empty;
        var currentEffective = ModelCatalog.EffectiveModelId(_activeEngine, EffectiveActiveModel);
        var nextEffective = ModelCatalog.EffectiveModelId(_activeEngine, normalized);
        if (string.Equals(currentEffective, nextEffective, StringComparison.OrdinalIgnoreCase) && !HasFailedParagraphs)
        {
            return;
        }

        var savedEffective = ModelCatalog.EffectiveModelId(_activeEngine, _engineSettingsSnapshot.GetModel(_activeEngine));
        CancelActiveTranslation();
        _activeModelOverride = string.Equals(savedEffective, nextEffective, StringComparison.OrdinalIgnoreCase)
            ? null
            : normalized;
        VisionFallbackNotice = null;
        ActionError = null;
        RaiseEngineAndModelProperties();
        UpdateRetainedSnapshotIfCurrentIsRetained();

        if (IsImageTranslateMode && Paragraphs.Count > 0 && HasOriginalText)
        {
            await RetranslateAllForSwitchAsync(replaceEditedTranslations, ct);
        }
    }

    public async Task ToggleVisionAssistAsync(bool enabled, bool replaceEditedTranslations = false, CancellationToken ct = default)
    {
        if (_useVisionAssist == enabled)
        {
            return;
        }

        UseVisionAssist = enabled;
        VisionFallbackNotice = null;
        ActionError = null;
        VisionAssistChanged?.Invoke(enabled);
        UpdateRetainedSnapshotIfCurrentIsRetained();

        if (IsImageTranslateMode && SupportsVisionForCurrentSelection && Paragraphs.Count > 0 && HasOriginalText && CanSwitchEngineOrModel)
        {
            CancelActiveTranslation();
            await RetranslateAllForSwitchAsync(replaceEditedTranslations, ct);
        }
    }

    private async Task RetranslateAllForSwitchAsync(bool replaceEditedTranslations, CancellationToken ct)
    {
        var selectedRows = Paragraphs
            .Where(row => replaceEditedTranslations || !row.IsTranslationEdited)
            .ToList();
        if (selectedRows.Count == 0)
        {
            return;
        }

        var allowedIndices = selectedRows.Select(row => row.Index).ToHashSet();
        SelectedText = string.Empty;
        ActionError = null;
        foreach (var row in selectedRows)
        {
            row.ErrorMessage = null;
            if (ImageLanguage.IsLiteral(row.SourceText))
            {
                row.TranslatedText = row.SourceText;
                row.IsTranslationEdited = false;
                row.IsPending = false;
            }
            else
            {
                row.IsPending = true;
            }
        }

        await TranslatePendingParagraphsAsync(ct, bypassCacheReads: true, allowedIndices: allowedIndices);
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
                if (_isRunningVisionBatch)
                {
                    return UIStrings.Image.VisionReading(ActiveEngineDisplayName);
                }

                return UIStrings.Image.TranslatingBlocks(done, total);
            }

            if (failed > 0)
            {
                var summary = UIStrings.Image.Failed(failed, total);
                var detail = Paragraphs
                    .Select(p => p.ErrorMessage?.Trim())
                    .FirstOrDefault(m => !string.IsNullOrWhiteSpace(m) &&
                                         !string.Equals(m, UIStrings.Errors.Incomplete, StringComparison.Ordinal));
                return string.IsNullOrEmpty(detail) ? summary : $"{summary} · {detail}";
            }

            if (!string.IsNullOrWhiteSpace(_visionFallbackNotice))
            {
                return $"{UIStrings.Image.TranslatedBlocks(done)} · {_visionFallbackNotice}";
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
        try { _selectionCts?.Cancel(); } catch (ObjectDisposedException) { }
        _selectionCts = null;
        _actionError = null;
        Interlocked.Increment(ref _documentGeneration);
        var prevDoc = Interlocked.Exchange(ref _activeDocumentCts, null);
        if (prevDoc is not null)
        {
            try { prevDoc.Cancel(); } catch (ObjectDisposedException) { }
        }

        var prevPara = Interlocked.Exchange(ref _activeParagraphCts, null);
        if (prevPara is not null)
        {
            try { prevPara.Cancel(); } catch (ObjectDisposedException) { }
        }

        var clearedPending = false;
        RunOnUi(() =>
        {
            foreach (var row in Paragraphs)
            {
                if (row.IsPending)
                {
                    row.IsPending = false;
                    clearedPending = true;
                }
            }
        });

        if (_isTranslatingDocument || _isRunningVisionBatch || clearedPending)
        {
            _isTranslatingDocument = false;
            _isRunningVisionBatch = false;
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
        Interlocked.Increment(ref _documentVersion);
        _readingImage = false;
        OnPropertyChanged(nameof(ReadingImage));

        // WHY: ViewMode changes save edits. Detach the outgoing capture before swapping in a clipboard image.
        IsCurrentDocumentRetained = false;
        _originalBitmap = bitmap;
        _cachedVisionPayload = null;
        VisionFallbackNotice = null;
        _immutableOriginalHashPixels = TranslatedImageRenderer.ExtractBgraPixels(bitmap, out var pxW, out var pxH, out _);
        _sampledStyles = TranslatedImageRenderer.SampleStylesOffThread(_immutableOriginalHashPixels, pxW, pxH, ocrParagraphs);

        Mode = mode;
        ViewMode = mode == ImageCaptureMode.CaptureText
            ? ImageViewMode.CaptureImage
            : _preferredTranslateViewMode;
        ResetDocumentActions();

        var useDeferredAsync = mode == ImageCaptureMode.ImageTranslate &&
                               pretranslated is null &&
                               (deferTranslation || _translateBatchAsync is not null || TranslateBatchWithModelAsync is not null || TranslateImageVisionAsync is not null);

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
            _placedTexts = [];
            TranslatedBitmap = null;
            OnPropertyChanged(nameof(PlacedTexts));
            OnPropertyChanged(nameof(SizeNotice));
            OnPropertyChanged(nameof(HasSizeNotice));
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

    public async Task TranslatePendingParagraphsAsync(
        CancellationToken externalCt = default,
        bool bypassCacheReads = false,
        IReadOnlySet<int>? allowedIndices = null)
    {
        if (_mode != ImageCaptureMode.ImageTranslate || Paragraphs.Count == 0)
        {
            return;
        }

        var pendingIndices = new List<int>();
        var requests = new List<TranslationRequest>();
        for (var i = 0; i < Paragraphs.Count; i++)
        {
            if (allowedIndices is not null && !allowedIndices.Contains(i))
            {
                continue;
            }

            var row = Paragraphs[i];
            // WHY: Preserve manually edited translations (including edited literals or manually cleared cells)
            // unless the caller explicitly authorized overwriting this row via allowedIndices.
            if (allowedIndices is null && row.IsTranslationEdited)
            {
                continue;
            }

            if (ImageLanguage.IsLiteral(row.SourceText))
            {
                row.TranslatedText = row.SourceText;
                row.IsTranslationEdited = false;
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
        var token = cts.Token;
        var prev = Interlocked.Exchange(ref _activeDocumentCts, cts);
        if (prev is not null)
        {
            try { prev.Cancel(); } catch (ObjectDisposedException) { }
        }

        var activeEngine = _activeEngine;
        var modelOverride = _activeModelOverride;
        var useVision = TranslateImageVisionAsync is not null && CanUseVisionNow;
        List<ImageParagraphInput>? visionInputs = null;
        if (useVision)
        {
            visionInputs = new List<ImageParagraphInput>(pendingIndices.Count);
            for (var k = 0; k < pendingIndices.Count; k++)
            {
                var row = Paragraphs[pendingIndices[k]];
                visionInputs.Add(new ImageParagraphInput(
                    row.Index,
                    row.SourceText,
                    row.Paragraph.Bounds,
                    requests[k].TargetLanguage,
                    row.IsSourceCorrected));
            }
        }

        _isTranslatingDocument = true;
        _isRunningVisionBatch = useVision;
        VisionFallbackNotice = null;
        // WHY: Persist pending rows to Last Screenshot before awaiting so closing mid-retranslation still offers Resume/Retry on F7.
        UpdateRetainedSnapshotIfCurrentIsRetained();
        OnPropertyChanged(nameof(IsTranslatingDocument));
        RefreshStatus();

        Exception? batchFailure = null;
        try
        {
            var remainingPendingIndices = pendingIndices;
            var remainingRequests = requests;

            if (useVision && visionInputs is not null && TranslateImageVisionAsync is not null)
            {
                try
                {
                    var visionPayload = _cachedVisionPayload;
                    if (visionPayload is null)
                    {
                        var bmp = _originalBitmap;
                        visionPayload = bmp.IsFrozen
                            ? await Task.Run(() => TranslatedImageRenderer.EncodeForVision(bmp), token)
                            : TranslatedImageRenderer.EncodeForVision(bmp);
                        if (generation == Volatile.Read(ref _documentGeneration) && !token.IsCancellationRequested)
                        {
                            _cachedVisionPayload = visionPayload;
                        }
                    }

                    if (generation != Volatile.Read(ref _documentGeneration) || token.IsCancellationRequested)
                    {
                        return;
                    }

                    _visionEngineRequestCount++;
                    var visionResults = await TranslateImageVisionAsync(
                        visionPayload,
                        visionInputs,
                        activeEngine,
                        modelOverride,
                        token);

                    if (generation != Volatile.Read(ref _documentGeneration) || token.IsCancellationRequested)
                    {
                        return;
                    }

                    var answered = ApplyVisionAnswersOnUi(generation, visionResults);
                    if (answered.Count > 0)
                    {
                        var nextIndices = new List<int>(remainingPendingIndices.Count);
                        var nextRequests = new List<TranslationRequest>(remainingRequests.Count);
                        for (var k = 0; k < remainingPendingIndices.Count; k++)
                        {
                            if (!answered.Contains(remainingPendingIndices[k]))
                            {
                                nextIndices.Add(remainingPendingIndices[k]);
                                nextRequests.Add(remainingRequests[k]);
                            }
                        }

                        remainingPendingIndices = nextIndices;
                        remainingRequests = nextRequests;
                    }
                }
                catch (OperationCanceledException)
                {
                    return;
                }
                catch (EngineException ex) when (ImageVisionProtocol.IsLikelyVisionUnsupportedError(ex))
                {
                    if (generation == Volatile.Read(ref _documentGeneration))
                    {
                        RunOnUi(() =>
                        {
                            if (generation == Volatile.Read(ref _documentGeneration))
                            {
                                VisionFallbackNotice = UIStrings.Image.VisionFallbackNote(UIStrings.Engines.Name(activeEngine.ToWireId()));
                            }
                        });
                    }
                }
                catch (Exception ex) when (ex is not EngineException)
                {
                    // WHY: Local bitmap encoding failures should fall back to text-only translation instead of locking rows pending.
                    if (generation == Volatile.Read(ref _documentGeneration))
                    {
                        RunOnUi(() =>
                        {
                            if (generation == Volatile.Read(ref _documentGeneration))
                            {
                                VisionFallbackNotice = UIStrings.Image.VisionFallbackNote(UIStrings.Engines.Name(activeEngine.ToWireId()));
                            }
                        });
                    }
                }
                finally
                {
                    if (generation == Volatile.Read(ref _documentGeneration))
                    {
                        RunOnUi(() =>
                        {
                            if (generation == Volatile.Read(ref _documentGeneration) && _isRunningVisionBatch)
                            {
                                _isRunningVisionBatch = false;
                                RefreshStatus();
                            }
                        });
                    }
                }
            }

            if (remainingRequests.Count > 0)
            {
                var effectiveBypassCache = bypassCacheReads || !string.IsNullOrEmpty(modelOverride);
                if (TranslateBatchWithModelAsync is not null)
                {
                    _paragraphEngineRequestCount++;
                    await foreach (var answer in TranslateBatchWithModelAsync(remainingRequests, activeEngine, modelOverride, effectiveBypassCache, token))
                    {
                        if (generation != Volatile.Read(ref _documentGeneration) || token.IsCancellationRequested)
                        {
                            return;
                        }

                        if (answer.Index < 0 || answer.Index >= remainingPendingIndices.Count)
                        {
                            continue;
                        }

                        var rowIndex = remainingPendingIndices[answer.Index];
                        ApplyProgressiveAnswerOnUi(generation, rowIndex, answer.Text);
                    }
                }
                else if (_translateBatchAsync is not null)
                {
                    _paragraphEngineRequestCount++;
                    await foreach (var answer in _translateBatchAsync(remainingRequests, activeEngine, effectiveBypassCache, token))
                    {
                        if (generation != Volatile.Read(ref _documentGeneration) || token.IsCancellationRequested)
                        {
                            return;
                        }

                        if (answer.Index < 0 || answer.Index >= remainingPendingIndices.Count)
                        {
                            continue;
                        }

                        var rowIndex = remainingPendingIndices[answer.Index];
                        ApplyProgressiveAnswerOnUi(generation, rowIndex, answer.Text);
                    }
                }
                else
                {
                    for (var reqIdx = 0; reqIdx < remainingRequests.Count; reqIdx++)
                    {
                        token.ThrowIfCancellationRequested();
                        if (generation != Volatile.Read(ref _documentGeneration))
                        {
                            return;
                        }

                        var req = remainingRequests[reqIdx];
                        var rowIndex = remainingPendingIndices[reqIdx];
                        _paragraphEngineRequestCount++;
                        var translated = TranslateSingleWithModelAsync is not null
                            ? await TranslateSingleWithModelAsync(req.Text, req.TargetLanguage, activeEngine, modelOverride, effectiveBypassCache, token)
                            : await _translateSingleParagraphAsync(req.Text, req.TargetLanguage, activeEngine, effectiveBypassCache, token);
                        ApplyProgressiveAnswerOnUi(generation, rowIndex, translated);
                    }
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
                    _isRunningVisionBatch = false;
                    RepaintTranslatedBitmap();
                    UpdateRetainedSnapshotIfCurrentIsRetained();
                    OnPropertyChanged(nameof(IsTranslatingDocument));
                    RefreshStatus();
                    OnPropertyChanged(nameof(FullTranslatedTranscript));
                });
            }
        }
    }

    private HashSet<int> ApplyVisionAnswersOnUi(int expectedGeneration, IReadOnlyList<ImageParagraphTranslation> answers)
    {
        var answered = new HashSet<int>();
        RunOnUi(() =>
        {
            if (expectedGeneration != Volatile.Read(ref _documentGeneration))
            {
                return;
            }

            var sourceChanged = false;
            foreach (var item in answers)
            {
                if (item.Index < 0 || item.Index >= Paragraphs.Count || string.IsNullOrWhiteSpace(item.TranslatedText))
                {
                    continue;
                }

                var row = Paragraphs[item.Index];
                if (!string.IsNullOrWhiteSpace(item.CorrectedSourceText))
                {
                    var before = row.SourceText;
                    row.ApplyVisionSourceCorrection(item.CorrectedSourceText);
                    if (!string.Equals(before, row.SourceText, StringComparison.Ordinal))
                    {
                        sourceChanged = true;
                    }
                }

                row.TranslatedText = item.TranslatedText;
                row.IsTranslationEdited = false;
                row.IsPending = false;
                row.ErrorMessage = null;
                answered.Add(item.Index);
            }

            if (answered.Count > 0)
            {
                RepaintTranslatedBitmap();
                UpdateRetainedSnapshotIfCurrentIsRetained();
                RefreshStatus();
                if (sourceChanged)
                {
                    OnPropertyChanged(nameof(FullOriginalTranscript));
                }
                OnPropertyChanged(nameof(FullTranslatedTranscript));
            }
        });
        return answered;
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
            row.IsTranslationEdited = false;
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

    public async Task RetryFailedParagraphsAsync(bool replaceEditedTranslations = true, CancellationToken ct = default)
    {
        if (!IsImageTranslateMode || _readingImage || IsTranslating || _selectionCts is not null)
        {
            return;
        }

        ActionError = null;
        var failedIndices = new HashSet<int>();
        foreach (var row in Paragraphs)
        {
            if (row.ErrorMessage is null) continue;
            if (row.IsTranslationEdited && !replaceEditedTranslations)
            {
                row.ErrorMessage = null;
                continue;
            }

            failedIndices.Add(row.Index);
        }

        if (failedIndices.Count == 0)
        {
            UpdateRetainedSnapshotIfCurrentIsRetained();
            RefreshStatus();
            return;
        }

        await TranslatePendingParagraphsAsync(ct, bypassCacheReads: true, allowedIndices: failedIndices);
    }

    public async Task TranslateActiveSelectionAsync(CancellationToken ct = default)
    {
        if (!ShowTranslationAction || !CanTranslate) return;
        ActionError = null;
        if (!HasSelection)
        {
            if (IsCaptureTextMode) await UpgradeToImageTranslateAsync(ct);
            else await RetryFailedParagraphsAsync(replaceEditedTranslations: true, ct);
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
            var bypassCache = !string.IsNullOrEmpty(_activeModelOverride);
            var translation = TranslateSingleWithModelAsync is not null
                ? await TranslateSingleWithModelAsync(trimmed, target, _activeEngine, _activeModelOverride, bypassCache, request.Token)
                : await _translateSingleParagraphAsync(trimmed, target, _activeEngine, bypassCache, request.Token);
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

    // WHY: Work from the corrected transcript. Reading the image again would discard source corrections.
    public async Task RetranslateImageAsync(bool replaceEditedTranslations = false, CancellationToken ct = default)
    {
        if (!CanRetranslateImage)
        {
            return;
        }

        var selectedRows = Paragraphs
            .Where(row => replaceEditedTranslations || !row.IsTranslationEdited)
            .ToList();
        if (selectedRows.Count == 0)
        {
            return;
        }

        var allowedIndices = selectedRows.Select(row => row.Index).ToHashSet();
        SelectedText = string.Empty;
        ActionError = null;
        foreach (var row in selectedRows)
        {
            row.ErrorMessage = null;
            if (ImageLanguage.IsLiteral(row.SourceText))
            {
                row.TranslatedText = row.SourceText;
                row.IsTranslationEdited = false;
                row.IsPending = false;
            }
            else
            {
                // WHY: Keep IsTranslationEdited intact until a fresh translation succeeds so a failed retranslation does not strip edit protection.
                row.IsPending = true;
            }
        }

        await TranslatePendingParagraphsAsync(ct, bypassCacheReads: true, allowedIndices: allowedIndices);
    }

    public async Task RetranslateParagraphAsync(int paragraphIndex, bool replaceEditedTranslation = false, CancellationToken ct = default)
    {
        if (!CanRetranslateAnyParagraph || paragraphIndex < 0 || paragraphIndex >= Paragraphs.Count)
        {
            return;
        }

        var row = Paragraphs[paragraphIndex];
        if (string.IsNullOrWhiteSpace(row.SourceText))
        {
            return;
        }

        if (row.IsTranslationEdited && !replaceEditedTranslation)
        {
            return;
        }

        await UpdateSourceParagraphAndRetranslateAsync(paragraphIndex, row.SourceText, ct);
    }

    public async Task UpdateSourceParagraphAndRetranslateAsync(int paragraphIndex, string updatedSource, CancellationToken ct = default)
    {
        if (paragraphIndex < 0 || paragraphIndex >= Paragraphs.Count || string.IsNullOrWhiteSpace(updatedSource))
        {
            return;
        }

        var row = Paragraphs[paragraphIndex];
        if (IsTranslating || _readingImage || _selectionCts is not null) return;
        var generation = Volatile.Read(ref _documentGeneration);
        row.SourceText = updatedSource.Trim();
        row.ErrorMessage = null;

        if (ImageLanguage.IsLiteral(row.SourceText))
        {
            row.TranslatedText = row.SourceText;
            row.IsTranslationEdited = false;
            row.IsPending = false;
        }
        else
        {
            var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            var token = cts.Token;
            var prev = Interlocked.Exchange(ref _activeParagraphCts, cts);
            if (prev is not null)
            {
                try { prev.Cancel(); } catch (ObjectDisposedException) { }
            }

            row.IsPending = true;
            UpdateRetainedSnapshotIfCurrentIsRetained();
            RefreshStatus();
            try
            {
                var target = TargetLanguageRule.Analyze(row.SourceText).Target;
                _paragraphEngineRequestCount++;
                var text = row.SourceText;
                var translated = TranslateSingleWithModelAsync is not null
                    ? await TranslateSingleWithModelAsync(text, target, _activeEngine, _activeModelOverride, true, token)
                    : await _translateSingleParagraphAsync(text, target, _activeEngine, true, token);
                if (generation == Volatile.Read(ref _documentGeneration) && !token.IsCancellationRequested && text == row.SourceText)
                {
                    row.TranslatedText = translated;
                    row.IsTranslationEdited = false;
                }
            }
            catch (OperationCanceledException) when (token.IsCancellationRequested)
            {
                if (generation == Volatile.Read(ref _documentGeneration))
                {
                    row.ErrorMessage = UIStrings.Errors.Incomplete;
                }
            }
            catch (Exception)
            {
                if (generation == Volatile.Read(ref _documentGeneration))
                {
                    row.ErrorMessage = UIStrings.Errors.Incomplete;
                }
            }
            finally
            {
                Interlocked.CompareExchange(ref _activeParagraphCts, null, cts);
                cts.Dispose();
                if (generation == Volatile.Read(ref _documentGeneration))
                {
                    row.IsPending = false;
                }
            }
        }

        if (generation != Volatile.Read(ref _documentGeneration)) return;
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

        var row = Paragraphs[paragraphIndex];
        if (!string.Equals(row.TranslatedText, updatedTranslation, StringComparison.Ordinal))
        {
            row.TranslatedText = updatedTranslation;
            row.IsTranslationEdited = true;
        }
        row.ErrorMessage = null;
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
        Interlocked.Increment(ref _documentVersion);
        _readingImage = false;
        OnPropertyChanged(nameof(ReadingImage));
        IsCurrentDocumentRetained = false;
        _originalBitmap = snap.OriginalBitmap;
        _cachedVisionPayload = null;
        VisionFallbackNotice = null;
        _immutableOriginalHashPixels = TranslatedImageRenderer.ExtractBgraPixels(_originalBitmap, out _, out _, out _);
        _sampledStyles = snap.SampledStyles;
        _targetLanguage = snap.TargetLanguage;
        // WHY: A retry must use the current preference, even if this capture used a cloud engine.
        _activeModelOverride = snap.ActiveEngine == _activeEngine ? snap.ActiveModelOverride : null;
        Mode = snap.Mode;
        ViewMode = snap.ViewMode;
        ResetDocumentActions();
        RaiseEngineAndModelProperties();

        Paragraphs.Clear();
        for (var i = 0; i < snap.Blocks.Count; i++)
        {
            var b = snap.Blocks[i];
            var isManualSourceEdit = snap.CorrectedSourceIndices is not null
                ? snap.CorrectedSourceIndices.Contains(i)
                : !string.Equals(b.SourceText, b.Paragraph.Text, StringComparison.Ordinal);
            var baselineSource = isManualSourceEdit ? b.Paragraph.Text : b.SourceText;
            Paragraphs.Add(new EditableParagraphRow(i, b.Paragraph, b.SourceText, b.TranslatedText ?? string.Empty, baselineSource)
            {
                // WHY: The saved request no longer exists. Let the user explicitly retry unfinished rows.
                ErrorMessage = b.IsPending ? UIStrings.Errors.Incomplete : b.ErrorMessage,
                IsTranslationEdited = snap.EditedTranslationIndices?.Contains(i) == true
            });
        }

        var needsRepaint = snap.Mode == ImageCaptureMode.ImageTranslate &&
                           (snap.TranslatedBitmap is null || snap.RenderedTextSize != _imageTextSize || snap.Placements is null);
        if (needsRepaint)
        {
            RepaintTranslatedBitmap();
        }
        else
        {
            _placedTexts = snap.Placements ?? [];
            TranslatedBitmap = snap.TranslatedBitmap;
            OnPropertyChanged(nameof(PlacedTexts));
        }
        IsCurrentDocumentRetained = true;
        if (needsRepaint)
        {
            UpdateRetainedSnapshotIfCurrentIsRetained();
        }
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
            r.ErrorMessage,
            r.IsSourceCorrected)).ToList();

        var rendered = TranslatedImageRenderer.Render(_originalBitmap, blocks, _sampledStyles, _imageTextSize);
        _sampledStyles = rendered.SampledStyles;
        _placedTexts = rendered.PlacedTexts;
        TranslatedBitmap = rendered.Image;
        OnPropertyChanged(nameof(PlacedTexts));
        OnPropertyChanged(nameof(CanResizeImageText));
        OnPropertyChanged(nameof(CanDecreaseImageTextSize));
        OnPropertyChanged(nameof(CanIncreaseImageTextSize));
        OnPropertyChanged(nameof(SizeNotice));
        OnPropertyChanged(nameof(HasSizeNotice));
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

        var editedIndices = Paragraphs
            .Where(p => p.IsTranslationEdited)
            .Select(p => p.Index)
            .ToHashSet();

        var correctedSourceIndices = Paragraphs
            .Where(p => p.IsSourceCorrected)
            .Select(p => p.Index)
            .ToHashSet();

        _screenshots.Replace(new RetainedScreenshotSnapshot(
            _originalBitmap,
            _mode,
            _viewMode,
            blocks,
            _sampledStyles,
            _translatedBitmap,
            _targetLanguage,
            _activeEngine,
            editedIndices.Count > 0 ? editedIndices : null,
            _activeModelOverride,
            correctedSourceIndices,
            _placedTexts,
            _imageTextSize));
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
        OnPropertyChanged(nameof(CanResizeImageText));
        OnPropertyChanged(nameof(CanDecreaseImageTextSize));
        OnPropertyChanged(nameof(CanIncreaseImageTextSize));
        OnPropertyChanged(nameof(SizeNotice));
        OnPropertyChanged(nameof(HasSizeNotice));
    }
}
