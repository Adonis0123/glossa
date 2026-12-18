using System.IO;
using System.Security.Cryptography;
using System.Text.Json;
using Velopack;
using Velopack.Locators;

namespace Glossa.App.Services;

internal sealed class WindowsUpdateInstaller(
    string packages,
    string publicKey,
    Version current,
    Func<VelopackAsset, bool, string[]?, Task> launch)
{
    private string ReceiptPath => Path.Combine(packages, "Glossa.pending.json");

    internal static WindowsUpdateInstaller? ForCurrentInstall(string key, Version current)
    {
        var locator = VelopackLocator.Current;
        if (locator.IsPortable || locator.AppId != "GlossaApp" || locator.CurrentlyInstalledVersion?.ToString() != current.ToString()
            || locator.PackagesDir is not { } directory || !File.Exists(locator.UpdateExePath)) return null;

        // WHY: Use Velopack only for the final handoff. Its downloader trusts a file
        // with the same name and can remove the old package on a cancelled transfer.
        var manager = new UpdateManager(directory, locator: locator);
        return new(directory, key, current, (asset, restart, args) =>
            manager.WaitExitThenApplyUpdatesAsync(asset, silent: true, restart: restart, restartArgs: args));
    }

    internal VelopackAsset VerifyRelease(SignedWindowsRelease receipt, Version version) =>
        receipt.Verify(publicKey, current, version);

    internal async Task DownloadAsync(WindowsReleaseFeed source, SignedWindowsRelease receipt, Version version,
        IProgress<int> progress, CancellationToken ct)
    {
        var asset = VerifyRelease(receipt, version);
        Directory.CreateDirectory(packages);
        // WHY: The single-instance lock and one active transfer make a fixed name
        // safe, and the next attempt reclaims space left by an interrupted process.
        var partial = Path.Combine(packages, "Glossa-update.partial");
        File.Delete(partial);
        try
        {
            await using (var file = new FileStream(partial, FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None,
                             65536, FileOptions.Asynchronous | FileOptions.SequentialScan))
            {
                await source.DownloadAsync(asset, file, progress, ct).ConfigureAwait(false);
                await file.FlushAsync(ct).ConfigureAwait(false);
                file.Position = 0;
                await VerifyPackageAsync(file, asset, ct).ConfigureAwait(false);
            }

            ct.ThrowIfCancellationRequested();
            File.Move(partial, Path.Combine(packages, asset.FileName), overwrite: true);
            await using (var output = new FileStream(partial, FileMode.CreateNew, FileAccess.Write, FileShare.None, 4096, true))
                await JsonSerializer.SerializeAsync(output, receipt, cancellationToken: ct).ConfigureAwait(false);
            ct.ThrowIfCancellationRequested();
            File.Move(partial, ReceiptPath, overwrite: true);
        }
        finally
        {
            File.Delete(partial);
        }
    }

    internal VelopackAsset? ReadPending()
    {
        if (!File.Exists(ReceiptPath)) return null;
        SignedWindowsRelease receipt;
        using (var file = File.OpenRead(ReceiptPath))
        {
            if (file.Length is <= 0 or > 98304) throw new InvalidDataException();
            receipt = JsonSerializer.Deserialize<SignedWindowsRelease>(file) ?? throw new InvalidDataException();
        }
        var (asset, version) = receipt.VerifySigned(publicKey);
        // WHY: Manual upgrades or an actually missing package leave a valid receipt that should clear quietly without hiding ACL errors.
        if (version <= current)
        {
            DiscardFailedUpdate();
            return null;
        }
        try
        {
            using var _ = File.OpenRead(Path.Combine(packages, asset.FileName));
        }
        catch (FileNotFoundException)
        {
            DiscardFailedUpdate();
            return null;
        }
        return asset;
    }

    internal void DiscardFailedUpdate()
    {
        try { File.Delete(ReceiptPath); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    internal async Task ApplyAsync(string expectedVersion, bool restart, string[]? restartArgs, CancellationToken ct)
    {
        var pending = ReadPending();
        if (pending is null || pending.Version.ToString() != expectedVersion)
            throw new InvalidDataException("No matching signed update is ready.");

        // WHY: Lock out writers/deletion until Update.exe has accepted the explicit
        // package. Otherwise a missing file can cause a fallback to another package.
        await using var package = new FileStream(Path.Combine(packages, pending.FileName),
            FileMode.Open, FileAccess.Read, FileShare.Read, 65536, FileOptions.Asynchronous | FileOptions.SequentialScan);
        await VerifyPackageAsync(package, pending, ct).ConfigureAwait(false);
        ct.ThrowIfCancellationRequested();
        File.Delete(ReceiptPath);
        await launch(pending, restart, restartArgs).ConfigureAwait(false);
    }

    private static async Task VerifyPackageAsync(FileStream package, VelopackAsset asset, CancellationToken ct)
    {
        if (package.Length != asset.Size ||
            !CryptographicOperations.FixedTimeEquals(await SHA256.HashDataAsync(package, ct).ConfigureAwait(false),
                Convert.FromHexString(asset.SHA256)))
            throw new InvalidDataException("The update does not match the signed release.");
    }
}
