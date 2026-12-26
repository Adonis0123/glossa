using System.Runtime.CompilerServices;
using Glossa.Core;
using Xunit;

namespace Glossa.Core.Tests;

public sealed class DomainAndTranslatorTests
{
    [Theory]
    [InlineData("Add a comment", "Comment allez-vous ?", "fr")]
    [InlineData("New tag", "Guten Tag", "de")]
    [InlineData("Search by tag", "Comment utiliser GitHub ?", "fr")]
    [InlineData("Comment removed", "Elle aime son travail.", "fr")]
    [InlineData("Sort by tag", "Olá mundo", "pt")]
    [InlineData("No comment", "No hablo español", "es")]
    [InlineData("My son", "Son nom", "fr")]
    [InlineData("Come back", "Come stai?", "it")]
    [InlineData("The war", "Das war gut", "de")]
    public void ShortLabelsUseTheOtherWordsToDisambiguateLanguage(
        string english, string other, string otherLanguage)
    {
        Assert.Equal("en", TargetLanguageRule.Detect(english));
        Assert.Equal(otherLanguage, TargetLanguageRule.Detect(other));
    }

    private sealed class FakeEngine : ITranslationEngine
    {
        public EngineKind Kind { get; init; }
        public string DisplayName => Kind.ToString();
        public bool IsConfigured { get; init; } = true;
        public IReadOnlyList<string> Pieces { get; init; } = [];
        public TimeSpan DelayBeforeFirst { get; init; } = TimeSpan.Zero;
        public Task? UncancellableWait { get; init; }
        public TimeSpan DelayBetweenPieces { get; init; } = TimeSpan.Zero;
        public CancellationToken LastToken { get; private set; }
        public Exception? ExceptionToThrow { get; init; }
        private int _calls;
        public int Calls => Volatile.Read(ref _calls);

        public async IAsyncEnumerable<string> TranslateAsync(
            TranslationRequest request,
            [EnumeratorCancellation] CancellationToken ct = default)
        {
            Interlocked.Increment(ref _calls);
            LastToken = ct;
            if (UncancellableWait is not null) await UncancellableWait;
            if (DelayBeforeFirst > TimeSpan.Zero)
            {
                await Task.Delay(DelayBeforeFirst, ct);
            }

            for (var i = 0; i < Pieces.Count; i++)
            {
                if (i > 0 && DelayBetweenPieces > TimeSpan.Zero)
                {
                    await Task.Delay(DelayBetweenPieces, ct);
                }
                ct.ThrowIfCancellationRequested();
                yield return Pieces[i];
            }

            if (ExceptionToThrow is not null)
            {
                throw ExceptionToThrow;
            }
        }
    }

    private sealed class FakeBatchOnDeviceEngine : IParagraphBatchEngine, IWordAligningEngine
    {
        public EngineKind Kind => EngineKind.OnDevice;
        public string DisplayName => "Offline Batch";
        public bool IsConfigured => true;
        public int BatchCalls { get; private set; }
        public int SingleCalls { get; private set; }
        public List<int> BatchSizesSeen { get; } = [];
        public HashSet<int> OmitBatchIndices { get; init; } = [];
        public int CurrentSingleConcurrency => _currentConcurrency;
        public int MaxObservedSingleConcurrency => _maxConcurrency;

        private int _currentConcurrency;
        private int _maxConcurrency;

        public async IAsyncEnumerable<ParagraphAnswer> TranslateBatchAsync(
            IReadOnlyList<TranslationRequest> requests,
            [EnumeratorCancellation] CancellationToken ct = default)
        {
            BatchCalls++;
            BatchSizesSeen.Add(requests.Count);
            await Task.Yield();
            for (var i = 0; i < requests.Count; i++)
            {
                ct.ThrowIfCancellationRequested();
                if (OmitBatchIndices.Contains(i))
                {
                    continue;
                }
                yield return new ParagraphAnswer(i, $"[batch]{requests[i].Text}");
            }
        }

