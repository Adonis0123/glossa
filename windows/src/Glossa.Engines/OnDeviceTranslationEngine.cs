using System.Collections.Concurrent;
using System.Net;
using System.Runtime.CompilerServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Threading.Channels;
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
        ["Welcome to Keyling"] = "欢迎使用 Keyling",
        ["Point at any sentence on screen and press the Trigger Key. Keyling translates it and shows the result right next to the pointer."] =
            "将鼠标指向屏幕上的一句话，按下快捷键，译文就会出现在鼠标旁。",
        ["To translate an image, press the image shortcut and drag to capture an area of the screen."] =
            "按下截图快捷键，拖动鼠标框选屏幕区域，即可翻译图片。",
        ["Point at any sentence on screen and press the"] = "将鼠标指向屏幕上的任意句子并按下",
        ["Trigger Key. Keyling translates it and shows the"] = "触发快捷键。Keyling 会翻译并把结果",
        ["result right next to the pointer."] = "直接显示在鼠标指针旁。",
        ["To translate an image, press the image shortcut"] = "要翻译图片，请按下截图快捷键",
        ["and drag to capture an area of the screen."] = "并拖动鼠标框选屏幕区域。",
        ["The duck will duck when I say duck."] = "当我喊低头时，那只鸭子就会躲开。",
        ["Duck will duck."] = "鸭子会躲开",
        ["Keyling"] = "Keyling",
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
        ["欢迎使用 Keyling"] = "Welcome to Keyling",
    };

    private static readonly Dictionary<string, string> AlignmentHintLexicon = new(StringComparer.OrdinalIgnoreCase)
    {
        ["book"] = "预订",
        ["window"] = "靠窗",
        ["seat"] = "座位",
        ["meeting"] = "会议",
        ["starts"] = "开始",
        ["start"] = "开始",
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
        ["opportunity"] = "机会",
        ["worth"] = "值得",
        ["confidence"] = "信心",
        ["move"] = "行动",
        ["trade"] = "交易",
        ["trades"] = "交易",
        ["trading"] = "交易",
        ["superpower"] = "超能力",
        ["power"] = "动力",
        ["system"] = "系统",
        ["systems"] = "系统",
        ["network"] = "网络",
        ["document"] = "文档",
        ["documents"] = "文档",
        ["computer"] = "计算机",
        ["shortcut"] = "快捷键",
        ["paragraph"] = "段落",
        ["sentence"] = "句子",
        ["code"] = "代码",
        ["error"] = "错误",
        ["update"] = "更新",
        ["download"] = "下载",
        ["account"] = "账号",
        ["key"] = "密钥",
        ["model"] = "模型",
        ["models"] = "模型",
        ["fast"] = "快速",
        ["speed"] = "速度",
        ["quality"] = "质量",
        ["search"] = "搜索",
        ["open"] = "打开",
        ["edit"] = "编辑",
        ["delete"] = "删除",
        ["remove"] = "移除",
        ["select"] = "选择",
        ["selection"] = "选区",
        ["click"] = "点击",
        ["press"] = "按下",
        ["hover"] = "悬停",
        ["voice"] = "语音",
        ["offline"] = "离线",
        ["online"] = "在线",
        ["default"] = "默认",
        ["privacy"] = "隐私",
        ["history"] = "历史",
        ["clipboard"] = "剪贴板",
    };

    // WHY: High-frequency polysemous or verb-coerced English terms where isolated MarianMT omits key senses.
    private static readonly Dictionary<string, string> OfflineTermGlossaryEnToZh = new(StringComparer.OrdinalIgnoreCase)
    {
        ["superpower"] = "大幅增强，注入强大动力；超能力，超级大国",
        ["leverage"] = "充分利用，撬动；杠杆",
        ["ship"] = "发布，交付；运输，船",
        ["book"] = "预订；书，账册",
        ["trade"] = "交易，买卖；行业",
        ["trades"] = "交易，买卖",
        ["move"] = "行动，举措；移动",
        ["opportunity"] = "机会，良机",
        ["confidence"] = "信心，把握；信任",
        ["prompt"] = "提示词；促使；迅速的",
        ["token"] = "词元，令牌；象征",
        ["stream"] = "流式传输；数据流，溪流",
        ["handle"] = "处理；句柄，把手",
        ["commit"] = "提交；承诺，投入",
        ["branch"] = "分支；分部",
        ["merge"] = "合并，融合",
        ["stage"] = "暂存；阶段，舞台",
        ["stash"] = "暂存藏匿；储藏",
        ["issue"] = "问题，议题；发行",
        ["run"] = "运行，执行；奔跑",
        ["build"] = "构建，编译；建造",
    };

    // WHY: Isolated MarianMT mangles or returns empty for common short capitalized UI labels ("Home", "Premium", "Post"); exact glossary hits are both higher quality and instant.
    private static readonly Dictionary<string, string> OfflineUiGlossaryEnToZh = new(StringComparer.OrdinalIgnoreCase)
    {
        ["Home"] = "主页",
        ["Explore"] = "探索",
        ["Notifications"] = "通知",
        ["Push notification"] = "推送通知",
        ["Push notifications"] = "推送通知",
        ["Pull request"] = "合并请求",
        ["Pull requests"] = "合并请求",
        ["Window seat"] = "靠窗座位",
        ["Window seats"] = "靠窗座位",
        ["Messages"] = "消息",
        ["Chat"] = "聊天",
        ["Calls"] = "通话",
        ["Money"] = "资金",
        ["History"] = "历史记录",
        ["Creator Studio"] = "创作者工作室",
        ["Articles"] = "文章",
        ["Premium"] = "会员",
        ["Profile"] = "个人资料",
        ["More"] = "更多",
        ["Post"] = "发布",
        ["Follow"] = "关注",
        ["Following"] = "正在关注",
        ["Followers"] = "关注者",
        ["Bookmarks"] = "书签",
        ["Lists"] = "列表",
        ["Communities"] = "社区",
        ["Search"] = "搜索",
        ["Settings"] = "设置",
        ["Show more"] = "显示更多",
        ["Show less"] = "收起",
        ["Relevant people"] = "相关用户",
        ["What's happening"] = "正在发生",
        ["Who to follow"] = "推荐关注",
        ["Trending"] = "趋势",
        ["Share"] = "分享",
        ["Reply"] = "回复",
        ["Repost"] = "转发",
        ["Like"] = "点赞",
        ["Save"] = "保存",
        ["Cancel"] = "取消",
        ["Confirm"] = "确认",
        ["Delete"] = "删除",
        ["Edit"] = "编辑",
        ["Copy"] = "复制",
        ["Close"] = "关闭",
        ["Sign in"] = "登录",
        ["Sign up"] = "注册",
        ["Log in"] = "登录",
        ["Log out"] = "退出登录",
        ["Subscribe"] = "订阅",
        ["Download"] = "下载",
        ["Upload"] = "上传",
        ["Refresh"] = "刷新",
        ["Retry"] = "重试",
        ["Back"] = "返回",
        ["Next"] = "下一步",
        ["Done"] = "完成",
        ["Submit"] = "提交",
        ["Apply"] = "应用",
        ["Reset"] = "重置",
        ["Clear"] = "清除",
        ["Filter"] = "筛选",
        ["Sort"] = "排序",
        ["Terms of Service"] = "服务条款",
        ["Privacy Policy"] = "隐私政策",
        ["Cookie Policy"] = "Cookie 政策",
        ["Accessibility"] = "无障碍",
        ["Ads info"] = "广告信息",
    };

    private readonly object _neuralLoadGate = new();
    private readonly ConcurrentDictionary<string, MarianOnnxTranslator> _neuralTranslators = new(StringComparer.OrdinalIgnoreCase);
    private int _warmupStarted;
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

    public void WarmupInBackground()
    {
        if (UseStubs || Volatile.Read(ref _disposed) != 0)
        {
            return;
        }

        if (Interlocked.CompareExchange(ref _warmupStarted, 1, 0) != 0)
        {
            return;
        }

        _ = Task.Run(() =>
        {
            if (Volatile.Read(ref _disposed) != 0)
            {
                return;
            }

            try
            {
                // WHY: Pre-warm only the primary en-zh pair to cut startup RAM in half while keeping English lookups instant.
                if (PackManager.IsNeuralPackInstalled("en-zh"))
                {
                    var loaded = GetOrLoadNeuralTranslator("en-zh");
                    _ = loaded.Translate("Open", "zh-Hans", beamSize: 1);
                }
            }
            catch
            {
            }
        });
    }

    public async IAsyncEnumerable<string> TranslateAsync(
        TranslationRequest request,
        [EnumeratorCancellation] CancellationToken ct = default)
    {
        ObjectDisposedException.ThrowIf(Volatile.Read(ref _disposed) != 0, this);
        ct.ThrowIfCancellationRequested();

        if (UseStubs || request.IsTermLookup || (!string.IsNullOrEmpty(request.Text) && ImageLanguage.IsLiteral(request.Text)))
        {
            var single = await TranslateWithAlignmentAsync(request, ct).ConfigureAwait(false);
            yield return single.Text;
            yield break;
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
            yield return request.Text;
            yield break;
        }

        string? matchedPairId = null;
        string? matchedSrc = null;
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
                throw new EngineException(
                    EngineErrorKind.UnsupportedLanguage,
                    $"Offline Translation does not support {src} to {target}.");
            }

            if (!PackManager.IsPairInstalled(src, target))
            {
                throw EngineException.LanguagePackMissing(src, target);
            }

            matchedPairId = pairId;
            matchedSrc = src;
            break;
        }

        if (matchedPairId is null || matchedSrc is null)
        {
            throw EngineException.LanguagePackMissing(firstSource, target);
        }

        if (TryResolveFastOfflineAnswer(request, matchedPairId, out var fastAnswer))
        {
            yield return fastAnswer;
            yield break;
        }

        if (!PackManager.IsNeuralPackInstalled(matchedPairId))
        {
            var fallbackAns = await Task.Run(() => TranslateProductionCore(request, matchedPairId, target, ct), ct).ConfigureAwait(false);
            yield return fallbackAns.Text;
            yield break;
        }

        // WHY: Stream multi-sentence offline translations sentence-by-sentence so the first sentence renders immediately.
        var channel = System.Threading.Channels.Channel.CreateUnbounded<string>();
        var producer = Task.Run(() =>
        {
            try
            {
                var translator = GetOrLoadNeuralTranslator(matchedPairId);
                var emittedAny = false;
                foreach (var piece in translator.TranslateStreaming(request.Text, target, beamSize: 0, ct))
                {
                    ct.ThrowIfCancellationRequested();
                    if (!string.IsNullOrEmpty(piece))
                    {
                        if (!string.IsNullOrWhiteSpace(piece)) emittedAny = true;
                        channel.Writer.TryWrite(piece);
                    }
                }

                if (!emittedAny)
                {
                    throw new EngineException(EngineErrorKind.InvalidResponse, "Offline neural translator returned no text.");
                }

                channel.Writer.TryComplete();
            }
            catch (Exception ex)
            {
                channel.Writer.TryComplete(ex);
            }
        }, CancellationToken.None);

        while (await channel.Reader.WaitToReadAsync(ct).ConfigureAwait(false))
        {
            while (channel.Reader.TryRead(out var piece))
            {
                ct.ThrowIfCancellationRequested();
                yield return piece;
            }
        }

        await producer.ConfigureAwait(false);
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

            return Task.Run(() => TranslateProductionCore(request, pairId, target, ct), ct);
        }

        throw EngineException.LanguagePackMissing(firstSource, target);
    }

    public async IAsyncEnumerable<ParagraphAnswer> TranslateBatchAsync(
        IReadOnlyList<TranslationRequest> requests,
        [EnumeratorCancellation] CancellationToken ct = default)
    {
        ObjectDisposedException.ThrowIf(Volatile.Read(ref _disposed) != 0, this);
        await Task.Yield();

        // WHY: Group unique neural requests by (pairId, targetLanguage) so MarianMT can decode up to 24 paragraphs per ONNX batch and stream answers immediately.
        var neuralGroups = new Dictionary<(string PairId, string Target), Dictionary<string, List<int>>>();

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

            if (UseStubs)
            {
                var (stubText, _) = TranslateStubCore(req.Text, pairId, src, tgt);
                if (!string.IsNullOrWhiteSpace(stubText))
                {
                    yield return new ParagraphAnswer(i, stubText);
                }
                continue;
            }

            // WHY: The image batch groups identical strings. Two term lookups
            // with different sentences must never share that answer.
            if (req.IsTermLookup && !string.IsNullOrWhiteSpace(req.ContextSentence))
            {
                var answer = await TranslateWithAlignmentAsync(req, ct).ConfigureAwait(false);
                yield return new ParagraphAnswer(i, answer.Text);
                continue;
            }

            if (TryResolveFastOfflineAnswer(req, pairId, out var fastAnswer))
            {
                yield return new ParagraphAnswer(i, fastAnswer);
                continue;
            }

            if (!PackManager.IsNeuralPackInstalled(pairId))
            {
                var fallbackAnswer = TranslateProductionCore(req, pairId, tgt, ct).Text;
                if (!string.IsNullOrWhiteSpace(fallbackAnswer))
                {
                    yield return new ParagraphAnswer(i, fallbackAnswer);
                }
                continue;
            }

            var groupKey = (pairId, tgt);
            if (!neuralGroups.TryGetValue(groupKey, out var textMap))
            {
                textMap = new Dictionary<string, List<int>>(StringComparer.Ordinal);
                neuralGroups[groupKey] = textMap;
            }

            if (!textMap.TryGetValue(req.Text, out var indices))
            {
                indices = [];
                textMap[req.Text] = indices;
            }

            indices.Add(i);
        }

        if (neuralGroups.Count == 0)
        {
            yield break;
        }

        var channel = Channel.CreateUnbounded<ParagraphAnswer>();
        var producer = Task.Run(() =>
        {
            try
            {
                foreach (var ((pairId, tgt), textMap) in neuralGroups)
                {
                    ct.ThrowIfCancellationRequested();
                    var translator = GetOrLoadNeuralTranslator(pairId);
                    var uniqueList = new List<(int Key, string Text)>(textMap.Count);
                    var indexFanout = new List<List<int>>(textMap.Count);
                    var key = 0;
                    foreach (var (text, indices) in textMap)
                    {
                        uniqueList.Add((key++, text));
                        indexFanout.Add(indices);
                    }

                    translator.TranslateBatchGreedy(
                        uniqueList,
                        tgt,
                        (completedKey, translated) =>
                        {
                            if (string.IsNullOrWhiteSpace(translated))
                            {
                                return;
                            }

                            foreach (var origIdx in indexFanout[completedKey])
                            {
                                channel.Writer.TryWrite(new ParagraphAnswer(origIdx, translated));
                            }
                        },
                        ct);
                }

                channel.Writer.TryComplete();
            }
            catch (Exception ex)
            {
                channel.Writer.TryComplete(ex);
            }
        }, ct);

        await foreach (var answer in channel.Reader.ReadAllAsync(ct).ConfigureAwait(false))
        {
            yield return answer;
        }

        await producer.ConfigureAwait(false);
    }

    private bool TryResolveFastOfflineAnswer(TranslationRequest request, string pairId, out string answer)
    {
        var trimmed = request.Text.Trim();
        var manifest = PackManager.TryLoadManifest(pairId);
        if (manifest?.Phrases is not null && manifest.Phrases.TryGetValue(trimmed, out var customPhrase))
        {
            answer = customPhrase;
            return true;
        }

        if (pairId == "en-zh" &&
            string.Equals(TargetLanguageRule.NormalizeLanguageId(request.TargetLanguage), "zh-Hans", StringComparison.OrdinalIgnoreCase))
        {
            if (request.IsTermLookup && OfflineTermGlossaryEnToZh.TryGetValue(trimmed, out var glossaryEntry))
            {
                answer = glossaryEntry;
                return true;
            }

            // WHY: F4 marks short labels as terms. "Home" in a full sentence
            // should not assume the navigation meaning of a standalone label.
            if (string.IsNullOrWhiteSpace(request.ContextSentence) && OfflineUiGlossaryEnToZh.TryGetValue(trimmed, out var uiEntry))
            {
                answer = uiEntry;
                return true;
            }
        }

        answer = string.Empty;
        return false;
    }

    private static (int Start, int Length)? UniqueWord(string context, string term)
    {
        var ranges = SentenceLocator.WordRanges(context);
        if (ranges.Count < 2) return null;
        (int Start, int Length)? match = null;
        foreach (var range in ranges)
        {
            if (!context.AsSpan(range.Start, range.Length).Equals(term, StringComparison.OrdinalIgnoreCase)) continue;
            if (match is not null) return null;
            match = range;
        }
        return match;
    }

    private TranslationAnswer TranslateProductionCore(
        TranslationRequest request, string pairId, string targetLanguage, CancellationToken ct)
    {
        if (pairId == "en-zh" && request.IsTermLookup && !request.IsWriting &&
            request.ContextSentence is { Length: > 0 and <= 400 } context &&
            UniqueWord(context, request.Text.Trim()) is { } match && PackManager.IsNeuralPackInstalled(pairId))
        {
            ct.ThrowIfCancellationRequested();
            var sentence = TranslateText(new(context, request.SourceLanguage, targetLanguage), pairId, targetLanguage, ct);
            if (sentence.Alignment?.TryGetValue(match, out var hit) == true)
                return new TranslationAnswer(sentence.Text.Substring(hit.Start, hit.Length), new Dictionary<(int, int), (int, int)>());
        }
        return TranslateText(request, pairId, targetLanguage, ct);
    }

    private TranslationAnswer TranslateText(
        TranslationRequest request, string pairId, string targetLanguage, CancellationToken ct)
    {
        var sourceText = request.Text;
        var isTermLookup = request.IsTermLookup;
        var trimmed = sourceText.Trim();
        var alignment = new Dictionary<(int Start, int Length), (int Start, int Length)>();

        // WHY: Small fixture manifests and curated glossaries short-circuit neural inference for exact hits.
        if (TryResolveFastOfflineAnswer(request, pairId, out var fastAnswer))
        {
            if (!isTermLookup)
            {
                PopulateWordAlignments(sourceText, fastAnswer, alignment);
            }
            return new TranslationAnswer(fastAnswer, alignment);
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
        var effectiveInput = isTermLookup && IsSentenceInitialCapitalizedWord(trimmed)
            ? trimmed.ToLowerInvariant()
            : sourceText;
        var trace = pairId == "en-zh" && !request.IsWriting && effectiveInput.Length <= 400 &&
                    effectiveInput == sourceText && sourceText.Any(char.IsWhiteSpace)
            ? new MarianWordAlignment(alignment) : null;
        var output = translator.Translate(effectiveInput, targetLanguage, beamSize: 0, ct, trace);
        if (string.IsNullOrWhiteSpace(output) && !isTermLookup && IsSentenceInitialCapitalizedWord(trimmed))
        {
            // WHY: Capitalized single words such as "Premium" can emit EOS immediately in Opus-MT; retry lowercase before failing.
            output = translator.Translate(trimmed.ToLowerInvariant(), targetLanguage, beamSize: 1, ct);
        }

        if (string.IsNullOrWhiteSpace(output))
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "Offline neural translator returned no text.");
        }

        PopulateWordAlignments(sourceText, output, alignment);
        return new TranslationAnswer(output, alignment);
    }

    private static bool IsSentenceInitialCapitalizedWord(string word) =>
        word.Length >= 2 &&
        char.IsAsciiLetterUpper(word[0]) &&
        word.AsSpan(1).ToString().All(static c => char.IsAsciiLetterLower(c) || c == '-');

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
                if (sourceText == "The duck will duck when I say duck.")
                {
                    var firstDuck = sourceText.IndexOf("duck", StringComparison.Ordinal);
                    var secondDuck = sourceText.IndexOf("duck", firstDuck + 4, StringComparison.Ordinal);
                    var thirdDuck = sourceText.IndexOf("duck", secondDuck + 4, StringComparison.Ordinal);
                    var zhNoun = exactZh.IndexOf("鸭", StringComparison.Ordinal);
                    var zhVerb = exactZh.IndexOf("躲", StringComparison.Ordinal);
                    var zhShout = exactZh.IndexOf("低头", StringComparison.Ordinal);
                    if (firstDuck >= 0 && zhNoun >= 0) alignment[(firstDuck, 4)] = (zhNoun, Math.Min(2, exactZh.Length - zhNoun));
                    if (secondDuck >= 0 && zhVerb >= 0) alignment[(secondDuck, 4)] = (zhVerb, Math.Min(2, exactZh.Length - zhVerb));
                    if (thirdDuck >= 0 && zhShout >= 0) alignment[(thirdDuck, 4)] = (zhShout, 2);
                    return (exactZh, alignment);
                }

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

    internal static void PopulateWordAlignments(
        string sourceText,
        string translated,
        Dictionary<(int Start, int Length), (int Start, int Length)> alignment)
    {
        // WHY: A dictionary hit shared by two candidates cannot decide which
        // occurrence owns it. Never let guesses overwrite a measured link.
        var guesses = new Dictionary<(int Start, int Length), (int Start, int Length)>();
        foreach (var range in SentenceLocator.WordRanges(sourceText))
        {
            if (alignment.ContainsKey(range)) continue;
            var word = sourceText.Substring(range.Start, range.Length);
            double relative = (range.Start + range.Length * 0.5) / sourceText.Length;
            if (TryAlignWordInTranslation(word, translated, relative) is not { } hit) continue;
            if (!guesses.TryAdd(hit, range)) guesses[hit] = default;
        }
        foreach (var (hit, range) in guesses)
        {
            if (range.Length > 0 && !alignment.Values.Contains(hit)) alignment[range] = hit;
        }
    }

    private static readonly Dictionary<string, string[]> AlignmentSynsetsEnToZh = new(StringComparer.OrdinalIgnoreCase)
    {
        ["book"] = ["预订", "预定", "订", "书籍", "书", "账册"],
        ["duck"] = ["鸭子", "躲开", "低头"],
        ["change"] = ["更改", "变化", "修改", "改变"],
        ["latest"] = ["最新"],
        ["train"] = ["火车", "列车", "训练"],
        ["window"] = ["靠窗", "窗边", "窗户边", "窗口边", "窗户", "窗口"],
        ["seat"] = ["座位", "席位"],
        ["meeting"] = ["会议", "会面"],
        ["start"] = ["开始", "启动", "出发"],
        ["end"] = ["结束", "终止"],
        ["finish"] = ["完成", "结束"],
        ["see"] = ["看到", "看见", "查看", "参阅"],
        ["take"] = ["把握", "利用", "采取", "拿", "带"],
        ["make"] = ["采取", "做出", "创建", "制作", "使", "让"],
        ["opportunity"] = ["机会", "良机", "机遇"],
        ["worth"] = ["值得", "价值"],
        ["confidence"] = ["自信", "信心", "把握", "信任"],
        ["confident"] = ["自信", "有信心"],
        ["move"] = ["行动", "举措", "移动", "出击"],
        ["superpower"] = ["强化", "增强", "大幅增强", "超能力", "超级大国"],
        ["strengthen"] = ["强化", "加强", "增强"],
        ["enhance"] = ["增强", "提升", "提高"],
        ["improve"] = ["提高", "提升", "改进", "改善"],
        ["boost"] = ["提升", "促进", "增强"],
        ["leverage"] = ["利用", "撬动", "杠杆"],
        ["trade"] = ["交易", "买卖", "贸易"],
        ["market"] = ["市场", "行情"],
        ["price"] = ["价格", "定价", "费用"],
        ["cost"] = ["成本", "开销", "费用"],
        ["free"] = ["免费", "自由", "空闲"],
        ["save"] = ["保存", "节省"],
        ["unsaved"] = ["尚未保存", "未保存"],
        ["restart"] = ["重新启动", "重启"],
        ["computer"] = ["计算机", "电脑"],
        ["distributed"] = ["分布式"],
        ["system"] = ["系统"],
        ["fail"] = ["失效", "失败", "故障"],
        ["failure"] = ["故障", "失败", "失效"],
        ["subtle"] = ["微妙", "细微"],
        ["way"] = ["方式", "方法", "路径"],
        ["network"] = ["网络"],
        ["partition"] = ["分区", "割裂"],
        ["occur"] = ["发生", "出现"],
        ["data"] = ["数据", "资料"],
        ["consistency"] = ["一致性"],
        ["require"] = ["需要", "要求"],
        ["event"] = ["事件", "情况"],
        ["hover"] = ["悬停", "停留", "指向"],
        ["paragraph"] = ["段落"],
        ["sentence"] = ["句子", "语句"],
        ["word"] = ["单词", "词语", "文字"],
        ["press"] = ["按下", "按"],
        ["click"] = ["点击", "单击"],
        ["select"] = ["选择", "选中", "划选"],
        ["selection"] = ["选区", "所选"],
        ["immediately"] = ["立即", "立刻", "马上"],
        ["instant"] = ["即时", "立即"],
        ["fast"] = ["快速", "快"],
        ["speed"] = ["速度"],
        ["quality"] = ["质量", "品质"],
        ["accuracy"] = ["准确度", "准确性", "精确度"],
        ["accurate"] = ["准确", "精确"],
        ["experience"] = ["体验", "经验"],
        ["user"] = ["用户", "使用者"],
        ["translate"] = ["翻译"],
        ["translation"] = ["翻译", "译文"],
        ["original"] = ["原文", "原始"],
        ["source"] = ["源", "原文", "来源"],
        ["target"] = ["目标", "译文"],
        ["language"] = ["语言", "语种"],
        ["engine"] = ["引擎"],
        ["model"] = ["模型"],
        ["offline"] = ["离线", "本地"],
        ["online"] = ["在线", "云端"],
        ["default"] = ["默认"],
        ["setting"] = ["设置", "配置"],
        ["shortcut"] = ["快捷键"],
        ["trigger"] = ["触发", "快捷键"],
        ["key"] = ["密钥", "按键", "关键"],
        ["account"] = ["账号", "账户"],
        ["sign"] = ["登录", "签名"],
        ["login"] = ["登录"],
        ["download"] = ["下载"],
        ["install"] = ["安装"],
        ["update"] = ["更新", "升级"],
        ["version"] = ["版本"],
        ["release"] = ["发布", "版本"],
        ["open"] = ["打开", "开启"],
        ["close"] = ["关闭"],
        ["cancel"] = ["取消"],
        ["retry"] = ["重试"],
        ["copy"] = ["复制"],
        ["paste"] = ["粘贴"],
        ["edit"] = ["编辑", "修改"],
        ["delete"] = ["删除"],
        ["remove"] = ["移除", "删除"],
        ["search"] = ["搜索", "查找"],
        ["find"] = ["查找", "发现", "找到"],
        ["file"] = ["文件"],
        ["folder"] = ["文件夹", "目录"],
        ["document"] = ["文档", "文件"],
        ["page"] = ["页面", "网页"],
        ["browser"] = ["浏览器"],
        ["image"] = ["图片", "图像"],
        ["screen"] = ["屏幕"],
        ["capture"] = ["截图", "捕获", "识别"],
        ["clipboard"] = ["剪贴板"],
        ["privacy"] = ["隐私"],
        ["history"] = ["历史"],
        ["voice"] = ["语音", "声音"],
        ["read"] = ["朗读", "阅读", "读取"],
        ["write"] = ["写入", "编写"],
        ["code"] = ["代码", "编码"],
        ["error"] = ["错误", "报错"],
        ["warning"] = ["警告"],
        ["issue"] = ["问题", "议题"],
        ["bug"] = ["漏洞", "缺陷", "问题"],
        ["fix"] = ["修复", "解决"],
        ["build"] = ["构建", "编译"],
        ["run"] = ["运行", "执行"],
        ["test"] = ["测试"],
        ["commit"] = ["提交"],
        ["branch"] = ["分支"],
        ["merge"] = ["合并"],
        ["request"] = ["请求"],
        ["response"] = ["响应", "返回"],
        ["server"] = ["服务器", "服务端"],
        ["client"] = ["客户端"],
        ["memory"] = ["内存", "记忆"],
        ["cache"] = ["缓存"],
        ["time"] = ["时间", "耗时"],
        ["work"] = ["工作", "运行"],
        ["interrupt"] = ["打断", "中断"],
    };

    private static readonly Dictionary<string, string[]> AlignmentSynsetsZhToEn = new(StringComparer.Ordinal)
    {
        ["会议"] = ["meeting", "conference"],
        ["浏览器"] = ["browser", "browsers"],
        ["打开"] = ["open", "opens", "opened"],
        ["车票"] = ["ticket", "tickets"],
        ["火车"] = ["train", "trains"],
        ["书"] = ["book", "books"],
        ["开始"] = ["starts", "start", "begins", "begin"],
        ["结束"] = ["ends", "end", "finishes", "finish"],
        ["预订"] = ["book", "reserve", "booking"],
        ["靠窗"] = ["window"],
        ["座位"] = ["seat", "seats"],
        ["按下"] = ["press", "pressing"],
        ["快捷键"] = ["shortcut", "hotkey", "trigger"],
        ["翻译"] = ["translate", "translation"],
        ["译文"] = ["translation"],
        ["原文"] = ["original", "source"],
        ["屏幕"] = ["screen", "display"],
        ["句子"] = ["sentence", "sentences"],
        ["段落"] = ["paragraph", "paragraphs"],
        ["工作"] = ["work", "working"],
        ["打断"] = ["interrupting", "interrupt"],
        ["分布式"] = ["distributed"],
        ["系统"] = ["systems", "system"],
        ["网络"] = ["network"],
        ["故障"] = ["failure", "fault", "outage"],
        ["数据"] = ["data"],
        ["一致性"] = ["consistency"],
        ["保持"] = ["maintain", "keep", "require", "requires"],
        ["需要"] = ["require", "requires", "need", "needs"],
        ["保存"] = ["save", "saving"],
        ["文档"] = ["document", "documents"],
        ["文件"] = ["file", "files"],
        ["设置"] = ["settings", "setting"],
        ["下载"] = ["download", "downloading"],
        ["更新"] = ["update", "updates"],
        ["速度"] = ["speed"],
        ["质量"] = ["quality"],
        ["机会"] = ["opportunity"],
        ["交易"] = ["trades", "trade", "trading"],
        ["自信"] = ["confidence", "confident"],
        ["行动"] = ["move", "action", "act"],
        ["强化"] = ["strengthen", "superpower", "enhance", "boost"],
    };

    private static readonly Dictionary<string, string> IrregularEnglishLemmas = new(StringComparer.OrdinalIgnoreCase)
    {
        ["took"] = "take", ["taken"] = "take", ["taking"] = "take",
        ["made"] = "make", ["making"] = "make",
        ["saw"] = "see", ["seen"] = "see", ["seeing"] = "see",
        ["went"] = "go", ["gone"] = "go",
        ["bought"] = "buy", ["brought"] = "bring",
        ["built"] = "build", ["wrote"] = "write", ["written"] = "write",
        ["ran"] = "run", ["running"] = "run",
        ["found"] = "find", ["kept"] = "keep", ["left"] = "leave",
        ["sent"] = "send", ["chose"] = "choose", ["chosen"] = "choose",
        ["broke"] = "break", ["broken"] = "break",
        ["spoke"] = "speak", ["spoken"] = "speak",
        ["paid"] = "pay", ["held"] = "hold", ["told"] = "tell",
        ["sold"] = "sell", ["lost"] = "lose", ["won"] = "win",
        ["began"] = "begin", ["begun"] = "begin",
        ["gave"] = "give", ["given"] = "give", ["got"] = "get", ["gotten"] = "get",
        ["children"] = "child", ["men"] = "man", ["women"] = "woman",
    };

    public static (int Start, int Length)? TryAlignWordInTranslation(
        string word,
        string translated,
        double relativePosition = 0.5)
    {
        if (string.IsNullOrWhiteSpace(word) || string.IsNullOrWhiteSpace(translated))
        {
            return null;
        }

        string trimmed = word.Trim();

        // WHY: Preserved proper nouns, acronyms, numbers, and codes ("IG", "9:30", "F5", "Glossa") align directly by token boundary.
        if (trimmed.Length >= 2 && TryFindBestSubstringMatch(translated, trimmed, requireAsciiWordBoundary: IsAllAscii(trimmed), relativePosition) is { } verbatim)
        {
            return verbatim;
        }

        (int Start, int Length)? best = null;
        double bestDistance = double.PositiveInfinity;
        bool ambiguous = false;
        void Consider(string candidate, bool english)
        {
            if (TryFindBestSubstringMatch(translated, candidate, english, relativePosition) is not { } hit) return;
            double distance = Math.Abs((hit.Start + hit.Length * 0.5) / translated.Length - relativePosition);
            if (best is { } previous)
            {
                // WHY: “订” is inside “预订”. Prefer the complete match there, but
                // use position across distinct occurrences, not dictionary order.
                bool overlap = hit.Start < previous.Start + previous.Length && previous.Start < hit.Start + hit.Length;
                if (overlap && hit.Length <= previous.Length) return;
                if (!overlap && distance >= bestDistance)
                {
                    if (distance == bestDistance) ambiguous = true;
                    return;
                }
            }
            best = hit;
            bestDistance = distance;
            ambiguous = false;
        }

        if (TargetLanguageRule.IsHan(trimmed[0]))
        {
            if (AlignmentSynsetsZhToEn.TryGetValue(trimmed, out var english))
                foreach (var candidate in english) Consider(candidate, true);
        }
        else
        {
            foreach (string lemma in EnumerateEnglishLemmaCandidates(trimmed))
            {
                if (AlignmentSynsetsEnToZh.TryGetValue(lemma, out var chinese))
                    foreach (var candidate in chinese) Consider(candidate, false);
                else if (AlignmentHintLexicon.TryGetValue(lemma, out var hint))
                    Consider(hint, false);
            }
        }

        return ambiguous ? null : best;
    }

    internal static IEnumerable<string> EnumerateEnglishLemmaCandidates(string word)
    {
        yield return word;

        if (IrregularEnglishLemmas.TryGetValue(word, out var irreg))
        {
            yield return irreg;
        }

        if (word.Length > 4 && word.EndsWith("ying", StringComparison.OrdinalIgnoreCase))
        {
            yield return word[..^4] + "ie";
            yield return word[..^3];
        }

        if (word.Length > 4 && word.EndsWith("ing", StringComparison.OrdinalIgnoreCase))
        {
            var stem = word[..^3];
            yield return stem;
            yield return stem + "e";
            if (stem.Length >= 3 && stem[^1] == stem[^2])
            {
                yield return stem[..^1];
            }
        }

        if (word.Length > 4 && word.EndsWith("ied", StringComparison.OrdinalIgnoreCase))
        {
            yield return word[..^3] + "y";
        }

        if (word.Length > 3 && word.EndsWith("ed", StringComparison.OrdinalIgnoreCase))
        {
            var stem = word[..^2];
            yield return stem;
            yield return word[..^1];
            if (stem.Length >= 3 && stem[^1] == stem[^2])
            {
                yield return stem[..^1];
            }
        }

        if (word.Length > 4 && word.EndsWith("ies", StringComparison.OrdinalIgnoreCase))
        {
            yield return word[..^3] + "y";
        }

        if (word.Length > 4 && word.EndsWith("ves", StringComparison.OrdinalIgnoreCase))
        {
            yield return word[..^3] + "f";
            yield return word[..^3] + "fe";
        }

        if (word.Length > 4 && word.EndsWith("ly", StringComparison.OrdinalIgnoreCase))
        {
            yield return word[..^2];
        }

        if (word.Length > 4 && word.EndsWith("er", StringComparison.OrdinalIgnoreCase))
        {
            var stem = word[..^2];
            yield return stem;
            yield return word[..^1];
            if (stem.Length >= 3 && stem[^1] == stem[^2]) yield return stem[..^1];
        }

        if (word.Length > 5 && word.EndsWith("est", StringComparison.OrdinalIgnoreCase))
        {
            var stem = word[..^3];
            yield return stem;
            yield return stem + "e";
        }

        if (word.Length > 3 && word.EndsWith("es", StringComparison.OrdinalIgnoreCase))
        {
            yield return word[..^2];
        }

        if (word.Length > 2 && (word[^1] is 's' or 'S'))
        {
            yield return word[..^1];
        }
    }

    private static (int Start, int Length)? TryFindBestSubstringMatch(
        string text,
        string needle,
        bool requireAsciiWordBoundary,
        double relativePosition)
    {
        if (string.IsNullOrEmpty(needle) || needle.Length > text.Length)
        {
            return null;
        }

        var comparison = requireAsciiWordBoundary ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal;
        int bestStart = -1;
        bool ambiguous = false;
        double bestDistance = double.PositiveInfinity;
        int searchFrom = 0;

        while (searchFrom <= text.Length - needle.Length)
        {
            int idx = text.IndexOf(needle, searchFrom, comparison);
            if (idx < 0)
            {
                break;
            }

            bool boundaryOk = true;
            if (requireAsciiWordBoundary)
            {
                bool leftWord = idx > 0 && char.IsAsciiLetterOrDigit(text[idx - 1]);
                int after = idx + needle.Length;
                bool rightWord = after < text.Length && char.IsAsciiLetterOrDigit(text[after]);
                boundaryOk = !leftWord && !rightWord;
            }

            if (boundaryOk)
            {
                double candRel = (idx + needle.Length * 0.5) / Math.Max(1, text.Length);
                double dist = Math.Abs(candRel - relativePosition);
                if (Math.Abs(dist - bestDistance) < 1e-12)
                {
                    ambiguous = true;
                }
                else if (dist < bestDistance)
                {
                    bestDistance = dist;
                    bestStart = idx;
                    ambiguous = false;
                }
            }

            searchFrom = idx + 1;
        }

        return bestStart >= 0 && !ambiguous ? (bestStart, needle.Length) : null;
    }

    private static bool IsAllAscii(string s)
    {
        foreach (char c in s)
        {
            if (c > 0x7F) return false;
        }
        return true;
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
