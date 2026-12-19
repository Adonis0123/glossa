using System.Diagnostics;
using System.Runtime.InteropServices;
using Glossa.Capture;

namespace Glossa.App.Interop;

public readonly record struct RightClickEvent(long GestureId, PhysicalPoint Point);

public sealed class RightClickDetector
{
    public const int MaxRightClickDriftPx = 10;
    public const long MaxRightClickDurationMs = 2_000;

    private long _nextGestureId;
    private long _activeGestureId;
    private bool _isRightDown;
    private int _downX;
    private int _downY;
    private long _downTickMs;

    public RightClickEvent OnRightDown(int x, int y, long tickMs)
    {
        _isRightDown = true;
        _activeGestureId = ++_nextGestureId;
        _downX = x;
        _downY = y;
        _downTickMs = tickMs;
        return new RightClickEvent(_activeGestureId, new PhysicalPoint(x, y));
    }

    public bool TryCompleteRightClick(int x, int y, long tickMs, out RightClickEvent clickEvent)
    {
        clickEvent = default;
        var wasDown = _isRightDown;
        var gestureId = _activeGestureId;
        _isRightDown = false;
        if (!wasDown)
        {
            return false;
        }

        var duration = tickMs - _downTickMs;
        var drift = double.Hypot(x - _downX, y - _downY);
        if (duration is < 0 or > MaxRightClickDurationMs || drift >= MaxRightClickDriftPx)
        {
            return false;
        }

        clickEvent = new RightClickEvent(gestureId, new PhysicalPoint(x, y));
        return true;
    }

    public void Reset() => _isRightDown = false;
}

public sealed class SelectionMouseMonitor : IDisposable
{
    private const int WH_MOUSE_LL = 14;
    private const int WM_LBUTTONDOWN = 0x0201;
    private const int WM_LBUTTONUP = 0x0202;
    private const int WM_RBUTTONDOWN = 0x0204;
    private const int WM_RBUTTONUP = 0x0205;
    private const int WM_MBUTTONDOWN = 0x0207;
    private const int WM_MOUSEWHEEL = 0x020A;
    private const int WM_MOUSEHWHEEL = 0x020E;
    private const uint WM_QUIT = 0x0012;
    private const uint GA_ROOTOWNER = 3;

    private sealed record VisibleBarState(nint RootHwnd, PixelRect VisiblePhysicalBounds);

    private readonly object _lifecycleGate = new();
    private readonly RightClickDetector _detector = new();
    private Thread? _hookThread;
    private uint _hookThreadId;
    private nint _hookHandle;
    private LowLevelMouseProc? _hookCallback;
    private VisibleBarState _visibleBar = new(0, PixelRect.Empty);
    private volatile bool _barPressedOnDown;
    private volatile bool _hasPendingRightClick;
    private bool _running;
    private bool _disposed;

    public event Action<RightClickEvent>? RightClickDownObserved;
    public event Action<RightClickEvent>? RightClickCompleted;
    public event Action? CompanionBarClicked;
    public event Action? DismissRequested;

    public bool IsCompanionBarPointerHeld => _barPressedOnDown;

    public void SetVisibleCompanionBar(nint rootHwnd, PixelRect visiblePhysicalBounds)
    {
        if (rootHwnd == 0)
        {
            _hasPendingRightClick = false;
            Volatile.Write(ref _visibleBar, new VisibleBarState(0, PixelRect.Empty));
        }
        else
        {
            _hasPendingRightClick = false;
            Volatile.Write(ref _visibleBar, new VisibleBarState(rootHwnd, visiblePhysicalBounds));
        }
    }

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
                Name = "Glossa.RightClickMouseHook"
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
        _barPressedOnDown = false;
        _hasPendingRightClick = false;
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
                    _detector.Reset();
                    if (IsPointInsideVisibleBar(info.pt, inflatePx: 0))
                    {
                        _barPressedOnDown = true;
                    }
                    else
                    {
                        _barPressedOnDown = false;
                        QueueDismiss();
                    }
                    break;
                }
                case WM_LBUTTONUP:
                {
                    if (_barPressedOnDown)
                    {
                        _barPressedOnDown = false;
                        var info = Marshal.PtrToStructure<MSLLHOOKSTRUCT>(lParam);
                        if (IsPointInsideVisibleBar(info.pt, inflatePx: 8))
                        {
                            QueueAction(CompanionBarClicked);
                        }
                    }
                    break;
                }
                case WM_RBUTTONDOWN:
                {
                    var info = Marshal.PtrToStructure<MSLLHOOKSTRUCT>(lParam);
                    _barPressedOnDown = false;
                    if (IsPointInsideVisibleBar(info.pt, inflatePx: 0))
                    {
                        _detector.Reset();
                    }
                    else
                    {
                        _hasPendingRightClick = true;
                        var downEvent = _detector.OnRightDown(info.pt.X, info.pt.Y, Environment.TickCount64);
                        QueueRightClick(RightClickDownObserved, downEvent);
                    }
                    break;
                }
                case WM_RBUTTONUP:
                {
                    var info = Marshal.PtrToStructure<MSLLHOOKSTRUCT>(lParam);
                    if (_detector.TryCompleteRightClick(info.pt.X, info.pt.Y, Environment.TickCount64, out var clickEvent) &&
                        !IsPointInsideVisibleBar(info.pt, inflatePx: 0))
                    {
                        _hasPendingRightClick = true;
                        QueueRightClick(RightClickCompleted, clickEvent);
                    }
                    else
                    {
                        _hasPendingRightClick = false;
                    }
                    break;
                }
                case WM_MBUTTONDOWN:
                case WM_MOUSEWHEEL:
                case WM_MOUSEHWHEEL:
                    _detector.Reset();
                    _barPressedOnDown = false;
                    QueueDismiss();
                    break;
            }
        }

        return CallNextHookEx(_hookHandle, nCode, wParam, lParam);
    }

    private void QueueDismiss()
    {
        if (Volatile.Read(ref _visibleBar).RootHwnd == 0 && !_hasPendingRightClick)
        {
            return;
        }

        _hasPendingRightClick = false;
        QueueAction(DismissRequested);
    }

    private static void QueueAction(Action? callback)
    {
        if (callback is null)
        {
            return;
        }

        ThreadPool.UnsafeQueueUserWorkItem(static state => ((Action)state!)(), callback);
    }

    private static void QueueRightClick(Action<RightClickEvent>? callback, RightClickEvent ev)
    {
        if (callback is null)
        {
            return;
        }

        ThreadPool.UnsafeQueueUserWorkItem(static state =>
        {
            var (cb, click) = ((Action<RightClickEvent>, RightClickEvent))state!;
            cb(click);
        }, (callback, ev));
    }

    private bool IsPointInsideVisibleBar(Win32Interop.POINT pt, int inflatePx)
    {
        var bar = Volatile.Read(ref _visibleBar);
        if (bar.RootHwnd == 0)
        {
            return false;
        }

        if (!bar.VisiblePhysicalBounds.IsEmpty)
        {
            var b = bar.VisiblePhysicalBounds;
            if (pt.X >= b.X - inflatePx && pt.X <= b.Right + inflatePx &&
                pt.Y >= b.Y - inflatePx && pt.Y <= b.Bottom + inflatePx)
            {
                return true;
            }
        }

        if (inflatePx == 0)
        {
            var hit = WindowFromPoint(pt);
            if (hit != 0 && (hit == bar.RootHwnd || GetAncestor(hit, GA_ROOTOWNER) == bar.RootHwnd))
            {
                return true;
            }
        }

        return false;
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
