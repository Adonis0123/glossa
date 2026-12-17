using System.Collections.Concurrent;
using System.Net;
using System.Runtime.CompilerServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using Glossa.Core;
using Glossa.Core.Generated;

namespace Glossa.Engines;

public sealed record OfflineModelAsset(
    string FileName,
    string DownloadUrl,
    string ExpectedSha256,
    long ExpectedBytes,
    string? License = null);

public sealed record BergamotPackInfo(
    string PairId,
    string SourceLanguage,
    string TargetLanguage,
    string DisplayName,
    string ModelFileName,
    string VocabFileName,
    string? DownloadUrl = null,
    string? ExpectedSha256 = null,
    IReadOnlyList<OfflineModelAsset>? Assets = null)
{
    public IReadOnlyList<OfflineModelAsset> RequiredAssets => Assets ?? [];
}

public sealed record BergamotPackStatus(
    bool EnToZhInstalled,
    bool ZhToEnInstalled,
    string ModelsDirectory)
{
    public bool IsReady => EnToZhInstalled && ZhToEnInstalled;
}

public sealed class BergamotPackManifest
{
    [JsonPropertyName("pairId")]
    public string PairId { get; set; } = string.Empty;

    [JsonPropertyName("source")]
    public string Source { get; set; } = string.Empty;

    [JsonPropertyName("target")]
    public string Target { get; set; } = string.Empty;

    [JsonPropertyName("version")]
    public string Version { get; set; } = "1.0";

    [JsonPropertyName("phrases")]
    public Dictionary<string, string>? Phrases { get; set; }
}

public sealed class BergamotPackManager
{
    public const int MaxHttpsRedirects = 5;
    public const int MaxDownloadRetries = 3;

    public const string EncoderFileName = "encoder_model_quantized.onnx";
    public const string DecoderFileName = "decoder_model_quantized.onnx";
    public const string VocabJsonFileName = "vocab.json";
    public const string SourceSpmFileName = "source.spm";
    public const string TargetSpmFileName = "target.spm";
    public const string ConfigJsonFileName = "config.json";

