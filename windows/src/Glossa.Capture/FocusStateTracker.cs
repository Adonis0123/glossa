using System.Runtime.InteropServices;
using System.Windows.Automation;

namespace Glossa.Capture;

public readonly record struct FocusElementFacts(
    string? ControlTypeProgrammaticName,
    bool IsPassword,
    bool? IsValueReadOnly,
    bool HasValuePattern,
    bool HasTextPattern,
    bool HasEditableCaret,
    bool IsImeComposing,
    string? WindowClassName,
    bool QuerySucceeded = true,
    bool? IsTextReadOnly = null);

public static class FocusClassifier
{
    private static readonly HashSet<string> AlwaysEditableControlTypes = new(StringComparer.OrdinalIgnoreCase)
    {
        "ControlType.Edit",
    };

    private static readonly HashSet<string> NonTextControlTypes = new(StringComparer.OrdinalIgnoreCase)
    {
        "ControlType.Button",
        "ControlType.CheckBox",
        "ControlType.RadioButton",
        "ControlType.Slider",
        "ControlType.Spinner",
        "ControlType.MenuItem",
        "ControlType.MenuBar",
        "ControlType.Menu",
        "ControlType.List",
        "ControlType.ListItem",
        "ControlType.Tree",
        "ControlType.TreeItem",
        "ControlType.Tab",
        "ControlType.TabItem",
        "ControlType.ToolBar",
        "ControlType.ScrollBar",
        "ControlType.Image",
        "ControlType.TitleBar",
    };

    private static readonly string[] KnownWin32EditClassPrefixes =
    [
        "Edit",
        "RichEdit",
        "RICHEDIT",
        "Scintilla",
        "ConsoleWindowClass",
        "CASCADIA_HOSTING_WINDOW_CLASS",
    ];

    public static bool IsEditableInput(FocusElementFacts facts)
    {
        if (facts.IsPassword)
        {
            return true;
        }

        if (!string.IsNullOrEmpty(facts.WindowClassName))
        {
            foreach (string prefix in KnownWin32EditClassPrefixes)
            {
                if (facts.WindowClassName.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
                {
                    return facts.IsValueReadOnly != true;
                }
            }
        }

        if (!facts.QuerySucceeded)
        {
            return facts.HasEditableCaret;
        }

        string? controlType = facts.ControlTypeProgrammaticName;
        if (string.IsNullOrEmpty(controlType))
        {
            return facts.HasEditableCaret;
        }

        if (AlwaysEditableControlTypes.Contains(controlType))
        {
            return facts.IsValueReadOnly != true;
        }

        if (string.Equals(controlType, "ControlType.ComboBox", StringComparison.OrdinalIgnoreCase))
        {
            return (facts.HasValuePattern && facts.IsValueReadOnly != true) || facts.HasEditableCaret;
        }

        if (string.Equals(controlType, "ControlType.Document", StringComparison.OrdinalIgnoreCase))
        {
            if (facts.IsValueReadOnly == true)
            {
                return false;
            }

            if (facts.HasValuePattern && facts.IsValueReadOnly == false)
            {
                return true;
            }

            if (facts.IsTextReadOnly == false)
            {
                return true;
            }

            if (facts.IsTextReadOnly == true)
            {
                return false;
            }

            // WHY: Some UI Automation providers omit the read-only attribute even when a caret is present.
            return facts.HasEditableCaret;
        }

        if (NonTextControlTypes.Contains(controlType))
        {
            return false;
        }

        if (facts.HasValuePattern && facts.IsValueReadOnly == false)
        {
            return true;
        }

        if (facts.HasTextPattern && facts.IsTextReadOnly == false)
        {
            return true;
        }

        return facts.HasEditableCaret && facts.HasTextPattern;
    }
}

public interface IFocusStateTracker : IDisposable
{
    FocusSnapshot Current { get; }
    event Action<FocusSnapshot>? FocusChanged;
    event Action<nint>? ForegroundWindowChanged;
    void Start();
    void Stop();
    void ForceRefresh();
}

// WHY: Cross-process focus probes can block, so the keyboard hook reads a cached snapshot.
public sealed class FocusStateTracker : IFocusStateTracker
{
    private sealed class SnapshotBox(FocusSnapshot value)
    {
        public readonly FocusSnapshot Value = value;
    }

