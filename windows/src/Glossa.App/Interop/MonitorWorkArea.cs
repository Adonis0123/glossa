using System.Runtime.InteropServices;
using System.Windows;
using Glossa.Capture;

namespace Glossa.App.Interop;

internal readonly record struct MonitorWorkArea(PixelRect Bounds, double Scale)
{
    public static MonitorWorkArea Near(Win32Interop.POINT point) =>
        FromHandle(Win32Interop.MonitorFromPoint(point, Win32Interop.MONITOR_DEFAULTTONEAREST));

    public static MonitorWorkArea ForWindow(nint hwnd) =>
        hwnd != 0
            ? FromHandle(Win32Interop.MonitorFromWindow(hwnd, Win32Interop.MONITOR_DEFAULTTONEAREST))
            : FromHandle(0);

    private static MonitorWorkArea FromHandle(nint monitor)
    {
        var info = new Win32Interop.MONITORINFO { cbSize = Marshal.SizeOf<Win32Interop.MONITORINFO>() };
        if (monitor != 0 && Win32Interop.GetMonitorInfoW(monitor, ref info) &&
            info.rcWork is { Width: > 0, Height: > 0 } area)
        {
            var scale = Win32Interop.GetDpiForMonitor(monitor, 0, out var dpi, out _) == 0 && dpi > 0
                ? dpi / 96.0 : 1.0;
            return new(new PixelRect(area.Left, area.Top, area.Width, area.Height), scale);
        }

        var primary = SystemParameters.WorkArea;
        return new(new PixelRect((int)primary.X, (int)primary.Y, (int)primary.Width, (int)primary.Height), 1);
    }

    // WHY: WPF centers on the pointer's monitor. Constrain only the first size so moving to a larger screen still works.
    public static void FitCenteredWindow(Window window)
    {
        if (!Win32Interop.GetCursorPos(out var point)) return;
        var (bounds, scale) = Near(point);
        window.Width = Math.Max(window.MinWidth, Math.Min(window.Width, bounds.Width / scale));
        window.Height = Math.Max(window.MinHeight, Math.Min(window.Height, bounds.Height / scale));
    }
}
