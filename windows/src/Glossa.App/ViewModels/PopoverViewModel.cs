using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.App.ViewModels;

public enum PopoverPhase
{
    EmptyDraft,
    Loading,
    Streaming,
    Result,
    FallbackResult,
    Error
}

public enum PopoverErrorActionKind
{
    None,
    OpenEngineSettings,
    DownloadLanguagePacks,
    CaptureScreenRegion,
    TryEnglish
}

public sealed record EngineChipItem(
    EngineKind Kind,
    string Label,
    bool IsSelected,
    bool IsDefault,
    bool IsConfigured = true)
{
    public string CompactLabel => Kind switch
    {
        EngineKind.OnDevice => UIStrings.Text("Offline", "离线"),
        EngineKind.ClaudeCode => "Claude",
        EngineKind.GoogleCloud => "Google",
        EngineKind.ApiKey => "API",
        _ => UIStrings.Engines.Name(Kind.ToWireId())
    };

    public string Tooltip => IsConfigured
        ? Label
        : $"{Label} · {UIStrings.Text("Needs setup", "待配置")}";

    public double ChipOpacity => IsConfigured || IsSelected ? 1.0 : 0.68;
}

public sealed class PopoverViewModel : ObservableObject
{
    public const double SplitLayoutThreshold = 640.0;

    private PopoverPhase _phase = PopoverPhase.Result;
    private bool _isEditableMode;
    private bool _isPinned;
    private double _windowWidth = 432.0;
    private ReadingSize _textSize = ReadingSize.Automatic;
    private double _adaptiveScale = 1.0;
    private double? _lastDraftFit;
    private string _sourceText = string.Empty;
    private string _draftText = string.Empty;
    private (int Start, int Length)? _focusRange;
    private (int Start, int Length)? _targetFocusRange;
    private string _fullSentenceText = string.Empty;
    private string _fullSentenceTranslation = string.Empty;
    private (int Start, int Length)? _savedFocusRange;
    private (int Start, int Length)? _savedTargetFocusRange;
    private bool _isLookingUpFocusedWord;

    private static readonly Dictionary<string, string> MenuCommandMeaningsZh = new(StringComparer.OrdinalIgnoreCase)
    {
        ["open"] = "打开",
        ["save"] = "保存",
        ["file"] = "文件",
        ["edit"] = "编辑",
        ["view"] = "视图",
        ["window"] = "窗口",
        ["help"] = "帮助",
        ["run"] = "运行",
        ["build"] = "构建",
        ["find"] = "查找",
        ["replace"] = "替换",
        ["copy"] = "复制",
        ["paste"] = "粘贴",
        ["cut"] = "剪切",
        ["close"] = "关闭",
        ["quit"] = "退出",
        ["exit"] = "退出",
        ["settings"] = "设置",
        ["preferences"] = "偏好设置",
        ["commit"] = "提交",
        ["push"] = "推送",
        ["pull"] = "拉取",
        ["merge"] = "合并",
        ["branch"] = "分支",
    };

    private string _translationText = string.Empty;
    private string? _offlinePreviewNote;
    private string? _fallbackNotice;
    private string? _captureNotice;
    private string? _pasteTargetName;
    private string? _pasteBackFailedNotice;
    private bool _isPastingBack;
    private string? _errorMessage;
    private string? _errorActionLabel;
    private PopoverErrorActionKind _errorActionKind;
    private string? _selectedSourcePhrase;
    private string? _selectedTranslationPhrase;
    private string? _activeLookupContextSentence;
    private bool _isCapturingText;
    private bool _isSlowRemoteRequest;
    private bool _isOfflineEngineReady = true;
    private IReadOnlySet<EngineKind>? _configuredEngines;
    private IReadOnlyList<string> _recentTargets = ["zh-Hans", "en"];

    private string? _pickedSourceLanguage;
    private string? _pickedTargetLanguage;
    private string? _detectedSourceLanguage;
    private string? _detectedSourceLanguageCode;
    private string _targetLanguage = "zh-Hans";
    private string? _committedDetectedSourceLanguage;
    private string? _committedDetectedSourceLanguageCode;
    private string _committedTargetLanguage = "zh-Hans";
    private EngineKind? _completedFallbackEngine;
    private string? _completedFallbackNotice;

    private EngineKind _activeEngine = EngineKind.OnDevice;
    private EngineKind _requestedEngine = EngineKind.OnDevice;
    private EngineKind _defaultEngine = EngineKind.OnDevice;

    private bool _isOriginalCopied;
    private bool _isTranslationCopied;
    private bool _isCommandMeaningCopied;
    private bool _isReadingOriginal;
    private bool _isReadingTranslation;

    public event Action? DraftSuperseded;
    public event Action<string>? StreamPieceAppended;
    public event Action? StreamReset;
    public event Action<bool>? FocusableModeChanged;
    public event Action<PopoverErrorActionKind>? ErrorActionRequested;
    public event Action<string, string?, string, EngineKind, bool, bool>? RetranslateRequested;
    public event Action<EngineKind>? MakeDefaultRequested;
    public event Action<string>? TargetLanguagePicked;
    public event Action<ReadingSize>? TextSizeChanged;
    public event Action<string>? PasteBackRequested;

    public PopoverPhase Phase
    {
        get => _phase;
        set
        {
            if (value == PopoverPhase.FallbackResult && HasFallbackNotice)
            {
                _completedFallbackEngine = _activeEngine;
                _completedFallbackNotice = _fallbackNotice;
            }

            if (SetProperty(ref _phase, value))
            {
                RaisePhaseProperties();
            }
        }
    }

    public bool IsEditableMode
    {
        get => _isEditableMode;
        set
        {
            if (SetProperty(ref _isEditableMode, value))
            {
                CaptureNotice = null;
                OnPropertyChanged(nameof(IsNonActivatingLookup));
                OnPropertyChanged(nameof(CanReadOriginal));
                OnPropertyChanged(nameof(CanRetranslate));
                OnPropertyChanged(nameof(IsDraftEmptyHintVisible));
                OnPropertyChanged(nameof(IsDraftHelpVisible));
                OnPropertyChanged(nameof(IsPasteBackReady));
                OnPropertyChanged(nameof(SubmitLabel));
                OnPropertyChanged(nameof(HasWordLookupChip));
                OnPropertyChanged(nameof(ShowTextSizeControls));
                OnPropertyChanged(nameof(IsInlineTextSizeVisible));
                OnPropertyChanged(nameof(IsCompactTextSizeVisible));
                FocusableModeChanged?.Invoke(value);
            }
        }
    }

    // WHY: A lookup must leave keyboard input in the application under the pointer.
    public bool IsNonActivatingLookup => !_isEditableMode;

    public bool IsPinned
    {
        get => _isPinned;
        set => SetProperty(ref _isPinned, value);
    }

    public double WindowWidth
    {
        get => _windowWidth;
        set
        {
            var sideBySide = IsTwoPaneLayout;
            var inlineSize = IsInlineTextSizeVisible;
            if (SetProperty(ref _windowWidth, value))
            {
                if (sideBySide != IsTwoPaneLayout)
                {
                    OnPropertyChanged(nameof(IsTwoPaneLayout));
                    OnPropertyChanged(nameof(IsSingleColumnLayout));
                }

                if (inlineSize != IsInlineTextSizeVisible)
                {
                    OnPropertyChanged(nameof(IsInlineTextSizeVisible));
                    OnPropertyChanged(nameof(IsCompactTextSizeVisible));
                }
            }
        }
    }

    public bool IsTwoPaneLayout => _windowWidth >= SplitLayoutThreshold;
    public bool IsSingleColumnLayout => !IsTwoPaneLayout;

    public ReadingSize TextSize
    {
        get => _textSize;
        set => SetTextSize(value);
    }

    public bool ShowTextSizeControls => !string.IsNullOrEmpty(_sourceText) || _isEditableMode;
    public bool IsInlineTextSizeVisible => ShowTextSizeControls && _windowWidth >= 520.0;
    public bool IsCompactTextSizeVisible => ShowTextSizeControls && !IsInlineTextSizeVisible;
    public bool CanDecreaseTextSize => _textSize.CanDecrease;
    public bool CanIncreaseTextSize => _textSize.CanIncrease;
    public bool IsTextSizeAuto => _textSize.IsAutomatic;
    public string TextSizeDisplay => _textSize.IsAutomatic ? UIStrings.Popover.TextSizeAuto : $"{_textSize.Percent}%";
    public string TextSizeTitle => UIStrings.Popover.TextSize;
    public string TextSizeMenuHeader => $"{UIStrings.Popover.TextSize} · {TextSizeDisplay}";
    public string SmallerTextTooltip => UIStrings.Popover.SmallerText;
    public string LargerTextTooltip => UIStrings.Popover.LargerText;
    public string ResetTextSizeTooltip => UIStrings.Popover.ResetTextSize;

