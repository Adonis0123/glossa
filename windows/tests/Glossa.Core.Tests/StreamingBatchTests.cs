using System.Runtime.CompilerServices;
using Glossa.Core;
using Xunit;

namespace Glossa.Core.Tests;

public sealed class StreamingBatchTests
{
    [Fact]
    public void IncrementalJsonObjectScanner_EmitsCompleteItemsAcrossSplitChunksWrappedArraysAndEscapedBraces()
    {
        var scanner = new IncrementalJsonObjectScanner();
        string[] chunks =
        [
            "```json\n{\"paragraphs\":[\n  {\"i\":0,\"t\":\"你好 {世界}\"",
            ",\"extra\":\"\\\"quoted}\\\"\"},\n  {\"i\":1,\"t\":\"第二段\"}",
            "\n]}\n```"
        ];

        var emitted = new List<string>();
        foreach (var chunk in chunks)
        {
            emitted.AddRange(scanner.Append(chunk));
        }

        Assert.Equal(2, emitted.Count);
        Assert.Contains("\"i\":0", emitted[0], StringComparison.Ordinal);
        Assert.Contains("你好 {世界}", emitted[0], StringComparison.Ordinal);
        Assert.Contains("\"i\":1", emitted[1], StringComparison.Ordinal);
        Assert.Contains("第二段", emitted[1], StringComparison.Ordinal);
    }

    [Fact]
    public void TextBatchTranslationProtocol_BuildsPromptAndParsesNdjsonItems()
    {
        var reqs = new List<TranslationRequest>
        {
            new("Home", "en", "zh-Hans", false),
            new("Follow", "en", "zh-Hans", false),
        };

        var sysPrompt = TextBatchTranslationProtocol.BuildSystemPrompt("zh-Hans", "en");
        Assert.Contains("NDJSON", sysPrompt, StringComparison.Ordinal);
        Assert.Contains("Chinese", sysPrompt, StringComparison.OrdinalIgnoreCase);

        var prompt = TextBatchTranslationProtocol.BuildUserPrompt(reqs);
        Assert.Contains("\"i\":0", prompt, StringComparison.Ordinal);
        Assert.Contains("\"s\":\"Home\"", prompt, StringComparison.Ordinal);
        Assert.Contains("\"s\":\"Follow\"", prompt, StringComparison.Ordinal);

        Assert.True(TextBatchTranslationProtocol.TryParseItem("{\"i\":0,\"t\":\"主页\"}", 2, out var a0));
        Assert.Equal(0, a0.Index);
        Assert.Equal("主页", a0.Text);

        Assert.False(TextBatchTranslationProtocol.TryParseItem("{\"i\":9,\"t\":\"越界\"}", 2, out _));
        Assert.False(TextBatchTranslationProtocol.TryParseItem("{\"i\":1,\"t\":\"   \"}", 2, out _));
    }

    [Fact]
    public async Task ParagraphBatch_UsesSingleBatchForAiEngines_DeduplicatesSources_AndPropagatesFatalErrors()
    {
        var engine = new FakeBatchAiEngine();
        var translator = new Translator(engine);
        var requests = new List<TranslationRequest>
        {
            new("Home", "en", "zh-Hans", false),
            new("Follow", "en", "zh-Hans", false),
            new("Home", "en", "zh-Hans", false),
        };

        var answers = new List<ParagraphAnswer>();
        await foreach (var ans in translator.TranslateParagraphsAsync(requests))
        {
            answers.Add(ans);
        }

        Assert.Equal(1, engine.BatchCalls);
        Assert.Equal(2, engine.LastBatchSize);
        Assert.Equal(0, engine.SingleCalls);
        Assert.Equal(3, answers.Count);
        Assert.Equal("ZH:Home", answers.Single(a => a.Index == 0).Text);
        Assert.Equal("ZH:Follow", answers.Single(a => a.Index == 1).Text);
        Assert.Equal("ZH:Home", answers.Single(a => a.Index == 2).Text);

        var failingEngine = new FakeBatchAiEngine { FailWith = new EngineException(EngineErrorKind.Unauthorized, "Bad key") };
        var failingTranslator = new Translator(failingEngine);
        var ex = await Assert.ThrowsAsync<EngineException>(async () =>
        {
            await foreach (var _ in failingTranslator.TranslateParagraphsAsync(requests))
            {
            }
        });
        Assert.Equal(EngineErrorKind.Unauthorized, ex.Kind);
        Assert.Equal(0, failingEngine.SingleCalls);
    }

