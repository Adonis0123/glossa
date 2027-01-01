using System.Buffers;
using System.IO;
using System.Net.Http;
using System.Numerics;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using Glossa.Core;
using Microsoft.ML.OnnxRuntime;

namespace Glossa.Capture;

public interface IImageTextReader
{
    Task<IReadOnlyList<RecognizedLine>> ReadLinesAsync(CapturedBitmap bitmap, CancellationToken ct = default);
    Task<IReadOnlyList<OcrParagraph>> ReadParagraphsAsync(CapturedBitmap bitmap, CancellationToken ct = default);

    Task<IReadOnlyList<RecognizedLine>> ReadHoverLinesAsync(
        CapturedBitmap bitmap,
        ScreenPoint cursorInImage,
        CancellationToken ct = default) =>
        ReadLinesAsync(bitmap, ct);
}

public sealed record OcrModelAssetDescriptor(
    string FileName,
    string DisplayName,
    string DownloadUrl,
    long ExpectedBytes,
    string ExpectedSha256,
    string License = "Apache-2.0");

public sealed record RapidOcrModelStatus(
    bool IsInstalled,
    string ModelDirectory,
    bool HasDetectorModel,
    bool HasRecognizerModel,
    bool HasDictionary,
    long TotalBytesOnDisk,
    IReadOnlyList<OcrModelAssetDescriptor> RequiredAssets);

public static class RapidOcrModelManager
{
    public const string DetectorModelFileName = "ch_PP-OCRv5_mobile_det.onnx";
    public const string RecognizerModelFileName = "ch_PP-OCRv5_rec_mobile_infer.onnx";
    public const string DictionaryFileName = "ppocrv5_dict.txt";

    public static readonly IReadOnlyList<OcrModelAssetDescriptor> RequiredAssets =
    [
        new(
            DetectorModelFileName,
            "PP-OCRv5 Mobile Text Detector (ONNX)",
            "https://huggingface.co/PaddlePaddle/PP-OCRv5_mobile_det_onnx/resolve/main/inference.onnx",
            4_826_518,
            "a431985659dc921974177a95adcfbb90fd9e51989a5e04d70d0b75f597b6e61d"),
        new(
            RecognizerModelFileName,
            "PP-OCRv5 Mobile Bilingual EN/CJK Recognizer (ONNX)",
            "https://huggingface.co/PaddlePaddle/PP-OCRv5_mobile_rec_onnx/resolve/main/inference.onnx",
            16_534_782,
            "da72dc72ca4dc220df0dfde68c1dedc31c58d3e76a25871122e5056227d50092"),
        new(
            DictionaryFileName,
            "PP-OCRv5 Character Vocabulary",
            "https://raw.githubusercontent.com/PaddlePaddle/PaddleOCR/main/ppocr/utils/dict/ppocrv5_dict.txt",
            74_012,
            "d1979e9f794c464c0d2e0b70a7fe14dd978e9dc644c0e71f14158cdf8342af1b"),
    ];

    public static string GetDefaultModelDirectory()
    {
        string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        return Path.Combine(localAppData, "Glossa", "models", "ocr");
    }

    public static RapidOcrModelStatus CheckStatus(string? modelDirectory = null) =>
        CheckStatus(string.IsNullOrWhiteSpace(modelDirectory) ? GetDefaultModelDirectory() : modelDirectory, RequiredAssets);

    private static RapidOcrModelStatus CheckStatus(string dir, IReadOnlyList<OcrModelAssetDescriptor> assets)
    {
        // WHY: The capture path runs on every lookup. Hash the model during installation.
        long InstalledBytes(string name)
        {
            var file = new FileInfo(Path.Combine(dir, name));
            var expected = assets.First(a => a.FileName == name).ExpectedBytes;
            return file.Exists && file.Length == expected ? expected : 0;
        }

        var detector = InstalledBytes(DetectorModelFileName);
        var recognizer = InstalledBytes(RecognizerModelFileName);
        var dictionary = InstalledBytes(DictionaryFileName);
        return new RapidOcrModelStatus(
            detector > 0 && recognizer > 0 && dictionary > 0, dir, detector > 0, recognizer > 0, dictionary > 0,
            detector + recognizer + dictionary, assets);
    }

    public const int MaxHttpsRedirects = 5;

    public static async Task<RapidOcrModelStatus> DownloadModelsAsync(
        string? modelDirectory = null,
        IProgress<double>? progress = null,
        CancellationToken ct = default)
    {
        using var handler = new SocketsHttpHandler
        {
            AllowAutoRedirect = false,
            AutomaticDecompression = System.Net.DecompressionMethods.All,
            ConnectTimeout = TimeSpan.FromSeconds(15),
        };
        using var client = new HttpClient(handler)
        {
            Timeout = TimeSpan.FromMinutes(5),
        };
        client.DefaultRequestHeaders.UserAgent.ParseAdd("Glossa/1.0");
        return await DownloadModelsAsync(client, modelDirectory, progress, ct).ConfigureAwait(false);
    }

    public static Task<RapidOcrModelStatus> DownloadModelsAsync(
        HttpClient httpClient,
        string? modelDirectory = null,
        IProgress<double>? progress = null,
        CancellationToken ct = default) =>
        DownloadAssetsAsync(httpClient, string.IsNullOrWhiteSpace(modelDirectory) ? GetDefaultModelDirectory() : modelDirectory,
            RequiredAssets, progress, ct);

    internal static async Task<RapidOcrModelStatus> DownloadAssetsAsync(
        HttpClient httpClient,
        string dir,
        IReadOnlyList<OcrModelAssetDescriptor> assets,
        IProgress<double>? progress = null,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(httpClient);
        Directory.CreateDirectory(dir);
        var total = assets.Sum(a => a.ExpectedBytes);
        long completed = 0;

        foreach (var asset in assets)
        {
            ct.ThrowIfCancellationRequested();
            string path = Path.Combine(dir, asset.FileName);
            if (!await IsVerifiedAsync(path, asset, ct).ConfigureAwait(false))
            {
                string temp = $"{path}.{Guid.NewGuid():N}.downloading";
                try
                {
                    using var response = await GetWithSafeHttpsRedirectsAsync(httpClient, asset.DownloadUrl, ct).ConfigureAwait(false);
                    response.EnsureSuccessStatusCode();
                    await using var source = await response.Content.ReadAsStreamAsync(ct).ConfigureAwait(false);
                    using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
                    long received = 0;
                    await using (var output = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None, 65536, useAsync: true))
                    {
                        byte[] buffer = new byte[65536];
                        int read;
                        while ((read = await source.ReadAsync(buffer, ct).ConfigureAwait(false)) > 0)
                        {
                            received += read;
                            if (received > asset.ExpectedBytes) throw new InvalidDataException("Unexpected OCR model size.");
                            hash.AppendData(buffer, 0, read);
                            await output.WriteAsync(buffer.AsMemory(0, read), ct).ConfigureAwait(false);
                            progress?.Report((completed + received) / (double)total);
                        }
                    }
                    if (received != asset.ExpectedBytes ||
                        !Convert.ToHexString(hash.GetHashAndReset()).Equals(asset.ExpectedSha256, StringComparison.OrdinalIgnoreCase))
                    {
                        throw new InvalidDataException("OCR model failed SHA-256 verification.");
                    }

                    ct.ThrowIfCancellationRequested();
                    File.Move(temp, path, overwrite: true);
                }
                finally
                {
                    try { File.Delete(temp); }
                    catch (IOException) { }
                    catch (UnauthorizedAccessException) { }
                }
            }

            completed += asset.ExpectedBytes;
            progress?.Report(completed / (double)total);
        }

        return CheckStatus(dir, assets);
    }

    private static async Task<bool> IsVerifiedAsync(string path, OcrModelAssetDescriptor asset, CancellationToken ct)
    {
        var file = new FileInfo(path);
        if (!file.Exists || file.Length != asset.ExpectedBytes) return false;

        await using var stream = file.OpenRead();
        var digest = await SHA256.HashDataAsync(stream, ct).ConfigureAwait(false);
        return Convert.ToHexString(digest).Equals(asset.ExpectedSha256, StringComparison.OrdinalIgnoreCase);
    }

    internal static async Task<HttpResponseMessage> GetWithSafeHttpsRedirectsAsync(
        HttpClient httpClient,
        string initialUrl,
        CancellationToken ct)
    {
        if (!Uri.TryCreate(initialUrl, UriKind.Absolute, out Uri? currentUri) ||
            !string.Equals(currentUri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase))
        {
            throw new InvalidOperationException(
                $"OCR model downloads require an HTTPS URL, rejected '{initialUrl}'.");
        }

        for (int hop = 0; hop <= MaxHttpsRedirects; hop++)
        {
            ct.ThrowIfCancellationRequested();

            // WHY: A fresh request prevents credentials from crossing origins on a CDN redirect.
            using var request = new HttpRequestMessage(HttpMethod.Get, currentUri);
            HttpResponseMessage response = await httpClient.SendAsync(
                request,
                HttpCompletionOption.ResponseHeadersRead,
                ct).ConfigureAwait(false);

            int code = (int)response.StatusCode;
            if (code is 301 or 302 or 303 or 307 or 308)
            {
                Uri? location = response.Headers.Location;
                response.Dispose();

                if (location is null)
                {
                    throw new HttpRequestException($"HTTP {code} redirect missing Location header for '{currentUri}'.");
                }

                if (hop == MaxHttpsRedirects)
                {
                    throw new HttpRequestException(
                        $"Exceeded maximum HTTPS redirect count ({MaxHttpsRedirects}) downloading '{initialUrl}'.");
                }

                Uri nextUri = location.IsAbsoluteUri ? location : new Uri(currentUri, location);
                if (!string.Equals(nextUri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase))
                {
                    throw new InvalidOperationException(
                        $"Blocked unsafe non-HTTPS redirect from '{currentUri}' to '{nextUri}'.");
                }

                currentUri = nextUri;
                continue;
            }

            return response;
        }

        throw new HttpRequestException($"Exceeded maximum HTTPS redirect count ({MaxHttpsRedirects}).");
    }
}

public sealed class RapidOcrOnnxEngine : IDisposable
{
    private readonly string _modelDirectory;
    private readonly object _sessionLock = new();
    private InferenceSession? _detSession;
    private InferenceSession? _recSession;
    private string[]? _vocabulary;
    private int _warmupStarted;
    private volatile bool _disposed;

    public RapidOcrOnnxEngine(string? modelDirectory = null)
    {
        _modelDirectory = string.IsNullOrWhiteSpace(modelDirectory)
            ? RapidOcrModelManager.GetDefaultModelDirectory()
            : modelDirectory;
    }

    public bool IsReady => RapidOcrModelManager.CheckStatus(_modelDirectory).IsInstalled;

    public void WarmupInBackground()
    {
        if (_disposed || !IsReady)
        {
            return;
        }

        if (Interlocked.CompareExchange(ref _warmupStarted, 1, 0) != 0)
        {
            return;
        }

        _ = Task.Run(() =>
        {
            try
            {
                if (!_disposed && IsReady)
                {
                    EnsureSessionsLoaded();
                }
            }
            catch
            {
            }
        });
    }

    public IReadOnlyList<RecognizedLine> Recognize(CapturedBitmap bitmap, CancellationToken ct = default) =>
        RecognizeCore(bitmap, cursorInImage: null, ct, out _);

    public IReadOnlyList<RecognizedLine> RecognizeNearPoint(
        CapturedBitmap bitmap,
        ScreenPoint cursorInImage,
        CancellationToken ct = default) =>
        RecognizeCore(bitmap, cursorInImage, ct, out _);

    internal HoverReading ReadHover(CapturedBitmap bitmap, ScreenPoint point, CancellationToken ct)
    {
        var lines = RecognizeCore(bitmap, point, ct, out bool canExpand);
        return new HoverReading(lines, canExpand);
    }

