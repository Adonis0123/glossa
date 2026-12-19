using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using Glossa.Capture;

namespace Glossa.App.Interop;

public readonly record struct SelectionGesture(
    PhysicalPoint DownPoint,
    PhysicalPoint ReleasePoint,
    bool IsMultiClick);

public sealed class SelectionGestureDetector
{
    public const int MinDragDistancePx = 10;
    public const int MaxDoubleClickDistancePx = 6;
    public const long MaxDragDurationMs = 15_000;

    private readonly long _doubleClickWindowMs;
    private bool _isLeftDown;
    private int _downX;
    private int _downY;
    private long _downTickMs;
    private bool _hasPreviousUp;
    private int _prevUpX;
    private int _prevUpY;
    private long _prevUpTickMs;

    public SelectionGestureDetector(long doubleClickWindowMs = 500)
    {
        _doubleClickWindowMs = Math.Clamp(doubleClickWindowMs, 150, 1500);
    }

    public void OnLeftDown(int x, int y, long tickMs)
    {
        _isLeftDown = true;
        _downX = x;
        _downY = y;
        _downTickMs = tickMs;
    }

    public bool OnLeftUp(int x, int y, long tickMs) =>
        TryCompleteGesture(x, y, tickMs, out _);

    public bool TryCompleteGesture(int x, int y, long tickMs, out SelectionGesture gesture)
    {
        gesture = default;
        var wasDown = _isLeftDown;
        _isLeftDown = false;
        if (!wasDown)
        {
            return false;
        }

        var dragDuration = tickMs - _downTickMs;
        var dragDist = double.Hypot(x - _downX, y - _downY);
        var isDrag = dragDist >= MinDragDistancePx && dragDuration is >= 0 and <= MaxDragDurationMs;

        var isMultiClick = false;
        if (!isDrag && _hasPreviousUp)
        {
            var gap = tickMs - _prevUpTickMs;
            var clickDist = double.Hypot(x - _prevUpX, y - _prevUpY);
            if (gap is >= 0 and <= 1500 && gap <= _doubleClickWindowMs && clickDist <= MaxDoubleClickDistancePx)
            {
                isMultiClick = true;
            }
        }

        if (isDrag)
        {
            _hasPreviousUp = false;
        }
        else
        {
            _hasPreviousUp = true;
            _prevUpX = x;
            _prevUpY = y;
            _prevUpTickMs = tickMs;
        }

        if (!isDrag && !isMultiClick)
        {
            return false;
        }

        gesture = new SelectionGesture(
            new PhysicalPoint(_downX, _downY),
            new PhysicalPoint(x, y),
            isMultiClick);
        return true;
    }

    public void Reset()
    {
        _isLeftDown = false;
        _hasPreviousUp = false;
    }
}

public sealed class SelectionMouseMonitor : IDisposable
{
    private const int WH_MOUSE_LL = 14;
    private const int WM_LBUTTONDOWN = 0x0201;
    private const int WM_LBUTTONUP = 0x0202;
    private const int WM_RBUTTONDOWN = 0x0204;
    private const int WM_MBUTTONDOWN = 0x0207;
    private const int WM_MOUSEWHEEL = 0x020A;
    private const int WM_MOUSEHWHEEL = 0x020E;
    private const uint WM_QUIT = 0x0012;
    private const uint GA_ROOTOWNER = 3;

    private readonly object _lifecycleGate = new();
    private readonly SelectionGestureDetector _detector;
    private Thread? _hookThread;
    private uint _hookThreadId;
    private nint _hookHandle;
    private LowLevelMouseProc? _hookCallback;
    private nint _ignoredFloatRootHwnd;
    private bool _running;
    private bool _disposed;

    public event Action<SelectionGesture>? SelectionGestureCompleted;
    public event Action? DismissRequested;

    public SelectionMouseMonitor()
    {
        var dblClickMs = GetDoubleClickTime();
        _detector = new SelectionGestureDetector(dblClickMs is >= 150 and <= 1500 ? dblClickMs : 500);
    }

    public void SetIgnoredFloatWindow(nint rootHwnd) =>
        Volatile.Write(ref _ignoredFloatRootHwnd, rootHwnd);

    public void Start()
    {
        lock (_lifecycleGate)
        {
            if (_disposed || _running)
            {
                return;
            }

            _running = true;
            using var started = new ManualResetEventSlim(false);
            _hookThread = new Thread(() => RunHookLoop(started))
            {
                IsBackground = true,
                Name = "Glossa.SelectionMouseHook"
            };
            _hookThread.SetApartmentState(ApartmentState.STA);
            _hookThread.Start();
            started.Wait(TimeSpan.FromSeconds(2));
        }
    }

    public void Stop()
    {
        Thread? threadToJoin;
        lock (_lifecycleGate)
        {
            if (!_running)
            {
                return;
            }

            _running = false;
            var tid = _hookThreadId;
            if (tid != 0)
            {
                _ = PostThreadMessage(tid, WM_QUIT, 0, 0);
            }

            threadToJoin = _hookThread;
            _hookThread = null;
            _hookThreadId = 0;
        }

        if (threadToJoin is not null && Thread.CurrentThread != threadToJoin)
        {
            threadToJoin.Join(TimeSpan.FromSeconds(1));
        }
    }

