using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using Glossa.Core;
using Xunit;

namespace Glossa.Capture.Tests;

public sealed class TriggerAndHookTests
{
    [Fact]
    public void PlainCharacterKey_IsBlockedInEditableInputsAndIme_AllowedOutside()
    {
        var keys = new TriggerKeys
        {
            Primary = LogicalKeyChord.PlainT,
            Anywhere = LogicalKeyChord.AltT,
            Image = LogicalKeyChord.F6,
        };

        var nonEditableFocus = new FocusSnapshot(
            IsEditableInput: false,
            IsImeComposing: false,
            IsElevatedTarget: false,
            ForegroundHwnd: 0x1001);

        var outsideDecision = TriggerDecision.Decide(LogicalKeyChord.PlainT, keys, nonEditableFocus);
        Assert.True(outsideDecision.IsFire);
        Assert.Equal(TriggerActionKind.Translate, outsideDecision.ActionKind);

        var editableFocus = nonEditableFocus with { IsEditableInput = true };
        Assert.True(TriggerDecision.Decide(LogicalKeyChord.PlainT, keys, editableFocus).IsPass);

        var imeFocus = nonEditableFocus with { IsImeComposing = true };
        Assert.True(TriggerDecision.Decide(LogicalKeyChord.PlainT, keys, imeFocus).IsPass);

        bool queriedFocus = false;
        var altDecision = TriggerDecision.Decide(
            LogicalKeyChord.AltT,
            TriggerBindingSet.From(keys),
            () =>
            {
                queriedFocus = true;
                return editableFocus;
            });
        Assert.True(altDecision.IsFire);
        Assert.Equal(TriggerActionKind.Translate, altDecision.ActionKind);
        Assert.False(queriedFocus);
    }

    [Fact]
    public void FunctionKeysAndChords_WorkEverywhere_AndReopenPassesThroughWhenNoScreenshotRetained()
    {
        var keys = TriggerKeys.Default;
        var editableImeFocus = new FocusSnapshot(
            IsEditableInput: true,
            IsImeComposing: true,
            IsElevatedTarget: false,
            ForegroundHwnd: 0x2002);

        bool queriedFocus = false;
        TriggerDecisionResult Evaluate(LogicalKeyChord chord, bool canReopen = true, bool autoRepeat = false, bool repeatSwallowed = false) =>
            TriggerDecision.Decide(
                chord,
                TriggerBindingSet.From(keys),
                () =>
                {
                    queriedFocus = true;
                    return editableImeFocus;
                },
                canReopenLastCapture: canReopen,
                isAutoRepeat: autoRepeat,
                repeatOfSwallowed: repeatSwallowed);

        Assert.Equal(TriggerActionKind.Translate, Evaluate(LogicalKeyChord.F4).ActionKind);
        Assert.Equal(TriggerActionKind.EnterText, Evaluate(LogicalKeyChord.ShiftF4).ActionKind);
        Assert.Equal(TriggerActionKind.TranslateImage, Evaluate(LogicalKeyChord.F6).ActionKind);
        Assert.Equal(TriggerActionKind.SelectImageText, Evaluate(LogicalKeyChord.ShiftF6).ActionKind);

        Assert.Equal(TriggerActionKind.ReopenLastCapture, Evaluate(LogicalKeyChord.F7, canReopen: true).ActionKind);

        Assert.True(Evaluate(LogicalKeyChord.F7, canReopen: false).IsPass);

        Assert.True(Evaluate(LogicalKeyChord.F4, autoRepeat: true, repeatSwallowed: true).IsSwallow);
        Assert.True(Evaluate(LogicalKeyChord.F4, autoRepeat: true, repeatSwallowed: false).IsPass);

        Assert.True(Evaluate(new LogicalKeyChord("F4", Shift: true, Ctrl: true)).IsPass);

        Assert.False(queriedFocus);
    }

    [Fact]
    public void KeyboardHookMonitor_UnhooksCompletelyWhenAllShortcutsCleared()
    {
        var focusTracker = new StubFocusStateTracker();
        using var monitor = new KeyboardHookMonitor(focusTracker);
        Assert.False(monitor.IsHookInstalled);

        var cleared = TriggerKeys.Default.ClearAll();
        Assert.True(cleared.IsEmpty);

        var fired = new List<TriggerAction>();
        monitor.Start(cleared, action => fired.Add(action));
        Assert.False(monitor.IsHookInstalled);

        monitor.UpdateBindings(TriggerKeys.Default);
        Assert.True(monitor.IsHookInstalled);

        monitor.UpdateBindings(TriggerKeys.Unassigned);
        Assert.False(monitor.IsHookInstalled);
    }