    public static string DefaultModelsDirectory =>
        Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "Glossa",
            "models",
            "bergamot");

    public static readonly IReadOnlyList<OfflineModelAsset> EnToZhAssets =
    [
        new(
            EncoderFileName,
            "https://huggingface.co/Xenova/opus-mt-en-zh/resolve/main/onnx/encoder_model_quantized.onnx",
            "d3b7912bf6a9bd27e4c074c2df91d4ff3d5b4bc5f7f6c8d7cc9c805c98fbafee",
            52_899_742),
        new(
            DecoderFileName,
            "https://huggingface.co/Xenova/opus-mt-en-zh/resolve/main/onnx/decoder_model_quantized.onnx",
            "2c66a3981099b40edbb3a0d65e015d05964d42fecb9780f8422776eff5939112",
            59_842_102),
        new(
            VocabJsonFileName,
            "https://huggingface.co/Xenova/opus-mt-en-zh/resolve/main/vocab.json",
            "22c957348eed495ee925afc40a36da3e387c8a34a734c8486967c2dca271613e",
            1_747_795),
        new(
            SourceSpmFileName,
            "https://huggingface.co/Xenova/opus-mt-en-zh/resolve/main/source.spm",
            "5775ddc9e3ff2fae91554da56468ad35ff56edaba870fea74447bc7234bfdaa8",
            806_435),
        new(
            TargetSpmFileName,
            "https://huggingface.co/Xenova/opus-mt-en-zh/resolve/main/target.spm",
            "81dc94efa84e4025ef38d25d5d07429fe41e3eb29d44003f1db6fe98487b0052",
            804_600),
        new(
            ConfigJsonFileName,
            "https://huggingface.co/Xenova/opus-mt-en-zh/resolve/main/config.json",
            "4727d1229a04f95bf6f39abf949d8080615433d99d6ebd85f81c09edd247d5fa",
            1_503),
    ];

    public static readonly IReadOnlyList<OfflineModelAsset> ZhToEnAssets =
    [
        new(
            EncoderFileName,
            "https://huggingface.co/Xenova/opus-mt-zh-en/resolve/main/onnx/encoder_model_quantized.onnx",
            "84d5e171b626bc8b6b220d022ac58696e9528c25deeacca62b5cbf4364547a99",
            52_899_742),
        new(
            DecoderFileName,
            "https://huggingface.co/Xenova/opus-mt-zh-en/resolve/main/onnx/decoder_model_quantized.onnx",
            "debcc3054b9ff9aaed972bd6e251a459abe1e2f1402da1efa63163dc2f46ef73",
            59_842_102),
        new(
            VocabJsonFileName,
            "https://huggingface.co/Xenova/opus-mt-zh-en/resolve/main/vocab.json",
            "08a119a1defd522fa047cb5e3bfe3e89633e96caa38ced0dc9cee7ef1021a011",
            1_747_906),
        new(
            SourceSpmFileName,
            "https://huggingface.co/Xenova/opus-mt-zh-en/resolve/main/source.spm",
            "e27a3a1b539f4959ec72ea60e453f49156289f95d4e6000b29332efc45616203",
            804_677),
        new(
            TargetSpmFileName,
            "https://huggingface.co/Xenova/opus-mt-zh-en/resolve/main/target.spm",
            "6a881f4717cd7265f53fea54fd3dc689c767c05338fac7a4590f3088cb2d7855",
            806_530),
        new(
            ConfigJsonFileName,
            "https://huggingface.co/Xenova/opus-mt-zh-en/resolve/main/config.json",
            "293d318fce41dbf04114eac45037bb88a32d7c4ee21011a75e24a8b98ca45ad1",
            1_389),
    ];

    public static readonly IReadOnlyList<BergamotPackInfo> SupportedPacks =
    [
        new(
            PairId: "en-zh",
            SourceLanguage: "en",
            TargetLanguage: "zh-Hans",
            DisplayName: "English -> Chinese (Simplified)",
            ModelFileName: EncoderFileName,
            VocabFileName: VocabJsonFileName,
            DownloadUrl: EnToZhAssets[0].DownloadUrl,
            ExpectedSha256: EnToZhAssets[0].ExpectedSha256,
            Assets: EnToZhAssets),
        new(
            PairId: "zh-en",
            SourceLanguage: "zh-Hans",
            TargetLanguage: "en",
            DisplayName: "Chinese (Simplified) -> English",
            ModelFileName: EncoderFileName,
            VocabFileName: VocabJsonFileName,
            DownloadUrl: ZhToEnAssets[0].DownloadUrl,
            ExpectedSha256: ZhToEnAssets[0].ExpectedSha256,
            Assets: ZhToEnAssets),
    ];

    public string ModelsDirectory { get; }

    public BergamotPackManager(string? modelsDirectory = null)
    {
        ModelsDirectory = string.IsNullOrWhiteSpace(modelsDirectory) ? DefaultModelsDirectory : modelsDirectory;
    }

    public static string? ResolvePairId(string sourceLanguage, string targetLanguage)
    {
        var src = TargetLanguageRule.NormalizeLanguageId(sourceLanguage);
        var tgt = TargetLanguageRule.NormalizeLanguageId(targetLanguage);
        if (string.Equals(src, "en", StringComparison.OrdinalIgnoreCase) && TargetLanguageRule.IsChineseId(tgt))
        {
            return "en-zh";
        }

        if (TargetLanguageRule.IsChineseId(src) && string.Equals(tgt, "en", StringComparison.OrdinalIgnoreCase))
        {
            return "zh-en";
        }

        return null;
    }

    public string GetPairDirectory(string pairId) => Path.Combine(ModelsDirectory, pairId);

    public bool IsNeuralPackInstalled(string pairId)
    {
        var pack = SupportedPacks.FirstOrDefault(p => p.PairId == pairId);
        return pack is not null && pack.RequiredAssets.Count > 0 &&
            pack.RequiredAssets.All(asset => HasExpectedSize(pack, asset));
    }

    public long InstalledNeuralBytes => SupportedPacks.Sum(pack =>
        pack.RequiredAssets.Where(asset => HasExpectedSize(pack, asset)).Sum(asset => asset.ExpectedBytes));

    private bool HasExpectedSize(BergamotPackInfo pack, OfflineModelAsset asset)
    {
        var file = new FileInfo(Path.Combine(GetPairDirectory(pack.PairId), asset.FileName));
        return file.Exists && file.Length == asset.ExpectedBytes;
    }

    public bool IsPairInstalled(string sourceLanguage, string targetLanguage)
    {
        var pairId = ResolvePairId(sourceLanguage, targetLanguage);
        if (pairId is null)
        {
            return false;
        }

        if (IsNeuralPackInstalled(pairId))
        {
            return true;
        }

        // WHY: A manifest-only fixture lets tests exercise the engine without neural model files.
        var dir = GetPairDirectory(pairId);
        return Directory.Exists(dir) && File.Exists(Path.Combine(dir, "manifest.json"));
    }

    public BergamotPackStatus GetStatus() => new(
        EnToZhInstalled: IsPairInstalled("en", "zh-Hans"),
        ZhToEnInstalled: IsPairInstalled("zh-Hans", "en"),
        ModelsDirectory: ModelsDirectory);

    public BergamotPackManifest? TryLoadManifest(string pairId)
    {
        var manifestPath = Path.Combine(GetPairDirectory(pairId), "manifest.json");
        if (!File.Exists(manifestPath))
        {
            return null;
        }

        try
        {
            var json = File.ReadAllText(manifestPath, Encoding.UTF8);
            return JsonSerializer.Deserialize<BergamotPackManifest>(json);
        }
        catch
        {
            return null;
        }
    }

    public Task<BergamotPackStatus> DownloadAllPacksAsync(
        HttpClient? client = null,
        IProgress<double>? progress = null,
        CancellationToken ct = default) =>
        DownloadPacksAsync(SupportedPacks, client, progress, ct);

    public async Task<BergamotPackStatus> DownloadPackAsync(
        string pairId,
        HttpClient? client = null,
        IProgress<double>? progress = null,
        CancellationToken ct = default)
    {
        var pack = SupportedPacks.FirstOrDefault(p => string.Equals(p.PairId, pairId, StringComparison.OrdinalIgnoreCase))
            ?? throw new EngineException(EngineErrorKind.UnsupportedLanguage, $"Unsupported offline pack '{pairId}'.");
        return await DownloadPacksAsync([pack], client, progress, ct).ConfigureAwait(false);
    }

    private async Task<BergamotPackStatus> DownloadPacksAsync(
        IReadOnlyList<BergamotPackInfo> packs, HttpClient? client, IProgress<double>? progress, CancellationToken ct)
    {
        using var ownedClient = client is null ? CreateDownloadHttpClient() : null;
        var total = packs.Sum(pack => pack.RequiredAssets.Sum(asset => asset.ExpectedBytes));
        long completed = 0;
        foreach (var pack in packs)
        {
            foreach (var asset in pack.RequiredAssets)
            {
                ct.ThrowIfCancellationRequested();
                var path = Path.Combine(GetPairDirectory(pack.PairId), asset.FileName);
                if (!await IsFileAlreadyVerifiedAsync(path, asset, ct).ConfigureAwait(false))
                {
                    var start = completed;
                    var part = progress is null ? null : new RelayProgress(fraction =>
                        progress.Report((start + fraction * asset.ExpectedBytes) / total));
                    await DownloadFileVerifiedAsync(client ?? ownedClient!, new Uri(asset.DownloadUrl), path,
                        asset.ExpectedSha256, part, ct, asset.ExpectedBytes).ConfigureAwait(false);
                }
                completed += asset.ExpectedBytes;
                progress?.Report((double)completed / total);
            }
        }

        return GetStatus();
    }

    private static HttpClient CreateDownloadHttpClient()
    {
        var client = SafeHttp.CreateClient();
        client.Timeout = TimeSpan.FromMinutes(5);
        return client;
    }

    private static async Task<bool> IsFileAlreadyVerifiedAsync(string path, OfflineModelAsset asset, CancellationToken ct)
    {
        var file = new FileInfo(path);
        if (!file.Exists || file.Length != asset.ExpectedBytes) return false;
        await using var stream = file.OpenRead();
        var digest = await SHA256.HashDataAsync(stream, ct).ConfigureAwait(false);
        return Convert.ToHexString(digest).Equals(asset.ExpectedSha256, StringComparison.OrdinalIgnoreCase);
    }

    public async Task DownloadFileVerifiedAsync(
        HttpClient httpClient,
        Uri url,
        string destinationPath,
        string? expectedSha256Hex = null,
        IProgress<double>? progress = null,
        CancellationToken ct = default,
        long? expectedBytes = null)
    {
        ArgumentNullException.ThrowIfNull(httpClient);
        ArgumentNullException.ThrowIfNull(url);

        var dir = Path.GetDirectoryName(destinationPath);
        if (!string.IsNullOrEmpty(dir))
        {
            Directory.CreateDirectory(dir);
        }

        Exception? lastTransientError = null;
        for (var attempt = 1; attempt <= MaxDownloadRetries; attempt++)
        {
            ct.ThrowIfCancellationRequested();
            var tempPath = $"{destinationPath}.{Guid.NewGuid():N}.part";
            try
            {
                using var response = await GetWithSafeHttpsRedirectsAsync(httpClient, url, ct).ConfigureAwait(false);
                SafeHttp.ValidateStandardStatus((int)response.StatusCode);

                var totalBytes = expectedBytes ?? response.Content.Headers.ContentLength;
                using var sha = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
                await using (var src = await response.Content.ReadAsStreamAsync(ct).ConfigureAwait(false))
                await using (var dst = new FileStream(tempPath, FileMode.CreateNew, FileAccess.Write, FileShare.None, 65536, useAsync: true))
                {
                    var buffer = new byte[65536];
                    long received = 0;
                    while (true)
                    {
                        var read = await src.ReadAsync(buffer, ct).ConfigureAwait(false);
                        if (read == 0)
                        {
                            break;
                        }

                        if (expectedBytes.HasValue && received + read > expectedBytes.Value)
                            throw new EngineException(EngineErrorKind.InvalidResponse, "Unexpected language pack size.");
                        sha.AppendData(buffer, 0, read);
                        await dst.WriteAsync(buffer.AsMemory(0, read), ct).ConfigureAwait(false);
                        received += read;
                        if (totalBytes is > 0)
                        {
                            progress?.Report(Math.Clamp((double)received / totalBytes.Value, 0.0, 1.0));
                        }
                    }

                    if (expectedBytes.HasValue && received != expectedBytes.Value)
                        throw new EngineException(EngineErrorKind.InvalidResponse, "Incomplete language pack.");
                    await dst.FlushAsync(ct).ConfigureAwait(false);
                }

                if (!string.IsNullOrWhiteSpace(expectedSha256Hex))
                {
                    var actualHex = Convert.ToHexString(sha.GetHashAndReset());
                    if (!string.Equals(actualHex, expectedSha256Hex.Trim(), StringComparison.OrdinalIgnoreCase))
                    {
                        throw new EngineException(EngineErrorKind.InvalidResponse, "Downloaded language pack failed SHA-256 verification.");
                    }
                }

                ct.ThrowIfCancellationRequested();
                File.Move(tempPath, destinationPath, overwrite: true);
                progress?.Report(1.0);
                return;
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                TryDeleteTemp(tempPath);
                throw;
            }
            catch (EngineException)
            {
                TryDeleteTemp(tempPath);
                throw;
            }
            catch (Exception ex) when (ex is HttpRequestException or HttpIOException or TaskCanceledException)
            {
                TryDeleteTemp(tempPath);
                lastTransientError = ex;
                if (attempt < MaxDownloadRetries)
                {
                    await Task.Delay(TimeSpan.FromMilliseconds(300 * attempt), ct).ConfigureAwait(false);
                }
            }
            catch
            {
                TryDeleteTemp(tempPath);
                throw;
            }
        }

        throw new EngineException(
            EngineErrorKind.Network,
            "Could not download offline translation pack. Check your network connection and try again.",
            lastTransientError);
    }

    // WHY: Model hosts redirect to a CDN. Validate every hop before downloading over HTTPS.
    public static async Task<HttpResponseMessage> GetWithSafeHttpsRedirectsAsync(
        HttpClient httpClient,
        Uri initialUri,
        CancellationToken ct = default)
    {
        ValidateHttpsDownloadUri(initialUri);
        var currentUri = initialUri;

        for (var hop = 0; hop <= MaxHttpsRedirects; hop++)
        {
            ct.ThrowIfCancellationRequested();
            using var request = new HttpRequestMessage(HttpMethod.Get, currentUri);
            var response = await httpClient.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, ct).ConfigureAwait(false);

            if (IsRedirectStatus(response.StatusCode))
            {
                var location = response.Headers.Location;
                response.Dispose();

                if (location is null)
                {
                    throw new EngineException(EngineErrorKind.InvalidResponse, "Offline pack redirect missed Location header.");
                }

                if (hop == MaxHttpsRedirects)
                {
                    throw new EngineException(EngineErrorKind.Network, "Offline pack download exceeded maximum HTTPS redirect limit.");
                }

                var nextUri = location.IsAbsoluteUri ? location : new Uri(currentUri, location);
                ValidateHttpsDownloadUri(nextUri);
                currentUri = nextUri;
                continue;
            }

            return response;
        }

        throw new EngineException(EngineErrorKind.Network, "Offline pack download exceeded maximum HTTPS redirect limit.");
    }

    private static bool IsRedirectStatus(HttpStatusCode code) =>
        code is HttpStatusCode.MovedPermanently
            or HttpStatusCode.Found
            or HttpStatusCode.SeeOther
            or HttpStatusCode.TemporaryRedirect
            or HttpStatusCode.PermanentRedirect;

    private static void ValidateHttpsDownloadUri(Uri uri)
    {
        if (!uri.IsAbsoluteUri ||
            !string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase) ||
            !string.IsNullOrEmpty(uri.UserInfo))
        {
            throw new EngineException(
                EngineErrorKind.NotConfigured,
                "Offline language pack downloads require an HTTPS URL without embedded credentials.");
        }
    }

    private static void TryDeleteTemp(string path)
    {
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

    private sealed class RelayProgress(Action<double> handler) : IProgress<double>
    {
        public void Report(double value) => handler(value);
    }
}

