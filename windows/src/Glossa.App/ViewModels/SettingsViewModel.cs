using System.ComponentModel;
using System.Diagnostics;
using System.Windows.Input;
using Glossa.App.Services;
using Glossa.App.Theming;
using Glossa.Capture;
using Glossa.Core;
using Glossa.Core.Generated;
using Glossa.Engines;

namespace Glossa.App.ViewModels;

public enum SettingsSection
{
    General,
    Shortcuts,
    Screenshots,
    Engines,
    Privacy,
    ReadAloud,
    Updates
}

public sealed record ShortcutRowItem(
    string SlotId,
    string Title,
    string? HelpText,
    LogicalKeyChord? Chord,
    bool IsRecording,
    bool ShowPlainKeyWarning);

public sealed class SettingsViewModel : ObservableObject
{
    private enum SecretFeedbackKind { None, Saved, Removed, Error }

    private readonly ISettingsPersistence _persistence;
    private readonly ISecretStore _secrets;
    private readonly IStartupRegistration _startup;
    private readonly IChatGptAccount _chatGptAccount;
    private readonly SynchronizationContext? _uiContext;
    public UpdatePanelViewModel Updates { get; }
    public OfflineSetupViewModel Offline { get; }
    private readonly Func<EngineKind, string, CancellationToken, IAsyncEnumerable<string>> _trialRunner;
    private readonly Func<EngineKind, EngineSettings, CancellationToken, Task<IReadOnlyList<string>>>? _modelFetcher;
    private readonly ISpeechService _speech;
    private readonly ISpeechPackManager? _speechPackManager;
    public EngineModelPickerViewModel GeminiModelPicker { get; }
    public EngineModelPickerViewModel ChatGptModelPicker { get; }
    public EngineModelPickerViewModel ClaudeCodeModelPicker { get; }
    public EngineModelPickerViewModel ApiKeyModelPicker { get; }
    private IReadOnlyList<SpeechVoiceInfo>? _installedVoices;
    private bool _checkingVoices;

    private Settings _settings;
    private SettingsSection _activeSection = SettingsSection.General;
    private EngineKind _selectedEngineForConfig = EngineKind.OnDevice;
    private string? _recordingSlotId;
    private string? _shortcutError;

    private bool _chatGptSignedIn;
    private bool _chatGptSigningIn;
    private bool _chatGptSigningOut;
    private int _chatGptStateVersion;
    private CancellationTokenSource? _chatGptAuthCts;
    private string _apiKeyInput = string.Empty;
    private string _googleKeyInput = string.Empty;
    private string _geminiKeyInput = string.Empty;
    private bool _acceptedGeminiTerms = true;
    private string? _secretStatusFeedback;
    private SecretFeedbackKind _secretFeedbackKind;
    private bool _showKeyPageAddress;

    private bool _isTrialRunning;
    private string _trialStatusText = string.Empty;
    private string _trialOutputText = string.Empty;
    private bool _isTrialSuccess;
    private bool _isTrialError;
    private int _lastTrialTtftMs;
    private int _lastTrialTotalMs;
    private CancellationTokenSource? _trialCts;

    public event Action? OpenOnboardingRequested;
    public event Action<Settings>? SettingsSaved;
    public event Action? ChatGptAccountChanged;

    public SettingsViewModel(
        ISettingsPersistence persistence,
        ISecretStore secrets,
        IStartupRegistration startup,
        AppUpdaterService updater,
        Func<EngineKind, string, CancellationToken, IAsyncEnumerable<string>>? trialRunner = null,
        ISpeechService? speech = null,
        OfflineSetupViewModel? offline = null,
        Settings? currentSettings = null,
        IChatGptAccount? chatGptAccount = null,
        Func<EngineKind, EngineSettings, CancellationToken, Task<IReadOnlyList<string>>>? modelFetcher = null,
        ISpeechPackManager? speechPackManager = null)
    {
        _persistence = persistence;
        _secrets = secrets;
        _startup = startup;
        _chatGptAccount = chatGptAccount ?? new StubChatGptAccount();
        _modelFetcher = modelFetcher;
        _speechPackManager = speechPackManager;
        _uiContext = SynchronizationContext.Current;
        Offline = offline ?? new OfflineSetupViewModel(new StubOfflineModelCoordinator());
        _speech = speech ?? new StubSpeechService();
        _settings = currentSettings ?? _persistence.Load();
        _selectedEngineForConfig = _settings.Engines.Preferred;

        InitializeChatGptSignedInState();
        if (_chatGptAccount is ChatGptAccountService liveAccountService)
        {
            liveAccountService.AuthStateChanged += OnExternalChatGptAuthStateChanged;
        }

        Offline.PropertyChanged += OnOfflineChanged;

        GeminiModelPicker = new EngineModelPickerViewModel(
            EngineDefaults.GeminiModelPresets,
            getModel: () => _settings.Engines.GeminiModel,
            setModel: value => GeminiModel = value,
            defaultValueWhenEmpty: EngineDefaults.GeminiModel,
            canFetch: () => HasSavedGeminiKey,
            fetchModels: FetchModelsForEngine(EngineKind.Gemini));

        ChatGptModelPicker = new EngineModelPickerViewModel(
            EngineDefaults.ChatGptModelPresets,
            getModel: () => _settings.Engines.ChatGptModel,
            setModel: value => ChatGptModel = value,
            defaultValueWhenEmpty: string.Empty,
            canFetch: () => ChatGptSignedIn,
            fetchModels: FetchModelsForEngine(EngineKind.ChatGpt));

        ClaudeCodeModelPicker = new EngineModelPickerViewModel(
            EngineDefaults.ClaudeCodeModelPresets,
            getModel: () => _settings.Engines.ClaudeCodeModel,
            setModel: value => ClaudeCodeModel = value,
            defaultValueWhenEmpty: EngineDefaults.DefaultClaudeCodeModel);

        ApiKeyModelPicker = new EngineModelPickerViewModel(
            GetApiKeyModelPresetsForCurrentBaseUrl(),
            getModel: () => _settings.Engines.ApiKey.Model,
            setModel: value => ApiKeyModel = value,
            defaultValueWhenEmpty: string.Empty,
            canFetch: CanFetchApiKeyModels,
            fetchModels: FetchModelsForEngine(EngineKind.ApiKey));

        VoicePickers = [
            new("en", _settings.Speech, _speech, PersistSettings),
            new("zh-Hans", _settings.Speech, _speech, PersistSettings)
        ];
        SpeechPacks = EngineDefaults.SpeechOfflinePacks
            .Select(p => new SpeechPackItemViewModel(p, _speechPackManager, _settings.Speech, OnSpeechPacksChanged, _uiContext))
            .ToList();
        RefreshSpeechPacks();
        _speech.StateChanged += OnSpeechStateChanged;

        _trialRunner = trialRunner ?? DefaultStubTrialStreamAsync;
        ResetTrialIdleMessage();
        Updates = new UpdatePanelViewModel(updater, _settings, PersistSettings);
    }

    public Settings CurrentSettings => _settings;

    public SettingsSection ActiveSection
    {
        get => _activeSection;
        set
        {
            if (SetProperty(ref _activeSection, value))
            {
                CancelShortcutRecording();
                StopTrial();
                if (value != SettingsSection.Engines && _chatGptSigningIn)
                {
                    _chatGptAuthCts?.Cancel();
                }
                if (IsReadAloudSection) _ = LoadVoicesAsync();
                else foreach (var picker in VoicePickers) picker.Stop();
                RaiseSectionFlags();
            }
        }
    }

    public bool IsGeneralSection => _activeSection == SettingsSection.General;
    public bool IsShortcutsSection => _activeSection == SettingsSection.Shortcuts;
    public bool IsScreenshotsSection => _activeSection == SettingsSection.Screenshots;
    public bool IsEnginesSection => _activeSection == SettingsSection.Engines;
    public bool IsPrivacySection => _activeSection == SettingsSection.Privacy;
    public bool IsReadAloudSection => _activeSection == SettingsSection.ReadAloud;
    public bool IsUpdatesSection => _activeSection == SettingsSection.Updates;