    [Fact]
    public void KeyboardHookMonitor_AllowsRemoteDesktopInjectedChords_TracksBatchedShiftF4_AndIgnoresSelfInjectedExtraInfo()
    {
        Assert.Equal((nuint)0x474C4F53, Win32KeyboardInputSender.SelfInjectedExtraInfo);
        var selfInput = Win32KeyboardInputSender.CreateTaggedKeyInput(0x43 /* C */, keyUp: false);
        Assert.Equal(Win32KeyboardInputSender.SelfInjectedExtraInfo, selfInput.U.ki.dwExtraInfo);

        var focusTracker = new StubFocusStateTracker();
        var fired = new List<TriggerAction>();
        using var syncDone = new CountdownEvent(2);

        // WHY: Dispatch synchronously to observe each synthetic key event in order.
        using var monitor = new KeyboardHookMonitor(
            focusTracker,
            physicalToLogicalPoint: pt => new ScreenPoint(pt.X, pt.Y),
            dispatchContext: new ImmediateSynchronizationContext());

        var bindings = new TriggerBindingSet(
            Primary: new LogicalKeyChord("C"),
            Anywhere: LogicalKeyChord.F4,
            Input: LogicalKeyChord.ShiftF4);
        monitor.Start(TriggerBindingSet.Empty, action =>
        {
            fired.Add(action);
            syncDone.Signal();
        });
        typeof(KeyboardHookMonitor)
            .GetField("_bindings", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)!
            .SetValue(monitor, bindings);

        const uint VkF4 = 0x73;
        const uint VkC = 0x43;

        var selfKb = new NativeMethods.KBDLLHOOKSTRUCT
        {
            vkCode = VkC,
            flags = NativeMethods.LLKHF_INJECTED,
            dwExtraInfo = Win32KeyboardInputSender.SelfInjectedExtraInfo,
        };
        Assert.False(monitor.ProcessHookStruct(in selfKb, NativeMethods.WM_KEYDOWN, queryHardwareAsyncKeyState: false));
        Assert.Empty(fired);

        var lShiftDown = new NativeMethods.KBDLLHOOKSTRUCT
        {
            vkCode = NativeMethods.VK_LSHIFT,
            flags = NativeMethods.LLKHF_INJECTED,
            dwExtraInfo = 0,
        };
        var f4Down = new NativeMethods.KBDLLHOOKSTRUCT
        {
            vkCode = VkF4,
            flags = NativeMethods.LLKHF_INJECTED,
            dwExtraInfo = 0,
        };
        var f4Up = new NativeMethods.KBDLLHOOKSTRUCT
        {
            vkCode = VkF4,
            flags = NativeMethods.LLKHF_INJECTED | NativeMethods.LLKHF_UP,
            dwExtraInfo = 0,
        };
        var lShiftUp = new NativeMethods.KBDLLHOOKSTRUCT
        {
            vkCode = NativeMethods.VK_LSHIFT,
            flags = NativeMethods.LLKHF_INJECTED | NativeMethods.LLKHF_UP,
            dwExtraInfo = 0,
        };

        Assert.False(monitor.ProcessHookStruct(in lShiftDown, NativeMethods.WM_KEYDOWN, queryHardwareAsyncKeyState: false));
        Assert.True(monitor.ProcessHookStruct(in f4Down, NativeMethods.WM_KEYDOWN, queryHardwareAsyncKeyState: false, cursorOverride: new PhysicalPoint(320, 240)));
        Assert.True(monitor.ProcessHookStruct(in f4Up, NativeMethods.WM_KEYUP, queryHardwareAsyncKeyState: false));
        Assert.False(monitor.ProcessHookStruct(in lShiftUp, NativeMethods.WM_KEYUP, queryHardwareAsyncKeyState: false));

        Assert.Single(fired);
        Assert.Equal(TriggerActionKind.EnterText, fired[0].Kind);

        Assert.True(monitor.ProcessHookStruct(in f4Down, NativeMethods.WM_KEYDOWN, queryHardwareAsyncKeyState: false, cursorOverride: new PhysicalPoint(400, 300)));
        Assert.True(monitor.ProcessHookStruct(in f4Up, NativeMethods.WM_KEYUP, queryHardwareAsyncKeyState: false));

        Assert.Equal(2, fired.Count);
        Assert.Equal(TriggerActionKind.Translate, fired[1].Kind);
    }

    private sealed class ImmediateSynchronizationContext : SynchronizationContext
    {
        public override void Post(SendOrPostCallback d, object? state) => d(state);
    }

    [Fact]
    public void KeyboardHookMonitor_UnpinnedEscapeDismissesWithoutStealingEscapeFromSourceApp()
    {
        var focusTracker = new StubFocusStateTracker();
        var fired = new List<TriggerAction>();
        int unpinnedEscapeNotifications = 0;
        using var escapeObservedEvent = new ManualResetEventSlim(false);

        using var monitor = new KeyboardHookMonitor(
            focusTracker,
            physicalToLogicalPoint: pt => new ScreenPoint(pt.X / 1.5, pt.Y / 1.5));

        monitor.UnpinnedLookupEscapeObserved += () =>
        {
            Interlocked.Increment(ref unpinnedEscapeNotifications);
            escapeObservedEvent.Set();
        };

        monitor.Start(TriggerBindingSet.Empty, fired.Add);

        bool swallowedIdle = monitor.ProcessSyntheticKeyEvent(NativeMethods.VK_ESCAPE, isKeyUp: false, false, false, false, false);
        Assert.False(swallowedIdle);
        _ = monitor.ProcessSyntheticKeyEvent(NativeMethods.VK_ESCAPE, isKeyUp: true, false, false, false, false);
        Assert.Equal(0, Volatile.Read(ref unpinnedEscapeNotifications));

        monitor.IsUnpinnedLookupOpen = true;
        bool swallowedWhileLookup = monitor.ProcessSyntheticKeyEvent(NativeMethods.VK_ESCAPE, isKeyUp: false, false, false, false, false);
        Assert.False(swallowedWhileLookup);
        _ = monitor.ProcessSyntheticKeyEvent(NativeMethods.VK_ESCAPE, isKeyUp: true, false, false, false, false);
        Assert.True(escapeObservedEvent.Wait(TimeSpan.FromSeconds(1)));
        Assert.Equal(1, Volatile.Read(ref unpinnedEscapeNotifications));

        bool captureCanceled = false;
        monitor.TryCancelActiveCapture = () =>
        {
            captureCanceled = true;
            return true;
        };

        bool swallowedTaskMgr = monitor.ProcessSyntheticKeyEvent(
            NativeMethods.VK_ESCAPE,
            isKeyUp: false,
            shift: true,
            ctrl: true,
            alt: false,
            win: false);
        Assert.False(swallowedTaskMgr);
        Assert.False(captureCanceled);
        _ = monitor.ProcessSyntheticKeyEvent(
            NativeMethods.VK_ESCAPE,
            isKeyUp: true,
            shift: true,
            ctrl: true,
            alt: false,
            win: false);

        bool swallowedCaptureEsc = monitor.ProcessSyntheticKeyEvent(
            NativeMethods.VK_ESCAPE,
            isKeyUp: false,
            shift: false,
            ctrl: false,
            alt: false,
            win: false);
        Assert.True(swallowedCaptureEsc);
        Assert.True(captureCanceled);
    }

