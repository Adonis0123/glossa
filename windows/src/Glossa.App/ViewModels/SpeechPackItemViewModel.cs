using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.App.ViewModels;

public sealed class SpeechPackItemViewModel : ObservableObject
{
    private readonly SpeechPackData _pack;
    private readonly ISpeechPackManager? _manager;
    private readonly SpeechSettings _preferences;
    private readonly Action _onChanged;
    private readonly SynchronizationContext? _uiContext;
    private CancellationTokenSource? _downloadCts;

    private bool _isInstalled;
    private bool _isDownloading;
    private double _progress;
    private string? _errorMessage;

    public SpeechPackItemViewModel(
        SpeechPackData pack,
        ISpeechPackManager? manager,
        SpeechSettings preferences,
        Action onChanged,
        SynchronizationContext? uiContext)
    {
        _pack = pack;
        _manager = manager;
        _preferences = preferences;
        _onChanged = onChanged;
        _uiContext = uiContext;
        DownloadCommand = new RelayCommand(() => _ = DownloadAsync());
        CancelCommand = new RelayCommand(CancelDownload);
        UseCommand = new RelayCommand(SetAsPreferred);
        RemoveCommand = new RelayCommand(Remove);
    }

    public string Id => _pack.Id;
    public bool IsPrimaryTier => _pack.Tier != "language";
    public string Title => _pack.Id switch
    {
        "matcha-zh-en" => UIStrings.Settings.SpeechDefaultPack,
        "kokoro-v1_0" => UIStrings.Settings.SpeechHighFidelityPack,
        "piper-en-us" => UIStrings.Text("English (US) · Piper Lessac (67 MB)", "英语（美音）· Piper Lessac（67 MB）"),
        "piper-zh-cn" => UIStrings.Text("Chinese · Piper Huayan (67 MB)", "中文 · Piper Huayan（67 MB）"),
        "piper-fr-fr" => UIStrings.Text("French · Piper Siwis (21 MB)", "法语 · Piper Siwis（21 MB）"),
        _ => $"{_pack.Id} ({_pack.DownloadMb} MB)",
    };

    public string Detail => _pack.Id switch
    {
        "matcha-zh-en" => UIStrings.Settings.SpeechDefaultPackDetail,
        "kokoro-v1_0" => UIStrings.Settings.SpeechHighFidelityPackDetail,
        _ => UIStrings.Text("Lightweight offline VITS voice verified by SHA-256.", "轻量离线神经语音，SHA-256 校验后本机运行。"),
    };

    public RelayCommand DownloadCommand { get; }
    public RelayCommand CancelCommand { get; }
    public RelayCommand UseCommand { get; }
    public RelayCommand RemoveCommand { get; }

    public bool IsInstalled => _isInstalled;
    public bool IsDownloading => _isDownloading;
    public bool CanDownload => !_isInstalled && !_isDownloading && _manager is not null;
    public bool IsActive => _isInstalled && string.Equals(_preferences.PreferredPackId, _pack.Id, StringComparison.OrdinalIgnoreCase);
    public bool CanUse => _isInstalled && IsPrimaryTier && !IsActive;
    public bool CanRemove => _isInstalled && !_isDownloading && _manager is not null;
    public double ProgressPercent => Math.Clamp(_progress * 100.0, 0, 100);
    public string ProgressLabel => $"{(int)Math.Round(ProgressPercent)}%";
    public string? ErrorMessage => _errorMessage;
    public bool HasError => !string.IsNullOrEmpty(_errorMessage);

    public string DownloadLabel => UIStrings.Text("Download", "下载");
    public string CancelLabel => UIStrings.Popover.Cancel;
    public string UseLabel => UIStrings.Text("Use", "设为默认");
    public string ActiveLabel => UIStrings.Text("Active", "使用中");
    public string RemoveLabel => UIStrings.Settings.Remove;
    public string RetryLabel => UIStrings.Popover.Retry;

    public void RefreshStatus(bool installed)
    {
        _isInstalled = installed;
        RaiseAll();
    }

    public void CancelDownload()
    {
        _downloadCts?.Cancel();
    }

    private async Task DownloadAsync()
    {
        if (_manager is null || _isDownloading) return;
        _errorMessage = null;
        _isDownloading = true;
        _progress = 0;
        _downloadCts = new CancellationTokenSource();
        RaiseAll();

        try
        {
            var progress = new Progress<double>(p => Post(() =>
            {
                _progress = p;
                OnPropertyChanged(nameof(ProgressPercent));
                OnPropertyChanged(nameof(ProgressLabel));
            }));
            var status = await _manager.InstallPackAsync(_pack.Id, progress, _downloadCts.Token).ConfigureAwait(false);
            Post(() =>
            {
                _isDownloading = false;
                _isInstalled = status.IsInstalled;
                _progress = 1.0;
                if (_isInstalled && IsPrimaryTier)
                {
                    _preferences.PreferredPackId = _pack.Id;
                }
                RaiseAll();
                _onChanged();
            });
        }
        catch (OperationCanceledException)
        {
            Post(() =>
            {
                _isDownloading = false;
                RaiseAll();
            });
        }
        catch (Exception ex)
        {
            Post(() =>
            {
                _isDownloading = false;
                _errorMessage = ex is SpeechEngineException se
                    ? se.Message
                    : UIStrings.Text("Download failed. Check your connection and retry.", "下载失败，请检查网络后重试。");
                RaiseAll();
            });
        }
        finally
        {
            _downloadCts?.Dispose();
            _downloadCts = null;
        }
    }

    private void SetAsPreferred()
    {
        if (!_isInstalled || !IsPrimaryTier) return;
        _preferences.PreferredPackId = _pack.Id;
        _onChanged();
    }

    private void Remove()
    {
        if (_manager is null || !_isInstalled) return;
        try
        {
            _manager.RemovePack(_pack.Id);
            _isInstalled = false;
            _errorMessage = null;
            _onChanged();
        }
        catch (Exception ex)
        {
            _errorMessage = ex.Message;
            RaiseAll();
        }
    }

    public void RaiseAll()
    {
        OnPropertyChanged(nameof(Title));
        OnPropertyChanged(nameof(Detail));
        OnPropertyChanged(nameof(IsInstalled));
        OnPropertyChanged(nameof(IsDownloading));
        OnPropertyChanged(nameof(CanDownload));
        OnPropertyChanged(nameof(IsActive));
        OnPropertyChanged(nameof(CanUse));
        OnPropertyChanged(nameof(CanRemove));
        OnPropertyChanged(nameof(ProgressPercent));
        OnPropertyChanged(nameof(ProgressLabel));
        OnPropertyChanged(nameof(ErrorMessage));
        OnPropertyChanged(nameof(HasError));
        OnPropertyChanged(nameof(DownloadLabel));
        OnPropertyChanged(nameof(CancelLabel));
        OnPropertyChanged(nameof(UseLabel));
        OnPropertyChanged(nameof(ActiveLabel));
        OnPropertyChanged(nameof(RemoveLabel));
        OnPropertyChanged(nameof(RetryLabel));
    }

    private void Post(Action action)
    {
        if (_uiContext is not null) _uiContext.Post(_ => action(), null);
        else action();
    }
}