    private IReadOnlyList<RecognizedLine> RecognizeCore(
        CapturedBitmap bitmap,
        ScreenPoint? cursorInImage,
        CancellationToken ct,
        out bool canExpand)
    {
        ObjectDisposedException.ThrowIf(_disposed, this);
        ct.ThrowIfCancellationRequested();
        EnsureSessionsLoaded();

        var detBoxes = RunDetector(bitmap, _detSession!, ct, cursorInImage is not null, out canExpand);
        if (detBoxes.Count == 0)
        {
            return [];
        }

        // WHY: Hover only needs the hovered line and its adjacent wrapped paragraph neighbors; skip distant UI chrome lines.
        if (cursorInImage is { } pt && detBoxes.Count > 5)
        {
            int total = detBoxes.Count;
            detBoxes = FilterBoxesNearCursorBand(detBoxes, pt);
            canExpand |= detBoxes.Count < total;
            if (detBoxes.Count == 0)
            {
                return [];
            }
        }

        // WHY: Parallel single-line CPU inference avoids O(W^2) padding waste; widest boxes run first so long code/headline lines never straggle at the tail.
        var recognized = new RecognizedLine?[detBoxes.Count];
        var parallelism = Math.Clamp(Environment.ProcessorCount, 1, 24);
        if (detBoxes.Count <= 2 || parallelism <= 1)
        {
            for (int i = 0; i < detBoxes.Count; i++)
            {
                ct.ThrowIfCancellationRequested();
                recognized[i] = RecognizeSingleBox(bitmap, detBoxes[i], _recSession!, _vocabulary!, cursorInImage is not null);
            }
        }
        else
        {
            var scheduled = detBoxes.Count > 3
                ? detBoxes.OrderByDescending(static b => (double)b.Width / Math.Max(1, b.Height)).ToList()
                : detBoxes;
            Parallel.For(
                0,
                scheduled.Count,
                new ParallelOptions { MaxDegreeOfParallelism = parallelism, CancellationToken = ct },
                i =>
                {
                    recognized[i] = RecognizeSingleBox(bitmap, scheduled[i], _recSession!, _vocabulary!, cursorInImage is not null);
                });
        }

        var lines = new List<RecognizedLine>(detBoxes.Count);
        foreach (var line in recognized)
        {
            if (line is not null)
            {
                lines.Add(line);
            }
        }

        var order = OcrGeometry.ReadingOrderIndices(lines.Select(l => l.Box).ToList());
        return order.Select(i => lines[i]).ToList();
    }

    private static RecognizedLine? RecognizeSingleBox(
        CapturedBitmap bitmap,
        PixelRect rawBox,
        InferenceSession recSession,
        string[] vocabulary,
        bool hover)
    {
        var box = TrimBoxToTextInk(bitmap, rawBox);
        var (text, charBoxes, avgConfidence) = RunRecognizerDirect(bitmap, box, recSession, vocabulary);
        if (string.IsNullOrWhiteSpace(text) || avgConfidence < 0.35f)
        {
            return null;
        }

        if (IsLikelyIconNoise(text, box, avgConfidence))
        {
            return null;
        }

        if (hover) text = RefineSpacing(bitmap, text, charBoxes);
        var lineRect = new ScreenRect(box.X, box.Y, box.Width, box.Height);
        IReadOnlyList<RecognizedSegment> segments = BuildSegmentsFromCtcTimesteps(text, charBoxes, lineRect);
        return new RecognizedLine(text, lineRect, segments);
    }

    private static bool IsLikelyIconNoise(string text, PixelRect box, float confidence)
    {
        var trimmed = text.Trim();
        if (trimmed.Length == 0)
        {
            return true;
        }

        var hasMeaningfulChar = false;
        foreach (var ch in trimmed)
        {
            if (char.IsLetterOrDigit(ch) || OcrGeometry.IsCjkChar(ch))
            {
                hasMeaningfulChar = true;
                break;
            }
        }

        if (!hasMeaningfulChar)
        {
            return true;
        }

        // WHY: Action-bar icons (heart, retweet, share, speech bubble) often misread as 1-2 ambiguous symbols in a tiny square box.
        var aspect = (double)box.Width / Math.Max(1, box.Height);
        if (trimmed.Length == 1 && !OcrGeometry.IsCjkChar(trimmed[0]) && !char.IsDigit(trimmed[0]) &&
            aspect < 1.55 && confidence < 0.80f)
        {
            return true;
        }

        if (trimmed.Length == 2 && box.Height <= 18 && aspect < 1.85 && confidence < 0.78f &&
            !trimmed.All(char.IsDigit) && !trimmed.Any(OcrGeometry.IsCjkChar))
        {
            return true;
        }

        return false;
    }

    internal static PixelRect TrimBoxToTextInk(CapturedBitmap bitmap, PixelRect box)
    {
        var imgW = bitmap.PixelWidth;
        var imgH = bitmap.PixelHeight;
        var bgra = bitmap.BgraPixels;
        var current = box;

        // WHY: Strip excessive top/bottom whitespace only when a box is noticeably taller than its glyphs so lowercase rows never clip.
        if (current.Height > 20 && current.Width > 6)
        {
            var topY = Math.Clamp(current.Y, 0, imgH - 1);
            var botY = Math.Clamp(current.Bottom - 1, 0, imgH - 1);
            int bgR = 0, bgG = 0, bgB = 0, cnt = 0;
            var stepX = Math.Max(1, current.Width / 16);
            for (var x = current.X; x < current.Right; x += stepX)
            {
                var i0 = (topY * imgW + x) * 4;
                var i1 = (botY * imgW + x) * 4;
                bgB += bgra[i0] + bgra[i1];
                bgG += bgra[i0 + 1] + bgra[i1 + 1];
                bgR += bgra[i0 + 2] + bgra[i1 + 2];
                cnt += 2;
            }

            if (cnt > 0)
            {
                bgB /= cnt;
                bgG /= cnt;
                bgR /= cnt;
                int firstInk = -1, lastInk = -1;
                for (var y = current.Y; y < current.Bottom; y++)
                {
                    var rowBase = y * imgW * 4;
                    var inkPx = 0;
                    for (var x = current.X; x < current.Right; x++)
                    {
                        var i = rowBase + x * 4;
                        if (Math.Abs(bgra[i] - bgB) + Math.Abs(bgra[i + 1] - bgG) + Math.Abs(bgra[i + 2] - bgR) > 55)
                        {
                            if (++inkPx >= 2) break;
                        }
                    }

                    if (inkPx >= 2)
                    {
                        if (firstInk < 0) firstInk = y;
                        lastInk = y;
                    }
                }

                if (firstInk >= 0)
                {
                    var glyphH = lastInk - firstInk + 1;
                    if (glyphH >= 6 && current.Height > glyphH * 1.55)
                    {
                        var margin = Math.Clamp((int)Math.Round(glyphH * 0.25), 3, 6);
                        var ny0 = Math.Max(current.Y, firstInk - margin);
                        var ny1 = Math.Min(current.Bottom, lastInk + 1 + margin);
                        current = new PixelRect(current.X, ny0, current.Width, Math.Max(1, ny1 - ny0));
                    }
                }
            }
        }

        // WHY: Detach a square leading UI icon separated by a wide blank gutter so icons do not corrupt the first letters.
        if (current.Width > current.Height * 2.4 && current.Height >= 10)
        {
            var topY = Math.Clamp(current.Y, 0, imgH - 1);
            var botY = Math.Clamp(current.Bottom - 1, 0, imgH - 1);
            int bgR = 0, bgG = 0, bgB = 0, cnt = 0;
            for (var x = current.X; x < current.Right; x += Math.Max(1, current.Width / 16))
            {
                var i0 = (topY * imgW + x) * 4;
                var i1 = (botY * imgW + x) * 4;
                bgB += bgra[i0] + bgra[i1];
                bgG += bgra[i0 + 1] + bgra[i1 + 1];
                bgR += bgra[i0 + 2] + bgra[i1 + 2];
                cnt += 2;
            }

            if (cnt > 0)
            {
                bgB /= cnt;
                bgG /= cnt;
                bgR /= cnt;
                var scanMaxX = Math.Min(current.Right, current.X + (int)Math.Ceiling(current.Height * 1.8));
                var leadStart = -1;
                var leadEnd = -1;
                var gapStart = -1;
                var gapEnd = -1;
                for (var x = current.X; x < scanMaxX; x++)
                {
                    var hasInk = false;
                    for (var y = current.Y; y < current.Bottom; y++)
                    {
                        var i = (y * imgW + x) * 4;
                        if (Math.Abs(bgra[i] - bgB) + Math.Abs(bgra[i + 1] - bgG) + Math.Abs(bgra[i + 2] - bgR) > 55)
                        {
                            hasInk = true;
                            break;
                        }
                    }

                    if (hasInk)
                    {
                        if (leadStart < 0)
                        {
                            leadStart = x;
                            leadEnd = x;
                        }
                        else if (gapStart < 0)
                        {
                            leadEnd = x;
                        }
                        else
                        {
                            gapEnd = x;
                            break;
                        }
                    }
                    else if (leadStart >= 0 && gapStart < 0)
                    {
                        gapStart = x;
                    }
                }

                if (leadStart >= 0 && gapStart > leadEnd && gapEnd > gapStart)
                {
                    var leadW = leadEnd - leadStart + 1;
                    var gapW = gapEnd - gapStart;
                    var remainW = current.Right - gapEnd;
                    if (leadW >= 7 && leadW >= current.Height * 0.56 && leadW <= current.Height * 1.35 &&
                        gapW >= current.Height * 0.6 && gapW >= leadW * 0.7 &&
                        remainW >= current.Height * 1.1)
                    {
                        var nx = Math.Max(current.X, gapEnd - 2);
                        current = new PixelRect(nx, current.Y, current.Right - nx, current.Height);
                    }
                }
            }
        }

        return current;
    }

    private static List<PixelRect> FilterBoxesNearCursorBand(List<PixelRect> boxes, ScreenPoint pt)
    {
        int bestIdx = -1;
        double bestDistSq = double.PositiveInfinity;
        for (int i = 0; i < boxes.Count; i++)
        {
            PixelRect b = boxes[i];
            double dx = pt.X < b.Left ? b.Left - pt.X : (pt.X > b.Right ? pt.X - b.Right : 0.0);
            double dy = pt.Y < b.Top ? b.Top - pt.Y : (pt.Y > b.Bottom ? pt.Y - b.Bottom : 0.0);
            double distSq = dx * dx + dy * dy * 2.5;
            if (distSq < bestDistSq)
            {
                bestDistSq = distSq;
                bestIdx = i;
            }
        }

        if (bestIdx < 0)
        {
            return boxes;
        }

        PixelRect anchor = boxes[bestIdx];
        double bandTop = anchor.Top - Math.Max(36.0, anchor.Height * 1.6);
        double bandBottom = anchor.Bottom + Math.Max(36.0, anchor.Height * 1.6);

        // WHY: Expand iteratively across contiguous paragraph lines so 6+ line wrapped sentences never clip at a fixed radius.
        bool expanded = true;
        while (expanded)
        {
            expanded = false;
            foreach (PixelRect b in boxes)
            {
                if (b.Top >= bandTop && b.Bottom <= bandBottom)
                {
                    continue;
                }

                double maxH = Math.Max(anchor.Height, b.Height);
                double overlapX = Math.Min(anchor.Right, b.Right) - Math.Max(anchor.Left, b.Left);
                bool sameColumn = overlapX > 0.25 * Math.Min(anchor.Width, b.Width) ||
                                  Math.Abs(b.Left - anchor.Left) <= 2.5 * maxH;
                if (!sameColumn)
                {
                    continue;
                }

                if (b.Bottom >= bandTop - maxH * 1.15 && b.Top < bandTop)
                {
                    bandTop = b.Top - Math.Max(16.0, b.Height * 0.6);
                    expanded = true;
                }
                else if (b.Top <= bandBottom + maxH * 1.15 && b.Bottom > bandBottom)
                {
                    bandBottom = b.Bottom + Math.Max(16.0, b.Height * 0.6);
                    expanded = true;
                }
            }
        }

        var filtered = new List<PixelRect>(boxes.Count);
        foreach (PixelRect b in boxes)
        {
            if (b.Bottom >= bandTop && b.Top <= bandBottom)
            {
                filtered.Add(b);
            }
        }

        return filtered;
    }

