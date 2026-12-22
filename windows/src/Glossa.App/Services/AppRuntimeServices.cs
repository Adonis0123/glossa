using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Media.Imaging;
using Glossa.Core;
using Microsoft.Win32;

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
                var existingPath = TryExtractExePath(key.GetValue(ValueName) as string);
                // WHY: Avoid replacing a permanent self-contained Run entry with a temporary or framework-dependent dev build.
                if (BrowserExtensionHost.ShouldOverwriteExistingRegistration(exePath, existingPath))
                {
                    key.SetValue(ValueName, $"\"{exePath}\" --autostart");
                }
            }
        }
        else
        {
            key.DeleteValue(ValueName, throwOnMissingValue: false);
        }
    }

    private static string? TryExtractExePath(string? commandLine)
    {
        if (string.IsNullOrWhiteSpace(commandLine))
        {
            return null;
        }

        var trimmed = commandLine.Trim();
        if (trimmed.StartsWith('"'))
        {
            var endQuote = trimmed.IndexOf('"', 1);
            return endQuote > 1 ? trimmed[1..endQuote] : null;
        }

        var space = trimmed.IndexOf(' ');
        return space > 0 ? trimmed[..space] : trimmed;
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
