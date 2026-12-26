using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Security.Cryptography;
using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.Engines;

// WHY: Keep on-demand model downloads HTTPS-only, size-bounded, and SHA-256 verified before extraction.
public sealed class SpeechPackManager : ISpeechPackManager
{
    public const int MaxRedirects = 5;
    private const string VerifiedMarker = ".verified.sha256";

    private readonly string _rootDirectory;
    private readonly HttpClient? _injectedClient;

    public string RootDirectory => _rootDirectory;

    public SpeechPackManager(string? rootDirectory = null, HttpClient? httpClient = null)
    {
        _rootDirectory = string.IsNullOrWhiteSpace(rootDirectory)
            ? GetDefaultRootDirectory()
            : rootDirectory;
        _injectedClient = httpClient;
    }

    public static string GetDefaultRootDirectory()
    {
        string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        return Path.Combine(localAppData, "Glossa", "models", "speech");
    }

    public string RuntimeDirectory() =>
        Path.Combine(_rootDirectory, $"runtime-{EngineDefaults.SpeechSherpaRuntimeVersion}");

    public string PackDirectory(string packId) =>
        Path.Combine(_rootDirectory, packId);

    public string? FindRuntimeLibraryPath()
    {
        string dir = RuntimeDirectory();
        if (!Directory.Exists(dir)) return null;
        string direct = Path.Combine(dir, "lib", "sherpa-onnx-c-api.dll");
        if (File.Exists(direct)) return direct;
        string binDirect = Path.Combine(dir, "bin", "sherpa-onnx-c-api.dll");
        if (File.Exists(binDirect)) return binDirect;
        return FindFile(dir, "sherpa-onnx-c-api.dll");
    }

    public bool IsPackInstalled(string packId)
    {
        var pack = SpeechCatalog.FindPack(packId);
        if (pack is null) return false;
        string dir = PackDirectory(pack.Id);
        string marker = Path.Combine(dir, VerifiedMarker);
        if (!File.Exists(marker)) return false;
        string saved = File.ReadAllText(marker).Trim();
        if (!string.Equals(saved, ExpectedManifestFingerprint(pack), StringComparison.Ordinal)) return false;
        return FindModelEntrypoint(pack, dir) is not null;
    }

    public IReadOnlyList<string> InstalledPackIds()
    {
        if (FindRuntimeLibraryPath() is null) return [];
        return EngineDefaults.SpeechOfflinePacks
            .Select(p => p.Id)
            .Where(IsPackInstalled)
            .ToList();
    }

    public IReadOnlyList<SpeechPackStatus> GetStatuses()
    {
        bool hasRuntime = FindRuntimeLibraryPath() is not null;
        return EngineDefaults.SpeechOfflinePacks.Select(pack =>
        {
            string dir = PackDirectory(pack.Id);
            bool installed = hasRuntime && IsPackInstalled(pack.Id);
            long bytes = installed ? DirectoryBytes(dir) : 0;
            return new SpeechPackStatus(pack, installed, bytes, dir);
        }).ToList();
    }

    public async Task<SpeechPackStatus> InstallPackAsync(
        string packId,
        IProgress<double>? progress = null,
        CancellationToken ct = default)
    {
        var pack = SpeechCatalog.FindPack(packId)
            ?? throw new SpeechEngineException("unknown_pack", $"Unknown speech pack '{packId}'.");

        Directory.CreateDirectory(_rootDirectory);
        bool needRuntime = FindRuntimeLibraryPath() is null;
        int totalSteps = pack.Assets.Count + (needRuntime ? 1 : 0);
        int completed = 0;

        HttpClient? ownedClient = null;
        HttpClient client;
        if (_injectedClient is not null)
        {
            client = _injectedClient;
        }
        else
        {
            var handler = new SocketsHttpHandler
            {
                AllowAutoRedirect = false,
                AutomaticDecompression = DecompressionMethods.All,
                ConnectTimeout = TimeSpan.FromSeconds(15),
                UseCookies = false,
            };
            ownedClient = new HttpClient(handler) { Timeout = TimeSpan.FromMinutes(5) };
            ownedClient.DefaultRequestHeaders.UserAgent.ParseAdd("Glossa/1.0");
            client = ownedClient;
        }

        try
        {
            if (needRuntime)
            {
                int baseStep = completed;
                await DownloadAndInstallAssetAsync(
                    client,
                    EngineDefaults.SpeechWindowsRuntimeAsset,
                    RuntimeDirectory(),
                    new Progress<double>(f => progress?.Report((baseStep + f) / totalSteps)),
                    ct).ConfigureAwait(false);
                completed++;
            }

            string targetDir = PackDirectory(pack.Id);
            Directory.CreateDirectory(targetDir);
            foreach (var asset in pack.Assets)
            {
                ct.ThrowIfCancellationRequested();
                int baseStep = completed;
                await DownloadAndInstallAssetAsync(
                    client,
                    asset,
                    targetDir,
                    new Progress<double>(f => progress?.Report((baseStep + f) / totalSteps)),
                    ct).ConfigureAwait(false);
                completed++;
            }

            string marker = Path.Combine(targetDir, VerifiedMarker);
            await File.WriteAllTextAsync(marker, ExpectedManifestFingerprint(pack), ct).ConfigureAwait(false);
            progress?.Report(1.0);

            bool installed = FindRuntimeLibraryPath() is not null && IsPackInstalled(pack.Id);
            return new SpeechPackStatus(pack, installed, installed ? DirectoryBytes(targetDir) : 0, targetDir);
        }
        finally
        {
            ownedClient?.Dispose();
        }
    }

