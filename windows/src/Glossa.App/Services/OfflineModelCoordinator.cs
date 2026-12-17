using System.IO;
using System.Net.Http;
using System.Runtime.InteropServices;
using System.Windows.Threading;
using Glossa.Capture;
using Glossa.Engines;

namespace Glossa.App.Services;

public sealed record OfflineModelReadiness(
    bool IsTranslationReady,
    bool IsOcrReady,
    string TranslationDirectory,
    string OcrDirectory,
    bool HasRuntime = true,
    bool HasPartialDownload = false)
{
    internal static readonly long TranslationBytes = BergamotPackManager.SupportedPacks.Sum(p => p.RequiredAssets.Sum(a => a.ExpectedBytes));
    internal static readonly long OcrBytes = RapidOcrModelManager.RequiredAssets.Sum(a => a.ExpectedBytes);
    public bool IsAllReady => HasRuntime && IsTranslationReady && IsOcrReady;
    public int DownloadMegabytes => (int)Math.Round(((IsTranslationReady ? 0 : TranslationBytes)
        + (IsOcrReady ? 0 : OcrBytes)) / 1_000_000.0);
}

public interface IOfflineModelCoordinator
{
    event Action<OfflineModelReadiness>? ReadinessChanged;

    OfflineModelReadiness CheckReadiness();

    Task<OfflineModelReadiness> DownloadMissingModelsAsync(
        IProgress<double>? progress = null,
        CancellationToken ct = default);
}

internal sealed class UiSafeProgress : IProgress<double>
{
    private readonly Action<double> _handler;
    private readonly Dispatcher? _ownerDispatcher;
    private int _reported = -1;

    public UiSafeProgress(Action<double> handler)
    {
        _handler = handler;
        _ownerDispatcher = Thread.CurrentThread.GetApartmentState() == ApartmentState.STA
            ? Dispatcher.CurrentDispatcher
            : null;
    }

    public void Report(double value)
    {
        var clamped = Math.Clamp(value, 0.0, 1.0);
        var percent = (int)Math.Floor(clamped * 100);
        if (Interlocked.Exchange(ref _reported, percent) == percent) return;
        if (_ownerDispatcher is null || _ownerDispatcher.CheckAccess())
        {
            _handler(clamped);
        }
        else if (!_ownerDispatcher.HasShutdownStarted && !_ownerDispatcher.HasShutdownFinished)
        {
            _ = _ownerDispatcher.InvokeAsync(() => _handler(clamped));
        }
    }
}

public sealed class StubOfflineModelCoordinator : IOfflineModelCoordinator
{
    private OfflineModelReadiness _state;
    private readonly Func<IProgress<double>?, CancellationToken, Task>? _customDownloadAction;

    public event Action<OfflineModelReadiness>? ReadinessChanged;

    public StubOfflineModelCoordinator(
        bool isTranslationReady = true,
        bool isOcrReady = true,
        Func<IProgress<double>?, CancellationToken, Task>? customDownloadAction = null,
        bool hasRuntime = true)
    {
        _state = new OfflineModelReadiness(
            IsTranslationReady: isTranslationReady,
            IsOcrReady: isOcrReady,
            TranslationDirectory: "stub://models/bergamot",
            OcrDirectory: "stub://models/ocr",
            HasRuntime: hasRuntime);
        _customDownloadAction = customDownloadAction;
    }

    public OfflineModelReadiness CheckReadiness() => _state;

    public void SetState(bool isTranslationReady, bool isOcrReady)
    {
        _state = _state with
        {
            IsTranslationReady = isTranslationReady,
            IsOcrReady = isOcrReady
        };
        ReadinessChanged?.Invoke(_state);
    }

    public async Task<OfflineModelReadiness> DownloadMissingModelsAsync(
        IProgress<double>? progress = null,
        CancellationToken ct = default)
    {
        ct.ThrowIfCancellationRequested();
        progress?.Report(0.0);

        if (_customDownloadAction is not null)
        {
            await _customDownloadAction(progress, ct);
        }
        else
        {
            progress?.Report(0.45);
            await Task.Delay(40, ct);
            progress?.Report(0.85);
            await Task.Delay(40, ct);
        }

        ct.ThrowIfCancellationRequested();
        _state = _state with
        {
            IsTranslationReady = true,
            IsOcrReady = true
        };
        progress?.Report(1.0);
        ReadinessChanged?.Invoke(_state);
        return _state;
    }
}

