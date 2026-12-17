using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Media.Imaging;
using Glossa.App.Packaging;
using Glossa.Core;
using Glossa.Core.Generated;
using Glossa.Engines;
using Microsoft.Win32;
using Velopack;

namespace Glossa.App.Services;

public interface IAppClipboard
{
    string? LastCopiedText { get; }
    void SetText(string text);
    bool ContainsImage();
    BitmapSource? GetImage();
    void SetImage(BitmapSource bitmap);

    bool TrySetText(string text)
    {
        SetText(text);
        return true;
    }

    bool TrySetImage(BitmapSource bitmap)
    {
        SetImage(bitmap);
        return true;
    }
}

public sealed class StubAppClipboard : IAppClipboard
{
    private BitmapSource? _image;
    public string? LastCopiedText { get; private set; }

    public StubAppClipboard(BitmapSource? initialImage = null)
    {
        _image = initialImage;
    }

    public void SetText(string text) => LastCopiedText = text;
    public bool ContainsImage() => _image is not null;
    public BitmapSource? GetImage() => _image;
    public void SetImage(BitmapSource bitmap) => _image = bitmap;
}

public sealed class SystemAppClipboard : IAppClipboard
{
    public const int DefaultMaxWriteAttempts = 5;
    public const int DefaultRetryBackoffMs = 15;

    private readonly Action<string> _osSetText;
    private readonly Action<BitmapSource> _osSetImage;
    private readonly Func<bool> _osContainsImage;
    private readonly Func<BitmapSource?> _osGetImage;
    private readonly int _maxWriteAttempts;
    private readonly int _retryBackoffMs;
    private BitmapSource? _lastCopiedImage;

    public string? LastCopiedText { get; private set; }

    public SystemAppClipboard()
        : this(
            osSetText: static text => Clipboard.SetDataObject(text, copy: true),
            osSetImage: static bmp => Clipboard.SetImage(bmp),
            osContainsImage: static () => Clipboard.ContainsImage(),
            osGetImage: static () => Clipboard.ContainsImage() ? Clipboard.GetImage() : null,
            maxWriteAttempts: DefaultMaxWriteAttempts,
            retryBackoffMs: DefaultRetryBackoffMs)
    {
    }

    internal SystemAppClipboard(
        Action<string> osSetText,
        Action<BitmapSource> osSetImage,
        Func<bool> osContainsImage,
        Func<BitmapSource?> osGetImage,
        int maxWriteAttempts = DefaultMaxWriteAttempts,
        int retryBackoffMs = DefaultRetryBackoffMs)
    {
        _osSetText = osSetText;
        _osSetImage = osSetImage;
        _osContainsImage = osContainsImage;
        _osGetImage = osGetImage;
        _maxWriteAttempts = Math.Max(1, maxWriteAttempts);
        _retryBackoffMs = Math.Max(0, retryBackoffMs);
    }

    public void SetText(string text) => TrySetText(text);

    public bool TrySetText(string text)
    {
        LastCopiedText = text;
        if (!TryExecuteClipboardWrite(() => _osSetText(text))) return false;
        _lastCopiedImage = null;
        return true;
    }

    public bool ContainsImage()
    {
        for (var attempt = 1; attempt <= 2; attempt++)
        {
            try
            {
                // WHY: The in-memory copy is a fallback only while another process holds the clipboard lock.
                var containsImage = _osContainsImage();
                if (!containsImage) _lastCopiedImage = null;
                return containsImage;
            }
            catch (ExternalException)
            {
                if (attempt == 1 && _retryBackoffMs > 0)
                {
                    Thread.Sleep(Math.Min(10, _retryBackoffMs));
                }
            }
            catch
            {
                break;
            }
        }

        return _lastCopiedImage is not null;
    }

    public BitmapSource? GetImage()
    {
        for (var attempt = 1; attempt <= 2; attempt++)
        {
            try
            {
                if (_osContainsImage()) return _osGetImage();
                _lastCopiedImage = null;
                return null;
            }
            catch (ExternalException)
            {
                if (attempt == 1 && _retryBackoffMs > 0)
                {
                    Thread.Sleep(Math.Min(10, _retryBackoffMs));
                }
            }
            catch
            {
                break;
            }
        }

        return _lastCopiedImage;
    }

    public void SetImage(BitmapSource bitmap) => TrySetImage(bitmap);

    public bool TrySetImage(BitmapSource bitmap)
    {
        var frozen = FreezeCopy(bitmap);
        _lastCopiedImage = frozen;
        return TryExecuteClipboardWrite(() => _osSetImage(frozen));
    }

    private bool TryExecuteClipboardWrite(Action writeAction)
    {
        for (var attempt = 1; attempt <= _maxWriteAttempts; attempt++)
        {
            try
            {
                writeAction();
                return true;
            }
            catch (ExternalException)
            {
                if (attempt < _maxWriteAttempts && _retryBackoffMs > 0)
                {
                    Thread.Sleep(_retryBackoffMs);
                }
            }
            catch
            {
                return false;
            }
        }

        return false;
    }

