using System.Collections.Concurrent;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Glossa.Core;

namespace Glossa.Engines;

public sealed class DpapiSecretStore : ISecretStore
{
    private static readonly byte[] DefaultEntropy =
        Encoding.UTF8.GetBytes("io.github.adonis0123.glossa.dpapi.secrets.v1");

    private readonly object _gate = new();
    private readonly string _filePath;
    private readonly byte[] _entropy;

    public static string DefaultFilePath =>
        Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "Glossa",
            "secrets.dat");

    public string FilePath => _filePath;

    public DpapiSecretStore(string? filePath = null, byte[]? customEntropy = null)
    {
        _filePath = string.IsNullOrWhiteSpace(filePath) ? DefaultFilePath : filePath;
        _entropy = customEntropy is { Length: > 0 } ? (byte[])customEntropy.Clone() : DefaultEntropy;
    }

    public string? GetSecret(string key)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(key);
        lock (_gate)
        {
            var secrets = LoadLocked();
            return secrets.GetValueOrDefault(key);
        }
    }

    public void SetSecret(string key, string value)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(key);
        if (string.IsNullOrWhiteSpace(value))
        {
            DeleteSecret(key);
            return;
        }

        lock (_gate)
        {
            var secrets = LoadLocked();
            secrets[key] = value.Trim();
            SaveLocked(secrets);
        }
    }

    public void DeleteSecret(string key)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(key);
        lock (_gate)
        {
            var secrets = LoadLocked();
            if (secrets.Remove(key))
            {
                SaveLocked(secrets);
            }
        }
    }

    private Dictionary<string, string> LoadLocked()
    {
        if (!File.Exists(_filePath))
        {
            return new Dictionary<string, string>(StringComparer.Ordinal);
        }

        byte[] encrypted;
        try
        {
            encrypted = File.ReadAllBytes(_filePath);
        }
        catch (Exception ex)
        {
            throw new EngineException(
                EngineErrorKind.NotConfigured,
                "Cannot read encrypted secrets store.",
                ex);
        }

        if (encrypted.Length == 0)
        {
            return new Dictionary<string, string>(StringComparer.Ordinal);
        }

        byte[] plainBytes = [];
        try
        {
            plainBytes = ProtectedData.Unprotect(encrypted, _entropy, DataProtectionScope.CurrentUser);
            var parsed = JsonSerializer.Deserialize<Dictionary<string, string>>(plainBytes);
            return parsed is not null
                ? new Dictionary<string, string>(parsed, StringComparer.Ordinal)
                : new Dictionary<string, string>(StringComparer.Ordinal);
        }
        catch (Exception ex)
        {
            throw new EngineException(
                EngineErrorKind.NotConfigured,
                "Encrypted secrets store could not be decrypted for the current Windows user.",
                ex);
        }
        finally
        {
            if (plainBytes.Length > 0)
            {
                CryptographicOperations.ZeroMemory(plainBytes);
            }
        }
    }

    private void SaveLocked(Dictionary<string, string> secrets)
    {
        var directory = Path.GetDirectoryName(_filePath);
        if (string.IsNullOrEmpty(directory))
        {
            throw new EngineException(EngineErrorKind.NotConfigured, "Invalid secrets store directory.");
        }

        byte[] plainBytes = [];
        try
        {
            Directory.CreateDirectory(directory);
            plainBytes = JsonSerializer.SerializeToUtf8Bytes(secrets);
            var encrypted = ProtectedData.Protect(plainBytes, _entropy, DataProtectionScope.CurrentUser);

            var tempPath = Path.Combine(directory, $".{Path.GetFileName(_filePath)}.{Guid.NewGuid():N}.tmp");
            try
            {
                using (var fs = new FileStream(tempPath, FileMode.CreateNew, FileAccess.Write, FileShare.None, 4096, FileOptions.WriteThrough))
                {
                    fs.Write(encrypted, 0, encrypted.Length);
                    fs.Flush(flushToDisk: true);
                }

                File.Move(tempPath, _filePath, overwrite: true);
            }
            catch
            {
                try
                {
                    if (File.Exists(tempPath))
                    {
                        File.Delete(tempPath);
                    }
                }
                catch
                {
                }

                throw;
            }
        }
        catch (EngineException)
        {
            throw;
        }
        catch (Exception ex)
        {
            throw new EngineException(
                EngineErrorKind.NotConfigured,
                "Cannot write encrypted secrets store.",
                ex);
        }
        finally
        {
            if (plainBytes.Length > 0)
            {
                CryptographicOperations.ZeroMemory(plainBytes);
            }
        }
    }
}

public sealed class InMemorySecretStore : ISecretStore
{
    private readonly ConcurrentDictionary<string, string> _secrets = new(StringComparer.Ordinal);

    public string? GetSecret(string key)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(key);
        return _secrets.GetValueOrDefault(key);
    }

    public void SetSecret(string key, string value)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(key);
        if (string.IsNullOrWhiteSpace(value))
        {
            DeleteSecret(key);
            return;
        }

        _secrets[key] = value.Trim();
    }

    public void DeleteSecret(string key)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(key);
        _secrets.TryRemove(key, out _);
    }
}
