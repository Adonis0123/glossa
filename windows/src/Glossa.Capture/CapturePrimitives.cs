using Glossa.Core;

namespace Glossa.Capture;

// WHY: The virtual desktop origin can be negative. These coordinates are physical pixels.
public readonly record struct PhysicalPoint(int X, int Y)
{
    public static readonly PhysicalPoint Zero = new(0, 0);
}

// WHY: Both images and display bounds use physical pixels, never WPF device-independent units.
public readonly record struct PixelRect(int X, int Y, int Width, int Height)
{
    public static readonly PixelRect Empty = new(0, 0, 0, 0);

    public int Left => X;
    public int Top => Y;
    public int Right => X + Width;
    public int Bottom => Y + Height;
    public double MidX => X + Width * 0.5;
    public double MidY => Y + Height * 0.5;
    public bool IsEmpty => Width <= 0 || Height <= 0;

    public bool Contains(PhysicalPoint point) =>
        !IsEmpty && point.X >= Left && point.X < Right && point.Y >= Top && point.Y < Bottom;

    public bool Contains(PixelRect other) =>
        !IsEmpty && !other.IsEmpty &&
        other.Left >= Left && other.Right <= Right &&
        other.Top >= Top && other.Bottom <= Bottom;

    public bool Intersects(PixelRect other)
    {
        if (IsEmpty || other.IsEmpty)
        {
            return false;
        }

        return Left < other.Right && Right > other.Left && Top < other.Bottom && Bottom > other.Top;
    }

    public PixelRect Intersect(PixelRect other)
    {
        if (IsEmpty || other.IsEmpty)
        {
            return Empty;
        }

        int left = Math.Max(Left, other.Left);
        int top = Math.Max(Top, other.Top);
        int right = Math.Min(Right, other.Right);
        int bottom = Math.Min(Bottom, other.Bottom);

        return right > left && bottom > top
            ? new PixelRect(left, top, right - left, bottom - top)
            : Empty;
    }

    public PixelRect Union(PixelRect other)
    {
        if (IsEmpty) return other;
        if (other.IsEmpty) return this;

        int left = Math.Min(Left, other.Left);
        int top = Math.Min(Top, other.Top);
        int right = Math.Max(Right, other.Right);
        int bottom = Math.Max(Bottom, other.Bottom);
        return new PixelRect(left, top, right - left, bottom - top);
    }

    public PixelRect Offset(int dx, int dy) => new(X + dx, Y + dy, Width, Height);
}

public enum TriggerActionKind
{
    Translate,
    EnterText,
    ReplaceText,
    TranslateImage,
    SelectImageText,
    ReopenLastCapture,
}

public sealed record TriggerAction(
    TriggerActionKind Kind,
    PhysicalPoint PhysicalCursor,
    ScreenPoint LogicalCursor,
    bool IsTargetElevated = false);

public enum EscapeHandling
{
    Pass = 0,
    // WHY: An unpinned lookup does not own keyboard focus, so the foreground app still receives Esc.
    NotifyAndPass = 1,
    Consume = 2,
}

public enum IntegrityLevel : uint
{
    Unknown = 0,
    Untrusted = 0x0000,
    Low = 0x1000,
    Medium = 0x2000,
    MediumPlus = 0x2100,
    High = 0x3000,
    System = 0x4000,
    ProtectedProcess = 0x5000,
}

// WHY: The keyboard hook cannot wait for UI Automation to answer.
public readonly record struct FocusSnapshot(
    bool IsEditableInput,
    bool IsImeComposing,
    bool IsElevatedTarget,
    nint ForegroundHwnd,
    uint ForegroundProcessId = 0,
    string? WindowClassName = null)
{
    public static readonly FocusSnapshot Default = new(
        IsEditableInput: false,
        IsImeComposing: false,
        IsElevatedTarget: false,
        ForegroundHwnd: 0,
        ForegroundProcessId: 0,
        WindowClassName: null);
}

public enum CaptureFailureKind
{
    NoText,
    ProtectedField,
    ElevatedTargetBlocked,
    ScreenCaptureFailed,
    OcrUnavailable,
}

public class CaptureException : Exception
{
    public CaptureFailureKind Kind { get; }

    public CaptureException(CaptureFailureKind kind, string message, Exception? innerException = null)
        : base(message, innerException)
    {
        Kind = kind;
    }
}

public sealed class UipiBlockedException : CaptureException
{
    public nint TargetHwnd { get; }

    public UipiBlockedException(nint targetHwnd, string? message = null)
        : base(
            CaptureFailureKind.ElevatedTargetBlocked,
            message ?? UipiInspector.GetActionableNotice(isChinese: false))
    {
        TargetHwnd = targetHwnd;
    }
}
