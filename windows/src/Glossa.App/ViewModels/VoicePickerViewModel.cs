using Glossa.Capture;
using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.App.ViewModels;

public sealed record VoiceChoice(string Id, string Name);

public sealed class VoicePickerViewModel : ObservableObject
{
    private readonly string _language;
    private readonly SpeechSettings _preferences;
    private readonly ISpeechService _speech;
    private readonly Action _save;
    private bool _failed;

    public VoicePickerViewModel(string language, SpeechSettings preferences, ISpeechService speech, Action save)
    {
        _language = language;
        _preferences = preferences;
        _speech = speech;
        _save = save;
        Preview = new RelayCommand(TogglePreview);
    }

    public string LanguageLabel => _language == "en" ? "English" : "简体中文";
    public RelayCommand Preview { get; }
    public IReadOnlyList<VoiceChoice> Choices { get; private set; } = [];
    public bool IsLoading { get; private set; } = true;
    public bool CanPreview => !IsLoading && Choices.Count > 1;
    private SpeechPlaybackState Playback => _speech.GetState(this, SpeechSide.Preview);
    public string IdleLabel => UIStrings.Settings.PreviewVoice;
    public string PreviewLabel => Playback is SpeechPlaybackState.Speaking or SpeechPlaybackState.Preparing
        ? UIStrings.Popover.StopReading : IdleLabel;

    public string? Hint => IsLoading ? UIStrings.Settings.LoadingVoices
        : _failed || Playback == SpeechPlaybackState.Failed ? UIStrings.Settings.VoiceFailed
        : !CanPreview || Playback == SpeechPlaybackState.Unavailable ? UIStrings.Settings.MissingVoice
        : null;

    public int SelectedIndex
    {
        get
        {
            if (Choices.Count == 0) return -1;
            var stored = _preferences.Voices.GetValueOrDefault(_language);
            for (var i = 1; i < Choices.Count; i++)
            {
                if (string.Equals(Choices[i].Id, stored, StringComparison.OrdinalIgnoreCase) ||
                    string.Equals(Choices[i].Name, stored, StringComparison.OrdinalIgnoreCase))
                    return i;
            }
            return 0;
        }
        set
        {
            if (!CanPreview || value < 0 || value >= Choices.Count || value == SelectedIndex) return;
            Stop();
            if (value == 0)
                _preferences.Voices.Remove(_language);
            else
                _preferences.Voices[_language] = Choices[value].Id;
            _save();
            OnPropertyChanged();
        }
    }

    public void SetVoices(IReadOnlyList<SpeechVoiceInfo>? voices)
    {
        IsLoading = false;
        _failed = voices is null;
        Choices = [
            new(SpeechLanguageMapper.AutomaticVoicePreference, UIStrings.Settings.VoiceAutomatic),
            .. (voices ?? []).Where(v => v.IsDirectlySelectableInSapi && SpeechLanguageMapper.VoiceMatchesLanguage(v, _language))
                .Select(v => new VoiceChoice(v.Id, v.Name))
        ];
        OnPropertyChanged(nameof(IdleLabel));
        OnPropertyChanged(nameof(Choices));
        OnPropertyChanged(nameof(SelectedIndex));
        OnPropertyChanged(nameof(IsLoading));
        OnPropertyChanged(nameof(CanPreview));
        RefreshPlayback();
    }

    public void RefreshPlayback()
    {
        OnPropertyChanged(nameof(PreviewLabel));
        OnPropertyChanged(nameof(Hint));
    }

    public void Stop() => _speech.StopForOwner(this);

    private void TogglePreview()
    {
        if (!CanPreview) return;
        var sample = _language == "en" ? EngineDefaults.TestSentence : EngineDefaults.ExpectedStubChinese;
        _speech.ToggleSpeak(sample, _language, this, SpeechSide.Preview, _preferences.Voices);
    }
}