    private static BitmapSource FreezeCopy(BitmapSource source)
    {
        if (source.IsFrozen)
        {
            return source;
        }

        if (source.CanFreeze)
        {
            var clone = source.Clone();
            clone.Freeze();
            return clone;
        }

        return source;
    }
}

public interface IStartupRegistration
{
    bool IsEnabled { get; }
    void SetEnabled(bool enabled);
}

public sealed class StubStartupRegistration : IStartupRegistration
{
    public bool IsEnabled { get; private set; }
    public void SetEnabled(bool enabled) => IsEnabled = enabled;
}

public sealed class RegistryStartupRegistration : IStartupRegistration
{
    private const string RunRegistryPath = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string ValueName = "Glossa";

    public bool IsEnabled
    {
        get
        {
            try
            {
                using var key = Registry.CurrentUser.OpenSubKey(RunRegistryPath, writable: false);
                return key?.GetValue(ValueName) is string raw && !string.IsNullOrWhiteSpace(raw);
            }
            catch
            {
                return false;
            }
        }
    }

    public void SetEnabled(bool enabled)
    {
        using var key = Registry.CurrentUser.CreateSubKey(RunRegistryPath, writable: true);
        if (key is null)
        {
            return;
        }

        if (enabled)
        {
            var exePath = Environment.ProcessPath;
            if (!string.IsNullOrWhiteSpace(exePath))
            {
                key.SetValue(ValueName, $"\"{exePath}\" --autostart");
            }
        }
        else
        {
            key.DeleteValue(ValueName, throwOnMissingValue: false);
        }
    }
}

public interface ISettingsPersistence
{
    Settings Load();
    void Save(Settings settings);
}

public sealed class InMemorySettingsPersistence : ISettingsPersistence
{
    private Settings _current;

    public InMemorySettingsPersistence(Settings? initial = null)
    {
        _current = initial ?? new Settings();
    }

    public Settings Load() => _current;
    public void Save(Settings settings) => _current = settings;
}

public sealed class FileSettingsPersistence : ISettingsPersistence
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        WriteIndented = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase
    };

    private readonly string _filePath;

    public FileSettingsPersistence(string? customPath = null)
    {
        var folder = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "Glossa");
        _filePath = customPath ?? Path.Combine(folder, "settings.json");
    }

    public Settings Load()
    {
        try
        {
            if (!File.Exists(_filePath))
            {
                return new Settings();
            }

            var json = File.ReadAllText(_filePath, Encoding.UTF8);
            return Settings.FromJson(json);
        }
        catch
        {
            return new Settings();
        }
    }

    public void Save(Settings settings)
    {
        var dir = Path.GetDirectoryName(_filePath);
        if (!string.IsNullOrWhiteSpace(dir))
        {
            Directory.CreateDirectory(dir);
        }

        var json = JsonSerializer.Serialize(settings, JsonOptions);
        var tempPath = _filePath + ".tmp";
        File.WriteAllText(tempPath, json, new UTF8Encoding(encoderShouldEmitUTF8Identifier: false));
        File.Move(tempPath, _filePath, overwrite: true);
    }
}

public sealed class AppUpdaterService
{
    private readonly string? _publicKey;
    private readonly string? _feedUrl;
    private readonly bool _isStubMode;

    public UpdateChannelKind Channel { get; }
    public string CurrentVersion { get; }
    public string? AvailableVersion { get; private set; }
    public DateTimeOffset? LastChecked { get; private set; }
    public bool IsChecking { get; private set; }
    public bool AutomaticChecks { get; set; }
    public bool BackgroundDownloads { get; set; }
    public string? LastStatusNote { get; private set; }

    public event Action? StateChanged;

    public AppUpdaterService(bool isStubMode, string? publicKey = null, string? feedUrl = null)
    {
        _isStubMode = isStubMode;
        _publicKey = publicKey
            ?? Environment.GetEnvironmentVariable("GLOSSA_UPDATE_ED25519_PUBLIC_KEY")
            ?? Environment.GetEnvironmentVariable("GLOSSA_UPDATE_PUBKEY");
        _feedUrl = feedUrl ?? Environment.GetEnvironmentVariable("GLOSSA_UPDATE_FEED");
        Channel = UpdateSignatureVerifier.DetermineChannel(_publicKey, _feedUrl);
        CurrentVersion = typeof(AppUpdaterService).Assembly.GetName().Version?.ToString(3) ?? "1.0.0";
    }