    private SnapshotBox _currentBox = new(FocusSnapshot.Default);
    private readonly object _lifecycleLock = new();
    private Thread? _hookThread;
    private uint _hookThreadId;
    private AutoResetEvent? _refreshSignal;
    private Thread? _uiaWorkerThread;
    private volatile bool _running;
    private NativeMethods.WinEventDelegate? _winEventDelegate;

    public FocusSnapshot Current => Volatile.Read(ref _currentBox).Value;

    public event Action<FocusSnapshot>? FocusChanged;
    public event Action<nint>? ForegroundWindowChanged;

    public void Start()
    {
        lock (_lifecycleLock)
        {
            if (_running)
            {
                return;
            }

            _running = true;
            _refreshSignal = new AutoResetEvent(initialState: true);

            var ready = new ManualResetEventSlim(false);
            _hookThread = new Thread(() => RunWinEventLoop(ready))
            {
                Name = "Glossa.FocusWinEventPump",
                IsBackground = true,
            };
            _hookThread.SetApartmentState(ApartmentState.STA);
            _hookThread.Start();
            ready.Wait(TimeSpan.FromSeconds(3));

            _uiaWorkerThread = new Thread(RunUiaProbeWorker)
            {
                Name = "Glossa.FocusUiaInspector",
                IsBackground = true,
            };
            _uiaWorkerThread.SetApartmentState(ApartmentState.STA);
            _uiaWorkerThread.Start();
        }
    }

    public void Stop()
    {
        Thread? hookThread;
        Thread? uiaThread;
        AutoResetEvent? signal;
        uint threadId;

        lock (_lifecycleLock)
        {
            if (!_running)
            {
                return;
            }

            _running = false;
            hookThread = _hookThread;
            uiaThread = _uiaWorkerThread;
            signal = _refreshSignal;
            threadId = _hookThreadId;
            _hookThread = null;
            _uiaWorkerThread = null;
            _refreshSignal = null;
            _hookThreadId = 0;
        }

        if (threadId != 0)
        {
            _ = NativeMethods.PostThreadMessageW(threadId, NativeMethods.WM_QUIT, 0, 0);
        }

        signal?.Set();
        hookThread?.Join(TimeSpan.FromSeconds(2));
        uiaThread?.Join(TimeSpan.FromSeconds(2));
        signal?.Dispose();
    }

    public void ForceRefresh()
    {
        _refreshSignal?.Set();
    }

    internal void PublishSnapshot(FocusSnapshot snapshot)
    {
        var previous = Volatile.Read(ref _currentBox).Value;
        Volatile.Write(ref _currentBox, new SnapshotBox(snapshot));
        if (previous != snapshot)
        {
            FocusChanged?.Invoke(snapshot);
        }
    }

    private void RunWinEventLoop(ManualResetEventSlim ready)
    {
        _hookThreadId = NativeMethods.GetCurrentThreadId();
        _ = NativeMethods.PeekMessageW(out _, 0, 0, 0, 0);

        _winEventDelegate = OnWinEvent;
        uint flags = NativeMethods.WINEVENT_OUTOFCONTEXT | NativeMethods.WINEVENT_SKIPOWNPROCESS;

        nint foregroundHook = NativeMethods.SetWinEventHook(
            NativeMethods.EVENT_SYSTEM_FOREGROUND,
            NativeMethods.EVENT_SYSTEM_FOREGROUND,
            0,
            _winEventDelegate,
            0,
            0,
            flags);

        nint focusHook = NativeMethods.SetWinEventHook(
            NativeMethods.EVENT_OBJECT_FOCUS,
            NativeMethods.EVENT_OBJECT_FOCUS,
            0,
            _winEventDelegate,
            0,
            0,
            flags);

        ready.Set();

        try
        {
            while (_running && NativeMethods.GetMessageW(out var msg, 0, 0, 0) > 0)
            {
                NativeMethods.TranslateMessage(ref msg);
                NativeMethods.DispatchMessageW(ref msg);
            }
        }
        finally
        {
            if (focusHook != 0) NativeMethods.UnhookWinEvent(focusHook);
            if (foregroundHook != 0) NativeMethods.UnhookWinEvent(foregroundHook);
            GC.KeepAlive(_winEventDelegate);
        }
    }

