using System.Buffers.Binary;
using System.IO;
using System.IO.Compression;
using System.Runtime.InteropServices;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Glossa.Core;

namespace Glossa.Capture;

public enum ClipboardImageCopyResult
{
    Copied,
    Superseded,
    Failed,
}

public sealed record MonitorInfo(
    nint MonitorHandle,
    string DeviceName,
    PixelRect PhysicalBounds,
    ScreenRect LogicalBounds,
    uint DpiX,
    uint DpiY,
    bool IsPrimary)
{
    public double DpiScale => DpiX > 0 ? DpiX / 96.0 : 1.0;

    public static MonitorInfo Create(
        nint monitorHandle,
        string deviceName,
        PixelRect physicalBounds,
        uint dpiX,
        uint dpiY,
        bool isPrimary,
        ScreenRect? explicitLogicalBounds = null)
    {
        double scaleX = dpiX > 0 ? dpiX / 96.0 : 1.0;
        double scaleY = dpiY > 0 ? dpiY / 96.0 : 1.0;
        ScreenRect logical = explicitLogicalBounds ?? new ScreenRect(
            physicalBounds.X / scaleX,
            physicalBounds.Y / scaleY,
            physicalBounds.Width / scaleX,
            physicalBounds.Height / scaleY);

        return new MonitorInfo(monitorHandle, deviceName, physicalBounds, logical, dpiX, dpiY, isPrimary);
    }
}

public sealed class CapturedBitmap
{
    private readonly byte[] _bgraPixels;
    private byte[]? _pngBytes;
    private readonly object _pngLock = new();

    public int PixelWidth { get; }
    public int PixelHeight { get; }
    public double DpiScale { get; }
    public int Stride => PixelWidth * 4;

    public byte[] BgraPixels => _bgraPixels;

    public byte[] PngBytes
    {
        get
        {
            var cached = Volatile.Read(ref _pngBytes);
            if (cached is not null)
            {
                return cached;
            }

            lock (_pngLock)
            {
                _pngBytes ??= PngCodec.EncodeBgra32(_bgraPixels, PixelWidth, PixelHeight, DpiScale);
                return _pngBytes;
            }
        }
    }

    public CapturedBitmap(
        byte[] bgraPixels,
        int pixelWidth,
        int pixelHeight,
        double dpiScale = 1.0,
        byte[]? preEncodedPngBytes = null)
    {
        ArgumentNullException.ThrowIfNull(bgraPixels);
        if (pixelWidth <= 0) throw new ArgumentOutOfRangeException(nameof(pixelWidth));
        if (pixelHeight <= 0) throw new ArgumentOutOfRangeException(nameof(pixelHeight));

        int expectedLen = checked(pixelWidth * pixelHeight * 4);
        if (bgraPixels.Length < expectedLen)
        {
            throw new ArgumentException(
                $"BGRA pixel buffer length ({bgraPixels.Length}) is smaller than {pixelWidth}x{pixelHeight}x4 ({expectedLen}).",
                nameof(bgraPixels));
        }

        if (bgraPixels.Length == expectedLen)
        {
            _bgraPixels = [.. bgraPixels];
        }
        else
        {
            _bgraPixels = new byte[expectedLen];
            Buffer.BlockCopy(bgraPixels, 0, _bgraPixels, 0, expectedLen);
        }

        PixelWidth = pixelWidth;
        PixelHeight = pixelHeight;
        DpiScale = dpiScale > 0 ? dpiScale : 1.0;
        _pngBytes = preEncodedPngBytes is { Length: > 0 } ? [.. preEncodedPngBytes] : null;
    }

    private CapturedBitmap(byte[] ownedBgraPixels, int pixelWidth, int pixelHeight, double dpiScale, byte[]? ownedPngBytes, bool adoptDirectly)
    {
        _ = adoptDirectly;
        _bgraPixels = ownedBgraPixels;
        PixelWidth = pixelWidth;
        PixelHeight = pixelHeight;
        DpiScale = dpiScale > 0 ? dpiScale : 1.0;
        _pngBytes = ownedPngBytes;
    }

    // WHY: Internal capture and crop paths freshly allocate exact-sized buffers; adopting directly avoids copying 33MB+ 4K frames twice.
    internal static CapturedBitmap WrapOwnedPixels(
        byte[] ownedBgraPixels,
        int pixelWidth,
        int pixelHeight,
        double dpiScale = 1.0,
        byte[]? preEncodedPngBytes = null)
    {
        ArgumentNullException.ThrowIfNull(ownedBgraPixels);
        if (pixelWidth <= 0) throw new ArgumentOutOfRangeException(nameof(pixelWidth));
        if (pixelHeight <= 0) throw new ArgumentOutOfRangeException(nameof(pixelHeight));
        int expectedLen = checked(pixelWidth * pixelHeight * 4);
        if (ownedBgraPixels.Length != expectedLen)
        {
            return new CapturedBitmap(ownedBgraPixels, pixelWidth, pixelHeight, dpiScale, preEncodedPngBytes);
        }

        byte[]? copiedPng = preEncodedPngBytes is { Length: > 0 } ? [.. preEncodedPngBytes] : null;
        return new CapturedBitmap(ownedBgraPixels, pixelWidth, pixelHeight, dpiScale, copiedPng, adoptDirectly: true);
    }

    public static CapturedBitmap CreateSolidColor(
        int pixelWidth,
        int pixelHeight,
        byte b,
        byte g,
        byte r,
        byte a = 255,
        double dpiScale = 1.0)
    {
        byte[] pixels = new byte[checked(pixelWidth * pixelHeight * 4)];
        for (int i = 0; i < pixels.Length; i += 4)
        {
            pixels[i] = b;
            pixels[i + 1] = g;
            pixels[i + 2] = r;
            pixels[i + 3] = a;
        }

        return WrapOwnedPixels(pixels, pixelWidth, pixelHeight, dpiScale);
    }

