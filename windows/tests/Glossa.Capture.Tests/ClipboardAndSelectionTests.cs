using System.IO;
using System.Text;
using System.Windows;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Threading;
using Glossa.Core;
using Xunit;

namespace Glossa.Capture.Tests;

public sealed class ClipboardAndSelectionTests
{
    private sealed class ProtectedContainer : ContentControl
    {
        protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

        private sealed class Peer(ProtectedContainer owner) : FrameworkElementAutomationPeer(owner)
        {
            protected override bool IsPasswordCore() => true;
            protected override bool IsControlElementCore() => true;
        }
    }

    [Fact]
    public async Task DocumentSelectionCannotEscapeAPasswordProtectedParent()
    {
        var ready = new TaskCompletionSource<(nint Handle, Dispatcher Dispatcher)>(TaskCreationOptions.RunContinuationsAsynchronously);
        var thread = new Thread(() =>
        {
            try
            {
                var document = new RichTextBox();
                document.AppendText("Synthetic selection");
                document.SelectAll();
                var window = new Window
                {
                    ShowActivated = false, ShowInTaskbar = false, Opacity = 0,
                    WindowStartupLocation = WindowStartupLocation.Manual,
                    Left = -32000, Top = -32000, Width = 300, Height = 100,
                    Content = new ProtectedContainer { Content = document },
                };
                window.Show();
                window.UpdateLayout();
                ready.SetResult((new WindowInteropHelper(window).Handle, window.Dispatcher));
                Dispatcher.Run();
            }
            catch (Exception error) { ready.TrySetException(error); }
        }) { IsBackground = true };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        var (handle, dispatcher) = await ready.Task.WaitAsync(TimeSpan.FromSeconds(10));
        try
        {
            var result = new Win32UiaSelectionBackend().QuerySelectionInWindow(handle);
            Assert.Equal(UiaSelectionStatus.PasswordProtected, result.Status);
            Assert.Null(result.Text);
        }
        finally
        {
            dispatcher.BeginInvokeShutdown(DispatcherPriority.Send);
            Assert.True(thread.Join(TimeSpan.FromSeconds(10)));
        }
    }

    [Fact]
    public async Task FailedCopyDoesNotBlockTheNextLookupOrShutdown()
    {
        var coordinator = new SimulatedCopyCoordinator();
        var clipboard = new InMemoryClipboardBackend();
        var target = new ForegroundCopyTarget(0, 717, () => true);
        await Assert.ThrowsAsync<InvalidOperationException>(() => coordinator.ReadSelectionViaCopyAsync(
            clipboard, target, () => throw new InvalidOperationException("input rejected"), lateWriteWindow: TimeSpan.Zero));
        Assert.True(coordinator.WaitForIdleAsync().IsCompleted);
        var result = await coordinator.ReadSelectionViaCopyAsync(
            clipboard, target, () => clipboard.SimulateExternalWrite("second", ownerProcessId: 717),
            delayAsync: (_, _) => Task.CompletedTask);
        Assert.Equal("second", result);
    }

    [Fact]
    public void Win11PrivacyClipboardFormats_AreRegisteredWithNonZeroWin32Ids()
    {
        Assert.True(ClipboardPrivacyFormats.ExcludeFromMonitorProcessingId >= 0xC000,
            "ExcludeClipboardContentFromMonitorProcessing must register as a valid custom Win32 clipboard format (>= 0xC000).");
        Assert.True(ClipboardPrivacyFormats.CanIncludeInClipboardHistoryId >= 0xC000,
            "CanIncludeInClipboardHistory must register as a valid custom Win32 clipboard format (>= 0xC000).");
        Assert.True(ClipboardPrivacyFormats.CanUploadToCloudClipboardId >= 0xC000,
            "CanUploadToCloudClipboard must register as a valid custom Win32 clipboard format (>= 0xC000).");

        Assert.Equal([0, 0, 0, 0], ClipboardPrivacyFormats.ExclusionDwordZero.ToArray());
    }

