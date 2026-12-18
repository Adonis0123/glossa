using System.IO;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Glossa.App.Imaging;

public static class ImageFileLoader
{
    public const long MaxFileBytes = 256L * 1024 * 1024;
    public const long MaxPixels = 64L * 1024 * 1024;

    public const string OpenFileDialogFilter =
        "Image Files (*.png;*.jpg;*.jpeg;*.bmp;*.gif;*.tif;*.tiff;*.webp)|*.png;*.jpg;*.jpeg;*.bmp;*.gif;*.tif;*.tiff;*.webp|All Files (*.*)|*.*";

    private static readonly HashSet<string> SupportedExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".png", ".jpg", ".jpeg", ".bmp", ".gif", ".tif", ".tiff", ".webp", ".ico", ".wdp", ".hdp", ".jxr"
    };

    public static bool IsSupportedImageExtension(string? path)
    {
        if (string.IsNullOrWhiteSpace(path)) return false;
        try
        {
            var ext = Path.GetExtension(path.Trim());
            return !string.IsNullOrEmpty(ext) && SupportedExtensions.Contains(ext);
        }
        catch (ArgumentException)
        {
            return false;
        }
    }

    public static bool IsWithinBounds(long fileBytes, int width, int height, long maxPixels = MaxPixels) =>
        fileBytes > 0 &&
        fileBytes <= MaxFileBytes &&
        width > 0 &&
        height > 0 &&
        (long)width * height <= maxPixels;

    public static Task<BitmapSource?> LoadAsync(string? path, CancellationToken ct = default) =>
        Task.Run(() => Load(path, MaxPixels, ct), ct);

    public static BitmapSource? Load(string? path, CancellationToken ct = default) =>
        Load(path, MaxPixels, ct);

    // WHY: Hold one read-locked handle, bound frame-0 dimensions before decoding, and materialize only frame 0
    // so multi-frame GIF/TIFF files cannot bypass the 64 MP cap via BitmapCacheOption.OnLoad.
    internal static BitmapSource? Load(string? path, long maxPixels, CancellationToken ct = default)
    {
        if (string.IsNullOrWhiteSpace(path) || maxPixels <= 0 || ct.IsCancellationRequested)
        {
            return null;
        }

        string fullPath;
        try
        {
            fullPath = Path.GetFullPath(path.Trim());
            if (!File.Exists(fullPath) || File.GetAttributes(fullPath).HasFlag(FileAttributes.Directory))
            {
                return null;
            }
        }
        catch
        {
            return null;
        }

        try
        {
            using var stream = new FileStream(fullPath, FileMode.Open, FileAccess.Read, FileShare.Read);
            return Load(stream, maxPixels, ct);
        }
        catch
        {
            return null;
        }
    }

    internal static BitmapSource? Load(Stream stream, long maxPixels, CancellationToken ct = default)
    {
        if (maxPixels <= 0 || ct.IsCancellationRequested)
        {
            return null;
        }

        try
        {
            if (!stream.CanSeek || stream.Length <= 0 || stream.Length > MaxFileBytes || ct.IsCancellationRequested)
            {
                return null;
            }

            var decoder = BitmapDecoder.Create(
                stream,
                BitmapCreateOptions.DelayCreation | BitmapCreateOptions.IgnoreColorProfile,
                BitmapCacheOption.None);
            if (decoder.Frames.Count == 0 || ct.IsCancellationRequested)
            {
                return null;
            }

            var frame = decoder.Frames[0];
            if (!IsWithinBounds(stream.Length, frame.PixelWidth, frame.PixelHeight, maxPixels))
            {
                return null;
            }

            var orientation = ReadExifOrientation(frame);
            if (ct.IsCancellationRequested)
            {
                return null;
            }

            BitmapSource pipeline = ApplyExifOrientation(frame, orientation);
            if (pipeline.Format != PixelFormats.Bgra32)
            {
                pipeline = new FormatConvertedBitmap(pipeline, PixelFormats.Bgra32, null, 0);
            }

            var outWidth = pipeline.PixelWidth;
            var outHeight = pipeline.PixelHeight;
            if (!IsWithinBounds(stream.Length, outWidth, outHeight, maxPixels) || ct.IsCancellationRequested)
            {
                return null;
            }

            var stride = checked(outWidth * 4);
            var pixels = new byte[checked(stride * outHeight)];
            pipeline.CopyPixels(pixels, stride, 0);
            if (ct.IsCancellationRequested)
            {
                return null;
            }

            var dpiX = pipeline.DpiX > 0 ? pipeline.DpiX : 96.0;
            var dpiY = pipeline.DpiY > 0 ? pipeline.DpiY : 96.0;
            var standalone = BitmapSource.Create(outWidth, outHeight, dpiX, dpiY, PixelFormats.Bgra32, null, pixels, stride);
            standalone.Freeze();
            return standalone;
        }
        catch
        {
            return null;
        }
    }

    private static ushort ReadExifOrientation(BitmapFrame frame)
    {
        try
        {
            if (frame.Metadata is BitmapMetadata meta &&
                meta.ContainsQuery("System.Photo.Orientation") &&
                meta.GetQuery("System.Photo.Orientation") is ushort orientation)
            {
                return orientation;
            }
        }
        catch
        {
        }

        return 1;
    }

    private static BitmapSource ApplyExifOrientation(BitmapSource source, ushort orientation)
    {
        Transform? transform = orientation switch
        {
            2 => new ScaleTransform(-1, 1),
            3 => new RotateTransform(180),
            4 => new ScaleTransform(1, -1),
            5 => CreateTransformGroup(new RotateTransform(90), new ScaleTransform(-1, 1)),
            6 => new RotateTransform(90),
            7 => CreateTransformGroup(new RotateTransform(270), new ScaleTransform(-1, 1)),
            8 => new RotateTransform(270),
            _ => null
        };

        return transform is null ? source : new TransformedBitmap(source, transform);
    }

    private static TransformGroup CreateTransformGroup(params Transform[] transforms)
    {
        var group = new TransformGroup();
        foreach (var t in transforms) group.Children.Add(t);
        return group;
    }
}
