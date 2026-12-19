using System.Runtime.InteropServices;
using Glossa.Core;

namespace Glossa.Capture;

public interface IKeyboardHookMonitor : IDisposable
{
    bool IsHookInstalled { get; }
    bool CanReopenLastCapture { get; set; }
    bool IsUnpinnedLookupOpen { get; set; }
    bool IsSelectionFloatOpen { get; set; }
    Func<bool>? TryCancelActiveCapture { get; set; }
    event Action? UnpinnedLookupEscapeObserved;
    event Action? SelectionFloatDismissKeyObserved;

    void Start(TriggerKeys keys, Action<TriggerAction> onTrigger);
    void Start(TriggerBindingSet bindings, Action<TriggerAction> onTrigger);
    void UpdateBindings(TriggerKeys keys);
    void UpdateBindings(TriggerBindingSet bindings);
    void Stop();
}

public sealed class KeyboardHookMonitor : IKeyboardHookMonitor
{
    private readonly IFocusStateTracker _focusTracker;
    private readonly Func<PhysicalPoint, ScreenPoint>? _physicalToLogicalPoint;
    private readonly SynchronizationContext? _dispatchContext;
    private readonly object _lifecycleLock = new();

    private TriggerBindingSet _bindings = TriggerBindingSet.Empty;
    private Action<TriggerAction>? _onTrigger;
    private volatile bool _canReopenLastCapture;
    private volatile bool _isUnpinnedLookupOpen;
    private volatile bool _isSelectionFloatOpen;
    private Func<bool>? _tryCancelActiveCapture;

    private Thread? _hookThread;
    private uint _hookThreadId;
    private volatile bool _isHookInstalled;
    private NativeMethods.LowLevelKeyboardProc? _hookDelegate;

    // WHY: The dedicated hook thread is the only writer.
    private readonly ulong[] _downVkBits = new ulong[4];
    private uint _swallowedVkCode;

    public KeyboardHookMonitor(
        IFocusStateTracker? focusTracker,
        SynchronizationContext? dispatchContext)
        : this(focusTracker, physicalToLogicalPoint: null, dispatchContext: dispatchContext)
    {
    }

    public KeyboardHookMonitor(
        IFocusStateTracker? focusTracker = null,
        Func<PhysicalPoint, ScreenPoint>? physicalToLogicalPoint = null,
        SynchronizationContext? dispatchContext = null)
    {
        _focusTracker = focusTracker ?? new StubFocusStateTracker();
        _physicalToLogicalPoint = physicalToLogicalPoint;
        _dispatchContext = dispatchContext;
    }

    public bool IsHookInstalled => _isHookInstalled;

    public bool CanReopenLastCapture
    {
        get => _canReopenLastCapture;
        set => _canReopenLastCapture = value;
    }

    public bool IsUnpinnedLookupOpen
    {
        get => _isUnpinnedLookupOpen;
        set
        {
            _isUnpinnedLookupOpen = value;
            EnsureHookStateMatchesDemand();
        }
    }

    public bool IsSelectionFloatOpen
    {
        get => _isSelectionFloatOpen;
        set
        {
            _isSelectionFloatOpen = value;
            EnsureHookStateMatchesDemand();
        }
    }

    public Func<bool>? TryCancelActiveCapture
    {
        get => Volatile.Read(ref _tryCancelActiveCapture);
        set
        {
            Volatile.Write(ref _tryCancelActiveCapture, value);
            EnsureHookStateMatchesDemand();
        }
    }

    public event Action? UnpinnedLookupEscapeObserved;
    public event Action? SelectionFloatDismissKeyObserved;

    public void Start(TriggerKeys keys, Action<TriggerAction> onTrigger) =>
        Start(TriggerBindingSet.From(keys), onTrigger);

    public void Start(TriggerBindingSet bindings, Action<TriggerAction> onTrigger)
    {
        ArgumentNullException.ThrowIfNull(bindings);
        ArgumentNullException.ThrowIfNull(onTrigger);

        lock (_lifecycleLock)
        {
            Volatile.Write(ref _bindings, bindings);
            Volatile.Write(ref _onTrigger, onTrigger);
            ReconcileHookThreadLocked();
        }
    }

    public void UpdateBindings(TriggerKeys keys) =>
        UpdateBindings(TriggerBindingSet.From(keys));

    public void UpdateBindings(TriggerBindingSet bindings)
    {
        ArgumentNullException.ThrowIfNull(bindings);

        lock (_lifecycleLock)
        {
            Volatile.Write(ref _bindings, bindings);
            ReconcileHookThreadLocked();
        }
    }