    [Fact]
    public async Task SimulatedCopy_ReadsSelectedText_RestoresEveryOriginalFormat_AndAttachesWin11PrivacyMarkers()
    {
        var originalFormats = new List<ClipboardFormatEntry>
        {
            new(NativeMethods.CF_UNICODETEXT, null, InMemoryClipboardBackend.EncodeNullTerminatedUtf16("original user text")),
            new(0xC123, "Rich Text Format", Encoding.UTF8.GetBytes(@"{\rtf1 original}")),
            new(ClipboardPrivacyFormats.PngFormatId, "PNG", [0x89, 0x50, 0x4E, 0x47]),
        };

        var clipboard = new InMemoryClipboardBackend(originalFormats);
        var coordinator = new SimulatedCopyCoordinator();
        int tick = 0;
        var target = new ForegroundCopyTarget(0x500, ProcessId: 4242, IsStillForeground: () => true);

        string? copied = await coordinator.ReadSelectionViaCopyAsync(
            clipboard: clipboard,
            target: target,
            sendCtrlC: () => clipboard.OperationLog.Add("ctrl+c"),
            timeout: TimeSpan.FromMilliseconds(180),
            pollInterval: TimeSpan.FromMilliseconds(10),
            lateWriteWindow: TimeSpan.FromMilliseconds(100),
            delayAsync: (span, _) =>
            {
                tick++;
                if (tick == 2)
                {
                    clipboard.SimulateExternalWrite("  selected phrase  ", ownerProcessId: 4242);
                }

                return Task.CompletedTask;
            });

        await coordinator.WaitForIdleAsync();

        Assert.Equal("  selected phrase  ", copied);
        Assert.Equal(new SourceText("selected phrase", LookupOrigin.Selection), SelectionTextReader.ToSelectionSourceText(copied));
        Assert.Equal("original user text", clipboard.GetPlainText());
        Assert.True(clipboard.LastWriteIncludedPrivacyExclusions);

        var restoredEntries = clipboard.CurrentEntries;
        Assert.Contains(restoredEntries, e => e.FormatName == ClipboardPrivacyFormats.ExcludeFromMonitorProcessingName);
        Assert.Contains(restoredEntries, e => e.FormatName == ClipboardPrivacyFormats.CanIncludeInClipboardHistoryName);
        Assert.Contains(restoredEntries, e => e.FormatName == ClipboardPrivacyFormats.CanUploadToCloudClipboardName);
        Assert.Contains(restoredEntries, e => e.FormatName == "Rich Text Format");
        Assert.Contains(restoredEntries, e => e.FormatName == "PNG");
        Assert.Equal(["ctrl+c", "write:  selected phrase  ", "restore"], clipboard.OperationLog);
    }

    [Fact]
    public async Task SimulatedCopy_SecondNewerUserCopyDuringWait_IsNeverClobberedByRestore()
    {
        var originalFormats = new List<ClipboardFormatEntry>
        {
            new(NativeMethods.CF_UNICODETEXT, null, InMemoryClipboardBackend.EncodeNullTerminatedUtf16("old")),
        };

        var clipboard = new InMemoryClipboardBackend(originalFormats);
        var coordinator = new SimulatedCopyCoordinator();
        int tick = 0;
        var target = new ForegroundCopyTarget(0x500, ProcessId: 4242, IsStillForeground: () => true);

        string? result = await coordinator.ReadSelectionViaCopyAsync(
            clipboard: clipboard,
            target: target,
            sendCtrlC: () => clipboard.OperationLog.Add("ctrl+c"),
            delayAsync: (_, _) =>
            {
                tick++;
                if (tick == 1)
                {
                    clipboard.SimulateExternalWrite("selected", ownerProcessId: 4242);
                    clipboard.SimulateExternalWrite("newer user copy", ownerProcessId: 4242);
                }

                return Task.CompletedTask;
            });

        await coordinator.WaitForIdleAsync();

        Assert.Null(result);
        Assert.Equal("newer user copy", clipboard.GetPlainText());
        Assert.DoesNotContain("restore", clipboard.OperationLog);
    }

    [Fact]
    public async Task SimulatedCopy_AnotherProcessOrSwitchedForegroundWindow_NeverRestoresOverNewClipboard()
    {
        var originalFormats = new List<ClipboardFormatEntry>
        {
            new(NativeMethods.CF_UNICODETEXT, null, InMemoryClipboardBackend.EncodeNullTerminatedUtf16("old")),
        };

        var clipboard = new InMemoryClipboardBackend(originalFormats);
        var coordinator = new SimulatedCopyCoordinator();
        int tick = 0;

        var switchedTarget = new ForegroundCopyTarget(0x500, ProcessId: 4242, IsStillForeground: () => tick < 2);

        string? result = await coordinator.ReadSelectionViaCopyAsync(
            clipboard: clipboard,
            target: switchedTarget,
            sendCtrlC: () => clipboard.OperationLog.Add("ctrl+c"),
            delayAsync: (_, _) =>
            {
                tick++;
                if (tick == 2)
                {
                    clipboard.SimulateExternalWrite("user copied in new app", ownerProcessId: 9999);
                }

                return Task.CompletedTask;
            });

        await coordinator.WaitForIdleAsync();

        Assert.Null(result);
        Assert.Equal("user copied in new app", clipboard.GetPlainText());
        Assert.DoesNotContain("restore", clipboard.OperationLog);
    }