    public double AdaptiveScale => _adaptiveScale;
    public double EffectiveFontScale => _adaptiveScale * _textSize.Scale;
    public double SourceFontSize => Math.Round(14.0 * EffectiveFontScale, 1);
    public double SourceLineHeight => Math.Round(21.0 * EffectiveFontScale, 1);
    public double DraftFontSize => Math.Round(14.0 * EffectiveFontScale, 1);
    public double DraftPlaceholderFontSize => Math.Round(13.0 * EffectiveFontScale, 1);
    public double TranslationFontSize => Math.Round(15.0 * EffectiveFontScale, 1);
    public double TranslationLineHeight => Math.Round(22.0 * EffectiveFontScale, 1);

    public void SetInitialTextSize(ReadingSize size)
    {
        _textSize = size;
        RaiseTextSizeProperties();
    }

    public void SetTextSize(ReadingSize size)
    {
        if (_textSize == size)
        {
            return;
        }

        _textSize = size;
        RaiseTextSizeProperties();
        TextSizeChanged?.Invoke(size);
    }

    public void DecreaseTextSize() => SetTextSize(_textSize.Stepped(-ReadingSize.StepPercent));
    public void IncreaseTextSize() => SetTextSize(_textSize.Stepped(ReadingSize.StepPercent));
    public void ResetTextSize() => SetTextSize(ReadingSize.Automatic);

    public void UpdateAdaptiveScale(
        double availablePaneHeight,
        bool isManualHeight,
        Func<string, double, double, double, double> measureTextHeight)
    {
        var isCompleted = Phase is PopoverPhase.Result or PopoverPhase.FallbackResult;
        var isActivelyEditing = IsEditableMode &&
                                (!isCompleted || !string.Equals(DraftText.Trim(), SourceText.Trim(), StringComparison.Ordinal));
        var activeSource = IsEditableMode ? DraftText : SourceText;
        var hasNotice = HasFallbackNotice || HasOfflinePreview || HasCaptureNotice || HasPasteBackFailedNotice || HasCommandMeaning || HasUnchangedTermNotice;
        var rawHeight = (IsTwoPaneLayout || isManualHeight) ? availablePaneHeight : 0.0;
        var effectiveHeight = hasNotice && rawHeight > 52.0 ? rawHeight - 52.0 : rawHeight;

        var fit = ReadingSize.ComputePopoverAdaptiveScale(
            panelWidth: WindowWidth,
            paneHeight: effectiveHeight,
            isSplit: IsTwoPaneLayout,
            isCompletedLookup: isCompleted,
            isActivelyEditing: isActivelyEditing,
            isDraftSurface: IsEditableMode,
            sourceText: activeSource,
            translationText: TranslationText,
            measureTextHeight: measureTextHeight);

        if (!IsEditableMode)
        {
            _lastDraftFit = null;
        }
        else if (string.IsNullOrWhiteSpace(DraftText))
        {
            _lastDraftFit = null;
        }
        else if (isActivelyEditing || !isCompleted)
        {
            if (_lastDraftFit is { } saved)
            {
                fit = Math.Min(fit, saved);
            }
        }
        else
        {
            _lastDraftFit = fit;
        }

        if (Math.Abs(_adaptiveScale - fit) > 1e-4)
        {
            _adaptiveScale = fit;
            RaiseScaledFontProperties();
        }
    }

    private void RaiseTextSizeProperties()
    {
        OnPropertyChanged(nameof(TextSize));
        OnPropertyChanged(nameof(CanDecreaseTextSize));
        OnPropertyChanged(nameof(CanIncreaseTextSize));
        OnPropertyChanged(nameof(IsTextSizeAuto));
        OnPropertyChanged(nameof(TextSizeDisplay));
        OnPropertyChanged(nameof(TextSizeMenuHeader));
        RaiseScaledFontProperties();
    }

    private void RaiseScaledFontProperties()
    {
        OnPropertyChanged(nameof(AdaptiveScale));
        OnPropertyChanged(nameof(EffectiveFontScale));
        OnPropertyChanged(nameof(SourceFontSize));
        OnPropertyChanged(nameof(SourceLineHeight));
        OnPropertyChanged(nameof(DraftFontSize));
        OnPropertyChanged(nameof(DraftPlaceholderFontSize));
        OnPropertyChanged(nameof(TranslationFontSize));
        OnPropertyChanged(nameof(TranslationLineHeight));
    }

    public string SourceText
    {
        get => _sourceText;
        set
        {
            if (SetProperty(ref _sourceText, value))
            {
                _selectedSourcePhrase = null;
                OnPropertyChanged(nameof(SelectedSourcePhrase));
                OnPropertyChanged(nameof(FocusedWord));
                OnPropertyChanged(nameof(HasWordLookupChip));
                OnPropertyChanged(nameof(WordLookupChipLabel));
                OnPropertyChanged(nameof(CanReadOriginal));
                OnPropertyChanged(nameof(CanRetranslate));
                OnPropertyChanged(nameof(IsPasteBackReady));
                OnPropertyChanged(nameof(SubmitLabel));
                OnPropertyChanged(nameof(CommandMeaning));
                OnPropertyChanged(nameof(HasCommandMeaning));
                OnPropertyChanged(nameof(HasUnchangedTermNotice));
                OnPropertyChanged(nameof(ShowTextSizeControls));
                OnPropertyChanged(nameof(IsInlineTextSizeVisible));
                OnPropertyChanged(nameof(IsCompactTextSizeVisible));
            }
        }
    }

    public string DraftText
    {
        get => _draftText;
        set
        {
            if (SetProperty(ref _draftText, value))
            {
                CaptureNotice = null;
                PasteBackFailedNotice = null;
                IsOriginalCopied = false;
                OnPropertyChanged(nameof(CanReadOriginal));
                OnPropertyChanged(nameof(CanSubmitDraft));
                OnPropertyChanged(nameof(CanRetranslate));
                OnPropertyChanged(nameof(IsPasteBackReady));
                OnPropertyChanged(nameof(SubmitLabel));
                OnPropertyChanged(nameof(IsDraftEmptyHintVisible));
                if (_isEditableMode)
                {
                    if (!string.Equals(value.Trim(), SourceText.Trim(), StringComparison.Ordinal))
                    {
                        _activeLookupContextSentence = null;
                        IsLookingUpFocusedWord = false;
                        if (_activeEngine != _requestedEngine)
                        {
                            // WHY: Changing a draft after a fallback starts a new request; display the engine that will actually receive it.
                            ActiveEngine = _requestedEngine;
                        }
                        if (Phase is PopoverPhase.Loading or PopoverPhase.Streaming or PopoverPhase.Error)
                        {
                            DraftSuperseded?.Invoke();
                            OfflinePreviewNote = null;
                            FallbackNotice = null;
                            _completedFallbackEngine = null;
                            _completedFallbackNotice = null;
                            Phase = PopoverPhase.EmptyDraft;
                            ResetTranslation(string.Empty);
                        }
                        else if (Phase == PopoverPhase.FallbackResult || HasFallbackNotice)
                        {
                            // WHY: Hide the fallback provenance while the draft diverges, but keep _completedFallback* so Esc or undo restores it.
                            FallbackNotice = null;
                            if (Phase == PopoverPhase.FallbackResult)
                            {
                                Phase = PopoverPhase.Result;
                            }
                        }

                        if (string.IsNullOrWhiteSpace(value))
                        {
                            if (_pickedSourceLanguage is null)
                            {
                                _detectedSourceLanguage = null;
                                _detectedSourceLanguageCode = null;
                                OnPropertyChanged(nameof(SourceLanguageDisplay));
                            }

                            _completedFallbackEngine = null;
                            _completedFallbackNotice = null;
                            Phase = PopoverPhase.EmptyDraft;
                            ResetTranslation(string.Empty);
                        }
                        else
                        {
                            ApplyDetectedLanguagesIfAuto(value);
                        }
                    }
                    else if (!string.IsNullOrWhiteSpace(value))
                    {
                        RestoreCommittedPresentation();
                    }
                }
            }
        }
    }

    public bool CanSubmitDraft => !_isPastingBack && !string.IsNullOrWhiteSpace(_draftText);
    public bool IsDraftHelpVisible => _isEditableMode && _phase == PopoverPhase.EmptyDraft;
    public bool IsDraftEmptyHintVisible => _isEditableMode && string.IsNullOrWhiteSpace(_draftText);

    public string? PasteTargetName
    {
        get => _pasteTargetName;
        set
        {
            var normalized = string.IsNullOrWhiteSpace(value) ? null : value.Trim();
            if (SetProperty(ref _pasteTargetName, normalized))
            {
                PasteBackFailedNotice = null;
                OnPropertyChanged(nameof(HasPasteTarget));
                OnPropertyChanged(nameof(IsPasteBackReady));
                OnPropertyChanged(nameof(SubmitLabel));
                OnPropertyChanged(nameof(SubmitTooltip));
                OnPropertyChanged(nameof(EmptyDraftHint));
            }
        }
    }

    public bool HasPasteTarget => !string.IsNullOrWhiteSpace(_pasteTargetName);

    public string? PasteBackFailedNotice
    {
        get => _pasteBackFailedNotice;
        set
        {
            if (SetProperty(ref _pasteBackFailedNotice, value))
            {
                OnPropertyChanged(nameof(HasPasteBackFailedNotice));
            }
        }
    }