    public string ActiveSectionTitle => _activeSection switch
    {
        SettingsSection.General => UIStrings.Settings.General,
        SettingsSection.Shortcuts => UIStrings.Settings.Shortcuts,
        SettingsSection.Screenshots => UIStrings.Settings.Screenshots,
        SettingsSection.Engines => UIStrings.Settings.Engines,
        SettingsSection.Privacy => UIStrings.Settings.Privacy,
        SettingsSection.ReadAloud => UIStrings.Settings.ReadAloud,
        SettingsSection.Updates => UIStrings.Settings.Updates,
        _ => UIStrings.Settings.General
    };

    public string WindowTitle => UIStrings.Settings.WindowTitle;
    public string NavGeneral => UIStrings.Settings.General;
    public string NavShortcuts => UIStrings.Settings.Shortcuts;
    public string NavScreenshots => UIStrings.Settings.Screenshots;
    public string NavEngines => UIStrings.Settings.Engines;
    public string NavPrivacy => UIStrings.Settings.Privacy;
    public string NavReadAloud => UIStrings.Settings.ReadAloud;
    public string NavUpdates => UIStrings.Settings.Updates;
    public string SetupGuideButtonLabel => UIStrings.Menu.SetUp;
    public string VersionDisplay => Updates.VersionDisplay;

    public ColorThemeId SelectedTheme
    {
        get => _settings.Theme;
        set
        {
            if (_settings.Theme != value)
            {
                _settings.Theme = value;
                ThemeManager.Shared.SetTheme(value);
                PersistSettings();
                OnPropertyChanged();
                OnPropertyChanged(nameof(IsGreenTheme));
                OnPropertyChanged(nameof(IsBlueTheme));
                OnPropertyChanged(nameof(IsNeutralTheme));
                OnPropertyChanged(nameof(IsAmberTheme));
            }
        }
    }

    public bool IsGreenTheme => SelectedTheme == ColorThemeId.Green;
    public bool IsBlueTheme => SelectedTheme == ColorThemeId.Blue;
    public bool IsNeutralTheme => SelectedTheme == ColorThemeId.Neutral;
    public bool IsAmberTheme => SelectedTheme == ColorThemeId.Amber;

    public string GreenTitle => UIStrings.IsChinese ? ThemeTokens.Green.DisplayNameZhHans : ThemeTokens.Green.DisplayNameEn;
    public string BlueTitle => UIStrings.IsChinese ? ThemeTokens.Blue.DisplayNameZhHans : ThemeTokens.Blue.DisplayNameEn;
    public string NeutralTitle => UIStrings.IsChinese ? ThemeTokens.Neutral.DisplayNameZhHans : ThemeTokens.Neutral.DisplayNameEn;
    public string AmberTitle => UIStrings.IsChinese ? ThemeTokens.Amber.DisplayNameZhHans : ThemeTokens.Amber.DisplayNameEn;

    public void CycleThemeByKeyboard(int delta)
    {
        ColorThemeId[] order = [ColorThemeId.Amber, ColorThemeId.Blue, ColorThemeId.Green, ColorThemeId.Neutral];
        var idx = Array.IndexOf(order, SelectedTheme);
        var next = Math.Clamp(idx + delta, 0, order.Length - 1);
        SelectedTheme = order[next];
    }

    public int InterfaceLanguageIndex
    {
        get => InterfaceLanguage.IndexOf(_settings.InterfaceLanguage);
        set
        {
            if (InterfaceLanguage.FromIndex(value) is { } mode && mode != _settings.InterfaceLanguage)
                SetInterfaceLanguage(mode);
        }
    }

    public void SetInterfaceLanguage(InterfaceLanguageMode mode)
    {
        _settings.InterfaceLanguage = mode;
        InterfaceLanguage.Apply(mode);
        PersistSettings();
        RefreshLocalization();
    }

    public void RefreshLocalization()
    {
        if (!_isTrialRunning && !HasTrialOutput) ResetTrialIdleMessage();
        Offline.RefreshLocalization();
        Updates.Refresh();
        GeminiModelPicker.RefreshLocalization();
        ChatGptModelPicker.RefreshLocalization();
        ClaudeCodeModelPicker.RefreshLocalization();
        ApiKeyModelPicker.RefreshLocalization();
        if (_installedVoices is not null)
            foreach (var picker in VoicePickers) picker.SetVoices(_installedVoices);
        OnPropertyChanged(string.Empty);
    }

    public bool LaunchAtLogin
    {
        get => _startup.IsEnabled || _settings.LaunchAtLogin;
        set
        {
            _settings.LaunchAtLogin = value;
            _startup.SetEnabled(value);
            PersistSettings();
            OnPropertyChanged();
        }
    }

    public bool ShowRightClickTranslate
    {
        get => _settings.ShowRightClickTranslate;
        set
        {
            if (_settings.ShowRightClickTranslate == value)
            {
                return;
            }

            _settings.ShowRightClickTranslate = value;
            PersistSettings();
            OnPropertyChanged();
        }
    }

    public IReadOnlyList<(EngineKind Kind, string Name)> AllEngineChoices =>
        Enum.GetValues<EngineKind>()
            .Select(k => (k, UIStrings.Engines.Name(k.ToWireId())))
            .ToList();

    public IReadOnlyList<string> EngineDisplayNames =>
        Enum.GetValues<EngineKind>()
            .Select(k => UIStrings.Engines.Name(k.ToWireId()))
            .ToList();

    public int PreferredEngineIndex
    {
        get => Array.IndexOf(Enum.GetValues<EngineKind>(), _settings.Engines.Preferred);
        set
        {
            var kinds = Enum.GetValues<EngineKind>();
            if (value < 0 || value >= kinds.Length || value == PreferredEngineIndex)
            {
                return;
            }

            TrySelectDefaultEngine(kinds[value]);
        }
    }

    public bool TrySelectDefaultEngine(EngineKind candidate)
    {
        if (!IsEngineConfigured(candidate))
        {
            SelectedEngineForConfig = candidate;
            ActiveSection = SettingsSection.Engines;
            OnPropertyChanged(nameof(PreferredEngineIndex));
            return false;
        }

        _settings.Engines.Preferred = candidate;
        PersistSettings();
        OnPropertyChanged(nameof(PreferredEngineIndex));
        OnPropertyChanged(nameof(IsSelectedConfigEngineDefault));
        return true;
    }

    public void SyncEngineDefaultFromExternal(EngineKind engine, string? model)
    {
        _settings.Engines.Preferred = engine;
        switch (engine)
        {
            case EngineKind.Gemini:
                _settings.Engines.GeminiModel = model?.Trim() ?? string.Empty;
                GeminiModelPicker.SyncFromSettings();
                break;
            case EngineKind.ChatGpt:
                _settings.Engines.ChatGptModel = model?.Trim() ?? string.Empty;
                ChatGptModelPicker.SyncFromSettings();
                break;
            case EngineKind.ClaudeCode:
                _settings.Engines.ClaudeCodeModel = string.IsNullOrWhiteSpace(model)
                    ? EngineDefaults.DefaultClaudeCodeModel
                    : model.Trim();
                ClaudeCodeModelPicker.SyncFromSettings();
                break;
            case EngineKind.ApiKey:
                _settings.Engines.ApiKey.Model = model?.Trim() ?? string.Empty;
                ApiKeyModelPicker.SyncFromSettings();
                break;
        }

        OnPropertyChanged(nameof(PreferredEngineIndex));
        OnPropertyChanged(nameof(IsSelectedConfigEngineDefault));
    }

    public IReadOnlyList<string> WritingEngineDisplayNames =>
        [UIStrings.Settings.SameAsDefault, .. EngineDisplayNames];

    public int WritingEngineIndex
    {
        get
        {
            if (_settings.Engines.Writing is not { } writing)
            {
                return 0;
            }

            var index = Array.IndexOf(Enum.GetValues<EngineKind>(), writing);
            return index >= 0 ? index + 1 : 0;
        }
        set
        {
            if (value < 0 || value == WritingEngineIndex)
            {
                return;
            }

            if (value == 0)
            {
                TrySelectWritingEngine(null);
                return;
            }

            var kinds = Enum.GetValues<EngineKind>();
            if (value - 1 < kinds.Length)
            {
                TrySelectWritingEngine(kinds[value - 1]);
            }
        }
    }

