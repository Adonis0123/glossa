using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using Glossa.Core;
using Microsoft.Win32;

namespace Glossa.Capture;

public interface IKeyboardHookMonitor : IDisposable
{
    bool IsHookInstalled { get; }
    bool CanReopenLastCapture { get; set; }
    bool IsUnpinnedLookupOpen { get; set; }
    bool IsSelectionFloatOpen { get; set; }
    bool IsSuspended { get; set; }
    Func<bool>? TryCancelActiveCapture { get; set; }
    event Action? UnpinnedLookupEscapeObserved;
    event Action? SelectionFloatDismissKeyObserved;

    void Start(TriggerKeys keys, Action<TriggerAction> onTrigger);
    void Start(TriggerBindingSet bindings, Action<TriggerAction> onTrigger);
    void UpdateBindings(TriggerKeys keys);
    void UpdateBindings(TriggerBindingSet bindings);
    void Stop();
}

internal interface IHotKeyRegistrar
{
    bool Register(int id, uint modifiers, uint virtualKey);
    bool Unregister(int id);
}

internal sealed class Win32HotKeyRegistrar : IHotKeyRegistrar
{
    public bool Register(int id, uint modifiers, uint virtualKey) =>
        NativeMethods.RegisterHotKey(0, id, modifiers, virtualKey);

    public bool Unregister(int id) =>
        NativeMethods.UnregisterHotKey(0, id);
}

internal interface ILowLevelHookBackend
{
    nint Install(NativeMethods.LowLevelKeyboardProc callback);
    bool Uninstall(nint hookHandle);
    nuint StartTimer(uint intervalMs);
    bool StopTimer(nuint timerId);
}

internal sealed class Win32LowLevelHookBackend : ILowLevelHookBackend
{
    public nint Install(NativeMethods.LowLevelKeyboardProc callback)
    {
        nint hMod = NativeMethods.GetModuleHandleW(null);
        return NativeMethods.SetWindowsHookExW(NativeMethods.WH_KEYBOARD_LL, callback, hMod, 0);
    }

    public bool Uninstall(nint hookHandle) =>
        NativeMethods.UnhookWindowsHookEx(hookHandle);

    public nuint StartTimer(uint intervalMs) =>
        NativeMethods.SetTimer(0, 0, intervalMs, 0);

    public bool StopTimer(nuint timerId) =>
        NativeMethods.KillTimer(0, timerId);
}

// WHY: Independent ThreadPool work items can reorder consecutive F5 triggers while computing monitor DPI,
// causing an older lookup to cancel a newer one. Drain triggers and Escape notifications strictly FIFO off the hook thread.
internal sealed class SerialWorkQueue
{
    private readonly ConcurrentQueue<Action> _queue = new();
    private int _draining;

    public void Enqueue(Action work)
    {
        _queue.Enqueue(work);
        ScheduleDrain();
    }

    private void ScheduleDrain()
    {
        if (Interlocked.Exchange(ref _draining, 1) == 0)
        {
            ThreadPool.UnsafeQueueUserWorkItem(static state => ((SerialWorkQueue)state!).DrainLoop(), this, preferLocal: false);
        }
    }

    private void DrainLoop()
    {
        while (true)
        {
            while (_queue.TryDequeue(out var work))
            {
                try
                {
                    work();
                }
                catch
                {
                }
            }

            Volatile.Write(ref _draining, 0);
            if (_queue.IsEmpty || Interlocked.Exchange(ref _draining, 1) != 0)
            {
                return;
            }
        }
    }
}

public sealed class KeyboardHookMonitor : IKeyboardHookMonitor
{
    private const uint WmAppSync = NativeMethods.WM_APP + 1;
    private const uint WmAppReinstall = NativeMethods.WM_APP + 2;
    private const uint WmAppForegroundChanged = NativeMethods.WM_APP + 3;

    private const int HotKeyIdImage = 1;
    private const int HotKeyIdAnywhere = 2;
    private const int HotKeyIdPrimary = 3;
    private const int HotKeyIdInput = 4;
    private const int HotKeyIdReopen = 5;
    private const int HotKeyIdSelectText = 6;
    private const int HotKeyIdReplace = 7;

    // WHY: Batched SendInput injects modifier+key within milliseconds; anything older with hardware UP is a missed KEYUP.
    internal const long InjectedBatchGraceMs = 250;
    // WHY: Max Windows key auto-repeat delay is 1000 ms; a repeat gap above 1500 ms indicates a missed KEYUP.
    internal const long StaleKeyDownThresholdMs = 1500;
    internal const long ForegroundWatchdogThresholdMs = 30_000;
    internal const long FailedInstallRetryCooldownMs = 5_000;
    private const uint HookWatchdogTimerIntervalMs = 60_000;
    private const uint RetryTimerIntervalMs = 5_000;

    [Flags]
    private enum BindingSlotMask
    {
        None = 0,
        Image = 1 << 0,
        Anywhere = 1 << 1,
        Primary = 1 << 2,
        Input = 1 << 3,
        Reopen = 1 << 4,
        SelectText = 1 << 5,
        Replace = 1 << 6,
    }

    private readonly record struct RegisteredHotKey(
        TriggerActionKind ActionKind,
        uint Modifiers,
        uint VirtualKey,
        bool PendingUnregister = false);

    // WHY: Isolate every pump thread's Win32 handles, hotkeys, and timers so a slow-to-exit prior thread
    // can never clobber a newer generation's registrations or state.
    private sealed class PumpState(long generation)
    {
        public long Generation { get; } = generation;
        public Dictionary<int, RegisteredHotKey> RegisteredHotKeys { get; } = new(7);
        public nint HookHandle;
        public nuint TimerId;
        public uint TimerIntervalMs;
        public bool NeedsLowLevelHook;
        public long LastHookEventTick;
        public long LastHookReinstallTick;
        public NativeMethods.LowLevelKeyboardProc? HookDelegate;
    }

    private readonly IFocusStateTracker _focusTracker;
    private readonly Func<PhysicalPoint, ScreenPoint>? _physicalToLogicalPoint;
    private readonly SynchronizationContext? _dispatchContext;
    private readonly SerialWorkQueue _serialDispatch = new();
    private readonly IHotKeyRegistrar _hotKeyRegistrar;
    private readonly ILowLevelHookBackend _hookBackend;
    private readonly Func<int, bool> _isKeyCurrentlyDown;
    private readonly Func<long> _tickProvider;
    private readonly bool _subscribeSystemEvents;
    private readonly bool _allowLowLevelHook;
    private readonly object _lifecycleLock = new();
    private readonly object _syncWaitLock = new();