    public bool HasPasteBackFailedNotice => !string.IsNullOrWhiteSpace(_pasteBackFailedNotice);

    public bool IsPastingBack
    {
        get => _isPastingBack;
        set
        {
            if (SetProperty(ref _isPastingBack, value))
            {
                OnPropertyChanged(nameof(CanSubmitDraft));
                OnPropertyChanged(nameof(IsPasteBackReady));
                OnPropertyChanged(nameof(SubmitLabel));
            }
        }
    }

    public bool IsPasteBackReady =>
        HasPasteTarget &&
        _isEditableMode &&
        !_isPastingBack &&
        _phase is PopoverPhase.Result or PopoverPhase.FallbackResult &&
        !HasOfflinePreview &&
        !string.IsNullOrWhiteSpace(_translationText) &&
        string.Equals(_draftText.Trim(), _sourceText.Trim(), StringComparison.Ordinal);

    public (int Start, int Length)? FocusRange
    {
        get => _focusRange;
        set
        {
            if (SetProperty(ref _focusRange, value))
            {
                OnPropertyChanged(nameof(FocusedWord));
                OnPropertyChanged(nameof(HasWordLookupChip));
                OnPropertyChanged(nameof(WordLookupChipLabel));
            }
        }
    }

    public (int Start, int Length)? TargetFocusRange
    {
        get => _targetFocusRange;
        set
        {
            if (SetProperty(ref _targetFocusRange, value))
            {
                OnPropertyChanged(nameof(FocusedTargetMeaning));
                OnPropertyChanged(nameof(WordLookupChipLabel));
            }
        }
    }

    public string? FocusedWord
    {
        get
        {
            if (_focusRange is not { } r || r.Start < 0 || r.Length <= 0 || r.Start + r.Length > _sourceText.Length)
            {
                return null;
            }

            return _sourceText.Substring(r.Start, r.Length);
        }
    }

    public string? FocusedTargetMeaning
    {
        get
        {
            if (_targetFocusRange is not { } r || r.Start < 0 || r.Length <= 0 || r.Start + r.Length > _translationText.Length)
            {
                return null;
            }

            return _translationText.Substring(r.Start, r.Length);
        }
    }

    public string? ActiveLookupContextSentence => _activeLookupContextSentence;

    public string? SelectedSourcePhrase
    {
        get => _selectedSourcePhrase;
        set
        {
            var normalized = string.IsNullOrWhiteSpace(value) ? null : value.Trim();
            if (normalized is not null && string.Equals(normalized, _sourceText.Trim(), StringComparison.Ordinal))
            {
                normalized = null;
            }

            if (SetProperty(ref _selectedSourcePhrase, normalized))
            {
                OnPropertyChanged(nameof(HasWordLookupChip));
                OnPropertyChanged(nameof(WordLookupChipLabel));
                OnPropertyChanged(nameof(CopyResultLabel));
                OnPropertyChanged(nameof(CopyTranslationButtonLabel));
            }
        }
    }

    public string? SelectedTranslationPhrase
    {
        get => _selectedTranslationPhrase;
        set
        {
            var normalized = string.IsNullOrWhiteSpace(value) ? null : value.Trim();
            if (SetProperty(ref _selectedTranslationPhrase, normalized))
            {
                OnPropertyChanged(nameof(CopyResultLabel));
                OnPropertyChanged(nameof(CopyTranslationButtonLabel));
            }
        }
    }

    public bool IsLookingUpFocusedWord
    {
        get => _isLookingUpFocusedWord;
        private set
        {
            if (SetProperty(ref _isLookingUpFocusedWord, value))
            {
                OnPropertyChanged(nameof(HasWordLookupChip));
                OnPropertyChanged(nameof(WordLookupChipLabel));
            }
        }
    }

    public bool HasWordLookupChip =>
        !_isEditableMode &&
        (_isLookingUpFocusedWord ||
         !string.IsNullOrWhiteSpace(_selectedSourcePhrase) ||
         !string.IsNullOrWhiteSpace(FocusedWord));

    public string WordLookupChipLabel
    {
        get
        {
            if (!string.IsNullOrWhiteSpace(_selectedSourcePhrase))
            {
                return TranslationRequest.IsSingleTermText(_selectedSourcePhrase)
                    ? UIStrings.Popover.Lookup(_selectedSourcePhrase)
                    : UIStrings.Text("Translate Selection", "翻译所选内容");
            }

            if (_isLookingUpFocusedWord)
            {
                return $"↩ {UIStrings.Popover.Sentence}";
            }

            var word = FocusedWord;
            if (string.IsNullOrWhiteSpace(word))
            {
                return string.Empty;
            }

            var meaning = FocusedTargetMeaning;
            if (!string.IsNullOrWhiteSpace(meaning))
            {
                var inContext = UIStrings.Text("in context", "句中");
                return $"{word} · {inContext} “{meaning}” ›";
            }

            return UIStrings.Popover.Lookup(word);
        }
    }

    public string? CommandMeaning
    {
        get
        {
            if (_phase is not (PopoverPhase.Result or PopoverPhase.FallbackResult) ||
                HasOfflinePreview ||
                !string.Equals(TargetLanguageRule.NormalizeLanguageId(_targetLanguage), TargetLanguageRule.Chinese, StringComparison.OrdinalIgnoreCase))
            {
                return null;
            }

            var trimmed = _sourceText.Trim();
            if (trimmed.Length == 0 || trimmed.Any(char.IsWhiteSpace) || !MenuCommandMeaningsZh.TryGetValue(trimmed, out var menuMeaning))
            {
                return null;
            }

            return _translationText.Contains(menuMeaning, StringComparison.Ordinal) ? null : menuMeaning;
        }
    }

    public bool HasCommandMeaning => !string.IsNullOrEmpty(CommandMeaning);
    public string CommandMeaningPrefixLabel => UIStrings.Text("In menus:", "菜单里常译为：");

    public bool IsCommandMeaningCopied
    {
        get => _isCommandMeaningCopied;
        set => SetProperty(ref _isCommandMeaningCopied, value);
    }

    public bool HasUnchangedTermNotice
    {
        get
        {
            if (_phase is not (PopoverPhase.Result or PopoverPhase.FallbackResult) ||
                HasOfflinePreview ||
                HasCommandMeaning ||
                string.IsNullOrWhiteSpace(_sourceText) ||
                string.IsNullOrWhiteSpace(_translationText))
            {
                return false;
            }

            var src = _sourceText.Trim();
            var dst = _translationText.Trim();
            if (!TranslationRequest.IsSingleTermText(src) || ImageLanguage.IsLiteral(src))
            {
                return false;
            }

            var effectiveSrcLang = _pickedSourceLanguage ?? _detectedSourceLanguageCode;
            if (!string.IsNullOrEmpty(effectiveSrcLang) &&
                string.Equals(
                    TargetLanguageRule.NormalizeLanguageId(effectiveSrcLang),
                    TargetLanguageRule.NormalizeLanguageId(_targetLanguage),
                    StringComparison.OrdinalIgnoreCase))
            {
                return false;
            }

            return string.Equals(src, dst, StringComparison.OrdinalIgnoreCase);
        }
    }

    public string UnchangedTermNoticeLabel =>
        UIStrings.Text("Translation matches the original text. It may be a proper name.", "译文和原文一样，可能是专有名词。");

    public string TranslationText => _translationText;

    public string? OfflinePreviewNote
    {
        get => _offlinePreviewNote;
        set
        {
            if (SetProperty(ref _offlinePreviewNote, value))
            {
                OnPropertyChanged(nameof(HasOfflinePreview));
                OnPropertyChanged(nameof(CopyResultLabel));
                OnPropertyChanged(nameof(CopyTranslationButtonLabel));
                OnPropertyChanged(nameof(CanReadTranslation));
                OnPropertyChanged(nameof(CanRetranslate));
                OnPropertyChanged(nameof(IsPasteBackReady));
                OnPropertyChanged(nameof(SubmitLabel));
            }
        }
    }

    public bool HasOfflinePreview => !string.IsNullOrWhiteSpace(_offlinePreviewNote);

    public string? FallbackNotice
    {
        get => _fallbackNotice;
        set
        {
            if (SetProperty(ref _fallbackNotice, value))
            {
                OnPropertyChanged(nameof(HasFallbackNotice));
            }
        }
    }

    public bool HasFallbackNotice => !string.IsNullOrWhiteSpace(_fallbackNotice);

    public string? CaptureNotice
    {
        get => _captureNotice;
        internal set
        {
            if (SetProperty(ref _captureNotice, value)) OnPropertyChanged(nameof(HasCaptureNotice));
        }
    }

    public bool HasCaptureNotice => CaptureNotice is not null;
    public string CaptureActionLabel => UIStrings.Menu.TranslateImage;

    public void RequestScreenCapture()
    {
        CaptureNotice = null;
        ErrorActionRequested?.Invoke(PopoverErrorActionKind.CaptureScreenRegion);
    }