    public static CapturedBitmap FromPngBytes(byte[] pngBytes, double? dpiScaleOverride = null)
    {
        ArgumentNullException.ThrowIfNull(pngBytes);
        using var ms = new MemoryStream(pngBytes, writable: false);
        var decoder = new PngBitmapDecoder(ms, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
        BitmapSource frame = decoder.Frames[0];
        if (frame.Format != PixelFormats.Bgra32)
        {
            frame = new FormatConvertedBitmap(frame, PixelFormats.Bgra32, null, 0);
        }

        int width = frame.PixelWidth;
        int height = frame.PixelHeight;
        int stride = width * 4;
        byte[] bgra = new byte[checked(stride * height)];
        frame.CopyPixels(bgra, stride, 0);
        double scale = dpiScaleOverride ?? (frame.DpiX > 0 ? frame.DpiX / 96.0 : 1.0);
        return WrapOwnedPixels(bgra, width, height, scale, pngBytes);
    }

    public CapturedBitmap? Crop(PixelRect relativeRect)
    {
        var bounds = new PixelRect(0, 0, PixelWidth, PixelHeight);
        PixelRect clamped = relativeRect.Intersect(bounds);
        if (clamped.IsEmpty)
        {
            return null;
        }

        int dstStride = clamped.Width * 4;
        byte[] cropped = new byte[checked(dstStride * clamped.Height)];
        int srcStride = Stride;

        for (int row = 0; row < clamped.Height; row++)
        {
            int srcOffset = (clamped.Y + row) * srcStride + clamped.X * 4;
            int dstOffset = row * dstStride;
            Buffer.BlockCopy(_bgraPixels, srcOffset, cropped, dstOffset, dstStride);
        }

        return WrapOwnedPixels(cropped, clamped.Width, clamped.Height, DpiScale);
    }

    public byte[] ToDibBytes()
    {
        const int headerSize = 40;
        int rowBytes = PixelWidth * 4;
        int imageBytes = checked(rowBytes * PixelHeight);
        byte[] dib = new byte[headerSize + imageBytes];
        Span<byte> header = dib.AsSpan(0, headerSize);

        BinaryPrimitives.WriteUInt32LittleEndian(header[0..4], headerSize);
        BinaryPrimitives.WriteInt32LittleEndian(header[4..8], PixelWidth);
        BinaryPrimitives.WriteInt32LittleEndian(header[8..12], PixelHeight); // Positive = standard bottom-up DIB
        BinaryPrimitives.WriteUInt16LittleEndian(header[12..14], 1);
        BinaryPrimitives.WriteUInt16LittleEndian(header[14..16], 32);
        BinaryPrimitives.WriteUInt32LittleEndian(header[16..20], NativeMethods.BI_RGB);
        BinaryPrimitives.WriteUInt32LittleEndian(header[20..24], (uint)imageBytes);
        int ppm = (int)Math.Round(96.0 * DpiScale / 0.0254);
        BinaryPrimitives.WriteInt32LittleEndian(header[24..28], ppm);
        BinaryPrimitives.WriteInt32LittleEndian(header[28..32], ppm);

        for (int row = 0; row < PixelHeight; row++)
        {
            int srcRow = PixelHeight - 1 - row;
            Buffer.BlockCopy(_bgraPixels, srcRow * rowBytes, dib, headerSize + row * rowBytes, rowBytes);
        }

        return dib;
    }
}

public sealed record FrozenDisplaySnapshot(MonitorInfo Monitor, CapturedBitmap Bitmap)
{
    public CapturedBitmap? CropVirtualRect(PixelRect virtualRect)
    {
        PixelRect intersection = virtualRect.Intersect(Monitor.PhysicalBounds);
        if (intersection.IsEmpty)
        {
            return null;
        }

        PixelRect localRect = intersection.Offset(-Monitor.PhysicalBounds.X, -Monitor.PhysicalBounds.Y);
        return Bitmap.Crop(localRect);
    }
}

public sealed record FrozenScreenCapture(
    IReadOnlyList<FrozenDisplaySnapshot> Displays,
    PixelRect VirtualBounds,
    DateTimeOffset CapturedAt)
{
    public const long MaxCompositePixels = 64L * 1024 * 1024;

    public static PixelRect ComputeCoveredVirtualBounds(
        PixelRect virtualSelection,
        IReadOnlyList<MonitorInfo> monitors)
    {
        if (virtualSelection.IsEmpty || monitors.Count == 0)
        {
            return PixelRect.Empty;
        }

        PixelRect covered = PixelRect.Empty;
        foreach (var monitor in monitors)
        {
            PixelRect part = virtualSelection.Intersect(monitor.PhysicalBounds);
            if (!part.IsEmpty)
            {
                covered = covered.Union(part);
            }
        }

        return covered;
    }
    public FrozenDisplaySnapshot? FindDisplayContaining(PhysicalPoint point)
    {
        foreach (var display in Displays)
        {
            if (display.Monitor.PhysicalBounds.Contains(point))
            {
                return display;
            }
        }

        var monitor = VirtualDesktopGeometry.FindMonitorForPhysicalPoint(
            point,
            Displays.Select(d => d.Monitor).ToList());
        return monitor is null
            ? null
            : Displays.FirstOrDefault(d => d.Monitor.PhysicalBounds == monitor.PhysicalBounds);
    }

    public CapturedBitmap? CropVirtualRegion(PixelRect virtualSelection)
    {
        if (virtualSelection.IsEmpty || Displays.Count == 0)
        {
            return null;
        }

        // WHY: A single-display crop needs no virtual desktop composite, but still enforces the 64 MP cap.
        foreach (var display in Displays)
        {
            if (display.Monitor.PhysicalBounds.Contains(virtualSelection))
            {
                if ((long)virtualSelection.Width * virtualSelection.Height > MaxCompositePixels)
                {
                    return null;
                }

                return display.CropVirtualRect(virtualSelection);
            }
        }

        // WHY: A selection can include gaps between monitors with different origins.
        PixelRect coveredUnion = PixelRect.Empty;
        double maxScale = 0;

        foreach (var display in Displays)
        {
            PixelRect part = virtualSelection.Intersect(display.Monitor.PhysicalBounds);
            if (!part.IsEmpty)
            {
                coveredUnion = coveredUnion.Union(part);
                if (display.Monitor.DpiScale > maxScale)
                {
                    maxScale = display.Monitor.DpiScale;
                }
            }
        }

        // WHY: Empty space in a sparse multi-monitor desktop must not trigger an unbounded bitmap allocation.
        if (coveredUnion.IsEmpty || maxScale <= 0 ||
            (long)coveredUnion.Width * coveredUnion.Height > MaxCompositePixels)
        {
            return null;
        }

        byte[] canvas = new byte[checked(coveredUnion.Width * coveredUnion.Height * 4)];
        int canvasStride = coveredUnion.Width * 4;

        foreach (var display in Displays)
        {
            PixelRect part = coveredUnion.Intersect(display.Monitor.PhysicalBounds);
            if (part.IsEmpty)
            {
                continue;
            }

            int srcStartX = part.X - display.Monitor.PhysicalBounds.X;
            int srcStartY = part.Y - display.Monitor.PhysicalBounds.Y;
            int dstStartX = part.X - coveredUnion.X;
            int dstStartY = part.Y - coveredUnion.Y;
            int copyRowBytes = part.Width * 4;
            int srcStride = display.Bitmap.Stride;
            byte[] srcPixels = display.Bitmap.BgraPixels;

            for (int row = 0; row < part.Height; row++)
            {
                int srcOffset = (srcStartY + row) * srcStride + srcStartX * 4;
                int dstOffset = (dstStartY + row) * canvasStride + dstStartX * 4;
                Buffer.BlockCopy(srcPixels, srcOffset, canvas, dstOffset, copyRowBytes);
            }
        }

        return CapturedBitmap.WrapOwnedPixels(canvas, coveredUnion.Width, coveredUnion.Height, maxScale);
    }

    // WHY: Even when a sparse ultra-high-res virtual desktop exceeds 64 MP, the region picker must still open so
    // the user can select a smaller area and crop full native pixels directly from the per-display snapshots.
    public CapturedBitmap? BuildOverlayPreview(long maxPreviewPixels = MaxCompositePixels)
    {
        if (VirtualBounds.IsEmpty || Displays.Count == 0 || maxPreviewPixels <= 0)
        {
            return null;
        }

        long totalPixels = (long)VirtualBounds.Width * VirtualBounds.Height;
        if (totalPixels <= Math.Min(maxPreviewPixels, MaxCompositePixels))
        {
            // WHY: Single-monitor desktops already match VirtualBounds 1:1; returning the snapshot directly saves a full 33MB 4K buffer copy on every F6 press.
            if (Displays.Count == 1 &&
                Displays[0].Monitor.PhysicalBounds == VirtualBounds &&
                Displays[0].Bitmap.PixelWidth == VirtualBounds.Width &&
                Displays[0].Bitmap.PixelHeight == VirtualBounds.Height)
            {
                return Displays[0].Bitmap;
            }

            return CropVirtualRegion(VirtualBounds);
        }

        double ratio = Math.Sqrt((double)maxPreviewPixels / totalPixels);
        int outW = Math.Max(1, (int)Math.Floor(VirtualBounds.Width * ratio));
        int outH = Math.Max(1, (int)Math.Floor(VirtualBounds.Height * ratio));
        while ((long)outW * outH > maxPreviewPixels && (outW > 1 || outH > 1))
        {
            if (outW >= outH && outW > 1) outW--;
            else if (outH > 1) outH--;
        }

        double maxScale = Displays.Max(d => d.Monitor.DpiScale);
        byte[] canvas = new byte[checked(outW * outH * 4)];
        int canvasStride = outW * 4;

        foreach (var display in Displays)
        {
            PixelRect area = display.Monitor.PhysicalBounds;
            int dstX0 = Math.Clamp((int)Math.Floor((double)(area.X - VirtualBounds.X) * outW / VirtualBounds.Width), 0, outW);
            int dstY0 = Math.Clamp((int)Math.Floor((double)(area.Y - VirtualBounds.Y) * outH / VirtualBounds.Height), 0, outH);
            int dstX1 = Math.Clamp((int)Math.Ceiling((double)(area.Right - VirtualBounds.X) * outW / VirtualBounds.Width), dstX0, outW);
            int dstY1 = Math.Clamp((int)Math.Ceiling((double)(area.Bottom - VirtualBounds.Y) * outH / VirtualBounds.Height), dstY0, outH);
            if (dstX1 <= dstX0 || dstY1 <= dstY0) continue;

            byte[] src = display.Bitmap.BgraPixels;
            int srcW = display.Bitmap.PixelWidth;
            int srcH = display.Bitmap.PixelHeight;
            int srcStride = display.Bitmap.Stride;
            int dstW = dstX1 - dstX0;
            int dstH = dstY1 - dstY0;

            for (int dy = 0; dy < dstH; dy++)
            {
                int sy = Math.Clamp((int)((long)dy * srcH / dstH), 0, srcH - 1);
                int dstRowOffset = (dstY0 + dy) * canvasStride + dstX0 * 4;
                int srcRowOffset = sy * srcStride;
                for (int dx = 0; dx < dstW; dx++)
                {
                    int sx = Math.Clamp((int)((long)dx * srcW / dstW), 0, srcW - 1);
                    int s = srcRowOffset + sx * 4;
                    int d = dstRowOffset + dx * 4;
                    canvas[d] = src[s];
                    canvas[d + 1] = src[s + 1];
                    canvas[d + 2] = src[s + 2];
                    canvas[d + 3] = src[s + 3];
                }
            }
        }

        return CapturedBitmap.WrapOwnedPixels(canvas, outW, outH, maxScale);
    }
}

public static class VirtualDesktopGeometry
{
    public const int MinimumSelectionPoints = 4;

