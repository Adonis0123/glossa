using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Reflection;
using System.Security.Cryptography;
using System.Text.Json;
using Glossa.App.Packaging;
using Glossa.Engines;
using Velopack.Locators;

namespace Glossa.App.Services;

internal enum UpdatePhase
{
    Idle, Checking, Current, Available, Downloading, Ready, Installing, Failed
}

internal enum UpdateIssue
{
    None, Network, Verification, Storage, Install, NoRelease, Browser
}

public sealed class AppUpdaterService : IDisposable
{
    private readonly WindowsUpdateInstaller? _installer;
    private readonly HttpClient? _client;
    private readonly WindowsReleaseFeed? _feed;
    private readonly bool _preview;
    private readonly CancellationTokenSource _lifetime = new();
    private CancellationTokenSource? _schedule;
    private SignedWindowsRelease? _offer;
    private readonly Func<TimeSpan, CancellationToken, Task> _delay = Task.Delay;

    public string CurrentVersion { get; } = typeof(AppUpdaterService).Assembly.GetName().Version!.ToString(3);
    public string? AvailableVersion { get; private set; }
    internal DateTimeOffset? LastChecked { get; private set; }
    internal UpdatePhase Phase { get; private set; }
    internal UpdateIssue Issue { get; private set; }
    internal int DownloadPercent { get; private set; }
    internal bool IsPortable { get; }
    internal bool CanUpdate => _installer is not null || _preview;
    internal bool Busy => Phase is UpdatePhase.Checking or UpdatePhase.Downloading or UpdatePhase.Installing;
    internal bool IsAutomatic => _schedule is not null;
    public event Action? StateChanged;

    public AppUpdaterService(bool isStubMode)
    {
        _preview = isStubMode;
        if (_preview) return;

        IsPortable = VelopackLocator.Current.IsPortable;
        // WHY: The trust anchor belongs to the installed binary. Launch-time environment
        // variables must not redirect a signed build or substitute the publisher's key.
        var key = typeof(AppUpdaterService).Assembly.GetCustomAttributes<AssemblyMetadataAttribute>()
            .SingleOrDefault(a => a.Key == "GlossaUpdatePublicKey")?.Value;
        if (IsPortable || !UpdateSignatureVerifier.TryDecodeKey(key, 32, out _)) return;
        _installer = WindowsUpdateInstaller.ForCurrentInstall(key!, Version.Parse(CurrentVersion));
        if (_installer is null) return;
        _client = SafeHttp.CreateClient();
        _feed = new WindowsReleaseFeed(_client);
    }

    internal AppUpdaterService(WindowsUpdateInstaller installer, HttpClient client, Version current,
        Func<TimeSpan, CancellationToken, Task>? delay = null)
    {
        _installer = installer;
        _client = client;
        _feed = new WindowsReleaseFeed(client);
        CurrentVersion = current.ToString();
        _delay = delay ?? Task.Delay;
    }

    internal void SetAutomatic(bool enabled)
    {
        if (_installer is null || enabled == IsAutomatic || _lifetime.IsCancellationRequested) return;
        if (enabled)
        {
            _schedule = CancellationTokenSource.CreateLinkedTokenSource(_lifetime.Token);
            _ = RunScheduleAsync(_schedule.Token);
        }
        else
        {
            var previous = _schedule;
            _schedule = null;
            previous?.Cancel();
            previous?.Dispose();
        }
    }

    // WHY: Avoid competing with the first lookup and offline model setup at startup.
    private async Task RunScheduleAsync(CancellationToken ct)
    {
        try
        {
            await _delay(TimeSpan.FromSeconds(30), ct);
            while (!ct.IsCancellationRequested)
            {
                if (Phase == UpdatePhase.Available)
                    await DownloadAsync(ct);
                else if (LastChecked is null || DateTimeOffset.Now - LastChecked >= TimeSpan.FromHours(12))
                    await CheckForUpdatesAsync(ct);
                await _delay(TimeSpan.FromHours(12), ct);
            }
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested) { }
    }

    internal void RestorePending()
    {
        if (_installer is null) return;
        try
        {
            if (_installer.ReadPending() is { } pending)
            {
                AvailableVersion = pending.Version.ToString();
                SetPhase(UpdatePhase.Ready);
            }
        }
        catch (Exception ex)
        {
            _installer.DiscardFailedUpdate();
            Fail(ex);
        }
    }