    public void DismissCaptureNotice() => CaptureNotice = null;

    public string? ErrorMessage
    {
        get => _errorMessage;
        set => SetProperty(ref _errorMessage, value);
    }

    public string? ErrorActionLabel
    {
        get => _errorActionLabel;
        set
        {
            if (SetProperty(ref _errorActionLabel, value))
            {
                OnPropertyChanged(nameof(HasErrorAction));
            }
        }
    }

    public PopoverErrorActionKind ErrorActionKind
    {
        get => _errorActionKind;
        set
        {
            if (SetProperty(ref _errorActionKind, value)) OnPropertyChanged(nameof(HasErrorAction));
        }
    }

    public bool HasErrorAction => !string.IsNullOrWhiteSpace(_errorActionLabel) && _errorActionKind != PopoverErrorActionKind.None;

    public bool IsLoadingVisible => _phase == PopoverPhase.Loading && !HasOfflinePreview;
    public bool IsErrorVisible => _phase == PopoverPhase.Error;
    public bool IsResultVisible => _phase is PopoverPhase.Streaming or PopoverPhase.Result or PopoverPhase.FallbackResult || HasOfflinePreview;

    public string SourceLanguageDisplay => _pickedSourceLanguage is not null
        ? FormatShortLanguage(_pickedSourceLanguage)
        : (!string.IsNullOrWhiteSpace(_detectedSourceLanguage)
            ? UIStrings.Popover.Detected(_detectedSourceLanguage)
            : UIStrings.Popover.AutoDetect);

    public string TargetLanguageDisplay => FormatShortLanguage(_targetLanguage);
    public string SourceLanguageTooltip => $"{UIStrings.Popover.SourceLanguage} · {SourceLanguageDisplay}";
    public string TargetLanguageTooltip => $"{UIStrings.Popover.TargetLanguage} · {TargetLanguageDisplay}";

    public string? PickedSourceLanguage => _pickedSourceLanguage;
    public string TargetLanguage => _targetLanguage;
    public IReadOnlyList<string> RecentTargets
    {
        get => _recentTargets;
        set => _recentTargets = value is { Count: > 0 } ? value : ["zh-Hans", "en"];
    }

    public bool IsCapturingText
    {
        get => _isCapturingText;
        private set
        {
            if (SetProperty(ref _isCapturingText, value))
            {
                OnPropertyChanged(nameof(TranslatingLabel));
                OnPropertyChanged(nameof(ShowSlowOfflineSwitch));
            }
        }
    }

    public bool IsSlowRemoteRequest
    {
        get => _isSlowRemoteRequest;
        set
        {
            if (SetProperty(ref _isSlowRemoteRequest, value))
            {
                OnPropertyChanged(nameof(ShowSlowOfflineSwitch));
            }
        }
    }

    public bool IsOfflineEngineReady
    {
        get => _isOfflineEngineReady;
        set
        {
            if (SetProperty(ref _isOfflineEngineReady, value))
            {
                OnPropertyChanged(nameof(ShowSlowOfflineSwitch));
                OnPropertyChanged(nameof(ShowErrorOfflineSwitch));
            }
        }
    }

    public IReadOnlySet<EngineKind>? ConfiguredEngines
    {
        get => _configuredEngines;
        set
        {
            _configuredEngines = value;
            OnPropertyChanged(nameof(EngineChips));
            OnPropertyChanged(nameof(CanMakeActiveDefault));
        }
    }

    public bool IsEngineConfigured(EngineKind kind) =>
        _configuredEngines is null || _configuredEngines.Contains(kind);

    public bool CanUseOfflineForCurrentPair
    {
        get
        {
            if (!_isOfflineEngineReady || string.IsNullOrWhiteSpace(_sourceText))
            {
                return false;
            }

            var src = _pickedSourceLanguage ?? _detectedSourceLanguageCode ?? TargetLanguageRule.Detect(_sourceText);
            if (string.IsNullOrWhiteSpace(src))
            {
                return false;
            }

            var normSrc = TargetLanguageRule.NormalizeLanguageId(src);
            var normDst = TargetLanguageRule.NormalizeLanguageId(_targetLanguage);
            return (string.Equals(normSrc, "en", StringComparison.OrdinalIgnoreCase) && TargetLanguageRule.IsChineseId(normDst)) ||
                   (TargetLanguageRule.IsChineseId(normSrc) && string.Equals(normDst, "en", StringComparison.OrdinalIgnoreCase));
        }
    }

    public bool ShowSlowOfflineSwitch =>
        !_isCapturingText &&
        IsLoadingVisible &&
        _isSlowRemoteRequest &&
        _requestedEngine.IsAi() &&
        CanUseOfflineForCurrentPair;

    public bool ShowErrorOfflineSwitch =>
        IsErrorVisible &&
        _requestedEngine != EngineKind.OnDevice &&
        CanUseOfflineForCurrentPair;

    public string UseOfflineLabel => UIStrings.Text("Use Offline Translation", "改用离线翻译");

    public void SwitchToOffline() => SwitchEngine(EngineKind.OnDevice);

    public EngineKind ActiveEngine
    {
        get => _activeEngine;
        set
        {
            var requestedChanged = _requestedEngine != value;
            _requestedEngine = value;
            var activeChanged = SetProperty(ref _activeEngine, value);
            if (activeChanged)
            {
                OnPropertyChanged(nameof(EngineChips));
                OnPropertyChanged(nameof(CanMakeActiveDefault));
            }
            if (requestedChanged)
            {
                OnPropertyChanged(nameof(RequestedEngine));
                OnPropertyChanged(nameof(RetranslateTooltip));
                OnPropertyChanged(nameof(TranslatingLabel));
                OnPropertyChanged(nameof(ShowSlowOfflineSwitch));
                OnPropertyChanged(nameof(ShowErrorOfflineSwitch));
            }
        }
    }

    public EngineKind RequestedEngine => _requestedEngine;

    public void ApplyFallback(EngineKind fallbackEngine, string notice)
    {
        FallbackNotice = notice;
        SyncDisplayedEngine(fallbackEngine);
    }

    public void SyncDisplayedEngine(EngineKind engine)
    {
        if (SetProperty(ref _activeEngine, engine, nameof(ActiveEngine)))
        {
            OnPropertyChanged(nameof(EngineChips));
            OnPropertyChanged(nameof(CanMakeActiveDefault));
        }
    }

    public EngineKind DefaultEngine
    {
        get => _defaultEngine;
        set
        {
            if (SetProperty(ref _defaultEngine, value))
            {
                OnPropertyChanged(nameof(EngineChips));
                OnPropertyChanged(nameof(CanMakeActiveDefault));
            }
        }
    }

    public bool CanMakeActiveDefault =>
        _activeEngine != _defaultEngine &&
        IsEngineConfigured(_activeEngine) &&
        !_isCapturingText &&
        _phase is not PopoverPhase.Error;

    public void MakeActiveEngineDefault()
    {
        if (_activeEngine == _defaultEngine || !IsEngineConfigured(_activeEngine))
        {
            return;
        }

        DefaultEngine = _activeEngine;
        MakeDefaultRequested?.Invoke(_activeEngine);
    }

    public IReadOnlyList<EngineChipItem> EngineChips
    {
        get
        {
            EngineKind[] order =
            [
                EngineKind.OnDevice,
                EngineKind.ChatGpt,
                EngineKind.Gemini,
                EngineKind.ClaudeCode,
                EngineKind.GoogleCloud,
                EngineKind.ApiKey
            ];

            return order.Select(k =>
            {
                var name = UIStrings.Engines.Name(k.ToWireId());
                var label = UIStrings.Engines.ChipTitle(name, k == _defaultEngine);
                return new EngineChipItem(k, label, k == _activeEngine, k == _defaultEngine, IsEngineConfigured(k));
            }).ToList();
        }
    }

    public bool IsOriginalCopied
    {
        get => _isOriginalCopied;
        set
        {
            if (SetProperty(ref _isOriginalCopied, value))
            {
                OnPropertyChanged(nameof(CopyOriginalButtonLabel));
            }
        }
    }

    public bool IsTranslationCopied
    {
        get => _isTranslationCopied;
        set
        {
            if (SetProperty(ref _isTranslationCopied, value))
            {
                OnPropertyChanged(nameof(CopyTranslationButtonLabel));
            }
        }
    }

    public bool IsReadingOriginal
    {
        get => _isReadingOriginal;
        set => SetProperty(ref _isReadingOriginal, value);
    }

    public bool IsReadingTranslation
    {
        get => _isReadingTranslation;
        set => SetProperty(ref _isReadingTranslation, value);
    }

    public bool CanAutoTranslateOfflineDraft =>
        _isEditableMode && _activeEngine == EngineKind.OnDevice && _requestedEngine == EngineKind.OnDevice;