    [Fact]
    public void IncrementalJsonObjectScanner_PreservesValidItemsContainingParagraphsText()
    {
        var scanner = new IncrementalJsonObjectScanner();
        var emitted = scanner.Append("{\"i\":0,\"t\":\"Paragraphs\"}\n");
        Assert.Single(emitted);
        Assert.True(TextBatchTranslationProtocol.TryParseItem(emitted[0], 1, out var ans));
        Assert.Equal("Paragraphs", ans.Text);

        var visionScanner = new IncrementalJsonObjectScanner();
        var visionEmitted = visionScanner.Append(
            "{\"paragraphs\":[{\"index\":0,\"source\":\"Paragraphs\",\"translation\":\"段落\"},{\"index\":1,\"source\":\"Home\",\"translation\":\"主页\"}]}");
        Assert.Equal(2, visionEmitted.Count);
        Assert.Contains("Paragraphs", visionEmitted[0], StringComparison.Ordinal);
        Assert.Contains("Home", visionEmitted[1], StringComparison.Ordinal);
    }

    [Fact]
    public async Task ParagraphBatch_SeparatesMixedSourceDeduplication_AndSurvivesThirdChunkWaitTimeout()
    {
        var mixedEngine = new FakeBatchAiEngine();
        var mixedTranslator = new Translator(mixedEngine);
        var mixedReqs = new List<TranslationRequest>
        {
            new("Gift", "en", "zh-Hans", false),
            new("Gift", "de", "zh-Hans", false),
            new("Gift", "en", "zh-Hans", false),
        };

        var mixedAnswers = new List<ParagraphAnswer>();
        await foreach (var ans in mixedTranslator.TranslateParagraphsAsync(mixedReqs))
        {
            mixedAnswers.Add(ans);
        }

        Assert.Equal(2, mixedEngine.LastBatchSize);
        Assert.Equal(3, mixedAnswers.Count);
        var prompt = TextBatchTranslationProtocol.BuildUserPrompt(mixedReqs);
        Assert.Contains("\"from\":", prompt, StringComparison.Ordinal);
        Assert.Null(TextBatchTranslationProtocol.ResolveBatchSourceLanguage(mixedReqs));

        var slowBatchEngine = new SlowBatchFastSingleEngine();
        var timeoutTranslator = new Translator(
            slowBatchEngine,
            noFallbackTimeout: TimeSpan.FromMilliseconds(80));
        var fortyOne = Enumerable.Range(0, 41)
            .Select(i => new TranslationRequest($"Sentence number {i}", "en", "zh-Hans", false))
            .ToList();

        var recovered = new List<ParagraphAnswer>();
        await foreach (var ans in timeoutTranslator.TranslateParagraphsAsync(fortyOne, maxConcurrency: 4))
        {
            recovered.Add(ans);
        }

        Assert.Equal(41, recovered.Count);
        Assert.True(slowBatchEngine.SingleCalls > 0);
    }

    [Fact]
    public async Task ParagraphBatch_GoogleCloudFallbackToOnDevice_HandlesHttpErrorTimeoutAndUserCancel()
    {
        var failingCloud = new FakeGoogleCloudBatchEngine { ThrowError = new EngineException(EngineErrorKind.Network, "HTTP 500") };
        var offline = new FakeOnDeviceFallbackEngine();
        var translator = new Translator(failingCloud, offline, firstPieceTimeout: TimeSpan.FromMilliseconds(120));

        var reqs = new List<TranslationRequest>
        {
            new("First sentence", "en", "zh-Hans", false),
            new("Second sentence", "en", "zh-Hans", false),
        };

        var fromError = new List<ParagraphAnswer>();
        await foreach (var ans in translator.TranslateParagraphsAsync(reqs))
        {
            fromError.Add(ans);
        }

        Assert.Equal(2, fromError.Count);
        Assert.All(fromError, a => Assert.StartsWith("OFFLINE:", a.Text, StringComparison.Ordinal));

        var hangingCloud = new FakeGoogleCloudBatchEngine { HangUntilCanceled = true };
        var timeoutTranslator = new Translator(hangingCloud, offline, firstPieceTimeout: TimeSpan.FromMilliseconds(80));
        var fromTimeout = new List<ParagraphAnswer>();
        await foreach (var ans in timeoutTranslator.TranslateParagraphsAsync(reqs))
        {
            fromTimeout.Add(ans);
        }

        Assert.Equal(2, fromTimeout.Count);
        Assert.All(fromTimeout, a => Assert.StartsWith("OFFLINE:", a.Text, StringComparison.Ordinal));

        using var userCts = new CancellationTokenSource(TimeSpan.FromMilliseconds(40));
        var cancelOffline = new FakeOnDeviceFallbackEngine();
        var cancelTranslator = new Translator(hangingCloud, cancelOffline, firstPieceTimeout: TimeSpan.FromSeconds(5));
        await Assert.ThrowsAnyAsync<OperationCanceledException>(async () =>
        {
            await foreach (var _ in cancelTranslator.TranslateParagraphsAsync(reqs, ct: userCts.Token))
            {
            }
        });
        Assert.Equal(0, cancelOffline.Calls);
    }