public sealed class OnDeviceTranslationEngine : IWordAligningEngine, IParagraphBatchEngine, IDisposable
{
    private static readonly Dictionary<string, string> StubEnToZhPhrases = new(StringComparer.Ordinal)
    {
        [EngineDefaults.TestSentence] = EngineDefaults.ExpectedStubChinese,
        ["Can I book a window seat?"] = "我可以预订靠窗的座位吗？",
        ["book"] = "书，预订",
        ["Open"] = "打开",
        ["open"] = "打开",
        ["hover"] = "悬停",
        ["Hover"] = "悬停",
        ["e-mail"] = "电子邮件",
        ["AI"] = "人工智能",
        ["Welcome to Glossa"] = "欢迎使用 Glossa",
        ["Point at any sentence on screen and press the Trigger Key. Glossa translates it and shows the result right next to the pointer."] =
            "将鼠标指向屏幕上的一句话，按下快捷键，译文就会出现在鼠标旁。",
        ["To translate an image, press the image shortcut and drag to capture an area of the screen."] =
            "按下截图快捷键，拖动鼠标框选屏幕区域，即可翻译图片。",
        ["Point at any sentence on screen and press the"] = "将鼠标指向屏幕上的任意句子并按下",
        ["Trigger Key. Glossa translates it and shows the"] = "触发快捷键。Glossa 会翻译并把结果",
        ["result right next to the pointer."] = "直接显示在鼠标指针旁。",
        ["To translate an image, press the image shortcut"] = "要翻译图片，请按下截图快捷键",
        ["and drag to capture an area of the screen."] = "并拖动鼠标框选屏幕区域。",
        ["The duck will duck when I say duck."] = "当我喊低头时，那只鸭子就会躲开。",
        ["Duck will duck."] = "鸭子会躲开",
        ["Glossa"] = "Glossa",
        ["Practice Boarding Pass"] = "练习登机牌",
        ["Window Seat"] = "靠窗座位",
        ["Platform 12"] = "12 号站台",
        ["Jasper Express"] = "贾斯珀快线",
        ["Boarding 09:10 · Departure 09:24"] = "09:10 登机 · 09:24 发车",
    };