    public void Stop()
    {
        lock (_lifecycleLock)
        {
            Volatile.Write(ref _bindings, TriggerBindingSet.Empty);
            Volatile.Write(ref _onTrigger, null);
            _isUnpinnedLookupOpen = false;
            _isSelectionFloatOpen = false;
            Volatile.Write(ref _tryCancelActiveCapture, null);
            StopHookThreadLocked();
        }
    }

    private void EnsureHookStateMatchesDemand()
    {
        lock (_lifecycleLock)
        {
            if (_onTrigger is not null)
            {
                ReconcileHookThreadLocked();
            }
        }
    }

    private bool NeedsHookLocked()
    {
        if (_onTrigger is null)
        {
            return false;
        }

        // WHY: The global hook has no work when shortcuts are clear and Esc has no overlay to dismiss.
        var bindings = Volatile.Read(ref _bindings);
        return !bindings.IsEmpty ||
               _isUnpinnedLookupOpen ||
               _isSelectionFloatOpen ||
               Volatile.Read(ref _tryCancelActiveCapture) is not null;
    }

    private void ReconcileHookThreadLocked()
    {
        if (NeedsHookLocked())
        {
            StartHookThreadLocked();
        }
        else
        {
            StopHookThreadLocked();
        }
    }

    private void StartHookThreadLocked()
    {
        if (_hookThread is { IsAlive: true })
        {
            return;
        }

        using var ready = new ManualResetEventSlim(false);
        var thread = new Thread(() => RunHookMessagePump(ready))
        {
            Name = "Glossa.LowLevelKeyboardHook",
            IsBackground = true,
            Priority = ThreadPriority.Highest,
        };
        thread.SetApartmentState(ApartmentState.STA);
        _hookThread = thread;
        thread.Start();
        ready.Wait(TimeSpan.FromSeconds(3));
    }

    private void StopHookThreadLocked()
    {
        var thread = _hookThread;
        uint threadId = _hookThreadId;
        _hookThread = null;
        _hookThreadId = 0;

        if (thread is null)
        {
            _isHookInstalled = false;
            return;
        }

        if (threadId != 0)
        {
            _ = NativeMethods.PostThreadMessageW(threadId, NativeMethods.WM_QUIT, 0, 0);
        }

        thread.Join(TimeSpan.FromSeconds(2));
        _isHookInstalled = false;
    }

    private void RunHookMessagePump(ManualResetEventSlim ready)
    {
        _hookThreadId = NativeMethods.GetCurrentThreadId();
        Array.Clear(_downVkBits);
        _swallowedVkCode = 0;

        // WHY: PostThreadMessage requires the receiving thread's message queue to exist.
        _ = NativeMethods.PeekMessageW(out _, 0, 0, 0, 0);

        _hookDelegate = HookCallback;
        nint hMod = NativeMethods.GetModuleHandleW(null);
        nint hookHandle = NativeMethods.SetWindowsHookExW(
            NativeMethods.WH_KEYBOARD_LL,
            _hookDelegate,
            hMod,
            0);

        _isHookInstalled = hookHandle != 0;
        ready.Set();

        if (hookHandle == 0)
        {
            return;
        }

        try
        {
            while (NativeMethods.GetMessageW(out var msg, 0, 0, 0) > 0)
            {
                NativeMethods.TranslateMessage(ref msg);
                NativeMethods.DispatchMessageW(ref msg);
            }
        }
        finally
        {
            _isHookInstalled = false;
            _ = NativeMethods.UnhookWindowsHookEx(hookHandle);
            GC.KeepAlive(_hookDelegate);
        }
    }

    private nint HookCallback(int nCode, nuint wParam, nint lParam)
    {
        if (nCode >= NativeMethods.HC_ACTION && lParam != 0)
        {
            var kb = Marshal.PtrToStructure<NativeMethods.KBDLLHOOKSTRUCT>(lParam);
            if (ProcessHookStruct(in kb, (uint)wParam, queryHardwareAsyncKeyState: true))
            {
                return 1;
            }
        }

        return NativeMethods.CallNextHookEx(0, nCode, wParam, lParam);
    }