    public string GetStatusSummary(bool chinese)
    {
        return Channel switch
        {
            UpdateChannelKind.LocalUnsigned => UIStrings.Text("Local build · manual installation", "本地构建 · 手动安装", chinese),
            UpdateChannelKind.InvalidConfiguration => UIStrings.Text("Update verification is unavailable.", "无法验证更新。", chinese),
            UpdateChannelKind.Release when !string.IsNullOrWhiteSpace(AvailableVersion)
                => UIStrings.Text($"New version {AvailableVersion} verified", $"已验证新版本 {AvailableVersion}", chinese),
            UpdateChannelKind.Release when IsChecking
                => UIStrings.Settings.GetChecking(chinese),
            UpdateChannelKind.Release when LastChecked.HasValue
                => UIStrings.Text(
                    $"Up to date · Last checked {LastChecked.Value.LocalDateTime:yyyy-MM-dd HH:mm}",
                    $"已是最新版本 · 上次检查 {LastChecked.Value.LocalDateTime:yyyy-MM-dd HH:mm}",
                    chinese),
            _ => UIStrings.Text("Not checked for updates yet.", "还没检查过更新。", chinese)
        };
    }

    public async Task CheckForUpdatesAsync(CancellationToken ct = default)
    {
        if (Channel != UpdateChannelKind.Release || IsChecking)
        {
            return;
        }

        IsChecking = true;
        LastStatusNote = null;
        StateChanged?.Invoke();

        try
        {
            if (_isStubMode)
            {
                await Task.Delay(120, ct);
                LastChecked = DateTimeOffset.Now;
                AvailableVersion = null;
                return;
            }

            if (string.IsNullOrWhiteSpace(_feedUrl) || string.IsNullOrWhiteSpace(_publicKey))
            {
                return;
            }

            // WHY: Verify the detached feed signature before handing any package URLs to Velopack.
            var baseFeed = _feedUrl.TrimEnd('/');
            var manifestUrl = baseFeed.EndsWith(".json", StringComparison.OrdinalIgnoreCase)
                ? baseFeed
                : $"{baseFeed}/releases.win.json";
            var sigUrl = $"{manifestUrl}.sig";

            if (!UpdateSignatureVerifier.IsCanonicalFeedUrl(manifestUrl) ||
                !UpdateSignatureVerifier.IsCanonicalFeedUrl(sigUrl))
            {
                throw new InvalidOperationException("Non-canonical update feed URL rejected.");
            }

            using (var http = SafeHttp.CreateClient())
            {
                var feedBytes = await GetHttpsWithRedirectsAsync(http, manifestUrl, ct);
                var sigText = Encoding.UTF8.GetString(await GetHttpsWithRedirectsAsync(http, sigUrl, ct)).Trim();
                if (!UpdateSignatureVerifier.VerifyDetachedBytes(feedBytes, sigText, _publicKey))
                {
                    throw new InvalidOperationException("Ed25519 feed signature verification failed.");
                }
            }

            var mgr = new UpdateManager(_feedUrl);
            if (!mgr.IsInstalled)
            {
                LastStatusNote = UIStrings.Text("Portable build · check GitHub Releases manually.", "便携版构建 · 请前往 GitHub 发布页手动更新。");
                return;
            }

            var info = await mgr.CheckForUpdatesAsync();
            LastChecked = DateTimeOffset.Now;
            AvailableVersion = info?.TargetFullRelease?.Version?.ToString();
        }
        catch (Exception ex)
        {
            LastStatusNote = ex.Message;
        }
        finally
        {
            IsChecking = false;
            StateChanged?.Invoke();
        }
    }

    public void OpenCanonicalReleasesPage()
    {
        if (_isStubMode)
        {
            LastStatusNote = UpdateSignatureVerifier.CanonicalReleasesUrl;
            StateChanged?.Invoke();
            return;
        }

        try
        {
            Process.Start(new ProcessStartInfo(UpdateSignatureVerifier.CanonicalReleasesUrl)
            {
                UseShellExecute = true
            });
        }
        catch
        {
            LastStatusNote = UpdateSignatureVerifier.CanonicalReleasesUrl;
            StateChanged?.Invoke();
        }
    }

    private static async Task<byte[]> GetHttpsWithRedirectsAsync(HttpClient client, string url, CancellationToken ct)
    {
        var current = new Uri(url, UriKind.Absolute);
        for (var hop = 0; hop <= 5; hop++)
        {
            if (!string.Equals(current.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase))
            {
                throw new InvalidOperationException("HTTPS is required for update feed requests.");
            }

            using var req = new HttpRequestMessage(HttpMethod.Get, current);
            using var resp = await client.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, ct);
            var code = (int)resp.StatusCode;
            if (code is 301 or 302 or 303 or 307 or 308 && resp.Headers.Location is { } loc)
            {
                current = loc.IsAbsoluteUri ? loc : new Uri(current, loc);
                continue;
            }

            resp.EnsureSuccessStatusCode();
            return await resp.Content.ReadAsByteArrayAsync(ct);
        }

        throw new InvalidOperationException("Too many redirects while fetching signed update feed.");
    }
}