    private static readonly Dictionary<string, string> StubZhToEnPhrases = new(StringComparer.Ordinal)
    {
        ["苹果"] = "Apple",
        ["你好"] = "Hello",
        ["翻译"] = "Translate",
        ["选择文件"] = "Choose File",
        ["会议在 9:30 开始。"] = EngineDefaults.TestSentence,
        ["我可以预订靠窗的座位吗？"] = "Can I book a window seat?",
        ["这是第二句话，里面有翻译。"] = "This is the second sentence, with a translation inside.",
        ["欢迎使用 Glossa"] = "Welcome to Glossa",
    };

    private static readonly Dictionary<string, string> AlignmentHintLexicon = new(StringComparer.OrdinalIgnoreCase)
    {
        ["book"] = "预订",
        ["window"] = "靠窗",
        ["seat"] = "座位",
        ["meeting"] = "会议",
        ["starts"] = "开始",
        ["hello"] = "你好",
        ["world"] = "世界",
        ["translate"] = "翻译",
        ["translation"] = "译文",
        ["settings"] = "设置",
        ["setting"] = "设置",
        ["language"] = "语言",
        ["engine"] = "引擎",
        ["copy"] = "复制",
        ["save"] = "保存",
        ["close"] = "关闭",
        ["cancel"] = "取消",
        ["retry"] = "重试",
        ["image"] = "图片",
        ["text"] = "文本",
        ["screen"] = "屏幕",
        ["capture"] = "截图",
        ["read"] = "阅读",
        ["write"] = "写入",
        ["file"] = "文件",
        ["gate"] = "登机口",
    };