    internal bool ProcessHookStruct(
        in NativeMethods.KBDLLHOOKSTRUCT kb,
        uint msg,
        bool queryHardwareAsyncKeyState = true,
        PhysicalPoint? cursorOverride = null)
    {
        // WHY: Remote desktop input is injected too. Only ignore events tagged by Glossa itself.
        if (kb.dwExtraInfo == Win32KeyboardInputSender.SelfInjectedExtraInfo)
        {
            return false;
        }

        bool isKeyUp = (kb.flags & NativeMethods.LLKHF_UP) != 0 ||
                       msg is NativeMethods.WM_KEYUP or NativeMethods.WM_SYSKEYUP;

        // WHY: Combine chronological WH_KEYBOARD_LL _downVkBits (immune to batched SendInput GetAsyncKeyState races)
        // with live GetAsyncKeyState (in case a modifier was already held before the hook installed).
        bool shift = IsVkDown(NativeMethods.VK_SHIFT) ||
                     IsVkDown(NativeMethods.VK_LSHIFT) ||
                     IsVkDown(NativeMethods.VK_RSHIFT) ||
                     (queryHardwareAsyncKeyState &&
                      (IsKeyCurrentlyDown(NativeMethods.VK_SHIFT) ||
                       IsKeyCurrentlyDown(NativeMethods.VK_LSHIFT) ||
                       IsKeyCurrentlyDown(NativeMethods.VK_RSHIFT)));

        bool ctrl = IsVkDown(NativeMethods.VK_CONTROL) ||
                    IsVkDown(NativeMethods.VK_LCONTROL) ||
                    IsVkDown(NativeMethods.VK_RCONTROL) ||
                    (queryHardwareAsyncKeyState &&
                     (IsKeyCurrentlyDown(NativeMethods.VK_CONTROL) ||
                      IsKeyCurrentlyDown(NativeMethods.VK_LCONTROL) ||
                      IsKeyCurrentlyDown(NativeMethods.VK_RCONTROL)));

        bool alt = (kb.flags & NativeMethods.LLKHF_ALTDOWN) != 0 ||
                   IsVkDown(NativeMethods.VK_MENU) ||
                   IsVkDown(NativeMethods.VK_LMENU) ||
                   IsVkDown(NativeMethods.VK_RMENU) ||
                   (queryHardwareAsyncKeyState &&
                    (IsKeyCurrentlyDown(NativeMethods.VK_MENU) ||
                     IsKeyCurrentlyDown(NativeMethods.VK_LMENU) ||
                     IsKeyCurrentlyDown(NativeMethods.VK_RMENU)));

        bool win = IsVkDown(NativeMethods.VK_LWIN) ||
                   IsVkDown(NativeMethods.VK_RWIN) ||
                   (queryHardwareAsyncKeyState &&
                    (IsKeyCurrentlyDown(NativeMethods.VK_LWIN) ||
                     IsKeyCurrentlyDown(NativeMethods.VK_RWIN)));

        return ProcessSyntheticKeyEvent(kb.vkCode, isKeyUp, shift, ctrl, alt, win, cursorOverride);
    }

    internal bool ProcessSyntheticKeyEvent(
        uint vkCode,
        bool isKeyUp,
        bool shift,
        bool ctrl,
        bool alt,
        bool win,
        PhysicalPoint? cursorOverride = null)
    {
        if (vkCode >= 256)
        {
            return false;
        }

        if (isKeyUp)
        {
            SetVkDown(vkCode, false);
            if (!VirtualKeyMapper.IsModifierVirtualKey(vkCode) && _swallowedVkCode == vkCode)
            {
                _swallowedVkCode = 0;
                return true;
            }

            return false;
        }

        bool isAutoRepeat = IsVkDown(vkCode);
        SetVkDown(vkCode, true);

        if (VirtualKeyMapper.IsModifierVirtualKey(vkCode))
        {
            return false;
        }

        if (_isSelectionFloatOpen && !isAutoRepeat)
        {
            var floatDismissHandlers = SelectionFloatDismissKeyObserved;
            if (floatDismissHandlers is not null)
            {
                DispatchAsync(() => floatDismissHandlers.Invoke());
            }
        }

        // WHY: System chords such as Ctrl+Shift+Esc must still reach Windows.
        if (vkCode == NativeMethods.VK_ESCAPE && !ctrl && !alt && !win && !shift)
        {
            if (isAutoRepeat)
            {
                return _swallowedVkCode == NativeMethods.VK_ESCAPE;
            }

            var cancelCapture = Volatile.Read(ref _tryCancelActiveCapture);
            if (cancelCapture is not null && cancelCapture())
            {
                _swallowedVkCode = NativeMethods.VK_ESCAPE;
                return true;
            }

            if (_isUnpinnedLookupOpen)
            {
                var escHandlers = UnpinnedLookupEscapeObserved;
                if (escHandlers is not null)
                {
                    DispatchAsync(() => escHandlers.Invoke());
                }
                // WHY: The foreground app keeps keyboard focus during a lookup.
                return false;
            }
        }

        var pressed = VirtualKeyMapper.FromVirtualKey(vkCode, shift: shift, ctrl: ctrl, alt: alt, win: win);
        if (pressed is null)
        {
            if (!isAutoRepeat) _swallowedVkCode = 0;
            return false;
        }

        var bindings = Volatile.Read(ref _bindings);
        var focus = _focusTracker.Current;

        var decision = TriggerDecision.Decide(
            pressed: pressed,
            bindings: bindings,
            focusSnapshot: focus,
            canReopenLastCapture: _canReopenLastCapture,
            isAutoRepeat: isAutoRepeat,
            repeatOfSwallowed: _swallowedVkCode == vkCode);

        if (!isAutoRepeat)
        {
            _swallowedVkCode = 0;
        }

        switch (decision.Outcome)
        {
            case TriggerDecisionOutcome.Pass:
                return false;

            case TriggerDecisionOutcome.Swallow:
                return true;

            case TriggerDecisionOutcome.Fire when decision.ActionKind is { } actionKind:
                _swallowedVkCode = vkCode;
                PhysicalPoint physicalCursor = cursorOverride ?? ReadCursorPhysicalPoint();
                ScreenPoint logicalCursor = _physicalToLogicalPoint is not null
                    ? _physicalToLogicalPoint(physicalCursor)
                    : new ScreenPoint(physicalCursor.X, physicalCursor.Y);

                var action = new TriggerAction(
                    Kind: actionKind,
                    PhysicalCursor: physicalCursor,
                    LogicalCursor: logicalCursor,
                    IsTargetElevated: focus.IsElevatedTarget);

                var callback = Volatile.Read(ref _onTrigger);
                if (callback is not null)
                {
                    DispatchAsync(() => callback(action));
                }

                return true;

            default:
                return false;
        }
    }