    private sealed class SlowBatchFastSingleEngine : IParagraphBatchEngine
    {
        public EngineKind Kind => EngineKind.Gemini;
        public string DisplayName => "Gemini";
        public bool IsConfigured => true;
        public int SingleCalls { get; private set; }

        public async IAsyncEnumerable<string> TranslateAsync(
            TranslationRequest request,
            [EnumeratorCancellation] CancellationToken ct = default)
        {
            SingleCalls++;
            await Task.Yield();
            yield return $"RECOVERED:{request.Text}";
        }

        public async IAsyncEnumerable<ParagraphAnswer> TranslateBatchAsync(
            IReadOnlyList<TranslationRequest> requests,
            [EnumeratorCancellation] CancellationToken ct = default)
        {
            await Task.Delay(TimeSpan.FromSeconds(5), ct);
            yield break;
        }
    }

    private sealed class FakeGoogleCloudBatchEngine : IParagraphBatchEngine
    {
        public EngineKind Kind => EngineKind.GoogleCloud;
        public string DisplayName => "Google Cloud";
        public bool IsConfigured => true;
        public EngineException? ThrowError { get; set; }
        public bool HangUntilCanceled { get; set; }

        public async IAsyncEnumerable<string> TranslateAsync(
            TranslationRequest request,
            [EnumeratorCancellation] CancellationToken ct = default)
        {
            if (HangUntilCanceled) await Task.Delay(Timeout.InfiniteTimeSpan, ct);
            if (ThrowError is not null) throw ThrowError;
            await Task.Yield();
            yield return $"CLOUD:{request.Text}";
        }

        public async IAsyncEnumerable<ParagraphAnswer> TranslateBatchAsync(
            IReadOnlyList<TranslationRequest> requests,
            [EnumeratorCancellation] CancellationToken ct = default)
        {
            if (HangUntilCanceled) await Task.Delay(Timeout.InfiniteTimeSpan, ct);
            if (ThrowError is not null) throw ThrowError;
            for (var i = 0; i < requests.Count; i++)
            {
                await Task.Yield();
                yield return new ParagraphAnswer(i, $"CLOUD:{requests[i].Text}");
            }
        }
    }

    private sealed class FakeOnDeviceFallbackEngine : IParagraphBatchEngine
    {
        public EngineKind Kind => EngineKind.OnDevice;
        public string DisplayName => "Offline";
        public bool IsConfigured => true;
        public int Calls { get; private set; }

        public async IAsyncEnumerable<string> TranslateAsync(
            TranslationRequest request,
            [EnumeratorCancellation] CancellationToken ct = default)
        {
            Calls++;
            await Task.Yield();
            yield return $"OFFLINE:{request.Text}";
        }

        public async IAsyncEnumerable<ParagraphAnswer> TranslateBatchAsync(
            IReadOnlyList<TranslationRequest> requests,
            [EnumeratorCancellation] CancellationToken ct = default)
        {
            Calls++;
            for (var i = 0; i < requests.Count; i++)
            {
                await Task.Yield();
                yield return new ParagraphAnswer(i, $"OFFLINE:{requests[i].Text}");
            }
        }
    }

    private sealed class FakeBatchAiEngine : IParagraphBatchEngine
    {
        public EngineKind Kind => EngineKind.Gemini;
        public string DisplayName => "Gemini";
        public bool IsConfigured => true;
        public int BatchCalls { get; private set; }
        public int LastBatchSize { get; private set; }
        public int SingleCalls { get; private set; }
        public EngineException? FailWith { get; set; }

        public async IAsyncEnumerable<string> TranslateAsync(
            TranslationRequest request,
            [EnumeratorCancellation] CancellationToken ct = default)
        {
            SingleCalls++;
            await Task.Yield();
            yield return $"SINGLE:{request.Text}";
        }

        public async IAsyncEnumerable<ParagraphAnswer> TranslateBatchAsync(
            IReadOnlyList<TranslationRequest> requests,
            [EnumeratorCancellation] CancellationToken ct = default)
        {
            BatchCalls++;
            LastBatchSize = requests.Count;
            if (FailWith is not null)
            {
                throw FailWith;
            }

            for (var i = 0; i < requests.Count; i++)
            {
                ct.ThrowIfCancellationRequested();
                await Task.Yield();
                yield return new ParagraphAnswer(i, $"ZH:{requests[i].Text}");
            }
        }
    }
}
