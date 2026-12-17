using Glossa.Core;

namespace Glossa.Capture;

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
        IReadOnlyList<RecognizedLine> Lines,
        DateTimeOffset ExpiresAt);

    private readonly object _lock = new();
    private readonly TimeSpan _ttl;
    private readonly TimeProvider _timeProvider;

    private bool _enabled;
    private long _generation;
    private CachedEntry? _entry;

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
            _generation++;
            _entry = null;
            _enabled = enabled;
        }
    }

    public void Clear()
    {
        lock (_lock)
        {
            _generation++;
            _entry = null;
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
        ArgumentNullException.ThrowIfNull(freshCrop);
        ArgumentNullException.ThrowIfNull(recognizeAsync);
        ct.ThrowIfCancellationRequested();

        bool frameFitsBudget = IsEligibleFrame(freshCrop);
        long callGeneration;
        bool cacheEnabled;

        lock (_lock)
        {
            _generation++;
            callGeneration = _generation;
            cacheEnabled = _enabled;

            if (cacheEnabled && frameFitsBudget && _entry is { } existing)
            {
                if (existing.ExpiresAt > _timeProvider.GetUtcNow() &&
                    existing.Region == region &&
                    existing.PixelWidth == freshCrop.PixelWidth &&
                    existing.PixelHeight == freshCrop.PixelHeight &&
                    Math.Abs(existing.DpiScale - freshCrop.DpiScale) < 0.001 &&
                    existing.BgraPixels.AsSpan().SequenceEqual(freshCrop.BgraPixels))
                {
                    return existing.Lines;
                }

                // WHY: Discarding stale pixels first bounds retained memory even if OCR fails.
                _entry = null;
            }
            else
            {
                _entry = null;
            }
        }

        if (!cacheEnabled || !frameFitsBudget)
        {
            return await recognizeAsync(freshCrop, ct).ConfigureAwait(false);
        }

        var recognized = await recognizeAsync(freshCrop, ct).ConfigureAwait(false);
        ct.ThrowIfCancellationRequested();

        if (_ttl <= TimeSpan.Zero)
        {
            return recognized;
        }

        DateTimeOffset expiresAt = _timeProvider.GetUtcNow().Add(_ttl);
        byte[] pixelCopy = [.. freshCrop.BgraPixels];

        lock (_lock)
        {
            // WHY: A later lookup or a privacy setting change can invalidate this result while OCR runs.
            if (_enabled && _generation == callGeneration && expiresAt > _timeProvider.GetUtcNow())
            {
                _entry = new CachedEntry(
                    Region: region,
                    PixelWidth: freshCrop.PixelWidth,
                    PixelHeight: freshCrop.PixelHeight,
                    DpiScale: freshCrop.DpiScale,
                    BgraPixels: pixelCopy,
                    Lines: recognized,
                    ExpiresAt: expiresAt);
            }
        }

        return recognized;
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
