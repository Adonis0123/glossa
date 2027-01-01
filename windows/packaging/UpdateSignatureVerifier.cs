using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using NSec.Cryptography;

namespace Glossa.App.Packaging;

public enum UpdateChannelKind
{
    Release,
    LocalUnsigned,
    InvalidConfiguration
}

public sealed record SignedReleaseManifest(
    string Version,
    string FileName,
    string Sha256Hex,
    long SizeBytes,
    bool IsDelta = false);

public sealed record UpdateVerificationResult(
    bool IsValid,
    string Reason,
    SignedReleaseManifest? Manifest = null);

// WHY: A checksum proves integrity only after the release feed has been authenticated.
public static class UpdateSignatureVerifier
{
    public const string CanonicalReleasesUrl = "https://github.com/Adonis0123/keyling/releases";
    public const string CanonicalFeedPrefix = "https://github.com/Adonis0123/keyling/releases/download/";

    public static UpdateChannelKind DetermineChannel(string? publicKeyBase64OrHex, string? feedUrl)
    {
        if (string.IsNullOrWhiteSpace(publicKeyBase64OrHex) && string.IsNullOrWhiteSpace(feedUrl))
        {
            return UpdateChannelKind.LocalUnsigned;
        }

        if (!TryDecodeKey(publicKeyBase64OrHex, 32, out _) || !IsCanonicalFeedUrl(feedUrl))
        {
            return UpdateChannelKind.InvalidConfiguration;
        }

        return UpdateChannelKind.Release;
    }

    public static bool IsCanonicalFeedUrl(string? feedUrl)
    {
        if (feedUrl?.StartsWith(CanonicalFeedPrefix, StringComparison.Ordinal) != true) return false;
        var parts = feedUrl[CanonicalFeedPrefix.Length..].Split('/');
        return parts is [var tag, "releases.win.json" or "releases.win.json.sig"] && WindowsVersion(tag) is not null;
    }

    internal static Version? WindowsVersion(string? tag)
    {
        const string prefix = "win-v";
        return tag?.StartsWith(prefix, StringComparison.Ordinal) == true &&
               Version.TryParse(tag.AsSpan(prefix.Length), out var version) &&
               version.Build >= 0 && version.Revision == -1 && tag == prefix + version
            ? version : null;
    }

    public static UpdateVerificationResult VerifyFeedAndArchive(
        ReadOnlySpan<byte> feedJsonBytes,
        ReadOnlySpan<byte> detachedFeedSignature,
        ReadOnlySpan<byte> archiveBytes,
        string expectedFileName,
        ReadOnlySpan<byte> publicKey)
    {
        if (publicKey.Length != 32)
        {
            return new UpdateVerificationResult(false, "Invalid Ed25519 public key length.");
        }

        if (detachedFeedSignature.Length != 64)
        {
            return new UpdateVerificationResult(false, "Invalid detached Ed25519 signature length.");
        }

        if (!Ed25519.Verify(publicKey, feedJsonBytes, detachedFeedSignature))
        {
            return new UpdateVerificationResult(false, "Ed25519 feed signature verification failed.");
        }

        SignedReleaseManifest? manifest;
        try
        {
            manifest = ParseManifestEntry(feedJsonBytes, expectedFileName);
        }
        catch (JsonException ex)
        {
            return new UpdateVerificationResult(false, $"Malformed release feed JSON: {ex.Message}");
        }

        if (manifest is null)
        {
            return new UpdateVerificationResult(false, $"Package '{expectedFileName}' is missing from signed feed.");
        }

        if (manifest.SizeBytes > 0 && archiveBytes.Length != manifest.SizeBytes)
        {
            return new UpdateVerificationResult(
                false,
                $"Archive byte length mismatch: expected {manifest.SizeBytes}, got {archiveBytes.Length}.");
        }

        Span<byte> actualHash = stackalloc byte[32];
        SHA256.HashData(archiveBytes, actualHash);
        var actualHex = Convert.ToHexString(actualHash);
        if (!CryptographicOperations.FixedTimeEquals(
                Encoding.ASCII.GetBytes(actualHex.ToUpperInvariant()),
                Encoding.ASCII.GetBytes(manifest.Sha256Hex.ToUpperInvariant())))
        {
            return new UpdateVerificationResult(false, "Archive SHA-256 digest does not match signed manifest.");
        }

        return new UpdateVerificationResult(true, "Verified", manifest);
    }

    public static bool VerifyDetachedBytes(
        ReadOnlySpan<byte> payload,
        string? signatureBase64OrHex,
        string? publicKeyBase64OrHex)
    {
        if (!TryDecodeKey(publicKeyBase64OrHex, 32, out var publicKey) ||
            !TryDecodeKey(signatureBase64OrHex, 64, out var signature))
        {
            return false;
        }

        return Ed25519.Verify(publicKey, payload, signature);
    }