    public static MonitorInfo? FindMonitorForPhysicalPoint(
        PhysicalPoint point,
        IReadOnlyList<MonitorInfo> monitors)
    {
        if (monitors.Count == 0)
        {
            return null;
        }

        foreach (var monitor in monitors)
        {
            if (monitor.PhysicalBounds.Contains(point))
            {
                return monitor;
            }
        }

        MonitorInfo? nearest = null;
        double bestDistSq = double.PositiveInfinity;
        foreach (var monitor in monitors)
        {
            double distSq = DistanceSquared(point, monitor.PhysicalBounds);
            if (distSq < bestDistSq)
            {
                bestDistSq = distSq;
                nearest = monitor;
            }
        }

        return nearest;
    }

    public static MonitorInfo? FindMonitorForLogicalPoint(
        ScreenPoint point,
        IReadOnlyList<MonitorInfo> monitors)
    {
        if (monitors.Count == 0)
        {
            return null;
        }

        foreach (var monitor in monitors)
        {
            if (monitor.LogicalBounds.Contains(point))
            {
                return monitor;
            }
        }

        MonitorInfo? nearest = null;
        double bestDistSq = double.PositiveInfinity;
        foreach (var monitor in monitors)
        {
            double distSq = DistanceSquared(point, monitor.LogicalBounds);
            if (distSq < bestDistSq)
            {
                bestDistSq = distSq;
                nearest = monitor;
            }
        }

        return nearest;
    }