    public bool CanReadOriginal => !string.IsNullOrWhiteSpace(_isEditableMode ? _draftText : _sourceText);
    public bool CanReadTranslation =>
        _phase is PopoverPhase.Result or PopoverPhase.FallbackResult &&
        !HasOfflinePreview &&
        !string.IsNullOrWhiteSpace(_translationText);
    public bool CanRetranslate =>
        _phase is PopoverPhase.Result or PopoverPhase.FallbackResult &&
        !HasOfflinePreview &&
        !string.IsNullOrWhiteSpace(_sourceText) &&
        (!_isEditableMode || string.Equals(_draftText.Trim(), _sourceText.Trim(), StringComparison.Ordinal));

    public string CopyFailureLabel => UIStrings.Popover.CopyFailed;
    public string CopyOriginalButtonLabel => _isOriginalCopied ? $"✓ {UIStrings.Popover.Copied}" : UIStrings.Popover.CopyOriginal;
    public string CopyResultLabel =>
        !string.IsNullOrWhiteSpace(_selectedTranslationPhrase) || !string.IsNullOrWhiteSpace(_selectedSourcePhrase)
            ? UIStrings.Text("Copy Selection", "复制所选内容")
            : (HasOfflinePreview ? UIStrings.Popover.CopyPreview : UIStrings.Popover.CopyTranslation);
    public string CopyTranslationButtonLabel => _isTranslationCopied ? $"✓ {UIStrings.Popover.Copied}" : CopyResultLabel;

    public string MoveTooltip => UIStrings.Popover.Move;
    public string PinTooltip => _isPinned ? UIStrings.Text("Unpin", "取消固定") : UIStrings.Popover.Pin;
    public string CloseTooltip => UIStrings.Popover.Close;
    public string EditTooltip => UIStrings.Popover.Edit;
    public string SwapTooltip => UIStrings.Popover.SwapLanguages;
    public string ReadAloudTooltip => UIStrings.Popover.ReadAloud;
    public string SubmitLabel => IsPasteBackReady
        ? (string.IsNullOrWhiteSpace(_pasteTargetName)
            ? UIStrings.Popover.PasteBack
            : UIStrings.Popover.PasteBackInto(_pasteTargetName))
        : UIStrings.Popover.Submit;
    public string SubmitTooltip => HasPasteTarget
        ? UIStrings.Popover.PasteBackHelp
        : UIStrings.Text("Press Enter to translate, or Shift+Enter for a new line.", "按回车翻译，按 Shift + 回车换行。");
    public string CancelLabel => UIStrings.Popover.Cancel;
    public string RetryLabel => UIStrings.Popover.Retry;
    public string RetranslateLabel => UIStrings.Popover.Retranslate;
    public string RetranslateTooltip => $"{UIStrings.Popover.Retranslate} · {UIStrings.Engines.Name(_requestedEngine.ToWireId())}";
    public string MakeDefaultLabel => UIStrings.Popover.MakeDefault;
    public string TranslatingLabel => _isCapturingText
        ? UIStrings.Popover.Reading
        : (_requestedEngine.IsAi()
            ? UIStrings.Text(
                $"Waiting for {UIStrings.Engines.Name(_requestedEngine.ToWireId())}…",
                $"正在等 {UIStrings.Engines.Name(_requestedEngine.ToWireId())} 返回译文…")
            : UIStrings.Popover.Translating);
    public string InputPlaceholder => UIStrings.Popover.Input;
    public string OriginalHeader => UIStrings.Popover.Original;
    public string TranslationHeader => UIStrings.Popover.Translation;
    public string EmptyDraftHint => HasPasteTarget ? UIStrings.Popover.PasteBackHelp : UIStrings.Popover.DraftHint;

    public void RefreshLocalization()
    {
        OnPropertyChanged(string.Empty);
    }

    public void ConfigureHoverLookup(
        string sentence,
        (int Start, int Length)? focusRange,
        string translation,
        (int Start, int Length)? targetFocusRange = null,
        string? detectedSource = "English",
        string targetLang = "zh-Hans",
        EngineKind engine = EngineKind.OnDevice,
        string? offlinePreviewForEngine = null)
    {
        _lastDraftFit = null;
        PasteTargetName = null;
        PasteBackFailedNotice = null;
        IsPastingBack = false;
        IsEditableMode = false;
        _activeLookupContextSentence = null;
        _pickedSourceLanguage = null;
        _pickedTargetLanguage = null;
        _detectedSourceLanguage = detectedSource;
        _targetLanguage = targetLang;
        _committedDetectedSourceLanguage = detectedSource;
        _committedTargetLanguage = targetLang;
        _completedFallbackEngine = null;
        _completedFallbackNotice = null;
        ActiveEngine = engine;

        _fullSentenceText = sentence;
        _fullSentenceTranslation = translation;
        _savedFocusRange = focusRange;
        _savedTargetFocusRange = targetFocusRange;
        IsLookingUpFocusedWord = false;

        SourceText = sentence;
        DraftText = sentence;
        FocusRange = focusRange;
        FallbackNotice = null;
        ErrorMessage = null;
        ErrorActionLabel = null;
        ErrorActionKind = PopoverErrorActionKind.None;
        OfflinePreviewNote = offlinePreviewForEngine is null ? null : UIStrings.Popover.PreviewNote(offlinePreviewForEngine);

        ResetTranslation(translation);
        TargetFocusRange = targetFocusRange;
        Phase = PopoverPhase.Result;
        OnPropertyChanged(nameof(SourceLanguageDisplay));
        OnPropertyChanged(nameof(TargetLanguageDisplay));
    }

    public void OpenEmptyDraft(string targetLang = "zh-Hans", EngineKind engine = EngineKind.OnDevice, string? pasteTargetName = null)
    {
        _lastDraftFit = null;
        WindowWidth = Math.Max(WindowWidth, 680.0);
        PasteTargetName = pasteTargetName;
        PasteBackFailedNotice = null;
        IsPastingBack = false;
        IsEditableMode = true;
        _activeLookupContextSentence = null;
        _pickedSourceLanguage = null;
        _pickedTargetLanguage = null;
        _detectedSourceLanguage = null;
        _targetLanguage = targetLang;
        _committedDetectedSourceLanguage = null;
        _committedTargetLanguage = targetLang;
        _completedFallbackEngine = null;
        _completedFallbackNotice = null;
        ActiveEngine = engine;
        IsLookingUpFocusedWord = false;
        FocusRange = null;
        TargetFocusRange = null;
        OfflinePreviewNote = null;
        FallbackNotice = null;
        ErrorMessage = null;
        ErrorActionLabel = null;
        ErrorActionKind = PopoverErrorActionKind.None;
        SourceText = string.Empty;
        DraftText = string.Empty;
        ResetTranslation(string.Empty);
        Phase = PopoverPhase.EmptyDraft;
        OnPropertyChanged(nameof(SourceLanguageDisplay));
        OnPropertyChanged(nameof(TargetLanguageDisplay));
    }

    public void BeginEditOriginal()
    {
        DraftText = SourceText;
        WindowWidth = Math.Max(WindowWidth, 680.0);
        IsEditableMode = true;
    }

    public void CancelEditOriginal()
    {
        if (!string.IsNullOrWhiteSpace(_sourceText))
        {
            _lastDraftFit = null;
            RestoreCommittedPresentation();
            IsEditableMode = false;
            DraftText = _sourceText;
        }
    }

    private void SnapshotCommittedLanguageState()
    {
        _committedDetectedSourceLanguage = _detectedSourceLanguage;
        _committedDetectedSourceLanguageCode = _detectedSourceLanguageCode;
        _committedTargetLanguage = _targetLanguage;
    }

    private void RestoreCommittedPresentation()
    {
        if (_pickedSourceLanguage is null)
        {
            _detectedSourceLanguage = _committedDetectedSourceLanguage;
            _detectedSourceLanguageCode = _committedDetectedSourceLanguageCode;
            _targetLanguage = _committedTargetLanguage;
            OnPropertyChanged(nameof(SourceLanguageDisplay));
            OnPropertyChanged(nameof(TargetLanguageDisplay));
            OnPropertyChanged(nameof(SourceLanguageTooltip));
            OnPropertyChanged(nameof(TargetLanguageTooltip));
        }

        if (_completedFallbackEngine is { } fbEngine &&
            _completedFallbackNotice is { } fbNotice &&
            Phase is PopoverPhase.Result or PopoverPhase.FallbackResult)
        {
            FallbackNotice = fbNotice;
            SyncDisplayedEngine(fbEngine);
            Phase = PopoverPhase.FallbackResult;
        }
    }

