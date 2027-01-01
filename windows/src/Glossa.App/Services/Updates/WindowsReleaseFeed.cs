using System.IO;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using Glossa.App.Packaging;
using Velopack;

namespace Glossa.App.Services;

// WHY: Keep the original signed bytes. Neither a second HTTP response nor Velopack's
// highest local package is authoritative when the app later exits or restarts.
internal sealed record SignedWindowsRelease(byte[] Feed, string Signature)
{
    internal VelopackAsset Verify(string publicKey, Version current, Version? expected = null)
    {
        var (asset, version) = VerifySigned(publicKey, expected);
        if (version <= current) throw new InvalidDataException("Unexpected Windows release.");
        return asset;
    }

    internal (VelopackAsset Asset, Version Version) VerifySigned(string publicKey, Version? expected = null)
    {
        if (Feed is not { Length: > 0 and <= 65536 } || Signature is not { Length: > 0 and <= 256 } ||
            !UpdateSignatureVerifier.VerifyDetachedBytes(Feed, Signature, publicKey))
            throw new InvalidDataException("Invalid update signature.");

        var assets = VelopackAssetFeed.FromJson(Encoding.UTF8.GetString(Feed)).Assets;
        if (assets is not [{ PackageId: "GlossaApp", Type: VelopackAssetType.Full } asset] ||
            UpdateSignatureVerifier.WindowsVersion("win-v" + asset.Version) is not { } version ||
            (expected is not null && version != expected) ||
            asset.FileName != $"GlossaApp-{version}-full.nupkg" ||
            asset.Size is <= 0 or > 512 * 1024 * 1024 ||
            asset.SHA256 is not { Length: 64 } || !asset.SHA256.All(char.IsAsciiHexDigit))
            throw new InvalidDataException("Unexpected Windows release.");
        return (asset, version);
    }
}

internal sealed class WindowsReleaseFeed(HttpClient client)
{
    // WHY: The numeric id survives a repository rename. A name would answer with a redirect, which is refused below.
    private const string Releases = "https://api.github.com/repositories/1495734395/releases";
    private const int PageSize = 30;

    internal async Task<Version?> FindLatestAsync(CancellationToken ct)
    {
        // WHY: The repository's "latest" release belongs to the macOS update channel.
        for (var page = 1; page <= 3; page++)
        {
            var body = await ReadAsync($"{Releases}?per_page={PageSize}&page={page}", 2 * 1024 * 1024, ct);
            using var document = JsonDocument.Parse(body);
            var releases = document.RootElement;
            if (releases.ValueKind != JsonValueKind.Array) throw new InvalidDataException();
            var latest = releases.EnumerateArray()
                .Where(x => x.GetProperty("draft").ValueKind == JsonValueKind.False &&
                            x.GetProperty("prerelease").ValueKind == JsonValueKind.False)
                .Select(x => UpdateSignatureVerifier.WindowsVersion(x.GetProperty("tag_name").GetString()))
                .Max();
            if (latest is not null || releases.GetArrayLength() < PageSize) return latest;
        }
        return null;
    }

    internal async Task<SignedWindowsRelease> ReadReleaseAsync(Version version, CancellationToken ct)
    {
        var feed = $"{UpdateSignatureVerifier.CanonicalFeedPrefix}win-v{version}/releases.win.json";
        if (!UpdateSignatureVerifier.IsCanonicalFeedUrl(feed)) throw new InvalidDataException();
        var data = await ReadAsync(feed, 65536, ct);
        var signature = await ReadAsync(feed + ".sig", 256, ct);
        return new(data, Encoding.ASCII.GetString(signature).Trim());
    }

    private async Task<byte[]> ReadAsync(string url, int limit, CancellationToken ct)
    {
        using var response = await GetAsync(url, ct).ConfigureAwait(false);
        await response.Content.LoadIntoBufferAsync(limit, ct).ConfigureAwait(false);
        return await response.Content.ReadAsByteArrayAsync(ct).ConfigureAwait(false);
    }

    internal async Task DownloadAsync(VelopackAsset verified, Stream output, IProgress<int> progress, CancellationToken ct)
    {
        var url = $"{UpdateSignatureVerifier.CanonicalFeedPrefix}win-v{verified.Version}/{verified.FileName}";
        using var response = await GetAsync(url, ct).ConfigureAwait(false);
        if (response.Content.Headers.ContentLength is long length && length != verified.Size)
            throw new InvalidDataException("Incorrect update length.");

        await using var body = await response.Content.ReadAsStreamAsync(ct).ConfigureAwait(false);
        var buffer = new byte[65536];
        long total = 0;
        var last = 0;
        int count;
        while ((count = await body.ReadAsync(buffer, ct).ConfigureAwait(false)) != 0)
        {
            total += count;
            if (total > verified.Size) throw new InvalidDataException("Oversized update.");
            await output.WriteAsync(buffer.AsMemory(0, count), ct).ConfigureAwait(false);
            var percent = (int)(100 * total / verified.Size);
            if (percent > last)
            {
                last = percent;
                progress.Report(percent);
            }
        }
        if (total != verified.Size) throw new InvalidDataException("Truncated update.");
    }

    private async Task<HttpResponseMessage> GetAsync(string url, CancellationToken ct)
    {
        var uri = new Uri(url);
        for (var hop = 0; hop < 4; hop++)
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, uri);
            request.Headers.UserAgent.ParseAdd("Glossa-Windows");
            var response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, ct).ConfigureAwait(false);
            if (response.StatusCode == System.Net.HttpStatusCode.OK) return response;

            using (response)
            {
                if ((int)response.StatusCode is not (301 or 302 or 303 or 307 or 308))
                    throw new HttpRequestException("Cannot read Windows release.", null, response.StatusCode);
                if (uri.Host == "api.github.com" ||
                    response.Headers.Location is not { IsAbsoluteUri: true, Scheme: "https", IsDefaultPort: true,
                        UserInfo: "", Fragment: "" } next ||
                    !(next.Host is "release-assets.githubusercontent.com" or "objects.githubusercontent.com" || IsRenamedRepository(uri, next)))
                    throw new InvalidDataException("Unexpected release redirect.");
                uri = next;
            }
        }
        throw new InvalidDataException("Too many release redirects.");
    }

    // WHY: GitHub answers a renamed repository's old address with the same file under the same owner.
    private static bool IsRenamedRepository(Uri from, Uri to) =>
        from.Host == "github.com" && to is { Host: "github.com", Query: "", Segments: [_, "Adonis0123/", _, .. var file] } &&
        from.Segments is [_, "Adonis0123/", _, .. var requested] && file.SequenceEqual(requested);
}