    public bool TrySelectWritingEngine(EngineKind? candidate)
    {
        if (candidate is { } kind && !IsEngineConfigured(kind))
        {
            SelectedEngineForConfig = kind;
            ActiveSection = SettingsSection.Engines;
            OnPropertyChanged(nameof(WritingEngineIndex));
            return false;
        }

        _settings.Engines.Writing = candidate;
        PersistSettings();
        OnPropertyChanged(nameof(WritingEngineIndex));
        return true;
    }

    public void SyncWritingEngineFromExternal(EngineKind? engine)
    {
        _settings.Engines.Writing = engine;
        OnPropertyChanged(nameof(WritingEngineIndex));
    }

    public string AccentThemeLabel => UIStrings.Settings.AccentTheme;
    public string InterfaceLanguageLabel => UIStrings.Settings.InterfaceLanguage;
    public string SystemDefaultLabel => UIStrings.Settings.SystemDefault;
    public string LaunchAtLoginLabel => UIStrings.Settings.LaunchAtLogin;
    public string ShowRightClickTranslateLabel => UIStrings.Settings.RightClickTranslate;
    public string ShowRightClickTranslateHelp => UIStrings.Settings.RightClickTranslateHelp;
    public string PreferredEngineLabel => UIStrings.Settings.PreferredEngine;
    public string WritingEngineLabel => UIStrings.Settings.WritingEngine;
    public string WritingEngineHelp => UIStrings.Settings.WritingEngineHelp;
    public string ManageOfflineLabel => UIStrings.Onboarding.ManageOffline;

    public string? RecordingSlotId => _recordingSlotId;
    public string? ShortcutError
    {
        get => _shortcutError;
        private set
        {
            if (SetProperty(ref _shortcutError, value))
            {
                OnPropertyChanged(nameof(HasShortcutError));
            }
        }
    }

    public bool HasShortcutError => !string.IsNullOrWhiteSpace(_shortcutError);

    public IReadOnlyList<ShortcutRowItem> ShortcutRows
    {
        get
        {
            var t = _settings.Triggers;
            return
            [
                BuildShortcutRow("primary", UIStrings.Settings.TriggerKey, UIStrings.Settings.TriggerKeyHelp, t.Primary),
                BuildShortcutRow("anywhere", UIStrings.Settings.AnywhereKey, null, t.Anywhere),
                BuildShortcutRow("input", UIStrings.Settings.InputKey, UIStrings.Settings.InputKeyHelp, t.Input),
                BuildShortcutRow("replace", UIStrings.Settings.ReplaceKey, UIStrings.Settings.ReplaceKeyHelp, t.Replace),
                BuildShortcutRow("image", UIStrings.Settings.ImageKey, UIStrings.Settings.ImageKeyHelp, t.Image),
                BuildShortcutRow("selectText", UIStrings.Settings.SelectTextKey, null, t.SelectText),
                BuildShortcutRow("reopen", UIStrings.Settings.ReopenKey, null, t.Reopen)
            ];
        }
    }

    public bool CanClearAllShortcuts => !_settings.Triggers.IsEmpty;
    public bool CanUndoClearShortcuts => _settings.Triggers.CanUndoClear;
    public string ClearOrUndoShortcutsLabel => CanUndoClearShortcuts
        ? UIStrings.Settings.UndoClearShortcuts
        : UIStrings.Settings.ClearAllShortcuts;
    public string ClearShortcutLabel => UIStrings.Settings.ClearShortcut;
    public string RestoreDefaultsLabel => UIStrings.Settings.RestoreDefaults;
    public string RecordPromptLabel => UIStrings.Settings.RecordPrompt;
    public string PrintableKeyHintLabel => UIStrings.Settings.PrintableKeyHelp;

    public void StartRecordingShortcut(string slotId)
    {
        _recordingSlotId = slotId;
        ShortcutError = null;
        OnPropertyChanged(nameof(RecordingSlotId));
        OnPropertyChanged(nameof(ShortcutRows));
    }

    public void CancelShortcutRecording()
    {
        if (_recordingSlotId is not null)
        {
            _recordingSlotId = null;
            ShortcutError = null;
            OnPropertyChanged(nameof(RecordingSlotId));
            OnPropertyChanged(nameof(ShortcutRows));
        }
    }

    public void ClearShortcutSlot(string slotId)
    {
        AssignSlotChord(slotId, null);
        _recordingSlotId = null;
        ShortcutError = null;
        PersistSettings();
        RaiseShortcutProperties();
    }

    public bool RecordKeyPress(Key key, ModifierKeys modifiers)
    {
        if (_recordingSlotId is null)
        {
            return false;
        }

        var actual = key == Key.System ? Key.LeftAlt : key;
        if (actual is Key.LeftShift or Key.RightShift or Key.LeftCtrl or Key.RightCtrl or Key.LeftAlt or Key.RightAlt or Key.LWin or Key.RWin)
        {
            return false;
        }

        if (actual == Key.Escape && modifiers == ModifierKeys.None)
        {
            CancelShortcutRecording();
            return true;
        }

        if (actual is Key.Delete or Key.Back && modifiers == ModifierKeys.None)
        {
            ClearShortcutSlot(_recordingSlotId);
            return true;
        }

        var keyName = LogicalKeyChord.NormalizeKeyName(actual.ToString());
        if (string.IsNullOrWhiteSpace(keyName))
        {
            return false;
        }

        var chord = new LogicalKeyChord(
            keyName,
            Shift: (modifiers & ModifierKeys.Shift) != 0,
            Ctrl: (modifiers & ModifierKeys.Control) != 0,
            Alt: (modifiers & ModifierKeys.Alt) != 0,
            Win: (modifiers & ModifierKeys.Windows) != 0);

        if (IsChordUsedByOtherSlot(_recordingSlotId, chord))
        {
            ShortcutError = UIStrings.Settings.DuplicateKey;
            return false;
        }

        AssignSlotChord(_recordingSlotId, chord);
        _recordingSlotId = null;
        ShortcutError = null;
        PersistSettings();
        RaiseShortcutProperties();
        return true;
    }

    public void ToggleClearOrUndoAllShortcuts()
    {
        CancelShortcutRecording();
        _settings.Triggers = _settings.Triggers.CanUndoClear
            ? _settings.Triggers.UndoClear()
            : _settings.Triggers.ClearAll();
        PersistSettings();
        RaiseShortcutProperties();
    }

    public void RestoreDefaultShortcuts()
    {
        CancelShortcutRecording();
        _settings.Triggers = TriggerKeys.RestoreDefaults();
        PersistSettings();
        RaiseShortcutProperties();
    }

    public int DefaultScreenshotViewIndex
    {
        get => _settings.Screenshots.DefaultView switch
        {
            ImageViewMode.TranslatedImage => 1,
            ImageViewMode.TextComparison => 2,
            _ => 0
        };
        set
        {
            // WHY: Rebuilding translated choices briefly clears the selection without a user action.
            if (value is < 0 or > 2 || value == DefaultScreenshotViewIndex) return;
            _settings.Screenshots.DefaultView = value switch
            {
                1 => ImageViewMode.TranslatedImage,
                2 => ImageViewMode.TextComparison,
                _ => ImageViewMode.SideBySide
            };
            PersistSettings();
            OnPropertyChanged();
        }
    }

    public bool AutoCopyCapturedImage
    {
        get => _settings.Screenshots.CopyCapturedImage;
        set
        {
            _settings.Screenshots.CopyCapturedImage = value;
            PersistSettings();
            OnPropertyChanged();
        }
    }

    public bool AutoCopyCapturedText
    {
        get => _settings.Screenshots.CopyCapturedText;
        set
        {
            _settings.Screenshots.CopyCapturedText = value;
            PersistSettings();
            OnPropertyChanged();
        }
    }

    public bool KeepLastScreenshot
    {
        get => _settings.Screenshots.KeepLastCapture;
        set
        {
            _settings.Screenshots.KeepLastCapture = value;
            PersistSettings();
            OnPropertyChanged();
        }
    }