        public async IAsyncEnumerable<string> TranslateAsync(
            TranslationRequest request,
            [EnumeratorCancellation] CancellationToken ct = default)
        {
            SingleCalls++;
            var cur = Interlocked.Increment(ref _currentConcurrency);
            while (true)
            {
                var prevMax = Volatile.Read(ref _maxConcurrency);
                if (cur <= prevMax || Interlocked.CompareExchange(ref _maxConcurrency, cur, prevMax) == prevMax)
                {
                    break;
                }
            }

            try
            {
                await Task.Delay(15, ct);
                yield return $"[single]{request.Text}";
            }
            finally
            {
                Interlocked.Decrement(ref _currentConcurrency);
            }
        }

        public Task<TranslationAnswer> TranslateWithAlignmentAsync(TranslationRequest request, CancellationToken ct = default) =>
            Task.FromResult(new TranslationAnswer("鸭子会躲开", new Dictionary<(int, int), (int, int)>
            {
                [(0, 4)] = (0, 2),
                [(10, 4)] = (3, 2),
            }));
    }

    [Fact]
    public async Task LeavingTheStreamCancelsProductionAndDoesNotCachePartialText()
    {
        var engine = new FakeEngine
        {
            Kind = EngineKind.GoogleCloud, Pieces = ["first", "second"],
            DelayBetweenPieces = TimeSpan.FromMinutes(1)
        };
        var cache = new TranslationCache();
        var request = new TranslationRequest("hello");
        var translator = new Translator(engine, noFallbackTimeout: Timeout.InfiniteTimeSpan) { Cache = cache };
        await foreach (var ev in translator.TranslateAsync(request))
        {
            if (ev is TranslationEvent.Piece) break;
        }
        Assert.True(engine.LastToken.IsCancellationRequested);
        Assert.Null(cache.GetResult(request, engine.Kind));
    }

    [Fact]
    public async Task SuccessfulFallbackIsReusableLocallyWithoutMaskingTheNextCloudAttempt()
    {
        var request = new TranslationRequest("Open the window.");
        var primary = new FakeEngine { Kind = EngineKind.GoogleCloud, ExceptionToThrow = new TimeoutException() };
        var local = new FakeEngine { Kind = EngineKind.OnDevice, Pieces = ["打开", "窗户。"] };
        var cache = new TranslationCache();
        var translator = new Translator(primary, local) { Cache = cache };
        for (var i = 0; i < 2; i++)
        {
            var events = new List<TranslationEvent>();
            await foreach (var item in translator.TranslateAsync(request)) events.Add(item);
            Assert.Single(events.OfType<TranslationEvent.FellBack>());
            Assert.Equal("打开窗户。", string.Concat(events.OfType<TranslationEvent.Piece>().Select(p => p.Text)));
        }
        Assert.Equal(2, primary.Calls);
        Assert.Equal(1, local.Calls);
        Assert.Null(cache.GetResult(request, EngineKind.GoogleCloud));
    }

    [Fact]
    public void PlainPreviewPreservesOffsetsOnlyForIdenticalOutput()
    {
        var cache = new TranslationCache();
        var request = new TranslationRequest("咖啡", "zh-Hans", "en");
        var answer = new TranslationAnswer("café", new Dictionary<(int, int), (int, int)> { [(0, 2)] = (0, 4) });
        cache.Store(answer, request, EngineKind.OnDevice);
        cache.Store("café", request, EngineKind.OnDevice);
        Assert.Equal(answer, cache.GetAnswer(request, EngineKind.OnDevice, aligned: true));
        cache.Store("cafe\u0301", request, EngineKind.OnDevice);
        Assert.Null(cache.GetAnswer(request, EngineKind.OnDevice, aligned: true));
        Assert.Equal("cafe\u0301", cache.GetResult(request, EngineKind.OnDevice));
    }

    [Fact]
    public void EngineKind_ClassificationFlags_FollowAdr0002()
    {
        Assert.False(EngineKind.OnDevice.IsAi());
        Assert.True(EngineKind.OnDevice.IsOnDevice());

        Assert.False(EngineKind.GoogleCloud.IsAi());
        Assert.False(EngineKind.GoogleCloud.IsOnDevice());

        foreach (var aiKind in new[] { EngineKind.ChatGpt, EngineKind.ApiKey, EngineKind.ClaudeCode, EngineKind.Gemini })
        {
            Assert.True(aiKind.IsAi());
            Assert.False(aiKind.IsOnDevice());
        }
    }