    private TriggerBindingSet _bindings = TriggerBindingSet.Empty;
    private Action<TriggerAction>? _onTrigger;
    private volatile bool _canReopenLastCapture;
    private volatile bool _isUnpinnedLookupOpen;
    private volatile bool _isSelectionFloatOpen;
    private volatile bool _isSuspended;
    private Func<bool>? _tryCancelActiveCapture;

    private Thread? _hookThread;
    private Thread? _retiringThread;
    private uint _hookThreadId;
    private long _activePumpGeneration;
    private PumpState? _activePumpState;
    private volatile bool _isHookInstalled;
    private volatile bool _isLowLevelHookInstalled;
    private volatile bool _needsLowLevelHook;
    private volatile bool _hasPendingRetry;
    private int _registeredHotKeyCount;
    private int _hotKeyManagedSlotsMask;
    private int _reinstallCount;
    private int _foregroundMessagesProcessed;
    private bool _systemEventsSubscribed;
    private bool _pumpExited = true;
    private long _requestedSyncEpoch;
    private long _completedSyncEpoch;

    // WHY: Only the active hook thread (or deterministic single-threaded unit tests) mutates key tracking arrays.
    private readonly ulong[] _downVkBits = new ulong[4];
    private readonly long[] _injectedModDownTicks = new long[256];
    private readonly long[] _nonModDownTicks = new long[256];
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
        : this(
            focusTracker,
            physicalToLogicalPoint,
            dispatchContext,
            hotKeyRegistrar: null,
            hookBackend: null,
            isKeyCurrentlyDown: null,
            tickProvider: null,
            subscribeSystemEvents: true,
            allowLowLevelHook: true)
    {
    }

    internal KeyboardHookMonitor(
        IFocusStateTracker? focusTracker,
        Func<PhysicalPoint, ScreenPoint>? physicalToLogicalPoint,
        SynchronizationContext? dispatchContext,
        IHotKeyRegistrar? hotKeyRegistrar,
        ILowLevelHookBackend? hookBackend = null,
        Func<int, bool>? isKeyCurrentlyDown = null,
        Func<long>? tickProvider = null,
        bool subscribeSystemEvents = false,
        bool allowLowLevelHook = true)
    {
        _focusTracker = focusTracker ?? new StubFocusStateTracker();
        _physicalToLogicalPoint = physicalToLogicalPoint;
        _dispatchContext = dispatchContext;
        _hotKeyRegistrar = hotKeyRegistrar ?? new Win32HotKeyRegistrar();
        _hookBackend = hookBackend ?? new Win32LowLevelHookBackend();
        _isKeyCurrentlyDown = isKeyCurrentlyDown ?? IsKeyCurrentlyDown;
        _tickProvider = tickProvider ?? (() => Environment.TickCount64);
        _subscribeSystemEvents = subscribeSystemEvents;
        _allowLowLevelHook = allowLowLevelHook;
    }

    public bool IsHookInstalled => _isHookInstalled;
    internal bool IsLowLevelHookInstalled => _isLowLevelHookInstalled;
    internal int RegisteredHotKeyCount => Volatile.Read(ref _registeredHotKeyCount);
    internal int ReinstallCount => Volatile.Read(ref _reinstallCount);
    internal int ForegroundMessagesProcessed => Volatile.Read(ref _foregroundMessagesProcessed);

    public bool CanReopenLastCapture
    {
        get => _canReopenLastCapture;
        set
        {
            if (_canReopenLastCapture == value)
            {
                return;
            }

            _canReopenLastCapture = value;
            EnsureHookStateMatchesDemand();
        }
    }

    public bool IsUnpinnedLookupOpen
    {
        get => _isUnpinnedLookupOpen;
        set
        {
            if (_isUnpinnedLookupOpen == value)
            {
                return;
            }

            _isUnpinnedLookupOpen = value;
            EnsureHookStateMatchesDemand();
        }
    }

    public bool IsSelectionFloatOpen
    {
        get => _isSelectionFloatOpen;
        set
        {
            if (_isSelectionFloatOpen == value)
            {
                return;
            }

            _isSelectionFloatOpen = value;
            EnsureHookStateMatchesDemand();
        }
    }

    public bool IsSuspended
    {
        get => _isSuspended;
        set
        {
            if (_isSuspended == value)
            {
                return;
            }

            _isSuspended = value;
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
            SubscribeLifecycleEventsLocked();
            ReconcilePumpThreadLocked();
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
            ReconcilePumpThreadLocked();
        }
    }

    public void Stop()
    {
        lock (_lifecycleLock)
        {
            UnsubscribeLifecycleEventsLocked();
            Volatile.Write(ref _bindings, TriggerBindingSet.Empty);
            Volatile.Write(ref _onTrigger, null);
            _isUnpinnedLookupOpen = false;
            _isSelectionFloatOpen = false;
            _isSuspended = false;
            Volatile.Write(ref _tryCancelActiveCapture, null);
            StopHookThreadLocked();
        }
    }

    internal void RequestReinstall(bool wait = false)
    {
        lock (_lifecycleLock)
        {
            if (_hookThread is { IsAlive: true } && _hookThreadId != 0)
            {
                PostControlMessageLocked(WmAppReinstall, wait);
            }
        }
    }

    private void EnsureHookStateMatchesDemand()
    {
        lock (_lifecycleLock)
        {
            if (_onTrigger is not null)
            {
                ReconcilePumpThreadLocked();
            }
        }
    }

    private bool NeedsPumpThreadLocked()
    {
        if (_onTrigger is null)
        {
            return false;
        }

        // WHY: Keep the pump completely stopped when all shortcuts are cleared and no overlay needs Escape.
        var bindings = Volatile.Read(ref _bindings);
        return !bindings.IsEmpty ||
               _isUnpinnedLookupOpen ||
               _isSelectionFloatOpen ||
               Volatile.Read(ref _tryCancelActiveCapture) is not null;
    }

    private void ReconcilePumpThreadLocked()
    {
        if (NeedsPumpThreadLocked())
        {
            if (_hookThread is { IsAlive: true } && _hookThreadId != 0)
            {
                PostControlMessageLocked(WmAppSync, wait: true);
            }
            else
            {
                StartHookThreadLocked();
            }
        }
        else
        {
            StopHookThreadLocked();
        }
    }

