using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Glossa.App.Interop;
using Glossa.App.Theming;

namespace Glossa.App.Services;

public sealed class TrayIconService : IDisposable
{
    private const uint TrayIconId = 1;
    private readonly object _clipboardGate = new();
    private HwndSource? _messageWindow;
    private nint _hIcon;
    private bool _added;
    private bool _clipboardListenerAdded;
    private int _clipboardUpdateCount;
    private uint _lastClipboardSequenceNumber;
    private bool _disposed;

    public event Action? LeftClicked;
    public event Action<Win32Interop.POINT>? RightClicked;

    public bool IsRegistered => _added;
    public nint MessageWindowHandle => _disposed ? 0 : _messageWindow?.Handle ?? 0;
    public bool IsClipboardListenerActive => !_disposed && _clipboardListenerAdded;

    public (int UpdateCount, uint LastSequenceNumber) GetClipboardUpdateState()
    {
        lock (_clipboardGate)
        {
            return (_clipboardUpdateCount, _lastClipboardSequenceNumber);
        }
    }

    public void Start(string tooltip = "Keyling")
    {
        if (_disposed || _added)
        {
            return;
        }

        var parameters = new HwndSourceParameters("GlossaTraySink")
        {
            Width = 0,
            Height = 0,
            ParentWindow = new nint(-3) // HWND_MESSAGE
        };
        _messageWindow = new HwndSource(parameters);
        _messageWindow.AddHook(WndProc);
        _clipboardListenerAdded = Win32Interop.AddClipboardFormatListener(_messageWindow.Handle);

        _hIcon = CreateOfficialOrFallbackTrayHIcon();
        var data = CreateNotifyData(tooltip);
        _added = Win32Interop.Shell_NotifyIconW(Win32Interop.NIM_ADD, ref data);

        ThemeManager.Shared.ThemeChanged += OnThemeChanged;
    }

    private static nint CreateOfficialOrFallbackTrayHIcon()
    {
        try
        {
            var streamInfo = Application.GetResourceStream(new Uri("pack://application:,,,/Glossa;component/Assets/AppIcon.ico", UriKind.Absolute));
            if (streamInfo?.Stream is { } stream)
            {
                using (stream)
                {
                    var decoder = new IconBitmapDecoder(stream, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
                    var frame = decoder.Frames
                        .OrderBy(f => f.PixelWidth == 32 ? 0 : (f.PixelWidth >= 32 ? 1 : 2))
                        .ThenBy(f => Math.Abs(f.PixelWidth - 32))
                        .FirstOrDefault();
                    if (frame is not null)
                    {
                        BitmapSource source = frame.Format == PixelFormats.Bgra32
                            ? frame
                            : new FormatConvertedBitmap(frame, PixelFormats.Bgra32, null, 0);
                        var w = source.PixelWidth;
                        var h = source.PixelHeight;
                        var bgra = new byte[w * h * 4];
                        source.CopyPixels(bgra, w * 4, 0);
                        var hIcon = Win32Interop.CreateHIconFromBgra32(bgra, w, h);
                        if (hIcon != 0)
                        {
                            return hIcon;
                        }
                    }
                }
            }
        }
        catch
        {
        }

        var variants = ThemeManager.Shared.CurrentVariants;
        return Win32Interop.CreateGlossaTrayHIcon(variants.Primary, variants.PrimaryForeground);
    }

    public void UpdateTooltip(string tooltip)
    {
        if (!_added || _messageWindow is null)
        {
            return;
        }

        var data = CreateNotifyData(tooltip);
        _ = Win32Interop.Shell_NotifyIconW(Win32Interop.NIM_MODIFY, ref data);
    }

    private void OnThemeChanged(object? sender, EventArgs e)
    {
        if (!_added || _messageWindow is null)
        {
            return;
        }

        var oldIcon = _hIcon;
        _hIcon = CreateOfficialOrFallbackTrayHIcon();
        var data = CreateNotifyData("Keyling");
        _ = Win32Interop.Shell_NotifyIconW(Win32Interop.NIM_MODIFY, ref data);
        if (oldIcon != 0)
        {
            Win32Interop.DestroyIcon(oldIcon);
        }
    }

    public void RestoreFocus()
    {
        if (!_added || _disposed) return;
        var data = CreateNotifyData(string.Empty);
        _ = Win32Interop.Shell_NotifyIconW(Win32Interop.NIM_SETFOCUS, ref data);
    }

    private Win32Interop.NOTIFYICONDATAW CreateNotifyData(string tooltip)
    {
        return new Win32Interop.NOTIFYICONDATAW
        {
            cbSize = (uint)Marshal.SizeOf<Win32Interop.NOTIFYICONDATAW>(),
            hWnd = _messageWindow?.Handle ?? 0,
            uID = TrayIconId,
            uFlags = Win32Interop.NIF_MESSAGE | Win32Interop.NIF_ICON | Win32Interop.NIF_TIP | Win32Interop.NIF_SHOWTIP,
            uCallbackMessage = Win32Interop.WM_TRAYICON,
            hIcon = _hIcon,
            szTip = tooltip.Length > 120 ? tooltip[..120] : tooltip,
            szInfo = string.Empty,
            szInfoTitle = string.Empty
        };
    }

    private nint WndProc(nint hwnd, int msg, nint wParam, nint lParam, ref bool handled)
    {
        if (msg == Win32Interop.WM_CLIPBOARDUPDATE)
        {
            lock (_clipboardGate)
            {
                _clipboardUpdateCount++;
                _lastClipboardSequenceNumber = Win32Interop.GetClipboardSequenceNumber();
            }
            return 0;
        }

        if (msg == Win32Interop.WM_TRAYICON)
        {
            var eventId = (int)(lParam & 0xFFFF);
            if (eventId == Win32Interop.WM_LBUTTONUP)
            {
                handled = true;
                LeftClicked?.Invoke();
            }
            else if (eventId is Win32Interop.WM_RBUTTONUP or Win32Interop.WM_CONTEXTMENU)
            {
                handled = true;
                Win32Interop.GetCursorPos(out var pt);
                RightClicked?.Invoke(pt);
            }
        }

        return 0;
    }

    public void Dispose()
    {
        if (_disposed)
        {
            return;
        }

        _disposed = true;
        ThemeManager.Shared.ThemeChanged -= OnThemeChanged;

        if (_clipboardListenerAdded && _messageWindow is not null)
        {
            _ = Win32Interop.RemoveClipboardFormatListener(_messageWindow.Handle);
            _clipboardListenerAdded = false;
        }

        if (_added && _messageWindow is not null)
        {
            var data = CreateNotifyData(string.Empty);
            _ = Win32Interop.Shell_NotifyIconW(Win32Interop.NIM_DELETE, ref data);
            _added = false;
        }

        if (_hIcon != 0)
        {
            Win32Interop.DestroyIcon(_hIcon);
            _hIcon = 0;
        }

        _messageWindow?.Dispose();
        _messageWindow = null;
    }
}