    public TargetLanguageRule.Analysis ApplyDetectedLanguagesIfAuto(string text)
    {
        var analysis = TargetLanguageRule.Analyze(text);
        if (_pickedSourceLanguage is null)
        {
            if (!string.IsNullOrWhiteSpace(analysis.Source))
            {
                _detectedSourceLanguageCode = analysis.Source;
                _detectedSourceLanguage = FormatShortLanguage(analysis.Source);
                // WHY: Preserve an explicit Target Language Menu choice unless the newly detected source matches it.
                if (_pickedTargetLanguage is null ||
                    string.Equals(_pickedTargetLanguage, analysis.Source, StringComparison.OrdinalIgnoreCase) ||
                    (TargetLanguageRule.IsChineseId(_pickedTargetLanguage) && TargetLanguageRule.IsChineseId(analysis.Source)))
                {
                    _targetLanguage = analysis.Target;
                }

                OnPropertyChanged(nameof(SourceLanguageDisplay));
                OnPropertyChanged(nameof(TargetLanguageDisplay));
                OnPropertyChanged(nameof(SourceLanguageTooltip));
                OnPropertyChanged(nameof(TargetLanguageTooltip));
            }
            else if (_detectedSourceLanguage is not null)
            {
                _detectedSourceLanguage = null;
                _detectedSourceLanguageCode = null;
                if (_pickedTargetLanguage is null)
                {
                    _targetLanguage = _committedTargetLanguage;
                }

                OnPropertyChanged(nameof(SourceLanguageDisplay));
                OnPropertyChanged(nameof(TargetLanguageDisplay));
                OnPropertyChanged(nameof(SourceLanguageTooltip));
                OnPropertyChanged(nameof(TargetLanguageTooltip));
            }
        }

        return analysis;
    }

    public void BeginCapturing(EngineKind preferredEngine)
    {
        _lastDraftFit = null;
        PasteTargetName = null;
        PasteBackFailedNotice = null;
        IsPastingBack = false;
        IsEditableMode = false;
        IsCapturingText = true;
        IsSlowRemoteRequest = false;
        _activeLookupContextSentence = null;
        _selectedSourcePhrase = null;
        _selectedTranslationPhrase = null;
        _completedFallbackEngine = null;
        _completedFallbackNotice = null;
        IsLookingUpFocusedWord = false;
        FocusRange = null;
        TargetFocusRange = null;
        SourceText = string.Empty;
        ActiveEngine = preferredEngine;
        OfflinePreviewNote = null;
        FallbackNotice = null;
        ErrorMessage = null;
        ErrorActionLabel = null;
        ErrorActionKind = PopoverErrorActionKind.None;
        ResetTranslation(string.Empty);
        Phase = PopoverPhase.Loading;
    }

    public TargetLanguageRule.Analysis BeginLookup(SourceText source, EngineKind engine)
    {
        PasteTargetName = null;
        PasteBackFailedNotice = null;
        IsPastingBack = false;
        IsEditableMode = false;
        IsCapturingText = false;
        IsSlowRemoteRequest = false;
        _activeLookupContextSentence = null;
        _selectedSourcePhrase = null;
        _selectedTranslationPhrase = null;
        _pickedSourceLanguage = null;
        _pickedTargetLanguage = null;
        _detectedSourceLanguage = null;
        _detectedSourceLanguageCode = null;
        _completedFallbackEngine = null;
        _completedFallbackNotice = null;
        IsLookingUpFocusedWord = false;
        FocusRange = source.FocusRange;
        TargetFocusRange = null;
        _fullSentenceText = source.Text;
        _fullSentenceTranslation = string.Empty;
        _savedFocusRange = source.FocusRange;
        _savedTargetFocusRange = null;
        SourceText = source.Text;
        DraftText = source.Text;
        ActiveEngine = engine;
        BeginStreaming();
        var analysis = ApplyDetectedLanguagesIfAuto(source.Text);
        // WHY: Inputs with no detected script (such as digits) must still align TargetLanguage with the sent request.
        if (string.IsNullOrWhiteSpace(analysis.Source))
        {
            _targetLanguage = analysis.Target;
            OnPropertyChanged(nameof(SourceLanguageDisplay));
            OnPropertyChanged(nameof(TargetLanguageDisplay));
            OnPropertyChanged(nameof(SourceLanguageTooltip));
            OnPropertyChanged(nameof(TargetLanguageTooltip));
        }
        SnapshotCommittedLanguageState();
        return analysis;
    }

    public void PickSourceLanguage(string? languageCode)
    {
        var normalized = string.IsNullOrWhiteSpace(languageCode)
            ? null
            : TargetLanguageRule.NormalizeLanguageId(languageCode);
        if (string.Equals(_pickedSourceLanguage, normalized, StringComparison.OrdinalIgnoreCase))
        {
            return;
        }

        _pickedSourceLanguage = normalized;
        var currentText = (_isEditableMode ? _draftText : _sourceText).Trim();
        if (normalized is null && !string.IsNullOrWhiteSpace(currentText))
        {
            ApplyDetectedLanguagesIfAuto(currentText);
        }
        else if (normalized is not null)
        {
            if (TargetLanguageRule.IsChineseId(normalized) && TargetLanguageRule.IsChineseId(_targetLanguage))
            {
                _targetLanguage = TargetLanguageRule.English;
            }
            else if (string.Equals(normalized, _targetLanguage, StringComparison.OrdinalIgnoreCase))
            {
                _targetLanguage = string.Equals(normalized, "en", StringComparison.OrdinalIgnoreCase) ? "zh-Hans" : "en";
            }
        }

        SnapshotCommittedLanguageState();
        OnPropertyChanged(nameof(PickedSourceLanguage));
        OnPropertyChanged(nameof(SourceLanguageDisplay));
        OnPropertyChanged(nameof(TargetLanguageDisplay));
        OnPropertyChanged(nameof(SourceLanguageTooltip));
        OnPropertyChanged(nameof(TargetLanguageTooltip));
        OnPropertyChanged(nameof(ShowSlowOfflineSwitch));
        OnPropertyChanged(nameof(ShowErrorOfflineSwitch));

        if (!string.IsNullOrWhiteSpace(currentText))
        {
            if (_isEditableMode)
            {
                if (!string.Equals(currentText, _sourceText, StringComparison.Ordinal))
                {
                    IsLookingUpFocusedWord = false;
                    _activeLookupContextSentence = null;
                }

                SourceText = currentText;
            }

            var engine = _requestedEngine;
            ActiveEngine = engine;
            var isTerm = _isLookingUpFocusedWord || TranslationRequest.IsSingleTermText(currentText);
            RetranslateRequested?.Invoke(currentText, _pickedSourceLanguage, _targetLanguage, engine, isTerm, false);
        }
    }

    public void PickTargetLanguage(string languageCode)
    {
        if (string.IsNullOrWhiteSpace(languageCode))
        {
            return;
        }

        var normalized = TargetLanguageRule.NormalizeLanguageId(languageCode);
        if (string.Equals(_targetLanguage, normalized, StringComparison.OrdinalIgnoreCase) &&
            string.Equals(_pickedTargetLanguage, normalized, StringComparison.OrdinalIgnoreCase))
        {
            return;
        }

        _pickedTargetLanguage = normalized;
        _targetLanguage = normalized;
        if (_pickedSourceLanguage is not null &&
            (string.Equals(_pickedSourceLanguage, normalized, StringComparison.OrdinalIgnoreCase) ||
             (TargetLanguageRule.IsChineseId(_pickedSourceLanguage) && TargetLanguageRule.IsChineseId(normalized))))
        {
            _pickedSourceLanguage = TargetLanguageRule.IsChineseId(normalized) ? TargetLanguageRule.English : TargetLanguageRule.Chinese;
            OnPropertyChanged(nameof(PickedSourceLanguage));
            OnPropertyChanged(nameof(SourceLanguageDisplay));
            OnPropertyChanged(nameof(SourceLanguageTooltip));
        }

        _recentTargets = LanguageCatalog.UpdateRecents(_recentTargets, normalized);
        TargetLanguagePicked?.Invoke(normalized);
        SnapshotCommittedLanguageState();
        OnPropertyChanged(nameof(TargetLanguage));
        OnPropertyChanged(nameof(TargetLanguageDisplay));
        OnPropertyChanged(nameof(TargetLanguageTooltip));
        OnPropertyChanged(nameof(ShowSlowOfflineSwitch));
        OnPropertyChanged(nameof(ShowErrorOfflineSwitch));

        var currentText = (_isEditableMode ? _draftText : _sourceText).Trim();
        if (!string.IsNullOrWhiteSpace(currentText))
        {
            if (_isEditableMode)
            {
                if (!string.Equals(currentText, _sourceText, StringComparison.Ordinal))
                {
                    IsLookingUpFocusedWord = false;
                    _activeLookupContextSentence = null;
                }

                SourceText = currentText;
            }

            var engine = _requestedEngine;
            ActiveEngine = engine;
            var isTerm = _isLookingUpFocusedWord || TranslationRequest.IsSingleTermText(currentText);
            RetranslateRequested?.Invoke(currentText, _pickedSourceLanguage, _targetLanguage, engine, isTerm, false);
        }
    }

    public void SubmitOfflineDraftAutomatically()
    {
        // WHY: Only an explicit local-engine draft may auto-translate; never auto-upload after a remote fallback.
        if (!CanAutoTranslateOfflineDraft || !CanSubmitDraft)
        {
            return;
        }

        var trimmed = DraftText.Trim();
        var unchanged = string.Equals(trimmed, SourceText, StringComparison.Ordinal);
        if (unchanged && Phase is PopoverPhase.Loading or PopoverPhase.Streaming or PopoverPhase.Result or PopoverPhase.FallbackResult)
        {
            return;
        }

        SourceText = trimmed;
        FocusRange = null;
        TargetFocusRange = null;
        IsLookingUpFocusedWord = false;
        _activeLookupContextSentence = null;
        ApplyDetectedLanguagesIfAuto(SourceText);
        SnapshotCommittedLanguageState();
        _completedFallbackEngine = null;
        _completedFallbackNotice = null;
        var autoIsTerm = TranslationRequest.IsSingleTermText(SourceText);
        RetranslateRequested?.Invoke(SourceText, _pickedSourceLanguage, _targetLanguage, EngineKind.OnDevice, autoIsTerm, false);
    }

