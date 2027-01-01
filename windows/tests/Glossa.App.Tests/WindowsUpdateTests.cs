using System.IO;
using System.Net;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text.Json;
using Glossa.App.Packaging;
using Glossa.App.Services;
using Glossa.App.ViewModels;
using Glossa.Core;
using Xunit;

namespace Glossa.App.Tests;

public sealed class WindowsUpdateTests
{
    [Theory]
    [InlineData("v1.2.3/releases.win.json")]
    [InlineData("win-v1.2.3/another.json")]
    [InlineData("win-v1.2.3-beta.1/releases.win.json")]
    [InlineData("win-v1.2.3/%2E%2E/releases.win.json")]
    public void UpdateFeedRequiresStableWindowsTagAndCanonicalFilename(string path)
    {
        Assert.False(UpdateSignatureVerifier.IsCanonicalFeedUrl(UpdateSignatureVerifier.CanonicalFeedPrefix + path));
    }

    [Fact]
    public void VerificationRejectsInvalidPublicKeys()
    {
        Assert.False(UpdateSignatureVerifier.Ed25519.Verify(new byte[32], "manifest"u8, new byte[64]));
    }

    [Fact]
    public void FailedPreferenceWriteKeepsTheSwitchAndScheduleInSync()
    {
        using var release = new Release();
        using var app = release.CreateUpdater();
        app.SetAutomatic(true);
        var writable = false;
        var panel = new UpdatePanelViewModel(app, new Settings(), () =>
        {
            if (!writable) throw new UnauthorizedAccessException();
        });
        var description = panel.AutoDescription;
        panel.Automatic = false;
        Assert.True(panel.Automatic);
        Assert.True(app.IsAutomatic);
        Assert.NotEqual(description, panel.AutoDescription);
        writable = true;
        panel.Automatic = false;
        Assert.False(panel.Automatic);
        Assert.False(app.IsAutomatic);
        panel.Automatic = true;
        Assert.Equal(description, panel.AutoDescription);
    }

    [Theory]
    [InlineData("")]
    [InlineData("renamed")]
    public async Task ManualUpdateBindsDownloadAndRestartToOneSignedManifest(string fault)
    {
        using var release = new Release { Fault = fault };
        using var app = release.CreateUpdater();
        await app.CheckForUpdatesAsync();
        Assert.Equal(UpdatePhase.Available, app.Phase);
        Assert.Equal("1.10.0", app.AvailableVersion);
        Assert.False(release.ArchiveRequested);
        await app.DownloadAsync();
        Assert.Equal(UpdatePhase.Ready, app.Phase);
        Assert.Equal(1, release.ManifestRequests);
        Assert.Equal(0, release.Launches);
        Assert.True(await app.ApplyAsync(restart: true));
        Assert.True(release.Restart);
        Assert.Equal(1, release.Launches);
        Assert.False(await app.ApplyAsync(restart: true));
        using var next = release.CreateUpdater();
        next.RestorePending();
        Assert.Equal(UpdatePhase.Idle, next.Phase);
    }

    [Fact]
    public async Task ScheduledUpdateStopsWhenDisabledAndCanInstallOfflineOnExit()
    {
        using var release = new Release();
        var start = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var scheduled = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var delays = new List<TimeSpan>();
        var stopped = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var app = release.CreateUpdater(async (duration, token) =>
        {
            delays.Add(duration);
            if (delays.Count == 1) await start.Task.WaitAsync(token);
            else
            {
                scheduled.TrySetResult();
                using var signal = token.Register(() => stopped.TrySetResult());
                await Task.Delay(Timeout.Infinite, token);
            }
        });
        Assert.True(Settings.FromJson("{}").AutomaticUpdates);
        Assert.False(Settings.FromJson((new Settings { AutomaticUpdates = false }).ToJson()).AutomaticUpdates);
        app.SetAutomatic(true);
        app.SetAutomatic(true);
        Assert.Equal(0, release.Requests);
        start.SetResult();
        await scheduled.Task.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal([TimeSpan.FromSeconds(30), TimeSpan.FromHours(12)], delays);
        Assert.Equal(UpdatePhase.Ready, app.Phase);
        app.SetAutomatic(false);
        await stopped.Task.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal(0, release.Launches);

        var requests = release.Requests;
        using var next = release.CreateUpdater();
        next.RestorePending();
        Assert.Equal(UpdatePhase.Ready, next.Phase);
        Assert.True(await next.ApplyAsync(restart: false));
        Assert.False(release.Restart);
        Assert.Equal(requests, release.Requests);
    }