    public void RemovePack(string packId)
    {
        string dir = PackDirectory(packId);
        if (Directory.Exists(dir))
        {
            Directory.Delete(dir, recursive: true);
        }
    }

    internal static async Task DownloadAndInstallAssetAsync(
        HttpClient client,
        SpeechAssetData asset,
        string destination,
        IProgress<double>? progress,
        CancellationToken ct)
    {
        Directory.CreateDirectory(destination);
        string tempFile = Path.Combine(destination, $".{asset.FileName}.{Guid.NewGuid():N}.downloading");
        try
        {
            using var response = await GetWithSafeHttpsRedirectsAsync(client, asset.Url, ct).ConfigureAwait(false);
            if (!response.IsSuccessStatusCode)
            {
                throw new SpeechEngineException("http_status", $"Download failed with HTTP {(int)response.StatusCode}.");
            }

            long expectedLen = response.Content.Headers.ContentLength is > 0
                ? response.Content.Headers.ContentLength.Value
                : asset.ExpectedBytes;

            await using var source = await response.Content.ReadAsStreamAsync(ct).ConfigureAwait(false);
            using var hasher = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            long received = 0;

            await using (var output = new FileStream(tempFile, FileMode.CreateNew, FileAccess.Write, FileShare.None, 65536, useAsync: true))
            {
                byte[] buffer = new byte[65536];
                int read;
                while ((read = await source.ReadAsync(buffer, ct).ConfigureAwait(false)) > 0)
                {
                    received += read;
                    if (received > asset.ExpectedBytes)
                    {
                        throw new SpeechEngineException("size_mismatch", "Downloaded speech asset exceeded expected size.");
                    }
                    hasher.AppendData(buffer, 0, read);
                    await output.WriteAsync(buffer.AsMemory(0, read), ct).ConfigureAwait(false);
                    progress?.Report(Math.Min(0.95, (double)received / Math.Max(expectedLen, 1L)));
                }
            }

            if (received != asset.ExpectedBytes)
            {
                throw new SpeechEngineException("size_mismatch", $"Expected {asset.ExpectedBytes} bytes, received {received}.");
            }

            string digest = Convert.ToHexString(hasher.GetHashAndReset()).ToLowerInvariant();
            if (!string.Equals(digest, asset.ExpectedSha256, StringComparison.OrdinalIgnoreCase))
            {
                throw new SpeechEngineException("checksum_mismatch", "Speech asset SHA-256 verification failed.");
            }

            if (asset.Extract)
            {
                ExtractTarBz2Safely(tempFile, destination);
            }
            else
            {
                string finalPath = Path.Combine(destination, asset.FileName);
                File.Move(tempFile, finalPath, overwrite: true);
            }

            progress?.Report(1.0);
        }
        finally
        {
            if (File.Exists(tempFile))
            {
                try { File.Delete(tempFile); } catch { }
            }
        }
    }