    [Fact]
    public void TranslationAnswer_CapsAlignmentAt96Entries()
    {
        var oversized = new Dictionary<(int Start, int Length), (int Start, int Length)>();
        for (var i = 0; i < 120; i++)
        {
            oversized[(i * 2, 1)] = (i * 2, 1);
        }

        var answer = new TranslationAnswer("sample", oversized);
        Assert.NotNull(answer.Alignment);
        Assert.Equal(TranslationAnswer.WordLimit, answer.Alignment.Count);
        Assert.True(answer.Alignment.ContainsKey((0, 1)));
    }

    [Fact]
    public async Task Translator_GoogleCloud_FallsBackToOnDevice_OnErrorAndOn5sTimeout()
    {
        var request = new TranslationRequest("hello", TargetLanguage: "zh-Hans");
        var cache = new TranslationCache();

        var failingGoogle = new FakeEngine
        {
            Kind = EngineKind.GoogleCloud,
            Pieces = ["partial"],
            ExceptionToThrow = new EngineException(EngineErrorKind.Network, "HTTP 503"),
        };
        var onDevice = new FakeEngine
        {
            Kind = EngineKind.OnDevice,
            Pieces = ["你好"],
        };

        var translator = new Translator(failingGoogle, onDevice) { Cache = cache };
        var events = new List<TranslationEvent>();
        await foreach (var ev in translator.TranslateAsync(request))
        {
            events.Add(ev);
        }

        Assert.Contains(events, e => e is TranslationEvent.Started { Engine: EngineKind.GoogleCloud });
        Assert.Contains(events, e => e is TranslationEvent.FellBack
        {
            From: EngineKind.GoogleCloud,
            To: EngineKind.OnDevice,
            Reason: EngineErrorKind.Network
        });
        Assert.Equal(new TranslationEvent.Piece("你好"), events[^1]);

        Assert.Null(cache.GetResult(request, EngineKind.GoogleCloud));

        var slowGoogle = new FakeEngine
        {
            Kind = EngineKind.GoogleCloud,
            DelayBeforeFirst = TimeSpan.FromSeconds(5),
            Pieces = ["too late"],
        };
        var fastFallbackTranslator = new Translator(
            slowGoogle,
            onDevice,
            firstPieceTimeout: TimeSpan.FromMilliseconds(60),
            noFallbackTimeout: TimeSpan.FromSeconds(2));

        var timeoutEvents = new List<TranslationEvent>();
        await foreach (var ev in fastFallbackTranslator.TranslateAsync(request))
        {
            timeoutEvents.Add(ev);
        }

        Assert.Contains(timeoutEvents, e => e is TranslationEvent.FellBack
        {
            From: EngineKind.GoogleCloud,
            To: EngineKind.OnDevice,
            Reason: EngineErrorKind.Timeout
        });
        Assert.Equal(new TranslationEvent.Piece("你好"), timeoutEvents[^1]);
    }

    [Theory]
    [InlineData(EngineKind.ChatGpt)]
    [InlineData(EngineKind.ApiKey)]
    [InlineData(EngineKind.ClaudeCode)]
    [InlineData(EngineKind.Gemini)]
    public async Task Translator_AllFourAiEngines_NeverAutoFallback_AndUseNoFallbackTimeout(EngineKind aiKind)
    {
        var request = new TranslationRequest("hello", TargetLanguage: "zh-Hans");
        var onDevice = new FakeEngine { Kind = EngineKind.OnDevice, Pieces = ["不该自动切换"] };

        var failingAi = new FakeEngine
        {
            Kind = aiKind,
            ExceptionToThrow = new EngineException(EngineErrorKind.RateLimited, "429"),
        };
        var translator = new Translator(failingAi, onDevice);
        Assert.Null(translator.Fallback);

        var ex = await Assert.ThrowsAsync<EngineException>(async () =>
        {
            await foreach (var _ in translator.TranslateAsync(request))
            {
            }
        });
        Assert.Equal(EngineErrorKind.RateLimited, ex.Kind);
        Assert.Equal(0, onDevice.Calls);

        var thinkingAi = new FakeEngine
        {
            Kind = aiKind,
            DelayBeforeFirst = TimeSpan.FromMilliseconds(120),
            Pieces = ["思考后输出"],
        };
        var patientTranslator = new Translator(
            thinkingAi,
            onDevice,
            firstPieceTimeout: TimeSpan.FromMilliseconds(30),
            noFallbackTimeout: TimeSpan.FromSeconds(2));

        var pieces = new List<string>();
        await foreach (var ev in patientTranslator.TranslateAsync(request))
        {
            if (ev is TranslationEvent.Piece p)
            {
                pieces.Add(p.Text);
            }
        }

        Assert.Equal(["思考后输出"], pieces);
        Assert.Equal(0, onDevice.Calls);
    }