    [Theory]
    [InlineData("signature")]
    [InlineData("version")]
    [InlineData("filename")]
    [InlineData("packageId")]
    [InlineData("type")]
    [InlineData("redirect")]
    [InlineData("other-owner")]
    [InlineData("other-file")]
    [InlineData("duplicate")]
    public async Task UntrustedMetadataCannotSelectADownload(string fault)
    {
        using var release = new Release { Fault = fault };
        using var app = release.CreateUpdater();
        await app.CheckForUpdatesAsync();
        Assert.Equal(UpdateIssue.Verification, app.Issue);
        Assert.False(release.ArchiveRequested);
        Assert.Null(app.AvailableVersion);
        Assert.False(await app.ApplyAsync(restart: true));
    }

    [Theory]
    [InlineData("wrong-content")]
    [InlineData("truncated")]
    [InlineData("oversized")]
    public async Task CorruptTransfersLeaveNoPendingUpdateOrPartialFiles(string fault)
    {
        using var release = new Release { Fault = fault };
        using var app = release.CreateUpdater();
        await app.CheckForUpdatesAsync();
        await app.DownloadAsync();
        Assert.Equal(UpdateIssue.Verification, app.Issue);
        Assert.Empty(Directory.GetFiles(release.DirectoryPath));
        Assert.Equal(0, release.Launches);
    }

    [Theory]
    [InlineData("GlossaApp-1.10.0-full.nupkg")]
    [InlineData("Glossa.pending.json")]
    public async Task RevalidatesCacheEvenIfItWasReplacedAfterDownload(string name)
    {
        using var release = new Release();
        using var app = release.CreateUpdater();
        await app.CheckForUpdatesAsync();
        await app.DownloadAsync();
        var file = Path.Combine(release.DirectoryPath, name);
        var bytes = File.ReadAllBytes(file);
        bytes[0] ^= 1;
        File.WriteAllBytes(file, bytes);
        Assert.False(await app.ApplyAsync(restart: false));
        Assert.Equal(UpdatePhase.Failed, app.Phase);
        Assert.Equal(0, release.Launches);
        using var next = release.CreateUpdater();
        next.RestorePending();
        Assert.Equal(UpdatePhase.Idle, next.Phase);
    }

    [Fact]
    public async Task EnablingUpdatesDownloadsTheExistingVerifiedOfferWithoutAnotherCheck()
    {
        using var release = new Release();
        var scheduled = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var app = release.CreateUpdater((duration, token) =>
        {
            if (duration < TimeSpan.FromHours(12)) return Task.CompletedTask;
            scheduled.TrySetResult();
            return Task.Delay(Timeout.Infinite, token);
        });
        await app.CheckForUpdatesAsync();
        Assert.Equal(UpdatePhase.Available, app.Phase);
        app.SetAutomatic(true);
        await scheduled.Task.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal(UpdatePhase.Ready, app.Phase);
        Assert.Equal(1, release.ManifestRequests);
    }

    [Fact]
    public async Task NetworkFailureCanRetryWithoutOfferingAnOlderRelease()
    {
        using var release = new Release { Fault = "offline" };
        using var app = release.CreateUpdater(current: new Version("1.11.0"));
        await app.CheckForUpdatesAsync();
        Assert.Equal(UpdateIssue.Network, app.Issue);
        release.Fault = "";
        await app.CheckForUpdatesAsync();
        Assert.Equal(UpdatePhase.Current, app.Phase);
        Assert.Equal(0, release.ManifestRequests);
        Assert.Null(app.AvailableVersion);
    }