    private void SubscribeLifecycleEventsLocked()
    {
        if (_systemEventsSubscribed)
        {
            return;
        }

        _systemEventsSubscribed = true;
        _focusTracker.ForegroundWindowChanged += OnForegroundWindowChanged;
        if (_subscribeSystemEvents)
        {
            try
            {
                SystemEvents.SessionSwitch += OnSessionSwitch;
                SystemEvents.PowerModeChanged += OnPowerModeChanged;
            }
            catch
            {
            }
        }
    }

    private void UnsubscribeLifecycleEventsLocked()
    {
        if (!_systemEventsSubscribed)
        {
            return;
        }

        _systemEventsSubscribed = false;
        _focusTracker.ForegroundWindowChanged -= OnForegroundWindowChanged;
        if (_subscribeSystemEvents)
        {
            try
            {
                SystemEvents.SessionSwitch -= OnSessionSwitch;
                SystemEvents.PowerModeChanged -= OnPowerModeChanged;
            }
            catch
            {
            }
        }
    }

    private void OnSessionSwitch(object? sender, SessionSwitchEventArgs e)
    {
        if (e.Reason is SessionSwitchReason.SessionUnlock
            or SessionSwitchReason.SessionLogon
            or SessionSwitchReason.ConsoleConnect
            or SessionSwitchReason.RemoteConnect
            or SessionSwitchReason.SessionLock
            or SessionSwitchReason.ConsoleDisconnect
            or SessionSwitchReason.RemoteDisconnect)
        {
            RequestReinstall(wait: false);
        }
    }

    private void OnPowerModeChanged(object? sender, PowerModeChangedEventArgs e)
    {
        if (e.Mode == PowerModes.Resume)
        {
            RequestReinstall(wait: false);
        }
    }

    private void OnForegroundWindowChanged(nint hwnd)
    {
        if (!_needsLowLevelHook && !_hasPendingRetry)
        {
            return;
        }

        uint tid = Volatile.Read(ref _hookThreadId);
        if (tid != 0)
        {
            _ = NativeMethods.PostThreadMessageW(tid, WmAppForegroundChanged, 0, 0);
        }
    }

    private void StartHookThreadLocked()
    {
        if (_hookThread is { IsAlive: true })
        {
            return;
        }

        if (_retiringThread is { IsAlive: true })
        {
            // WHY: Wait for a slow-to-exit previous pump thread to finish unregistering its Win32 hotkeys before starting a new one.
            if (!_retiringThread.Join(TimeSpan.FromSeconds(2)))
            {
                return;
            }

            _retiringThread = null;
        }

        long generation = Interlocked.Increment(ref _activePumpGeneration);
        lock (_syncWaitLock)
        {
            _pumpExited = false;
            _requestedSyncEpoch = 0;
            _completedSyncEpoch = 0;
        }

        using var ready = new ManualResetEventSlim(false);
        var state = new PumpState(generation);
        var thread = new Thread(() => RunHookMessagePump(state, ready))
        {
            Name = "Glossa.LowLevelKeyboardHook",
            IsBackground = true,
            Priority = ThreadPriority.Highest,
        };
        thread.SetApartmentState(ApartmentState.STA);
        _hookThread = thread;
        Volatile.Write(ref _activePumpState, state);
        thread.Start();
        ready.Wait(TimeSpan.FromSeconds(3));
    }

    private void StopHookThreadLocked()
    {
        var thread = _hookThread;
        uint threadId = Volatile.Read(ref _hookThreadId);
        _hookThread = null;
        Volatile.Write(ref _hookThreadId, 0);
        Interlocked.Increment(ref _activePumpGeneration);
        Volatile.Write(ref _activePumpState, null);

        if (thread is null)
        {
            ClearPublishedState();
            return;
        }

        bool exited = false;
        if (threadId != 0)
        {
            for (int attempt = 0; attempt < 3; attempt++)
            {
                if (NativeMethods.PostThreadMessageW(threadId, NativeMethods.WM_QUIT, 0, 0))
                {
                    if (thread.Join(TimeSpan.FromSeconds(2)))
                    {
                        exited = true;
                        break;
                    }
                }
                else
                {
                    if (!thread.IsAlive || thread.Join(TimeSpan.FromMilliseconds(50)))
                    {
                        exited = true;
                        break;
                    }
                }
            }
        }
        else
        {
            exited = thread.Join(TimeSpan.FromSeconds(2));
        }

        if (!exited && thread.IsAlive)
        {
            _retiringThread = thread;
        }

        ClearPublishedState();
    }

    private void ClearPublishedState()
    {
        _isHookInstalled = false;
        _isLowLevelHookInstalled = false;
        _needsLowLevelHook = false;
        _hasPendingRetry = false;
        Volatile.Write(ref _registeredHotKeyCount, 0);
        Volatile.Write(ref _hotKeyManagedSlotsMask, 0);
    }

    private void PostControlMessageLocked(uint message, bool wait)
    {
        uint tid = Volatile.Read(ref _hookThreadId);
        if (tid == 0)
        {
            return;
        }

        long targetEpoch;
        lock (_syncWaitLock)
        {
            if (_pumpExited)
            {
                return;
            }

            targetEpoch = ++_requestedSyncEpoch;
        }

        bool posted = false;
        for (int attempt = 0; attempt < 3; attempt++)
        {
            if (NativeMethods.PostThreadMessageW(tid, message, 0, 0))
            {
                posted = true;
                break;
            }

            Thread.Sleep(5);
        }

        if (!posted)
        {
            _hasPendingRetry = true;
            return;
        }

        if (!wait || tid == NativeMethods.GetCurrentThreadId())
        {
            return;
        }

        long deadline = Environment.TickCount64 + 1500;
        lock (_syncWaitLock)
        {
            while (!_pumpExited && _completedSyncEpoch < targetEpoch)
            {
                long remaining = deadline - Environment.TickCount64;
                if (remaining <= 0)
                {
                    break;
                }

                Monitor.Wait(_syncWaitLock, (int)Math.Min(remaining, 250));
            }
        }
    }