    private void EnsureSessionsLoaded()
    {
        if (_detSession is not null && _recSession is not null && _vocabulary is not null)
        {
            return;
        }

        lock (_sessionLock)
        {
            ObjectDisposedException.ThrowIf(_disposed, this);
            if (_detSession is not null && _recSession is not null && _vocabulary is not null)
            {
                return;
            }

            var status = RapidOcrModelManager.CheckStatus(_modelDirectory);
            if (!status.HasDetectorModel || !status.HasRecognizerModel)
            {
                throw new CaptureException(
                    CaptureFailureKind.OcrUnavailable,
                    $"RapidOCR PP-OCRv5 models are not installed in '{_modelDirectory}'.");
            }

            using var detOpts = new SessionOptions
            {
                GraphOptimizationLevel = GraphOptimizationLevel.ORT_ENABLE_ALL,
                IntraOpNumThreads = Math.Clamp(Environment.ProcessorCount / 4, 2, 8),
                LogSeverityLevel = OrtLoggingLevel.ORT_LOGGING_LEVEL_ERROR,
            };

            // WHY: Recognition runs parallel single-line inferences across CPU cores; 1 intra-op thread per call avoids thread-pool contention.
            using var recOpts = new SessionOptions
            {
                GraphOptimizationLevel = GraphOptimizationLevel.ORT_ENABLE_ALL,
                IntraOpNumThreads = 1,
                LogSeverityLevel = OrtLoggingLevel.ORT_LOGGING_LEVEL_ERROR,
            };

            string detPath = Path.Combine(_modelDirectory, RapidOcrModelManager.DetectorModelFileName);
            string recPath = Path.Combine(_modelDirectory, RapidOcrModelManager.RecognizerModelFileName);
            string dictPath = Path.Combine(_modelDirectory, RapidOcrModelManager.DictionaryFileName);

            var detSession = new InferenceSession(detPath, detOpts);
            InferenceSession? recSession = null;
            try
            {
                recSession = new InferenceSession(recPath, recOpts);
                string[] rawDict = LoadCharacterDictionary(recSession, dictPath);

                // WHY: PaddleOCR reserves CTC index 0 for blank and puts ASCII space after the dictionary.
                var vocab = new string[rawDict.Length + 2];
                vocab[0] = string.Empty;
                for (int i = 0; i < rawDict.Length; i++)
                {
                    vocab[i + 1] = rawDict[i];
                }
                vocab[^1] = " ";

                _detSession = detSession;
                _recSession = recSession;
                _vocabulary = vocab;
            }
            catch
            {
                recSession?.Dispose();
                detSession.Dispose();
                throw;
            }
        }
    }

    private static string[] LoadCharacterDictionary(InferenceSession recSession, string dictPath)
    {
        try
        {
            var customMeta = recSession.ModelMetadata?.CustomMetadataMap;
            if (customMeta is not null &&
                (customMeta.TryGetValue("character", out string? embedded) ||
                 customMeta.TryGetValue("character_dict", out embedded)) &&
                !string.IsNullOrEmpty(embedded))
            {
                return embedded.Split(["\r\n", "\n"], StringSplitOptions.None);
            }
        }
        catch
        {
        }

        if (!File.Exists(dictPath))
        {
            throw new CaptureException(
                CaptureFailureKind.OcrUnavailable,
                $"PP-OCRv5 character dictionary not found at '{dictPath}'.");
        }

        return File.ReadAllLines(dictPath, Encoding.UTF8);
    }

    private static List<PixelRect> RunDetector(
        CapturedBitmap bitmap, InferenceSession detSession, CancellationToken ct, bool hover, out bool cropped)
    {
        const int tilingTriggerSide = 2200;
        const int tileMaxSide = 1600;
        const int tileOverlap = 128;

        int maxSide = Math.Max(bitmap.PixelWidth, bitmap.PixelHeight);
        // WHY: HiDPI 200% 4K captures already render glyphs at 2x physical height; single-pass detection keeps full recall while avoiding 6x tile latency.
        double logicalMaxSide = maxSide / Math.Max(1.0, bitmap.DpiScale);
        if (maxSide <= tilingTriggerSide || logicalMaxSide <= 1950.0)
        {
            return RunDetectorSingle(bitmap, new PixelRect(0, 0, bitmap.PixelWidth, bitmap.PixelHeight),
                detSession, tileMaxSide, hover, out cropped);
        }

        // WHY: 4K and ultra-wide screenshots lose small UI fonts when scaled to a single 1600px frame; overlapping tiles preserve full glyph stroke detail.
        cropped = false;
        int cols = Math.Max(1, (int)Math.Ceiling((double)(bitmap.PixelWidth - tileOverlap) / (tileMaxSide - tileOverlap)));
        int rows = Math.Max(1, (int)Math.Ceiling((double)(bitmap.PixelHeight - tileOverlap) / (tileMaxSide - tileOverlap)));
        var tileResults = new List<(PixelRect Tile, IReadOnlyList<PixelRect> Boxes)>(rows * cols);

        for (int r = 0; r < rows; r++)
        {
            int y0 = r == 0 ? 0 : Math.Min(bitmap.PixelHeight - 1, r * (tileMaxSide - tileOverlap));
            int y1 = r == rows - 1 ? bitmap.PixelHeight : Math.Min(bitmap.PixelHeight, y0 + tileMaxSide);
            for (int c = 0; c < cols; c++)
            {
                ct.ThrowIfCancellationRequested();
                int x0 = c == 0 ? 0 : Math.Min(bitmap.PixelWidth - 1, c * (tileMaxSide - tileOverlap));
                int x1 = c == cols - 1 ? bitmap.PixelWidth : Math.Min(bitmap.PixelWidth, x0 + tileMaxSide);
                var tile = new PixelRect(x0, y0, Math.Max(1, x1 - x0), Math.Max(1, y1 - y0));
                var tileBoxes = RunDetectorSingle(bitmap, tile, detSession, tileMaxSide, hover: false, out _);
                tileResults.Add((tile, tileBoxes));
            }
        }

        return MergeTileBoxes(tileResults, bitmap.PixelWidth, bitmap.PixelHeight);
    }

    // WHY: Merge collinear fragments spanning an interior tile seam before dropping clipped pieces so long lines crossing 128px overlaps are never lost.
    internal static List<PixelRect> MergeTileBoxes(
        IReadOnlyList<(PixelRect Tile, IReadOnlyList<PixelRect> Boxes)> tileResults,
        int imageWidth,
        int imageHeight)
    {
        var completeBoxes = new List<PixelRect>();
        var seamFragments = new List<PixelRect>();

        foreach (var (tile, boxes) in tileResults)
        {
            foreach (var tb in boxes)
            {
                bool clippedLeft = tile.Left > 0 && tb.Left <= tile.Left + 3;
                bool clippedRight = tile.Right < imageWidth && tb.Right >= tile.Right - 3;
                bool clippedTop = tile.Top > 0 && tb.Top <= tile.Top + 3;
                bool clippedBottom = tile.Bottom < imageHeight && tb.Bottom >= tile.Bottom - 3;
                if (clippedLeft || clippedRight || clippedTop || clippedBottom)
                {
                    seamFragments.Add(tb);
                }
                else
                {
                    completeBoxes.Add(tb);
                }
            }
        }

        var mergedSeam = MergeHorizontallyCollinearFragments(seamFragments);
        var surviving = new List<PixelRect>(completeBoxes.Count + mergedSeam.Count);
        surviving.AddRange(completeBoxes);

        foreach (var frag in mergedSeam)
        {
            var coveredByComplete = false;
            var fragArea = Math.Max(1L, (long)frag.Width * frag.Height);
            foreach (var comp in completeBoxes)
            {
                int ix0 = Math.Max(comp.Left, frag.Left);
                int iy0 = Math.Max(comp.Top, frag.Top);
                int ix1 = Math.Min(comp.Right, frag.Right);
                int iy1 = Math.Min(comp.Bottom, frag.Bottom);
                if (ix1 > ix0 && iy1 > iy0)
                {
                    long inter = (long)(ix1 - ix0) * (iy1 - iy0);
                    if (inter >= fragArea * 0.60)
                    {
                        coveredByComplete = true;
                        break;
                    }
                }
            }

            if (!coveredByComplete)
            {
                surviving.Add(frag);
            }
        }

        return DeduplicateTileBoxes(MergeHorizontallyCollinearFragments(surviving));
    }

    private static List<PixelRect> DeduplicateTileBoxes(List<PixelRect> boxes)
    {
        if (boxes.Count <= 1)
        {
            return boxes;
        }

        var ordered = boxes.OrderByDescending(b => (long)b.Width * b.Height).ToList();
        var kept = new List<PixelRect>(ordered.Count);
        foreach (var cand in ordered)
        {
            var duplicate = false;
            foreach (var existing in kept)
            {
                int ix0 = Math.Max(existing.Left, cand.Left);
                int iy0 = Math.Max(existing.Top, cand.Top);
                int ix1 = Math.Min(existing.Right, cand.Right);
                int iy1 = Math.Min(existing.Bottom, cand.Bottom);
                if (ix1 > ix0 && iy1 > iy0)
                {
                    long inter = (long)(ix1 - ix0) * (iy1 - iy0);
                    long minArea = Math.Min((long)existing.Width * existing.Height, (long)cand.Width * cand.Height);
                    if (inter > minArea * 0.55)
                    {
                        duplicate = true;
                        break;
                    }
                }
            }

            if (!duplicate)
            {
                kept.Add(cand);
            }
        }

        return kept;
    }

    // WHY: A single UI label can occupy a fraction of a hover crop. Skip
    // only uniform outer margins and keep the detector's original sampling grid.
    internal static PixelRect HoverDetectorArea(CapturedBitmap bitmap, int width, int height)
    {
        const int stride = 32;
        const int padding = 2 * stride;
        var pixels = MemoryMarshal.Cast<byte, uint>(bitmap.BgraPixels.AsSpan());
        int w = bitmap.PixelWidth, h = bitmap.PixelHeight;
        uint background = pixels[0];
        int left = w, top = h, right = 0, bottom = 0;
        for (int y = 0; y < h; y++)
        {
            var row = pixels.Slice(y * w, w);
            int first = row.IndexOfAnyExcept(background);
            if (first < 0) continue;
            left = Math.Min(left, first);
            right = Math.Max(right, row.LastIndexOfAnyExcept(background) + 1);
            top = Math.Min(top, y);
            bottom = y + 1;
        }
        if (bottom == 0) return PixelRect.Empty;

        // WHY: Keep full context for small type, dense blocks and clipped edges.
        var textHeight = (bottom - top) * (double)height / h;
        if (textHeight is < 24 or > 64 || Math.Min(left, w - right) * (double)width / w < stride ||
            Math.Min(top, h - bottom) * (double)height / h < stride)
            return new PixelRect(0, 0, width, height);

        static int SkippedMargin(int margin, int size, int scaled) =>
            Math.Max(0, ((int)((long)margin * scaled / size) - padding) / stride * stride);
        int x0 = SkippedMargin(left, w, width), y0 = SkippedMargin(top, h, height);
        int x1 = width - SkippedMargin(w - right, w, width), y1 = height - SkippedMargin(h - bottom, h, height);
        return new PixelRect(x0, y0, x1 - x0, y1 - y0);
    }