    [Fact]
    public async Task CancellationDoesNotStartConcurrentDownloads()
    {
        using var release = new Release { Fault = "slow" };
        using var app = release.CreateUpdater();
        app.SetAutomatic(true);
        var pending = app.CheckForUpdatesAsync();
        await release.Started.Task.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal(UpdatePhase.Downloading, app.Phase);
        await app.CheckForUpdatesAsync();
        await app.DownloadAsync();
        app.SetAutomatic(false);
        await pending.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal(1, release.ManifestRequests);
        Assert.Equal(UpdatePhase.Available, app.Phase);
        Assert.Empty(Directory.GetFiles(release.DirectoryPath));
        release.Fault = "";
        await app.DownloadAsync();
        Assert.Equal(UpdatePhase.Ready, app.Phase);
    }

    [Fact]
    public async Task ManualUpgradeOrMissingPackageClearsValidPendingReceiptWithoutVerificationError()
    {
        using var release = new Release();
        using var initial = release.CreateUpdater(current: new Version("1.9.0"));
        await initial.CheckForUpdatesAsync();
        await initial.DownloadAsync();
        Assert.Equal(UpdatePhase.Ready, initial.Phase);

        using var upgraded = release.CreateUpdater(current: new Version("1.10.0"));
        upgraded.RestorePending();
        Assert.Equal(UpdatePhase.Idle, upgraded.Phase);
        Assert.Equal(UpdateIssue.None, upgraded.Issue);
        Assert.False(File.Exists(Path.Combine(release.DirectoryPath, "Glossa.pending.json")));

        using var second = release.CreateUpdater(current: new Version("1.9.0"));
        await second.CheckForUpdatesAsync();
        await second.DownloadAsync();
        Assert.Equal(UpdatePhase.Ready, second.Phase);
        File.Delete(Path.Combine(release.DirectoryPath, "GlossaApp-1.10.0-full.nupkg"));

        using var restarted = release.CreateUpdater(current: new Version("1.9.0"));
        restarted.RestorePending();
        Assert.Equal(UpdatePhase.Idle, restarted.Phase);
        Assert.Equal(UpdateIssue.None, restarted.Issue);
        Assert.False(File.Exists(Path.Combine(release.DirectoryPath, "Glossa.pending.json")));
    }

    private sealed class Release : HttpMessageHandler
    {
        private readonly byte[] _seed = RandomNumberGenerator.GetBytes(32);
        private readonly byte[] _archive = "verified release contents"u8.ToArray();
        public string DirectoryPath { get; } = Directory.CreateTempSubdirectory().FullName;
        public string Fault { get; set; } = "";
        public int Requests { get; private set; }
        public int ManifestRequests { get; private set; }
        public bool ArchiveRequested { get; private set; }
        public int Launches { get; private set; }
        public bool Restart { get; private set; }
        public TaskCompletionSource Started { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);

