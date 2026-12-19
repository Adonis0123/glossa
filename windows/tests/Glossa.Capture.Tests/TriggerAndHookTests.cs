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

        Assert.Equal(TriggerActionKind.Translate, Evaluate(LogicalKeyChord.F5).ActionKind);
        Assert.Equal(TriggerActionKind.EnterText, Evaluate(LogicalKeyChord.ShiftF5).ActionKind);
        Assert.Equal(TriggerActionKind.TranslateImage, Evaluate(LogicalKeyChord.F6).ActionKind);
        Assert.Equal(TriggerActionKind.SelectImageText, Evaluate(LogicalKeyChord.ShiftF6).ActionKind);

        Assert.Equal(TriggerActionKind.ReopenLastCapture, Evaluate(LogicalKeyChord.F7, canReopen: true).ActionKind);

        Assert.True(Evaluate(LogicalKeyChord.F7, canReopen: false).IsPass);

        Assert.True(Evaluate(LogicalKeyChord.F5, autoRepeat: true, repeatSwallowed: true).IsSwallow);
        Assert.True(Evaluate(LogicalKeyChord.F5, autoRepeat: true, repeatSwallowed: false).IsPass);

        Assert.True(Evaluate(new LogicalKeyChord("F5", Shift: true, Ctrl: true)).IsPass);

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
    public void KeyboardHookMonitor_AllowsRemoteDesktopInjectedChords_TracksBatchedShiftF5_AndIgnoresSelfInjectedExtraInfo()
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
            Anywhere: LogicalKeyChord.F5,
            Input: LogicalKeyChord.ShiftF5);
        monitor.Start(TriggerBindingSet.Empty, action =>
        {
            fired.Add(action);
            syncDone.Signal();
        });
        typeof(KeyboardHookMonitor)
            .GetField("_bindings", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)!
            .SetValue(monitor, bindings);

        const uint VkF5 = 0x74;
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
        var f5Down = new NativeMethods.KBDLLHOOKSTRUCT
        {
            vkCode = VkF5,
            flags = NativeMethods.LLKHF_INJECTED,
            dwExtraInfo = 0,
        };
        var f5Up = new NativeMethods.KBDLLHOOKSTRUCT
        {
            vkCode = VkF5,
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
        Assert.True(monitor.ProcessHookStruct(in f5Down, NativeMethods.WM_KEYDOWN, queryHardwareAsyncKeyState: false, cursorOverride: new PhysicalPoint(320, 240)));
        Assert.True(monitor.ProcessHookStruct(in f5Up, NativeMethods.WM_KEYUP, queryHardwareAsyncKeyState: false));
        Assert.False(monitor.ProcessHookStruct(in lShiftUp, NativeMethods.WM_KEYUP, queryHardwareAsyncKeyState: false));

        Assert.Single(fired);
        Assert.Equal(TriggerActionKind.EnterText, fired[0].Kind);

        Assert.True(monitor.ProcessHookStruct(in f5Down, NativeMethods.WM_KEYDOWN, queryHardwareAsyncKeyState: false, cursorOverride: new PhysicalPoint(400, 300)));
        Assert.True(monitor.ProcessHookStruct(in f5Up, NativeMethods.WM_KEYUP, queryHardwareAsyncKeyState: false));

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
}