    private void RunHookMessagePump(PumpState state, ManualResetEventSlim ready)
    {
        if (Volatile.Read(ref _activePumpGeneration) == state.Generation)
        {
            Volatile.Write(ref _hookThreadId, NativeMethods.GetCurrentThreadId());
        }

        ResetKeyTrackingState();

        // WHY: PostThreadMessage requires the receiving thread's message queue to exist.
        _ = NativeMethods.PeekMessageW(out _, 0, 0, 0, 0);

        state.HookDelegate = (nCode, wParam, lParam) => HookCallback(state, nCode, wParam, lParam);
        SyncRegistrationsOnPumpThread(state, forceReinstall: false);
        ready.Set();

        try
        {
            while (NativeMethods.GetMessageW(out var msg, 0, 0, 0) > 0)
            {
                switch (msg.message)
                {
                    case NativeMethods.WM_HOTKEY:
                        HandleHotKeyMessageCore(state, unchecked((int)(long)msg.wParam), cursorOverride: null);
                        continue;

                    case WmAppSync:
                        SyncRegistrationsOnPumpThread(state, forceReinstall: false);
                        continue;

                    case WmAppReinstall:
                        SyncRegistrationsOnPumpThread(state, forceReinstall: true);
                        continue;

                    case WmAppForegroundChanged:
                        HandleForegroundChangedOnPumpThread(state);
                        continue;

                    case NativeMethods.WM_TIMER:
                        HandleWatchdogTimerOnPumpThread(state);
                        continue;
                }

                NativeMethods.TranslateMessage(ref msg);
                NativeMethods.DispatchMessageW(ref msg);
            }
        }
        finally
        {
            CleanupPumpRegistrations(state);
            if (Volatile.Read(ref _activePumpGeneration) == state.Generation)
            {
                lock (_syncWaitLock)
                {
                    _pumpExited = true;
                    Monitor.PulseAll(_syncWaitLock);
                }
            }

            GC.KeepAlive(state.HookDelegate);
        }
    }

    private void CleanupPumpRegistrations(PumpState state)
    {
        StopTimerOnPumpThread(state);
        UninstallLowLevelHookOnPumpThread(state);
        UnregisterAllHotKeysOnPumpThread(state, forceDrop: true);
        if (Volatile.Read(ref _activePumpGeneration) == state.Generation)
        {
            ClearPublishedState();
            ResetKeyTrackingState();
        }
    }

    private void SyncRegistrationsOnPumpThread(PumpState state, bool forceReinstall)
    {
        long observedEpoch;
        lock (_syncWaitLock)
        {
            observedEpoch = _requestedSyncEpoch;
        }

        var bindings = Volatile.Read(ref _bindings);
        bool suspended = _isSuspended;
        bool canReopen = _canReopenLastCapture;
        bool needEscapeOrFloat = _isUnpinnedLookupOpen ||
                                 _isSelectionFloatOpen ||
                                 Volatile.Read(ref _tryCancelActiveCapture) is not null;

        if (forceReinstall)
        {
            ResetKeyTrackingState();
            UnregisterAllHotKeysOnPumpThread(state, forceDrop: false);
        }

        // WHY: Use kernel RegisterHotKey (WM_HOTKEY) for unconditional non-character shortcuts so they
        // never suffer from WH_KEYBOARD_LL silent timeouts, stuck modifier bitmaps, or UIPI blocking over elevated windows.
        var desiredHotKeys = new Dictionary<int, RegisteredHotKey>(7);
        var claimedCombos = new HashSet<(uint Modifiers, uint Vk)>();
        BindingSlotMask duplicateKernelSlots = BindingSlotMask.None;

        if (!suspended)
        {
            ConsiderHotKeySlot(HotKeyIdImage, BindingSlotMask.Image, bindings.Image, TriggerActionKind.TranslateImage, desiredHotKeys, claimedCombos, ref duplicateKernelSlots);
            ConsiderHotKeySlot(HotKeyIdAnywhere, BindingSlotMask.Anywhere, bindings.Anywhere, TriggerActionKind.Translate, desiredHotKeys, claimedCombos, ref duplicateKernelSlots);
            ConsiderHotKeySlot(HotKeyIdPrimary, BindingSlotMask.Primary, bindings.Primary, TriggerActionKind.Translate, desiredHotKeys, claimedCombos, ref duplicateKernelSlots);
            ConsiderHotKeySlot(HotKeyIdInput, BindingSlotMask.Input, bindings.Input, TriggerActionKind.EnterText, desiredHotKeys, claimedCombos, ref duplicateKernelSlots);
            ConsiderHotKeySlot(HotKeyIdReplace, BindingSlotMask.Replace, bindings.Replace, TriggerActionKind.ReplaceText, desiredHotKeys, claimedCombos, ref duplicateKernelSlots);
            if (canReopen)
            {
                ConsiderHotKeySlot(HotKeyIdReopen, BindingSlotMask.Reopen, bindings.Reopen, TriggerActionKind.ReopenLastCapture, desiredHotKeys, claimedCombos, ref duplicateKernelSlots);
            }
            ConsiderHotKeySlot(HotKeyIdSelectText, BindingSlotMask.SelectText, bindings.SelectText, TriggerActionKind.SelectImageText, desiredHotKeys, claimedCombos, ref duplicateKernelSlots);
        }

        var staleIds = new List<int>();
        foreach (var (id, existing) in state.RegisteredHotKeys)
        {
            if (existing.PendingUnregister ||
                !desiredHotKeys.TryGetValue(id, out var next) ||
                next.Modifiers != existing.Modifiers ||
                next.VirtualKey != existing.VirtualKey)
            {
                staleIds.Add(id);
            }
        }

        foreach (int id in staleIds)
        {
            if (_hotKeyRegistrar.Unregister(id))
            {
                state.RegisteredHotKeys.Remove(id);
            }
            else
            {
                // WHY: Keep failed unregistrations tracked so the pump retries UnregisterHotKey instead of leaking an active OS hotkey.
                state.RegisteredHotKeys[id] = state.RegisteredHotKeys[id] with { PendingUnregister = true };
            }
        }

        foreach (var (id, spec) in desiredHotKeys)
        {
            if (state.RegisteredHotKeys.TryGetValue(id, out var existing))
            {
                if (existing.PendingUnregister)
                {
                    if (existing.Modifiers == spec.Modifiers && existing.VirtualKey == spec.VirtualKey)
                    {
                        state.RegisteredHotKeys[id] = spec;
                    }
                    continue;
                }

                if (existing.ActionKind != spec.ActionKind)
                {
                    state.RegisteredHotKeys[id] = spec;
                }
                continue;
            }

            if (_hotKeyRegistrar.Register(id, spec.Modifiers, spec.VirtualKey))
            {
                state.RegisteredHotKeys[id] = spec;
            }
        }

        bool hasUnregisterRetry = false;
        BindingSlotMask kernelManagedMask = duplicateKernelSlots;
        int activeHotKeyCount = 0;
        foreach (var (id, spec) in state.RegisteredHotKeys)
        {
            if (spec.PendingUnregister)
            {
                hasUnregisterRetry = true;
                continue;
            }

            activeHotKeyCount++;
            kernelManagedMask |= id switch
            {
                HotKeyIdImage => BindingSlotMask.Image,
                HotKeyIdAnywhere => BindingSlotMask.Anywhere,
                HotKeyIdPrimary => BindingSlotMask.Primary,
                HotKeyIdInput => BindingSlotMask.Input,
                HotKeyIdReplace => BindingSlotMask.Replace,
                HotKeyIdReopen => BindingSlotMask.Reopen,
                HotKeyIdSelectText => BindingSlotMask.SelectText,
                _ => BindingSlotMask.None,
            };
        }

        bool hasHookFallbackBinding = !suspended && HasUnregisteredActiveBinding(bindings, kernelManagedMask, canReopen);
        bool needsLowLevelHook = !suspended && _allowLowLevelHook && (hasHookFallbackBinding || needEscapeOrFloat);
        state.NeedsLowLevelHook = needsLowLevelHook;

        if (needsLowLevelHook)
        {
            if (forceReinstall && state.HookHandle != 0)
            {
                UninstallLowLevelHookOnPumpThread(state);
            }

            if (state.HookHandle == 0)
            {
                InstallLowLevelHookOnPumpThread(state);
            }
        }
        else
        {
            UninstallLowLevelHookOnPumpThread(state);
        }

        bool hookInstallFailed = needsLowLevelHook && state.HookHandle == 0;
        bool needsRetryTimer = hasUnregisterRetry || hookInstallFailed;
        EnsurePumpTimerMatchesDemand(state, needsRetryTimer, needsLowLevelHook);

        if (forceReinstall)
        {
            Interlocked.Increment(ref _reinstallCount);
        }

        PublishPumpState(state, kernelManagedMask, activeHotKeyCount, needsRetryTimer);

        if (Volatile.Read(ref _activePumpGeneration) == state.Generation)
        {
            lock (_syncWaitLock)
            {
                if (observedEpoch > _completedSyncEpoch)
                {
                    _completedSyncEpoch = observedEpoch;
                }

                Monitor.PulseAll(_syncWaitLock);
            }
        }
    }