    [Fact]
    public async Task FirstPieceDeadlineDoesNotWaitForAnUnresponsiveEngine()
    {
        var release = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var stalled = new FakeEngine
        {
            Kind = EngineKind.GoogleCloud, Pieces = ["late"], UncancellableWait = release.Task,
        };
        var fallback = new FakeEngine { Kind = EngineKind.OnDevice, Pieces = ["local"] };
        var cache = new TranslationCache();
        var request = new TranslationRequest("hello", TargetLanguage: "zh-Hans");
        var translator = new Translator(stalled, fallback, firstPieceTimeout: TimeSpan.FromMilliseconds(40)) { Cache = cache };
        using var guard = new CancellationTokenSource(TimeSpan.FromSeconds(2));
        try
        {
            var events = new List<TranslationEvent>();
            await foreach (var item in translator.TranslateAsync(request, guard.Token)) events.Add(item);
            Assert.Contains(events, item => item is TranslationEvent.FellBack { Reason: EngineErrorKind.Timeout });
            Assert.Equal(new TranslationEvent.Piece("local"), events[^1]);
            Assert.True(stalled.LastToken.IsCancellationRequested);
            Assert.Null(cache.GetResult(request, EngineKind.GoogleCloud));
        }
        finally
        {
            release.SetResult();
        }
    }

    [Fact]
    public async Task Translator_SlowStreamingAfterFirstPiece_IsNotCutOff_AndConsumerCancelSkipsFallback()
    {
        var request = new TranslationRequest("hello", TargetLanguage: "zh-Hans");
        var slowAfterFirst = new FakeEngine
        {
            Kind = EngineKind.GoogleCloud,
            Pieces = ["第一段", "第二段"],
            DelayBetweenPieces = TimeSpan.FromMilliseconds(120),
        };
        var fallback = new FakeEngine { Kind = EngineKind.OnDevice, Pieces = ["fallback"] };

        var translator = new Translator(
            slowAfterFirst,
            fallback,
            firstPieceTimeout: TimeSpan.FromMilliseconds(50),
            noFallbackTimeout: TimeSpan.FromSeconds(2));

        var output = new List<string>();
        await foreach (var ev in translator.TranslateAsync(request))
        {
            Assert.IsNotType<TranslationEvent.FellBack>(ev);
            if (ev is TranslationEvent.Piece p)
            {
                output.Add(p.Text);
            }
        }
        Assert.Equal(["第一段", "第二段"], output);

        using var cts = new CancellationTokenSource(TimeSpan.FromMilliseconds(40));
        var slowPrimary = new FakeEngine
        {
            Kind = EngineKind.GoogleCloud,
            DelayBeforeFirst = TimeSpan.FromSeconds(5),
            Pieces = ["never"],
        };
        var cancelTranslator = new Translator(slowPrimary, fallback, firstPieceTimeout: TimeSpan.FromSeconds(10));

        await Assert.ThrowsAnyAsync<OperationCanceledException>(async () =>
        {
            await foreach (var _ in cancelTranslator.TranslateAsync(request, cts.Token))
            {
            }
        });
        Assert.Equal(0, fallback.Calls);
    }