    private static List<PixelRect> RunDetectorSingle(
        CapturedBitmap bitmap,
        PixelRect roi,
        InferenceSession detSession,
        int maxSideLimit,
        bool hover,
        out bool cropped)
    {
        double scale = 1.0;
        int maxSide = Math.Max(roi.Width, roi.Height);
        int minSide = Math.Min(roi.Width, roi.Height);
        if (maxSide > maxSideLimit)
        {
            scale = (double)maxSideLimit / maxSide;
        }
        else if (minSide < 64)
        {
            // WHY: DBNet's stride of 32 erases detail in small hover crops at native size.
            scale = Math.Min(2.0, 96.0 / Math.Max(1, minSide));
        }
        else if (minSide < 800 && maxSide < maxSideLimit)
        {
            // WHY: Upscaling half-resolution or compressed desktop screenshots restores small 10-13px UI fonts above DBNet's stride threshold.
            scale = Math.Min((double)maxSideLimit / maxSide, Math.Min(2.0, 960.0 / Math.Max(1, minSide)));
        }

        int resizedW = Math.Max(32, (int)Math.Round(roi.Width * scale / 32.0) * 32);
        int resizedH = Math.Max(32, (int)Math.Round(roi.Height * scale / 32.0) * 32);
        double scaleX = (double)resizedW / roi.Width;
        double scaleY = (double)resizedH / roi.Height;

        var area = hover ? HoverDetectorArea(bitmap, resizedW, resizedH) : new PixelRect(0, 0, resizedW, resizedH);
        cropped = !area.IsEmpty && (area.Width != resizedW || area.Height != resizedH);
        if (area.IsEmpty) return [];
        resizedW = area.Width;
        resizedH = area.Height;

        int planeLen = resizedH * resizedW;
        int totalFloats = 3 * planeLen;
        float[] inputBuf = ArrayPool<float>.Shared.Rent(totalFloats);
        try
        {
            byte[] bgra = bitmap.BgraPixels;
            int srcW = bitmap.PixelWidth;
            int roiX = roi.X;
            int roiY = roi.Y;
            int roiMaxX = roi.Right - 1;
            int roiMaxY = roi.Bottom - 1;

            // WHY: PaddleOCR's detection model expects BGR channels with its training normalization.
            const float inv255 = 1.0f / 255.0f;
            const float invStd0 = 1.0f / 0.229f, invStd1 = 1.0f / 0.224f, invStd2 = 1.0f / 0.225f;
            const float mean0 = 0.485f, mean1 = 0.456f, mean2 = 0.406f;

            Parallel.For(0, resizedH, y =>
            {
                double srcYf = ((area.Y + y + 0.5) / scaleY) - 0.5;
                int y0 = Math.Clamp(roiY + (int)Math.Floor(srcYf), roiY, roiMaxY);
                int y1 = Math.Min(y0 + 1, roiMaxY);
                float wy = (float)Math.Clamp(srcYf - Math.Floor(srcYf), 0.0, 1.0);
                int rowOffset = y * resizedW;

                for (int x = 0; x < resizedW; x++)
                {
                    double srcXf = ((area.X + x + 0.5) / scaleX) - 0.5;
                    int x0 = Math.Clamp(roiX + (int)Math.Floor(srcXf), roiX, roiMaxX);
                    int x1 = Math.Min(x0 + 1, roiMaxX);
                    float wx = (float)Math.Clamp(srcXf - Math.Floor(srcXf), 0.0, 1.0);

                    SampleBilinearBgr(bgra, srcW, x0, y0, x1, y1, wx, wy, out float b, out float g, out float r);
                    int idx = rowOffset + x;
                    inputBuf[idx] = ((b * inv255) - mean0) * invStd0;
                    inputBuf[planeLen + idx] = ((g * inv255) - mean1) * invStd1;
                    inputBuf[planeLen * 2 + idx] = ((r * inv255) - mean2) * invStd2;
                }
            });

            using var runOptions = new RunOptions();
            using var inputOrt = OrtValue.CreateTensorValueFromMemory(
                OrtMemoryInfo.DefaultInstance,
                inputBuf.AsMemory(0, totalFloats),
                [1, 3, resizedH, resizedW]);
            using var results = detSession.Run(runOptions, [detSession.InputNames[0]], [inputOrt], [detSession.OutputNames[0]]);
            ReadOnlySpan<float> probSpan = results[0].GetTensorDataAsSpan<float>();

            var localBoxes = ExtractConnectedTextBoxes(probSpan, resizedW, resizedH, roi.Width, roi.Height, scaleX, scaleY, area);
            if (roiX == 0 && roiY == 0)
            {
                return localBoxes;
            }

            var globalBoxes = new List<PixelRect>(localBoxes.Count);
            foreach (var b in localBoxes)
            {
                globalBoxes.Add(new PixelRect(b.X + roiX, b.Y + roiY, b.Width, b.Height));
            }

            return globalBoxes;
        }
        finally
        {
            ArrayPool<float>.Shared.Return(inputBuf);
        }
    }

    private static List<PixelRect> ExtractConnectedTextBoxes(
        ReadOnlySpan<float> probMap,
        int mapW,
        int mapH,
        int origW,
        int origH,
        double scaleX,
        double scaleY,
        PixelRect area)
    {
        const float binaryThreshold = 0.30f;
        const float minBoxMeanScore = 0.45f;
        // WHY: DBNet probability blobs already cover most glyph cores; calibrated 1.35 contour unclip prevents 2.5x vertical bloat that squashes CTC timesteps.
        const double unclipRatio = 1.35;

        int totalPixels = mapW * mapH;
        byte[] visited = ArrayPool<byte>.Shared.Rent(totalPixels);
        int[] bfsQueue = ArrayPool<int>.Shared.Rent(Math.Min(totalPixels, 65536));
        var boxes = new List<PixelRect>();
        int vecWidth = Vector<float>.Count;
        var threshVec = new Vector<float>(binaryThreshold);
        ref float probBase = ref MemoryMarshal.GetReference(probMap);

        try
        {
            visited.AsSpan(0, totalPixels).Clear();

            for (int y = 0; y < mapH; y++)
            {
                int rowBase = y * mapW;
                int x = 0;

                while (x < mapW)
                {
                    // WHY: Over 90% of a desktop screenshot is non-text background; SIMD chunk skipping avoids per-pixel branching.
                    if (Vector.IsHardwareAccelerated)
                    {
                        while (x <= mapW - vecWidth)
                        {
                            var v = Vector.LoadUnsafe(ref probBase, (nuint)(rowBase + x));
                            if (Vector.GreaterThanAny(v, threshVec))
                            {
                                break;
                            }

                            x += vecWidth;
                        }
                    }

                    if (x >= mapW)
                    {
                        break;
                    }

                    int flat = rowBase + x;
                    x++;
                    if (visited[flat] != 0 || probMap[flat] <= binaryThreshold)
                    {
                        continue;
                    }

                    int seedX = flat - rowBase;
                    int minX = seedX, maxX = seedX, minY = y, maxY = y;
                    int pixelArea = 0;
                    int perimeterEdges = 0;
                    double probSum = 0.0;

                    int head = 0;
                    int tail = 0;
                    visited[flat] = 1;
                    bfsQueue[tail++] = flat;

                    while (head < tail)
                    {
                        int curFlat = bfsQueue[head++];
                        int cy = curFlat / mapW;
                        int cx = curFlat - (cy * mapW);
                        pixelArea++;
                        probSum += probMap[curFlat];

                        if (cx < minX) minX = cx;
                        if (cx > maxX) maxX = cx;
                        if (cy < minY) minY = cy;
                        if (cy > maxY) maxY = cy;

                        // WHY: Cardinal flood fill keeps adjacent dense UI lines separate while accurately counting contour perimeter edges.
                        if (tail + 4 > bfsQueue.Length)
                        {
                            int[] grown = ArrayPool<int>.Shared.Rent(Math.Min(totalPixels, bfsQueue.Length * 2));
                            Array.Copy(bfsQueue, head, grown, 0, tail - head);
                            tail -= head;
                            head = 0;
                            ArrayPool<int>.Shared.Return(bfsQueue);
                            bfsQueue = grown;
                        }

                        if (cx == 0 || probMap[curFlat - 1] <= binaryThreshold)
                        {
                            perimeterEdges++;
                        }
                        else if (visited[curFlat - 1] == 0)
                        {
                            visited[curFlat - 1] = 1;
                            bfsQueue[tail++] = curFlat - 1;
                        }

                        if (cx + 1 >= mapW || probMap[curFlat + 1] <= binaryThreshold)
                        {
                            perimeterEdges++;
                        }
                        else if (visited[curFlat + 1] == 0)
                        {
                            visited[curFlat + 1] = 1;
                            bfsQueue[tail++] = curFlat + 1;
                        }

                        if (cy == 0 || probMap[curFlat - mapW] <= binaryThreshold)
                        {
                            perimeterEdges++;
                        }
                        else if (visited[curFlat - mapW] == 0)
                        {
                            visited[curFlat - mapW] = 1;
                            bfsQueue[tail++] = curFlat - mapW;
                        }

                        if (cy + 1 >= mapH || probMap[curFlat + mapW] <= binaryThreshold)
                        {
                            perimeterEdges++;
                        }
                        else if (visited[curFlat + mapW] == 0)
                        {
                            visited[curFlat + mapW] = 1;
                            bfsQueue[tail++] = curFlat + mapW;
                        }
                    }

                    int boxW = maxX - minX + 1;
                    int boxH = maxY - minY + 1;
                    if (pixelArea < 6 || boxW < 2 || boxH < 2)
                    {
                        continue;
                    }

                    double meanScore = probSum / pixelArea;
                    if (meanScore < minBoxMeanScore)
                    {
                        continue;
                    }

                    double maskUnclip = (pixelArea * unclipRatio) / Math.Max(1.0, perimeterEdges);
                    double padY = Math.Clamp(maskUnclip * 0.80, 1.5, Math.Max(2.5, boxH * 0.48));
                    double padX = Math.Clamp(maskUnclip * 1.10, 2.0, Math.Max(4.0, boxH * 0.85));

                    int ox0 = Math.Clamp((int)Math.Floor((area.X + minX - padX) / scaleX), 0, origW - 1);
                    int oy0 = Math.Clamp((int)Math.Floor((area.Y + minY - padY) / scaleY), 0, origH - 1);
                    int ox1 = Math.Clamp((int)Math.Ceiling((area.X + maxX + 1 + padX) / scaleX), ox0 + 1, origW);
                    int oy1 = Math.Clamp((int)Math.Ceiling((area.Y + maxY + 1 + padY) / scaleY), oy0 + 1, origH);

                    boxes.Add(new PixelRect(ox0, oy0, ox1 - ox0, oy1 - oy0));
                }
            }
        }
        finally
        {
            ArrayPool<byte>.Shared.Return(visited);
            ArrayPool<int>.Shared.Return(bfsQueue);
        }

        return MergeHorizontallyCollinearFragments(boxes);
    }

    internal static List<PixelRect> MergeHorizontallyCollinearFragments(List<PixelRect> rawBoxes)
    {
        if (rawBoxes.Count <= 1)
        {
            return rawBoxes;
        }

        var sorted = rawBoxes
            .OrderBy(b => b.Y)
            .ThenBy(b => b.X)
            .ToList();

        var merged = new List<PixelRect>(sorted.Count);
        foreach (PixelRect box in sorted)
        {
            int bestIdx = -1;
            int bestGap = int.MaxValue;

            for (int i = 0; i < merged.Count; i++)
            {
                PixelRect cur = merged[i];
                int overlapY = Math.Min(cur.Bottom, box.Bottom) - Math.Max(cur.Top, box.Top);
                int minH = Math.Min(cur.Height, box.Height);
                int maxH = Math.Max(cur.Height, box.Height);

                if (overlapY >= minH * 0.65 && maxH <= minH * 1.45)
                {
                    int gapX = box.Left >= cur.Right
                        ? box.Left - cur.Right
                        : (cur.Left >= box.Right ? cur.Left - box.Right : 0);

                    // WHY: Merge normal intra-line word spaces (up to ~0.85x line height) without crossing wider icon gutters or column gaps.
                    if (gapX < Math.Max(5, (int)(minH * 0.85)) && gapX < bestGap)
                    {
                        bestGap = gapX;
                        bestIdx = i;
                    }
                }
            }

            if (bestIdx >= 0)
            {
                merged[bestIdx] = merged[bestIdx].Union(box);
            }
            else
            {
                merged.Add(box);
            }
        }

        return merged;
    }