    private void PublishPumpState(PumpState state, BindingSlotMask kernelManagedMask, int activeHotKeyCount, bool hasPendingRetry)
    {
        if (Volatile.Read(ref _activePumpGeneration) != state.Generation)
        {
            return;
        }

        Volatile.Write(ref _hotKeyManagedSlotsMask, (int)kernelManagedMask);
        Volatile.Write(ref _registeredHotKeyCount, activeHotKeyCount);
        _needsLowLevelHook = state.NeedsLowLevelHook;
        _hasPendingRetry = hasPendingRetry;
        _isLowLevelHookInstalled = state.HookHandle != 0;
        _isHookInstalled = activeHotKeyCount > 0 || state.HookHandle != 0;
    }

    private static void ConsiderHotKeySlot(
        int id,
        BindingSlotMask slotBit,
        LogicalKeyChord? chord,
        TriggerActionKind actionKind,
        Dictionary<int, RegisteredHotKey> desiredHotKeys,
        HashSet<(uint Modifiers, uint Vk)> claimedCombos,
        ref BindingSlotMask duplicateKernelSlots)
    {
        if (chord is null || !VirtualKeyMapper.CanUseKernelHotKey(chord))
        {
            return;
        }

        var normalized = VirtualKeyMapper.NormalizeChord(chord);
        if (normalized is null || !VirtualKeyMapper.TryToVirtualKey(normalized.Key, out uint vk))
        {
            return;
        }

        uint mods = VirtualKeyMapper.ToHotKeyModifiers(normalized);
        if (!claimedCombos.Add((mods, vk)))
        {
            duplicateKernelSlots |= slotBit;
            return;
        }

        desiredHotKeys[id] = new RegisteredHotKey(actionKind, mods, vk);
    }

    private static bool HasUnregisteredActiveBinding(
        TriggerBindingSet bindings,
        BindingSlotMask kernelManagedMask,
        bool canReopen)
    {
        if (bindings.Image is not null && (kernelManagedMask & BindingSlotMask.Image) == 0) return true;
        if (bindings.Anywhere is not null && (kernelManagedMask & BindingSlotMask.Anywhere) == 0) return true;
        if (bindings.Primary is not null && (kernelManagedMask & BindingSlotMask.Primary) == 0) return true;
        if (bindings.Input is not null && (kernelManagedMask & BindingSlotMask.Input) == 0) return true;
        if (bindings.Replace is not null && (kernelManagedMask & BindingSlotMask.Replace) == 0) return true;
        if (canReopen && bindings.Reopen is not null && (kernelManagedMask & BindingSlotMask.Reopen) == 0) return true;
        if (bindings.SelectText is not null && (kernelManagedMask & BindingSlotMask.SelectText) == 0) return true;
        return false;
    }

    private void InstallLowLevelHookOnPumpThread(PumpState state)
    {
        ResetKeyTrackingState();
        state.HookHandle = _hookBackend.Install(state.HookDelegate!);
        long now = _tickProvider();
        state.LastHookEventTick = now;
        state.LastHookReinstallTick = now;
    }

    private void UninstallLowLevelHookOnPumpThread(PumpState state)
    {
        if (state.HookHandle != 0)
        {
            _ = _hookBackend.Uninstall(state.HookHandle);
            state.HookHandle = 0;
        }

        ResetKeyTrackingState();
    }

    private void UnregisterAllHotKeysOnPumpThread(PumpState state, bool forceDrop)
    {
        var ids = state.RegisteredHotKeys.Keys.ToList();
        foreach (int id in ids)
        {
            if (_hotKeyRegistrar.Unregister(id) || forceDrop)
            {
                state.RegisteredHotKeys.Remove(id);
            }
            else
            {
                state.RegisteredHotKeys[id] = state.RegisteredHotKeys[id] with { PendingUnregister = true };
            }
        }
    }

