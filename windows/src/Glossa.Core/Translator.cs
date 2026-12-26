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
        // WHY: Automatic fallback runs only from Google Cloud to the local engine.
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
        var next = Primary;
        while (true)
        {
            var engine = next;
            ct.ThrowIfCancellationRequested();
            yield return new TranslationEvent.Started(engine.Kind);
            ct.ThrowIfCancellationRequested();

            bool primary = engine == Primary;
            bool align = primary && AlignsWords && engine is IWordAligningEngine && engine.Kind == EngineKind.OnDevice;
            var timeout = primary && Fallback is not null ? FirstPieceTimeout : NoFallbackTimeout;
            // WHY: A manual refresh targets only the chosen engine. A fallback
            // must neither read nor overwrite another engine's cache on refresh.
            TranslationCache.Key key = default;
            bool cacheable = Cache is not null && (primary || !BypassCacheReads) &&
                TranslationCache.Key.TryCreate(request, engine.Kind, out key);
            if (cacheable && !BypassCacheReads && Cache!.GetAnswer(key, align) is { } cached)
            {
                yield return new TranslationEvent.Piece(cached.Text);
                ct.ThrowIfCancellationRequested();
                if (align && cached.Alignment is not null)
                    yield return new TranslationEvent.WordAlignment(cached.Alignment);
                yield break;
            }

            using var attempt = CancellationTokenSource.CreateLinkedTokenSource(ct);
            var token = attempt.Token;
            var channel = Channel.CreateUnbounded<TranslationEvent>(new() { SingleReader = true, SingleWriter = true });
            var producer = Task.Run(async () =>
            {
                try
                {
                    var answer = await RunEngineAsync(engine, request, channel.Writer, cacheable, align, token)
                        .ConfigureAwait(false);
                    return (Answer: answer, Failure: (EngineException?)null);
                }
                catch (Exception error)
                {
                    return (Answer: (TranslationAnswer?)null, Failure: ReasonFor(error));
                }
                finally
                {
                    channel.Writer.TryComplete();
                }
            }, CancellationToken.None);

            TranslationAnswer? result = null;
            EngineException? failure;
            try
            {
                if (await WaitForFirstResponseAsync(channel.Reader, timeout, ct).ConfigureAwait(false))
                {
                    await foreach (var item in channel.Reader.ReadAllAsync(ct).ConfigureAwait(false))
                    {
                        ct.ThrowIfCancellationRequested();
                        yield return item;
                    }
                    (result, failure) = await producer.ConfigureAwait(false);
                }
                else
                {
                    failure = new EngineException(EngineErrorKind.Timeout, "Timed out waiting for the first translation response.");
                }
            }
            finally
            {
                // WHY: Neither a timeout nor an early exit by the reader should wait for a stalled provider.
                if (!producer.IsCompleted) attempt.Cancel();
            }

            ct.ThrowIfCancellationRequested();
            if (failure is null)
            {
                if (cacheable && result is not null) Cache!.Store(result, key, request.Analysis, ct);
                yield break;
            }

            if (!primary || Fallback is null) throw failure;
            yield return new TranslationEvent.FellBack(engine.Kind, Fallback.Kind, failure.Kind, failure.Message);
            next = Fallback;
        }
    }

    private static async Task<bool> WaitForFirstResponseAsync(
        ChannelReader<TranslationEvent> reader, TimeSpan timeout, CancellationToken ct)
    {
        if (timeout == Timeout.InfiniteTimeSpan) return true;
        if (timeout <= TimeSpan.Zero) return false;

        // WHY: Wait for the first nonblank piece or channel closure. Subsequent
        // pieces of a slow stream are not subject to the first-response deadline.
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(ct);
        deadline.CancelAfter(timeout);
        try
        {
            await reader.WaitToReadAsync(deadline.Token).ConfigureAwait(false);
            return true;
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            return false;
        }
    }

    private static async Task<TranslationAnswer?> RunEngineAsync(
        ITranslationEngine engine,
        TranslationRequest request,
        ChannelWriter<TranslationEvent> writer,
        bool collectForCache,
        bool align,
        CancellationToken ct)
    {
        ct.ThrowIfCancellationRequested();

        if (align && engine is IWordAligningEngine aligning)
        {
            var answer = await aligning.TranslateWithAlignmentAsync(request, ct).ConfigureAwait(false);
            ct.ThrowIfCancellationRequested();
            if (string.IsNullOrWhiteSpace(answer.Text))
            {
                throw new EngineException(EngineErrorKind.InvalidResponse, "The engine returned no text.");
            }

            await writer.WriteAsync(new TranslationEvent.Piece(answer.Text), ct).ConfigureAwait(false);
            if (answer.Alignment is not null)
            {
                await writer.WriteAsync(new TranslationEvent.WordAlignment(answer.Alignment), ct).ConfigureAwait(false);
            }

            return collectForCache ? answer : null;
        }

        var sb = collectForCache ? new StringBuilder() : null;
        var collectedByteCount = 0;
        var started = false;

        await foreach (var piece in engine.TranslateAsync(request, ct).ConfigureAwait(false))
        {
            ct.ThrowIfCancellationRequested();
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
            }

            await writer.WriteAsync(new TranslationEvent.Piece(piece), ct).ConfigureAwait(false);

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

        ct.ThrowIfCancellationRequested();
        if (!started)
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "The engine returned no text.");
        }

        return sb is not null ? new TranslationAnswer(sb.ToString()) : null;
    }
}