    private void OnWinEvent(
        nint hWinEventHook,
        uint eventType,
        nint hwnd,
        int idObject,
        int idChild,
        uint dwEventThread,
        uint dwmsEventTime)
    {
        _refreshSignal?.Set();
        if (eventType == NativeMethods.EVENT_SYSTEM_FOREGROUND && ForegroundWindowChanged is { } handler)
        {
            ThreadPool.UnsafeQueueUserWorkItem(static state =>
            {
                var (cb, h) = ((Action<nint>, nint))state!;
                cb(h);
            }, (handler, hwnd));
        }
    }

    private void RunUiaProbeWorker()
    {
        while (_running)
        {
            var signal = _refreshSignal;
            if (signal is null)
            {
                break;
            }

            try
            {
                _ = signal.WaitOne(250);
            }
            catch (ObjectDisposedException)
            {
                break;
            }

            if (!_running)
            {
                break;
            }

            try
            {
                var snapshot = ProbeLiveFocusSnapshot();
                PublishSnapshot(snapshot);
            }
            catch
            {
                // WHY: Keep previous or safe default snapshot if target app disappears mid-query.
            }
        }
    }

    private static readonly Guid IidIAccessible = new("618736E0-3C3D-11CF-810C-00AA00389B71");

    private static readonly string[] ExternalImeCandidateWindowClasses =
    [
        "Microsoft.IME.UIManager.CandidateWindow.Host",
        "IME_CandidateWindow",
        "SoPY_Comp",
        "WeaselPanel",
    ];

    public static FocusSnapshot ProbeLiveFocusSnapshot()
    {
        nint foregroundHwnd = NativeMethods.GetForegroundWindow();
        if (foregroundHwnd == 0)
        {
            return FocusSnapshot.Default;
        }

        uint threadId = NativeMethods.GetWindowThreadProcessId(foregroundHwnd, out uint processId);
        bool isElevated = UipiInspector.IsBlockedByUipi(foregroundHwnd);

        var guiInfo = new NativeMethods.GUITHREADINFO
        {
            cbSize = Marshal.SizeOf<NativeMethods.GUITHREADINFO>(),
        };

        bool hasGuiInfo = threadId != 0 && NativeMethods.GetGUIThreadInfo(threadId, ref guiInfo);
        nint focusHwnd = hasGuiInfo && guiInfo.hwndFocus != 0 ? guiInfo.hwndFocus : foregroundHwnd;
        string foregroundClassName = NativeMethods.GetWindowClassName(foregroundHwnd);
        string className = NativeMethods.GetWindowClassName(focusHwnd);
        if (string.IsNullOrEmpty(className))
        {
            className = foregroundClassName;
        }

        bool hasCaret = hasGuiInfo &&
                        ((guiInfo.flags & NativeMethods.GUI_CARETBLINKING) != 0 || guiInfo.hwndCaret != 0);
        bool isImeComposing = DetectImeComposing(focusHwnd, processId);

        if (isElevated)
        {
            var elevatedFacts = new FocusElementFacts(
                ControlTypeProgrammaticName: null,
                IsPassword: false,
                IsValueReadOnly: null,
                HasValuePattern: false,
                HasTextPattern: false,
                HasEditableCaret: hasCaret,
                IsImeComposing: isImeComposing,
                WindowClassName: className,
                QuerySucceeded: false);

            return new FocusSnapshot(
                IsEditableInput: FocusClassifier.IsEditableInput(elevatedFacts),
                IsImeComposing: isImeComposing,
                IsElevatedTarget: true,
                ForegroundHwnd: foregroundHwnd,
                ForegroundProcessId: processId,
                WindowClassName: className);
        }

        FocusElementFacts facts = ProbeUiaFocusedElement(hasCaret, isImeComposing, className);
        if (NeedsColdChromiumFocusWarmup(facts, className, foregroundClassName))
        {
            WarmupChromiumAccessibilityOnFocus(focusHwnd, foregroundHwnd);
            Thread.Sleep(30);
            facts = ProbeUiaFocusedElement(hasCaret, isImeComposing, className);
        }

        return new FocusSnapshot(
            IsEditableInput: FocusClassifier.IsEditableInput(facts),
            IsImeComposing: isImeComposing,
            IsElevatedTarget: false,
            ForegroundHwnd: foregroundHwnd,
            ForegroundProcessId: processId,
            WindowClassName: className);
    }

