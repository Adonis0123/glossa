using System.Buffers.Binary;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Glossa.Core;
using Microsoft.Win32;

namespace Glossa.App.Services;

public static class BrowserExtensionHost
{
    public const string HostName = AppIdentity.BundleId;
    public const string DefaultExtensionId = "kfcbnlmcbmgbpbofklaepeclfklhejfe";
    public const int MaxNativeMessageBytes = 24 * 1024 * 1024;
    public const int MaxTextBytes = 64 * 1024;
    public const int MaxDecodedImageBytes = 16 * 1024 * 1024;

    private static readonly string[] BrowserRegistryPaths =
    [
        @"Software\Google\Chrome\NativeMessagingHosts\" + HostName,
        @"Software\Microsoft\Edge\NativeMessagingHosts\" + HostName,
        @"Software\Chromium\NativeMessagingHosts\" + HostName,
        @"Software\BraveSoftware\Brave-Browser\NativeMessagingHosts\" + HostName,
    ];

    public static string DataDirectory =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), AppIdentity.AppName);

    public static string ManifestDirectory => Path.Combine(DataDirectory, "native-messaging");
    public static string ManifestFilePath => Path.Combine(ManifestDirectory, $"{HostName}.json");
    public static string TempImageDirectory => Path.Combine(DataDirectory, "browser-tmp");

    public static bool IsSafeTempImagePath(string? path, string? tempRootOverride = null)
    {
        if (string.IsNullOrWhiteSpace(path))
        {
            return false;
        }

        try
        {
            var root = Path.GetFullPath(tempRootOverride ?? TempImageDirectory)
                .TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar) + Path.DirectorySeparatorChar;
            var full = Path.GetFullPath(path);
            return full.StartsWith(root, StringComparison.OrdinalIgnoreCase);
        }
        catch
        {
            return false;
        }
    }

    public static void TryDeleteTempImageIfSafe(string? path, string? tempRootOverride = null)
    {
        if (!IsSafeTempImagePath(path, tempRootOverride))
        {
            return;
        }

        try
        {
            if (File.Exists(path))
            {
                File.Delete(path);
            }
        }
        catch
        {
        }
    }

    public static void CleanupStaleTempImages(string? tempRootOverride = null, TimeSpan? maxAge = null)
    {
        var dir = tempRootOverride ?? TempImageDirectory;
        if (!Directory.Exists(dir))
        {
            return;
        }

        var cutoff = DateTime.UtcNow - (maxAge ?? TimeSpan.FromHours(1));
        try
        {
            foreach (var file in Directory.EnumerateFiles(dir))
            {
                try
                {
                    if (File.GetLastWriteTimeUtc(file) < cutoff)
                    {
                        File.Delete(file);
                    }
                }
                catch
                {
                }
            }
        }
        catch
        {
        }
    }

    public static string BuildManifestJson(string executablePath, IReadOnlyList<string>? extraExtensionIds = null)
    {
        var origins = new JsonArray { $"chrome-extension://{DefaultExtensionId}/" };
        if (extraExtensionIds is not null)
        {
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { DefaultExtensionId };
            foreach (var raw in extraExtensionIds)
            {
                var id = raw?.Trim().ToLowerInvariant();
                if (!string.IsNullOrEmpty(id) && IsValidExtensionId(id) && seen.Add(id))
                {
                    origins.Add($"chrome-extension://{id}/");
                }
            }
        }

        var manifest = new JsonObject
        {
            ["name"] = HostName,
            ["description"] = "Keyling Desktop Translator Native Messaging Host",
            ["path"] = executablePath,
            ["type"] = "stdio",
            ["allowed_origins"] = origins,
        };

        return manifest.ToJsonString(new JsonSerializerOptions { WriteIndented = true });
    }

    public static bool IsSelfContainedExecutable(string? executablePath)
    {
        if (string.IsNullOrWhiteSpace(executablePath))
        {
            return false;
        }

        try
        {
            var fullExe = Path.GetFullPath(executablePath);
            var dir = Path.GetDirectoryName(fullExe);
            if (string.IsNullOrWhiteSpace(dir))
            {
                return false;
            }

            if (File.Exists(Path.Combine(dir, "coreclr.dll")))
            {
                return true;
            }

            var runtimeConfig = Path.Combine(dir, Path.GetFileNameWithoutExtension(fullExe) + ".runtimeconfig.json");
            if (!File.Exists(runtimeConfig))
            {
                return false;
            }

            using var doc = JsonDocument.Parse(File.ReadAllText(runtimeConfig));
            return doc.RootElement.TryGetProperty("runtimeOptions", out var opts) &&
                   opts.TryGetProperty("includedFrameworks", out var included) &&
                   included.ValueKind == JsonValueKind.Array &&
                   included.GetArrayLength() > 0;
        }
        catch
        {
            return false;
        }
    }

    public static bool IsUnderTempDirectory(string? executablePath, string? tempRootOverride = null)
    {
        if (string.IsNullOrWhiteSpace(executablePath))
        {
            return false;
        }

        try
        {
            var tempRoot = Path.GetFullPath(tempRootOverride ?? Path.GetTempPath())
                .TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar) + Path.DirectorySeparatorChar;
            var full = Path.GetFullPath(executablePath);
            return full.StartsWith(tempRoot, StringComparison.OrdinalIgnoreCase);
        }
        catch
        {
            return false;
        }
    }

    // WHY: Prevent framework-dependent or temporary dev builds from overwriting an installed self-contained host, which would trigger .NET Desktop Runtime missing popups from Chrome.
    public static bool ShouldOverwriteExistingRegistration(
        string candidateExePath,
        string? existingRegisteredExePath,
        string? tempRootOverride = null)
    {
        if (string.IsNullOrWhiteSpace(existingRegisteredExePath) || !File.Exists(existingRegisteredExePath))
        {
            return true;
        }

        var existingIsSelfContained = IsSelfContainedExecutable(existingRegisteredExePath);
        if (!existingIsSelfContained)
        {
            return true;
        }

        var candidateIsSelfContained = IsSelfContainedExecutable(candidateExePath);
        if (!candidateIsSelfContained)
        {
            return false;
        }

        if (IsUnderTempDirectory(candidateExePath, tempRootOverride) &&
            !IsUnderTempDirectory(existingRegisteredExePath, tempRootOverride))
        {
            return false;
        }

        return true;
    }

    private static string? TryReadExistingRegisteredExecutable(string manifestPath)
    {
        if (!File.Exists(manifestPath))
        {
            return null;
        }

        try
        {
            using var doc = JsonDocument.Parse(File.ReadAllText(manifestPath));
            return doc.RootElement.TryGetProperty("path", out var pathProp) && pathProp.ValueKind == JsonValueKind.String
                ? pathProp.GetString()
                : null;
        }
        catch
        {
            return null;
        }
    }

    public static bool EnsureRegisteredForCurrentExecutable(
        string? executablePath = null,
        IReadOnlyList<string>? extraExtensionIds = null)
    {
        var exe = executablePath ?? Environment.ProcessPath;
        if (string.IsNullOrWhiteSpace(exe) || !exe.EndsWith(".exe", StringComparison.OrdinalIgnoreCase))
        {
            return false;
        }

        try
        {
            var fullExe = Path.GetFullPath(exe);
            var existingExe = TryReadExistingRegisteredExecutable(ManifestFilePath);
            if (!ShouldOverwriteExistingRegistration(fullExe, existingExe))
            {
                return true;
            }

            Directory.CreateDirectory(ManifestDirectory);
            var json = BuildManifestJson(fullExe, extraExtensionIds);
            File.WriteAllText(ManifestFilePath, json, new UTF8Encoding(encoderShouldEmitUTF8Identifier: false));

            foreach (var regPath in BrowserRegistryPaths)
            {
                using var key = Registry.CurrentUser.CreateSubKey(regPath, writable: true);
                key?.SetValue(string.Empty, ManifestFilePath, RegistryValueKind.String);
            }

            return true;
        }
        catch
        {
            return false;
        }
    }

    public static int RunStdioHost(string? origin = null)
    {
        CleanupStaleTempImages();
        try
        {
            using var input = Console.OpenStandardInput();
            using var output = Console.OpenStandardOutput();
            var rawMessage = ReadNativeMessage(input, MaxNativeMessageBytes);
            if (rawMessage is null)
            {
                return 0;
            }

            var response = HandleRequest(
                rawMessage,
                dispatchCommand: DispatchOrLaunchCommand,
                isAppRunning: () => SingleInstanceCoordinator.IsProductionInstanceRunning(),
                tempImageDir: TempImageDirectory);

            WriteNativeMessage(output, response);
            return 0;
        }
        catch (Exception ex)
        {
            try
            {
                using var output = Console.OpenStandardOutput();
                WriteNativeMessage(output, ErrorJson(ex.Message));
            }
            catch
            {
            }

            return 1;
        }
    }

    public static string? ReadNativeMessage(Stream input, int maxBytes = MaxNativeMessageBytes)
    {
        Span<byte> header = stackalloc byte[4];
        if (!ReadExact(input, header))
        {
            return null;
        }

        var length = BinaryPrimitives.ReadUInt32LittleEndian(header);
        if (length == 0)
        {
            return string.Empty;
        }

        if (length > (uint)maxBytes)
        {
            throw new InvalidOperationException("Native message exceeds the maximum allowed size.");
        }

        var buffer = new byte[(int)length];
        if (!ReadExact(input, buffer))
        {
            throw new EndOfStreamException("Unexpected end of native message stream.");
        }

        return Encoding.UTF8.GetString(buffer);
    }

    public static void WriteNativeMessage(Stream output, string json)
    {
        var payload = Encoding.UTF8.GetBytes(json);
        Span<byte> header = stackalloc byte[4];
        BinaryPrimitives.WriteUInt32LittleEndian(header, (uint)payload.Length);
        output.Write(header);
        output.Write(payload);
        output.Flush();
    }

    public static string HandleRequest(
        string requestJson,
        Func<SingleInstanceLaunchCommand, bool> dispatchCommand,
        Func<bool> isAppRunning,
        string? tempImageDir = null)
    {
        if (string.IsNullOrWhiteSpace(requestJson))
        {
            return ErrorJson("Empty request.");
        }

        JsonDocument doc;
        try
        {
            doc = JsonDocument.Parse(requestJson);
        }
        catch (JsonException)
        {
            return ErrorJson("Malformed JSON request.");
        }

        using (doc)
        {
            if (doc.RootElement.ValueKind != JsonValueKind.Object ||
                !doc.RootElement.TryGetProperty("action", out var actionProp) ||
                actionProp.ValueKind != JsonValueKind.String)
            {
                return ErrorJson("Missing action.");
            }

            var action = actionProp.GetString()?.Trim();
            switch (action)
            {
                case "ping":
                {
                    var version = typeof(BrowserExtensionHost).Assembly.GetName().Version?.ToString(3) ?? "0.1.0";
                    return new JsonObject
                    {
                        ["ok"] = true,
                        ["running"] = isAppRunning(),
                        ["version"] = version,
                    }.ToJsonString();
                }

                case "translateText":
                {
                    if (!doc.RootElement.TryGetProperty("text", out var textProp) ||
                        textProp.ValueKind != JsonValueKind.String)
                    {
                        return ErrorJson("Missing text.");
                    }

                    var text = textProp.GetString()?.Trim();
                    if (string.IsNullOrWhiteSpace(text))
                    {
                        return ErrorJson("Empty text.");
                    }

                    if (Encoding.UTF8.GetByteCount(text) > MaxTextBytes)
                    {
                        return ErrorJson("Selected text is too long.");
                    }

                    var cmd = new SingleInstanceLaunchCommand(
                        OpenSettings: false,
                        OpenEngines: false,
                        OpenComposer: false,
                        OpenImagePath: null,
                        TranslateText: text);

                    return dispatchCommand(cmd)
                        ? OkJson()
                        : ErrorJson("Could not reach Keyling.");
                }

                case "translateImage":
                {
                    if (!doc.RootElement.TryGetProperty("imageBase64", out var b64Prop) ||
                        b64Prop.ValueKind != JsonValueKind.String)
                    {
                        return ErrorJson("Missing image data.");
                    }

                    var b64 = b64Prop.GetString()?.Trim();
                    if (string.IsNullOrWhiteSpace(b64))
                    {
                        return ErrorJson("Empty image data.");
                    }

                    var mimeType = doc.RootElement.TryGetProperty("mimeType", out var mimeProp) &&
                                   mimeProp.ValueKind == JsonValueKind.String
                        ? mimeProp.GetString()?.Trim()
                        : "image/png";

                    var ext = ResolveImageExtension(mimeType);
                    byte[] imageBytes;
                    try
                    {
                        imageBytes = Convert.FromBase64String(b64);
                    }
                    catch (FormatException)
                    {
                        return ErrorJson("Invalid base64 image data.");
                    }

                    if (imageBytes.Length == 0 || imageBytes.Length > MaxDecodedImageBytes)
                    {
                        return ErrorJson("Image exceeds the 16 MB browser transfer limit.");
                    }

                    var targetDir = tempImageDir ?? TempImageDirectory;
                    Directory.CreateDirectory(targetDir);
                    var tempPath = Path.Combine(targetDir, $"chrome-{Guid.NewGuid():N}{ext}");
                    File.WriteAllBytes(tempPath, imageBytes);

                    var cmd = new SingleInstanceLaunchCommand(
                        OpenSettings: false,
                        OpenEngines: false,
                        OpenComposer: false,
                        OpenImagePath: tempPath,
                        OpenImageInTranslateMode: true,
                        DeleteImageAfterLoad: true);

                    if (!dispatchCommand(cmd))
                    {
                        TryDeleteTempImageIfSafe(tempPath, targetDir);
                        return ErrorJson("Could not reach Keyling.");
                    }

                    return OkJson();
                }

                default:
                    return ErrorJson($"Unsupported action '{action}'.");
            }
        }
    }

    private static bool DispatchOrLaunchCommand(SingleInstanceLaunchCommand command)
    {
        if (SingleInstanceCoordinator.TrySendCommandToRunningInstance(command))
        {
            return true;
        }

        var exe = Environment.ProcessPath;
        if (string.IsNullOrWhiteSpace(exe))
        {
            return false;
        }

        try
        {
            var psi = new ProcessStartInfo
            {
                FileName = exe,
                UseShellExecute = false,
            };

            if (!string.IsNullOrWhiteSpace(command.TranslateText))
            {
                psi.ArgumentList.Add("--translate-text");
                psi.ArgumentList.Add(command.TranslateText);
            }
            else if (!string.IsNullOrWhiteSpace(command.OpenImagePath))
            {
                psi.ArgumentList.Add(command.OpenImageInTranslateMode ? "--translate-image" : "--open-image");
                psi.ArgumentList.Add(command.OpenImagePath);
                if (command.DeleteImageAfterLoad)
                {
                    psi.ArgumentList.Add("--delete-image-after-load");
                }
            }

            Process.Start(psi);
            return true;
        }
        catch
        {
            return false;
        }
    }

    private static string ResolveImageExtension(string? mimeType) => mimeType?.ToLowerInvariant() switch
    {
        "image/jpeg" or "image/jpg" => ".jpg",
        "image/webp" => ".webp",
        "image/gif" => ".gif",
        "image/bmp" => ".bmp",
        _ => ".png",
    };

    private static bool IsValidExtensionId(string id)
    {
        if (id.Length != 32)
        {
            return false;
        }

        foreach (var ch in id)
        {
            if (ch is < 'a' or > 'p')
            {
                return false;
            }
        }

        return true;
    }

    private static bool ReadExact(Stream stream, Span<byte> destination)
    {
        var total = 0;
        while (total < destination.Length)
        {
            var read = stream.Read(destination[total..]);
            if (read == 0)
            {
                return total == 0 ? false : throw new EndOfStreamException("Incomplete native message header or body.");
            }

            total += read;
        }

        return true;
    }

    private static string OkJson() => "{\"ok\":true}";

    private static string ErrorJson(string message) =>
        new JsonObject
        {
            ["ok"] = false,
            ["error"] = message,
        }.ToJsonString();
}