        public AppUpdaterService CreateUpdater(Func<TimeSpan, CancellationToken, Task>? delay = null, Version? current = null)
        {
            current ??= new Version("1.9.0");
            var key = Convert.ToBase64String(UpdateSignatureVerifier.Ed25519.GetPublicKey(_seed));
            var installer = new WindowsUpdateInstaller(DirectoryPath, key, current, (asset, restart, _) =>
            {
                Launches++;
                Restart = restart;
                Assert.Equal("GlossaApp-1.10.0-full.nupkg", asset.FileName);
                Assert.Throws<IOException>(() => File.OpenWrite(Path.Combine(DirectoryPath, asset.FileName)));
                return Task.CompletedTask;
            });
            return new AppUpdaterService(installer, new HttpClient(this, disposeHandler: false), current, delay);
        }

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            Requests++;
            Assert.Null(request.Content);
            Assert.Null(request.Headers.Authorization);
            var address = request.RequestUri!;
            if (Fault == "offline") throw new HttpRequestException();
            if (address.Host == "api.github.com")
            {
                Assert.Equal("/repositories/1495734395/releases", address.AbsolutePath);
                return new(HttpStatusCode.OK) { Content = new StringContent("""
                    [{"tag_name":"v4.0.0","draft":false,"prerelease":false},
                     {"tag_name":"win-v2.0.0","draft":false,"prerelease":true},
                     {"tag_name":"win-v2.2.0","draft":true,"prerelease":false},
                     {"tag_name":"win-v1.9.0","draft":false,"prerelease":false},
                     {"tag_name":"win-v1.10.0","draft":false,"prerelease":false}]
                    """) };
            }
            if (address.Host == "github.com")
            {
                var file = address.Segments.Last();
                var renamed = $"https://github.com/Adonis0123/renamed/releases/download/win-v1.10.0/{file}";
                var moved = Fault switch
                {
                    "renamed" when address.AbsoluteUri != renamed => renamed,
                    "other-owner" => $"https://github.com/Someone/keyling/releases/download/win-v1.10.0/{file}",
                    "other-file" => $"https://github.com/Adonis0123/keyling/releases/download/win-v1.9.0/{file}",
                    _ => null
                };
                if (moved is not null) return new(HttpStatusCode.MovedPermanently) { Headers = { Location = new Uri(moved) } };
                if (Fault != "renamed") Assert.StartsWith(UpdateSignatureVerifier.CanonicalFeedPrefix + "win-v1.10.0/", address.AbsoluteUri);
                var host = Fault == "redirect" ? "different.example" : "release-assets.githubusercontent.com";
                return new(HttpStatusCode.Found) { Headers = { Location = new Uri($"https://{host}/{address.Segments.Last()}?signed=1") } };
            }
            Assert.Equal("release-assets.githubusercontent.com", address.Host);
            Assert.Equal("?signed=1", address.Query);
            var full = new
            {
                PackageId = Fault == "packageId" ? "Different" : "GlossaApp",
                Type = Fault == "type" ? "Delta" : "Full",
                Version = Fault == "version" ? "1.8.0" : "1.10.0",
                FileName = Fault == "filename" ? "../other.nupkg" : "GlossaApp-1.10.0-full.nupkg",
                Size = _archive.Length,
                SHA256 = Convert.ToHexString(SHA256.HashData(_archive))
            };
            var feed = JsonSerializer.SerializeToUtf8Bytes(new { Assets = Fault == "duplicate" ? new[] { full, full } : [full] });
            switch (address.AbsolutePath)
            {
                case "/releases.win.json":
                    ManifestRequests++;
                    return new(HttpStatusCode.OK) { Content = new ByteArrayContent(feed) };
                case "/releases.win.json.sig":
                    var signature = UpdateSignatureVerifier.Ed25519.Sign(_seed, feed);
                    if (Fault == "signature") signature[1] ^= 1;
                    return new(HttpStatusCode.OK) { Content = new StringContent(Convert.ToBase64String(signature)) };
                case "/GlossaApp-1.10.0-full.nupkg":
                    ArchiveRequested = true;
                    Started.TrySetResult();
                    if (Fault == "slow") await Task.Delay(Timeout.Infinite, ct);
                    byte[] body = Fault switch
                    {
                        "wrong-content" => new byte[_archive.Length],
                        "truncated" => _archive[1..],
                        "oversized" => [.._archive, 0],
                        _ => _archive
                    };
                    return new(HttpStatusCode.OK) { Content = new ByteArrayContent(body) };
                default: throw new InvalidOperationException();
            }
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing) Directory.Delete(DirectoryPath, recursive: true);
            base.Dispose(disposing);
        }
    }
}
