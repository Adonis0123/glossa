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
    bool IsDefault)
{
    public string CompactLabel => Kind switch
    {
        EngineKind.OnDevice => UIStrings.Text("Offline", "离线"),
        EngineKind.ClaudeCode => "Claude",
        EngineKind.GoogleCloud => "Google",
        EngineKind.ApiKey => "API",
        _ => UIStrings.Engines.Name(Kind.ToWireId())
    };
}

public sealed class PopoverViewModel : ObservableObject
{
    public const double SplitLayoutThreshold = 640.0;

    private PopoverPhase _phase = PopoverPhase.Result;
    private bool _isEditableMode;
    private bool _isPinned;
    private double _windowWidth = 432.0;
    private string _sourceText = string.Empty;
    private string _draftText = string.Empty;
    private (int Start, int Length)? _focusRange;
    private (int Start, int Length)? _targetFocusRange;
    private string _fullSentenceText = string.Empty;
    private string _fullSentenceTranslation = string.Empty;
    private (int Start, int Length)? _savedFocusRange;
    private (int Start, int Length)? _savedTargetFocusRange;
    private bool _isLookingUpFocusedWord;

    private string _translationText = string.Empty;
    private string? _offlinePreviewNote;
    private string? _fallbackNotice;
    private string? _captureNotice;
    private string? _errorMessage;
    private string? _errorActionLabel;
    private PopoverErrorActionKind _errorActionKind;

    private string? _pickedSourceLanguage;
    private string? _detectedSourceLanguage;
    private string _targetLanguage = "zh-Hans";

    private EngineKind _activeEngine = EngineKind.OnDevice;
    private EngineKind _defaultEngine = EngineKind.OnDevice;

    private bool _isOriginalCopied;
    private bool _isTranslationCopied;
    private bool _isReadingOriginal;
    private bool _isReadingTranslation;

    public event Action? DraftSuperseded;
    public event Action<string>? StreamPieceAppended;
    public event Action? StreamReset;
    public event Action<bool>? FocusableModeChanged;
    public event Action<PopoverErrorActionKind>? ErrorActionRequested;
    public event Action<string, string?, string, EngineKind, bool>? RetranslateRequested;

    public PopoverPhase Phase
    {
        get => _phase;
        set
        {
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
                OnPropertyChanged(nameof(IsDraftEmptyHintVisible));
                OnPropertyChanged(nameof(IsDraftHelpVisible));
                OnPropertyChanged(nameof(HasWordLookupChip));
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
            if (SetProperty(ref _windowWidth, value) && sideBySide != IsTwoPaneLayout)
            {
                OnPropertyChanged(nameof(IsTwoPaneLayout));
                OnPropertyChanged(nameof(IsSingleColumnLayout));
            }
        }
    }

    public bool IsTwoPaneLayout => _windowWidth >= SplitLayoutThreshold;
    public bool IsSingleColumnLayout => !IsTwoPaneLayout;

    public string SourceText
    {
        get => _sourceText;
        set
        {
            if (SetProperty(ref _sourceText, value))
            {
                OnPropertyChanged(nameof(FocusedWord));
                OnPropertyChanged(nameof(HasWordLookupChip));
                OnPropertyChanged(nameof(WordLookupChipLabel));
                OnPropertyChanged(nameof(CanReadOriginal));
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
                IsOriginalCopied = false;
                OnPropertyChanged(nameof(CanReadOriginal));
                OnPropertyChanged(nameof(CanSubmitDraft));
                OnPropertyChanged(nameof(IsDraftEmptyHintVisible));
                if (_isEditableMode)
                {
                    if (Phase is PopoverPhase.Loading or PopoverPhase.Streaming or PopoverPhase.Error &&
                        !string.Equals(value.Trim(), SourceText.Trim(), StringComparison.Ordinal))
                    {
                        DraftSuperseded?.Invoke();
                        OfflinePreviewNote = null;
                        Phase = PopoverPhase.EmptyDraft;
                        ResetTranslation(string.Empty);
                    }
                    if (string.IsNullOrWhiteSpace(value))
                    {
                        if (_pickedSourceLanguage is null)
                        {
                            _detectedSourceLanguage = null;
                            OnPropertyChanged(nameof(SourceLanguageDisplay));
                        }

                        Phase = PopoverPhase.EmptyDraft;
                        ResetTranslation(string.Empty);
                    }
                    else
                    {
                        ApplyDetectedLanguagesIfAuto(value);
                    }
                }
            }
        }
    }

    public bool CanSubmitDraft => !string.IsNullOrWhiteSpace(_draftText);
    public bool IsDraftHelpVisible => _isEditableMode && _phase == PopoverPhase.EmptyDraft;
    public bool IsDraftEmptyHintVisible => _isEditableMode && string.IsNullOrWhiteSpace(_draftText);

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

    public bool HasWordLookupChip => !_isEditableMode && (_isLookingUpFocusedWord || !string.IsNullOrWhiteSpace(FocusedWord));