    public string RetainLastScreenshotLabel => UIStrings.Settings.RetainLastScreenshot;
    public string AutoCopyImageLabel => UIStrings.Settings.AutoCopyImage;
    public string AutoCopyTextLabel => UIStrings.Settings.AutoCopyText;
    public string DefaultViewLabel => UIStrings.Text("Default image view", "默认截图视图");
    public IReadOnlyList<string> ScreenshotViewChoices =>
    [
        UIStrings.Image.SideBySideView,
        UIStrings.Image.TranslatedImageView,
        UIStrings.Image.TextComparisonView
    ];

    public string DefaultBadgeLabel => UIStrings.Text("Default", "默认");
    public string MakeDefaultButtonLabel => UIStrings.Popover.MakeDefault;
    public string ModelFieldLabel => UIStrings.Settings.Model;
    public string ProviderPresetFieldLabel => UIStrings.Settings.ProviderPreset;
    public string BaseUrlFieldLabel => UIStrings.Settings.BaseUrl;
    public string ApiKeyFieldLabel => UIStrings.Settings.ApiKey;
    public string GoogleKeyFieldLabel => UIStrings.Settings.GoogleKey;
    public string GeminiKeyFieldLabel => UIStrings.Text("Gemini API key", "Gemini 密钥");
    public string ClaudePathFieldLabel => UIStrings.Settings.ClaudePath;
    public string SaveButtonLabel => UIStrings.Settings.Save;
    public string RemoveButtonLabel => UIStrings.Settings.Remove;

    public EngineKind SelectedEngineForConfig
    {
        get => _selectedEngineForConfig;
        set
        {
            if (SetProperty(ref _selectedEngineForConfig, value))
            {
                StopTrial();
                CancelModelRefreshes();
                if (value != EngineKind.ChatGpt && _chatGptSigningIn)
                {
                    _chatGptAuthCts?.Cancel();
                }
                ResetTrialIdleMessage();
                SetSecretFeedback(null, SecretFeedbackKind.None);
                ShowKeyPageAddress = false;
                OnPropertyChanged(nameof(KeyPageUrl));
                OnPropertyChanged(nameof(HasKeyPage));
                OnPropertyChanged(nameof(KeyPageLabel));
                OnPropertyChanged(nameof(SelectedConfigEngineIndex));
                OnPropertyChanged(nameof(IsSelectedConfigEngineDefault));
                OnPropertyChanged(nameof(CanMakeSelectedConfigEngineDefault));
                OnPropertyChanged(nameof(IsSelectedEngineConfigured));
                OnPropertyChanged(nameof(SelectedEngineStatusText));
                RaiseEngineVisibilityFlags();
            }
        }
    }

    public int SelectedConfigEngineIndex
    {
        get => Array.IndexOf(Enum.GetValues<EngineKind>(), _selectedEngineForConfig);
        set
        {
            var kinds = Enum.GetValues<EngineKind>();
            if (value >= 0 && value < kinds.Length)
            {
                SelectedEngineForConfig = kinds[value];
            }
        }
    }

    public bool IsSelectedConfigEngineDefault => _selectedEngineForConfig == _settings.Engines.Preferred;
    public bool IsSelectedEngineConfigured => IsEngineConfigured(_selectedEngineForConfig);
    public bool CanMakeSelectedConfigEngineDefault => !IsSelectedConfigEngineDefault && IsSelectedEngineConfigured;

    public bool IsConfigOnDevice => _selectedEngineForConfig == EngineKind.OnDevice;
    public bool IsConfigChatGpt => _selectedEngineForConfig == EngineKind.ChatGpt;
    public bool IsConfigApiKey => _selectedEngineForConfig == EngineKind.ApiKey;
    public bool IsConfigClaudeCode => _selectedEngineForConfig == EngineKind.ClaudeCode;
    public bool IsConfigGoogleCloud => _selectedEngineForConfig == EngineKind.GoogleCloud;
    public bool IsConfigGemini => _selectedEngineForConfig == EngineKind.Gemini;

    public string? KeyPageUrl => _selectedEngineForConfig switch
    {
        EngineKind.Gemini => "https://aistudio.google.com/api-keys",
        EngineKind.GoogleCloud => "https://console.cloud.google.com/apis/credentials",
        _ => null
    };

    public bool HasKeyPage => KeyPageUrl is not null;
    public string KeyPageAddressHint => UIStrings.Text(
        "Copy this address into your browser to get a key.",
        "复制此地址，在浏览器中打开即可获取密钥。");

    public string KeyPageLabel
    {
        get
        {
            var provider = UIStrings.Engines.Name(_selectedEngineForConfig.ToWireId());
            return UIStrings.Text($"Get a {provider} API key ↗", $"获取 {provider} 密钥 ↗");
        }
    }

    public bool ShowKeyPageAddress
    {
        get => _showKeyPageAddress;
        set => SetProperty(ref _showKeyPageAddress, value);
    }

    public string SelectedEngineStatusText => IsSelectedEngineConfigured
        ? $"✓ {UIStrings.Settings.Configured}"
        : UIStrings.Text("Needs setup", "待配置");

    public void Detach()
    {
        StopTrial();
        CancelModelRefreshes();
        // WHY: Only cancel an interactive browser sign-in when closing Settings; allow in-flight remote sign-out revocation to finish.
        if (_chatGptSigningIn)
        {
            _chatGptAuthCts?.Cancel();
        }
        if (_chatGptAccount is ChatGptAccountService liveAccountService)
        {
            liveAccountService.AuthStateChanged -= OnExternalChatGptAuthStateChanged;
        }
        Offline.PropertyChanged -= OnOfflineChanged;
        Updates.Detach();
        _speech.StateChanged -= OnSpeechStateChanged;
        foreach (var picker in VoicePickers) picker.Stop();
        foreach (var pack in SpeechPacks) pack.CancelDownload();
    }

