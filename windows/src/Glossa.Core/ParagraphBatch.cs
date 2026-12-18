using System.Runtime.CompilerServices;
using System.Threading.Channels;

namespace Glossa.Core;

public static class ParagraphBatch
{
    public const int MaxBatchSize = 48;
    public const int FallbackConcurrency = 3;

    public static async IAsyncEnumerable<ParagraphAnswer> BatchedAnswersAsync(
        this Translator translator,
        IReadOnlyList<TranslationRequest> requests,
        [EnumeratorCancellation] CancellationToken ct = default)
    {
        if (requests.Count <= 1 ||
            translator.Primary.Kind != EngineKind.OnDevice ||
            translator.Primary is not IParagraphBatchEngine batchEngine)
        {
            yield break;
        }

        var missing = new List<int>(requests.Count);
        for (var i = 0; i < requests.Count; i++)
        {
            ct.ThrowIfCancellationRequested();
            if (!translator.BypassCacheReads && translator.Cache?.GetResult(requests[i], EngineKind.OnDevice) is { } hit)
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
            var target = TargetLanguageRule.NormalizeLanguageId(req.TargetLanguage);

            if (!string.IsNullOrEmpty(source) && string.Equals(source, target, StringComparison.OrdinalIgnoreCase))
            {
                yield return new ParagraphAnswer(originalIndex, req.Text);
                continue;
            }

            var groupKey = (source, target);
            if (!groups.TryGetValue(groupKey, out var indices))
            {
                indices = [];
                groups[groupKey] = indices;
            }
            indices.Add(originalIndex);
        }

        using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        if (translator.NoFallbackTimeout > TimeSpan.Zero && translator.NoFallbackTimeout != Timeout.InfiniteTimeSpan)
        {
            timeoutCts.CancelAfter(translator.NoFallbackTimeout);
        }

        foreach (var (_, groupIndices) in groups.OrderBy(g => g.Value[0]))
        {
            if (groupIndices.Count <= 1)
            {
                continue;
            }

            for (var offset = 0; offset < groupIndices.Count; offset += MaxBatchSize)
            {
                if (timeoutCts.IsCancellationRequested)
                {
                    ct.ThrowIfCancellationRequested();
                    yield break;
                }

                var count = Math.Min(MaxBatchSize, groupIndices.Count - offset);
                var sliceIndices = groupIndices.GetRange(offset, count);
                var sliceRequests = sliceIndices.Select(idx => requests[idx]).ToList();
                var answeredInSlice = new HashSet<int>();

                IAsyncEnumerator<ParagraphAnswer>? enumerator = null;
                try
                {
                    enumerator = batchEngine.TranslateBatchAsync(sliceRequests, timeoutCts.Token).GetAsyncEnumerator(timeoutCts.Token);
                    while (true)
                    {
                        bool hasNext;
                        try
                        {
                            hasNext = await enumerator.MoveNextAsync().ConfigureAwait(false);
                        }
                        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
                        {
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

                        var originalIndex = sliceIndices[part.Index];
                        translator.Cache?.Store(trimmed, requests[originalIndex], EngineKind.OnDevice, ct);
                        yield return new ParagraphAnswer(originalIndex, trimmed);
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
        }
    }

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

        if (requests.Count > 1 &&
            translator.Primary.Kind == EngineKind.OnDevice &&
            translator.Primary is IParagraphBatchEngine)
        {
            await foreach (var batched in translator.BatchedAnswersAsync(requests, ct).ConfigureAwait(false))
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