    [Fact]
    public async Task ParagraphBatch_BatchesUpTo48ForOnDevice_RetriesMissingWithConcurrency3_AndSkipsBatchForRemote()
    {
        var engine = new FakeBatchOnDeviceEngine
        {
            OmitBatchIndices = [1, 2, 3, 4, 5, 6],
        };
        var translator = new Translator(engine) { Cache = new TranslationCache() };

        var requests = Enumerable.Range(0, 55)
            .Select(i => new TranslationRequest($"item number {i}", "en", "zh-Hans"))
            .ToList();

        var results = new Dictionary<int, string>();
        await foreach (var ans in translator.TranslateParagraphsAsync(requests, maxConcurrency: 3))
        {
            results[ans.Index] = ans.Text;
        }

        Assert.Equal(55, results.Count);
        Assert.Equal([48, 7], engine.BatchSizesSeen);
        Assert.True(engine.MaxObservedSingleConcurrency <= 3);
        Assert.StartsWith("[single]", results[2]);
        Assert.StartsWith("[batch]", results[0]);

        var remote = new FakeEngine { Kind = EngineKind.ApiKey, Pieces = ["远端译文"] };
        var remoteTranslator = new Translator(remote);
        var remoteBatchOnly = new List<ParagraphAnswer>();
        await foreach (var ans in remoteTranslator.BatchedAnswersAsync(requests.Take(3).ToList()))
        {
            remoteBatchOnly.Add(ans);
        }
        Assert.Empty(remoteBatchOnly);

        var remoteFull = new List<ParagraphAnswer>();
        await foreach (var ans in remoteTranslator.TranslateParagraphsAsync(requests.Take(4).ToList(), maxConcurrency: 2))
        {
            remoteFull.Add(ans);
        }
        Assert.Equal(4, remoteFull.Count);
        Assert.Equal(4, remote.Calls);
    }

    [Fact]
    public void LogicalKeyChord_And_TriggerKeys_ClearUndoAndPlainKeyRules()
    {
        Assert.True(new LogicalKeyChord("T").IsPlainCharacterKey);
        Assert.True(new LogicalKeyChord("5").IsPlainCharacterKey);
        Assert.True(new LogicalKeyChord("/").IsPlainCharacterKey);
        Assert.False(LogicalKeyChord.F5.IsPlainCharacterKey);
        Assert.False(new LogicalKeyChord("F24").IsPlainCharacterKey);
        Assert.False(LogicalKeyChord.ShiftF5.IsPlainCharacterKey);
        Assert.False(LogicalKeyChord.AltT.IsPlainCharacterKey);
        Assert.False(new LogicalKeyChord("Escape").IsPlainCharacterKey);

        var defaults = new TriggerKeys();
        Assert.False(defaults.IsEmpty);
        Assert.False(defaults.CanUndoClear);

        var custom = defaults with { Primary = LogicalKeyChord.PlainT };
        var cleared = custom.ClearAll();
        Assert.True(cleared.IsEmpty);
        Assert.True(cleared.CanUndoClear);

        var restored = cleared.UndoClear();
        Assert.Equal(custom, restored);
        Assert.Equal(LogicalKeyChord.PlainT, restored.Primary);
    }

    [Fact]
    public void RegionGeometry_RegionDrag_And_ScreenText_MatchSwiftEdgeCases()
    {
        var display = new ScreenRect(0, 0, 100, 100);
        var pixelSize = new ScreenSize(300, 300);

        Assert.False(RegionGeometry.IsLargeEnough(new ScreenRect(0, 0, 3.9, 50)));
        Assert.True(RegionGeometry.IsLargeEnough(new ScreenRect(0, 0, 4, 4)));

        Assert.Equal(
            new ScreenRect(31, 31, 2, 2),
            RegionGeometry.PixelRect(new ScreenRect(10.5, 10.5, 0.5, 0.5), display, pixelSize));
        Assert.Equal(
            new ScreenRect(20, 0, 20, 20),
            RegionGeometry.PixelRect(new ScreenRect(10.0000001, 0, 9.9999998, 10), display, new ScreenSize(200, 200)));

        var negDisplay = new ScreenRect(-1700, -90, 1700, 950);
        var drag = new RegionDrag(new ScreenPoint(-480, 360), negDisplay);
        drag.Update(new ScreenPoint(-750, 300), moving: false);
        drag.Nudge(-0.5, -5, moving: false);
        Assert.Equal(new ScreenPoint(-750.5, 295), drag.Corner);
        drag.Update(new ScreenPoint(-760, 320), moving: true);
        Assert.Equal(new ScreenPoint(-760.5, 315), drag.Corner);
        drag.Update(new ScreenPoint(100, 2000), moving: false);
        Assert.True(negDisplay.Contains(drag.Rect));

        var line = new RecognizedLine(
            "Hello world!",
            new ScreenRect(10, 20, 100, 20),
            [
                new RecognizedSegment(0, 5, new ScreenRect(10, 20, 45, 20)),
                new RecognizedSegment(6, 5, new ScreenRect(60, 20, 45, 20)),
            ]);
        var screenText = new ScreenText([line], Unreadable: [new ScreenRect(0, 200, 200, 10)]);
        var cropped = screenText.LinesIn(new ScreenRect(55, 15, 70, 30));
        Assert.NotNull(cropped);
        Assert.Single(cropped);
        Assert.Equal("world!", cropped[0].Text);
        Assert.Null(screenText.LinesIn(new ScreenRect(0, 195, 100, 20)));
    }