    private void EnsurePumpTimerMatchesDemand(PumpState state, bool needsRetryTimer, bool needsLowLevelHook)
    {
        uint desiredInterval = needsRetryTimer
            ? RetryTimerIntervalMs
            : (needsLowLevelHook ? HookWatchdogTimerIntervalMs : 0);

        if (desiredInterval == 0)
        {
            StopTimerOnPumpThread(state);
            return;
        }

        if (state.TimerId != 0 && state.TimerIntervalMs == desiredInterval)
        {
            return;
        }

        StopTimerOnPumpThread(state);
        // WHY: Bounded idle timer (60 s healthy watchdog, 5 s retry when hook install or hotkey unregister failed);
        // killed immediately when neither WH_KEYBOARD_LL nor retries are needed.
        state.TimerId = _hookBackend.StartTimer(desiredInterval);
        state.TimerIntervalMs = state.TimerId != 0 ? desiredInterval : 0;
    }

    private void StopTimerOnPumpThread(PumpState state)
    {
        if (state.TimerId != 0)
        {
            _ = _hookBackend.StopTimer(state.TimerId);
            state.TimerId = 0;
            state.TimerIntervalMs = 0;
        }
    }

    private void HandleForegroundChangedOnPumpThread(PumpState state)
    {
        try
        {
            if (_hasPendingRetry)
            {
                long nowRetry = _tickProvider();
                if (state.HookHandle != 0 || (nowRetry - state.LastHookReinstallTick) >= FailedInstallRetryCooldownMs)
                {
                    SyncRegistrationsOnPumpThread(state, forceReinstall: false);
                }

                return;
            }

            if (!state.NeedsLowLevelHook)
            {
                return;
            }

            PruneStaleTrackedKeysAgainstHardware();

            long now = _tickProvider();
            if (state.HookHandle == 0)
            {
                if ((now - state.LastHookReinstallTick) >= FailedInstallRetryCooldownMs)
                {
                    ReinstallLowLevelHookOnPumpThread(state);
                }

                return;
            }

            if ((now - state.LastHookEventTick) >= ForegroundWatchdogThresholdMs &&
                (now - state.LastHookReinstallTick) >= ForegroundWatchdogThresholdMs &&
                !AnyHardwareModifierDown())
            {
                ReinstallLowLevelHookOnPumpThread(state);
            }
        }
        finally
        {
            Interlocked.Increment(ref _foregroundMessagesProcessed);
        }
    }

    private void HandleWatchdogTimerOnPumpThread(PumpState state)
    {
        if (_hasPendingRetry)
        {
            SyncRegistrationsOnPumpThread(state, forceReinstall: false);
            return;
        }

        if (!state.NeedsLowLevelHook)
        {
            StopTimerOnPumpThread(state);
            return;
        }

        long now = _tickProvider();
        if (state.HookHandle == 0)
        {
            ReinstallLowLevelHookOnPumpThread(state);
            return;
        }

        if ((now - state.LastHookEventTick) >= HookWatchdogTimerIntervalMs &&
            (now - state.LastHookReinstallTick) >= HookWatchdogTimerIntervalMs &&
            !AnyHardwareModifierDown())
        {
            ReinstallLowLevelHookOnPumpThread(state);
        }
    }

    private void ReinstallLowLevelHookOnPumpThread(PumpState state)
    {
        UninstallLowLevelHookOnPumpThread(state);
        InstallLowLevelHookOnPumpThread(state);
        bool hookInstallFailed = state.NeedsLowLevelHook && state.HookHandle == 0;
        bool hasPendingUnregister = state.RegisteredHotKeys.Values.Any(static v => v.PendingUnregister);
        bool needsRetry = hookInstallFailed || hasPendingUnregister;
        EnsurePumpTimerMatchesDemand(state, needsRetry, state.NeedsLowLevelHook);
        Interlocked.Increment(ref _reinstallCount);

        int activeHotKeys = state.RegisteredHotKeys.Values.Count(static v => !v.PendingUnregister);
        if (Volatile.Read(ref _activePumpGeneration) == state.Generation)
        {
            _hasPendingRetry = needsRetry;
            _isLowLevelHookInstalled = state.HookHandle != 0;
            _isHookInstalled = activeHotKeys > 0 || state.HookHandle != 0;
        }
    }

    internal bool HandleHotKeyMessage(int hotKeyId, PhysicalPoint? cursorOverride = null)
    {
        var state = Volatile.Read(ref _activePumpState);
        return state is not null && HandleHotKeyMessageCore(state, hotKeyId, cursorOverride);
    }

    private bool HandleHotKeyMessageCore(PumpState state, int hotKeyId, PhysicalPoint? cursorOverride)
    {
        if (_isSuspended)
        {
            return false;
        }

        if (!state.RegisteredHotKeys.TryGetValue(hotKeyId, out var spec) || spec.PendingUnregister)
        {
            return false;
        }

        if (spec.ActionKind == TriggerActionKind.ReopenLastCapture && !_canReopenLastCapture)
        {
            return false;
        }

        FireTriggerAction(spec.ActionKind, cursorOverride);
        return true;
    }

