using System.Runtime.CompilerServices;
using System.Text;
using System.Threading.Channels;

namespace Glossa.Core;

public sealed class Translator
{
    public static readonly TimeSpan DefaultFirstPieceTimeout = TimeSpan.FromSeconds(5);
    public static readonly TimeSpan DefaultNoFallbackTimeout = TimeSpan.FromSeconds(30);

    public ITranslationEngine Primary { get; }
    public ITranslationEngine? Fallback { get; }
    public TranslationCache? Cache { get; init; }
    // WHY: A manual retranslation needs a fresh answer but should still update this entry on success.
    public bool BypassCacheReads { get; init; }
    public bool AlignsWords { get; init; }
    public TimeSpan FirstPieceTimeout { get; }
    public TimeSpan NoFallbackTimeout { get; }

    public Translator(
        ITranslationEngine primary,
        ITranslationEngine? fallback = null,
        TimeSpan? firstPieceTimeout = null,
        TimeSpan? noFallbackTimeout = null)
    {
        Primary = primary ?? throw new ArgumentNullException(nameof(primary));
        // WHY: ADR-0002 permits automatic fallback only from Google Cloud to the local engine.
        Fallback = CanAutoFallback(primary.Kind, fallback?.Kind) ? fallback : null;
        FirstPieceTimeout = firstPieceTimeout ?? DefaultFirstPieceTimeout;
        NoFallbackTimeout = noFallbackTimeout ?? DefaultNoFallbackTimeout;
    }

    public static bool CanAutoFallback(EngineKind primary, EngineKind? fallback) =>
        primary == EngineKind.GoogleCloud && fallback == EngineKind.OnDevice;

    public static EngineException ReasonFor(Exception error) => error switch
    {
        EngineException engineEx => engineEx,
        _ => new EngineException(EngineErrorKind.InvalidResponse, "Couldn't complete the request."),
    };

    public async IAsyncEnumerable<TranslationEvent> TranslateAsync(
        TranslationRequest request,
        [EnumeratorCancellation] CancellationToken ct = default)
    {
        var align = AlignsWords && Primary is IWordAligningEngine && Primary.Kind == EngineKind.OnDevice;
        var effectiveFallback = Fallback;
        var primaryTimeout = effectiveFallback is null ? NoFallbackTimeout : FirstPieceTimeout;

        yield return new TranslationEvent.Started(Primary.Kind);

        var hasCacheKey = Cache is not null && TranslationCache.Key.TryCreate(request, Primary.Kind, out _);
        if (!BypassCacheReads &&
            Cache is not null &&
            TranslationCache.Key.TryCreate(request, Primary.Kind, out var primaryKey) &&
            Cache.GetAnswer(primaryKey, aligned: align) is { } cachedAnswer)
        {
            ct.ThrowIfCancellationRequested();
            yield return new TranslationEvent.Piece(cachedAnswer.Text);
            if (align && cachedAnswer.Alignment is not null)
            {
                yield return new TranslationEvent.WordAlignment(cachedAnswer.Alignment);
            }
            yield break;
        }

        Exception? primaryFailure = null;
        TranslationAnswer? collectedAnswer = null;

        var primaryChannel = Channel.CreateUnbounded<TranslationEvent>();
        var primaryRunTask = Task.Run(async () =>
        {
            try
            {
                var ans = await RunEngineAsync(
                    Primary,
                    request,
                    primaryTimeout,
                    primaryChannel.Writer,
                    collectForCache: hasCacheKey,
                    align: align,
                    ct).ConfigureAwait(false);
                primaryChannel.Writer.TryComplete();
                return ans;
            }
            catch (Exception ex)
            {
                _ = ex;
                primaryChannel.Writer.TryComplete();
                throw;
            }
        }, CancellationToken.None);

        while (await primaryChannel.Reader.WaitToReadAsync(ct).ConfigureAwait(false))
        {
            while (primaryChannel.Reader.TryRead(out var ev))
            {
                ct.ThrowIfCancellationRequested();
                yield return ev;
            }
        }

        try
        {
            collectedAnswer = await primaryRunTask.ConfigureAwait(false);
        }
        catch (Exception ex)
        {
            if (ct.IsCancellationRequested)
            {
                throw new OperationCanceledException(ct);
            }
            primaryFailure = ex;
        }

        if (primaryFailure is null)
        {
            ct.ThrowIfCancellationRequested();
            if (Cache is not null &&
                collectedAnswer is not null &&
                TranslationCache.Key.TryCreate(request, Primary.Kind, out var storeKey))
            {
                Cache.Store(collectedAnswer, storeKey, request.Analysis, ct);
            }
            yield break;
        }

        if (effectiveFallback is null || ct.IsCancellationRequested)
        {
            if (ct.IsCancellationRequested)
            {
                throw new OperationCanceledException(ct);
            }
            throw ReasonFor(primaryFailure);
        }

        var reason = ReasonFor(primaryFailure);
        yield return new TranslationEvent.FellBack(Primary.Kind, effectiveFallback.Kind, reason.Kind, reason.Message);
        yield return new TranslationEvent.Started(effectiveFallback.Kind);

        ct.ThrowIfCancellationRequested();
        if (!BypassCacheReads &&
            Cache is not null &&
            TranslationCache.Key.TryCreate(request, effectiveFallback.Kind, out var fallbackKey) &&
            Cache.GetResult(request, effectiveFallback.Kind) is { } cachedFallback)
        {
            ct.ThrowIfCancellationRequested();
            yield return new TranslationEvent.Piece(cachedFallback);
            yield break;
        }

        var fallbackChannel = Channel.CreateUnbounded<TranslationEvent>();
        var fallbackRunTask = Task.Run(async () =>
        {
            try
            {
                await RunEngineAsync(
                    effectiveFallback,
                    request,
                    NoFallbackTimeout,
                    fallbackChannel.Writer,
                    collectForCache: false,
                    align: false,
                    ct).ConfigureAwait(false);
                fallbackChannel.Writer.TryComplete();
            }
            catch (Exception ex)
            {
                _ = ex;
                fallbackChannel.Writer.TryComplete();
                throw;
            }
        }, CancellationToken.None);

        while (await fallbackChannel.Reader.WaitToReadAsync(ct).ConfigureAwait(false))
        {
            while (fallbackChannel.Reader.TryRead(out var ev))
            {
                ct.ThrowIfCancellationRequested();
                yield return ev;
            }
        }

        try
        {
            await fallbackRunTask.ConfigureAwait(false);
        }
        catch (Exception ex)
        {
            if (ct.IsCancellationRequested)
            {
                throw new OperationCanceledException(ct);
            }
            throw ReasonFor(ex);
        }
    }