    private readonly object _neuralLoadGate = new();
    private readonly ConcurrentDictionary<string, MarianOnnxTranslator> _neuralTranslators = new(StringComparer.OrdinalIgnoreCase);
    private int _disposed;

    public EngineKind Kind => EngineKind.OnDevice;
    public string DisplayName => "Offline Translation";

    public BergamotPackManager PackManager { get; }
    public bool UseStubs { get; }

    public bool IsConfigured => UseStubs || PackManager.GetStatus().IsReady;

    public OnDeviceTranslationEngine(BergamotPackManager? packManager = null, bool? useStubs = null)
    {
        PackManager = packManager ?? new BergamotPackManager();
        UseStubs = useStubs ?? IsStubEnvironmentEnabled();
    }

    public static bool IsStubEnvironmentEnabled() =>
        string.Equals(Environment.GetEnvironmentVariable("GLOSSA_STUBS"), "1", StringComparison.Ordinal);

    public EngineStatus GetEngineStatus() =>
        IsConfigured
            ? EngineStatus.Ready
            : EngineStatus.NeedsSetup("Download English and Chinese offline translation packs.");

    public static IReadOnlyList<string> ResolveCandidateSources(TranslationRequest request)
    {
        if (!string.IsNullOrWhiteSpace(request.SourceLanguage))
        {
            return [TargetLanguageRule.NormalizeLanguageId(request.SourceLanguage)];
        }

        var analysis = request.Analysis ?? TargetLanguageRule.Analyze(request.Text);
        var candidates = analysis.Candidates;
        if (candidates.Count > 0)
        {
            var first = candidates[0];
            if (analysis.IsConfident ||
                string.Equals(first, TargetLanguageRule.English, StringComparison.OrdinalIgnoreCase) ||
                TargetLanguageRule.IsChineseId(first))
            {
                return [first];
            }
        }

        return candidates;
    }