public sealed class LiveOfflineModelCoordinator : IOfflineModelCoordinator
{
    private readonly BergamotPackManager _packManager;
    private readonly string? _ocrModelsDirectory;
    private readonly Func<HttpClient>? _httpClientFactory;
    private static readonly Lazy<bool> RuntimeAvailable = new(ProbeNativeRuntime);

    public event Action<OfflineModelReadiness>? ReadinessChanged;

    public LiveOfflineModelCoordinator(
        string? translationModelsDirectory = null,
        string? ocrModelsDirectory = null,
        Func<HttpClient>? httpClientFactory = null)
    {
        _packManager = new BergamotPackManager(translationModelsDirectory);
        _ocrModelsDirectory = ocrModelsDirectory;
        _httpClientFactory = httpClientFactory;
    }

    public OfflineModelReadiness CheckReadiness()
    {
        var installed = _packManager.InstalledNeuralBytes;
        var translationReady = installed == OfflineModelReadiness.TranslationBytes;
        var ocrStatus = RapidOcrModelManager.CheckStatus(_ocrModelsDirectory);
        return new OfflineModelReadiness(
            IsTranslationReady: translationReady,
            IsOcrReady: ocrStatus.IsInstalled,
            TranslationDirectory: _packManager.ModelsDirectory,
            OcrDirectory: ocrStatus.ModelDirectory,
            HasRuntime: RuntimeAvailable.Value,
            HasPartialDownload: (!translationReady && installed > 0) ||
                (!ocrStatus.IsInstalled && ocrStatus.TotalBytesOnDisk > 0));
    }

    private static bool ProbeNativeRuntime()
    {
        // WHY: Published apps put the native library next to Glossa.exe. Debug builds keep the RID subdirectory.
        var path = Path.Combine(AppContext.BaseDirectory, "onnxruntime.dll");
        if (!File.Exists(path))
        {
            path = Path.Combine(AppContext.BaseDirectory, "runtimes", RuntimeInformation.RuntimeIdentifier,
                "native", "onnxruntime.dll");
        }
        if (!NativeLibrary.TryLoad(path, out var handle)) return false;
        NativeLibrary.Free(handle);
        return true;
    }

    public async Task<OfflineModelReadiness> DownloadMissingModelsAsync(
        IProgress<double>? progress = null,
        CancellationToken ct = default)
    {
        var initial = CheckReadiness();
        if (initial.IsAllReady || !initial.HasRuntime) return initial;

        // WHY: HttpClient.Timeout only covers headers with ResponseHeadersRead. Bound stalled bodies too.
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(ct);
        deadline.CancelAfter(TimeSpan.FromMinutes(15));
        var token = deadline.Token;
        var textBytes = initial.IsTranslationReady ? 0 : OfflineModelReadiness.TranslationBytes;
        var ocrBytes = initial.IsOcrReady ? 0 : OfflineModelReadiness.OcrBytes;
        var textWeight = textBytes / (double)(textBytes + ocrBytes);
        progress?.Report(0);
        using var client = CreateModelDownloadClient();
        if (!initial.IsTranslationReady)
        {
            var textProgress = new RelayFractionProgress(p => progress?.Report(p * textWeight));
            await _packManager.DownloadAllPacksAsync(client, textProgress, token);
            ReadinessChanged?.Invoke(CheckReadiness());
        }

        if (!initial.IsOcrReady)
        {
            var ocrProgress = new RelayFractionProgress(p => progress?.Report(textWeight + p * (1 - textWeight)));
            await RapidOcrModelManager.DownloadModelsAsync(client, _ocrModelsDirectory, ocrProgress, token);
        }

        var final = CheckReadiness();
        ReadinessChanged?.Invoke(final);
        return final;
    }

    private HttpClient CreateModelDownloadClient()
    {
        if (_httpClientFactory is not null)
        {
            return _httpClientFactory();
        }

        var handler = new SocketsHttpHandler
        {
            AllowAutoRedirect = false,
            UseCookies = false,
            ConnectTimeout = TimeSpan.FromSeconds(20)
        };
        return new HttpClient(handler, disposeHandler: true)
        {
            Timeout = TimeSpan.FromMinutes(15)
        };
    }

    private sealed class RelayFractionProgress(Action<double> report) : IProgress<double>
    {
        public void Report(double value) => report(Math.Clamp(value, 0.0, 1.0));
    }
}