    private static async Task<TranslationAnswer?> RunEngineAsync(
        ITranslationEngine engine,
        TranslationRequest request,
        TimeSpan firstPieceTimeout,
        ChannelWriter<TranslationEvent> writer,
        bool collectForCache,
        bool align,
        CancellationToken consumerCt)
    {
        consumerCt.ThrowIfCancellationRequested();

        using var firstPieceTimeoutCts = new CancellationTokenSource();
        using var linkedCts = CancellationTokenSource.CreateLinkedTokenSource(consumerCt, firstPieceTimeoutCts.Token);
        var engineToken = linkedCts.Token;

        var gotFirstPiece = 0;
        using var timerRegistration = StartFirstPieceTimer(firstPieceTimeout, firstPieceTimeoutCts, () => Volatile.Read(ref gotFirstPiece) != 0);

        try
        {
            if (align && engine is IWordAligningEngine aligning)
            {
                var answer = await aligning.TranslateWithAlignmentAsync(request, engineToken).ConfigureAwait(false);
                consumerCt.ThrowIfCancellationRequested();
                if (string.IsNullOrWhiteSpace(answer.Text))
                {
                    throw new EngineException(EngineErrorKind.InvalidResponse, "The engine returned no text.");
                }

                Interlocked.Exchange(ref gotFirstPiece, 1);
                await writer.WriteAsync(new TranslationEvent.Piece(answer.Text), consumerCt).ConfigureAwait(false);
                if (answer.Alignment is not null)
                {
                    await writer.WriteAsync(new TranslationEvent.WordAlignment(answer.Alignment), consumerCt).ConfigureAwait(false);
                }

                return collectForCache ? answer : null;
            }

            var sb = collectForCache ? new StringBuilder() : null;
            var collectedByteCount = 0;
            var started = false;

            await foreach (var piece in engine.TranslateAsync(request, engineToken).ConfigureAwait(false))
            {
                consumerCt.ThrowIfCancellationRequested();
                if (string.IsNullOrEmpty(piece))
                {
                    continue;
                }

                if (!started)
                {
                    if (string.IsNullOrWhiteSpace(piece))
                    {
                        continue;
                    }

                    started = true;
                    Interlocked.Exchange(ref gotFirstPiece, 1);
                }

                await writer.WriteAsync(new TranslationEvent.Piece(piece), consumerCt).ConfigureAwait(false);

                if (sb is not null)
                {
                    var pieceBytes = Encoding.UTF8.GetByteCount(piece);
                    if (collectedByteCount + pieceBytes <= TranslationCache.MaxResultBytes)
                    {
                        sb.Append(piece);
                        collectedByteCount += pieceBytes;
                    }
                    else
                    {
                        sb = null;
                    }
                }
            }

            consumerCt.ThrowIfCancellationRequested();
            if (!started)
            {
                throw new EngineException(EngineErrorKind.InvalidResponse, "The engine returned no text.");
            }

            return sb is not null ? new TranslationAnswer(sb.ToString()) : null;
        }
        catch (OperationCanceledException) when (!consumerCt.IsCancellationRequested && firstPieceTimeoutCts.IsCancellationRequested)
        {
            throw new EngineException(EngineErrorKind.Timeout, "Timed out waiting for the first translation response.");
        }
    }

    private static IDisposable? StartFirstPieceTimer(
        TimeSpan timeout,
        CancellationTokenSource timeoutCts,
        Func<bool> hasFirstPiece)
    {
        if (timeout <= TimeSpan.Zero)
        {
            timeoutCts.Cancel();
            return null;
        }

        if (timeout == Timeout.InfiniteTimeSpan)
        {
            return null;
        }

        var timer = new Timer(_ =>
        {
            if (!hasFirstPiece())
            {
                try
                {
                    timeoutCts.Cancel();
                }
                catch (ObjectDisposedException)
                {
                }
            }
        }, null, timeout, Timeout.InfiniteTimeSpan);

        return timer;
    }
}