    private static (string Text, List<(int CharStart, int CharLength, ScreenRect Box)> CharBoxes, float AvgConfidence) RunRecognizerDirect(
        CapturedBitmap fullBitmap,
        PixelRect cropInImage,
        InferenceSession recSession,
        string[] vocabulary)
    {
        const int targetH = 48;
        int cropW = Math.Max(1, cropInImage.Width);
        int cropH = Math.Max(1, cropInImage.Height);
        int resizedW = Math.Clamp(
            (int)Math.Ceiling((double)cropW * targetH / cropH),
            16,
            2560);
        int paddedW = Math.Max(48, ((resizedW + 31) / 32) * 32);

        int planeLen = targetH * paddedW;
        int totalFloats = 3 * planeLen;
        float[] inputBuf = ArrayPool<float>.Shared.Rent(totalFloats);
        try
        {
            inputBuf.AsSpan(0, totalFloats).Clear();
            ReadOnlySpan<byte> bgra = fullBitmap.BgraPixels;
            int imgW = fullBitmap.PixelWidth;
            int imgH = fullBitmap.PixelHeight;
            int maxX = Math.Min(imgW - 1, cropInImage.Right - 1);
            int maxY = Math.Min(imgH - 1, cropInImage.Bottom - 1);
            double scaleX = (double)resizedW / cropW;
            double scaleY = (double)targetH / cropH;

            const float scaleNorm = 2.0f / 255.0f;
            Span<float> c0 = inputBuf.AsSpan(0, planeLen);
            Span<float> c1 = inputBuf.AsSpan(planeLen, planeLen);
            Span<float> c2 = inputBuf.AsSpan(planeLen * 2, planeLen);

            // WHY: The recognition model expects BGR channels normalized to [-1, 1]; sampling directly from the full bitmap skips per-line crop allocations.
            for (int y = 0; y < targetH; y++)
            {
                double srcYf = ((y + 0.5) / scaleY) - 0.5;
                int y0 = Math.Clamp(cropInImage.Y + (int)Math.Floor(srcYf), cropInImage.Y, maxY);
                int y1 = Math.Min(y0 + 1, maxY);
                float wy = (float)Math.Clamp(srcYf - Math.Floor(srcYf), 0.0, 1.0);
                int rowOffset = y * paddedW;

                for (int x = 0; x < resizedW; x++)
                {
                    double srcXf = ((x + 0.5) / scaleX) - 0.5;
                    int x0 = Math.Clamp(cropInImage.X + (int)Math.Floor(srcXf), cropInImage.X, maxX);
                    int x1 = Math.Min(x0 + 1, maxX);
                    float wx = (float)Math.Clamp(srcXf - Math.Floor(srcXf), 0.0, 1.0);

                    SampleBilinearBgr(bgra, imgW, x0, y0, x1, y1, wx, wy, out float b, out float g, out float r);
                    int idx = rowOffset + x;
                    c0[idx] = (b * scaleNorm) - 1.0f;
                    c1[idx] = (g * scaleNorm) - 1.0f;
                    c2[idx] = (r * scaleNorm) - 1.0f;
                }
            }

            using var runOptions = new RunOptions();
            using var inputOrt = OrtValue.CreateTensorValueFromMemory(
                OrtMemoryInfo.DefaultInstance,
                inputBuf.AsMemory(0, totalFloats),
                [1, 3, targetH, paddedW]);
            using var results = recSession.Run(runOptions, [recSession.InputNames[0]], [inputOrt], [recSession.OutputNames[0]]);
            var logitsOrt = results[0];
            var dims = logitsOrt.GetTensorTypeAndShape().Shape;
            if (dims.Length != 3)
            {
                return (string.Empty, [], 0f);
            }

            int timeSteps = (int)dims[1];
            int numClasses = (int)dims[2];
            ReadOnlySpan<float> logitsSpan = logitsOrt.GetTensorDataAsSpan<float>();
            double pixelsPerStep = paddedW / Math.Max(1.0, timeSteps);

            var sb = new StringBuilder();
            var charBoxes = new List<(int CharStart, int CharLength, ScreenRect Box)>();
            int prevClass = 0;
            double confSum = 0.0;
            int confCount = 0;

            for (int t = 0; t < timeSteps; t++)
            {
                ReadOnlySpan<float> stepSpan = logitsSpan.Slice(t * numClasses, numClasses);
                int bestClass = ArgMaxSimd(stepSpan, out float bestScore);

                if (bestClass > 0 && bestClass != prevClass)
                {
                    string token = bestClass < vocabulary.Length
                        ? vocabulary[bestClass]
                        : (bestClass == numClasses - 1 ? " " : string.Empty);

                    if (token == "\u3000")
                    {
                        token = " ";
                    }

                    if (!string.IsNullOrEmpty(token))
                    {
                        int charStart = sb.Length;
                        sb.Append(token);

                        confSum += Math.Clamp(bestScore, 0f, 1f);
                        confCount++;

                        double centerResizedX = (t + 0.5) * pixelsPerStep;
                        if (centerResizedX <= resizedW + pixelsPerStep)
                        {
                            double halfWidthResized = Math.Max(pixelsPerStep * 0.85, targetH * 0.18);
                            double x0Img = cropInImage.X + Math.Clamp((centerResizedX - halfWidthResized) / scaleX, 0.0, cropW);
                            double x1Img = cropInImage.X + Math.Clamp((centerResizedX + halfWidthResized) / scaleX, 0.0, cropW);
                            var cBox = new ScreenRect(
                                x0Img,
                                cropInImage.Y,
                                Math.Max(1.0, x1Img - x0Img),
                                cropH);
                            charBoxes.Add((charStart, token.Length, cBox));
                        }
                    }
                }

                prevClass = bestClass;
            }

            string rawText = sb.ToString();
            string trimmed = rawText.Trim();
            if (string.IsNullOrEmpty(trimmed))
            {
                return (string.Empty, [], 0f);
            }

            int leadTrim = rawText.IndexOf(trimmed, StringComparison.Ordinal);
            if (leadTrim > 0 || trimmed.Length < rawText.Length)
            {
                var adjusted = new List<(int, int, ScreenRect)>(charBoxes.Count);
                foreach (var (cs, cl, bx) in charBoxes)
                {
                    int ns = cs - leadTrim;
                    if (ns >= 0 && ns + cl <= trimmed.Length)
                    {
                        adjusted.Add((ns, cl, bx));
                    }
                }

                charBoxes = adjusted;
            }

            float avgConf = confCount > 0 ? (float)(confSum / confCount) : 0f;
            return (trimmed, charBoxes, avgConf);
        }
        finally
        {
            ArrayPool<float>.Shared.Return(inputBuf);
        }
    }

    internal static int ArgMaxSimd(ReadOnlySpan<float> values, out float bestVal)
    {
        if (values.IsEmpty)
        {
            bestVal = float.NegativeInfinity;
            return 0;
        }

        int n = values.Length;
        int vecWidth = Vector<float>.Count;
        float maxVal = float.NegativeInfinity;
        int i = 0;
        ref float baseRef = ref MemoryMarshal.GetReference(values);

        if (Vector.IsHardwareAccelerated && n >= vecWidth)
        {
            var maxVec = new Vector<float>(float.NegativeInfinity);
            for (; i <= n - vecWidth; i += vecWidth)
            {
                var v = Vector.LoadUnsafe(ref baseRef, (nuint)i);
                var gt = Vector.GreaterThan(v, maxVec);
                maxVec = Vector.ConditionalSelect(gt, v, maxVec);
            }

            for (int lane = 0; lane < vecWidth; lane++)
            {
                if (maxVec[lane] > maxVal)
                {
                    maxVal = maxVec[lane];
                }
            }
        }

        for (; i < n; i++)
        {
            if (values[i] > maxVal)
            {
                maxVal = values[i];
            }
        }

        bestVal = maxVal;
        if (float.IsNegativeInfinity(maxVal))
        {
            return 0;
        }

        int found = values.IndexOf(maxVal);
        return found >= 0 ? found : 0;
    }

    internal static string RefineSpacing(CapturedBitmap bitmap, string text,
        List<(int CharStart, int CharLength, ScreenRect Box)> boxes)
    {
        // WHY: Narrow adjacent strokes can decode as a space. Only join
        // lowercase fragments if both token positions and pixels agree.
        int removed = 0;
        StringBuilder? result = null;
        for (int i = 0; i < boxes.Count; i++)
        {
            var (start, length, box) = boxes[i];
            if (i > 0 && i + 1 < boxes.Count && start >= 2 && start + 2 < text.Length &&
                text[start] == ' ' && length == 1 &&
                char.IsAsciiLetterLower(text[start - 2]) && char.IsAsciiLetterLower(text[start - 1]) &&
                char.IsAsciiLetterLower(text[start + 1]) && char.IsAsciiLetterLower(text[start + 2]) &&
                boxes[i - 1].CharStart == start - 1 && boxes[i + 1].CharStart == start + 1 &&
                IsTightGap(bitmap, boxes[i - 1].Box, boxes[i + 1].Box))
            {
                result ??= new StringBuilder(text);
                result.Remove(start - removed, 1);
                removed++;
            }
            else if (removed > 0)
            {
                boxes[i - removed] = (start - removed, length, box);
            }
        }
        if (removed > 0) boxes.RemoveRange(boxes.Count - removed, removed);
        return result?.ToString() ?? text;
    }

    private static bool IsTightGap(CapturedBitmap bitmap, ScreenRect left, ScreenRect right)
    {
        if (right.MidX - left.MidX > left.Height * 0.39) return false;
        var pixels = bitmap.BgraPixels;
        int width = bitmap.PixelWidth;
        int top = Math.Max(0, (int)left.MinY), bottom = Math.Min(bitmap.PixelHeight, (int)left.MaxY);
        var bg = VisualLayoutAnalyzer.SampleBorderBackground(pixels, width, bitmap.PixelHeight, left.Union(right));
        int blank = 0;
        for (int x = Math.Max(0, (int)left.MidX); x < Math.Min(width, right.MidX); x++)
        {
            int y = top;
            for (; y < bottom; y++)
            {
                int p = (y * width + x) * 4;
                if (Math.Abs(pixels[p] - bg.B) + Math.Abs(pixels[p + 1] - bg.G) + Math.Abs(pixels[p + 2] - bg.R) > 55)
                    break;
            }
            blank = y == bottom ? blank + 1 : 0;
            if (blank >= left.Height * 0.16) return false;
        }
        return true;
    }

    private static IReadOnlyList<RecognizedSegment> BuildSegmentsFromCtcTimesteps(
        string text,
        List<(int CharStart, int CharLength, ScreenRect Box)> charBoxes,
        ScreenRect lineRect)
    {
        if (charBoxes.Count == 0)
        {
            return OcrGeometry.BuildProportionalSegments(text, lineRect);
        }

        // WHY: Word boxes must cover the same character spans that the selection code tokenizes.
        var templateSegments = OcrGeometry.BuildProportionalSegments(text, lineRect);
        var mapped = new List<RecognizedSegment>(templateSegments.Count);

        foreach (var seg in templateSegments)
        {
            ScreenRect unionBox = ScreenRect.Zero;
            bool hasAny = false;
            foreach (var (cs, cl, bx) in charBoxes)
            {
                int ce = cs + cl;
                if (ce > seg.Start && cs < seg.End)
                {
                    unionBox = hasAny ? unionBox.Union(bx) : bx;
                    hasAny = true;
                }
            }

            mapped.Add(new RecognizedSegment(seg.Start, seg.Length, hasAny ? unionBox : seg.Box));
        }

        return mapped;
    }

    private static void SampleBilinearBgr(
        ReadOnlySpan<byte> bgra,
        int srcW,
        int x0,
        int y0,
        int x1,
        int y1,
        float wx,
        float wy,
        out float b,
        out float g,
        out float r)
    {
        int i00 = (y0 * srcW + x0) * 4;
        int i10 = (y0 * srcW + x1) * 4;
        int i01 = (y1 * srcW + x0) * 4;
        int i11 = (y1 * srcW + x1) * 4;

        float w00 = (1f - wx) * (1f - wy);
        float w10 = wx * (1f - wy);
        float w01 = (1f - wx) * wy;
        float w11 = wx * wy;

        b = bgra[i00] * w00 + bgra[i10] * w10 + bgra[i01] * w01 + bgra[i11] * w11;
        g = bgra[i00 + 1] * w00 + bgra[i10 + 1] * w10 + bgra[i01 + 1] * w01 + bgra[i11 + 1] * w11;
        r = bgra[i00 + 2] * w00 + bgra[i10 + 2] * w10 + bgra[i01 + 2] * w01 + bgra[i11 + 2] * w11;
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        lock (_sessionLock)
        {
            _detSession?.Dispose();
            _recSession?.Dispose();
            _detSession = null;
            _recSession = null;
        }
    }
}