    [Fact]
    public async Task SimulatedCopy_LateWriteAfter180msTimeout_IsCleanedUp_AndSerializesWithNextCopy()
    {
        var originalFormats = new List<ClipboardFormatEntry>
        {
            new(NativeMethods.CF_UNICODETEXT, null, InMemoryClipboardBackend.EncodeNullTerminatedUtf16("keep me")),
        };

        var clipboard = new InMemoryClipboardBackend(originalFormats);
        var coordinator = new SimulatedCopyCoordinator();
        int tick = 0;
        var target = new ForegroundCopyTarget(0x500, ProcessId: 4242, IsStillForeground: () => true);

        // WHY: The simulated copy arrives after the 180 ms timeout but within the late-write guard.
        string? timedOutResult = await coordinator.ReadSelectionViaCopyAsync(
            clipboard: clipboard,
            target: target,
            sendCtrlC: () => clipboard.OperationLog.Add("ctrl+c-1"),
            timeout: TimeSpan.FromMilliseconds(180),
            pollInterval: TimeSpan.FromMilliseconds(10),
            lateWriteWindow: TimeSpan.FromMilliseconds(500),
            delayAsync: (_, _) =>
            {
                int current = Interlocked.Increment(ref tick);
                if (current == 25)
                {
                    clipboard.SimulateExternalWrite("late electron copy", ownerProcessId: 4242);
                }

                return Task.CompletedTask;
            });

        Assert.Null(timedOutResult);

        await coordinator.WaitForIdleAsync();
        Assert.Equal("keep me", clipboard.GetPlainText());
        Assert.Contains("restore", clipboard.OperationLog);

        string? secondResult = await coordinator.ReadSelectionViaCopyAsync(
            clipboard: clipboard,
            target: target,
            sendCtrlC: () =>
            {
                clipboard.OperationLog.Add("ctrl+c-2");
                clipboard.SimulateExternalWrite("fast selection", ownerProcessId: 4242);
            },
            delayAsync: (_, _) => Task.CompletedTask);

        await coordinator.WaitForIdleAsync();
        Assert.Equal("fast selection", secondResult);
        Assert.Equal("keep me", clipboard.GetPlainText());
    }

    [Fact]
    public async Task SelectionTextReader_PrefersUiaZeroSideEffect_BlocksPasswordFields_AndIgnoresMonacoEmptySelection()
    {
        var clipboard = new InMemoryClipboardBackend();
        int ctrlCCount = 0;

        var readerWithUia = new SelectionTextReader(
            uiaBackend: new StubUiaSelection(new UiaSelectionResult(UiaSelectionStatus.SelectedTextFound, "  UIA text  ")),
            clipboardBackend: clipboard,
            keyboardSender: new CountingKeyboardSender(() => ctrlCCount++),
            targetProvider: () => new ForegroundCopyTarget(0, 100, () => true));

        var uiaResult = await readerWithUia.ReadSelectedTextAsync();
        Assert.Equal(new SourceText("UIA text", LookupOrigin.Selection), uiaResult);
        Assert.Equal(0, ctrlCCount);
        Assert.Empty(clipboard.OperationLog);

        var readerOnPassword = new SelectionTextReader(
            uiaBackend: new StubUiaSelection(new UiaSelectionResult(UiaSelectionStatus.PasswordProtected)),
            clipboardBackend: clipboard,
            keyboardSender: new CountingKeyboardSender(() => ctrlCCount++),
            targetProvider: () => new ForegroundCopyTarget(0, 100, () => true));

        Assert.Null(await readerOnPassword.ReadSelectedTextAsync());
        Assert.Equal(0, ctrlCCount);

        byte[] monacoEmptyPayload = BuildChromiumCustomDataPickle([
            ("text/plain", "whole line"),
            ("vscode-editor-data", """{"version":1,"isFromEmptySelection":true,"mode":null}"""),
        ]);

        var richClipboard = new InMemoryClipboardBackend([
            new ClipboardFormatEntry(NativeMethods.CF_UNICODETEXT, null, InMemoryClipboardBackend.EncodeNullTerminatedUtf16("preserved")),
        ]);

        var monacoReader = new SelectionTextReader(
            uiaBackend: new StubUiaSelection(new UiaSelectionResult(UiaSelectionStatus.EmptySelectionNeedsFallback)),
            clipboardBackend: richClipboard,
            keyboardSender: new CountingKeyboardSender(() =>
            {
                ctrlCCount++;
                richClipboard.SimulateExternalWrite(
                    "whole line",
                    ownerProcessId: 777,
                    extraEntries:
                    [
                        new ClipboardFormatEntry(
                            ClipboardPrivacyFormats.ChromiumCustomDataFormatId,
                            ClipboardPrivacyFormats.ChromiumWebCustomDataFormatName,
                            monacoEmptyPayload),
                    ]);
            }),
            targetProvider: () => new ForegroundCopyTarget(0, 777, () => true),
            delayOverride: (_, _) => Task.CompletedTask);

        Assert.Null(await monacoReader.ReadSelectedTextAsync());
        Assert.Equal(1, ctrlCCount);
        Assert.Equal("preserved", richClipboard.GetPlainText());
    }