    internal static bool NeedsColdChromiumFocusWarmup(
        FocusElementFacts facts,
        string? focusClassName,
        string? foregroundClassName)
    {
        if (!IsChromiumOrRenderWidgetClass(focusClassName) &&
            !IsChromiumOrRenderWidgetClass(foregroundClassName))
        {
            return false;
        }

        if (facts.HasValuePattern || facts.HasTextPattern)
        {
            return false;
        }

        return !facts.QuerySucceeded ||
               string.IsNullOrEmpty(facts.ControlTypeProgrammaticName) ||
               string.Equals(facts.ControlTypeProgrammaticName, "ControlType.Pane", StringComparison.OrdinalIgnoreCase) ||
               string.Equals(facts.ControlTypeProgrammaticName, "ControlType.Window", StringComparison.OrdinalIgnoreCase);
    }

    internal static bool IsChromiumOrRenderWidgetClass(string? className) =>
        !string.IsNullOrEmpty(className) &&
        (Win32UiaPointerBackend.IsChromiumWindowClass(className) ||
         className.Contains("Chrome_RenderWidgetHostHWND", StringComparison.OrdinalIgnoreCase));

    private static void WarmupChromiumAccessibilityOnFocus(nint focusHwnd, nint foregroundHwnd)
    {
        try
        {
            Guid iid = IidIAccessible;
            if (focusHwnd != 0)
            {
                _ = NativeMethods.AccessibleObjectFromWindow(focusHwnd, NativeMethods.OBJID_CLIENT, ref iid, out _);
            }

            if (foregroundHwnd != 0 && foregroundHwnd != focusHwnd)
            {
                _ = NativeMethods.AccessibleObjectFromWindow(foregroundHwnd, NativeMethods.OBJID_CLIENT, ref iid, out _);
            }
        }
        catch
        {
        }
    }

    public static FocusElementFacts ExtractFactsFromAutomationElement(
        AutomationElement focused,
        bool hasCaret = false,
        bool isImeComposing = false,
        string? windowClassName = null)
    {
        var current = focused.Current;
        string? controlTypeName = current.ControlType?.ProgrammaticName;
        bool isPassword = current.IsPassword;
        string effectiveClass = !string.IsNullOrEmpty(windowClassName)
            ? windowClassName
            : (current.ClassName ?? string.Empty);

        bool hasValuePattern = false;
        bool? isValueReadOnly = null;
        if (focused.TryGetCurrentPattern(ValuePattern.Pattern, out object? valuePatternObj) &&
            valuePatternObj is ValuePattern valuePattern)
        {
            hasValuePattern = true;
            isValueReadOnly = valuePattern.Current.IsReadOnly;
        }

        bool hasTextPattern = false;
        bool? isTextReadOnly = null;
        if (focused.TryGetCurrentPattern(TextPattern.Pattern, out object? textPatternObj) &&
            textPatternObj is TextPattern textPattern)
        {
            hasTextPattern = true;
            try
            {
                object? roAttr = textPattern.DocumentRange?.GetAttributeValue(TextPattern.IsReadOnlyAttribute);
                if (roAttr is bool boolReadOnly)
                {
                    isTextReadOnly = boolReadOnly;
                }
            }
            catch
            {
                // WHY: An unsupported read-only attribute is distinct from an editable document.
            }
        }

        return new FocusElementFacts(
            ControlTypeProgrammaticName: controlTypeName,
            IsPassword: isPassword,
            IsValueReadOnly: isValueReadOnly,
            HasValuePattern: hasValuePattern,
            HasTextPattern: hasTextPattern,
            HasEditableCaret: hasCaret,
            IsImeComposing: isImeComposing,
            WindowClassName: effectiveClass,
            QuerySucceeded: true,
            IsTextReadOnly: isTextReadOnly);
    }

