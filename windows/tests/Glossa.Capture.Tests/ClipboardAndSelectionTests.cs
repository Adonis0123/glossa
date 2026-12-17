using System.IO;
using System.Text;
using Glossa.Core;
using Xunit;

namespace Glossa.Capture.Tests;

public sealed class ClipboardAndSelectionTests
{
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

    private sealed class StubUiaSelection(UiaSelectionResult result) : IUiaSelectionBackend
    {
        public UiaSelectionResult QueryActiveSelection() => result;
    }

    private sealed class CountingKeyboardSender(Action action) : IKeyboardInputSender
    {
        public void SendCleanCtrlC() => action();
    }
}