    public string WordLookupChipLabel
    {
        get
        {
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

    public string? PickedSourceLanguage => _pickedSourceLanguage;
    public string TargetLanguage => _targetLanguage;

    public EngineKind ActiveEngine
    {
        get => _activeEngine;
        set
        {
            if (SetProperty(ref _activeEngine, value))
            {
                OnPropertyChanged(nameof(EngineChips));
                OnPropertyChanged(nameof(CanMakeActiveDefault));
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
                OnPropertyChanged(nameof(EngineChips));
                OnPropertyChanged(nameof(CanMakeActiveDefault));
            }
        }
    }

    public bool CanMakeActiveDefault => _activeEngine != _defaultEngine;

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
                return new EngineChipItem(k, label, k == _activeEngine, k == _defaultEngine);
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

    public bool CanReadOriginal => !string.IsNullOrWhiteSpace(_isEditableMode ? _draftText : _sourceText);
    public bool CanReadTranslation =>
        _phase is PopoverPhase.Result or PopoverPhase.FallbackResult &&
        !HasOfflinePreview &&
        !string.IsNullOrWhiteSpace(_translationText);

    public string CopyFailureLabel => UIStrings.Popover.CopyFailed;
    public string CopyOriginalButtonLabel => _isOriginalCopied ? $"✓ {UIStrings.Popover.Copied}" : UIStrings.Popover.CopyOriginal;
    public string CopyResultLabel => HasOfflinePreview ? UIStrings.Popover.CopyPreview : UIStrings.Popover.CopyTranslation;
    public string CopyTranslationButtonLabel => _isTranslationCopied ? $"✓ {UIStrings.Popover.Copied}" : CopyResultLabel;

    public string MoveTooltip => UIStrings.Popover.Move;
    public string PinTooltip => UIStrings.Popover.Pin;
    public string CloseTooltip => UIStrings.Popover.Close;
    public string EditTooltip => UIStrings.Popover.Edit;
    public string SwapTooltip => UIStrings.Popover.SwapLanguages;
    public string ReadAloudTooltip => UIStrings.Popover.ReadAloud;
    public string SubmitLabel => UIStrings.Popover.Submit;
    public string CancelLabel => UIStrings.Popover.Cancel;
    public string RetryLabel => UIStrings.Popover.Retry;
    public string MakeDefaultLabel => UIStrings.Popover.MakeDefault;
    public string TranslatingLabel => UIStrings.Popover.Translating;
    public string InputPlaceholder => UIStrings.Popover.Input;
    public string OriginalHeader => UIStrings.Popover.Original;
    public string TranslationHeader => UIStrings.Popover.Translation;
    public string EmptyDraftHint => UIStrings.Popover.DraftHint;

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
        IsEditableMode = false;
        _pickedSourceLanguage = null;
        _detectedSourceLanguage = detectedSource;
        _targetLanguage = targetLang;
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

    public void OpenEmptyDraft(string targetLang = "zh-Hans", EngineKind engine = EngineKind.OnDevice)
    {
        WindowWidth = Math.Max(WindowWidth, 680.0);
        IsEditableMode = true;
        _pickedSourceLanguage = null;
        _detectedSourceLanguage = null;
        _targetLanguage = targetLang;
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
            IsEditableMode = false;
            DraftText = _sourceText;
        }
    }

    public TargetLanguageRule.Analysis ApplyDetectedLanguagesIfAuto(string text)
    {
        var analysis = TargetLanguageRule.Analyze(text);
        if (_pickedSourceLanguage is null && !string.IsNullOrWhiteSpace(analysis.Source))
        {
            _detectedSourceLanguage = FormatShortLanguage(analysis.Source);
            _targetLanguage = analysis.Target;
            OnPropertyChanged(nameof(SourceLanguageDisplay));
            OnPropertyChanged(nameof(TargetLanguageDisplay));
        }

        return analysis;
    }

    public void SubmitDraft()
    {
        if (!CanSubmitDraft)
        {
            return;
        }

        SourceText = DraftText.Trim();
        FocusRange = null;
        TargetFocusRange = null;
        IsLookingUpFocusedWord = false;
        ApplyDetectedLanguagesIfAuto(SourceText);
        RetranslateRequested?.Invoke(SourceText, _pickedSourceLanguage, _targetLanguage, _activeEngine, false);
    }

    public void ToggleWordLookup(string? stubWordMeaning = null)
    {
        if (_isLookingUpFocusedWord)
        {
            IsLookingUpFocusedWord = false;
            SourceText = _fullSentenceText;
            FocusRange = _savedFocusRange;
            ResetTranslation(_fullSentenceTranslation);
            TargetFocusRange = _savedTargetFocusRange;
            Phase = PopoverPhase.Result;
            return;
        }

        var word = FocusedWord;
        if (string.IsNullOrWhiteSpace(word))
        {
            return;
        }

        _fullSentenceText = _sourceText;
        _fullSentenceTranslation = _translationText;
        _savedFocusRange = _focusRange;
        _savedTargetFocusRange = _targetFocusRange;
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
            RetranslateRequested?.Invoke(word, _pickedSourceLanguage, _targetLanguage, _activeEngine, true);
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
        _targetLanguage = newTarget;
        var nextSource = _translationText;
        SourceText = nextSource;
        DraftText = nextSource;
        FocusRange = null;
        TargetFocusRange = null;
        IsLookingUpFocusedWord = false;
        OnPropertyChanged(nameof(SourceLanguageDisplay));
        OnPropertyChanged(nameof(TargetLanguageDisplay));
        RetranslateRequested?.Invoke(nextSource, _pickedSourceLanguage, _targetLanguage, _activeEngine, false);
    }

    public void SwitchEngine(EngineKind engine)
    {
        ActiveEngine = engine;
        var text = _isEditableMode ? _draftText : _sourceText;
        if (!string.IsNullOrWhiteSpace(text))
        {
            RetranslateRequested?.Invoke(text, _pickedSourceLanguage, _targetLanguage, engine, _isLookingUpFocusedWord);
        }
    }

    public void BeginStreaming(string? offlinePreviewText = null, string? waitingEngineName = null)
    {
        CaptureNotice = null;
        IsOriginalCopied = false;
        IsTranslationCopied = false;
        FallbackNotice = null;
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

    // WHY: Replacing the buffer while a result streams would clear the user's text selection.
    public void AppendStreamPiece(string piece)
    {
        if (string.IsNullOrEmpty(piece))
        {
            return;
        }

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
        OfflinePreviewNote = null;
        Phase = HasFallbackNotice ? PopoverPhase.FallbackResult : PopoverPhase.Result;
        OnPropertyChanged(nameof(CanReadTranslation));
    }

    public void ConfigureFallbackResult(string source, string translation, EngineKind fallbackEngine, string reason)
    {
        IsEditableMode = false;
        SourceText = source;
        DraftText = source;
        FocusRange = null;
        TargetFocusRange = null;
        OfflinePreviewNote = null;
        ErrorMessage = null;
        ErrorActionLabel = null;
        ErrorActionKind = PopoverErrorActionKind.None;
        ActiveEngine = fallbackEngine;
        FallbackNotice = UIStrings.Popover.FellBack(UIStrings.Engines.Name(fallbackEngine.ToWireId()), reason);
        ResetTranslation(translation);
        Phase = PopoverPhase.FallbackResult;
    }

    public void ConfigureError(
        string source,
        string errorMessage,
        string? actionLabel,
        PopoverErrorActionKind actionKind)
    {
        if (IsEditableMode && !string.Equals(DraftText.Trim(), source.Trim(), StringComparison.Ordinal)) return;
        SourceText = source;
        if (!IsEditableMode) DraftText = source;
        OfflinePreviewNote = null;
        FallbackNotice = null;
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
        if (!IsEditableMode && ErrorActionKind == PopoverErrorActionKind.DownloadLanguagePacks)
            BeginEditOriginal();
        ErrorActionRequested?.Invoke(ErrorActionKind);
    }

    public void RetryMissingOfflineTranslation()
    {
        // WHY: An engine switch or further typing invalidates the request that opened setup.
        if (IsEditableMode && IsErrorVisible && ErrorActionKind == PopoverErrorActionKind.DownloadLanguagePacks &&
            ActiveEngine == EngineKind.OnDevice && DraftText.Trim() == SourceText.Trim())
            SubmitDraft();
    }

    public void ResetTranslation(string text)
    {
        _translationText = text;
        IsTranslationCopied = false;
        OnPropertyChanged(nameof(TranslationText));
        OnPropertyChanged(nameof(CanReadTranslation));
        StreamReset?.Invoke();
    }

    private void RaisePhaseProperties()
    {
        OnPropertyChanged(nameof(IsDraftHelpVisible));
        OnPropertyChanged(nameof(IsLoadingVisible));
        OnPropertyChanged(nameof(IsErrorVisible));
        OnPropertyChanged(nameof(IsResultVisible));
        OnPropertyChanged(nameof(CanReadTranslation));
    }

    private static string FormatShortLanguage(string code) => code.ToLowerInvariant() switch
    {
        "zh-hans" or "zh-cn" or "zh" => UIStrings.Text("Simplified Chinese", "简体中文"),
        "zh-hant" or "zh-tw" => UIStrings.Text("Traditional Chinese", "繁體中文"),
        "en" or "en-us" => UIStrings.Text("English", "英语"),
        "ja" => UIStrings.Text("Japanese", "日语"),
        "ko" => UIStrings.Text("Korean", "韩语"),
        "fr" => UIStrings.Text("French", "法语"),
        "de" => UIStrings.Text("German", "德语"),
        _ => code
    };
}