    private nint HookCallback(PumpState state, int nCode, nuint wParam, nint lParam)
    {
        if (nCode >= NativeMethods.HC_ACTION && lParam != 0)
        {
            state.LastHookEventTick = _tickProvider();
            try
            {
                var kb = Marshal.PtrToStructure<NativeMethods.KBDLLHOOKSTRUCT>(lParam);
                if (ProcessHookStruct(in kb, (uint)wParam, queryHardwareAsyncKeyState: true))
                {
                    return 1;
                }
            }
            catch
            {
                // WHY: Never allow a managed exception to unwind across the Win32 low-level hook boundary.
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
        bool isInjected = (kb.flags & NativeMethods.LLKHF_INJECTED) != 0;
        long nowTick = _tickProvider();

        if (kb.vkCode < 256 && VirtualKeyMapper.IsModifierVirtualKey(kb.vkCode))
        {
            if (isKeyUp)
            {
                ClearModifierVk(kb.vkCode, queryHardwareAsyncKeyState);
            }
            else
            {
                SetVkDown(kb.vkCode, true);
                if (isInjected)
                {
                    _injectedModDownTicks[kb.vkCode] = nowTick;
                }
            }

            return false;
        }

        bool shift = ResolveModifierState(
            NativeMethods.VK_SHIFT,
            NativeMethods.VK_LSHIFT,
            NativeMethods.VK_RSHIFT,
            isInjected,
            queryHardwareAsyncKeyState,
            nowTick);

        bool ctrl = ResolveModifierState(
            NativeMethods.VK_CONTROL,
            NativeMethods.VK_LCONTROL,
            NativeMethods.VK_RCONTROL,
            isInjected,
            queryHardwareAsyncKeyState,
            nowTick);

        bool alt = (kb.flags & NativeMethods.LLKHF_ALTDOWN) != 0 ||
                   ResolveModifierState(
                       NativeMethods.VK_MENU,
                       NativeMethods.VK_LMENU,
                       NativeMethods.VK_RMENU,
                       isInjected,
                       queryHardwareAsyncKeyState,
                       nowTick);

        bool win = ResolveModifierState(
            0,
            NativeMethods.VK_LWIN,
            NativeMethods.VK_RWIN,
            isInjected,
            queryHardwareAsyncKeyState,
            nowTick);

        return ProcessSyntheticKeyEvent(kb.vkCode, isKeyUp, shift, ctrl, alt, win, cursorOverride, nowTick);
    }

    private bool ResolveModifierState(
        int genericVk,
        int leftVk,
        int rightVk,
        bool isInjected,
        bool queryHardwareAsyncKeyState,
        long nowTick)
    {
        if (!queryHardwareAsyncKeyState)
        {
            return (genericVk != 0 && IsVkDown((uint)genericVk)) ||
                   IsVkDown((uint)leftVk) ||
                   IsVkDown((uint)rightVk);
        }

        bool hwGeneric = genericVk != 0 && _isKeyCurrentlyDown(genericVk);
        bool hwLeft = _isKeyCurrentlyDown(leftVk);
        bool hwRight = _isKeyCurrentlyDown(rightVk);

        if (!isInjected)
        {
            // WHY: For physical keystrokes, live Windows async key state is authoritative; prune stale _downVkBits
            // left behind by Win+L lock screen, elevated windows (UIPI), UAC, or third-party SendInput mismatches.
            if (genericVk != 0 && !hwGeneric) ClearDownBit((uint)genericVk);
            if (!hwLeft) ClearDownBit((uint)leftVk);
            if (!hwRight) ClearDownBit((uint)rightVk);
            return hwGeneric || hwLeft || hwRight;
        }

        // WHY: For injected chords (batched SendInput / RDP), honor live hardware state plus freshly-injected
        // modifier bits within the short batch window, while pruning stale bits whose KEYUP was missed.
        bool recentGeneric = genericVk != 0 && IsFreshInjectedModifierDown((uint)genericVk, hwGeneric, nowTick);
        bool recentLeft = IsFreshInjectedModifierDown((uint)leftVk, hwLeft, nowTick);
        bool recentRight = IsFreshInjectedModifierDown((uint)rightVk, hwRight, nowTick);
        return hwGeneric || hwLeft || hwRight || recentGeneric || recentLeft || recentRight;
    }

    private bool IsFreshInjectedModifierDown(uint vk, bool hardwareDown, long nowTick)
    {
        if (!IsVkDown(vk))
        {
            return false;
        }

        if (hardwareDown)
        {
            return true;
        }

        long downTick = _injectedModDownTicks[vk];
        if (downTick > 0 && (nowTick - downTick) is >= 0 and <= InjectedBatchGraceMs)
        {
            return true;
        }

        ClearDownBit(vk);
        return false;
    }

    private void ClearModifierVk(uint vkCode, bool queryHardwareAsyncKeyState)
    {
        ClearDownBit(vkCode);
        switch (vkCode)
        {
            case NativeMethods.VK_LSHIFT:
            case NativeMethods.VK_RSHIFT:
                if (!IsVkDown(NativeMethods.VK_LSHIFT) && !IsVkDown(NativeMethods.VK_RSHIFT))
                {
                    ClearDownBit(NativeMethods.VK_SHIFT);
                }
                break;
            case NativeMethods.VK_SHIFT:
                if (!queryHardwareAsyncKeyState || !_isKeyCurrentlyDown(NativeMethods.VK_LSHIFT)) ClearDownBit(NativeMethods.VK_LSHIFT);
                if (!queryHardwareAsyncKeyState || !_isKeyCurrentlyDown(NativeMethods.VK_RSHIFT)) ClearDownBit(NativeMethods.VK_RSHIFT);
                break;
            case NativeMethods.VK_LCONTROL:
            case NativeMethods.VK_RCONTROL:
                if (!IsVkDown(NativeMethods.VK_LCONTROL) && !IsVkDown(NativeMethods.VK_RCONTROL))
                {
                    ClearDownBit(NativeMethods.VK_CONTROL);
                }
                break;
            case NativeMethods.VK_CONTROL:
                if (!queryHardwareAsyncKeyState || !_isKeyCurrentlyDown(NativeMethods.VK_LCONTROL)) ClearDownBit(NativeMethods.VK_LCONTROL);
                if (!queryHardwareAsyncKeyState || !_isKeyCurrentlyDown(NativeMethods.VK_RCONTROL)) ClearDownBit(NativeMethods.VK_RCONTROL);
                break;
            case NativeMethods.VK_LMENU:
            case NativeMethods.VK_RMENU:
                if (!IsVkDown(NativeMethods.VK_LMENU) && !IsVkDown(NativeMethods.VK_RMENU))
                {
                    ClearDownBit(NativeMethods.VK_MENU);
                }
                break;
            case NativeMethods.VK_MENU:
                if (!queryHardwareAsyncKeyState || !_isKeyCurrentlyDown(NativeMethods.VK_LMENU)) ClearDownBit(NativeMethods.VK_LMENU);
                if (!queryHardwareAsyncKeyState || !_isKeyCurrentlyDown(NativeMethods.VK_RMENU)) ClearDownBit(NativeMethods.VK_RMENU);
                break;
        }
    }

    private void PruneStaleTrackedKeysAgainstHardware()
    {
        int[] modifierVks =
        [
            NativeMethods.VK_SHIFT, NativeMethods.VK_LSHIFT, NativeMethods.VK_RSHIFT,
            NativeMethods.VK_CONTROL, NativeMethods.VK_LCONTROL, NativeMethods.VK_RCONTROL,
            NativeMethods.VK_MENU, NativeMethods.VK_LMENU, NativeMethods.VK_RMENU,
            NativeMethods.VK_LWIN, NativeMethods.VK_RWIN,
        ];

        foreach (int vk in modifierVks)
        {
            if (!_isKeyCurrentlyDown(vk))
            {
                ClearDownBit((uint)vk);
            }
        }
    }

    private bool AnyHardwareModifierDown() =>
        _isKeyCurrentlyDown(NativeMethods.VK_SHIFT) ||
        _isKeyCurrentlyDown(NativeMethods.VK_LSHIFT) ||
        _isKeyCurrentlyDown(NativeMethods.VK_RSHIFT) ||
        _isKeyCurrentlyDown(NativeMethods.VK_CONTROL) ||
        _isKeyCurrentlyDown(NativeMethods.VK_LCONTROL) ||
        _isKeyCurrentlyDown(NativeMethods.VK_RCONTROL) ||
        _isKeyCurrentlyDown(NativeMethods.VK_MENU) ||
        _isKeyCurrentlyDown(NativeMethods.VK_LMENU) ||
        _isKeyCurrentlyDown(NativeMethods.VK_RMENU) ||
        _isKeyCurrentlyDown(NativeMethods.VK_LWIN) ||
        _isKeyCurrentlyDown(NativeMethods.VK_RWIN);

    internal bool ProcessSyntheticKeyEvent(
        uint vkCode,
        bool isKeyUp,
        bool shift,
        bool ctrl,
        bool alt,
        bool win,
        PhysicalPoint? cursorOverride = null,
        long? eventTickMs = null)
    {
        if (vkCode >= 256)
        {
            return false;
        }

        if (isKeyUp)
        {
            ClearDownBit(vkCode);
            if (!VirtualKeyMapper.IsModifierVirtualKey(vkCode) && _swallowedVkCode == vkCode)
            {
                _swallowedVkCode = 0;
                return true;
            }

            return false;
        }

        long nowTick = eventTickMs ?? _tickProvider();
        bool isAutoRepeat = IsVkDown(vkCode);
        if (isAutoRepeat && !VirtualKeyMapper.IsModifierVirtualKey(vkCode))
        {
            long prevDown = _nonModDownTicks[vkCode];
            if (prevDown > 0 && (nowTick - prevDown) > StaleKeyDownThresholdMs)
            {
                isAutoRepeat = false;
                if (_swallowedVkCode == vkCode)
                {
                    _swallowedVkCode = 0;
                }
            }
        }

        SetVkDown(vkCode, true);
        if (!VirtualKeyMapper.IsModifierVirtualKey(vkCode))
        {
            _nonModDownTicks[vkCode] = nowTick;
        }

        if (VirtualKeyMapper.IsModifierVirtualKey(vkCode))
        {
            return false;
        }

        if (_isSuspended)
        {
            if (!isAutoRepeat) _swallowedVkCode = 0;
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

        var bindings = FilterHookBindings(
            Volatile.Read(ref _bindings),
            (BindingSlotMask)Volatile.Read(ref _hotKeyManagedSlotsMask));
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
                FireTriggerAction(actionKind, cursorOverride);
                return true;

            default:
                return false;
        }
    }

    private static TriggerBindingSet FilterHookBindings(TriggerBindingSet bindings, BindingSlotMask kernelManagedMask)
    {
        if (kernelManagedMask == BindingSlotMask.None || bindings.IsEmpty)
        {
            return bindings;
        }

        return new TriggerBindingSet(
            Primary: (kernelManagedMask & BindingSlotMask.Primary) != 0 ? null : bindings.Primary,
            Anywhere: (kernelManagedMask & BindingSlotMask.Anywhere) != 0 ? null : bindings.Anywhere,
            Input: (kernelManagedMask & BindingSlotMask.Input) != 0 ? null : bindings.Input,
            Replace: (kernelManagedMask & BindingSlotMask.Replace) != 0 ? null : bindings.Replace,
            Image: (kernelManagedMask & BindingSlotMask.Image) != 0 ? null : bindings.Image,
            SelectText: (kernelManagedMask & BindingSlotMask.SelectText) != 0 ? null : bindings.SelectText,
            Reopen: (kernelManagedMask & BindingSlotMask.Reopen) != 0 ? null : bindings.Reopen);
    }

    private void FireTriggerAction(TriggerActionKind actionKind, PhysicalPoint? cursorOverride)
    {
        var callback = Volatile.Read(ref _onTrigger);
        if (callback is null)
        {
            return;
        }

        // WHY: Keep WH_KEYBOARD_LL under ~10 us by reading only the physical cursor and focus flag here;
        // monitor DPI enumeration runs off the hook thread during serialized FIFO dispatch.
        PhysicalPoint physicalCursor = cursorOverride ?? ReadCursorPhysicalPoint();
        bool isElevated = _focusTracker.Current.IsElevatedTarget;
        var converter = _physicalToLogicalPoint;

        DispatchAsync(() =>
        {
            ScreenPoint logicalCursor = converter is not null
                ? converter(physicalCursor)
                : new ScreenPoint(physicalCursor.X, physicalCursor.Y);

            callback(new TriggerAction(
                Kind: actionKind,
                PhysicalCursor: physicalCursor,
                LogicalCursor: logicalCursor,
                IsTargetElevated: isElevated));
        });
    }

    private void DispatchAsync(Action work)
    {
        if (_dispatchContext is not null)
        {
            _dispatchContext.Post(static s => ((Action)s!)(), work);
        }
        else
        {
            _serialDispatch.Enqueue(work);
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

    private void ClearDownBit(uint vk)
    {
        SetVkDown(vk, false);
        _injectedModDownTicks[vk] = 0;
        _nonModDownTicks[vk] = 0;
    }

    private void ResetKeyTrackingState()
    {
        Array.Clear(_downVkBits);
        Array.Clear(_injectedModDownTicks);
        Array.Clear(_nonModDownTicks);
        _swallowedVkCode = 0;
    }

    public void Dispose() => Stop();
}

public sealed class StubKeyboardHookMonitor : IKeyboardHookMonitor
{
    private TriggerBindingSet _bindings = TriggerBindingSet.Empty;
    private Action<TriggerAction>? _onTrigger;

    public bool IsHookInstalled => !_bindings.IsEmpty && _onTrigger is not null && !IsSuspended;
    public bool CanReopenLastCapture { get; set; }
    public bool IsUnpinnedLookupOpen { get; set; }
    public bool IsSelectionFloatOpen { get; set; }
    public bool IsSuspended { get; set; }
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