public static class WindowsMediaOcrAdapter
{
    private static readonly Guid IidIOcrEngineStatics = new("5BFFA85A-3384-3540-9940-699120D428A8");
    private static readonly Guid IidIOcrEngine = new("5A14BC41-5B76-3140-B680-8825562683AC");
    private static readonly Guid IidIOcrResult = new("9BD235B2-175B-3D6A-92E2-388C206E2F63");
    private static readonly Guid IidIOcrLine = new("0043A16F-E31F-3A24-899C-D444BD088124");
    private static readonly Guid IidIOcrWord = new("3C2A477A-5CD9-3525-BA2A-23D1E0A68A1D");
    private static readonly Guid IidISoftwareBitmapStatics = new("DF0385DB-672F-4A9D-806E-C2442F343E86");
    private static readonly Guid IidIBufferFactory = new("71AF914D-C10F-484B-BC50-14BC623B3A27");
    private static readonly Guid IidIBuffer = new("905A0FE0-BC53-11DF-8C49-001E4FC686DA");
    private static readonly Guid IidIBufferByteAccess = new("905A0FEF-BC53-11DF-8C49-001E4FC686DA");
    private static readonly Guid IidILanguageFactory = new("9B0252AC-0C27-44F8-B792-9793FB66C63E");
    private static readonly Guid IidIAsyncInfo = new("00000036-0000-0000-C000-000000000046");

    private const int BitmapPixelFormatBgra8 = 87;

    [StructLayout(LayoutKind.Sequential)]
    private struct WinRtRectF
    {
        public float X;
        public float Y;
        public float Width;
        public float Height;
    }

    public static bool IsAvailable() => IsAvailable(null);

    internal static bool IsAvailable(string? requiredLanguageTag)
    {
        if (!OperatingSystem.IsWindowsVersionAtLeast(10, 0, 17763))
        {
            return false;
        }

        // WHY: Background probe threads may not have initialized WinRT yet; balance every successful init on the same thread.
        int initHr = NativeMethods.RoInitialize(1 /* RO_INIT_MULTITHREADED */);
        try
        {
            nint engine = TryCreateEngine(requiredLanguageTag, allowFallback: requiredLanguageTag is null);
            if (engine == 0)
            {
                return false;
            }

            Marshal.Release(engine);
            return true;
        }
        finally
        {
            if (initHr >= 0)
            {
                NativeMethods.RoUninitialize();
            }
        }
    }

    public static Task<IReadOnlyList<RecognizedLine>> RecognizeAsync(
        CapturedBitmap bitmap,
        string? preferredLanguageTag = null,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(bitmap);
        ct.ThrowIfCancellationRequested();

        // WHY: Keep WinRT initialization, COM lifetime, and RoUninitialize balanced on one worker thread.
        return Task.Run<IReadOnlyList<RecognizedLine>>(() =>
        {
            ct.ThrowIfCancellationRequested();
            int initHr = NativeMethods.RoInitialize(1 /* RO_INIT_MULTITHREADED */);
            nint engine = 0;
            nint softwareBitmap = 0;
            nint asyncOp = 0;
            nint ocrResult = 0;

            try
            {
                engine = TryCreateEngine(preferredLanguageTag, allowFallback: preferredLanguageTag is null);
                if (engine == 0)
                {
                    throw new CaptureException(
                        CaptureFailureKind.OcrUnavailable,
                        "Windows.Media.Ocr has no installed local OCR language pack.");
                }

                softwareBitmap = CreateSoftwareBitmapBgra8(bitmap);
                if (softwareBitmap == 0)
                {
                    throw new CaptureException(
                        CaptureFailureKind.OcrUnavailable,
                        "Failed to create WinRT SoftwareBitmap for OCR.");
                }

                asyncOp = StartRecognizeAsync(engine, softwareBitmap);
                if (asyncOp == 0)
                {
                    return [];
                }

                WaitForWinRtAsyncOperation(asyncOp, ct);
                ocrResult = GetAsyncOperationResult(asyncOp);
                if (ocrResult == 0)
                {
                    return [];
                }

                return ExtractLinesFromOcrResult(ocrResult);
            }
            finally
            {
                if (ocrResult != 0) Marshal.Release(ocrResult);
                if (asyncOp != 0) Marshal.Release(asyncOp);
                if (softwareBitmap != 0) Marshal.Release(softwareBitmap);
                if (engine != 0) Marshal.Release(engine);
                if (initHr >= 0) NativeMethods.RoUninitialize();
            }
        }, ct);
    }

    private static unsafe nint TryCreateEngine(string? preferredLanguageTag, bool allowFallback = true)
    {
        if (!TryGetFactory("Windows.Media.Ocr.OcrEngine", IidIOcrEngineStatics, out nint statics))
        {
            return 0;
        }

        try
        {
            nint* vtable = *(nint**)statics;

            if (!string.IsNullOrWhiteSpace(preferredLanguageTag))
            {
                nint langObj = TryCreateWinRtLanguage(preferredLanguageTag);
                if (langObj != 0)
                {
                    try
                    {
                        // WHY: IOcrEngineStatics slot 9 takes an ILanguage and returns an IOcrEngine.
                        var tryFromLang = (delegate* unmanaged[Stdcall]<nint, nint, nint*, int>)vtable[9];
                        nint langEngine = 0;
                        if (tryFromLang(statics, langObj, &langEngine) >= 0 && langEngine != 0)
                        {
                            return QueryOrKeep(langEngine, IidIOcrEngine);
                        }
                    }
                    finally
                    {
                        Marshal.Release(langObj);
                    }
                }
            }

            // WHY: A working profile engine cannot prove that a particular language is installed.
            if (!allowFallback) return 0;

            // WHY: IOcrEngineStatics slot 10 selects a profile language without an ILanguage argument.
            var tryUserProfile = (delegate* unmanaged[Stdcall]<nint, nint*, int>)vtable[10];
            nint engine = 0;
            if (tryUserProfile(statics, &engine) >= 0 && engine != 0)
            {
                return QueryOrKeep(engine, IidIOcrEngine);
            }

            // WHY: The user's display language may lack an installed OCR pack.
            foreach (string fallbackTag in new[] { "en-US", "zh-Hans-CN", "zh-CN" })
            {
                nint langObj = TryCreateWinRtLanguage(fallbackTag);
                if (langObj == 0) continue;
                try
                {
                    var tryFromLang = (delegate* unmanaged[Stdcall]<nint, nint, nint*, int>)vtable[9];
                    nint langEngine = 0;
                    if (tryFromLang(statics, langObj, &langEngine) >= 0 && langEngine != 0)
                    {
                        return QueryOrKeep(langEngine, IidIOcrEngine);
                    }
                }
                finally
                {
                    Marshal.Release(langObj);
                }
            }

            return 0;
        }
        finally
        {
            Marshal.Release(statics);
        }
    }

    private static unsafe nint TryCreateWinRtLanguage(string tag)
    {
        if (!TryGetFactory("Windows.Globalization.Language", IidILanguageFactory, out nint factory))
        {
            return 0;
        }

        nint hTag = 0;
        try
        {
            if (NativeMethods.WindowsCreateString(tag, (uint)tag.Length, out hTag) < 0 || hTag == 0)
            {
                return 0;
            }

            nint* vtable = *(nint**)factory;
            var createLang = (delegate* unmanaged[Stdcall]<nint, nint, nint*, int>)vtable[6];
            nint lang = 0;
            return createLang(factory, hTag, &lang) >= 0 ? lang : 0;
        }
        finally
        {
            if (hTag != 0) _ = NativeMethods.WindowsDeleteString(hTag);
            Marshal.Release(factory);
        }
    }

    private static unsafe nint CreateSoftwareBitmapBgra8(CapturedBitmap bitmap)
    {
        if (!TryGetFactory("Windows.Storage.Streams.Buffer", IidIBufferFactory, out nint bufFactory))
        {
            return 0;
        }

        nint winRtBuffer = 0;
        nint iBuffer = 0;
        nint byteAccess = 0;
        nint sbStatics = 0;

        try
        {
            uint capacity = (uint)bitmap.BgraPixels.Length;
            nint* bufFactoryVt = *(nint**)bufFactory;
            var createBuf = (delegate* unmanaged[Stdcall]<nint, uint, nint*, int>)bufFactoryVt[6];
            if (createBuf(bufFactory, capacity, &winRtBuffer) < 0 || winRtBuffer == 0)
            {
                return 0;
            }

            Guid iidBuf = IidIBuffer;
            if (Marshal.QueryInterface(winRtBuffer, in iidBuf, out iBuffer) < 0 || iBuffer == 0)
            {
                return 0;
            }

            // WHY: IBuffer.Length uses slot 8 and expects the number of initialized bytes.
            nint* iBufVt = *(nint**)iBuffer;
            var putLength = (delegate* unmanaged[Stdcall]<nint, uint, int>)iBufVt[8];
            if (putLength(iBuffer, capacity) < 0)
            {
                return 0;
            }

            // WHY: IBufferByteAccess extends IUnknown directly (slot 3 = Buffer(out byte*))
            Guid iidByteAccess = IidIBufferByteAccess;
            if (Marshal.QueryInterface(winRtBuffer, in iidByteAccess, out byteAccess) < 0 || byteAccess == 0)
            {
                return 0;
            }

            nint* byteAccessVt = *(nint**)byteAccess;
            var getRawPtr = (delegate* unmanaged[Stdcall]<nint, byte**, int>)byteAccessVt[3];
            byte* rawPtr = null;
            if (getRawPtr(byteAccess, &rawPtr) < 0 || rawPtr == null)
            {
                return 0;
            }

            Marshal.Copy(bitmap.BgraPixels, 0, (nint)rawPtr, bitmap.BgraPixels.Length);

            if (!TryGetFactory("Windows.Graphics.Imaging.SoftwareBitmap", IidISoftwareBitmapStatics, out sbStatics))
            {
                return 0;
            }

            // WHY: ISoftwareBitmapStatics slot 9 copies the buffer using the supplied format and dimensions.
            nint* sbVt = *(nint**)sbStatics;
            var createFromBuf = (delegate* unmanaged[Stdcall]<nint, nint, int, int, int, nint*, int>)sbVt[9];
            nint softwareBitmap = 0;
            int hr = createFromBuf(sbStatics, iBuffer, BitmapPixelFormatBgra8, bitmap.PixelWidth, bitmap.PixelHeight, &softwareBitmap);
            return hr >= 0 ? softwareBitmap : 0;
        }
        finally
        {
            if (sbStatics != 0) Marshal.Release(sbStatics);
            if (byteAccess != 0) Marshal.Release(byteAccess);
            if (iBuffer != 0) Marshal.Release(iBuffer);
            if (winRtBuffer != 0) Marshal.Release(winRtBuffer);
            Marshal.Release(bufFactory);
        }
    }

    private static unsafe nint StartRecognizeAsync(nint ocrEngine, nint softwareBitmap)
    {
        nint* vt = *(nint**)ocrEngine;
        var recognizeFn = (delegate* unmanaged[Stdcall]<nint, nint, nint*, int>)vt[6];
        nint asyncOp = 0;
        return recognizeFn(ocrEngine, softwareBitmap, &asyncOp) >= 0 ? asyncOp : 0;
    }

    private static void WaitForWinRtAsyncOperation(nint asyncOp, CancellationToken ct)
    {
        Guid iidAsyncInfo = IidIAsyncInfo;
        if (Marshal.QueryInterface(asyncOp, in iidAsyncInfo, out nint asyncInfo) < 0 || asyncInfo == 0)
        {
            throw new CaptureException(CaptureFailureKind.OcrUnavailable, "Unable to query WinRT IAsyncInfo.");
        }

        try
        {
            while (true)
            {
                if (ct.IsCancellationRequested)
                {
                    CancelWinRtAsyncInfo(asyncInfo);
                    ct.ThrowIfCancellationRequested();
                }

                int status = ReadWinRtAsyncStatus(asyncInfo);
                if (status == 1 /* Completed */)
                {
                    return;
                }

                if (status == 2 /* Canceled */)
                {
                    throw new OperationCanceledException(ct);
                }

                if (status == 3 /* Error */)
                {
                    throw new CaptureException(CaptureFailureKind.OcrUnavailable, "Windows.Media.Ocr async operation failed.");
                }

                // WHY: Poll synchronously on the owning MTA thread so cancellation always calls IAsyncInfo.Cancel and Release never hops threads.
                if (ct.WaitHandle.WaitOne(5))
                {
                    CancelWinRtAsyncInfo(asyncInfo);
                    ct.ThrowIfCancellationRequested();
                }
            }
        }
        finally
        {
            Marshal.Release(asyncInfo);
        }
    }