    [Theory]
    [InlineData("CASCADIA_HOSTING_WINDOW_CLASS")]
    [InlineData("ConsoleWindowClass")]
    [InlineData("VirtualConsoleClass")]
    [InlineData("mintty")]
    [InlineData("xterm-helper-textarea")]
    public async Task SelectionTextReader_NeverSendsSimulatedCtrlCToTerminalWindows_PreventingSigInt(string terminalClass)
    {
        Assert.False(Win32UiaSelectionBackend.IsCustomSelectionCapableHost(terminalClass));
        Assert.True(SelectionTextReader.IsTerminalWindowClass(terminalClass));

        var clipboard = new InMemoryClipboardBackend();
        int ctrlCCount = 0;

        var uiaHitReader = new SelectionTextReader(
            uiaBackend: new StubUiaSelection(new UiaSelectionResult(UiaSelectionStatus.SelectedTextFound, "git status")),
            clipboardBackend: clipboard,
            keyboardSender: new CountingKeyboardSender(() => ctrlCCount++),
            targetProvider: () => new ForegroundCopyTarget(0, 888, () => true, WindowClassName: terminalClass));

        var selected = await uiaHitReader.ReadSelectedTextAsync();
        Assert.Equal(new SourceText("git status", LookupOrigin.Selection), selected);
        Assert.Equal(0, ctrlCCount);

        foreach (var status in new[] { UiaSelectionStatus.Unavailable, UiaSelectionStatus.EmptySelectionNeedsFallback })
        {
            var fgTerminalReader = new SelectionTextReader(
                uiaBackend: new StubUiaSelection(new UiaSelectionResult(status)),
                clipboardBackend: clipboard,
                keyboardSender: new CountingKeyboardSender(() => ctrlCCount++),
                targetProvider: () => new ForegroundCopyTarget(0, 888, () => true, WindowClassName: terminalClass));

            Assert.Null(await fgTerminalReader.ReadSelectedTextAsync());
            Assert.Equal(0, ctrlCCount);

            var childFocusTerminalReader = new SelectionTextReader(
                uiaBackend: new StubUiaSelection(new UiaSelectionResult(status)),
                clipboardBackend: clipboard,
                keyboardSender: new CountingKeyboardSender(() => ctrlCCount++),
                targetProvider: () => new ForegroundCopyTarget(0, 888, () => true, WindowClassName: "WrapperWnd", FocusClassName: terminalClass));

            Assert.Null(await childFocusTerminalReader.ReadSelectedTextAsync());
            Assert.Equal(0, ctrlCCount);
        }

        Assert.Empty(clipboard.OperationLog);
    }

