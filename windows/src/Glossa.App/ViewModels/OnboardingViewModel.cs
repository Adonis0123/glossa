using System.ComponentModel;
using Glossa.App.Imaging;
using Glossa.App.Services;
using Glossa.Core;
using Glossa.Core.Generated;
using Glossa.Engines;

namespace Glossa.App.ViewModels;

public sealed class OnboardingViewModel : ObservableObject
{
    private readonly IAppClipboard _clipboard;
    private readonly Settings _settings;
    private readonly ISettingsPersistence? _persistence;
    private readonly OnDeviceTranslationEngine? _engine;
    private CancellationTokenSource? _trial;
    private string? _translation;
    private bool _trialFailed;
    private bool? _bookingCodeCopied;

    public event Action? OpenPracticeTicketWorkspaceRequested;
    public event Action? OpenEngineSettingsRequested;
    public event Action? OpenTranslateTextRequested;
    public event Action? LanguageChanged;

    public OnboardingViewModel(
        IAppClipboard clipboard,
        Settings? settings = null,
        OfflineSetupViewModel? offline = null,
        ISettingsPersistence? persistence = null,
        OnDeviceTranslationEngine? engine = null)
    {
        _clipboard = clipboard;
        _persistence = persistence;
        _settings = settings ?? persistence?.Load() ?? new Settings();
        _engine = engine;
        Offline = offline ?? new OfflineSetupViewModel(new StubOfflineModelCoordinator());
        Offline.PropertyChanged += OnOfflineChanged;
    }

    public OfflineSetupViewModel Offline { get; }
    public string BookingCode => SampleFixtures.PracticeBookingCode;
    public bool IsBookingCodeCopied => _bookingCodeCopied == true;
    public string CopiedCodeLabel => $"✓ {UIStrings.Popover.Copied} {BookingCode}";
    public string CopyBookingCodeLabel => _bookingCodeCopied switch
    {
        true => CopiedCodeLabel,
        false => UIStrings.Popover.CopyFailed,
        _ => UIStrings.Onboarding.CopyCode(BookingCode)
    };

    public int InterfaceLanguageIndex
    {
        get => InterfaceLanguage.IndexOf(_settings.InterfaceLanguage);
        set
        {
            if (InterfaceLanguage.FromIndex(value) is not { } mode || _settings.InterfaceLanguage == mode) return;
            _settings.InterfaceLanguage = mode;
            InterfaceLanguage.Apply(mode);
            _persistence?.Save(_settings);
            RefreshLocalization();
            LanguageChanged?.Invoke();
        }
    }

    public void RefreshLocalization()
    {
        Offline.RefreshLocalization();
        OnPropertyChanged(string.Empty);
    }

    public string WindowTitle => UIStrings.Onboarding.WindowTitle;
    public string Heading => UIStrings.Onboarding.Heading;
    public string IntroText => _settings.Triggers is { Primary: { } key, Image: { } image }
        ? UIStrings.Onboarding.Intro(key.ToCanonicalString(), image.ToCanonicalString())
        : UIStrings.Onboarding.IntroTray;
    public string SystemDefaultLabel => UIStrings.Settings.SystemDefault;
    public string LanguageLabel => UIStrings.Onboarding.LanguageLabel;
    public string PracticeTicketHeading => UIStrings.Onboarding.PracticeTicketHeading;
    public string PracticeTicketHint => UIStrings.Onboarding.PracticeTicketHint;
    public string TryTicketWorkspaceLabel => UIStrings.Onboarding.TryTicket;
    public string EngineSettingsLabel => UIStrings.Onboarding.EngineSettings;
    public string TranslateTextLabel => UIStrings.Menu.TranslateText;
    public string DoneLabel => UIStrings.Onboarding.HideGuide;

    public string SampleSentence => EngineTrialRunner.SampleSentence;
    public bool TrialFailed => _trialFailed;
    public bool HasTranslation => !string.IsNullOrWhiteSpace(_translation);
    public string TrialLabel => _trial is not null ? UIStrings.Popover.Cancel :
        TrialFailed ? UIStrings.Popover.Retry : UIStrings.Onboarding.TryOffline;
    public string TrialDetail => _trial is not null ? UIStrings.Onboarding.TrialRunning :
        TrialFailed ? UIStrings.Onboarding.TrialFailed : _translation ?? UIStrings.Onboarding.TrialPrompt;

    public async Task TryOfflineAsync()
    {
        if (_trial is not null)
        {
            _trial.Cancel();
            return;
        }
        if (!Offline.CanTranslate) return;

        using var operation = new CancellationTokenSource();
        _trial = operation;
        _trialFailed = false;
        _translation = null;
        RefreshTrial();
        try
        {
            using var preview = _engine is null ? new OnDeviceTranslationEngine(useStubs: true) : null;
            var result = await new EngineTrialRunner().RunAsync(_engine ?? preview!, ct: operation.Token);
            if (!operation.IsCancellationRequested) _translation = result.Translation;
        }
        catch (OperationCanceledException) when (operation.IsCancellationRequested) { }
        catch (EngineException)
        {
            _trialFailed = true;
            Offline.Refresh();
        }
        finally
        {
            _trial = null;
            RefreshTrial();
        }
    }

    private void RefreshTrial()
    {
        OnPropertyChanged(nameof(TrialLabel));
        OnPropertyChanged(nameof(TrialDetail));
        OnPropertyChanged(nameof(TrialFailed));
        OnPropertyChanged(nameof(HasTranslation));
    }

    private void OnOfflineChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (Offline.CanTranslate) return;
        _trial?.Cancel();
        if (!HasTranslation && !TrialFailed) return;
        _translation = null;
        _trialFailed = false;
        RefreshTrial();
    }

    public void CopyPracticeBookingCode()
    {
        _bookingCodeCopied = _clipboard.TrySetText(BookingCode);
        OnPropertyChanged(nameof(IsBookingCodeCopied));
        OnPropertyChanged(nameof(CopyBookingCodeLabel));
    }

    public void Detach()
    {
        Offline.PropertyChanged -= OnOfflineChanged;
        _trial?.Cancel();
    }

    public void OpenPracticeTicketWorkspace() => OpenPracticeTicketWorkspaceRequested?.Invoke();
    public void OpenEngineSettings() => OpenEngineSettingsRequested?.Invoke();
    public void OpenTranslateText() => OpenTranslateTextRequested?.Invoke();
}