    public async Task CheckForUpdatesAsync(CancellationToken ct = default)
    {
        if (Busy || Phase == UpdatePhase.Ready || _lifetime.IsCancellationRequested) return;
        if (_preview)
        {
            LastChecked = DateTimeOffset.Now;
            SetPhase(UpdatePhase.Current);
            return;
        }
        if (_installer is null || _feed is null) return;
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(_lifetime.Token, ct);
        timeout.CancelAfter(TimeSpan.FromSeconds(45));
        _offer = null;
        AvailableVersion = null;
        SetPhase(UpdatePhase.Checking);
        try
        {
            var version = await _feed.FindLatestAsync(timeout.Token);
            if (version is null)
            {
                SetPhase(UpdatePhase.Failed, UpdateIssue.NoRelease);
                return;
            }
            if (version <= Version.Parse(CurrentVersion))
            {
                LastChecked = DateTimeOffset.Now;
                SetPhase(UpdatePhase.Current);
                return;
            }

            var receipt = await _feed.ReadReleaseAsync(version, timeout.Token);
            _installer.VerifyRelease(receipt, version);
            timeout.Token.ThrowIfCancellationRequested();
            _offer = receipt;
            AvailableVersion = version.ToString();
            LastChecked = DateTimeOffset.Now;
            SetPhase(UpdatePhase.Available);
            if (IsAutomatic) await DownloadAsync(_schedule!.Token);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested || _lifetime.IsCancellationRequested)
        {
            SetPhase(UpdatePhase.Idle);
        }
        catch (Exception ex) { Fail(ex); }
    }

    internal async Task DownloadAsync(CancellationToken ct = default)
    {
        if (_installer is null || _feed is null || Phase != UpdatePhase.Available || _offer is null || AvailableVersion is null) return;
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(_lifetime.Token, ct);
        timeout.CancelAfter(TimeSpan.FromMinutes(15));
        DownloadPercent = 0;
        SetPhase(UpdatePhase.Downloading);
        try
        {
            var progress = new Progress<int>(percent =>
            {
                if (Phase != UpdatePhase.Downloading) return;
                DownloadPercent = percent;
                StateChanged?.Invoke();
            });
            await _installer.DownloadAsync(_feed, _offer, Version.Parse(AvailableVersion), progress, timeout.Token);
            SetPhase(UpdatePhase.Ready);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested || _lifetime.IsCancellationRequested)
        {
            SetPhase(UpdatePhase.Available);
        }
        catch (Exception ex) { Fail(ex); }
    }

    internal async Task<bool> ApplyAsync(bool restart, string[]? restartArgs = null)
    {
        if (_installer is null || Phase != UpdatePhase.Ready || AvailableVersion is null) return false;
        SetPhase(UpdatePhase.Installing);
        try
        {
            await _installer.ApplyAsync(AvailableVersion, restart, restartArgs, _lifetime.Token);
            return true;
        }
        catch (Exception ex)
        {
            if (!_lifetime.IsCancellationRequested) _installer.DiscardFailedUpdate();
            Fail(ex, installing: true);
            return false;
        }
    }

    private void Fail(Exception ex, bool installing = false)
    {
        AvailableVersion = null;
        _offer = null;
        SetPhase(UpdatePhase.Failed, ex switch
        {
            InvalidDataException or CryptographicException or JsonException or FormatException => UpdateIssue.Verification,
            HttpRequestException or OperationCanceledException => UpdateIssue.Network,
            _ when installing => UpdateIssue.Install,
            IOException or UnauthorizedAccessException => UpdateIssue.Storage,
            _ => UpdateIssue.Verification
        });
    }

    private void SetPhase(UpdatePhase phase, UpdateIssue issue = UpdateIssue.None)
    {
        Phase = phase;
        Issue = issue;
        StateChanged?.Invoke();
    }

    public void OpenCanonicalReleasesPage()
    {
        if (_preview) return;
        try
        {
            Process.Start(new ProcessStartInfo(UpdateSignatureVerifier.CanonicalReleasesUrl) { UseShellExecute = true });
        }
        catch
        {
            Issue = UpdateIssue.Browser;
            StateChanged?.Invoke();
        }
    }

    public void Dispose()
    {
        _lifetime.Cancel();
        _schedule?.Dispose();
        _client?.Dispose();
        _lifetime.Dispose();
    }
}