    public static bool TryDecodeKey(string? encoded, int expectedBytes, out byte[] decoded)
    {
        decoded = [];
        if (string.IsNullOrWhiteSpace(encoded))
        {
            return false;
        }

        var trimmed = encoded.Trim();
        if (trimmed.Length == expectedBytes * 2 && IsHex(trimmed))
        {
            decoded = Convert.FromHexString(trimmed);
            return decoded.Length == expectedBytes;
        }

        try
        {
            var raw = Convert.FromBase64String(trimmed);
            if (raw.Length != expectedBytes)
            {
                return false;
            }

            decoded = raw;
            return true;
        }
        catch (FormatException)
        {
            return false;
        }
    }

    private static bool IsHex(string value)
    {
        foreach (var ch in value)
        {
            var ok = (ch >= '0' && ch <= '9') ||
                     (ch >= 'a' && ch <= 'f') ||
                     (ch >= 'A' && ch <= 'F');
            if (!ok)
            {
                return false;
            }
        }

        return true;
    }

    private static SignedReleaseManifest? ParseManifestEntry(ReadOnlySpan<byte> jsonBytes, string expectedFileName)
    {
        using var doc = JsonDocument.Parse(jsonBytes.ToArray());
        var root = doc.RootElement;
        if (root.ValueKind == JsonValueKind.Object &&
            root.TryGetProperty("Assets", out var assets) &&
            assets.ValueKind == JsonValueKind.Array)
        {
            foreach (var item in assets.EnumerateArray())
            {
                var entry = ReadAssetObject(item);
                if (entry is not null &&
                    string.Equals(entry.FileName, expectedFileName, StringComparison.OrdinalIgnoreCase))
                {
                    return entry;
                }
            }

            return null;
        }

        if (root.ValueKind == JsonValueKind.Object)
        {
            var single = ReadAssetObject(root);
            if (single is not null &&
                string.Equals(single.FileName, expectedFileName, StringComparison.OrdinalIgnoreCase))
            {
                return single;
            }
        }

        return null;
    }

    private static SignedReleaseManifest? ReadAssetObject(JsonElement element)
    {
        var fileName = TryGetString(element, "FileName") ?? TryGetString(element, "fileName");
        var version = TryGetString(element, "Version") ?? TryGetString(element, "version") ?? "0.0.0";
        var rawSha256 = TryGetString(element, "SHA256") ?? TryGetString(element, "sha256");
        if (string.IsNullOrWhiteSpace(fileName) || !TryDecodeKey(rawSha256, 32, out var shaBytes))
        {
            return null;
        }

        var sha256 = Convert.ToHexString(shaBytes);

        long size = 0;
        if (element.TryGetProperty("Size", out var sizeProp) && sizeProp.TryGetInt64(out var parsedSize))
        {
            size = parsedSize;
        }
        else if (element.TryGetProperty("size", out var lowerSizeProp) && lowerSizeProp.TryGetInt64(out var parsedLower))
        {
            size = parsedLower;
        }

        var type = TryGetString(element, "Type") ?? TryGetString(element, "type") ?? "Full";
        var isDelta = string.Equals(type, "Delta", StringComparison.OrdinalIgnoreCase) ||
                      fileName.EndsWith("-delta.nupkg", StringComparison.OrdinalIgnoreCase);

        return new SignedReleaseManifest(version, fileName, sha256, size, isDelta);
    }

    private static string? TryGetString(JsonElement element, string property)
    {
        return element.TryGetProperty(property, out var value) && value.ValueKind == JsonValueKind.String
            ? value.GetString()
            : null;
    }

    public static class Ed25519
    {
        private static SignatureAlgorithm Algorithm => SignatureAlgorithm.Ed25519;

        public static byte[] GetPublicKey(ReadOnlySpan<byte> privateSeed32)
        {
            using var key = Key.Import(Algorithm, privateSeed32, KeyBlobFormat.RawPrivateKey);
            return key.PublicKey.Export(KeyBlobFormat.RawPublicKey);
        }

        public static byte[] Sign(ReadOnlySpan<byte> privateSeed32, ReadOnlySpan<byte> message)
        {
            using var key = Key.Import(Algorithm, privateSeed32, KeyBlobFormat.RawPrivateKey);
            return Algorithm.Sign(key, message);
        }

        public static bool Verify(ReadOnlySpan<byte> publicKey, ReadOnlySpan<byte> message, ReadOnlySpan<byte> signature) =>
            publicKey.Length == 32 && signature.Length == 64 &&
            PublicKey.TryImport(Algorithm, publicKey, KeyBlobFormat.RawPublicKey, out var key) && key is not null &&
            Algorithm.Verify(key, message, signature);
    }
}