    private static async Task<HttpResponseMessage> GetWithSafeHttpsRedirectsAsync(
        HttpClient client,
        string initialUrl,
        CancellationToken ct)
    {
        if (!Uri.TryCreate(initialUrl, UriKind.Absolute, out var current) ||
            !string.Equals(current.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase))
        {
            throw new SpeechEngineException("invalid_url", "Speech downloads require HTTPS.");
        }

        for (int hop = 0; hop <= MaxRedirects; hop++)
        {
            ct.ThrowIfCancellationRequested();
            using var req = new HttpRequestMessage(HttpMethod.Get, current);
            var response = await client.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, ct).ConfigureAwait(false);
            int code = (int)response.StatusCode;
            if (code is >= 300 and < 400 && response.Headers.Location is { } loc)
            {
                response.Dispose();
                if (hop == MaxRedirects)
                {
                    throw new SpeechEngineException("redirect_limit", "Too many HTTPS redirects.");
                }
                var next = loc.IsAbsoluteUri ? loc : new Uri(current, loc);
                if (!string.Equals(next.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase))
                {
                    throw new SpeechEngineException("insecure_redirect", "Blocked redirect away from HTTPS.");
                }
                current = next;
                continue;
            }
            return response;
        }

        throw new SpeechEngineException("redirect_limit", "Too many HTTPS redirects.");
    }

    private static void ExtractTarBz2Safely(string archivePath, string destination)
    {
        // WHY: Verify every archive entry before extraction so path traversal entries cannot escape destination.
        string tarPath = Path.Combine(Environment.SystemDirectory, "tar.exe");
        if (!File.Exists(tarPath)) tarPath = "tar.exe";

        var listInfo = new ProcessStartInfo(tarPath)
        {
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            UseShellExecute = false,
            CreateNoWindow = true,
        };
        listInfo.ArgumentList.Add("-tjf");
        listInfo.ArgumentList.Add(archivePath);
        using (var listProc = Process.Start(listInfo)
            ?? throw new SpeechEngineException("extraction_failed", "Unable to start tar.exe."))
        {
            string listing = listProc.StandardOutput.ReadToEnd();
            listProc.WaitForExit();
            if (listProc.ExitCode != 0)
            {
                throw new SpeechEngineException("extraction_failed", "Unable to inspect speech archive.");
            }
            foreach (string rawLine in listing.Split('\n', StringSplitOptions.RemoveEmptyEntries))
            {
                string entry = rawLine.Trim().Replace('\\', '/');
                if (entry.StartsWith('/') || entry.Contains(':') ||
                    entry.Split('/').Any(seg => seg == ".."))
                {
                    throw new SpeechEngineException("extraction_failed", $"Blocked unsafe archive entry: {entry}");
                }
            }
        }

        var extractInfo = new ProcessStartInfo(tarPath)
        {
            RedirectStandardError = true,
            UseShellExecute = false,
            CreateNoWindow = true,
        };
        extractInfo.ArgumentList.Add("-xjf");
        extractInfo.ArgumentList.Add(archivePath);
        extractInfo.ArgumentList.Add("-C");
        extractInfo.ArgumentList.Add(destination);
        using var extractProc = Process.Start(extractInfo)
            ?? throw new SpeechEngineException("extraction_failed", "Unable to start tar.exe for extraction.");
        string stderr = extractProc.StandardError.ReadToEnd();
        extractProc.WaitForExit();
        if (extractProc.ExitCode != 0)
        {
            throw new SpeechEngineException("extraction_failed", $"Archive extraction failed: {stderr}");
        }
    }

    public static string? FindFile(string root, string fileName)
    {
        if (!Directory.Exists(root)) return null;
        return Directory.EnumerateFiles(root, fileName, SearchOption.AllDirectories).FirstOrDefault();
    }

    public static string? FindFirstFileWithSuffix(string root, string suffix)
    {
        if (!Directory.Exists(root)) return null;
        return Directory.EnumerateFiles(root, "*" + suffix, SearchOption.AllDirectories).FirstOrDefault();
    }

    private static string? FindModelEntrypoint(SpeechPackData pack, string dir) => pack.Kind switch
    {
        "matcha" => FindFile(dir, "model-steps-3.onnx"),
        "kokoro" => FindFile(dir, "model.onnx") ?? FindFile(dir, "model.int8.onnx"),
        _ => FindFirstFileWithSuffix(dir, ".onnx"),
    };

    private static string ExpectedManifestFingerprint(SpeechPackData pack) =>
        string.Join("\n", pack.Assets.Select(a => $"{a.FileName}:{a.ExpectedBytes}:{a.ExpectedSha256}"));

    private static long DirectoryBytes(string root)
    {
        if (!Directory.Exists(root)) return 0;
        long total = 0;
        foreach (string file in Directory.EnumerateFiles(root, "*", SearchOption.AllDirectories))
        {
            try { total += new FileInfo(file).Length; } catch { }
        }
        return total;
    }
}