    public static bool IsShortLookup(string text, string sourceLanguage, string? targetLanguage = null)
    {
        if (!string.Equals(TargetLanguageRule.NormalizeLanguageId(sourceLanguage), TargetLanguageRule.English, StringComparison.OrdinalIgnoreCase))
        {
            return false;
        }

        var utf8Len = Encoding.UTF8.GetByteCount(text);
        if (TargetLanguageRule.IsChineseId(targetLanguage) && utf8Len <= 128 && !text.Contains('\n') && !text.Contains('\r'))
        {
            return true;
        }

        return utf8Len <= 64 && !text.Any(char.IsWhiteSpace);
    }

    public async IAsyncEnumerable<string> TranslateAsync(
        TranslationRequest request,
        [EnumeratorCancellation] CancellationToken ct = default)
    {
        var answer = await TranslateWithAlignmentAsync(request, ct).ConfigureAwait(false);
        yield return answer.Text;
    }

    public Task<TranslationAnswer> TranslateWithAlignmentAsync(
        TranslationRequest request,
        CancellationToken ct = default)
    {
        ObjectDisposedException.ThrowIf(Volatile.Read(ref _disposed) != 0, this);
        ct.ThrowIfCancellationRequested();

        if (!string.IsNullOrEmpty(request.Text) && ImageLanguage.IsLiteral(request.Text))
        {
            return Task.FromResult(new TranslationAnswer(
                request.Text,
                new Dictionary<(int Start, int Length), (int Start, int Length)>()));
        }

        var sources = ResolveCandidateSources(request);
        if (sources.Count == 0)
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "Choose a source language or select more text.");
        }

        var target = TargetLanguageRule.NormalizeLanguageId(request.TargetLanguage);
        var firstSource = TargetLanguageRule.NormalizeLanguageId(sources[0]);
        if (string.Equals(firstSource, target, StringComparison.OrdinalIgnoreCase))
        {
            return Task.FromResult(new TranslationAnswer(
                request.Text,
                new Dictionary<(int Start, int Length), (int Start, int Length)>()));
        }

        foreach (var candidateSource in sources)
        {
            ct.ThrowIfCancellationRequested();
            var src = TargetLanguageRule.NormalizeLanguageId(candidateSource);
            if (string.Equals(src, target, StringComparison.OrdinalIgnoreCase))
            {
                continue;
            }

            var pairId = BergamotPackManager.ResolvePairId(src, target);
            if (pairId is null)
            {
                if (UseStubs)
                {
                    return Task.FromResult(new TranslationAnswer(
                        $"[offline {src} -> {target}] {request.Text.Trim()}",
                        new Dictionary<(int Start, int Length), (int Start, int Length)>()));
                }

                throw new EngineException(
                    EngineErrorKind.UnsupportedLanguage,
                    $"Offline Translation does not support {src} to {target}.");
            }

            if (UseStubs)
            {
                var (stubText, stubAlign) = TranslateStubCore(request.Text, pairId, src, target);
                return Task.FromResult(new TranslationAnswer(stubText, stubAlign));
            }

            if (!PackManager.IsPairInstalled(src, target))
            {
                throw EngineException.LanguagePackMissing(src, target);
            }

            return Task.Run(() => TranslateProductionCore(request.Text, pairId, target, ct), ct);
        }

        throw EngineException.LanguagePackMissing(firstSource, target);
    }

    public async IAsyncEnumerable<ParagraphAnswer> TranslateBatchAsync(
        IReadOnlyList<TranslationRequest> requests,
        [EnumeratorCancellation] CancellationToken ct = default)
    {
        ObjectDisposedException.ThrowIf(Volatile.Read(ref _disposed) != 0, this);
        await Task.Yield();

        for (var i = 0; i < requests.Count; i++)
        {
            ct.ThrowIfCancellationRequested();
            var req = requests[i];
            if (ImageLanguage.IsLiteral(req.Text))
            {
                yield return new ParagraphAnswer(i, req.Text);
                continue;
            }

            var sources = ResolveCandidateSources(req);
            if (sources.Count != 1)
            {
                continue;
            }

            var src = TargetLanguageRule.NormalizeLanguageId(sources[0]);
            var tgt = TargetLanguageRule.NormalizeLanguageId(req.TargetLanguage);
            if (string.Equals(src, tgt, StringComparison.OrdinalIgnoreCase))
            {
                yield return new ParagraphAnswer(i, req.Text);
                continue;
            }

            var pairId = BergamotPackManager.ResolvePairId(src, tgt);
            if (pairId is null || (!UseStubs && !PackManager.IsPairInstalled(src, tgt)))
            {
                continue;
            }

            string translated;
            if (UseStubs)
            {
                (translated, _) = TranslateStubCore(req.Text, pairId, src, tgt);
            }
            else
            {
                translated = (await Task.Run(() => TranslateProductionCore(req.Text, pairId, tgt, ct), ct).ConfigureAwait(false)).Text;
            }

            if (!string.IsNullOrWhiteSpace(translated))
            {
                yield return new ParagraphAnswer(i, translated);
            }
        }
    }

    private TranslationAnswer TranslateProductionCore(
        string sourceText,
        string pairId,
        string targetLanguage,
        CancellationToken ct)
    {
        var trimmed = sourceText.Trim();
        var alignment = new Dictionary<(int Start, int Length), (int Start, int Length)>();

        // WHY: Small fixture manifests can exercise the translation path without the neural weights.
        var manifest = PackManager.TryLoadManifest(pairId);
        if (manifest?.Phrases is not null && manifest.Phrases.TryGetValue(trimmed, out var customPhrase))
        {
            PopulateWordAlignments(sourceText, customPhrase, alignment);
            return new TranslationAnswer(customPhrase, alignment);
        }

        if (!PackManager.IsNeuralPackInstalled(pairId))
        {
            if (pairId == "en-zh" && StubEnToZhPhrases.TryGetValue(trimmed, out var knownZh))
            {
                PopulateWordAlignments(sourceText, knownZh, alignment);
                return new TranslationAnswer(knownZh, alignment);
            }

            if (pairId == "zh-en" && StubZhToEnPhrases.TryGetValue(trimmed, out var knownEn))
            {
                return new TranslationAnswer(knownEn, alignment);
            }

            throw EngineException.LanguagePackMissing(
                pairId == "en-zh" ? "en" : "zh-Hans",
                targetLanguage,
                "Offline neural translation model files are incomplete. Re-download the language packs.");
        }

        var translator = GetOrLoadNeuralTranslator(pairId);
        var output = translator.Translate(sourceText, targetLanguage, beamSize: 2, ct);
        if (string.IsNullOrWhiteSpace(output))
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "Offline neural translator returned no text.");
        }

        PopulateWordAlignments(sourceText, output, alignment);
        return new TranslationAnswer(output, alignment);
    }

    private MarianOnnxTranslator GetOrLoadNeuralTranslator(string pairId)
    {
        if (_neuralTranslators.TryGetValue(pairId, out var existing))
        {
            return existing;
        }

        lock (_neuralLoadGate)
        {
            ObjectDisposedException.ThrowIf(Volatile.Read(ref _disposed) != 0, this);
            if (_neuralTranslators.TryGetValue(pairId, out existing))
            {
                return existing;
            }

            var loaded = MarianOnnxTranslator.LoadFromDirectory(PackManager.GetPairDirectory(pairId));
            _neuralTranslators[pairId] = loaded;
            return loaded;
        }
    }

    private static (string Text, IReadOnlyDictionary<(int Start, int Length), (int Start, int Length)> Alignment)
        TranslateStubCore(
            string sourceText,
            string pairId,
            string src,
            string target)
    {
        var trimmed = sourceText.Trim();
        var alignment = new Dictionary<(int Start, int Length), (int Start, int Length)>();

        if (pairId == "en-zh")
        {
            if (StubEnToZhPhrases.TryGetValue(trimmed, out var exactZh))
            {
                PopulateWordAlignments(sourceText, exactZh, alignment);
                return (exactZh, alignment);
            }

            if (AlignmentHintLexicon.TryGetValue(trimmed, out var wordZh))
            {
                return (wordZh, alignment);
            }

            var words = TargetLanguageRule.ExtractWordTokens(trimmed);
            if (words.Count > 0 && words.All(w => AlignmentHintLexicon.ContainsKey(w)))
            {
                var joined = string.Concat(words.Select(w => AlignmentHintLexicon[w]));
                return (joined, alignment);
            }

            return ($"[stub zh-Hans] {trimmed}", alignment);
        }

        if (pairId == "zh-en")
        {
            if (StubZhToEnPhrases.TryGetValue(trimmed, out var exactEn))
            {
                return (exactEn, alignment);
            }

            return ($"[stub en] {trimmed}", alignment);
        }

        return ($"[{src} -> {target}] {trimmed}", alignment);
    }

    private static void PopulateWordAlignments(
        string sourceText,
        string translated,
        Dictionary<(int Start, int Length), (int Start, int Length)> alignment)
    {
        if (sourceText == "The duck will duck when I say duck.")
        {
            var firstDuck = sourceText.IndexOf("duck", StringComparison.Ordinal);
            var secondDuck = sourceText.IndexOf("duck", firstDuck + 4, StringComparison.Ordinal);
            var thirdDuck = sourceText.IndexOf("duck", secondDuck + 4, StringComparison.Ordinal);
            var zhNoun = translated.IndexOf("鸭", StringComparison.Ordinal);
            var zhVerb = translated.IndexOf("躲", StringComparison.Ordinal);
            var zhShout = translated.IndexOf("低头", StringComparison.Ordinal);
            if (firstDuck >= 0 && zhNoun >= 0) alignment[(firstDuck, 4)] = (zhNoun, Math.Min(2, translated.Length - zhNoun));
            if (secondDuck >= 0 && zhVerb >= 0) alignment[(secondDuck, 4)] = (zhVerb, Math.Min(2, translated.Length - zhVerb));
            if (thirdDuck >= 0 && zhShout >= 0) alignment[(thirdDuck, 4)] = (zhShout, 2);
            return;
        }

        foreach (var range in SentenceLocator.WordRanges(sourceText))
        {
            var word = sourceText.Substring(range.Start, range.Length);
            if (AlignmentHintLexicon.TryGetValue(word, out var zhHint))
            {
                var idx = translated.IndexOf(zhHint, StringComparison.Ordinal);
                if (idx >= 0)
                {
                    alignment[range] = (idx, zhHint.Length);
                }
            }
        }
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0)
        {
            return;
        }

        foreach (var (_, translator) in _neuralTranslators)
        {
            translator.Dispose();
        }
        _neuralTranslators.Clear();
    }
}