    private static unsafe int ReadWinRtAsyncStatus(nint asyncInfo)
    {
        // WHY: IAsyncInfo: [6] get_Id, [7] get_Status, [8] get_ErrorCode, [9] Cancel, [10] Close
        nint* vt = *(nint**)asyncInfo;
        var getStatus = (delegate* unmanaged[Stdcall]<nint, int*, int>)vt[7];
        int status = 0;
        _ = getStatus(asyncInfo, &status);
        return status;
    }

    private static unsafe void CancelWinRtAsyncInfo(nint asyncInfo)
    {
        nint* vt = *(nint**)asyncInfo;
        var cancel = (delegate* unmanaged[Stdcall]<nint, int>)vt[9];
        _ = cancel(asyncInfo);
    }

    private static unsafe nint GetAsyncOperationResult(nint asyncOp)
    {
        // WHY: IAsyncOperation<T>: [6] put_Completed, [7] get_Completed, [8] GetResults
        nint* vt = *(nint**)asyncOp;
        var getResults = (delegate* unmanaged[Stdcall]<nint, nint*, int>)vt[8];
        nint rawResult = 0;
        if (getResults(asyncOp, &rawResult) < 0 || rawResult == 0)
        {
            return 0;
        }

        return QueryOrKeep(rawResult, IidIOcrResult);
    }

    private static unsafe IReadOnlyList<RecognizedLine> ExtractLinesFromOcrResult(nint ocrResult)
    {
        // WHY: IOcrResult: [6] get_Lines(out IVectorView<OcrLine>)
        nint* resultVt = *(nint**)ocrResult;
        var getLines = (delegate* unmanaged[Stdcall]<nint, nint*, int>)resultVt[6];
        nint linesVec = 0;
        if (getLines(ocrResult, &linesVec) < 0 || linesVec == 0)
        {
            return [];
        }

        try
        {
            uint lineCount = GetVectorViewSize(linesVec);
            var lines = new List<RecognizedLine>((int)Math.Min(lineCount, 2048));

            for (uint i = 0; i < lineCount; i++)
            {
                nint rawLine = GetVectorViewAt(linesVec, i);
                if (rawLine == 0) continue;

                nint ocrLine = QueryOrKeep(rawLine, IidIOcrLine);
                try
                {
                    RecognizedLine? parsed = ParseSingleOcrLine(ocrLine);
                    if (parsed is not null)
                    {
                        lines.Add(parsed);
                    }
                }
                finally
                {
                    Marshal.Release(ocrLine);
                }
            }

            return lines;
        }
        finally
        {
            Marshal.Release(linesVec);
        }
    }

    private static unsafe RecognizedLine? ParseSingleOcrLine(nint ocrLine)
    {
        // WHY: IOcrLine: [6] get_Words, [7] get_Text
        nint* lineVt = *(nint**)ocrLine;
        var getWords = (delegate* unmanaged[Stdcall]<nint, nint*, int>)lineVt[6];

        nint wordsVec = 0;
        if (getWords(ocrLine, &wordsVec) < 0 || wordsVec == 0)
        {
            return null;
        }

        try
        {
            uint wordCount = GetVectorViewSize(wordsVec);
            if (wordCount == 0)
            {
                return null;
            }

            var sb = new StringBuilder();
            var segments = new List<RecognizedSegment>((int)wordCount);
            ScreenRect lineBounds = ScreenRect.Zero;
            string? prevToken = null;

            for (uint w = 0; w < wordCount; w++)
            {
                nint rawWord = GetVectorViewAt(wordsVec, w);
                if (rawWord == 0) continue;

                nint ocrWord = QueryOrKeep(rawWord, IidIOcrWord);
                try
                {
                    nint* wordVt = *(nint**)ocrWord;
                    var getRect = (delegate* unmanaged[Stdcall]<nint, WinRtRectF*, int>)wordVt[6];
                    var getText = (delegate* unmanaged[Stdcall]<nint, nint*, int>)wordVt[7];

                    WinRtRectF rect = default;
                    nint hText = 0;
                    if (getRect(ocrWord, &rect) < 0 || getText(ocrWord, &hText) < 0)
                    {
                        if (hText != 0) _ = NativeMethods.WindowsDeleteString(hText);
                        continue;
                    }

                    string wordText;
                    try
                    {
                        wordText = ReadHString(hText);
                    }
                    finally
                    {
                        if (hText != 0) _ = NativeMethods.WindowsDeleteString(hText);
                    }

                    if (string.IsNullOrEmpty(wordText))
                    {
                        continue;
                    }

                    if (sb.Length > 0 && prevToken is not null)
                    {
                        bool joinDirectly = OcrGeometry.IsCjkChar(prevToken[^1]) && OcrGeometry.IsCjkChar(wordText[0]);
                        if (!joinDirectly)
                        {
                            sb.Append(' ');
                        }
                    }

                    int start = sb.Length;
                    sb.Append(wordText);
                    prevToken = wordText;

                    var wordBox = new ScreenRect(rect.X, rect.Y, Math.Max(1.0, rect.Width), Math.Max(1.0, rect.Height));
                    lineBounds = segments.Count == 0 ? wordBox : lineBounds.Union(wordBox);
                    segments.Add(new RecognizedSegment(start, wordText.Length, wordBox));
                }
                finally
                {
                    Marshal.Release(ocrWord);
                }
            }

            return segments.Count == 0
                ? null
                : new RecognizedLine(sb.ToString(), lineBounds, segments);
        }
        finally
        {
            Marshal.Release(wordsVec);
        }
    }

    private static unsafe uint GetVectorViewSize(nint vectorView)
    {
        // WHY: IVectorView<T>: [6] GetAt(uint, out T), [7] get_Size(out uint)
        nint* vt = *(nint**)vectorView;
        var getSize = (delegate* unmanaged[Stdcall]<nint, uint*, int>)vt[7];
        uint size = 0;
        return getSize(vectorView, &size) >= 0 ? size : 0u;
    }

    private static unsafe nint GetVectorViewAt(nint vectorView, uint index)
    {
        nint* vt = *(nint**)vectorView;
        var getAt = (delegate* unmanaged[Stdcall]<nint, uint, nint*, int>)vt[6];
        nint item = 0;
        return getAt(vectorView, index, &item) >= 0 ? item : 0;
    }

    private static string ReadHString(nint hstr)
    {
        if (hstr == 0) return string.Empty;
        nint buf = NativeMethods.WindowsGetStringRawBuffer(hstr, out uint len);
        return buf != 0 && len > 0 ? Marshal.PtrToStringUni(buf, (int)len) : string.Empty;
    }

    private static bool TryGetFactory(string activatableClass, Guid iid, out nint factory)
    {
        factory = 0;
        if (NativeMethods.WindowsCreateString(activatableClass, (uint)activatableClass.Length, out nint hClass) < 0 ||
            hClass == 0)
        {
            return false;
        }

        try
        {
            Guid localIid = iid;
            return NativeMethods.RoGetActivationFactory(hClass, ref localIid, out factory) >= 0 && factory != 0;
        }
        finally
        {
            _ = NativeMethods.WindowsDeleteString(hClass);
        }
    }

    private static nint QueryOrKeep(nint rawPtr, Guid iid)
    {
        if (Marshal.QueryInterface(rawPtr, in iid, out nint queried) >= 0 && queried != 0)
        {
            Marshal.Release(rawPtr);
            return queried;
        }

        return rawPtr;
    }
}

public sealed class LocalOcrReader : IImageTextReader, IDisposable
{
    private readonly RapidOcrOnnxEngine _rapidOcr;
    private readonly StubImageTextReader _stubFallback = new();
    private readonly bool _useStubs;

    public LocalOcrReader(string? modelDirectory = null, bool? forceStubs = null)
    {
        _rapidOcr = new RapidOcrOnnxEngine(modelDirectory);
        _useStubs = forceStubs ?? string.Equals(
            Environment.GetEnvironmentVariable("GLOSSA_STUBS"),
            "1",
            StringComparison.Ordinal);
    }

    public RapidOcrModelStatus GetRapidOcrStatus() =>
        RapidOcrModelManager.CheckStatus();

    public void WarmupInBackground()
    {
        if (!_useStubs)
        {
            _rapidOcr.WarmupInBackground();
        }
    }

    public async Task<IReadOnlyList<RecognizedLine>> ReadHoverLinesAsync(
        CapturedBitmap bitmap,
        ScreenPoint cursorInImage,
        CancellationToken ct = default) =>
        (await ReadHoverAsync(bitmap, cursorInImage, ct).ConfigureAwait(false)).Lines;

    internal async Task<HoverReading> ReadHoverAsync(CapturedBitmap bitmap, ScreenPoint point, CancellationToken ct)
    {
        ArgumentNullException.ThrowIfNull(bitmap);
        ct.ThrowIfCancellationRequested();

        if (!_useStubs && _rapidOcr.IsReady)
            return await Task.Run(() => _rapidOcr.ReadHover(bitmap, point, ct), ct).ConfigureAwait(false);

        return new HoverReading(await ReadLinesAsync(bitmap, ct).ConfigureAwait(false), CanExpand: false);
    }

    public async Task<IReadOnlyList<RecognizedLine>> ReadLinesAsync(
        CapturedBitmap bitmap,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(bitmap);
        ct.ThrowIfCancellationRequested();

        if (_useStubs)
        {
            return await _stubFallback.ReadLinesAsync(bitmap, ct).ConfigureAwait(false);
        }

        if (_rapidOcr.IsReady)
        {
            return await Task.Run(() => _rapidOcr.Recognize(bitmap, ct), ct).ConfigureAwait(false);
        }

        if (WindowsMediaOcrAdapter.IsAvailable())
        {
            return await WindowsMediaOcrAdapter.RecognizeAsync(bitmap, preferredLanguageTag: null, ct).ConfigureAwait(false);
        }

        throw new CaptureException(
            CaptureFailureKind.OcrUnavailable,
            "No local OCR model is installed. Install RapidOCR PP-OCRv5 models or a Windows OCR language pack.");
    }

    public async Task<IReadOnlyList<OcrParagraph>> ReadParagraphsAsync(
        CapturedBitmap bitmap,
        CancellationToken ct = default)
    {
        var lines = await ReadLinesAsync(bitmap, ct).ConfigureAwait(false);
        return OcrGeometry.GroupIntoParagraphs(lines, bitmap);
    }

    public void Dispose() => _rapidOcr.Dispose();
}

public enum StubOcrScene
{
    SampleScreenshot,
    SampleTicket,
    BilingualShowcase,
    Empty,
    Error,
    Slow,
}

public sealed class StubImageTextReader : IImageTextReader
{
    public const double ReferenceWidth = 720.0;
    public const double ReferenceHeight = 340.0;
    public const double TicketReferenceWidth = 552.0;
    public const double TicketReferenceHeight = 360.0;

    public StubOcrScene Scene { get; set; } = StubOcrScene.SampleScreenshot;
    public TimeSpan SlowDelay { get; set; } = TimeSpan.FromMilliseconds(400);

    public async Task<IReadOnlyList<RecognizedLine>> ReadLinesAsync(
        CapturedBitmap bitmap,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(bitmap);
        ct.ThrowIfCancellationRequested();

        return Scene switch
        {
            StubOcrScene.Empty => [],
            StubOcrScene.Error => throw new CaptureException(
                CaptureFailureKind.OcrUnavailable,
                "Simulated OCR recognition failure."),
            StubOcrScene.Slow => await RunSlowAsync(bitmap, ct).ConfigureAwait(false),
            StubOcrScene.SampleTicket => BuildTicketLines(bitmap.PixelWidth, bitmap.PixelHeight),
            StubOcrScene.BilingualShowcase => BuildBilingualLines(bitmap.PixelWidth, bitmap.PixelHeight),
            _ => BuildScreenshotLines(bitmap.PixelWidth, bitmap.PixelHeight),
        };
    }

    public async Task<IReadOnlyList<OcrParagraph>> ReadParagraphsAsync(
        CapturedBitmap bitmap,
        CancellationToken ct = default)
    {
        var lines = await ReadLinesAsync(bitmap, ct).ConfigureAwait(false);
        return OcrGeometry.GroupIntoParagraphs(lines, bitmap);
    }