    [Fact]
    public void Win32ClipboardBackend_PreservesAdr0004FormatAndBurstRules()
    {
        Assert.True(Win32ClipboardBackend.IsUnsupportedSnapshotFormat(NativeMethods.CF_BITMAP));
        Assert.True(Win32ClipboardBackend.IsUnsupportedSnapshotFormat(NativeMethods.CF_PALETTE));
        Assert.True(Win32ClipboardBackend.IsUnsupportedSnapshotFormat(NativeMethods.CF_ENHMETAFILE));
        Assert.True(Win32ClipboardBackend.IsUnsupportedSnapshotFormat(NativeMethods.CF_METAFILEPICT));
        Assert.True(Win32ClipboardBackend.IsUnsupportedSnapshotFormat(0x0080));
        Assert.True(Win32ClipboardBackend.IsUnsupportedSnapshotFormat(0x0200));
        Assert.True(Win32ClipboardBackend.IsUnsupportedSnapshotFormat(0x0300));

        Assert.False(Win32ClipboardBackend.IsUnsupportedSnapshotFormat(NativeMethods.CF_UNICODETEXT));
        Assert.False(Win32ClipboardBackend.IsUnsupportedSnapshotFormat(NativeMethods.CF_DIB));
        Assert.False(Win32ClipboardBackend.IsUnsupportedSnapshotFormat(NativeMethods.CF_DIBV5));

        Assert.True(Win32ClipboardBackend.CanSupportRestorePrerequisites(1, true, true, true, 0xC001, 0xC002, 0xC003));
        Assert.False(Win32ClipboardBackend.CanSupportRestorePrerequisites(0, true, true, true, 0xC001, 0xC002, 0xC003));
        Assert.False(Win32ClipboardBackend.CanSupportRestorePrerequisites(1, true, false, true, 0xC001, 0xC002, 0xC003));
        Assert.False(Win32ClipboardBackend.CanSupportRestorePrerequisites(1, true, true, false, 0xC001, 0xC002, 0xC003));
        Assert.False(Win32ClipboardBackend.CanSupportRestorePrerequisites(1, true, true, true, 0, 0xC002, 0xC003));

        Assert.Equal(1, Win32ClipboardBackend.ComputeWriteBursts(10, 11, observedSequenceNumber: 42, lastNotifiedSequenceNumber: 42, notificationsSynced: true, sequenceStillUnchanged: true));
        Assert.Equal(2, Win32ClipboardBackend.ComputeWriteBursts(10, 11, observedSequenceNumber: 42, lastNotifiedSequenceNumber: 42, notificationsSynced: false, sequenceStillUnchanged: true));
        Assert.Equal(2, Win32ClipboardBackend.ComputeWriteBursts(10, 10, observedSequenceNumber: 42, lastNotifiedSequenceNumber: 42, notificationsSynced: true, sequenceStillUnchanged: true));
        Assert.Equal(2, Win32ClipboardBackend.ComputeWriteBursts(10, 12, observedSequenceNumber: 42, lastNotifiedSequenceNumber: 42, notificationsSynced: true, sequenceStillUnchanged: true));
        Assert.Equal(2, Win32ClipboardBackend.ComputeWriteBursts(10, 11, observedSequenceNumber: 42, lastNotifiedSequenceNumber: 41, notificationsSynced: true, sequenceStillUnchanged: true));
        Assert.Equal(2, Win32ClipboardBackend.ComputeWriteBursts(10, 11, observedSequenceNumber: 42, lastNotifiedSequenceNumber: 42, notificationsSynced: true, sequenceStillUnchanged: false));
        Assert.Equal(2, Win32ClipboardBackend.ComputeWriteBursts(null, null, observedSequenceNumber: 42, lastNotifiedSequenceNumber: null, notificationsSynced: true, sequenceStillUnchanged: true));
    }