    public static PhysicalPoint LogicalToPhysicalPointForPerMonitorDPI(
        ScreenPoint logicalPoint,
        IReadOnlyList<MonitorInfo> monitors)
    {
        var monitor = FindMonitorForLogicalPoint(logicalPoint, monitors);
        if (monitor is null)
        {
            return new PhysicalPoint((int)Math.Round(logicalPoint.X), (int)Math.Round(logicalPoint.Y));
        }

        double scaleX = monitor.LogicalBounds.Width > 0
            ? monitor.PhysicalBounds.Width / monitor.LogicalBounds.Width
            : monitor.DpiScale;
        double scaleY = monitor.LogicalBounds.Height > 0
            ? monitor.PhysicalBounds.Height / monitor.LogicalBounds.Height
            : monitor.DpiScale;

        int physX = monitor.PhysicalBounds.X + (int)Math.Round((logicalPoint.X - monitor.LogicalBounds.X) * scaleX);
        int physY = monitor.PhysicalBounds.Y + (int)Math.Round((logicalPoint.Y - monitor.LogicalBounds.Y) * scaleY);
        return new PhysicalPoint(physX, physY);
    }

    public static ScreenPoint PhysicalToLogicalPointForPerMonitorDPI(
        PhysicalPoint physicalPoint,
        IReadOnlyList<MonitorInfo> monitors)
    {
        var monitor = FindMonitorForPhysicalPoint(physicalPoint, monitors);
        if (monitor is null)
        {
            return new ScreenPoint(physicalPoint.X, physicalPoint.Y);
        }

        double scaleX = monitor.LogicalBounds.Width > 0
            ? monitor.PhysicalBounds.Width / monitor.LogicalBounds.Width
            : monitor.DpiScale;
        double scaleY = monitor.LogicalBounds.Height > 0
            ? monitor.PhysicalBounds.Height / monitor.LogicalBounds.Height
            : monitor.DpiScale;

        double logX = monitor.LogicalBounds.X + (physicalPoint.X - monitor.PhysicalBounds.X) / scaleX;
        double logY = monitor.LogicalBounds.Y + (physicalPoint.Y - monitor.PhysicalBounds.Y) / scaleY;
        return new ScreenPoint(logX, logY);
    }

    public static PixelRect ComputeHoverCropPixelRect(
        PhysicalPoint cursorPhysical,
        MonitorInfo monitor,
        double logicalWidth = 900,
        double logicalHeight = 160)
    {
        PixelRect bounds = monitor.PhysicalBounds;
        if (bounds.IsEmpty)
        {
            return PixelRect.Empty;
        }

        int desiredWidth = Math.Max(1, (int)Math.Round(logicalWidth * monitor.DpiScale));
        int desiredHeight = Math.Max(1, (int)Math.Round(logicalHeight * monitor.DpiScale));

        int width = Math.Min(desiredWidth, bounds.Width);
        int height = Math.Min(desiredHeight, bounds.Height);

        int rawX = (int)Math.Round(cursorPhysical.X - width * 0.5);
        int rawY = (int)Math.Round(cursorPhysical.Y - height * 0.5);

        int clampedX = Math.Clamp(rawX, bounds.Left, bounds.Right - width);
        int clampedY = Math.Clamp(rawY, bounds.Top, bounds.Bottom - height);

        return new PixelRect(clampedX, clampedY, width, height);
    }

    public static PixelRect? LogicalSelectionToMonitorLocalPixelRect(
        ScreenRect logicalSelection,
        MonitorInfo monitor)
    {
        if (logicalSelection.IsEmpty || monitor.LogicalBounds.IsEmpty || monitor.PhysicalBounds.IsEmpty)
        {
            return null;
        }

        double left = Math.Max(logicalSelection.MinX, monitor.LogicalBounds.MinX);
        double top = Math.Max(logicalSelection.MinY, monitor.LogicalBounds.MinY);
        double right = Math.Min(logicalSelection.MaxX, monitor.LogicalBounds.MaxX);
        double bottom = Math.Min(logicalSelection.MaxY, monitor.LogicalBounds.MaxY);

        if (right <= left || bottom <= top)
        {
            return null;
        }

        double scaleX = monitor.PhysicalBounds.Width / monitor.LogicalBounds.Width;
        double scaleY = monitor.PhysicalBounds.Height / monitor.LogicalBounds.Height;

        int minX = Math.Max(0, OutwardFloor((left - monitor.LogicalBounds.MinX) * scaleX));
        int maxX = Math.Min(monitor.PhysicalBounds.Width, OutwardCeiling((right - monitor.LogicalBounds.MinX) * scaleX));
        int minY = Math.Max(0, OutwardFloor((top - monitor.LogicalBounds.MinY) * scaleY));
        int maxY = Math.Min(monitor.PhysicalBounds.Height, OutwardCeiling((bottom - monitor.LogicalBounds.MinY) * scaleY));

        int width = maxX - minX;
        int height = maxY - minY;
        return width >= 1 && height >= 1 ? new PixelRect(minX, minY, width, height) : null;
    }

    public static PixelRect ComputeVirtualBounds(IReadOnlyList<MonitorInfo> monitors)
    {
        PixelRect union = PixelRect.Empty;
        foreach (var monitor in monitors)
        {
            union = union.Union(monitor.PhysicalBounds);
        }

        return union;
    }

    private static int OutwardFloor(double value)
    {
        double nearest = Math.Round(value);
        return Math.Abs(value - nearest) < 0.001 ? (int)nearest : (int)Math.Floor(value);
    }