    [Fact]
    public void FocusClassifier_DistinguishesEditableInputsFromReadOnlyWebDocumentsAndButtons()
    {
        Assert.True(FocusClassifier.IsEditableInput(new FocusElementFacts(
            ControlTypeProgrammaticName: "ControlType.Edit",
            IsPassword: false,
            IsValueReadOnly: false,
            HasValuePattern: true,
            HasTextPattern: true,
            HasEditableCaret: true,
            IsImeComposing: false,
            WindowClassName: "Edit")));

        Assert.False(FocusClassifier.IsEditableInput(new FocusElementFacts(
            ControlTypeProgrammaticName: "ControlType.Edit",
            IsPassword: false,
            IsValueReadOnly: true,
            HasValuePattern: true,
            HasTextPattern: true,
            HasEditableCaret: false,
            IsImeComposing: false,
            WindowClassName: "Edit")));

        Assert.False(FocusClassifier.IsEditableInput(new FocusElementFacts(
            ControlTypeProgrammaticName: "ControlType.Document",
            IsPassword: false,
            IsValueReadOnly: null,
            HasValuePattern: false,
            HasTextPattern: true,
            HasEditableCaret: false,
            IsImeComposing: false,
            WindowClassName: "Chrome_WidgetWin_1")));

        Assert.True(FocusClassifier.IsEditableInput(new FocusElementFacts(
            ControlTypeProgrammaticName: "ControlType.Document",
            IsPassword: false,
            IsValueReadOnly: null,
            HasValuePattern: false,
            HasTextPattern: true,
            HasEditableCaret: true,
            IsImeComposing: false,
            WindowClassName: "Chrome_WidgetWin_1")));

        Assert.True(FocusClassifier.IsEditableInput(new FocusElementFacts(
            ControlTypeProgrammaticName: "ControlType.Custom",
            IsPassword: true,
            IsValueReadOnly: null,
            HasValuePattern: false,
            HasTextPattern: false,
            HasEditableCaret: false,
            IsImeComposing: false,
            WindowClassName: "CustomPwd")));

        Assert.False(FocusClassifier.IsEditableInput(new FocusElementFacts(
            ControlTypeProgrammaticName: "ControlType.Button",
            IsPassword: false,
            IsValueReadOnly: false,
            HasValuePattern: true,
            HasTextPattern: false,
            HasEditableCaret: false,
            IsImeComposing: false,
            WindowClassName: "Button")));

        var contentEditableFacts = new FocusElementFacts(
            ControlTypeProgrammaticName: "ControlType.Document",
            IsPassword: false,
            IsValueReadOnly: null,
            HasValuePattern: false,
            HasTextPattern: true,
            HasEditableCaret: false,
            IsImeComposing: false,
            WindowClassName: "Chrome_RenderWidgetHostHWND",
            QuerySucceeded: true,
            IsTextReadOnly: false);
        Assert.True(FocusClassifier.IsEditableInput(contentEditableFacts));

        var readOnlyArticleFacts = contentEditableFacts with { IsTextReadOnly = true, HasEditableCaret = true };
        Assert.False(FocusClassifier.IsEditableInput(readOnlyArticleFacts));

        var coldChromePane = new FocusElementFacts(
            ControlTypeProgrammaticName: "ControlType.Pane",
            IsPassword: false,
            IsValueReadOnly: null,
            HasValuePattern: false,
            HasTextPattern: false,
            HasEditableCaret: false,
            IsImeComposing: false,
            WindowClassName: "Chrome_RenderWidgetHostHWND");
        Assert.True(FocusStateTracker.NeedsColdChromiumFocusWarmup(coldChromePane, "Chrome_RenderWidgetHostHWND", "Chrome_WidgetWin_1"));
        Assert.False(FocusStateTracker.NeedsColdChromiumFocusWarmup(contentEditableFacts, "Chrome_RenderWidgetHostHWND", "Chrome_WidgetWin_1"));
        Assert.False(FocusStateTracker.NeedsColdChromiumFocusWarmup(coldChromePane, "SysListView32", "CabinetWClass"));

        Assert.True(FocusStateTracker.IsCandidatePopupVisiblyActive(isVisible: true, isCloaked: false, new PixelRect(400, 500, 280, 48)));
        Assert.False(FocusStateTracker.IsCandidatePopupVisiblyActive(isVisible: true, isCloaked: true, new PixelRect(400, 500, 280, 48)));
        Assert.False(FocusStateTracker.IsCandidatePopupVisiblyActive(isVisible: false, isCloaked: false, new PixelRect(400, 500, 280, 48)));
        Assert.False(FocusStateTracker.IsCandidatePopupVisiblyActive(isVisible: true, isCloaked: false, new PixelRect(0, 0, 0, 0)));
    }