    [Fact]
    public async Task SimulatedCopy_MovesSnapshotOffCallerThread_AndRetriesBusyClipboardInLateWriteWatch()
    {
        var uiThreadDone = new TaskCompletionSource<(string? Text, string? FinalClipboard, int UiThreadId, int SnapshotThreadId)>(
            TaskCreationOptions.RunContinuationsAsynchronously);
        var target = new ForegroundCopyTarget(0x500, ProcessId: 4242, IsStillForeground: () => true);

        var dedicatedCaller = new Thread(() =>
        {
            try
            {
                int uiThreadId = Environment.CurrentManagedThreadId;
                var inner = new InMemoryClipboardBackend([
                    new ClipboardFormatEntry(NativeMethods.CF_UNICODETEXT, null, InMemoryClipboardBackend.EncodeNullTerminatedUtf16("keep")),
                ]);
                var guarded = new ThreadGuardedClipboardBackend(inner, forbiddenSnapshotThreadId: uiThreadId, busyObservationsBeforeSuccess: 0);
                var coordinator = new SimulatedCopyCoordinator();

                string? result = coordinator.ReadSelectionViaCopyAsync(
                    clipboard: guarded,
                    target: target,
                    sendCtrlC: () => inner.SimulateExternalWrite("off-ui-selection", ownerProcessId: 4242),
                    delayAsync: (_, _) => Task.CompletedTask).GetAwaiter().GetResult();
                coordinator.WaitForIdleAsync().GetAwaiter().GetResult();
                uiThreadDone.TrySetResult((result, inner.GetPlainText(), uiThreadId, guarded.SnapshotThreadId));
            }
            catch (Exception ex)
            {
                uiThreadDone.TrySetException(ex);
            }
        })
        {
            IsBackground = true,
        };
        dedicatedCaller.Start();

        var (text, finalClipboard, callerThreadId, snapshotThreadId) = await uiThreadDone.Task.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal("off-ui-selection", text);
        Assert.Equal("keep", finalClipboard);
        Assert.NotEqual(callerThreadId, snapshotThreadId);

        var lateCoordinator = new SimulatedCopyCoordinator();
        var lateInner = new InMemoryClipboardBackend([
            new ClipboardFormatEntry(NativeMethods.CF_UNICODETEXT, null, InMemoryClipboardBackend.EncodeNullTerminatedUtf16("keep-late")),
        ]);
        var busyLate = new ThreadGuardedClipboardBackend(lateInner, forbiddenSnapshotThreadId: -1, busyObservationsBeforeSuccess: 1);
        int ticks = 0;
        string? timedOut = await lateCoordinator.ReadSelectionViaCopyAsync(
            clipboard: busyLate,
            target: target,
            sendCtrlC: () => { },
            timeout: TimeSpan.FromMilliseconds(20),
            pollInterval: TimeSpan.FromMilliseconds(10),
            lateWriteWindow: TimeSpan.FromMilliseconds(60),
            delayAsync: (_, _) =>
            {
                if (Interlocked.Increment(ref ticks) == 3)
                {
                    lateInner.SimulateExternalWrite("late-copy", ownerProcessId: 4242);
                }

                return Task.CompletedTask;
            });

        Assert.Null(timedOut);
        await lateCoordinator.WaitForIdleAsync();
        Assert.Equal("keep-late", lateInner.GetPlainText());
        Assert.Equal(2, busyLate.ObserveAttempts);
    }