    private static int OutwardCeiling(double value)
    {
        double nearest = Math.Round(value);
        return Math.Abs(value - nearest) < 0.001 ? (int)nearest : (int)Math.Ceiling(value);
    }

    private static double DistanceSquared(PhysicalPoint pt, PixelRect rect)
    {
        double dx = Math.Max(0, Math.Max(rect.Left - pt.X, pt.X - (rect.Right - 1)));
        double dy = Math.Max(0, Math.Max(rect.Top - pt.Y, pt.Y - (rect.Bottom - 1)));
        return dx * dx + dy * dy;
    }

    private static double DistanceSquared(ScreenPoint pt, ScreenRect rect)
    {
        double dx = Math.Max(0, Math.Max(rect.MinX - pt.X, pt.X - rect.MaxX));
        double dy = Math.Max(0, Math.Max(rect.MinY - pt.Y, pt.Y - rect.MaxY));
        return dx * dx + dy * dy;
    }
}

public interface IScreenCaptureService
{
    IReadOnlyList<MonitorInfo> EnumerateMonitors();
    PixelRect GetVirtualScreenPhysicalBounds();
    Task<FrozenScreenCapture> CaptureFrozenDesktopAsync(CancellationToken ct = default);
    Task<CapturedBitmap> CapturePhysicalRegionAsync(PixelRect physicalRegion, CancellationToken ct = default);
    Task<ClipboardImageCopyResult> CopyImageToClipboardAsync(
        CapturedBitmap bitmap,
        CancellationToken ct = default);
}

public static class WgcFeatureProbe
{
    private static readonly Guid IidApiInformationStatics = new("997439FE-F681-4A11-B416-C13A47E8BA36");
    private static readonly Guid IidGraphicsCaptureSessionStatics = new("2224A540-5974-49AA-B232-0882536F4CB5");

    private static readonly Lazy<(bool IsSupported, bool SupportsBorderless)> CachedCapabilities =
        new(ProbeCore);

    public static bool IsWgcSupported => CachedCapabilities.Value.IsSupported;
    public static bool SupportsBorderlessCapture => CachedCapabilities.Value.SupportsBorderless;

    private static unsafe (bool IsSupported, bool SupportsBorderless) ProbeCore()
    {
        if (!OperatingSystem.IsWindowsVersionAtLeast(10, 0, 18362))
        {
            return (false, false);
        }

        try
        {
            _ = NativeMethods.RoInitialize(1 /* RO_INIT_MULTITHREADED */);

            bool supported = QueryGraphicsCaptureIsSupported();
            bool borderless = supported && QueryApiPropertyPresent(
                "Windows.Graphics.Capture.GraphicsCaptureSession",
                "IsBorderRequired");
            return (supported, borderless);
        }
        catch
        {
            return (false, false);
        }
    }

    private static unsafe bool QueryGraphicsCaptureIsSupported()
    {
        const string className = "Windows.Graphics.Capture.GraphicsCaptureSession";
        if (NativeMethods.WindowsCreateString(className, (uint)className.Length, out nint hClass) < 0 || hClass == 0)
        {
            return false;
        }

        try
        {
            Guid iid = IidGraphicsCaptureSessionStatics;
            if (NativeMethods.RoGetActivationFactory(hClass, ref iid, out nint factory) < 0 || factory == 0)
            {
                return false;
            }

            try
            {
                // WHY: IInspectable occupies six slots before IGraphicsCaptureSessionStatics.IsSupported.
                nint* vtable = *(nint**)factory;
                var isSupportedFn = (delegate* unmanaged[Stdcall]<nint, byte*, int>)vtable[6];
                byte result = 0;
                int hr = isSupportedFn(factory, &result);
                return hr >= 0 && result != 0;
            }
            finally
            {
                Marshal.Release(factory);
            }
        }
        finally
        {
            _ = NativeMethods.WindowsDeleteString(hClass);
        }
    }

    private static unsafe bool QueryApiPropertyPresent(string typeName, string propertyName)
    {
        const string apiClass = "Windows.Foundation.Metadata.ApiInformation";
        if (NativeMethods.WindowsCreateString(apiClass, (uint)apiClass.Length, out nint hApiClass) < 0 || hApiClass == 0)
        {
            return false;
        }

        nint hType = 0;
        nint hProp = 0;
        try
        {
            if (NativeMethods.WindowsCreateString(typeName, (uint)typeName.Length, out hType) < 0 ||
                NativeMethods.WindowsCreateString(propertyName, (uint)propertyName.Length, out hProp) < 0)
            {
                return false;
            }

            Guid iid = IidApiInformationStatics;
            if (NativeMethods.RoGetActivationFactory(hApiClass, ref iid, out nint factory) < 0 || factory == 0)
            {
                return false;
            }

            try
            {
                // WHY: IApiInformationStatics starts at slot 6. IsPropertyPresent is the fifth method.
                nint* vtable = *(nint**)factory;
                var isPropPresentFn = (delegate* unmanaged[Stdcall]<nint, nint, nint, byte*, int>)vtable[10];
                byte present = 0;
                int hr = isPropPresentFn(factory, hType, hProp, &present);
                return hr >= 0 && present != 0;
            }
            finally
            {
                Marshal.Release(factory);
            }
        }
        finally
        {
            if (hProp != 0) _ = NativeMethods.WindowsDeleteString(hProp);
            if (hType != 0) _ = NativeMethods.WindowsDeleteString(hType);
            _ = NativeMethods.WindowsDeleteString(hApiClass);
        }
    }
}

public sealed class ScreenCaptureService : IScreenCaptureService, IDisposable
{
    private readonly IClipboardBackend _clipboardBackend;
    private readonly Func<CapturedBitmap, CancellationToken, Task<byte[]>> _pngEncoder;
    private readonly DxgiDesktopCapturer _dxgiCapturer = new();
    private readonly object _copyGate = new();
    private CancellationTokenSource? _pendingCopyCts;

