using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.App.ViewModels;

public sealed class EngineModelPickerViewModel : ObservableObject
{
    private enum StatusKind { None, Info, Success, Error }

    private readonly Func<string> _getModel;
    private readonly Action<string> _setModel;
    private readonly Func<bool> _canFetch;
    private readonly Func<CancellationToken, Task<IReadOnlyList<string>>>? _fetchModels;
    private readonly string _defaultValueWhenEmpty;

    private IReadOnlyList<ModelPresetData> _presets;
    private IReadOnlyList<string>? _fetchedIds;
    private IReadOnlyList<ModelChoiceItem> _choices = [];
    private int _selectedChoiceIndex;
    private bool _isCustomSelected;
    private string _customModelText = string.Empty;
    private bool _isRefreshing;
    private string? _statusMessage;
    private Func<string>? _statusBuilder;
    private StatusKind _statusKind;
    private CancellationTokenSource? _refreshCts;
    private int _refreshGeneration;
    private bool _syncing;

    public EngineModelPickerViewModel(
        IReadOnlyList<ModelPresetData> presets,
        Func<string> getModel,
        Action<string> setModel,
        string defaultValueWhenEmpty = "",
        Func<bool>? canFetch = null,
        Func<CancellationToken, Task<IReadOnlyList<string>>>? fetchModels = null)
    {
        _presets = presets ?? [];
        _getModel = getModel ?? throw new ArgumentNullException(nameof(getModel));
        _setModel = setModel ?? throw new ArgumentNullException(nameof(setModel));
        _defaultValueWhenEmpty = defaultValueWhenEmpty;
        _canFetch = canFetch ?? (() => false);
        _fetchModels = fetchModels;

        RebuildChoices(preserveCustomMode: false);
    }

    public string ModelFieldLabel => UIStrings.Settings.Model;
    public string CustomModelPlaceholder => UIStrings.Settings.CustomModelPlaceholder;
    public bool SupportsRefresh => _fetchModels is not null;
    public bool IsRefreshing => _isRefreshing;
    public bool CanRefresh => SupportsRefresh && !_isRefreshing;
    public string RefreshButtonLabel => _isRefreshing
        ? UIStrings.Settings.RefreshingModels
        : UIStrings.Settings.RefreshModels;

    public IReadOnlyList<ModelChoiceItem> Choices => _choices;

    public int SelectedChoiceIndex
    {
        get => _selectedChoiceIndex;
        set
        {
            if (value < 0 || value >= _choices.Count)
            {
                return;
            }

            if (_selectedChoiceIndex == value && !_syncing)
            {
                return;
            }

            _selectedChoiceIndex = value;
            OnPropertyChanged();

            if (_syncing)
            {
                return;
            }

            var choice = _choices[value];
            if (choice.IsCustomOption)
            {
                _isCustomSelected = true;
                var current = _getModel().Trim();
                _customModelText = current;
                OnPropertyChanged(nameof(IsCustomSelected));
                OnPropertyChanged(nameof(CustomModelText));
            }
            else
            {
                _isCustomSelected = false;
                OnPropertyChanged(nameof(IsCustomSelected));
                _setModel(choice.Value);
            }
        }
    }

    public bool IsCustomSelected => _isCustomSelected;

    public string CustomModelText
    {
        get => _customModelText;
        set
        {
            var next = value ?? string.Empty;
            if (string.Equals(_customModelText, next, StringComparison.Ordinal))
            {
                return;
            }

            _customModelText = next;
            OnPropertyChanged();
            if (!_syncing)
            {
                _setModel(next.Trim());
            }
        }
    }

    public string? StatusMessage => _statusMessage;
    public bool HasStatusMessage => !string.IsNullOrWhiteSpace(_statusMessage);
    public bool IsStatusSuccess => _statusKind == StatusKind.Success;
    public bool IsStatusError => _statusKind == StatusKind.Error;

    public void UpdatePresets(IReadOnlyList<ModelPresetData> presets, bool clearFetched = false)
    {
        _presets = presets ?? [];
        if (clearFetched)
        {
            CancelRefresh();
            _fetchedIds = null;
            SetStatus(null, StatusKind.None);
        }

        RebuildChoices(preserveCustomMode: false);
    }

    public void ResetFetchedModels()
    {
        CancelRefresh();
        _fetchedIds = null;
        SetStatus(null, StatusKind.None);
        RebuildChoices(preserveCustomMode: _isCustomSelected);
    }

    public void SyncFromSettings()
    {
        RebuildChoices(preserveCustomMode: false);
    }

    public void RefreshLocalization()
    {
        RebuildChoices(preserveCustomMode: _isCustomSelected);
        if (_statusBuilder is not null)
        {
            _statusMessage = _statusBuilder();
            OnPropertyChanged(nameof(StatusMessage));
        }
        OnPropertyChanged(nameof(ModelFieldLabel));
        OnPropertyChanged(nameof(CustomModelPlaceholder));
        OnPropertyChanged(nameof(RefreshButtonLabel));
    }