    [Fact]
    public async Task ClipboardAndSelection_SkipsSynthesizedBitmapWhenDibPresent_SkipsOlePointers_AndForwardsCursorToUia()
    {
        Assert.True(Win32ClipboardBackend.ShouldSkipRedundantSnapshotFormat(NativeMethods.CF_BITMAP, formatIndex: 1, null, firstDibIndex: 0, hasConcretePayloadFormat: true));
        Assert.True(Win32ClipboardBackend.ShouldSkipRedundantSnapshotFormat(NativeMethods.CF_PALETTE, formatIndex: 2, null, firstDibIndex: 0, hasConcretePayloadFormat: true));
        Assert.False(Win32ClipboardBackend.ShouldSkipRedundantSnapshotFormat(NativeMethods.CF_DIB, formatIndex: 0, null, firstDibIndex: 0, hasConcretePayloadFormat: true));
        Assert.False(Win32ClipboardBackend.ShouldSkipRedundantSnapshotFormat(NativeMethods.CF_DIBV5, formatIndex: 3, null, firstDibIndex: 0, hasConcretePayloadFormat: true));

        Assert.False(Win32ClipboardBackend.ShouldSkipRedundantSnapshotFormat(NativeMethods.CF_BITMAP, formatIndex: 0, null, firstDibIndex: 1, hasConcretePayloadFormat: true));
        Assert.False(Win32ClipboardBackend.ShouldSkipRedundantSnapshotFormat(NativeMethods.CF_PALETTE, formatIndex: 1, null, firstDibIndex: 2, hasConcretePayloadFormat: true));
        Assert.False(Win32ClipboardBackend.ShouldSkipRedundantSnapshotFormat(NativeMethods.CF_BITMAP, formatIndex: 0, null, firstDibIndex: -1, hasConcretePayloadFormat: true));

        Assert.True(Win32ClipboardBackend.ShouldSkipRedundantSnapshotFormat(0xC101, formatIndex: 0, "DataObject", firstDibIndex: -1, hasConcretePayloadFormat: true));
        Assert.True(Win32ClipboardBackend.ShouldSkipRedundantSnapshotFormat(0xC102, formatIndex: 2, "Ole Private Data", firstDibIndex: -1, hasConcretePayloadFormat: true));
        Assert.False(Win32ClipboardBackend.ShouldSkipRedundantSnapshotFormat(0xC101, formatIndex: 0, "DataObject", firstDibIndex: -1, hasConcretePayloadFormat: false));

        if (OperatingSystem.IsWindows())
        {
            byte[] rawBmpPixels =
            [
                0x11, 0x22, 0x33, 0xFF,  0x44, 0x55, 0x66, 0xFF,
                0x77, 0x88, 0x99, 0xFF,  0xAA, 0xBB, 0xCC, 0xFF,
            ];
            nint hOrigBmp = 0;
            nint hRestoredBmp = 0;
            var pinnedPixels = System.Runtime.InteropServices.GCHandle.Alloc(rawBmpPixels, System.Runtime.InteropServices.GCHandleType.Pinned);
            try
            {
                hOrigBmp = NativeMethods.CreateBitmap(2, 2, 1, 32, pinnedPixels.AddrOfPinnedObject());
                Assert.NotEqual(0, hOrigBmp);
                byte[]? serializedBmp1 = Win32ClipboardBackend.TrySerializeHBitmapLocked(hOrigBmp);
                Assert.NotNull(serializedBmp1);
                hRestoredBmp = Win32ClipboardBackend.RecreateHBitmapFromBytes(serializedBmp1);
                Assert.NotEqual(0, hRestoredBmp);
                byte[]? serializedBmp2 = Win32ClipboardBackend.TrySerializeHBitmapLocked(hRestoredBmp);
                Assert.NotNull(serializedBmp2);
                Assert.Equal(serializedBmp1, serializedBmp2);
            }
            finally
            {
                if (pinnedPixels.IsAllocated) pinnedPixels.Free();
                if (hOrigBmp != 0) _ = NativeMethods.DeleteObject(hOrigBmp);
                if (hRestoredBmp != 0) _ = NativeMethods.DeleteObject(hRestoredBmp);
            }

            byte[] logPalette =
            [
                0x00, 0x03,
                0x03, 0x00,
                0x10, 0x20, 0x30, 0x00,
                0x40, 0x50, 0x60, 0x00,
                0x70, 0x80, 0x90, 0x00,
            ];
            nint hOrigPal = Win32ClipboardBackend.RecreateHPaletteFromBytes(logPalette);
            nint hRestoredPal = 0;
            try
            {
                Assert.NotEqual(0, hOrigPal);
                byte[]? serializedPal1 = Win32ClipboardBackend.TrySerializeHPaletteLocked(hOrigPal);
                Assert.NotNull(serializedPal1);
                Assert.Equal(logPalette, serializedPal1);
                hRestoredPal = Win32ClipboardBackend.RecreateHPaletteFromBytes(serializedPal1);
                Assert.NotEqual(0, hRestoredPal);
                byte[]? serializedPal2 = Win32ClipboardBackend.TrySerializeHPaletteLocked(hRestoredPal);
                Assert.Equal(serializedPal1, serializedPal2);
            }
            finally
            {
                if (hOrigPal != 0) _ = NativeMethods.DeleteObject(hOrigPal);
                if (hRestoredPal != 0) _ = NativeMethods.DeleteObject(hRestoredPal);
            }
        }

        PhysicalPoint? observedCursor = null;
        const string multiLineTweet = "See an opportunity worth taking? Make your move with confidence.\nSuperpower your trades with IG.";
        var pointAwareUia = new CursorAwareStubUiaSelection(pt =>
        {
            observedCursor = pt;
            return pt == new PhysicalPoint(640, 420)
                ? new UiaSelectionResult(UiaSelectionStatus.SelectedTextFound, multiLineTweet)
                : new UiaSelectionResult(UiaSelectionStatus.Unavailable);
        });

        var clipboard = new InMemoryClipboardBackend();
        int ctrlCCount = 0;
        var reader = new SelectionTextReader(
            uiaBackend: pointAwareUia,
            clipboardBackend: clipboard,
            keyboardSender: new CountingKeyboardSender(() => ctrlCCount++),
            targetProvider: () => new ForegroundCopyTarget(0, 4242, () => true));

        var captured = await reader.ReadSelectedTextAsync(new PhysicalPoint(640, 420));
        Assert.Equal(new PhysicalPoint(640, 420), observedCursor);
        Assert.Equal(new SourceText(multiLineTweet, LookupOrigin.Selection), captured);
        Assert.Equal(0, ctrlCCount);

        var childClipboard = new InMemoryClipboardBackend([
            new ClipboardFormatEntry(NativeMethods.CF_UNICODETEXT, null, InMemoryClipboardBackend.EncodeNullTerminatedUtf16("keep-image-meta")),
        ]);
        var childTarget = new ForegroundCopyTarget(0x500, ProcessId: 1000, IsStillForeground: () => true, FocusProcessId: 2020);
        var coordinator = new SimulatedCopyCoordinator();
        string? childCopied = await coordinator.ReadSelectionViaCopyAsync(
            clipboard: childClipboard,
            target: childTarget,
            sendCtrlC: () => childClipboard.SimulateExternalWrite(multiLineTweet, ownerProcessId: 2020),
            delayAsync: (_, _) => Task.CompletedTask);
        await coordinator.WaitForIdleAsync();
        Assert.Equal(multiLineTweet, childCopied);
        Assert.Equal("keep-image-meta", childClipboard.GetPlainText());
    }