    [Fact]
    public async Task Translator_And_ParagraphBatch_BypassCacheReads_SkipsReadsAndRefreshesPrimaryCache()
    {
        var cache = new TranslationCache();
        var request = new TranslationRequest("book a seat", "en", "zh-Hans");
        cache.Store("旧缓存译文", request, EngineKind.GoogleCloud);
        cache.Store("旧离线缓存", request, EngineKind.OnDevice);

        var primary = new FakeEngine { Kind = EngineKind.GoogleCloud, Pieces = ["新译文"] };
        var fallback = new FakeEngine { Kind = EngineKind.OnDevice, Pieces = ["新离线译文"] };

        var cached = new Translator(primary, fallback) { Cache = cache };
        var cachedPieces = new List<string>();
        await foreach (var ev in cached.TranslateAsync(request))
        {
            if (ev is TranslationEvent.Piece p) cachedPieces.Add(p.Text);
        }
        Assert.Equal(["旧缓存译文"], cachedPieces);
        Assert.Equal(0, primary.Calls);

        var refreshing = new Translator(primary, fallback) { Cache = cache, BypassCacheReads = true };
        var freshPieces = new List<string>();
        await foreach (var ev in refreshing.TranslateAsync(request))
        {
            if (ev is TranslationEvent.Piece p) freshPieces.Add(p.Text);
        }
        Assert.Equal(["新译文"], freshPieces);
        Assert.Equal(1, primary.Calls);
        Assert.Equal("新译文", cache.GetResult(request, EngineKind.GoogleCloud));

        var failingPrimary = new FakeEngine
        {
            Kind = EngineKind.GoogleCloud,
            ExceptionToThrow = new EngineException(EngineErrorKind.Timeout, "timeout"),
        };
        var fallbackRefreshing = new Translator(failingPrimary, fallback) { Cache = cache, BypassCacheReads = true };
        var fallbackPieces = new List<string>();
        await foreach (var ev in fallbackRefreshing.TranslateAsync(request))
        {
            if (ev is TranslationEvent.Piece p) fallbackPieces.Add(p.Text);
        }
        Assert.Equal(["新离线译文"], fallbackPieces);
        Assert.Equal(1, fallback.Calls);
        Assert.Equal("新译文", cache.GetResult(request, EngineKind.GoogleCloud));
        Assert.Equal("旧离线缓存", cache.GetResult(request, EngineKind.OnDevice));

        var batchRequests = new[]
        {
            new TranslationRequest("first line", "en", "zh-Hans"),
            new TranslationRequest("second line", "en", "zh-Hans"),
        };
        cache.Store("旧段1", batchRequests[0], EngineKind.OnDevice);
        cache.Store("旧段2", batchRequests[1], EngineKind.OnDevice);

        var batchEngine = new FakeBatchOnDeviceEngine();
        var batchRefreshing = new Translator(batchEngine) { Cache = cache, BypassCacheReads = true };
        var batchResults = new Dictionary<int, string>();
        await foreach (var ans in batchRefreshing.TranslateParagraphsAsync(batchRequests))
        {
            batchResults[ans.Index] = ans.Text;
        }
        Assert.Equal(1, batchEngine.BatchCalls);
        Assert.Equal("[batch]first line", batchResults[0]);
        Assert.Equal("[batch]second line", batchResults[1]);
        Assert.Equal("[batch]first line", cache.GetResult(batchRequests[0], EngineKind.OnDevice));
    }
}