    private async Task<IReadOnlyList<RecognizedLine>> RunSlowAsync(CapturedBitmap bitmap, CancellationToken ct)
    {
        await Task.Delay(SlowDelay, ct).ConfigureAwait(false);
        return BuildScreenshotLines(bitmap.PixelWidth, bitmap.PixelHeight);
    }

    public static IReadOnlyList<RecognizedLine> BuildScreenshotLines(int width, int height)
    {
        double scaleX = Math.Max(0.25, width / ReferenceWidth);
        double scaleY = Math.Max(0.25, height / ReferenceHeight);

        (string Text, double X, double Y, double W, double H)[] template =
        [
            ("Welcome to Keyling", 32, 20, 290, 36),
            ("Point at any sentence on screen and press the", 32, 104, 490, 26),
            ("Trigger Key. Keyling translates it and shows the", 32, 134, 495, 26),
            ("result right next to the pointer.", 32, 164, 340, 26),
            ("To translate an image, press the image shortcut", 32, 236, 510, 26),
            ("and drag to capture an area of the screen.", 32, 266, 445, 26),
        ];

        return template.Select(item => MakeScaledLine(item.Text, item.X, item.Y, item.W, item.H, scaleX, scaleY)).ToList();
    }

    public static IReadOnlyList<RecognizedLine> BuildTicketLines(int width, int height)
    {
        double scaleX = Math.Max(0.25, width / TicketReferenceWidth);
        double scaleY = Math.Max(0.25, height / TicketReferenceHeight);

        (string Text, double X, double Y, double W, double H)[] template =
        [
            ("Vancouver to Jasper", 26, 198, 250, 28),
            ("MOUNTAIN RAIL", 390, 204, 136, 18),
            ("Departure time", 26, 252, 108, 16),
            ("09:24", 26, 274, 72, 24),
            ("Train platform", 168, 252, 104, 16),
            ("12", 168, 274, 34, 24),
            ("Seat", 306, 252, 42, 16),
            ("8A", 306, 274, 38, 24),
            ("Booking code", 404, 252, 100, 16),
            ("MAPLE42", 404, 274, 110, 24),
            ("Enjoy Rocky Mountain views along the way.", 26, 322, 340, 20),
        ];

        return template.Select(item => MakeScaledLine(item.Text, item.X, item.Y, item.W, item.H, scaleX, scaleY)).ToList();
    }

    public static IReadOnlyList<RecognizedLine> BuildBilingualLines(int width, int height)
    {
        double scaleX = Math.Max(0.25, width / ReferenceWidth);
        double scaleY = Math.Max(0.25, height / ReferenceHeight);

        (string Text, double X, double Y, double W, double H)[] template =
        [
            ("Welcome to Keyling", 32, 20, 290, 36),
            ("The meeting starts at 9:30.", 32, 92, 310, 26),
            ("将鼠标指向屏幕上的一句话，按下快捷键即可翻译。", 32, 148, 490, 28),
            ("Contact support@glossa.app for ticket-42.", 32, 212, 440, 26),
        ];

        return template.Select(item => MakeScaledLine(item.Text, item.X, item.Y, item.W, item.H, scaleX, scaleY)).ToList();
    }

    private static RecognizedLine MakeScaledLine(
        string text,
        double x,
        double y,
        double w,
        double h,
        double scaleX,
        double scaleY)
    {
        var box = new ScreenRect(x * scaleX, y * scaleY, w * scaleX, h * scaleY);
        var segments = OcrGeometry.BuildProportionalSegments(text, box);
        return new RecognizedLine(text, box, segments);
    }
}

public sealed record RegionOcrReading(
    IReadOnlyList<RecognizedLine> ImmediateLines,
    IReadOnlyList<OcrParagraph> ImmediateParagraphs,
    Task<IReadOnlyList<OcrParagraph>>? CloserProofreadTask);

public sealed class FrozenScreenTextSession : IDisposable
{
    private readonly FrozenScreenCapture _frozenCapture;
    private readonly PhysicalPoint _initialCursor;
    private readonly IImageTextReader _ocrReader;
    private readonly object _lock = new();
    private readonly Dictionary<nint, Task<ScreenText>> _displayTasks = [];
    private readonly Dictionary<nint, ScreenText> _readyDisplays = [];
    private CancellationTokenSource? _sessionCts;
    private bool _started;
    private bool _disposed;

    public FrozenScreenTextSession(
        FrozenScreenCapture frozenCapture,
        PhysicalPoint initialCursor,
        IImageTextReader ocrReader)
    {
        ArgumentNullException.ThrowIfNull(frozenCapture);
        ArgumentNullException.ThrowIfNull(ocrReader);
        _frozenCapture = frozenCapture;
        _initialCursor = initialCursor;
        _ocrReader = ocrReader;
    }

    public bool IsSpeculativeReadStarted
    {
        get
        {
            lock (_lock)
            {
                return _started;
            }
        }
    }

    public void StartIfNeeded()
    {
        lock (_lock)
        {
            if (_started || _disposed)
            {
                return;
            }

            _started = true;
            _sessionCts = new CancellationTokenSource();
            CancellationToken ct = _sessionCts.Token;

            var orderedDisplays = _frozenCapture.Displays
                .OrderByDescending(d => d.Monitor.PhysicalBounds.Contains(_initialCursor))
                .ToList();

            Task? previous = null;
            foreach (var display in orderedDisplays)
            {
                Task? waitBefore = previous;
                nint handle = display.Monitor.MonitorHandle;
                CapturedBitmap displayBitmap = display.Bitmap;

                Task<ScreenText> task = Task.Run(async () =>
                {
                    if (waitBefore is not null)
                    {
                        try { await waitBefore.ConfigureAwait(false); } catch { /* proceed to next display */ }
                    }

                    ct.ThrowIfCancellationRequested();
                    ScreenText result = await ReadDisplayInBandsAsync(displayBitmap, _ocrReader, ct).ConfigureAwait(false);
                    lock (_lock)
                    {
                        if (!_disposed && _sessionCts is { IsCancellationRequested: false })
                        {
                            _readyDisplays[handle] = result;
                        }
                    }

                    return result;
                }, ct);

                _displayTasks[handle] = task;
                previous = task;
            }
        }
    }

    public ScreenText? TryGetReadyDisplayText(nint monitorHandle)
    {
        lock (_lock)
        {
            return _readyDisplays.TryGetValue(monitorHandle, out var text) ? text : null;
        }
    }

    // WHY: Discard text outside the selection as soon as the region is known.
    public async Task<RegionOcrReading> DeliverRegionAndDiscardRestAsync(
        nint monitorHandle,
        PixelRect displayLocalRegion,
        CapturedBitmap croppedBitmap,
        bool launchCloserCropProofread = true,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(croppedBitmap);

        ScreenText? alreadyReady = null;
        Task<ScreenText>? pendingDisplayTask = null;

        lock (_lock)
        {
            _readyDisplays.TryGetValue(monitorHandle, out alreadyReady);
            _displayTasks.TryGetValue(monitorHandle, out pendingDisplayTask);
            _readyDisplays.Clear();
            _displayTasks.Clear();
        }

        var regionRect = new ScreenRect(
            displayLocalRegion.X,
            displayLocalRegion.Y,
            displayLocalRegion.Width,
            displayLocalRegion.Height);

        if (alreadyReady is not null)
        {
            Cancel();
            if (!HasWordCrossingRegionBoundary(alreadyReady, regionRect))
            {
                var sliced = alreadyReady.LinesIn(regionRect);
                if (sliced is not null)
                {
                    Task<IReadOnlyList<OcrParagraph>>? proofread = launchCloserCropProofread
                        ? Task.Run(() => _ocrReader.ReadParagraphsAsync(croppedBitmap, ct), ct)
                        : null;
                    return new RegionOcrReading(sliced, OcrGeometry.GroupIntoParagraphs(sliced, croppedBitmap), proofread);
                }
            }
        }

        if (pendingDisplayTask is null)
        {
            Cancel();
            var directLines = await _ocrReader.ReadLinesAsync(croppedBitmap, ct).ConfigureAwait(false);
            return new RegionOcrReading(directLines, OcrGeometry.GroupIntoParagraphs(directLines, croppedBitmap), null);
        }

        // WHY: The selection may be ready before the speculative full-display read finishes.
        Task<IReadOnlyList<RecognizedLine>> cropTask = Task.Run(() => _ocrReader.ReadLinesAsync(croppedBitmap, ct), ct);
        Task completed = await Task.WhenAny(pendingDisplayTask, cropTask).ConfigureAwait(false);

        if (ReferenceEquals(completed, pendingDisplayTask) && pendingDisplayTask.IsCompletedSuccessfully)
        {
            ScreenText screenText = await pendingDisplayTask.ConfigureAwait(false);
            Cancel();
            if (!HasWordCrossingRegionBoundary(screenText, regionRect))
            {
                var sliced = screenText.LinesIn(regionRect);
                if (sliced is not null)
                {
                    Task<IReadOnlyList<OcrParagraph>>? proofread = launchCloserCropProofread
                        ? cropTask.ContinueWith(
                            t => OcrGeometry.GroupIntoParagraphs(t.GetAwaiter().GetResult(), croppedBitmap),
                            ct,
                            TaskContinuationOptions.ExecuteSynchronously,
                            TaskScheduler.Default)
                        : null;
                    return new RegionOcrReading(sliced, OcrGeometry.GroupIntoParagraphs(sliced, croppedBitmap), proofread);
                }
            }
        }

        Cancel();
        var winningCropLines = await cropTask.ConfigureAwait(false);
        return new RegionOcrReading(winningCropLines, OcrGeometry.GroupIntoParagraphs(winningCropLines, croppedBitmap), null);
    }

    // WHY: Reject full-display speculative slices whenever the user's crop rectangle cuts through a word box so out-of-region characters never leak.
    internal static bool HasWordCrossingRegionBoundary(ScreenText screenText, ScreenRect region)
    {
        var reg = region.Standardized;
        foreach (var line in screenText.Lines)
        {
            if (line.Box.Intersection(reg) is not { } lineInter ||
                lineInter.Width <= 0 ||
                lineInter.Height <= 0)
            {
                continue;
            }

            var segments = line.EffectiveSegments;
            if (segments.Count == 0)
            {
                if (line.Box.MinX < reg.MinX - 2 || line.Box.MaxX > reg.MaxX + 2)
                {
                    return true;
                }

                continue;
            }

            foreach (var seg in segments)
            {
                if (seg.Box.IsEmpty || seg.Box.Intersection(reg) is not { Width: > 0, Height: > 0 })
                {
                    continue;
                }

                if (seg.Box.MinX < reg.MinX - 2 || seg.Box.MaxX > reg.MaxX + 2)
                {
                    return true;
                }
            }
        }

        return false;
    }

    public static async Task<ScreenText> ReadDisplayInBandsAsync(
        CapturedBitmap displayBitmap,
        IImageTextReader ocrReader,
        CancellationToken ct = default)
    {
        var bands = OcrGeometry.ComputeSpeculativeBands(displayBitmap.PixelWidth, displayBitmap.PixelHeight);
        if (bands.Count <= 1)
        {
            var single = await ocrReader.ReadLinesAsync(displayBitmap, ct).ConfigureAwait(false);
            return new ScreenText(single);
        }

        var bandTasks = bands.Select(async band =>
        {
            CapturedBitmap bandBmp = displayBitmap.Crop(band)
                ?? throw new CaptureException(CaptureFailureKind.ScreenCaptureFailed, "Failed to slice display band.");
            var lines = await ocrReader.ReadLinesAsync(bandBmp, ct).ConfigureAwait(false);
            return (band, lines);
        }).ToArray();

        var results = await Task.WhenAll(bandTasks).ConfigureAwait(false);
        return OcrGeometry.JoinBandReadings(results, displayBitmap.PixelHeight);
    }

    public void Cancel()
    {
        CancellationTokenSource? cts;
        lock (_lock)
        {
            cts = _sessionCts;
            _sessionCts = null;
            _readyDisplays.Clear();
            _displayTasks.Clear();
        }

        if (cts is not null)
        {
            try { cts.Cancel(); } catch { }
            cts.Dispose();
        }
    }

    public void Dispose()
    {
        lock (_lock)
        {
            _disposed = true;
        }

        Cancel();
    }
}
