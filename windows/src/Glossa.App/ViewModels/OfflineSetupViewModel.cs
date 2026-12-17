using System.IO;
using System.Net.Http;
using Glossa.App.Services;
using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.App.ViewModels;

// WHY: Setup in Settings and the guide must observe the same download on the UI dispatcher.
public sealed class OfflineSetupViewModel : ObservableObject, IDisposable
{
    private enum Failure { None, Network, Verification, Storage, Other }

    private readonly IOfflineModelCoordinator _models;
    private OfflineModelReadiness _readiness;
    private Failure _failure;
    private CancellationTokenSource? _cancellation;
    private Task? _download;
    private int _percent;
    private bool _disposed;

    public OfflineSetupViewModel(IOfflineModelCoordinator models)
    {
        _models = models;
        _readiness = models.CheckReadiness();
        _models.ReadinessChanged += UpdateReadiness;
    }

    public event Action? TranslationBecameReady;

    public bool CanTranslate => _readiness.IsTranslationReady && !NeedsRuntime;
    public bool IsOcrReady => _readiness.IsOcrReady && !NeedsRuntime;
    public bool NeedsRuntime => !_readiness.HasRuntime;
    public bool IsDownloading => _download is not null;
    public bool CanCancel => _cancellation is { IsCancellationRequested: false };
    public bool ShowDownload => !IsDownloading && !_readiness.IsAllReady && !NeedsRuntime;
    public bool HasError => _failure != Failure.None;
    public int ProgressPercent => _percent;

    public string Heading => CanTranslate ? UIStrings.Onboarding.TranslationReady : UIStrings.Onboarding.OfflineTitle;
    public string PairLabel => UIStrings.Onboarding.LocalPair;
    public string CancelLabel => UIStrings.Popover.Cancel;
    public string RuntimeHelp => UIStrings.Onboarding.RuntimeHelp;
    public string DownloadLabel => HasError ? UIStrings.Popover.Retry :
        _readiness.HasPartialDownload ? UIStrings.Onboarding.ContinueDownload :
        CanTranslate ? UIStrings.Onboarding.DownloadOcr(_readiness.DownloadMegabytes) :
        UIStrings.Onboarding.DownloadWithSize(_readiness.DownloadMegabytes);

    public string TrialUnavailable => NeedsRuntime ? UIStrings.Onboarding.TrialRuntime :
        IsDownloading ? UIStrings.Onboarding.TrialWaiting : UIStrings.Onboarding.TrialMissing;

    public string Detail => _readiness switch
    {
        { HasRuntime: false } => UIStrings.Onboarding.RuntimeMissing,
        { IsAllReady: true } => UIStrings.Onboarding.AllReady,
        _ when IsDownloading => UIStrings.Onboarding.BackgroundHint,
        { HasPartialDownload: true } => UIStrings.Onboarding.ResumeDetail,
        { IsTranslationReady: true } => UIStrings.Onboarding.OcrDetail,
        { IsOcrReady: true } => UIStrings.Onboarding.TranslationDetail,
        _ => UIStrings.Onboarding.OfflineDetail
    };

    public string ProgressLabel => !CanCancel ? UIStrings.Onboarding.Cancelling :
        CanTranslate ? UIStrings.Onboarding.DownloadingOcr(_percent) : UIStrings.Onboarding.DownloadingText(_percent);

    public string ErrorMessage => _failure switch
    {
        Failure.Network => UIStrings.Onboarding.NetworkError,
        Failure.Verification => UIStrings.Onboarding.VerifyFailed,
        Failure.Storage => UIStrings.Onboarding.DiskError,
        Failure.Other => UIStrings.Onboarding.SetupError,
        _ => string.Empty
    };

    public void Refresh()
    {
        if (!IsDownloading) UpdateReadiness(_models.CheckReadiness());
    }

    public void RefreshLocalization() => OnPropertyChanged(string.Empty);

    public Task DownloadAsync()
    {
        ObjectDisposedException.ThrowIf(_disposed, this);
        if (_download is not null) return _download;
        Refresh();
        if (!ShowDownload) return Task.CompletedTask;

        // WHY: Publish the task before notifying bindings, including when a stub completes synchronously.
        var completion = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        _download = completion.Task;
        _cancellation = new CancellationTokenSource();
        _failure = Failure.None;
        _percent = 0;
        OnPropertyChanged(string.Empty);
        _ = RunDownloadAsync(_cancellation, completion);
        return completion.Task;
    }

    private async Task RunDownloadAsync(CancellationTokenSource operation, TaskCompletionSource completion)
    {
        var progress = new UiSafeProgress(value =>
        {
            // WHY: A dispatcher callback from a previous attempt can arrive after Cancel or Retry.
            if (_disposed || _cancellation != operation || operation.IsCancellationRequested) return;
            var percent = Math.Clamp((int)Math.Floor(value * 100), 0, 99);
            if (percent <= _percent) return;
            _percent = percent;
            OnPropertyChanged(nameof(ProgressPercent));
            OnPropertyChanged(nameof(ProgressLabel));
        });

        try
        {
            var status = await _models.DownloadMissingModelsAsync(progress, operation.Token);
            UpdateReadiness(status);
            if (!status.IsAllReady) _failure = Failure.Other;
        }
        catch (OperationCanceledException) when (operation.IsCancellationRequested)
        {
            // WHY: User cancellation is not a failed download.
        }
        catch (Exception error)
        {
            // WHY: Network exceptions may contain a signed redirect URL or a private path.
            _failure = error switch
            {
                InvalidDataException or EngineException { Kind: EngineErrorKind.InvalidResponse } => Failure.Verification,
                OperationCanceledException or HttpRequestException or HttpIOException or EngineException => Failure.Network,
                IOException or UnauthorizedAccessException => Failure.Storage,
                _ => Failure.Other
            };
        }
        finally
        {
            _cancellation = null;
            _download = null;
            operation.Dispose();
            if (!_disposed)
            {
                Refresh();
                _percent = _readiness.IsAllReady ? 100 : 0;
                OnPropertyChanged(nameof(ProgressPercent));
                OnPropertyChanged(string.Empty);
            }
            completion.TrySetResult();
        }
    }

    public void Cancel()
    {
        if (!CanCancel) return;
        _cancellation?.Cancel();
        OnPropertyChanged(nameof(CanCancel));
        OnPropertyChanged(nameof(ProgressLabel));
    }

    private void UpdateReadiness(OfflineModelReadiness state)
    {
        if (_disposed || _readiness == state) return;
        var couldTranslate = CanTranslate;
        _readiness = state;
        if (state.IsAllReady) _failure = Failure.None;
        OnPropertyChanged(string.Empty);
        if (!couldTranslate && CanTranslate) TranslationBecameReady?.Invoke();
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        _models.ReadinessChanged -= UpdateReadiness;
        Cancel();
    }
}
