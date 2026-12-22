using System.Runtime.CompilerServices;
using System.Threading.Channels;

namespace Glossa.Core;

public static class ParagraphBatch
{
    public const int MaxBatchSize = 48;
    public const int FallbackConcurrency = 3;

    private sealed class BatchRunState
    {
        private int _primaryFailedOrTimedOut;
        public bool PrimaryFailedOrTimedOut
        {
            get => Volatile.Read(ref _primaryFailedOrTimedOut) != 0;
            set => Volatile.Write(ref _primaryFailedOrTimedOut, value ? 1 : 0);
        }
    }

    public static IAsyncEnumerable<ParagraphAnswer> BatchedAnswersAsync(
        this Translator translator,
        IReadOnlyList<TranslationRequest> requests,
        CancellationToken ct = default) =>
        BatchedAnswersCoreAsync(translator, requests, new BatchRunState(), ct);

    private static async IAsyncEnumerable<ParagraphAnswer> BatchedAnswersCoreAsync(
        Translator translator,
        IReadOnlyList<TranslationRequest> requests,
        BatchRunState batchState,
        [EnumeratorCancellation] CancellationToken ct = default)
    {
        if (requests.Count <= 1 ||
            translator.Primary is not IParagraphBatchEngine batchEngine)
        {
            yield break;
        }

        var engineKind = translator.Primary.Kind;
        var hasFallback = translator.Fallback is not null;
        var missing = new List<int>(requests.Count);
        for (var i = 0; i < requests.Count; i++)
        {
            ct.ThrowIfCancellationRequested();
            if (!translator.BypassCacheReads && translator.Cache?.GetResult(requests[i], engineKind) is { } hit)
            {
                yield return new ParagraphAnswer(i, hit);
            }
            else
            {
                missing.Add(i);
            }
        }

        if (missing.Count <= 1)
        {
            yield break;
        }

        var effectiveSources = new string[requests.Count];
        var groups = new Dictionary<(string Source, string Target), List<int>>();
        foreach (var originalIndex in missing)
        {
            var req = requests[originalIndex];
            if (ImageLanguage.IsLiteral(req.Text))
            {
                yield return new ParagraphAnswer(originalIndex, req.Text);
                continue;
            }

            var source = !string.IsNullOrWhiteSpace(req.SourceLanguage)
                ? TargetLanguageRule.NormalizeLanguageId(req.SourceLanguage)
                : TargetLanguageRule.NormalizeLanguageId((req.Analysis ?? TargetLanguageRule.Analyze(req.Text)).Source);
            effectiveSources[originalIndex] = source;
            var target = TargetLanguageRule.NormalizeLanguageId(req.TargetLanguage);

            if (!string.IsNullOrEmpty(source) && string.Equals(source, target, StringComparison.OrdinalIgnoreCase))
            {
                yield return new ParagraphAnswer(originalIndex, req.Text);
                continue;
            }

            // WHY: AI engines accept mixed-source paragraphs within one target-language request, avoiding fragmented single-item calls.
            var groupSource = engineKind.IsAi() ? string.Empty : source;
            var groupKey = (groupSource, target);
            if (!groups.TryGetValue(groupKey, out var indices))
            {
                indices = [];
                groups[groupKey] = indices;
            }
            indices.Add(originalIndex);
        }

        using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        // WHY: Honor Translator.FirstPieceTimeout when a fallback engine is configured so Google Cloud batches fall back to OnDevice in 5s.
        var batchTimeout = hasFallback ? translator.FirstPieceTimeout : translator.NoFallbackTimeout;
        if (batchTimeout > TimeSpan.Zero && batchTimeout != Timeout.InfiniteTimeSpan)
        {
            timeoutCts.CancelAfter(batchTimeout);
        }

        var chunkSize = engineKind.IsAi() ? TextBatchTranslationProtocol.AiBatchChunkSize : MaxBatchSize;
        var maxConcurrentChunks = engineKind.IsAi() ? TextBatchTranslationProtocol.AiMaxConcurrentChunks : 1;

        var slices = new List<(List<int> UniqueIndices, Dictionary<int, List<int>> DuplicateFanout)>();
        foreach (var (_, groupIndices) in groups.OrderBy(g => g.Value[0]))
        {
            if (groupIndices.Count <= 1)
            {
                continue;
            }

            // WHY: Include effective source language in the dedup key so identical words in different languages (e.g. en/de "Gift") stay separate.
            var dedupedOrder = new List<int>(groupIndices.Count);
            var textToLead = new Dictionary<(string Source, string Text), int>();
            var fanout = new Dictionary<int, List<int>>();
            foreach (var idx in groupIndices)
            {
                var key = (effectiveSources[idx] ?? string.Empty, requests[idx].Text);
                if (textToLead.TryGetValue(key, out var lead))
                {
                    fanout[lead].Add(idx);
                }
                else
                {
                    textToLead[key] = idx;
                    dedupedOrder.Add(idx);
                    fanout[idx] = [idx];
                }
            }

            for (var offset = 0; offset < dedupedOrder.Count; offset += chunkSize)
            {
                var count = Math.Min(chunkSize, dedupedOrder.Count - offset);
                slices.Add((dedupedOrder.GetRange(offset, count), fanout));
            }
        }

        if (slices.Count == 0)
        {
            yield break;
        }

        if (maxConcurrentChunks <= 1 || slices.Count == 1)
        {
            foreach (var (sliceIndices, fanout) in slices)
            {
                if (timeoutCts.IsCancellationRequested)
                {
                    ct.ThrowIfCancellationRequested();
                    batchState.PrimaryFailedOrTimedOut = true;
                    yield break;
                }

                await foreach (var answer in RunSliceAsync(batchEngine, translator, engineKind, hasFallback, requests, sliceIndices, fanout, batchState, timeoutCts.Token, ct).ConfigureAwait(false))
                {
                    yield return answer;
                }
            }

            yield break;
        }

        var channel = Channel.CreateUnbounded<ParagraphAnswer>();
        using var semaphore = new SemaphoreSlim(maxConcurrentChunks, maxConcurrentChunks);
        var producer = Task.Run(async () =>
        {
            Exception? fatalException = null;
            try
            {
                var tasks = slices.Select(async slice =>
                {
                    var acquired = false;
                    try
                    {
                        await semaphore.WaitAsync(timeoutCts.Token).ConfigureAwait(false);
                        acquired = true;
                        await foreach (var answer in RunSliceAsync(
                            batchEngine, translator, engineKind, hasFallback, requests, slice.UniqueIndices, slice.DuplicateFanout, batchState, timeoutCts.Token, ct).ConfigureAwait(false))
                        {
                            await channel.Writer.WriteAsync(answer, ct).ConfigureAwait(false);
                        }
                    }
                    catch (OperationCanceledException) when (!ct.IsCancellationRequested)
                    {
                        batchState.PrimaryFailedOrTimedOut = true;
                    }
                    catch (EngineException ex) when (IsRecoverableBatchFailure(ex, engineKind, hasFallback))
                    {
                        // WHY: Let TranslateParagraphsAsync fall back or retry unanswered indices individually on recoverable batch failures.
                        batchState.PrimaryFailedOrTimedOut = true;
                    }
                    catch (EngineException ex)
                    {
                        Interlocked.CompareExchange(ref fatalException, ex, null);
                    }
                    finally
                    {
                        if (acquired)
                        {
                            semaphore.Release();
                        }
                    }
                }).ToArray();

                await Task.WhenAll(tasks).ConfigureAwait(false);
                if (fatalException is not null)
                {
                    channel.Writer.TryComplete(fatalException);
                    return;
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
            while (channel.Reader.TryRead(out var item))
            {
                yield return item;
            }
        }

        await producer.ConfigureAwait(false);
    }

    private static async IAsyncEnumerable<ParagraphAnswer> RunSliceAsync(
        IParagraphBatchEngine batchEngine,
        Translator translator,
        EngineKind engineKind,
        bool hasFallback,
        IReadOnlyList<TranslationRequest> allRequests,
        List<int> sliceIndices,
        Dictionary<int, List<int>> fanout,
        BatchRunState batchState,
        CancellationToken timeoutToken,
        [EnumeratorCancellation] CancellationToken ct)
    {
        var sliceRequests = sliceIndices.Select(idx => allRequests[idx]).ToList();
        var answeredInSlice = new HashSet<int>();

        IAsyncEnumerator<ParagraphAnswer>? enumerator = null;
        try
        {
            enumerator = batchEngine.TranslateBatchAsync(sliceRequests, timeoutToken).GetAsyncEnumerator(timeoutToken);
            while (true)
            {
                bool hasNext;
                try
                {
                    hasNext = await enumerator.MoveNextAsync().ConfigureAwait(false);
                }
                catch (OperationCanceledException) when (!ct.IsCancellationRequested)
                {
                    batchState.PrimaryFailedOrTimedOut = true;
                    yield break;
                }
                catch (EngineException ex) when (IsRecoverableBatchFailure(ex, engineKind, hasFallback))
                {
                    // WHY: Fall back or retry unanswered rows when an engine has a configured fallback or a recoverable format glitch.
                    batchState.PrimaryFailedOrTimedOut = true;
                    yield break;
                }

                if (!hasNext)
                {
                    break;
                }

                var part = enumerator.Current;
                var trimmed = part.Text.Trim();
                if (part.Index < 0 ||
                    part.Index >= sliceIndices.Count ||
                    trimmed.Length == 0 ||
                    !answeredInSlice.Add(part.Index))
                {
                    continue;
                }

                var leadIndex = sliceIndices[part.Index];
                translator.Cache?.Store(trimmed, allRequests[leadIndex], engineKind, ct);
                foreach (var targetIdx in fanout[leadIndex])
                {
                    yield return new ParagraphAnswer(targetIdx, trimmed);
                }
            }
        }
        finally
        {
            if (enumerator is not null)
            {
                await enumerator.DisposeAsync().ConfigureAwait(false);
            }
        }
    }

    private static bool IsRecoverableBatchFailure(EngineException ex, EngineKind engineKind, bool hasFallback) =>
        hasFallback || (engineKind.IsAi() && ex.Kind is EngineErrorKind.InvalidResponse or EngineErrorKind.Incomplete);

    public static async IAsyncEnumerable<ParagraphAnswer> TranslateParagraphsAsync(
        this Translator translator,
        IReadOnlyList<TranslationRequest> requests,
        int maxConcurrency = FallbackConcurrency,
        [EnumeratorCancellation] CancellationToken ct = default)
    {
        if (requests.Count == 0)
        {
            yield break;
        }

        var answered = new HashSet<int>();
        var batchState = new BatchRunState();

        if (requests.Count > 1 &&
            translator.Primary is IParagraphBatchEngine)
        {
            await foreach (var batched in BatchedAnswersCoreAsync(translator, requests, batchState, ct).ConfigureAwait(false))
            {
                if (answered.Add(batched.Index))
                {
                    yield return batched;
                }
            }
        }

        var remaining = new List<int>();
        for (var i = 0; i < requests.Count; i++)
        {
            if (!answered.Contains(i))
            {
                if (ImageLanguage.IsLiteral(requests[i].Text))
                {
                    answered.Add(i);
                    yield return new ParagraphAnswer(i, requests[i].Text);
                }
                else
                {
                    remaining.Add(i);
                }
            }
        }

        if (remaining.Count == 0)
        {
            yield break;
        }

        // WHY: Once a primary batch fails or hits FirstPieceTimeout with a configured fallback (Google Cloud -> OnDevice), route unanswered paragraphs straight to the fallback engine.
        if (batchState.PrimaryFailedOrTimedOut && translator.Fallback is not null && !ct.IsCancellationRequested)
        {
            var fallbackTranslator = new Translator(translator.Fallback)
            {
                Cache = translator.Cache,
                BypassCacheReads = translator.BypassCacheReads,
            };
            var fallbackRequests = remaining.Select(i => requests[i]).ToList();
            await foreach (var fb in fallbackTranslator.TranslateParagraphsAsync(fallbackRequests, maxConcurrency, ct).ConfigureAwait(false))
            {
                var origIdx = remaining[fb.Index];
                if (answered.Add(origIdx))
                {
                    yield return new ParagraphAnswer(origIdx, fb.Text);
                }
            }

            yield break;
        }

        var concurrency = Math.Max(1, maxConcurrency);
        var channel = Channel.CreateUnbounded<ParagraphAnswer>();
        using var semaphore = new SemaphoreSlim(concurrency, concurrency);

        var producer = Task.Run(async () =>
        {
            Exception? firstException = null;
            var tasks = remaining.Select(async index =>
            {
                await semaphore.WaitAsync(ct).ConfigureAwait(false);
                try
                {
                    var sb = new System.Text.StringBuilder();
                    await foreach (var ev in translator.TranslateAsync(requests[index], ct).ConfigureAwait(false))
                    {
                        switch (ev)
                        {
                            case TranslationEvent.FellBack:
                                sb.Clear();
                                break;
                            case TranslationEvent.Piece piece:
                                sb.Append(piece.Text);
                                break;
                        }
                    }

                    var result = sb.ToString().Trim();
                    if (result.Length > 0)
                    {
                        await channel.Writer.WriteAsync(new ParagraphAnswer(index, result), ct).ConfigureAwait(false);
                    }
                }
                catch (Exception ex) when (ex is not OperationCanceledException || !ct.IsCancellationRequested)
                {
                    Interlocked.CompareExchange(ref firstException, ex, null);
                }
                finally
                {
                    semaphore.Release();
                }
            }).ToArray();

            try
            {
                await Task.WhenAll(tasks).ConfigureAwait(false);
                if (answered.Count == 0 && firstException is not null && channel.Reader.Count == 0)
                {
                    channel.Writer.TryComplete(firstException);
                    return;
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
            while (channel.Reader.TryRead(out var item))
            {
                if (answered.Add(item.Index))
                {
                    yield return item;
                }
            }
        }

        await producer.ConfigureAwait(false);
    }
}
