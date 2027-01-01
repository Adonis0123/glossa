using System.Runtime.InteropServices;

namespace Glossa.App.Interop;

public static class Win32Interop
{
    public const int GWL_EXSTYLE = -20;
    public const nint WS_EX_TOOLWINDOW = 0x00000080;
    public const nint WS_EX_NOACTIVATE = 0x08000000;
    public const nint WS_EX_TOPMOST = 0x00000008;

    public const int WM_MOUSEACTIVATE = 0x0021;
    public const int WM_USER = 0x0400;
    public const int WM_TRAYICON = WM_USER + 0x42;
    public const int WM_LBUTTONUP = 0x0202;
    public const int WM_RBUTTONUP = 0x0205;
    public const int WM_CONTEXTMENU = 0x007B;
    public const int WM_CLIPBOARDUPDATE = 0x031D;

    public const nint MA_ACTIVATE = 1;
    public const nint MA_NOACTIVATE = 3;

    public const uint SWP_NOSIZE = 0x0001;
    public const uint SWP_NOMOVE = 0x0002;
    public const uint SWP_NOZORDER = 0x0004;
    public const uint SWP_NOACTIVATE = 0x0010;
    public const uint SWP_FRAMECHANGED = 0x0020;
    public const uint SWP_SHOWWINDOW = 0x0040;
    public static readonly nint HWND_TOPMOST = -1;

    public const int DWMWA_USE_IMMERSIVE_DARK_MODE = 20;
    public const int DWMWA_WINDOW_CORNER_PREFERENCE = 33;
    public const int DWMWA_BORDER_COLOR = 34;
    public const int DWMWCP_ROUND = 2;

    public const uint NIM_ADD = 0x00000000;
    public const uint NIM_MODIFY = 0x00000001;
    public const uint NIM_DELETE = 0x00000002;
    public const uint NIM_SETFOCUS = 0x00000003;
    public const uint NIM_SETVERSION = 0x00000004;
    public const uint NIF_MESSAGE = 0x00000001;
    public const uint NIF_ICON = 0x00000002;
    public const uint NIF_TIP = 0x00000004;
    public const uint NIF_SHOWTIP = 0x00000080;
    public const uint NOTIFYICON_VERSION_4 = 4;

    public const uint MONITOR_DEFAULTTONEAREST = 2;

    [StructLayout(LayoutKind.Sequential)]
    public struct POINT
    {
        public int X;
        public int Y;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;