    public void SubmitDraft()
    {
        if (!CanSubmitDraft)
        {
            return;
        }

        var trimmed = DraftText.Trim();
        var unchanged = string.Equals(trimmed, SourceText, StringComparison.Ordinal);
        if (unchanged && Phase is PopoverPhase.Loading or PopoverPhase.Streaming)
        {
            return;
        }

        if (IsPasteBackReady)
        {
            if (!WritingText.IsComplete(_translationText, _sourceText))
            {
                PasteBackFailedNotice = UIStrings.Writing.ChangedCode;
                return;
            }

            PasteBackFailedNotice = null;
            PasteBackRequested?.Invoke(_translationText);
            return;
        }

        if (unchanged && CanRetranslate)
        {
            Retranslate();
            return;
        }

        if (unchanged && Phase == PopoverPhase.Error)
        {
            Retry();
            return;
        }

        SourceText = trimmed;
        FocusRange = null;
        TargetFocusRange = null;
        IsLookingUpFocusedWord = false;
        _activeLookupContextSentence = null;
        ApplyDetectedLanguagesIfAuto(SourceText);
        SnapshotCommittedLanguageState();
        _completedFallbackEngine = null;
        _completedFallbackNotice = null;
        var engine = _requestedEngine;
        ActiveEngine = engine;
        var isTerm = TranslationRequest.IsSingleTermText(SourceText);
        RetranslateRequested?.Invoke(SourceText, _pickedSourceLanguage, _targetLanguage, engine, isTerm, false);
    }

    public void Retranslate()
    {
        if (!CanRetranslate)
        {
            return;
        }

        var engine = _requestedEngine;
        ActiveEngine = engine;
        RetranslateRequested?.Invoke(_sourceText, _pickedSourceLanguage, _targetLanguage, engine, _isLookingUpFocusedWord, true);
    }

    public void Retry()
    {
        if (_phase != PopoverPhase.Error)
        {
            return;
        }

        var text = (_isEditableMode ? _draftText : _sourceText).Trim();
        if (string.IsNullOrWhiteSpace(text))
        {
            return;
        }

        var engine = _requestedEngine;
        ActiveEngine = engine;
        RetranslateRequested?.Invoke(text, _pickedSourceLanguage, _targetLanguage, engine, _isLookingUpFocusedWord, true);
    }

    public void ToggleWordLookup(string? stubWordMeaning = null)
    {
        var customSelected = _selectedSourcePhrase;
        if (string.IsNullOrWhiteSpace(customSelected) && _isLookingUpFocusedWord)
        {
            IsLookingUpFocusedWord = false;
            _activeLookupContextSentence = null;
            SourceText = _fullSentenceText;
            FocusRange = _savedFocusRange;
            ResetTranslation(_fullSentenceTranslation);
            TargetFocusRange = _savedTargetFocusRange;
            Phase = PopoverPhase.Result;
            return;
        }

        var word = !string.IsNullOrWhiteSpace(customSelected) ? customSelected : FocusedWord;
        if (string.IsNullOrWhiteSpace(word))
        {
            return;
        }

        if (!_isLookingUpFocusedWord)
        {
            _fullSentenceText = _sourceText;
            _fullSentenceTranslation = _translationText;
            _savedFocusRange = _focusRange;
            _savedTargetFocusRange = _targetFocusRange;
        }

        var isTerm = TranslationRequest.IsSingleTermText(word);
        var preferredRange = string.IsNullOrWhiteSpace(customSelected) ? _savedFocusRange : null;
        _activeLookupContextSentence = isTerm
            ? ExtractContainingContextSentence(_fullSentenceText, word, preferredRange)
            : null;
        IsLookingUpFocusedWord = true;

        SourceText = word;
        FocusRange = null;
        TargetFocusRange = null;

        if (stubWordMeaning is not null)
        {
            ResetTranslation(stubWordMeaning);
            Phase = PopoverPhase.Result;
        }
        else
        {
            var engine = _requestedEngine;
            ActiveEngine = engine;
            RetranslateRequested?.Invoke(word, _pickedSourceLanguage, _targetLanguage, engine, isTerm, false);
        }
    }

    public void SwapLanguages()
    {
        if (string.IsNullOrWhiteSpace(_translationText))
        {
            return;
        }

        var oldTarget = _targetLanguage;
        var newTarget = string.Equals(oldTarget, "en", StringComparison.OrdinalIgnoreCase) ? "zh-Hans" : "en";
        _pickedSourceLanguage = oldTarget;
        _pickedTargetLanguage = newTarget;
        _targetLanguage = newTarget;
        _activeLookupContextSentence = null;
        SnapshotCommittedLanguageState();
        _completedFallbackEngine = null;
        _completedFallbackNotice = null;
        var nextSource = _translationText;
        SourceText = nextSource;
        DraftText = nextSource;
        FocusRange = null;
        TargetFocusRange = null;
        IsLookingUpFocusedWord = false;
        OnPropertyChanged(nameof(SourceLanguageDisplay));
        OnPropertyChanged(nameof(TargetLanguageDisplay));
        var engine = _requestedEngine;
        ActiveEngine = engine;
        RetranslateRequested?.Invoke(nextSource, _pickedSourceLanguage, _targetLanguage, engine, false, false);
    }

    public void SwitchEngine(EngineKind engine)
    {
        var text = (_isEditableMode ? _draftText : _sourceText).Trim();
        if (engine == _requestedEngine && _activeEngine == engine &&
            !string.IsNullOrWhiteSpace(text) &&
            string.Equals(text, _sourceText, StringComparison.Ordinal) &&
            Phase is PopoverPhase.Loading or PopoverPhase.Streaming or PopoverPhase.Result)
        {
            return;
        }

        ActiveEngine = engine;
        if (string.IsNullOrWhiteSpace(text))
        {
            return;
        }

        if (_isEditableMode)
        {
            SourceText = text;
            FocusRange = null;
            TargetFocusRange = null;
            IsLookingUpFocusedWord = false;
            _activeLookupContextSentence = null;
            ApplyDetectedLanguagesIfAuto(SourceText);
            SnapshotCommittedLanguageState();
        }
        _completedFallbackEngine = null;
        _completedFallbackNotice = null;

        RetranslateRequested?.Invoke(text, _pickedSourceLanguage, _targetLanguage, engine, _isLookingUpFocusedWord, false);
    }

    private static string? ExtractContainingContextSentence(
        string fullText,
        string term,
        (int Start, int Length)? preferredRange)
    {
        if (string.IsNullOrWhiteSpace(fullText) || string.IsNullOrWhiteSpace(term))
        {
            return null;
        }

        var trimmedTerm = term.Trim();
        if (string.Equals(fullText.Trim(), trimmedTerm, StringComparison.Ordinal))
        {
            return null;
        }

        int hitIndex = -1;
        if (preferredRange is { } r &&
            r.Start >= 0 &&
            r.Length > 0 &&
            r.Start + r.Length <= fullText.Length &&
            string.Equals(fullText.Substring(r.Start, r.Length), trimmedTerm, StringComparison.OrdinalIgnoreCase))
        {
            hitIndex = r.Start;
        }

        if (hitIndex < 0)
        {
            hitIndex = fullText.IndexOf(trimmedTerm, StringComparison.Ordinal);
            if (hitIndex < 0)
            {
                hitIndex = fullText.IndexOf(trimmedTerm, StringComparison.OrdinalIgnoreCase);
            }
        }

        string candidate;
        if (hitIndex >= 0 && SentenceLocator.Locate(fullText, hitIndex) is { } located && !string.IsNullOrWhiteSpace(located.Text))
        {
            candidate = located.Text.Trim();
        }
        else
        {
            candidate = fullText.Trim();
        }

        if (candidate.Length > 400)
        {
            candidate = candidate[..400].Trim();
        }

        return string.Equals(candidate, trimmedTerm, StringComparison.Ordinal) ? null : candidate;
    }

    public void BeginStreaming(string? offlinePreviewText = null, string? waitingEngineName = null)
    {
        IsCapturingText = false;
        IsSlowRemoteRequest = false;
        CaptureNotice = null;
        IsOriginalCopied = false;
        IsTranslationCopied = false;
        IsCommandMeaningCopied = false;
        FallbackNotice = null;
        _completedFallbackEngine = null;
        _completedFallbackNotice = null;
        ErrorMessage = null;
        ErrorActionLabel = null;
        ErrorActionKind = PopoverErrorActionKind.None;

        if (!string.IsNullOrWhiteSpace(offlinePreviewText) && !string.IsNullOrWhiteSpace(waitingEngineName))
        {
            OfflinePreviewNote = UIStrings.Popover.PreviewNote(waitingEngineName);
            ResetTranslation(offlinePreviewText);
            Phase = PopoverPhase.Loading;
        }
        else
        {
            OfflinePreviewNote = null;
            ResetTranslation(string.Empty);
            Phase = PopoverPhase.Loading;
        }
    }

