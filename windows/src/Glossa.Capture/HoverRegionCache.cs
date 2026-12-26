using Glossa.Core;

namespace Glossa.Capture;

// WHY: A second pass is useful only when the first omitted some of the
// crop. Its result belongs to that same frame and never renews its lifetime.
internal sealed record HoverReading(IReadOnlyList<RecognizedLine> Lines, bool CanExpand)
{
    internal IReadOnlyList<RecognizedLine>? FullLines { get; set; }
}

public sealed class HoverRegionCache
{
    public const int MaxFrameBytes = 4 * 1024 * 1024;
    public static readonly TimeSpan DefaultTtl = TimeSpan.FromSeconds(2);

    private sealed record CachedEntry(
        PixelRect Region,
        int PixelWidth,
        int PixelHeight,
        double DpiScale,
        byte[] BgraPixels,
        HoverReading Reading,
        DateTimeOffset ExpiresAt);

    private readonly object _lock = new();
    private readonly TimeSpan _ttl;
    private readonly TimeProvider _timeProvider;

    private bool _enabled;
    private long _generation;
    private CachedEntry? _entry;
    private ITimer? _expiry;

    public HoverRegionCache(TimeSpan? ttl = null, TimeProvider? timeProvider = null)
    {
        _ttl = ttl ?? DefaultTtl;
        _timeProvider = timeProvider ?? TimeProvider.System;
    }

    public bool IsEnabled
    {
        get
        {
            lock (_lock)
            {
                return _enabled;
            }
        }
    }

    public bool HasActiveEntry
    {
        get
        {
            lock (_lock)
            {
                return _entry is not null && _entry.ExpiresAt > _timeProvider.GetUtcNow();
            }
        }
    }

    // WHY: Disabling retention must also prevent pending reads from repopulating the cache.
    public void SetEnabled(bool enabled)
    {
        lock (_lock)
        {
            Invalidate();
            _enabled = enabled;
        }
    }

    public void Clear()
    {
        lock (_lock)
        {
            Invalidate();
        }
    }

    private void Invalidate()
    {
        _generation++;
        _entry = null;
        _expiry?.Dispose();
        _expiry = null;
    }

    // WHY: Evict pixels even if the user never presses F5 again. A late timer
    // must not evict a new frame, and a hit must not renew the original lease.
    private void Expire(object? pixels)
    {
        lock (_lock)
        {
            if (ReferenceEquals(_entry?.BgraPixels, pixels)) Invalidate();
        }
    }

    public PixelRect ResolveHoverRegion(
        PhysicalPoint cursorPhysical,
        MonitorInfo monitor,
        double logicalWidth = 900,
        double logicalHeight = 160)
    {
        PixelRect normal = VirtualDesktopGeometry.ComputeHoverCropPixelRect(
            cursorPhysical,
            monitor,
            logicalWidth,
            logicalHeight);

        lock (_lock)
        {
            if (!_enabled || _entry is null || _entry.ExpiresAt <= _timeProvider.GetUtcNow())
            {
                return normal;
            }

            PixelRect prev = _entry.Region;
            if (!monitor.PhysicalBounds.Contains(prev) ||
                prev.Width != normal.Width ||
                prev.Height != normal.Height)
            {
                return normal;
            }

            if (Math.Abs(prev.MidX - normal.MidX) <= normal.Width / 5.0 &&
                Math.Abs(prev.MidY - normal.MidY) <= normal.Height / 5.0)
            {
                return prev;
            }

            return normal;
        }
    }

    public async Task<IReadOnlyList<RecognizedLine>> GetOrRecognizeAsync(
        CapturedBitmap freshCrop,
        PixelRect region,
        Func<CapturedBitmap, CancellationToken, Task<IReadOnlyList<RecognizedLine>>> recognizeAsync,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(recognizeAsync);
        var reading = await ReadAsync(freshCrop, region, async (bmp, token) =>
            new HoverReading(await recognizeAsync(bmp, token).ConfigureAwait(false), CanExpand: false), ct)
            .ConfigureAwait(false);
        return reading.Lines;
    }

    internal async Task<HoverReading> ReadAsync(
        CapturedBitmap freshCrop,
        PixelRect region,
        Func<CapturedBitmap, CancellationToken, Task<HoverReading>> recognizeAsync,
        CancellationToken ct)
    {
        ArgumentNullException.ThrowIfNull(freshCrop);
        ArgumentNullException.ThrowIfNull(recognizeAsync);
        ct.ThrowIfCancellationRequested();

        long generation;
        bool retain;
        lock (_lock)
        {
            retain = _enabled && _ttl > TimeSpan.Zero && IsEligibleFrame(freshCrop);
            if (_entry is { } cached)
            {
                if (retain && cached.ExpiresAt > _timeProvider.GetUtcNow() &&
                    cached.Region == region && cached.PixelWidth == freshCrop.PixelWidth &&
                    cached.PixelHeight == freshCrop.PixelHeight && cached.DpiScale == freshCrop.DpiScale &&
                    cached.BgraPixels.AsSpan().SequenceEqual(freshCrop.BgraPixels))
                    return cached.Reading;
                Invalidate();
            }
            generation = ++_generation;
        }

        var reading = await recognizeAsync(freshCrop, ct).ConfigureAwait(false);
        ct.ThrowIfCancellationRequested();
        if (!retain) return reading;

        byte[] pixels = [.. freshCrop.BgraPixels];
        lock (_lock)
        {
            if (_enabled && _generation == generation && !ct.IsCancellationRequested)
            {
                _entry = new CachedEntry(region, freshCrop.PixelWidth, freshCrop.PixelHeight, freshCrop.DpiScale,
                    pixels, reading, _timeProvider.GetUtcNow() + _ttl);
                _expiry = _timeProvider.CreateTimer(Expire, pixels, _ttl, Timeout.InfiniteTimeSpan);
            }
        }
        return reading;
    }

    public static bool IsEligibleFrame(CapturedBitmap bitmap)
    {
        if (bitmap.PixelWidth <= 0 || bitmap.PixelHeight <= 0)
        {
            return false;
        }

        long expectedBytes = (long)bitmap.PixelWidth * bitmap.PixelHeight * 4L;
        return expectedBytes > 0 &&
               expectedBytes <= MaxFrameBytes &&
               bitmap.BgraPixels.Length == expectedBytes;
    }
}