    public void NotifyConfigurationChanged()
    {
        OnPropertyChanged(nameof(CanRefresh));
    }

    public void CancelRefresh()
    {
        _refreshGeneration++;
        var cts = _refreshCts;
        _refreshCts = null;
        if (cts is not null)
        {
            // WHY: Only signal cancellation here; RefreshModelsAsync owns disposing its CancellationTokenSource in finally.
            try { cts.Cancel(); } catch (ObjectDisposedException) { }
        }

        if (_isRefreshing)
        {
            _isRefreshing = false;
            OnPropertyChanged(nameof(IsRefreshing));
            OnPropertyChanged(nameof(CanRefresh));
            OnPropertyChanged(nameof(RefreshButtonLabel));
        }
    }

    public void ClearStatus() => SetStatus(null, StatusKind.None);

    public async Task RefreshModelsAsync()
    {
        if (_fetchModels is null || _isRefreshing)
        {
            return;
        }

        if (!_canFetch())
        {
            SetStatus(() => UIStrings.Settings.ModelsFetchNeedsConfig, StatusKind.Info);
            return;
        }

        var generation = ++_refreshGeneration;
        var cts = new CancellationTokenSource(TimeSpan.FromSeconds(15));
        _refreshCts = cts;
        _isRefreshing = true;
        SetStatus(null, StatusKind.None);
        OnPropertyChanged(nameof(IsRefreshing));
        OnPropertyChanged(nameof(CanRefresh));
        OnPropertyChanged(nameof(RefreshButtonLabel));

        try
        {
            var fetched = await _fetchModels(cts.Token);
            if (generation != _refreshGeneration || cts.IsCancellationRequested)
            {
                return;
            }

            if (fetched.Count == 0)
            {
                _fetchedIds = null;
                RebuildChoices(preserveCustomMode: _isCustomSelected);
                SetStatus(() => UIStrings.Settings.ModelsFetchEmpty, StatusKind.Info);
            }
            else
            {
                var count = fetched.Count;
                _fetchedIds = fetched;
                RebuildChoices(preserveCustomMode: false);
                SetStatus(() => UIStrings.Settings.ModelsLoadedCount(count), StatusKind.Success);
            }
        }
        catch (OperationCanceledException)
        {
        }
        catch (Exception)
        {
            if (generation == _refreshGeneration)
            {
                SetStatus(() => UIStrings.Settings.ModelsFetchFailed, StatusKind.Error);
            }
        }
        finally
        {
            if (ReferenceEquals(_refreshCts, cts))
            {
                _refreshCts = null;
            }
            cts.Dispose();

            if (generation == _refreshGeneration && _isRefreshing)
            {
                _isRefreshing = false;
                OnPropertyChanged(nameof(IsRefreshing));
                OnPropertyChanged(nameof(CanRefresh));
                OnPropertyChanged(nameof(RefreshButtonLabel));
            }
        }
    }

    private void RebuildChoices(bool preserveCustomMode)
    {
        _syncing = true;
        try
        {
            _choices = ModelCatalog.BuildChoices(_presets, _fetchedIds);
            var raw = _getModel().Trim();
            var effective = string.IsNullOrEmpty(raw) ? _defaultValueWhenEmpty : raw;

            var matchedIndex = -1;
            if (!preserveCustomMode)
            {
                for (var i = 0; i < _choices.Count; i++)
                {
                    if (_choices[i].IsCustomOption)
                    {
                        continue;
                    }

                    if (string.Equals(_choices[i].Value, effective, StringComparison.OrdinalIgnoreCase))
                    {
                        matchedIndex = i;
                        break;
                    }
                }
            }

            if (matchedIndex >= 0)
            {
                _selectedChoiceIndex = matchedIndex;
                _isCustomSelected = false;
            }
            else
            {
                _selectedChoiceIndex = _choices.Count - 1;
                _isCustomSelected = true;
                _customModelText = raw;
            }

            OnPropertyChanged(nameof(Choices));
            OnPropertyChanged(nameof(SelectedChoiceIndex));
            OnPropertyChanged(nameof(IsCustomSelected));
            OnPropertyChanged(nameof(CustomModelText));
        }
        finally
        {
            _syncing = false;
        }
    }

    private void SetStatus(Func<string>? builder, StatusKind kind)
    {
        _statusBuilder = builder;
        _statusMessage = builder?.Invoke();
        _statusKind = kind;
        OnPropertyChanged(nameof(StatusMessage));
        OnPropertyChanged(nameof(HasStatusMessage));
        OnPropertyChanged(nameof(IsStatusSuccess));
        OnPropertyChanged(nameof(IsStatusError));
    }
}