    private void DispatchAsync(Action work)
    {
        if (_dispatchContext is not null)
        {
            _dispatchContext.Post(static s => ((Action)s!)(), work);
        }
        else
        {
            ThreadPool.UnsafeQueueUserWorkItem(static s => s(), work, preferLocal: false);
        }
    }

    private static PhysicalPoint ReadCursorPhysicalPoint()
    {
        return NativeMethods.GetCursorPos(out var pt)
            ? new PhysicalPoint(pt.X, pt.Y)
            : PhysicalPoint.Zero;
    }

    private static bool IsKeyCurrentlyDown(int vKey) =>
        (NativeMethods.GetAsyncKeyState(vKey) & 0x8000) != 0;

    private bool IsVkDown(uint vk) =>
        (_downVkBits[vk >> 6] & (1UL << (int)(vk & 63))) != 0;

    private void SetVkDown(uint vk, bool down)
    {
        int idx = (int)(vk >> 6);
        ulong mask = 1UL << (int)(vk & 63);
        if (down) _downVkBits[idx] |= mask;
        else _downVkBits[idx] &= ~mask;
    }

    public void Dispose() => Stop();
}

public sealed class StubKeyboardHookMonitor : IKeyboardHookMonitor
{
    private TriggerBindingSet _bindings = TriggerBindingSet.Empty;
    private Action<TriggerAction>? _onTrigger;

    public bool IsHookInstalled => !_bindings.IsEmpty && _onTrigger is not null;
    public bool CanReopenLastCapture { get; set; }
    public bool IsUnpinnedLookupOpen { get; set; }
    public bool IsSelectionFloatOpen { get; set; }
    public Func<bool>? TryCancelActiveCapture { get; set; }
    public event Action? UnpinnedLookupEscapeObserved;
    public event Action? SelectionFloatDismissKeyObserved;

    public void Start(TriggerKeys keys, Action<TriggerAction> onTrigger) =>
        Start(TriggerBindingSet.From(keys), onTrigger);

    public void Start(TriggerBindingSet bindings, Action<TriggerAction> onTrigger)
    {
        _bindings = bindings;
        _onTrigger = onTrigger;
    }

    public void UpdateBindings(TriggerKeys keys) =>
        _bindings = TriggerBindingSet.From(keys);

    public void UpdateBindings(TriggerBindingSet bindings) =>
        _bindings = bindings;

    public void SimulateTrigger(TriggerAction action) =>
        _onTrigger?.Invoke(action);

    public void SimulateUnpinnedEscape() =>
        UnpinnedLookupEscapeObserved?.Invoke();

    public void SimulateSelectionFloatDismissKey() =>
        SelectionFloatDismissKeyObserved?.Invoke();

    public void Stop()
    {
        _bindings = TriggerBindingSet.Empty;
        _onTrigger = null;
    }

    public void Dispose() => Stop();
}