    private void OnOfflineChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (!string.IsNullOrEmpty(e.PropertyName)) return;
        OnPropertyChanged(nameof(IsSelectedEngineConfigured));
        OnPropertyChanged(nameof(SelectedEngineStatusText));
        OnPropertyChanged(nameof(CanMakeSelectedConfigEngineDefault));
        OnPropertyChanged(nameof(CanTestTranslation));
        OnPropertyChanged(nameof(TrialStatusText));
    }

    public bool ChatGptSignedIn
    {
        get => _chatGptSignedIn;
        private set
        {
            if (_chatGptSignedIn != value)
            {
                _chatGptSignedIn = value;
                RaiseChatGptAccountProperties();
            }
        }
    }

    public bool IsChatGptSigningIn => _chatGptSigningIn;
    public bool CanToggleChatGptAccount => !_chatGptSigningOut;

    public string ChatGptAccountStatusLabel => _chatGptSigningIn
        ? UIStrings.Text("Waiting for browser sign-in…", "正在等待浏览器登录…")
        : _chatGptSigningOut
            ? UIStrings.Text("Signing out…", "正在退出登录…")
            : ChatGptSignedIn
                ? UIStrings.Settings.SignedIn
                : UIStrings.Settings.NotSignedIn;

    public string ChatGptAccountButtonLabel => _chatGptSigningIn
        ? UIStrings.Popover.Cancel
        : ChatGptSignedIn
            ? UIStrings.Settings.SignOut
            : UIStrings.Settings.SignIn;

    public async Task ToggleChatGptSignInAsync()
    {
        if (_chatGptSigningOut)
        {
            return;
        }

        if (_chatGptSigningIn)
        {
            _chatGptAuthCts?.Cancel();
            return;
        }

        var signingOut = _chatGptSignedIn;
        var previousSignedIn = _chatGptSignedIn;
        var cts = new CancellationTokenSource();
        _chatGptAuthCts = cts;
        _chatGptSigningIn = !signingOut;
        _chatGptSigningOut = signingOut;
        SetChatGptFeedback(null, SecretFeedbackKind.None);
        RaiseChatGptAccountProperties();

        try
        {
            if (signingOut)
            {
                await _chatGptAccount.SignOutAsync(CancellationToken.None);
                ChatGptModelPicker.ResetFetchedModels();
                SetChatGptFeedback(UIStrings.Text("Signed out.", "已退出登录。"), SecretFeedbackKind.Removed);
            }
            else
            {
                await _chatGptAccount.SignInAsync(cts.Token);
                SetChatGptFeedback($"✓ {UIStrings.Settings.SignedIn}", SecretFeedbackKind.Saved);
            }
        }
        catch (OperationCanceledException) when (!signingOut && cts.IsCancellationRequested)
        {
            SetChatGptFeedback(null, SecretFeedbackKind.None);
        }
        catch (EngineException ex)
        {
            SetChatGptFeedback(ex.Message, SecretFeedbackKind.Error);
        }
        catch (Exception)
        {
            SetChatGptFeedback(
                UIStrings.Text("Could not complete ChatGPT account update. Try again.", "无法完成 ChatGPT 账号操作，请重试。"),
                SecretFeedbackKind.Error);
        }
        finally
        {
            _chatGptStateVersion++;
            try
            {
                _chatGptSignedIn = await _chatGptAccount.IsSignedInAsync(CancellationToken.None);
            }
            catch
            {
                _chatGptSignedIn = false;
                if (!HasSecretError)
                {
                    SetChatGptFeedback(
                        UIStrings.Text("Could not verify ChatGPT sign-in status. Try again.", "无法确认 ChatGPT 登录状态，请重试。"),
                        SecretFeedbackKind.Error);
                }
            }

            _chatGptSigningIn = false;
            _chatGptSigningOut = false;
            if (ReferenceEquals(_chatGptAuthCts, cts))
            {
                _chatGptAuthCts = null;
            }
            cts.Dispose();
            RaiseChatGptAccountProperties();
            if (_chatGptSignedIn != previousSignedIn || signingOut)
            {
                ChatGptAccountChanged?.Invoke();
            }
        }
    }

    private void SetChatGptFeedback(string? message, SecretFeedbackKind kind)
    {
        if (_selectedEngineForConfig == EngineKind.ChatGpt)
        {
            SetSecretFeedback(message, kind);
        }
    }

    private void InitializeChatGptSignedInState()
    {
        if (_chatGptAccount is StubChatGptAccount stubAccount)
        {
            _chatGptSignedIn = stubAccount.IsSignedIn;
            return;
        }

        var capturedVersion = _chatGptStateVersion;
        try
        {
            var initialSignedIn = _chatGptAccount.IsSignedInAsync(CancellationToken.None);
            if (initialSignedIn.IsCompletedSuccessfully)
            {
                _chatGptSignedIn = initialSignedIn.Result;
            }
            else if (initialSignedIn.IsFaulted)
            {
                _ = initialSignedIn.Exception;
                _chatGptSignedIn = false;
                SetChatGptFeedback(
                    UIStrings.Text("Could not verify ChatGPT sign-in status. Try again.", "无法确认 ChatGPT 登录状态，请重试。"),
                    SecretFeedbackKind.Error);
            }
            else
            {
                _ = RefreshChatGptSignedInAsync(initialSignedIn, capturedVersion);
            }
        }
        catch
        {
            _chatGptSignedIn = false;
            SetChatGptFeedback(
                UIStrings.Text("Could not verify ChatGPT sign-in status. Try again.", "无法确认 ChatGPT 登录状态，请重试。"),
                SecretFeedbackKind.Error);
        }
    }

    private void OnExternalChatGptAuthStateChanged()
    {
        if (_uiContext is not null && SynchronizationContext.Current != _uiContext)
        {
            _uiContext.Post(_ => ApplyExternalChatGptAuthStateChanged(), null);
            return;
        }

        ApplyExternalChatGptAuthStateChanged();
    }

    private void ApplyExternalChatGptAuthStateChanged()
    {
        if (_chatGptSigningIn || _chatGptSigningOut)
        {
            return;
        }

        var version = ++_chatGptStateVersion;
        try
        {
            var task = _chatGptAccount.IsSignedInAsync(CancellationToken.None);
            if (task.IsCompletedSuccessfully)
            {
                ChatGptSignedIn = task.Result;
            }
            else
            {
                _ = RefreshChatGptSignedInAsync(task, version);
            }
        }
        catch
        {
            ChatGptSignedIn = false;
            SetChatGptFeedback(
                UIStrings.Text("Could not verify ChatGPT sign-in status. Try again.", "无法确认 ChatGPT 登录状态，请重试。"),
                SecretFeedbackKind.Error);
        }
    }

    private async Task RefreshChatGptSignedInAsync(Task<bool> pending, int expectedVersion)
    {
        try
        {
            var signedIn = await pending;
            if (_chatGptStateVersion == expectedVersion)
            {
                ChatGptSignedIn = signedIn;
            }
        }
        catch
        {
            if (_chatGptStateVersion == expectedVersion)
            {
                ChatGptSignedIn = false;
                SetChatGptFeedback(
                    UIStrings.Text("Could not verify ChatGPT sign-in status. Try again.", "无法确认 ChatGPT 登录状态，请重试。"),
                    SecretFeedbackKind.Error);
            }
        }
    }

    private void RaiseChatGptAccountProperties()
    {
        if (!_chatGptSignedIn)
        {
            ChatGptModelPicker?.ResetFetchedModels();
        }
        ChatGptModelPicker?.NotifyConfigurationChanged();
        OnPropertyChanged(nameof(ChatGptSignedIn));
        OnPropertyChanged(nameof(IsChatGptSigningIn));
        OnPropertyChanged(nameof(CanToggleChatGptAccount));
        OnPropertyChanged(nameof(ChatGptAccountButtonLabel));
        OnPropertyChanged(nameof(ChatGptAccountStatusLabel));
        OnPropertyChanged(nameof(IsSelectedEngineConfigured));
        OnPropertyChanged(nameof(SelectedEngineStatusText));
        OnPropertyChanged(nameof(CanMakeSelectedConfigEngineDefault));
    }

    public string GeminiModel
    {
        get => _settings.Engines.GeminiModel;
        set
        {
            var next = value ?? string.Empty;
            if (string.Equals(_settings.Engines.GeminiModel, next, StringComparison.Ordinal))
            {
                return;
            }

            _settings.Engines.GeminiModel = next;
            PersistSettings();
            OnPropertyChanged();
            OnPropertyChanged(nameof(IsSelectedEngineConfigured));
            OnPropertyChanged(nameof(SelectedEngineStatusText));
            OnPropertyChanged(nameof(CanMakeSelectedConfigEngineDefault));
        }
    }

    public string ChatGptModel
    {
        get => _settings.Engines.ChatGptModel;
        set { _settings.Engines.ChatGptModel = value; PersistSettings(); OnPropertyChanged(); }
    }

    public IReadOnlyList<string> ApiKeyProviderDisplayNames
    {
        get
        {
            var list = new List<string>(EngineDefaults.ApiKeyProviderPresets.Count + 1)
            {
                UIStrings.Settings.ProviderCustom,
            };
            foreach (var preset in EngineDefaults.ApiKeyProviderPresets)
            {
                list.Add(preset.Name);
            }
            return list;
        }
    }

    public int SelectedApiKeyProviderIndex
    {
        get
        {
            var matched = ModelCatalog.MatchApiProviderByBaseUrl(_settings.Engines.ApiKey.BaseUrl);
            if (matched is null)
            {
                return 0;
            }

            for (var i = 0; i < EngineDefaults.ApiKeyProviderPresets.Count; i++)
            {
                if (string.Equals(EngineDefaults.ApiKeyProviderPresets[i].Id, matched.Id, StringComparison.OrdinalIgnoreCase))
                {
                    return i + 1;
                }
            }

            return 0;
        }
        set
        {
            // WHY: WPF ComboBox briefly pushes -1 when ItemsSource updates (e.g. during language switch).
            if (value < 0 || value > EngineDefaults.ApiKeyProviderPresets.Count || value == SelectedApiKeyProviderIndex)
            {
                return;
            }

            if (value == 0)
            {
                _settings.Engines.ApiKey.BaseUrl = string.Empty;
                _settings.Engines.ApiKey.Model = string.Empty;
                PersistSettings();
                OnPropertyChanged();
                OnPropertyChanged(nameof(ApiKeyBaseUrl));
                OnPropertyChanged(nameof(ApiKeyModel));
                OnPropertyChanged(nameof(ShowApiKeyGeminiWarning));
                ApiKeyModelPicker.UpdatePresets([], clearFetched: true);
                return;
            }

            var preset = EngineDefaults.ApiKeyProviderPresets[value - 1];
            _settings.Engines.ApiKey.BaseUrl = preset.BaseUrl;
            var defaultModel = preset.Models.FirstOrDefault(m => m.IsDefault)?.Id ?? preset.Models.FirstOrDefault()?.Id ?? string.Empty;
            _settings.Engines.ApiKey.Model = defaultModel;
            PersistSettings();
            OnPropertyChanged();
            OnPropertyChanged(nameof(ApiKeyBaseUrl));
            OnPropertyChanged(nameof(ApiKeyModel));
            OnPropertyChanged(nameof(ShowApiKeyGeminiWarning));
            ApiKeyModelPicker.UpdatePresets(preset.Models, clearFetched: true);
        }
    }

    public string ApiKeyBaseUrl
    {
        get => _settings.Engines.ApiKey.BaseUrl;
        set
        {
            _settings.Engines.ApiKey.BaseUrl = value;
            PersistSettings();
            OnPropertyChanged();
            OnPropertyChanged(nameof(SelectedApiKeyProviderIndex));
            OnPropertyChanged(nameof(ShowApiKeyGeminiWarning));
            ApiKeyModelPicker.UpdatePresets(GetApiKeyModelPresetsForCurrentBaseUrl(), clearFetched: true);
        }
    }

    public bool ShowApiKeyGeminiWarning =>
        _settings.Engines.ApiKey.BaseUrl.Contains("generativelanguage.googleapis.com", StringComparison.OrdinalIgnoreCase);

    public string ApiKeyModel
    {
        get => _settings.Engines.ApiKey.Model;
        set { _settings.Engines.ApiKey.Model = value; PersistSettings(); OnPropertyChanged(); }
    }

    public string ClaudeCodePath
    {
        get => _settings.Engines.ClaudeCodePath;
        set { _settings.Engines.ClaudeCodePath = value; PersistSettings(); OnPropertyChanged(); }
    }

    public string ClaudeCodeModel
    {
        get => _settings.Engines.ClaudeCodeModel;
        set { _settings.Engines.ClaudeCodeModel = value; PersistSettings(); OnPropertyChanged(); }
    }

    public string ApiKeyInput
    {
        get => _apiKeyInput;
        set => SetProperty(ref _apiKeyInput, value);
    }

    public string GoogleKeyInput
    {
        get => _googleKeyInput;
        set => SetProperty(ref _googleKeyInput, value);
    }

    public string GeminiKeyInput
    {
        get => _geminiKeyInput;
        set => SetProperty(ref _geminiKeyInput, value);
    }

    public bool AcceptedGeminiTerms
    {
        get => _acceptedGeminiTerms;
        set => SetProperty(ref _acceptedGeminiTerms, value);
    }

    public bool HasSavedApiKey => !string.IsNullOrWhiteSpace(_secrets.GetSecret(SecretKeys.ApiKey));
    public bool HasSavedGoogleKey => !string.IsNullOrWhiteSpace(_secrets.GetSecret(SecretKeys.GoogleCloudKey));
    public bool HasSavedGeminiKey => !string.IsNullOrWhiteSpace(_secrets.GetSecret(SecretKeys.GeminiKey));

    public string? SecretStatusFeedback => _secretStatusFeedback;
    public bool HasSecretFeedback => !string.IsNullOrWhiteSpace(_secretStatusFeedback);
    public bool IsSecretSavedSuccess => _secretFeedbackKind == SecretFeedbackKind.Saved;
    public bool HasSecretError => _secretFeedbackKind == SecretFeedbackKind.Error;

    private void SetSecretFeedback(string? message, SecretFeedbackKind kind)
    {
        _secretStatusFeedback = message;
        _secretFeedbackKind = kind;
        OnPropertyChanged(nameof(SecretStatusFeedback));
        OnPropertyChanged(nameof(HasSecretFeedback));
        OnPropertyChanged(nameof(IsSecretSavedSuccess));
        OnPropertyChanged(nameof(HasSecretError));
    }

    public string GeminiFreeTierWarning => UIStrings.Settings.GeminiNote;
    public string GeminiAgeTermsLabel => UIStrings.Text(
        "I’m 18 or older and meet the terms for professional or business use.",
        "我已满 18 岁，符合专业或商业用途的使用条件。");

    public bool SaveSecretForSelectedEngine()
    {
        switch (_selectedEngineForConfig)
        {
            case EngineKind.ApiKey:
                if (string.IsNullOrWhiteSpace(_apiKeyInput))
                {
                    SetSecretFeedback(UIStrings.Text("Paste your API key first.", "请先粘贴 API 密钥。"), SecretFeedbackKind.Error);
                    return false;
                }

                _secrets.SetSecret(SecretKeys.ApiKey, _apiKeyInput.Trim());
                _apiKeyInput = string.Empty;
                OnPropertyChanged(nameof(ApiKeyInput));
                OnPropertyChanged(nameof(HasSavedApiKey));
                break;

            case EngineKind.GoogleCloud:
                if (string.IsNullOrWhiteSpace(_googleKeyInput))
                {
                    SetSecretFeedback(UIStrings.Text("Paste your Google Cloud API key first.", "请先粘贴 Google Cloud 密钥。"), SecretFeedbackKind.Error);
                    return false;
                }

                _secrets.SetSecret(SecretKeys.GoogleCloudKey, _googleKeyInput.Trim());
                _googleKeyInput = string.Empty;
                OnPropertyChanged(nameof(GoogleKeyInput));
                OnPropertyChanged(nameof(HasSavedGoogleKey));
                break;

            case EngineKind.Gemini:
                if (!_acceptedGeminiTerms)
                {
                    SetSecretFeedback(UIStrings.Text(
                        "Confirm you meet the Gemini terms before saving.",
                        "请先确认你符合 Gemini 的使用条件。"), SecretFeedbackKind.Error);
                    return false;
                }
                if (!SecretKeys.IsValidGeminiKey(_geminiKeyInput))
                {
                    SetSecretFeedback(UIStrings.Text(
                        "Paste just the Gemini API key, without spaces or line breaks.",
                        "请粘贴 Gemini 密钥，去掉多余的空格和换行。"), SecretFeedbackKind.Error);
                    return false;
                }

                _secrets.SetSecret(SecretKeys.GeminiKey, _geminiKeyInput.Trim());
                _geminiKeyInput = string.Empty;
                OnPropertyChanged(nameof(GeminiKeyInput));
                OnPropertyChanged(nameof(HasSavedGeminiKey));
                break;
            default:
                return false;
        }

        SetSecretFeedback($"✓ {UIStrings.Settings.Saved} · {UIStrings.Settings.KeyStored}", SecretFeedbackKind.Saved);
        OnPropertyChanged(nameof(IsSelectedEngineConfigured));
        OnPropertyChanged(nameof(SelectedEngineStatusText));
        OnPropertyChanged(nameof(CanMakeSelectedConfigEngineDefault));
        return true;
    }

    public void RemoveSecretForSelectedEngine()
    {
        var key = _selectedEngineForConfig switch
        {
            EngineKind.ApiKey => SecretKeys.ApiKey,
            EngineKind.GoogleCloud => SecretKeys.GoogleCloudKey,
            EngineKind.Gemini => SecretKeys.GeminiKey,
            _ => null
        };

        if (key is not null)
        {
            _secrets.DeleteSecret(key);
            if (_selectedEngineForConfig == EngineKind.Gemini) GeminiModelPicker.ResetFetchedModels();
            else if (_selectedEngineForConfig == EngineKind.ApiKey) ApiKeyModelPicker.ResetFetchedModels();
            SetSecretFeedback(UIStrings.Settings.Removed, SecretFeedbackKind.Removed);
            OnPropertyChanged(nameof(HasSavedApiKey));
            OnPropertyChanged(nameof(HasSavedGoogleKey));
            OnPropertyChanged(nameof(HasSavedGeminiKey));
            OnPropertyChanged(nameof(IsSelectedEngineConfigured));
            OnPropertyChanged(nameof(SelectedEngineStatusText));
            OnPropertyChanged(nameof(CanMakeSelectedConfigEngineDefault));
        }
    }

    public void MakeSelectedConfigEngineDefault()
    {
        if (IsSelectedEngineConfigured)
        {
            _settings.Engines.Preferred = _selectedEngineForConfig;
            PersistSettings();
            OnPropertyChanged(nameof(PreferredEngineIndex));
            OnPropertyChanged(nameof(IsSelectedConfigEngineDefault));
            OnPropertyChanged(nameof(CanMakeSelectedConfigEngineDefault));
        }
    }

    public string TrialSampleSentence => EngineDefaults.TestSentence;
    public bool IsTrialRunning => _isTrialRunning;
    public string TrialButtonLabel => _isTrialRunning ? UIStrings.Popover.Cancel : UIStrings.Trial.TestTranslation;
    public bool CanTestTranslation => _isTrialRunning || !IsConfigOnDevice || Offline.CanTranslate;
    public string TrialStatusText => CanTestTranslation ? _trialStatusText : Offline.TrialUnavailable;
    public string TrialOutputText => _trialOutputText;
    public bool HasTrialOutput => !string.IsNullOrWhiteSpace(_trialOutputText);
    public bool IsTrialSuccess => _isTrialSuccess;
    public bool IsTrialError => _isTrialError;
    public int LastTrialTtftMs => _lastTrialTtftMs;
    public int LastTrialTotalMs => _lastTrialTotalMs;

    public async Task RunOrCancelTestTranslationAsync()
    {
        if (!CanTestTranslation) return;
        if (_isTrialRunning)
        {
            StopTrial();
            ResetTrialIdleMessage();
            return;
        }

        _trialCts = new CancellationTokenSource(TimeSpan.FromMilliseconds(EngineDefaults.TrialTimeoutMs));
        _isTrialRunning = true;
        _isTrialSuccess = false;
        _isTrialError = false;
        _trialOutputText = string.Empty;
        var engineName = UIStrings.Engines.Name(_selectedEngineForConfig.ToWireId());
        _trialStatusText = UIStrings.Trial.Waiting(engineName);
        RaiseTrialProperties();

        var sw = Stopwatch.StartNew();
        int? firstPieceMs = null;

        try
        {
            await foreach (var piece in _trialRunner(_selectedEngineForConfig, EngineDefaults.TestSentence, _trialCts.Token))
            {
                if (string.IsNullOrEmpty(piece))
                {
                    continue;
                }

                if (firstPieceMs is null)
                {
                    firstPieceMs = Math.Max(1, (int)sw.ElapsedMilliseconds);
                    _lastTrialTtftMs = firstPieceMs.Value;
                    _trialStatusText = UIStrings.Trial.Streaming(firstPieceMs.Value);
                }

                _trialOutputText += piece;
                if (_trialOutputText.Length > EngineDefaults.TrialMaxOutputBytes)
                {
                    throw new EngineException(EngineErrorKind.Incomplete, UIStrings.Errors.Incomplete);
                }

                RaiseTrialProperties();
            }

            sw.Stop();
            if (firstPieceMs is null)
            {
                throw new EngineException(EngineErrorKind.Incomplete, UIStrings.Errors.Incomplete);
            }

            _lastTrialTotalMs = Math.Max(firstPieceMs.Value, (int)sw.ElapsedMilliseconds);
            _isTrialSuccess = true;
            _trialStatusText = $"✓ {UIStrings.Trial.Finished(firstPieceMs.Value, _lastTrialTotalMs)}";
        }
        catch (OperationCanceledException)
        {
            if (_trialCts?.IsCancellationRequested == true && sw.ElapsedMilliseconds >= EngineDefaults.TrialTimeoutMs - 50)
            {
                _isTrialError = true;
                _trialStatusText = UIStrings.Errors.Timeout;
            }
        }
        catch (Exception ex)
        {
            _isTrialError = true;
            _trialOutputText = string.Empty;
            _trialStatusText = ex.Message;
        }
        finally
        {
            _trialCts?.Dispose();
            _trialCts = null;
            _isTrialRunning = false;
            RaiseTrialProperties();
        }
    }

    public void StopTrial()
    {
        _trialCts?.Cancel();
        _trialCts?.Dispose();
        _trialCts = null;
        _isTrialRunning = false;
        RaiseTrialProperties();
    }

    public bool ReuseRecentTranslations
    {
        get => _settings.Privacy.ReuseTranslations;
        set
        {
            _settings.Privacy.ReuseTranslations = value;
            PersistSettings();
            OnPropertyChanged();
        }
    }

    public string ReuseLabel => UIStrings.Settings.Reuse;
    public string ReuseDetailLabel => UIStrings.Settings.ReuseDetail;
    public string PrivacyNoteLabel => UIStrings.Settings.PrivacyNote;
    public string DpapiSecretNoteLabel => UIStrings.Settings.SecretNote;

    public IReadOnlyList<VoicePickerViewModel> VoicePickers { get; }
    public IReadOnlyList<SpeechPackItemViewModel> SpeechPacks { get; }
    public string LocalVoicesNote => UIStrings.Settings.LocalVoicesNote;
    public string SpeechSpeedLabel => UIStrings.Settings.SpeechSpeed;
    public string SpeechSlowToggleLabel => UIStrings.Settings.SpeechSlowSpeed;
    public string SpeechShortcutsHintLabel => UIStrings.Text(
        "In popovers and image windows: Ctrl+L reads original or selection, Ctrl+Shift+L reads translation, Ctrl+Alt+L toggles 0.75×.",
        "在浮窗与截图窗口中：Ctrl+L 朗读原文或选中内容，Ctrl+Shift+L 朗读译文，Ctrl+Alt+L 切换 0.75× 慢速。");
    public string SpeechOfflinePacksLabel => UIStrings.Settings.SpeechOfflinePacks;
    public string SpeechFallbackNoteLabel => UIStrings.Settings.SpeechFallbackNote;
    public string SpeechCloudSectionLabel => UIStrings.Settings.SpeechCloudSection;
    public string SpeechCloudToggleLabel => UIStrings.Settings.SpeechCloudToggle;
    public string SpeechCloudDisclosureLabel => UIStrings.Settings.SpeechCloudDisclosure;
    public string SpeechCloudProviderLabel => UIStrings.Settings.SpeechCloudProvider;
    public bool ShowSpeechFallbackNote => !SpeechPacks.Any(p => p.IsInstalled);

    public IReadOnlyList<string> CloudSpeechProviders =>
    [
        UIStrings.Engines.Gemini,
        UIStrings.Engines.GoogleCloud,
        UIStrings.Engines.ApiKey,
    ];

    public bool SlowShadowing
    {
        get => _settings.Speech.SlowShadowing;
        set
        {
            if (_settings.Speech.SlowShadowing == value) return;
            _settings.Speech.SlowShadowing = value;
            _speech.RetireCache();
            PersistSettings();
            OnPropertyChanged();
        }
    }

    public bool CloudSpeechEnabled
    {
        get => _settings.Speech.CloudEnabled;
        set
        {
            if (_settings.Speech.CloudEnabled == value) return;
            _settings.Speech.CloudEnabled = value;
            _speech.RetireCache();
            PersistSettings();
            OnPropertyChanged();
        }
    }

    public int CloudSpeechProviderIndex
    {
        get => _settings.Speech.CloudProvider switch
        {
            SpeechCloudProvider.GoogleCloud => 1,
            SpeechCloudProvider.OpenAiCompatible => 2,
            _ => 0,
        };
        set
        {
            var next = value switch
            {
                1 => SpeechCloudProvider.GoogleCloud,
                2 => SpeechCloudProvider.OpenAiCompatible,
                _ => SpeechCloudProvider.Gemini,
            };
            if (_settings.Speech.CloudProvider == next) return;
            _settings.Speech.CloudProvider = next;
            _speech.RetireCache();
            PersistSettings();
            OnPropertyChanged();
        }
    }

    public void RefreshSpeechPacks()
    {
        var installed = new HashSet<string>(
            _speechPackManager?.InstalledPackIds() ?? [],
            StringComparer.OrdinalIgnoreCase);
        foreach (var item in SpeechPacks)
        {
            item.RefreshStatus(installed.Contains(item.Id));
        }
        OnPropertyChanged(nameof(ShowSpeechFallbackNote));
    }

    private void OnSpeechPacksChanged()
    {
        _speech.RetireCache();
        RefreshSpeechPacks();
        PersistSettings();
    }

    private async Task LoadVoicesAsync()
    {
        if (_checkingVoices) return;
        _checkingVoices = true;
        try
        {
            _installedVoices = _speech is StubSpeechService
                ? _speech.GetInstalledVoices()
                : await Task.Run(() =>
                {
                    _speech.RefreshInstalledVoices();
                    return _speech.GetInstalledVoices();
                });
        }
        catch (Exception ex) when (ex is InvalidOperationException or System.Runtime.InteropServices.COMException)
        {
            _installedVoices = null;
        }
        finally
        {
            _checkingVoices = false;
        }
        foreach (var picker in VoicePickers) picker.SetVoices(_installedVoices);
    }

    private void OnSpeechStateChanged()
    {
        foreach (var picker in VoicePickers) picker.RefreshPlayback();
    }

    public void RequestOpenOnboarding() => OpenOnboardingRequested?.Invoke();

    private bool IsEngineConfigured(EngineKind kind) => kind switch
    {
        EngineKind.OnDevice => Offline.CanTranslate,
        EngineKind.ClaudeCode => true,
        EngineKind.ChatGpt => ChatGptSignedIn,
        EngineKind.ApiKey => HasSavedApiKey,
        EngineKind.GoogleCloud => HasSavedGoogleKey,
        EngineKind.Gemini => HasSavedGeminiKey && ModelCatalog.TryNormalizeGeminiModelId(_settings.Engines.GeminiModel, out _),
        _ => false
    };

    private IReadOnlyList<ModelPresetData> GetApiKeyModelPresetsForCurrentBaseUrl() =>
        ModelCatalog.MatchApiProviderByBaseUrl(_settings.Engines.ApiKey.BaseUrl)?.Models ?? [];

    private bool CanFetchApiKeyModels()
    {
        try
        {
            var url = SafeHttp.ResolveEndpoint(_settings.Engines.ApiKey.BaseUrl, "models");
            return SafeHttp.IsLoopbackHost(url) || HasSavedApiKey;
        }
        catch (EngineException)
        {
            return false;
        }
    }

    private Func<CancellationToken, Task<IReadOnlyList<string>>> FetchModelsForEngine(EngineKind kind) =>
        ct => _modelFetcher is not null
            ? _modelFetcher(kind, _settings.Engines, ct)
            : DefaultStubFetchModelsAsync(kind, ct);

    private static async Task<IReadOnlyList<string>> DefaultStubFetchModelsAsync(EngineKind kind, CancellationToken ct)
    {
        await Task.Delay(30, ct);
        return kind switch
        {
            EngineKind.Gemini => ["gemini-3.5-flash-lite", "gemini-helium", "gemini-4-hydrogen", "gemini-4-neon", "gemini-4-carbon"],
            EngineKind.ChatGpt => ["gpt-6-luna", "gpt-6.2-sol", "gpt-6.3-astra"],
            EngineKind.ApiKey => ["gpt-6-luna", "gpt-5.4-nano", "gpt-6.2-sol"],
            _ => [],
        };
    }

    private void CancelModelRefreshes()
    {
        GeminiModelPicker.CancelRefresh();
        GeminiModelPicker.ClearStatus();
        ChatGptModelPicker.CancelRefresh();
        ChatGptModelPicker.ClearStatus();
        ApiKeyModelPicker.CancelRefresh();
        ApiKeyModelPicker.ClearStatus();
    }

    private ShortcutRowItem BuildShortcutRow(string id, string title, string? help, LogicalKeyChord? chord) =>
        new(
            id,
            title,
            help,
            chord,
            string.Equals(_recordingSlotId, id, StringComparison.Ordinal),
            chord?.IsPlainCharacterKey == true);

    private bool IsChordUsedByOtherSlot(string targetSlot, LogicalKeyChord chord)
    {
        var t = _settings.Triggers;
        return (targetSlot != "primary" && t.Primary == chord) ||
               (targetSlot != "anywhere" && t.Anywhere == chord) ||
               (targetSlot != "input" && t.Input == chord) ||
               (targetSlot != "replace" && t.Replace == chord) ||
               (targetSlot != "image" && t.Image == chord) ||
               (targetSlot != "selectText" && t.SelectText == chord) ||
               (targetSlot != "reopen" && t.Reopen == chord);
    }

    private void AssignSlotChord(string slotId, LogicalKeyChord? chord)
    {
        switch (slotId)
        {
            case "primary": _settings.Triggers.Primary = chord; break;
            case "anywhere": _settings.Triggers.Anywhere = chord; break;
            case "input": _settings.Triggers.Input = chord; break;
            case "replace": _settings.Triggers.Replace = chord; break;
            case "image": _settings.Triggers.Image = chord; break;
            case "selectText": _settings.Triggers.SelectText = chord; break;
            case "reopen": _settings.Triggers.Reopen = chord; break;
        }
    }

    private void PersistSettings()
    {
        _persistence.Save(_settings);
        SettingsSaved?.Invoke(_settings);
    }

    private void ResetTrialIdleMessage()
    {
        _isTrialSuccess = false;
        _isTrialError = false;
        _trialOutputText = string.Empty;
        var name = UIStrings.Engines.Name(_selectedEngineForConfig.ToWireId());
        _trialStatusText = _selectedEngineForConfig == EngineKind.OnDevice
            ? UIStrings.Trial.LocalHint
            : UIStrings.Trial.RemoteHint(name);
        RaiseTrialProperties();
    }

    private static async IAsyncEnumerable<string> DefaultStubTrialStreamAsync(
        EngineKind kind,
        string sentence,
        [System.Runtime.CompilerServices.EnumeratorCancellation] CancellationToken ct)
    {
        await Task.Delay(24, ct);
        yield return "会议在 ";
        await Task.Delay(18, ct);
        yield return "9:30 开始。";
    }

    private void RaiseSectionFlags()
    {
        OnPropertyChanged(nameof(IsGeneralSection));
        OnPropertyChanged(nameof(IsShortcutsSection));
        OnPropertyChanged(nameof(IsScreenshotsSection));
        OnPropertyChanged(nameof(IsEnginesSection));
        OnPropertyChanged(nameof(IsPrivacySection));
        OnPropertyChanged(nameof(IsReadAloudSection));
        OnPropertyChanged(nameof(IsUpdatesSection));
        OnPropertyChanged(nameof(ActiveSectionTitle));
    }

    private void RaiseEngineVisibilityFlags()
    {
        OnPropertyChanged(nameof(CanTestTranslation));
        OnPropertyChanged(nameof(IsConfigOnDevice));
        OnPropertyChanged(nameof(IsConfigChatGpt));
        OnPropertyChanged(nameof(IsConfigApiKey));
        OnPropertyChanged(nameof(IsConfigClaudeCode));
        OnPropertyChanged(nameof(IsConfigGoogleCloud));
        OnPropertyChanged(nameof(IsConfigGemini));
    }

    private void RaiseShortcutProperties()
    {
        OnPropertyChanged(nameof(RecordingSlotId));
        OnPropertyChanged(nameof(ShortcutRows));
        OnPropertyChanged(nameof(CanClearAllShortcuts));
        OnPropertyChanged(nameof(CanUndoClearShortcuts));
        OnPropertyChanged(nameof(ClearOrUndoShortcutsLabel));
    }

    private void RaiseTrialProperties()
    {
        OnPropertyChanged(nameof(CanTestTranslation));
        OnPropertyChanged(nameof(IsTrialRunning));
        OnPropertyChanged(nameof(TrialButtonLabel));
        OnPropertyChanged(nameof(TrialStatusText));
        OnPropertyChanged(nameof(TrialOutputText));
        OnPropertyChanged(nameof(HasTrialOutput));
        OnPropertyChanged(nameof(IsTrialSuccess));
        OnPropertyChanged(nameof(IsTrialError));
    }
}