    [Fact]
    public void LiveWpfRichTextBox_ExposesTextPatternIsReadOnly_BlockingPlainTWithoutWin32Caret()
    {
        Exception? threadError = null;
        FocusElementFacts editableRtbFacts = default;
        FocusElementFacts readOnlyRtbFacts = default;

        var staThread = new Thread(() =>
        {
            var dispatcher = System.Windows.Threading.Dispatcher.CurrentDispatcher;
            try
            {
                var rtb = new RichTextBox { IsReadOnly = false };
                var window = new System.Windows.Window
                {
                    Width = 300,
                    Height = 200,
                    ShowActivated = false,
                    ShowInTaskbar = false,
                    WindowStyle = System.Windows.WindowStyle.None,
                    AllowsTransparency = true,
                    Opacity = 0.0,
                    Left = -32000,
                    Top = -32000,
                    Content = rtb,
                };

                window.Show();
                window.UpdateLayout();
                nint hwnd = new System.Windows.Interop.WindowInteropHelper(window).Handle;
                var frame = new System.Windows.Threading.DispatcherFrame();

                _ = Task.Run(() =>
                {
                    try
                    {
                        AutomationElement rootEl = AutomationElement.FromHandle(hwnd);
                        AutomationElement? rtbEl = rootEl.FindFirst(
                            TreeScope.Descendants,
                            new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Document));
                        Assert.NotNull(rtbEl);

                        editableRtbFacts = FocusStateTracker.ExtractFactsFromAutomationElement(rtbEl!, hasCaret: false);

                        dispatcher.Invoke(() =>
                        {
                            rtb.IsReadOnly = true;
                            window.UpdateLayout();
                        });

                        readOnlyRtbFacts = FocusStateTracker.ExtractFactsFromAutomationElement(rtbEl!, hasCaret: false);
                    }
                    catch (Exception ex)
                    {
                        threadError = ex;
                    }
                    finally
                    {
                        frame.Continue = false;
                    }
                });

                System.Windows.Threading.Dispatcher.PushFrame(frame);
                window.Close();
            }
            catch (Exception ex)
            {
                threadError = ex;
            }
            finally
            {
                dispatcher.InvokeShutdown();
            }
        });

        staThread.SetApartmentState(ApartmentState.STA);
        staThread.Start();
        Assert.True(staThread.Join(TimeSpan.FromSeconds(10)), "STA RichTextBox UIA test timed out.");

        if (threadError is not null)
        {
            throw new InvalidOperationException("STA RichTextBox UIA probe failed.", threadError);
        }

        Assert.True(editableRtbFacts.HasTextPattern);
        Assert.Equal(false, editableRtbFacts.IsTextReadOnly);
        Assert.True(FocusClassifier.IsEditableInput(editableRtbFacts));

        var keys = new TriggerKeys { Primary = LogicalKeyChord.PlainT };
        var rtbSnapshot = new FocusSnapshot(
            IsEditableInput: FocusClassifier.IsEditableInput(editableRtbFacts),
            IsImeComposing: false,
            IsElevatedTarget: false,
            ForegroundHwnd: 0x1234);
        Assert.True(TriggerDecision.Decide(LogicalKeyChord.PlainT, keys, rtbSnapshot).IsPass);

