using System.Globalization;
using System.Numerics;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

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
    public const string CanonicalReleasesUrl = "https://github.com/Adonis0123/glossa/releases";
    public const string CanonicalFeedPrefix = "https://github.com/Adonis0123/glossa/releases/download/";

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
        if (string.IsNullOrWhiteSpace(feedUrl))
        {
            return false;
        }

        var trimmed = feedUrl.Trim();
        if (trimmed.Contains("..", StringComparison.Ordinal) || trimmed.Contains('\\'))
        {
            return false;
        }

        if (!Uri.TryCreate(trimmed, UriKind.Absolute, out var uri))
        {
            return false;
        }

        if (!string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase) ||
            !string.IsNullOrEmpty(uri.UserInfo) ||
            !string.IsNullOrEmpty(uri.Query) ||
            !string.IsNullOrEmpty(uri.Fragment))
        {
            return false;
        }

        return uri.AbsoluteUri.StartsWith(CanonicalFeedPrefix, StringComparison.OrdinalIgnoreCase);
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

    // WHY: These checks use RFC 8032's strict Ed25519 encoding rules.
    public static class Ed25519
    {
        private static readonly BigInteger P = (BigInteger.One << 255) - 19;
        private static readonly BigInteger L = (BigInteger.One << 252) +
                                               BigInteger.Parse("27742317777372353535851937790883648493", CultureInfo.InvariantCulture);
        private static readonly BigInteger D = Mod(-121665 * ModInverse(121666, P), P);
        private static readonly BigInteger TwoD = Mod(2 * D, P);
        private static readonly BigInteger SqrtMinusOne = BigInteger.ModPow(2, (P - 1) / 4, P);
        private static readonly ExtendedPoint BasePoint = CreateBasePoint();

        private readonly record struct ExtendedPoint(BigInteger X, BigInteger Y, BigInteger Z, BigInteger T)
        {
            public static ExtendedPoint Neutral => new(BigInteger.Zero, BigInteger.One, BigInteger.One, BigInteger.Zero);
        }

        public static byte[] GetPublicKey(ReadOnlySpan<byte> privateSeed32)
        {
            if (privateSeed32.Length != 32)
            {
                throw new ArgumentException("Ed25519 private seed must be 32 bytes.", nameof(privateSeed32));
            }

            Span<byte> hash = stackalloc byte[64];
            SHA512.HashData(privateSeed32, hash);
            var scalar = ClampScalar(hash[..32]);
            var point = ScalarMultiply(BasePoint, scalar);
            return EncodePoint(point);
        }

        public static byte[] Sign(ReadOnlySpan<byte> privateSeed32, ReadOnlySpan<byte> message)
        {
            if (privateSeed32.Length != 32)
            {
                throw new ArgumentException("Ed25519 private seed must be 32 bytes.", nameof(privateSeed32));
            }

            Span<byte> secretHash = stackalloc byte[64];
            SHA512.HashData(privateSeed32, secretHash);
            var a = ClampScalar(secretHash[..32]);
            var publicKey = EncodePoint(ScalarMultiply(BasePoint, a));

            var rInput = new byte[32 + message.Length];
            secretHash[32..64].CopyTo(rInput.AsSpan(0, 32));
            message.CopyTo(rInput.AsSpan(32));
            var r = DecodeScalarModL(SHA512.HashData(rInput));

            var rEncoded = EncodePoint(ScalarMultiply(BasePoint, r));

            var kInput = new byte[64 + message.Length];
            rEncoded.CopyTo(kInput.AsSpan(0, 32));
            publicKey.CopyTo(kInput.AsSpan(32, 32));
            message.CopyTo(kInput.AsSpan(64));
            var k = DecodeScalarModL(SHA512.HashData(kInput));

            var s = Mod(r + (k * a), L);
            var signature = new byte[64];
            rEncoded.CopyTo(signature.AsSpan(0, 32));
            EncodeLittleEndian32(s, signature.AsSpan(32, 32));
            return signature;
        }

        public static bool Verify(ReadOnlySpan<byte> publicKey, ReadOnlySpan<byte> message, ReadOnlySpan<byte> signature)
        {
            if (publicKey.Length != 32 || signature.Length != 64)
            {
                return false;
            }

            var rEncoded = signature[..32];
            var sBytes = signature[32..64];
            var s = new BigInteger(sBytes, isUnsigned: true, isBigEndian: false);
            if (s < BigInteger.Zero || s >= L)
            {
                return false;
            }

            if (!TryDecodePoint(publicKey, out var aPoint) || !TryDecodePoint(rEncoded, out var rPoint))
            {
                return false;
            }

            var kInput = new byte[64 + message.Length];
            rEncoded.CopyTo(kInput.AsSpan(0, 32));
            publicKey.CopyTo(kInput.AsSpan(32, 32));
            message.CopyTo(kInput.AsSpan(64));
            var k = DecodeScalarModL(SHA512.HashData(kInput));

            var lhs = ScalarMultiply(BasePoint, s);
            var rhs = AddPoints(rPoint, ScalarMultiply(aPoint, k));

            var lhsBytes = EncodePoint(lhs);
            var rhsBytes = EncodePoint(rhs);
            return CryptographicOperations.FixedTimeEquals(lhsBytes, rhsBytes);
        }

        private static BigInteger ClampScalar(ReadOnlySpan<byte> first32)
        {
            Span<byte> clamped = stackalloc byte[32];
            first32.CopyTo(clamped);
            clamped[0] &= 248;
            clamped[31] &= 63;
            clamped[31] |= 64;
            return new BigInteger(clamped, isUnsigned: true, isBigEndian: false);
        }

        private static BigInteger DecodeScalarModL(ReadOnlySpan<byte> bytes64)
        {
            var raw = new BigInteger(bytes64, isUnsigned: true, isBigEndian: false);
            return Mod(raw, L);
        }

        private static void EncodeLittleEndian32(BigInteger value, Span<byte> destination)
        {
            destination.Clear();
            var bytes = value.ToByteArray(isUnsigned: true, isBigEndian: false);
            bytes.AsSpan(0, Math.Min(32, bytes.Length)).CopyTo(destination);
        }

        private static byte[] EncodePoint(ExtendedPoint p)
        {
            var zInv = ModInverse(p.Z, P);
            var x = Mod(p.X * zInv, P);
            var y = Mod(p.Y * zInv, P);
            var output = new byte[32];
            EncodeLittleEndian32(y, output);
            if (!x.IsEven)
            {
                output[31] |= 0x80;
            }

            return output;
        }

        private static bool TryDecodePoint(ReadOnlySpan<byte> encoded, out ExtendedPoint point)
        {
            point = ExtendedPoint.Neutral;
            if (encoded.Length != 32)
            {
                return false;
            }

            Span<byte> copy = stackalloc byte[32];
            encoded.CopyTo(copy);
            var xSign = (copy[31] >> 7) & 1;
            copy[31] &= 0x7F;

            var y = new BigInteger(copy, isUnsigned: true, isBigEndian: false);
            if (y >= P)
            {
                return false;
            }

            var y2 = Mod(y * y, P);
            var u = Mod(y2 - BigInteger.One, P);
            var v = Mod((D * y2) + BigInteger.One, P);
            var beta = Mod(u * ModInverse(v, P), P);

            var x = BigInteger.ModPow(beta, (P + 3) / 8, P);
            if (Mod((x * x) - beta, P) != BigInteger.Zero)
            {
                x = Mod(x * SqrtMinusOne, P);
            }

            if (Mod((x * x) - beta, P) != BigInteger.Zero)
            {
                return false;
            }

            if (x.IsZero && xSign == 1)
            {
                return false;
            }

            var currentBit = x.IsEven ? 0 : 1;
            if (currentBit != xSign)
            {
                x = P - x;
            }

            point = new ExtendedPoint(x, y, BigInteger.One, Mod(x * y, P));
            return true;
        }

        private static ExtendedPoint AddPoints(ExtendedPoint p1, ExtendedPoint p2)
        {
            var a = Mod((p1.Y - p1.X) * (p2.Y - p2.X), P);
            var b = Mod((p1.Y + p1.X) * (p2.Y + p2.X), P);
            var c = Mod(Mod(p1.T * TwoD, P) * p2.T, P);
            var d = Mod(2 * p1.Z * p2.Z, P);
            var e = Mod(b - a, P);
            var f = Mod(d - c, P);
            var g = Mod(d + c, P);
            var h = Mod(b + a, P);
            return new ExtendedPoint(
                Mod(e * f, P),
                Mod(g * h, P),
                Mod(f * g, P),
                Mod(e * h, P));
        }

        private static ExtendedPoint ScalarMultiply(ExtendedPoint point, BigInteger scalar)
        {
            var result = ExtendedPoint.Neutral;
            var addend = point;
            var k = scalar;
            while (k > BigInteger.Zero)
            {
                if (!k.IsEven)
                {
                    result = AddPoints(result, addend);
                }

                addend = AddPoints(addend, addend);
                k >>= 1;
            }

            return result;
        }

        private static ExtendedPoint CreateBasePoint()
        {
            var by = Mod(4 * ModInverse(5, P), P);
            Span<byte> encoded = stackalloc byte[32];
            EncodeLittleEndian32(by, encoded);
            if (!TryDecodePoint(encoded, out var b))
            {
                throw new InvalidOperationException("Failed to initialize Ed25519 base point.");
            }

            return b;
        }

        private static BigInteger Mod(BigInteger value, BigInteger modulus)
        {
            var rem = value % modulus;
            return rem.Sign < 0 ? rem + modulus : rem;
        }

        private static BigInteger ModInverse(BigInteger value, BigInteger prime)
        {
            return BigInteger.ModPow(Mod(value, prime), prime - 2, prime);
        }
    }
}