    public void ShowOfflinePreview(string previewText, string waitingEngineName)
    {
        if (_phase != PopoverPhase.Loading ||
            HasFallbackNotice ||
            !string.IsNullOrEmpty(_translationText) ||
            string.IsNullOrWhiteSpace(previewText))
        {
            return;
        }

        OfflinePreviewNote = UIStrings.Popover.PreviewNote(waitingEngineName);
        ResetTranslation(previewText);
        RaisePhaseProperties();
    }

    // WHY: Replacing the buffer while a result streams would clear the user's text selection.
    public void AppendStreamPiece(string piece)
    {
        if (string.IsNullOrEmpty(piece))
        {
            return;
        }

        IsCapturingText = false;
        IsSlowRemoteRequest = false;
        if (HasOfflinePreview)
        {
            OfflinePreviewNote = null;
            ResetTranslation(string.Empty);
        }

        _translationText += piece;
        Phase = PopoverPhase.Streaming;
        OnPropertyChanged(nameof(TranslationText));
        StreamPieceAppended?.Invoke(piece);
    }

    public void CompleteStream()
    {
        IsCapturingText = false;
        IsSlowRemoteRequest = false;
        OfflinePreviewNote = null;
        if (!HasFallbackNotice)
        {
            _completedFallbackEngine = null;
            _completedFallbackNotice = null;
        }
        Phase = HasFallbackNotice ? PopoverPhase.FallbackResult : PopoverPhase.Result;
        OnPropertyChanged(nameof(CanReadTranslation));
        OnPropertyChanged(nameof(IsPasteBackReady));
        OnPropertyChanged(nameof(SubmitLabel));
        OnPropertyChanged(nameof(CommandMeaning));
        OnPropertyChanged(nameof(HasCommandMeaning));
        OnPropertyChanged(nameof(HasUnchangedTermNotice));
    }

    public void ConfigureFallbackResult(string source, string translation, EngineKind fallbackEngine, string reason, EngineKind? requestedEngine = null)
    {
        _lastDraftFit = null;
        PasteTargetName = null;
        PasteBackFailedNotice = null;
        IsPastingBack = false;
        IsEditableMode = false;
        SourceText = source;
        DraftText = source;
        FocusRange = null;
        TargetFocusRange = null;
        OfflinePreviewNote = null;
        ErrorMessage = null;
        ErrorActionLabel = null;
        ErrorActionKind = PopoverErrorActionKind.None;
        if (requestedEngine is { } requested)
        {
            ActiveEngine = requested;
        }
        else if (_requestedEngine == fallbackEngine && fallbackEngine == EngineKind.OnDevice)
        {
            ActiveEngine = EngineKind.GoogleCloud;
        }
        ApplyFallback(fallbackEngine, UIStrings.Popover.FellBack(UIStrings.Engines.Name(fallbackEngine.ToWireId()), reason));
        ResetTranslation(translation);
        SnapshotCommittedLanguageState();
        Phase = PopoverPhase.FallbackResult;
    }

    public void ConfigureError(
        string source,
        string errorMessage,
        string? actionLabel,
        PopoverErrorActionKind actionKind)
    {
        if (!IsEditableMode) _lastDraftFit = null;
        IsCapturingText = false;
        IsSlowRemoteRequest = false;
        if (IsEditableMode && !string.Equals(DraftText.Trim(), source.Trim(), StringComparison.Ordinal)) return;
        SourceText = source;
        if (!IsEditableMode) DraftText = source;
        OfflinePreviewNote = null;
        FallbackNotice = null;
        _completedFallbackEngine = null;
        _completedFallbackNotice = null;
        ResetTranslation(string.Empty);
        ErrorMessage = errorMessage;
        ErrorActionLabel = actionLabel;
        ErrorActionKind = actionKind;
        Phase = PopoverPhase.Error;
    }

    public void ConfigureUipiElevatedError()
    {
        ConfigureError(
            string.Empty,
            UIStrings.Errors.ElevatedWindow,
            UIStrings.Menu.TranslateImage,
            PopoverErrorActionKind.CaptureScreenRegion);
    }

    public void TriggerErrorAction()
    {
        if (!HasErrorAction || !IsErrorVisible) return;
        if (!IsEditableMode &&
            ErrorActionKind is PopoverErrorActionKind.DownloadLanguagePacks or PopoverErrorActionKind.OpenEngineSettings &&
            !string.IsNullOrWhiteSpace(_sourceText))
            BeginEditOriginal();
        ErrorActionRequested?.Invoke(ErrorActionKind);
    }

    public void RetryMissingOfflineTranslation()
    {
        // WHY: An engine switch, remote fallback, or further typing invalidates the local request that opened setup.
        if (CanAutoTranslateOfflineDraft && IsErrorVisible &&
            ErrorActionKind == PopoverErrorActionKind.DownloadLanguagePacks &&
            string.Equals(DraftText.Trim(), SourceText.Trim(), StringComparison.Ordinal) &&
            !string.IsNullOrWhiteSpace(SourceText))
        {
            RetranslateRequested?.Invoke(SourceText, _pickedSourceLanguage, _targetLanguage, EngineKind.OnDevice, _isLookingUpFocusedWord, true);
        }
    }

    public void ResetTranslation(string text)
    {
        _translationText = text;
        _selectedTranslationPhrase = null;
        IsTranslationCopied = false;
        IsCommandMeaningCopied = false;
        OnPropertyChanged(nameof(TranslationText));
        OnPropertyChanged(nameof(SelectedTranslationPhrase));
        OnPropertyChanged(nameof(CopyResultLabel));
        OnPropertyChanged(nameof(CopyTranslationButtonLabel));
        OnPropertyChanged(nameof(CanReadTranslation));
        OnPropertyChanged(nameof(IsPasteBackReady));
        OnPropertyChanged(nameof(SubmitLabel));
        OnPropertyChanged(nameof(CommandMeaning));
        OnPropertyChanged(nameof(HasCommandMeaning));
        OnPropertyChanged(nameof(HasUnchangedTermNotice));
        StreamReset?.Invoke();
    }

    private void RaisePhaseProperties()
    {
        OnPropertyChanged(nameof(IsDraftHelpVisible));
        OnPropertyChanged(nameof(IsLoadingVisible));
        OnPropertyChanged(nameof(IsErrorVisible));
        OnPropertyChanged(nameof(IsResultVisible));
        OnPropertyChanged(nameof(CanReadTranslation));
        OnPropertyChanged(nameof(CanRetranslate));
        OnPropertyChanged(nameof(IsPasteBackReady));
        OnPropertyChanged(nameof(SubmitLabel));
        OnPropertyChanged(nameof(CanMakeActiveDefault));
        OnPropertyChanged(nameof(ShowSlowOfflineSwitch));
        OnPropertyChanged(nameof(ShowErrorOfflineSwitch));
        OnPropertyChanged(nameof(CommandMeaning));
        OnPropertyChanged(nameof(HasCommandMeaning));
        OnPropertyChanged(nameof(HasUnchangedTermNotice));
    }

    public static string FormatLanguageDisplayName(string code) => FormatShortLanguage(code);

    private static string FormatShortLanguage(string code) => code.ToLowerInvariant() switch
    {
        "zh-hans" or "zh-cn" or "zh" => UIStrings.Text("Simplified Chinese", "简体中文"),
        "zh-hant" or "zh-tw" => UIStrings.Text("Traditional Chinese", "繁體中文"),
        "en" or "en-us" or "en-gb" => UIStrings.Text("English", "英语"),
        "ja" => UIStrings.Text("Japanese", "日语"),
        "ko" => UIStrings.Text("Korean", "韩语"),
        "fr" => UIStrings.Text("French", "法语"),
        "de" => UIStrings.Text("German", "德语"),
        "es" => UIStrings.Text("Spanish", "西班牙语"),
        "it" => UIStrings.Text("Italian", "意大利语"),
        "pt" or "pt-br" => UIStrings.Text("Portuguese", "葡萄牙语"),
        "ru" => UIStrings.Text("Russian", "俄语"),
        "ar" => UIStrings.Text("Arabic", "阿拉伯语"),
        "vi" => UIStrings.Text("Vietnamese", "越南语"),
        "th" => UIStrings.Text("Thai", "泰语"),
        "id" => UIStrings.Text("Indonesian", "印尼语"),
        "tr" => UIStrings.Text("Turkish", "土耳其语"),
        "nl" => UIStrings.Text("Dutch", "荷兰语"),
        "pl" => UIStrings.Text("Polish", "波兰语"),
        "uk" => UIStrings.Text("Ukrainian", "乌克兰语"),
        "hi" => UIStrings.Text("Hindi", "印地语"),
        _ => code
    };
}