    private void RunHookLoop(ManualResetEventSlim started)
    {
        _hookThreadId = GetCurrentThreadId();
        _detector.Reset();
        _hookCallback = HookCallback;
        var moduleHandle = GetModuleHandle(null);
        _hookHandle = SetWindowsHookEx(WH_MOUSE_LL, _hookCallback, moduleHandle, 0);
        started.Set();

        if (_hookHandle == 0)
        {
            Debug.WriteLine($"SelectionMouseMonitor hook install failed ({Marshal.GetLastWin32Error()}).");
            return;
        }

        try
        {
            while (GetMessage(out var msg, 0, 0, 0) > 0)
            {
                TranslateMessage(in msg);
                DispatchMessage(in msg);
            }
        }
        finally
        {
            if (_hookHandle != 0)
            {
                _ = UnhookWindowsHookEx(_hookHandle);
                _hookHandle = 0;
            }
            _hookCallback = null;
        }
    }

    // WHY: WH_MOUSE_LL must return in well under 1 ms with zero COM/UIA calls so Windows never drops the hook.
    private nint HookCallback(int nCode, nint wParam, nint lParam)
    {
        if (nCode >= 0)
        {
            var message = (int)wParam;
            switch (message)
            {
                case WM_LBUTTONDOWN:
                {
                    var info = Marshal.PtrToStructure<MSLLHOOKSTRUCT>(lParam);
                    var hitFloat = IsPointInsideIgnoredFloatWindow(info.pt);
                    if (!hitFloat)
                    {
                        _detector.OnLeftDown(info.pt.X, info.pt.Y, Environment.TickCount64);
                        QueueDismiss();
                    }
                    else
                    {
                        _detector.Reset();
                    }
                    break;
                }
                case WM_LBUTTONUP:
                {
                    var info = Marshal.PtrToStructure<MSLLHOOKSTRUCT>(lParam);
                    if (_detector.TryCompleteGesture(info.pt.X, info.pt.Y, Environment.TickCount64, out var gesture) &&
                        !IsPointInsideIgnoredFloatWindow(info.pt))
                    {
                        ThreadPool.UnsafeQueueUserWorkItem(static state =>
                        {
                            var (monitor, g) = ((SelectionMouseMonitor, SelectionGesture))state!;
                            monitor.SelectionGestureCompleted?.Invoke(g);
                        }, (this, gesture));
                    }
                    break;
                }
                case WM_RBUTTONDOWN:
                case WM_MBUTTONDOWN:
                case WM_MOUSEWHEEL:
                case WM_MOUSEHWHEEL:
                    _detector.Reset();
                    QueueDismiss();
                    break;
            }
        }

        return CallNextHookEx(_hookHandle, nCode, wParam, lParam);
    }

    private void QueueDismiss()
    {
        if (Volatile.Read(ref _ignoredFloatRootHwnd) == 0)
        {
            return;
        }

        ThreadPool.UnsafeQueueUserWorkItem(static state =>
        {
            ((SelectionMouseMonitor)state!).DismissRequested?.Invoke();
        }, this);
    }

    private bool IsPointInsideIgnoredFloatWindow(Win32Interop.POINT pt)
    {
        var floatHwnd = Volatile.Read(ref _ignoredFloatRootHwnd);
        if (floatHwnd == 0)
        {
            return false;
        }

        var hit = WindowFromPoint(pt);
        if (hit == 0)
        {
            return false;
        }

        return hit == floatHwnd || GetAncestor(hit, GA_ROOTOWNER) == floatHwnd;
    }

    public void Dispose()
    {
        if (_disposed)
        {
            return;
        }

        _disposed = true;
        Stop();
    }

    private delegate nint LowLevelMouseProc(int nCode, nint wParam, nint lParam);

    [StructLayout(LayoutKind.Sequential)]
    private struct MSLLHOOKSTRUCT
    {
        public Win32Interop.POINT pt;
        public uint mouseData;
        public uint flags;
        public uint time;
        public nuint dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MSG
    {
        public nint hwnd;
        public uint message;
        public nuint wParam;
        public nint lParam;
        public uint time;
        public Win32Interop.POINT pt;
    }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern nint SetWindowsHookEx(int idHook, LowLevelMouseProc lpfn, nint hMod, uint dwThreadId);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool UnhookWindowsHookEx(nint hhk);

    [DllImport("user32.dll")]
    private static extern nint CallNextHookEx(nint hhk, int nCode, nint wParam, nint lParam);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern nint GetModuleHandle(string? lpModuleName);

    [DllImport("kernel32.dll")]
    private static extern uint GetCurrentThreadId();

    [DllImport("user32.dll")]
    private static extern uint GetDoubleClickTime();

    [DllImport("user32.dll")]
    private static extern nint WindowFromPoint(Win32Interop.POINT point);

    [DllImport("user32.dll")]
    private static extern nint GetAncestor(nint hwnd, uint flags);

    [DllImport("user32.dll")]
    private static extern int GetMessage(out MSG lpMsg, nint hWnd, uint wMsgFilterMin, uint wMsgFilterMax);

    [DllImport("user32.dll")]
    private static extern bool TranslateMessage(in MSG lpMsg);

    [DllImport("user32.dll")]
    private static extern nint DispatchMessage(in MSG lpMsg);

    [DllImport("user32.dll")]
    private static extern bool PostThreadMessage(uint idThread, uint msg, nuint wParam, nint lParam);
}