    private static FocusElementFacts ProbeUiaFocusedElement(bool hasCaret, bool isImeComposing, string className)
    {
        try
        {
            AutomationElement? focused = AutomationElement.FocusedElement;
            if (focused is null)
            {
                return new FocusElementFacts(
                    ControlTypeProgrammaticName: null,
                    IsPassword: false,
                    IsValueReadOnly: null,
                    HasValuePattern: false,
                    HasTextPattern: false,
                    HasEditableCaret: hasCaret,
                    IsImeComposing: isImeComposing,
                    WindowClassName: className,
                    QuerySucceeded: false);
            }

            return ExtractFactsFromAutomationElement(focused, hasCaret, isImeComposing, className);
        }
        catch
        {
            return new FocusElementFacts(
                ControlTypeProgrammaticName: null,
                IsPassword: false,
                IsValueReadOnly: null,
                HasValuePattern: false,
                HasTextPattern: false,
                HasEditableCaret: hasCaret,
                IsImeComposing: isImeComposing,
                WindowClassName: className,
                QuerySucceeded: false);
        }
    }

    internal static bool IsCandidatePopupVisiblyActive(bool isVisible, bool isCloaked, PixelRect bounds) =>
        isVisible && !isCloaked && bounds.Width > 4 && bounds.Height > 4;

    internal static bool DetectExternalImeCandidateWindowVisible()
    {
        foreach (string className in ExternalImeCandidateWindowClasses)
        {
            nint candidateHwnd = 0;
            while ((candidateHwnd = NativeMethods.FindWindowExW(0, candidateHwnd, className, null)) != 0)
            {
                if (!NativeMethods.IsWindowVisible(candidateHwnd))
                {
                    continue;
                }

                if (!NativeMethods.GetWindowRect(candidateHwnd, out var rc))
                {
                    continue;
                }

                bool isCloaked = NativeMethods.DwmGetWindowAttribute(
                                     candidateHwnd,
                                     NativeMethods.DWMWA_CLOAKED,
                                     out int cloakedVal,
                                     sizeof(int)) == 0 &&
                                 cloakedVal != 0;

                var rect = new PixelRect(rc.Left, rc.Top, rc.Width, rc.Height);
                if (IsCandidatePopupVisiblyActive(isVisible: true, isCloaked: isCloaked, bounds: rect))
                {
                    return true;
                }
            }
        }

        return false;
    }

    private static bool DetectImeComposing(nint focusHwnd, uint processId)
    {
        if (focusHwnd == 0)
        {
            return false;
        }

        if (processId == (uint)Environment.ProcessId)
        {
            nint hImc = NativeMethods.ImmGetContext(focusHwnd);
            if (hImc != 0)
            {
                try
                {
                    if (NativeMethods.ImmGetOpenStatus(hImc))
                    {
                        int compBytes = NativeMethods.ImmGetCompositionStringW(hImc, NativeMethods.GCS_COMPSTR, 0, 0);
                        if (compBytes > 0)
                        {
                            return true;
                        }
                    }
                }
                finally
                {
                    NativeMethods.ImmReleaseContext(focusHwnd, hImc);
                }
            }
        }

        return DetectExternalImeCandidateWindowVisible();
    }

    public void Dispose() => Stop();
}

public sealed class StubFocusStateTracker : IFocusStateTracker
{
    private FocusSnapshot _current = FocusSnapshot.Default;

    public FocusSnapshot Current => _current;

    public event Action<FocusSnapshot>? FocusChanged;
    public event Action<nint>? ForegroundWindowChanged;

    public void SimulateForegroundWindowChanged(nint hwnd) => ForegroundWindowChanged?.Invoke(hwnd);

    public void SetSnapshot(FocusSnapshot snapshot)
    {
        _current = snapshot;
        FocusChanged?.Invoke(snapshot);
    }

    public void Start() { }
    public void Stop() { }
    public void ForceRefresh() { }
    public void Dispose() { }
}