    private sealed class CursorAwareStubUiaSelection(Func<PhysicalPoint?, UiaSelectionResult> handler) : IUiaSelectionBackend
    {
        public UiaSelectionResult QueryActiveSelection() => handler(null);
        public UiaSelectionResult QueryActiveSelection(PhysicalPoint? cursorPhysical) => handler(cursorPhysical);
    }

    private static byte[] BuildChromiumCustomDataPickle(IReadOnlyList<(string Key, string Value)> entries)
    {
        using var body = new MemoryStream();
        using (var bw = new BinaryWriter(body, Encoding.Unicode, leaveOpen: true))
        {
            bw.Write((uint)entries.Count);
            foreach (var (key, val) in entries)
            {
                WritePickleString16(bw, key);
                WritePickleString16(bw, val);
            }
        }

        byte[] payload = body.ToArray();
        byte[] full = new byte[4 + payload.Length];
        BitConverter.GetBytes((uint)payload.Length).CopyTo(full, 0);
        Buffer.BlockCopy(payload, 0, full, 4, payload.Length);
        return full;
    }

    private static void WritePickleString16(BinaryWriter bw, string value)
    {
        bw.Write((uint)value.Length);
        byte[] utf16 = Encoding.Unicode.GetBytes(value);
        bw.Write(utf16);
        while (utf16.Length % 4 != 0)
        {
            bw.Write((byte)0);
            utf16 = [.. utf16, 0];
        }
    }

    [Fact]
    public void CompactBoundingRects_MergesTailRectsBeyondCapWithoutDroppingEnd()
    {
        var raw = Enumerable.Range(0, 100)
            .Select(i => new System.Windows.Rect(100, i * 20, 200, 16))
            .ToArray();

        var compacted = Win32UiaSelectionBackend.CompactBoundingRects(raw, maxIndividual: 63);
        Assert.NotNull(compacted);
        Assert.Equal(64, compacted!.Count);
        Assert.Equal(100, compacted[63].X);
        Assert.Equal(63 * 20, compacted[63].Y);
        Assert.Equal((99 * 20) + 16, compacted[63].Bottom);
    }

    private sealed class StubUiaSelection(UiaSelectionResult result) : IUiaSelectionBackend
    {
        public UiaSelectionResult QueryActiveSelection() => result;
    }

    private sealed class CountingKeyboardSender(Action action) : IKeyboardInputSender
    {
        public void SendCleanCtrlC() => action();
    }

    private sealed class ThreadGuardedClipboardBackend(
        InMemoryClipboardBackend inner,
        int forbiddenSnapshotThreadId,
        int busyObservationsBeforeSuccess) : IClipboardBackend
    {
        private int _remainingBusy = busyObservationsBeforeSuccess;
        public int SnapshotThreadId { get; private set; } = -1;
        public int ObserveAttempts { get; private set; }

        public uint GetSequenceNumber() => inner.GetSequenceNumber();

        public ClipboardSnapshot? TryCaptureSnapshot()
        {
            SnapshotThreadId = Environment.CurrentManagedThreadId;
            if (SnapshotThreadId == forbiddenSnapshotThreadId)
            {
                return null;
            }

            return inner.TryCaptureSnapshot();
        }

        public ClipboardReadObservation? TryObserveChange(uint baselineSequenceNumber)
        {
            ObserveAttempts++;
            if (_remainingBusy > 0)
            {
                _remainingBusy--;
                return null;
            }

            return inner.TryObserveChange(baselineSequenceNumber);
        }

        public bool TryRestoreSnapshot(ClipboardSnapshot snapshot, uint expectedSequenceNumber, bool attachPrivacyExclusions = true) =>
            inner.TryRestoreSnapshot(snapshot, expectedSequenceNumber, attachPrivacyExclusions);

        public ClipboardImageCopyResult TryWritePngIfUnchanged(byte[] pngBytes, CapturedBitmap? sourceBitmap, uint expectedSequenceNumber, bool attachPrivacyExclusions = false) =>
            inner.TryWritePngIfUnchanged(pngBytes, sourceBitmap, expectedSequenceNumber, attachPrivacyExclusions);
    }
}