        Assert.Equal(true, readOnlyRtbFacts.IsTextReadOnly);
        Assert.False(FocusClassifier.IsEditableInput(readOnlyRtbFacts));
    }

    [Fact]
    public void UipiInspector_DetectsIntegrityLevelsAndElevationBoundaries()
    {
        Assert.Equal(IntegrityLevel.Low, UipiInspector.ParseIntegrityRid(0x1000));
        Assert.Equal(IntegrityLevel.Medium, UipiInspector.ParseIntegrityRid(0x2000));
        Assert.Equal(IntegrityLevel.MediumPlus, UipiInspector.ParseIntegrityRid(0x2100));
        Assert.Equal(IntegrityLevel.High, UipiInspector.ParseIntegrityRid(0x3000));
        Assert.Equal(IntegrityLevel.System, UipiInspector.ParseIntegrityRid(0x4000));

        Assert.True(UipiInspector.ShouldBlockForStates(
            targetLevel: IntegrityLevel.High,
            currentProcessLevel: IntegrityLevel.Medium,
            currentProcessHasUiAccess: false));

        Assert.False(UipiInspector.ShouldBlockForStates(
            targetLevel: IntegrityLevel.High,
            currentProcessLevel: IntegrityLevel.Medium,
            currentProcessHasUiAccess: true));
        Assert.False(UipiInspector.ShouldBlockForStates(
            targetLevel: IntegrityLevel.High,
            currentProcessLevel: IntegrityLevel.High,
            currentProcessHasUiAccess: false));

        Assert.False(UipiInspector.ShouldBlockForStates(
            targetLevel: IntegrityLevel.Medium,
            currentProcessLevel: IntegrityLevel.Medium,
            currentProcessHasUiAccess: false));

        var currentLevel = UipiInspector.GetCurrentProcessIntegrityLevel();
        Assert.NotEqual(IntegrityLevel.Unknown, currentLevel);
        Assert.False(UipiInspector.IsBlockedByUipi(0));

        Assert.Contains("Administrator", UipiInspector.GetActionableNotice(isChinese: false));
        Assert.Contains("管理员", UipiInspector.GetActionableNotice(isChinese: true));
    }

    [Fact]
    public void KeyboardHookMonitor_NotifiesSelectionFloatDismissOnKeyWithoutSwallowing()
    {
        var dismissed = 0;
        using var hook = new KeyboardHookMonitor(new StubFocusStateTracker());
        hook.IsSelectionFloatOpen = true;
        hook.SelectionFloatDismissKeyObserved += () => Interlocked.Increment(ref dismissed);

        var swallowed = hook.ProcessSyntheticKeyEvent(0x43, isKeyUp: false, shift: false, ctrl: true, alt: false, win: false);
        Assert.False(swallowed);
        Assert.True(SpinWait.SpinUntil(() => Volatile.Read(ref dismissed) > 0, TimeSpan.FromSeconds(1)));
        Assert.Equal(1, Volatile.Read(ref dismissed));
    }

    [Fact]
    public void KeyboardHookMonitor_PrunesStaleModifiersAndMissedKeyUpsAgainstLiveHardwareState()
    {
        var focusTracker = new StubFocusStateTracker();
        var hardwareDown = new HashSet<int>();
        long nowTick = 10_000;
        var fired = new List<TriggerAction>();

        using var monitor = new KeyboardHookMonitor(
            focusTracker,
            physicalToLogicalPoint: pt => new ScreenPoint(pt.X, pt.Y),
            dispatchContext: new ImmediateSynchronizationContext(),
            hotKeyRegistrar: new FakeHotKeyRegistrar(acceptAll: false),
            isKeyCurrentlyDown: vk => hardwareDown.Contains(vk),
            tickProvider: () => nowTick,
            subscribeSystemEvents: false,
            allowLowLevelHook: false);

        monitor.Start(TriggerKeys.Default, fired.Add);

        const uint VkF4 = 0x73;
        var winDown = new NativeMethods.KBDLLHOOKSTRUCT { vkCode = NativeMethods.VK_LWIN };
        var ctrlDown = new NativeMethods.KBDLLHOOKSTRUCT { vkCode = NativeMethods.VK_LCONTROL };
        var genericCtrlDown = new NativeMethods.KBDLLHOOKSTRUCT { vkCode = NativeMethods.VK_CONTROL, flags = NativeMethods.LLKHF_INJECTED };
        var altDown = new NativeMethods.KBDLLHOOKSTRUCT { vkCode = NativeMethods.VK_LMENU };
        var shiftDown = new NativeMethods.KBDLLHOOKSTRUCT { vkCode = NativeMethods.VK_LSHIFT };
        var f4Down = new NativeMethods.KBDLLHOOKSTRUCT { vkCode = VkF4 };
        var f4Up = new NativeMethods.KBDLLHOOKSTRUCT { vkCode = VkF4, flags = NativeMethods.LLKHF_UP };

        Assert.False(monitor.ProcessHookStruct(in winDown, NativeMethods.WM_KEYDOWN, queryHardwareAsyncKeyState: true));
        Assert.False(monitor.ProcessHookStruct(in ctrlDown, NativeMethods.WM_KEYDOWN, queryHardwareAsyncKeyState: true));
        Assert.False(monitor.ProcessHookStruct(in genericCtrlDown, NativeMethods.WM_KEYDOWN, queryHardwareAsyncKeyState: true));
        Assert.False(monitor.ProcessHookStruct(in altDown, NativeMethods.WM_KEYDOWN, queryHardwareAsyncKeyState: true));
        Assert.False(monitor.ProcessHookStruct(in shiftDown, NativeMethods.WM_KEYDOWN, queryHardwareAsyncKeyState: true));

        nowTick += 500;
        Assert.True(monitor.ProcessHookStruct(in f4Down, NativeMethods.WM_KEYDOWN, queryHardwareAsyncKeyState: true, cursorOverride: new PhysicalPoint(100, 200)));
        Assert.Single(fired);
        Assert.Equal(TriggerActionKind.Translate, fired[0].Kind);

        nowTick += 300;
        Assert.True(monitor.ProcessHookStruct(in f4Down, NativeMethods.WM_KEYDOWN, queryHardwareAsyncKeyState: true, cursorOverride: new PhysicalPoint(100, 200)));
        Assert.Single(fired);

        nowTick += 2_000;
        Assert.True(monitor.ProcessHookStruct(in f4Down, NativeMethods.WM_KEYDOWN, queryHardwareAsyncKeyState: true, cursorOverride: new PhysicalPoint(120, 220)));
        Assert.True(monitor.ProcessHookStruct(in f4Up, NativeMethods.WM_KEYUP, queryHardwareAsyncKeyState: true));
        Assert.Equal(2, fired.Count);
        Assert.Equal(TriggerActionKind.Translate, fired[1].Kind);

        hardwareDown.Add(NativeMethods.VK_LSHIFT);
        nowTick += 100;
        Assert.True(monitor.ProcessHookStruct(in f4Down, NativeMethods.WM_KEYDOWN, queryHardwareAsyncKeyState: true, cursorOverride: new PhysicalPoint(130, 230)));
        Assert.True(monitor.ProcessHookStruct(in f4Up, NativeMethods.WM_KEYUP, queryHardwareAsyncKeyState: true));
        hardwareDown.Clear();
        Assert.Equal(3, fired.Count);
        Assert.Equal(TriggerActionKind.EnterText, fired[2].Kind);

        var injShiftDown = new NativeMethods.KBDLLHOOKSTRUCT { vkCode = NativeMethods.VK_LSHIFT, flags = NativeMethods.LLKHF_INJECTED };
        var injF4Down = new NativeMethods.KBDLLHOOKSTRUCT { vkCode = VkF4, flags = NativeMethods.LLKHF_INJECTED };
        var injF4Up = new NativeMethods.KBDLLHOOKSTRUCT { vkCode = VkF4, flags = NativeMethods.LLKHF_INJECTED | NativeMethods.LLKHF_UP };
        nowTick += 100;
        Assert.False(monitor.ProcessHookStruct(in injShiftDown, NativeMethods.WM_KEYDOWN, queryHardwareAsyncKeyState: true));
        nowTick += 10;
        Assert.True(monitor.ProcessHookStruct(in injF4Down, NativeMethods.WM_KEYDOWN, queryHardwareAsyncKeyState: true, cursorOverride: new PhysicalPoint(140, 240)));
        Assert.True(monitor.ProcessHookStruct(in injF4Up, NativeMethods.WM_KEYUP, queryHardwareAsyncKeyState: true));
        Assert.Equal(4, fired.Count);
        Assert.Equal(TriggerActionKind.EnterText, fired[3].Kind);

        nowTick += KeyboardHookMonitor.InjectedBatchGraceMs + 50;
        Assert.True(monitor.ProcessHookStruct(in injF4Down, NativeMethods.WM_KEYDOWN, queryHardwareAsyncKeyState: true, cursorOverride: new PhysicalPoint(150, 250)));
        Assert.True(monitor.ProcessHookStruct(in injF4Up, NativeMethods.WM_KEYUP, queryHardwareAsyncKeyState: true));
        Assert.Equal(5, fired.Count);
        Assert.Equal(TriggerActionKind.Translate, fired[4].Kind);
    }

    [Fact]
    public void KeyboardHookMonitor_LeavesAltF4ToTheForegroundWindow()
    {
        var fired = new List<TriggerAction>();
        using var monitor = new KeyboardHookMonitor(
            new StubFocusStateTracker(),
            physicalToLogicalPoint: pt => new ScreenPoint(pt.X, pt.Y),
            dispatchContext: new ImmediateSynchronizationContext(),
            hotKeyRegistrar: new FakeHotKeyRegistrar(acceptAll: false),
            isKeyCurrentlyDown: _ => false,
            subscribeSystemEvents: false,
            allowLowLevelHook: false);
        monitor.Start(TriggerKeys.Default, fired.Add);

        var altF4Down = new NativeMethods.KBDLLHOOKSTRUCT { vkCode = 0x73, flags = NativeMethods.LLKHF_ALTDOWN };
        var altF4Up = new NativeMethods.KBDLLHOOKSTRUCT { vkCode = 0x73, flags = NativeMethods.LLKHF_ALTDOWN | NativeMethods.LLKHF_UP };
        Assert.False(monitor.ProcessHookStruct(in altF4Down, NativeMethods.WM_SYSKEYDOWN));
        Assert.False(monitor.ProcessHookStruct(in altF4Up, NativeMethods.WM_SYSKEYUP));
        Assert.Empty(fired);
        Assert.Equal(NativeMethods.MOD_NOREPEAT, VirtualKeyMapper.ToHotKeyModifiers(LogicalKeyChord.F4));

        var f4Down = new NativeMethods.KBDLLHOOKSTRUCT { vkCode = 0x73 };
        Assert.True(monitor.ProcessHookStruct(in f4Down, NativeMethods.WM_KEYDOWN, cursorOverride: new PhysicalPoint(10, 20)));
        Assert.Equal(TriggerActionKind.Translate, Assert.Single(fired).Kind);
    }

    [Fact]
    public void KeyboardHookMonitor_UsesKernelHotKeysWithDynamicReopenSuspendReinstallAndConflictFallback()
    {
        var focusTracker = new StubFocusStateTracker();
        focusTracker.SetSnapshot(new FocusSnapshot(
            IsEditableInput: false,
            IsImeComposing: false,
            IsElevatedTarget: true,
            ForegroundHwnd: 0x9999));

        var registrar = new FakeHotKeyRegistrar(acceptAll: true);
        var hookBackend = new FakeLowLevelHookBackend();
        var fired = new List<TriggerAction>();

        using var monitor = new KeyboardHookMonitor(
            focusTracker,
            physicalToLogicalPoint: pt => new ScreenPoint(pt.X / 2.0, pt.Y / 2.0),
            dispatchContext: new ImmediateSynchronizationContext(),
            hotKeyRegistrar: registrar,
            hookBackend: hookBackend,
            subscribeSystemEvents: false,
            allowLowLevelHook: true);

        monitor.Start(TriggerKeys.Default, fired.Add);
        Assert.True(monitor.IsHookInstalled);
        Assert.Equal(5, monitor.RegisteredHotKeyCount);
        Assert.False(monitor.IsLowLevelHookInstalled);

        Assert.True(monitor.HandleHotKeyMessage(3, cursorOverride: new PhysicalPoint(200, 100)));
        Assert.Single(fired);
        Assert.Equal(TriggerActionKind.Translate, fired[0].Kind);
        Assert.True(fired[0].IsTargetElevated);
        Assert.Equal(new ScreenPoint(100, 50), fired[0].LogicalCursor);

        Assert.True(monitor.HandleHotKeyMessage(7, cursorOverride: new PhysicalPoint(120, 80)));
        Assert.Equal(2, fired.Count);
        Assert.Equal(TriggerActionKind.ReplaceText, fired[1].Kind);

        monitor.CanReopenLastCapture = true;
        Assert.Equal(6, monitor.RegisteredHotKeyCount);

        registrar.FailUnregisterIds.Add(5);
        monitor.CanReopenLastCapture = false;
        Assert.Equal(5, monitor.RegisteredHotKeyCount);
        Assert.Equal(6, registrar.ActiveCount);
        Assert.False(monitor.HandleHotKeyMessage(5, cursorOverride: new PhysicalPoint(10, 10)));
        Assert.Equal(2, fired.Count);

        registrar.FailUnregisterIds.Clear();
        focusTracker.SimulateForegroundWindowChanged(0x2001);
        Assert.True(SpinWait.SpinUntil(() => registrar.ActiveCount == 5, TimeSpan.FromSeconds(2)));

        monitor.IsUnpinnedLookupOpen = true;
        Assert.True(monitor.IsLowLevelHookInstalled);
        Assert.False(monitor.ProcessSyntheticKeyEvent(0x73 /* F4 */, isKeyUp: false, shift: false, ctrl: false, alt: false, win: false));
        Assert.Equal(2, fired.Count);
        monitor.IsUnpinnedLookupOpen = false;
        Assert.False(monitor.IsLowLevelHookInstalled);

        monitor.IsSuspended = true;
        Assert.Equal(0, monitor.RegisteredHotKeyCount);
        Assert.False(monitor.IsHookInstalled);
        monitor.IsSuspended = false;
        Assert.Equal(5, monitor.RegisteredHotKeyCount);
        Assert.True(monitor.IsHookInstalled);

        int beforeReinstall = monitor.ReinstallCount;
        monitor.RequestReinstall(wait: true);
        Assert.Equal(beforeReinstall + 1, monitor.ReinstallCount);
        Assert.Equal(5, monitor.RegisteredHotKeyCount);

        registrar.RejectVirtualKeys.Add(0x73 /* F4 */);
        monitor.RequestReinstall(wait: true);
        Assert.Equal(3, monitor.RegisteredHotKeyCount);
        Assert.True(monitor.IsLowLevelHookInstalled);
        Assert.True(monitor.ProcessSyntheticKeyEvent(0x73 /* F4 */, isKeyUp: false, shift: false, ctrl: false, alt: false, win: false, cursorOverride: new PhysicalPoint(50, 60)));
        Assert.True(monitor.ProcessSyntheticKeyEvent(0x73 /* F4 */, isKeyUp: true, shift: false, ctrl: false, alt: false, win: false));
        Assert.Equal(3, fired.Count);
        Assert.Equal(TriggerActionKind.Translate, fired[2].Kind);
    }

    [Fact]
    public void KeyboardHookMonitor_ForegroundWatchdogReinstallsStaleAndFailedLowLevelHook()
    {
        var focusTracker = new StubFocusStateTracker();
        long nowTick = 100_000;
        var registrar = new FakeHotKeyRegistrar(acceptAll: false);
        var hookBackend = new FakeLowLevelHookBackend();

        using var monitor = new KeyboardHookMonitor(
            focusTracker,
            physicalToLogicalPoint: pt => new ScreenPoint(pt.X, pt.Y),
            dispatchContext: new ImmediateSynchronizationContext(),
            hotKeyRegistrar: registrar,
            hookBackend: hookBackend,
            isKeyCurrentlyDown: _ => false,
            tickProvider: () => nowTick,
            subscribeSystemEvents: false,
            allowLowLevelHook: true);

        monitor.Start(TriggerKeys.Default, _ => { });
        Assert.True(monitor.IsLowLevelHookInstalled);
        Assert.Equal(0, monitor.ReinstallCount);

        nowTick += 5_000;
        focusTracker.SimulateForegroundWindowChanged(0x1001);
        Assert.True(SpinWait.SpinUntil(() => monitor.ForegroundMessagesProcessed >= 1, TimeSpan.FromSeconds(2)));
        Assert.Equal(0, monitor.ReinstallCount);

        hookBackend.FailNextInstall = true;
        nowTick += KeyboardHookMonitor.ForegroundWatchdogThresholdMs + 1_000;
        focusTracker.SimulateForegroundWindowChanged(0x1002);
        Assert.True(SpinWait.SpinUntil(() => monitor.ForegroundMessagesProcessed >= 2, TimeSpan.FromSeconds(2)));
        Assert.Equal(1, monitor.ReinstallCount);
        Assert.False(monitor.IsLowLevelHookInstalled);
        Assert.True(hookBackend.ActiveTimerCount > 0);

        hookBackend.FailNextInstall = false;
        nowTick += KeyboardHookMonitor.FailedInstallRetryCooldownMs + 500;
        focusTracker.SimulateForegroundWindowChanged(0x1003);
        Assert.True(SpinWait.SpinUntil(() => monitor.IsLowLevelHookInstalled, TimeSpan.FromSeconds(2)));
    }

    [Fact]
    public void KeyboardHookMonitor_DispatchesConsecutiveTriggersInStrictFifoOrder()
    {
        var focusTracker = new StubFocusStateTracker();
        var registrar = new FakeHotKeyRegistrar(acceptAll: true);
        var hookBackend = new FakeLowLevelHookBackend();
        using var firstConversionEntered = new ManualResetEventSlim(false);
        using var releaseFirstConversion = new ManualResetEventSlim(false);
        var receivedX = new List<int>();
        using var bothDelivered = new CountdownEvent(2);

        using var monitor = new KeyboardHookMonitor(
            focusTracker,
            physicalToLogicalPoint: pt =>
            {
                if (pt.X == 111)
                {
                    firstConversionEntered.Set();
                    releaseFirstConversion.Wait(TimeSpan.FromSeconds(2));
                }

                return new ScreenPoint(pt.X, pt.Y);
            },
            dispatchContext: null,
            hotKeyRegistrar: registrar,
            hookBackend: hookBackend,
            subscribeSystemEvents: false,
            allowLowLevelHook: false);

        monitor.Start(TriggerKeys.Default, action =>
        {
            lock (receivedX)
            {
                receivedX.Add(action.PhysicalCursor.X);
            }
            bothDelivered.Signal();
        });

        Assert.True(monitor.HandleHotKeyMessage(3, cursorOverride: new PhysicalPoint(111, 10)));
        Assert.True(firstConversionEntered.Wait(TimeSpan.FromSeconds(2)));
        Assert.True(monitor.HandleHotKeyMessage(3, cursorOverride: new PhysicalPoint(222, 20)));
        releaseFirstConversion.Set();

        Assert.True(bothDelivered.Wait(TimeSpan.FromSeconds(2)));
        Assert.Equal([111, 222], receivedX);
    }

    [Fact]
    public void VirtualKeyMapper_RoundTripsVirtualKeys_AndFiltersKernelHotKeyEligibility()
    {
        uint[] sampleVks =
        [
            0x41, 0x5A, 0x30, 0x39,
            0x70, 0x73, 0x74, 0x75, 0x76, 0x7B, 0x87,
            NativeMethods.VK_SPACE, NativeMethods.VK_TAB, NativeMethods.VK_RETURN, NativeMethods.VK_ESCAPE,
            NativeMethods.VK_BACK, NativeMethods.VK_DELETE, NativeMethods.VK_INSERT, NativeMethods.VK_HOME,
            NativeMethods.VK_END, NativeMethods.VK_PRIOR, NativeMethods.VK_NEXT, NativeMethods.VK_LEFT,
            NativeMethods.VK_UP, NativeMethods.VK_RIGHT, NativeMethods.VK_DOWN, NativeMethods.VK_SNAPSHOT,
            NativeMethods.VK_PAUSE, 0xBA, 0xBB, 0xBC, 0xBD, 0xBE, 0xBF, 0xC0, 0xDB, 0xDC, 0xDD, 0xDE,
        ];

        foreach (uint vk in sampleVks)
        {
            string? canonical = VirtualKeyMapper.VirtualKeyToCanonicalKey(vk);
            Assert.NotNull(canonical);
            Assert.True(VirtualKeyMapper.TryToVirtualKey(canonical, out uint roundTripped));
            Assert.Equal(vk, roundTripped);
        }

        Assert.True(VirtualKeyMapper.CanUseKernelHotKey(LogicalKeyChord.F4));
        Assert.True(VirtualKeyMapper.CanUseKernelHotKey(LogicalKeyChord.ShiftF4));
        Assert.True(VirtualKeyMapper.CanUseKernelHotKey(LogicalKeyChord.AltT));
        Assert.True(VirtualKeyMapper.CanUseKernelHotKey(new LogicalKeyChord("F12", Ctrl: true)));
        Assert.False(VirtualKeyMapper.CanUseKernelHotKey(LogicalKeyChord.PlainT));
        Assert.False(VirtualKeyMapper.CanUseKernelHotKey(new LogicalKeyChord("F12")));
        Assert.False(VirtualKeyMapper.CanUseKernelHotKey(new LogicalKeyChord("C", Ctrl: true)));
        Assert.False(VirtualKeyMapper.CanUseKernelHotKey(new LogicalKeyChord("1", Ctrl: true)));
    }

    private sealed class FakeHotKeyRegistrar(bool acceptAll) : IHotKeyRegistrar
    {
        private readonly object _gate = new();
        private readonly Dictionary<int, (uint Mods, uint Vk)> _active = [];
        public HashSet<uint> RejectVirtualKeys { get; } = [];
        public HashSet<int> FailUnregisterIds { get; } = [];
        public int ActiveCount { get { lock (_gate) return _active.Count; } }

        public bool Register(int id, uint modifiers, uint virtualKey)
        {
            lock (_gate)
            {
                if (!acceptAll || RejectVirtualKeys.Contains(virtualKey))
                {
                    return false;
                }

                _active[id] = (modifiers, virtualKey);
                return true;
            }
        }

        public bool Unregister(int id)
        {
            lock (_gate)
            {
                if (FailUnregisterIds.Contains(id))
                {
                    return false;
                }

                return _active.Remove(id);
            }
        }
    }

    private sealed class FakeLowLevelHookBackend : ILowLevelHookBackend
    {
        private long _nextHandle = 100;
        private ulong _nextTimer = 1;
        private readonly HashSet<nuint> _timers = [];
        private readonly object _gate = new();

        public volatile bool FailNextInstall;
        public int ActiveTimerCount { get { lock (_gate) return _timers.Count; } }

        public nint Install(NativeMethods.LowLevelKeyboardProc callback)
        {
            if (FailNextInstall)
            {
                return 0;
            }

            return (nint)Interlocked.Increment(ref _nextHandle);
        }

        public bool Uninstall(nint hookHandle) => hookHandle != 0;

        public nuint StartTimer(uint intervalMs)
        {
            lock (_gate)
            {
                var id = (nuint)(++_nextTimer);
                _timers.Add(id);
                return id;
            }
        }

        public bool StopTimer(nuint timerId)
        {
            lock (_gate)
            {
                return _timers.Remove(timerId);
            }
        }
    }
}