        public int Width => Right - Left;
        public int Height => Bottom - Top;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct MONITORINFO
    {
        public int cbSize;
        public RECT rcMonitor;
        public RECT rcWork;
        public uint dwFlags;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct NOTIFYICONDATAW
    {
        public uint cbSize;
        public nint hWnd;
        public uint uID;
        public uint uFlags;
        public uint uCallbackMessage;
        public nint hIcon;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string szTip;
        public uint dwState;
        public uint dwStateMask;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)]
        public string szInfo;
        public uint uTimeoutOrVersion;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)]
        public string szInfoTitle;
        public uint dwInfoFlags;
        public Guid guidItem;
        public nint hBalloonIcon;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct ICONINFO
    {
        [MarshalAs(UnmanagedType.Bool)]
        public bool fIcon;
        public uint xHotspot;
        public uint yHotspot;
        public nint hbmMask;
        public nint hbmColor;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct BITMAPINFOHEADER
    {
        public uint biSize;
        public int biWidth;
        public int biHeight;
        public ushort biPlanes;
        public ushort biBitCount;
        public uint biCompression;
        public uint biSizeImage;
        public int biXPelsPerMeter;
        public int biYPelsPerMeter;
        public uint biClrUsed;
        public uint biClrImportant;
    }

    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW", SetLastError = true)]
    public static extern nint GetWindowLongPtr(nint hWnd, int nIndex);

    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW", SetLastError = true)]
    public static extern nint SetWindowLongPtr(nint hWnd, int nIndex, nint dwNewLong);

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool SetWindowPos(nint hWnd, nint hWndInsertAfter, int x, int y, int cx, int cy, uint uFlags);

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool GetCursorPos(out POINT lpPoint);

    [DllImport("user32.dll")]
    public static extern nint MonitorFromPoint(POINT pt, uint dwFlags);

    [DllImport("user32.dll")]
    public static extern nint MonitorFromWindow(nint hwnd, uint dwFlags);

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool GetWindowRect(nint hWnd, out RECT lpRect);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool IsWindowVisible(nint hWnd);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool GetMonitorInfoW(nint hMonitor, ref MONITORINFO lpmi);

    [DllImport("shcore.dll")]
    public static extern int GetDpiForMonitor(nint hmonitor, int dpiType, out uint dpiX, out uint dpiY);

    [DllImport("dwmapi.dll")]
    public static extern int DwmSetWindowAttribute(nint hwnd, int attr, ref int attrValue, int attrSize);

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool Shell_NotifyIconW(uint dwMessage, ref NOTIFYICONDATAW lpData);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern nint CreateIconIndirect(ref ICONINFO piconinfo);

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool AddClipboardFormatListener(nint hwnd);

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool RemoveClipboardFormatListener(nint hwnd);

    [DllImport("user32.dll")]
    public static extern uint GetClipboardSequenceNumber();

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool DestroyIcon(nint hIcon);

    [DllImport("gdi32.dll", SetLastError = true)]
    public static extern nint CreateDIBSection(nint hdc, ref BITMAPINFOHEADER pbmi, uint usage, out nint ppvBits, nint hSection, uint offset);

    [DllImport("gdi32.dll", SetLastError = true)]
    public static extern nint CreateBitmap(int nWidth, int nHeight, uint nPlanes, uint nBitCount, nint lpBits);

    [DllImport("gdi32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool DeleteObject(nint hObject);

    public static void ApplyNonActivatingStyle(nint hwnd, bool nonActivating)
    {
        if (hwnd == 0)
        {
            return;
        }

        var style = GetWindowLongPtr(hwnd, GWL_EXSTYLE);
        var updated = nonActivating
            ? (style | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW)
            : (style & ~WS_EX_NOACTIVATE) | WS_EX_TOOLWINDOW;

        if (updated != style)
        {
            SetWindowLongPtr(hwnd, GWL_EXSTYLE, updated);
            SetWindowPos(hwnd, 0, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
        }
    }

    public static void ApplyDwmWindowChrome(nint hwnd, bool darkMode, uint borderRgb)
    {
        if (hwnd == 0)
        {
            return;
        }

        var dark = darkMode ? 1 : 0;
        _ = DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, ref dark, sizeof(int));

        var round = DWMWCP_ROUND;
        _ = DwmSetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, ref round, sizeof(int));

        // WHY: COLORREF uses 0x00BBGGRR
        var r = (int)((borderRgb >> 16) & 0xFF);
        var g = (int)((borderRgb >> 8) & 0xFF);
        var b = (int)(borderRgb & 0xFF);
        var colorRef = (b << 16) | (g << 8) | r;
        _ = DwmSetWindowAttribute(hwnd, DWMWA_BORDER_COLOR, ref colorRef, sizeof(int));
    }

    public static nint CreateHIconFromBgra32(byte[] bgraPixels, int width, int height)
    {
        if (width <= 0 || height <= 0 || bgraPixels.Length < width * height * 4)
        {
            return 0;
        }

        var bmi = new BITMAPINFOHEADER
        {
            biSize = (uint)Marshal.SizeOf<BITMAPINFOHEADER>(),
            biWidth = width,
            biHeight = -height, // top-down
            biPlanes = 1,
            biBitCount = 32,
            biCompression = 0
        };

        var colorBmp = CreateDIBSection(0, ref bmi, 0, out var bits, 0, 0);
        if (colorBmp == 0 || bits == 0)
        {
            return 0;
        }

        var maskBmp = CreateBitmap(width, height, 1, 1, 0);
        try
        {
            Marshal.Copy(bgraPixels, 0, bits, width * height * 4);
            var info = new ICONINFO
            {
                fIcon = true,
                hbmMask = maskBmp,
                hbmColor = colorBmp
            };
            return CreateIconIndirect(ref info);
        }
        finally
        {
            if (maskBmp != 0) DeleteObject(maskBmp);
            if (colorBmp != 0) DeleteObject(colorBmp);
        }
    }

    public static nint CreateGlossaTrayHIcon(uint primaryRgb, uint glyphRgb)
    {
        const int size = 32;
        var bmi = new BITMAPINFOHEADER
        {
            biSize = (uint)Marshal.SizeOf<BITMAPINFOHEADER>(),
            biWidth = size,
            biHeight = -size, // top-down
            biPlanes = 1,
            biBitCount = 32,
            biCompression = 0
        };

        var colorBmp = CreateDIBSection(0, ref bmi, 0, out var bits, 0, 0);
        if (colorBmp == 0 || bits == 0)
        {
            return 0;
        }

        var maskBmp = CreateBitmap(size, size, 1, 1, 0);
        try
        {
            var pixels = new int[size * size];
            var pr = (int)((primaryRgb >> 16) & 0xFF);
            var pg = (int)((primaryRgb >> 8) & 0xFF);
            var pb = (int)(primaryRgb & 0xFF);
            var gr = (int)((glyphRgb >> 16) & 0xFF);
            var gg = (int)((glyphRgb >> 8) & 0xFF);
            var gb = (int)(glyphRgb & 0xFF);

            for (var y = 0; y < size; y++)
            {
                for (var x = 0; x < size; x++)
                {
                    var dx = Math.Max(Math.Abs(x - 15.5) - 6.0, 0.0);
                    var dy = Math.Max(Math.Abs(y - 15.5) - 6.0, 0.0);
                    var dist = Math.Sqrt((dx * dx) + (dy * dy)) - 6.5;
                    if (dist > 0.75)
                    {
                        continue;
                    }

                    var alpha = dist < -0.5 ? 1.0 : Math.Clamp(0.5 - (dist / 1.25), 0.0, 1.0);

                    var cx = x - 15.5;
                    var cy = y - 14.5;
                    var ringDist = Math.Abs(Math.Sqrt((cx * cx) + (cy * cy)) - 6.2);
                    var isGStroke = (ringDist <= 1.35 && !(cx > 1.5 && cy > -2.6 && cy < 0.8)) ||
                                    (cy >= -0.8 && cy <= 1.5 && cx >= 0.3 && cx <= 6.8) ||
                                    (y is >= 24 and <= 25 && x is >= 9 and <= 22);

                    var r = isGStroke ? gr : pr;
                    var g = isGStroke ? gg : pg;
                    var b = isGStroke ? gb : pb;

                    var aByte = (int)Math.Round(alpha * 255);
                    var rPremul = (r * aByte) / 255;
                    var gPremul = (g * aByte) / 255;
                    var bPremul = (b * aByte) / 255;
                    pixels[(y * size) + x] = (aByte << 24) | (rPremul << 16) | (gPremul << 8) | bPremul;
                }
            }

            Marshal.Copy(pixels, 0, bits, pixels.Length);
            var info = new ICONINFO
            {
                fIcon = true,
                hbmMask = maskBmp,
                hbmColor = colorBmp
            };
            return CreateIconIndirect(ref info);
        }
        finally
        {
            if (maskBmp != 0)
            {
                DeleteObject(maskBmp);
            }

            if (colorBmp != 0)
            {
                DeleteObject(colorBmp);
            }
        }
    }
}