    public ScreenCaptureService(
        IClipboardBackend? clipboardBackend = null,
        Func<CapturedBitmap, CancellationToken, Task<byte[]>>? pngEncoder = null)
    {
        _clipboardBackend = clipboardBackend ?? new Win32ClipboardBackend();
        _pngEncoder = pngEncoder ?? ((bmp, ct) => Task.Run(() =>
        {
            ct.ThrowIfCancellationRequested();
            return bmp.PngBytes;
        }, ct));
    }

    public bool PreferBorderlessWgcWhenAvailable { get; init; } = WgcFeatureProbe.SupportsBorderlessCapture;

    public void WarmupInBackground() => _dxgiCapturer.WarmupInBackground();

    public IReadOnlyList<MonitorInfo> EnumerateMonitors()
    {
        var monitors = new List<MonitorInfo>();

        NativeMethods.MonitorEnumProc callback = (nint hMonitor, nint _, ref NativeMethods.RECT rc, nint _) =>
        {
            var info = new NativeMethods.MONITORINFOEXW
            {
                cbSize = Marshal.SizeOf<NativeMethods.MONITORINFOEXW>(),
            };

            PixelRect phys;
            string deviceName = $"DISPLAY{monitors.Count + 1}";
            bool isPrimary = false;

            if (NativeMethods.GetMonitorInfoW(hMonitor, ref info))
            {
                phys = new PixelRect(
                    info.rcMonitor.Left,
                    info.rcMonitor.Top,
                    info.rcMonitor.Width,
                    info.rcMonitor.Height);
                if (!string.IsNullOrWhiteSpace(info.szDevice))
                {
                    deviceName = info.szDevice;
                }

                isPrimary = (info.dwFlags & NativeMethods.MONITORINFOF_PRIMARY) != 0;
            }
            else
            {
                phys = new PixelRect(rc.Left, rc.Top, rc.Width, rc.Height);
            }

            uint dpiX = 96, dpiY = 96;
            try
            {
                if (NativeMethods.GetDpiForMonitor(hMonitor, NativeMethods.MDT_EFFECTIVE_DPI, out uint dx, out uint dy) == 0 &&
                    dx > 0 && dy > 0)
                {
                    dpiX = dx;
                    dpiY = dy;
                }
            }
            catch
            {
            }

            if (!phys.IsEmpty)
            {
                monitors.Add(MonitorInfo.Create(hMonitor, deviceName, phys, dpiX, dpiY, isPrimary));
            }

            return true;
        };

        _ = NativeMethods.EnumDisplayMonitors(0, 0, callback, 0);
        GC.KeepAlive(callback);

        if (monitors.Count == 0)
        {
            PixelRect virtualRect = GetVirtualScreenPhysicalBounds();
            if (!virtualRect.IsEmpty)
            {
                monitors.Add(MonitorInfo.Create(1, "DISPLAY1", virtualRect, 96, 96, isPrimary: true));
            }
        }

        return monitors
            .OrderByDescending(m => m.IsPrimary)
            .ThenBy(m => m.PhysicalBounds.X)
            .ThenBy(m => m.PhysicalBounds.Y)
            .ToList();
    }

    public PixelRect GetVirtualScreenPhysicalBounds()
    {
        int x = NativeMethods.GetSystemMetrics(NativeMethods.SM_XVIRTUALSCREEN);
        int y = NativeMethods.GetSystemMetrics(NativeMethods.SM_YVIRTUALSCREEN);
        int w = NativeMethods.GetSystemMetrics(NativeMethods.SM_CXVIRTUALSCREEN);
        int h = NativeMethods.GetSystemMetrics(NativeMethods.SM_CYVIRTUALSCREEN);
        return w > 0 && h > 0 ? new PixelRect(x, y, w, h) : PixelRect.Empty;
    }

    public Task<FrozenScreenCapture> CaptureFrozenDesktopAsync(CancellationToken ct = default)
    {
        ct.ThrowIfCancellationRequested();
        return Task.Run(() =>
        {
            ct.ThrowIfCancellationRequested();
            var monitors = EnumerateMonitors();
            if (monitors.Count == 0)
            {
                throw new CaptureException(
                    CaptureFailureKind.ScreenCaptureFailed,
                    "No active display monitors were detected.");
            }

            var snapshots = new List<FrozenDisplaySnapshot>(monitors.Count);
            foreach (var monitor in monitors)
            {
                ct.ThrowIfCancellationRequested();
                CapturedBitmap bmp = _dxgiCapturer.TryCaptureMonitor(monitor)
                    ?? CaptureGdiPhysicalRect(monitor.PhysicalBounds, monitor.DpiScale);
                snapshots.Add(new FrozenDisplaySnapshot(monitor, bmp));
            }

            PixelRect virtualBounds = VirtualDesktopGeometry.ComputeVirtualBounds(monitors);
            return new FrozenScreenCapture(snapshots, virtualBounds, DateTimeOffset.UtcNow);
        }, ct);
    }

    public Task<CapturedBitmap> CapturePhysicalRegionAsync(PixelRect physicalRegion, CancellationToken ct = default)
    {
        if (physicalRegion.IsEmpty)
        {
            throw new ArgumentException("Capture region must be non-empty.", nameof(physicalRegion));
        }

        ct.ThrowIfCancellationRequested();
        return Task.Run(() =>
        {
            ct.ThrowIfCancellationRequested();
            var monitors = EnumerateMonitors();
            var center = new PhysicalPoint(
                physicalRegion.X + physicalRegion.Width / 2,
                physicalRegion.Y + physicalRegion.Height / 2);
            var monitor = VirtualDesktopGeometry.FindMonitorForPhysicalPoint(center, monitors);
            double dpiScale = monitor?.DpiScale ?? 1.0;

            return CaptureGdiPhysicalRect(physicalRegion, dpiScale);
        }, ct);
    }

    public async Task<ClipboardImageCopyResult> CopyImageToClipboardAsync(
        CapturedBitmap bitmap,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(bitmap);

        CancellationTokenSource linkedCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        lock (_copyGate)
        {
            _pendingCopyCts?.Cancel();
            _pendingCopyCts = linkedCts;
        }

        uint baselineSeq = _clipboardBackend.GetSequenceNumber();

        try
        {
            byte[] pngBytes = await _pngEncoder(bitmap, linkedCts.Token).ConfigureAwait(false);
            if (linkedCts.IsCancellationRequested)
            {
                return ClipboardImageCopyResult.Superseded;
            }

            if (_clipboardBackend.GetSequenceNumber() != baselineSeq)
            {
                return ClipboardImageCopyResult.Superseded;
            }

            return _clipboardBackend.TryWritePngIfUnchanged(
                pngBytes,
                bitmap,
                expectedSequenceNumber: baselineSeq,
                attachPrivacyExclusions: false);
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            return ClipboardImageCopyResult.Superseded;
        }
        finally
        {
            lock (_copyGate)
            {
                if (ReferenceEquals(_pendingCopyCts, linkedCts))
                {
                    _pendingCopyCts = null;
                }
            }

            linkedCts.Dispose();
        }
    }

    internal static CapturedBitmap CaptureGdiPhysicalRect(PixelRect rect, double dpiScale)
    {
        nint screenDc = NativeMethods.GetDC(0);
        if (screenDc == 0)
        {
            throw new CaptureException(
                CaptureFailureKind.ScreenCaptureFailed,
                "Unable to acquire virtual desktop device context (GetDC returned NULL).");
        }

        nint memDc = 0;
        nint dibHandle = 0;
        nint oldObj = 0;

        try
        {
            memDc = NativeMethods.CreateCompatibleDC(screenDc);
            if (memDc == 0)
            {
                throw new CaptureException(
                    CaptureFailureKind.ScreenCaptureFailed,
                    "CreateCompatibleDC failed.");
            }

            var bmi = new NativeMethods.BITMAPINFO
            {
                bmiHeader = new NativeMethods.BITMAPINFOHEADER
                {
                    biSize = (uint)Marshal.SizeOf<NativeMethods.BITMAPINFOHEADER>(),
                    biWidth = rect.Width,
                    biHeight = -rect.Height, // Negative height = top-down BGRA rows
                    biPlanes = 1,
                    biBitCount = 32,
                    biCompression = NativeMethods.BI_RGB,
                },
            };

            dibHandle = NativeMethods.CreateDIBSection(
                memDc,
                ref bmi,
                NativeMethods.DIB_RGB_COLORS,
                out nint bitsPtr,
                0,
                0);

            if (dibHandle == 0 || bitsPtr == 0)
            {
                throw new CaptureException(
                    CaptureFailureKind.ScreenCaptureFailed,
                    "CreateDIBSection failed.");
            }

            oldObj = NativeMethods.SelectObject(memDc, dibHandle);

            if (!NativeMethods.BitBlt(
                    memDc,
                    0,
                    0,
                    rect.Width,
                    rect.Height,
                    screenDc,
                    rect.X,
                    rect.Y,
                    NativeMethods.SRCCOPY))
            {
                throw new CaptureException(
                    CaptureFailureKind.ScreenCaptureFailed,
                    $"BitBlt failed for region ({rect.X}, {rect.Y}, {rect.Width}x{rect.Height}).");
            }

            int byteCount = checked(rect.Width * rect.Height * 4);
            byte[] pixels = new byte[byteCount];
            Marshal.Copy(bitsPtr, pixels, 0, byteCount);

            // WHY: Some GDI drivers leave the alpha byte at zero after BitBlt; SIMD OR fills 4K alpha in ~1ms instead of ~5ms scalar.
            DxgiDesktopCapturer.SetOpaqueAlphaSimd(pixels);

            return CapturedBitmap.WrapOwnedPixels(pixels, rect.Width, rect.Height, dpiScale);
        }
        finally
        {
            if (oldObj != 0 && memDc != 0) _ = NativeMethods.SelectObject(memDc, oldObj);
            if (dibHandle != 0) _ = NativeMethods.DeleteObject(dibHandle);
            if (memDc != 0) _ = NativeMethods.DeleteDC(memDc);
            _ = NativeMethods.ReleaseDC(0, screenDc);
        }
    }

    public void Dispose() => _dxgiCapturer.Dispose();
}

public sealed class StubScreenCaptureService : IScreenCaptureService
{
    private readonly IReadOnlyList<MonitorInfo> _monitors;
    private readonly IClipboardBackend _clipboard;

    public StubScreenCaptureService(
        IReadOnlyList<MonitorInfo>? monitors = null,
        IClipboardBackend? clipboard = null)
    {
        _monitors = monitors ??
        [
            MonitorInfo.Create(1, "DISPLAY1", new PixelRect(0, 0, 1440, 900), 144, 144, isPrimary: true),
        ];
        _clipboard = clipboard ?? new InMemoryClipboardBackend();
    }

    public IReadOnlyList<MonitorInfo> EnumerateMonitors() => _monitors;

    public PixelRect GetVirtualScreenPhysicalBounds() =>
        VirtualDesktopGeometry.ComputeVirtualBounds(_monitors);

    public Task<FrozenScreenCapture> CaptureFrozenDesktopAsync(CancellationToken ct = default)
    {
        ct.ThrowIfCancellationRequested();
        var displays = _monitors
            .Select(m => new FrozenDisplaySnapshot(
                m,
                CreateSyntheticSampleBitmap(m.PhysicalBounds.Width, m.PhysicalBounds.Height, m.DpiScale)))
            .ToList();
        return Task.FromResult(new FrozenScreenCapture(
            displays,
            GetVirtualScreenPhysicalBounds(),
            DateTimeOffset.UtcNow));
    }

    public Task<CapturedBitmap> CapturePhysicalRegionAsync(PixelRect physicalRegion, CancellationToken ct = default)
    {
        ct.ThrowIfCancellationRequested();
        var center = new PhysicalPoint(
            physicalRegion.X + physicalRegion.Width / 2,
            physicalRegion.Y + physicalRegion.Height / 2);
        var monitor = VirtualDesktopGeometry.FindMonitorForPhysicalPoint(center, _monitors);
        double scale = monitor?.DpiScale ?? 1.0;
        return Task.FromResult(CreateSyntheticSampleBitmap(
            Math.Max(1, physicalRegion.Width),
            Math.Max(1, physicalRegion.Height),
            scale));
    }

    public Task<ClipboardImageCopyResult> CopyImageToClipboardAsync(
        CapturedBitmap bitmap,
        CancellationToken ct = default)
    {
        ct.ThrowIfCancellationRequested();
        uint seq = _clipboard.GetSequenceNumber();
        return Task.FromResult(_clipboard.TryWritePngIfUnchanged(bitmap.PngBytes, bitmap, seq));
    }

    public static CapturedBitmap CreateSyntheticSampleBitmap(int width, int height, double dpiScale = 1.0)
    {
        byte[] pixels = new byte[checked(width * height * 4)];
        int bannerHeight = Math.Min(height, (int)Math.Round(80 * dpiScale));

        for (int y = 0; y < height; y++)
        {
            bool isBanner = y < bannerHeight;
            byte b = isBanner ? (byte)0x0D : (byte)0xFD;
            byte g = isBanner ? (byte)0x0D : (byte)0xFC;
            byte r = isBanner ? (byte)0x0D : (byte)0xFC;
            int rowStart = y * width * 4;
            for (int x = 0; x < width; x++)
            {
                int idx = rowStart + x * 4;
                pixels[idx] = b;
                pixels[idx + 1] = g;
                pixels[idx + 2] = r;
                pixels[idx + 3] = 255;
            }
        }

        return new CapturedBitmap(pixels, width, height, dpiScale);
    }
}

internal static class PngCodec
{
    private static readonly byte[] PngSignature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
    private static readonly uint[] CrcTable = BuildCrcTable();

    public static byte[] EncodeBgra32(byte[] bgra, int width, int height, double dpiScale)
    {
        using var output = new MemoryStream(capacity: Math.Max(256, width * height / 2));
        output.Write(PngSignature);

        Span<byte> ihdr = stackalloc byte[13];
        BinaryPrimitives.WriteUInt32BigEndian(ihdr[0..4], (uint)width);
        BinaryPrimitives.WriteUInt32BigEndian(ihdr[4..8], (uint)height);
        ihdr[8] = 8; // 8-bit per channel
        ihdr[9] = 6; // RGBA color type
        ihdr[10] = 0; // Deflate compression
        ihdr[11] = 0; // Adaptive filtering
        ihdr[12] = 0; // Non-interlaced
        WriteChunk(output, "IHDR"u8, ihdr);

        uint ppm = (uint)Math.Max(1, Math.Round(96.0 * (dpiScale > 0 ? dpiScale : 1.0) / 0.0254));
        Span<byte> phys = stackalloc byte[9];
        BinaryPrimitives.WriteUInt32BigEndian(phys[0..4], ppm);
        BinaryPrimitives.WriteUInt32BigEndian(phys[4..8], ppm);
        phys[8] = 1; // Unit = meter
        WriteChunk(output, "pHYs"u8, phys);

        // WHY: The Up filter exploits repeated rows in screenshots to reduce clipboard latency.
        byte[] compressedData;
        using (var idatBuffer = new MemoryStream())
        {
            using (var zlib = new ZLibStream(idatBuffer, CompressionLevel.Fastest, leaveOpen: true))
            {
                int rowStride = width * 4;
                byte[] prevRgbaRow = new byte[rowStride];
                byte[] currRgbaRow = new byte[rowStride];
                byte[] filteredRow = new byte[1 + rowStride];
                filteredRow[0] = 2; // Filter Up

                for (int y = 0; y < height; y++)
                {
                    int srcRowOffset = y * rowStride;
                    for (int x = 0; x < rowStride; x += 4)
                    {
                        byte b = bgra[srcRowOffset + x];
                        byte g = bgra[srcRowOffset + x + 1];
                        byte r = bgra[srcRowOffset + x + 2];
                        byte a = bgra[srcRowOffset + x + 3];

                        currRgbaRow[x] = r;
                        currRgbaRow[x + 1] = g;
                        currRgbaRow[x + 2] = b;
                        currRgbaRow[x + 3] = a;

                        filteredRow[1 + x] = unchecked((byte)(r - prevRgbaRow[x]));
                        filteredRow[1 + x + 1] = unchecked((byte)(g - prevRgbaRow[x + 1]));
                        filteredRow[1 + x + 2] = unchecked((byte)(b - prevRgbaRow[x + 2]));
                        filteredRow[1 + x + 3] = unchecked((byte)(a - prevRgbaRow[x + 3]));
                    }

                    zlib.Write(filteredRow, 0, filteredRow.Length);
                    (prevRgbaRow, currRgbaRow) = (currRgbaRow, prevRgbaRow);
                }
            }

            compressedData = idatBuffer.ToArray();
        }

        WriteChunk(output, "IDAT"u8, compressedData);
        WriteChunk(output, "IEND"u8, []);
        return output.ToArray();
    }

    private static void WriteChunk(Stream stream, ReadOnlySpan<byte> chunkType, ReadOnlySpan<byte> data)
    {
        Span<byte> lenBytes = stackalloc byte[4];
        BinaryPrimitives.WriteUInt32BigEndian(lenBytes, (uint)data.Length);
        stream.Write(lenBytes);
        stream.Write(chunkType);
        if (!data.IsEmpty)
        {
            stream.Write(data);
        }

        uint crc = ComputeCrc32(chunkType, data);
        Span<byte> crcBytes = stackalloc byte[4];
        BinaryPrimitives.WriteUInt32BigEndian(crcBytes, crc);
        stream.Write(crcBytes);
    }

    private static uint ComputeCrc32(ReadOnlySpan<byte> type, ReadOnlySpan<byte> data)
    {
        uint crc = 0xFFFF_FFFFu;
        foreach (byte b in type)
        {
            crc = CrcTable[(crc ^ b) & 0xFF] ^ (crc >> 8);
        }

        foreach (byte b in data)
        {
            crc = CrcTable[(crc ^ b) & 0xFF] ^ (crc >> 8);
        }

        return crc ^ 0xFFFF_FFFFu;
    }

    private static uint[] BuildCrcTable()
    {
        uint[] table = new uint[256];
        for (uint n = 0; n < 256; n++)
        {
            uint c = n;
            for (int k = 0; k < 8; k++)
            {
                c = (c & 1) != 0 ? (0xEDB8_8320u ^ (c >> 1)) : (c >> 1);
            }

            table[n] = c;
        }

        return table;
    }
}
