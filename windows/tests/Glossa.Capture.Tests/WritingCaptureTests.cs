using System.Text;
using Glossa.Capture;
using Glossa.Core;
using Xunit;

namespace Glossa.Capture.Tests;

public sealed class WritingCaptureTests
{
    private static readonly string Rule = new('─', 60);

    private static InputFieldFacts MakeFacts(
        string? value,
        string? selectedText = "",
        int? selectionStart = 0,
        int? selectionLength = 0,
        bool hasSelectionInfo = true) =>
        new()
        {
            ControlType = "ControlType.Edit",
            AcceptsText = true,
            Value = value,
            SelectedText = selectedText,
            SelectionStart = selectionStart,
            SelectionLength = selectionLength,
            HasSelectionInfo = hasSelectionInfo,
            TerminalKind = TerminalKind.None,
        };

    [Fact]
    public void InputField_ReplacesOnlyPlainChineseInRecognisedField()
    {
        Assert.Equal(WriteRoute.Replace("你好", wholeField: true), InputField.ComputeRoute(MakeFacts("你好")));
        Assert.Equal(
            WriteRoute.Replace("你好", wholeField: false),
            InputField.ComputeRoute(MakeFacts("你好 world", selectedText: "你好", selectionStart: 0, selectionLength: 2)));

        WriteRoute[] composePastes =
        [
            InputField.ComputeRoute(MakeFacts("")),
            InputField.ComputeRoute(MakeFacts("hello")),
            InputField.ComputeRoute(MakeFacts(null)),
            InputField.ComputeRoute(MakeFacts("输入消息") with { Placeholder = "输入消息" }),
            InputField.ComputeRoute(MakeFacts("看图") with { HasAttachments = true }),
            InputField.ComputeRoute(MakeFacts(new string('长', 2001))),
        ];
        foreach (var route in composePastes)
        {
            Assert.Equal(WriteRoute.Compose(pastes: true), route);
        }

        Assert.Equal(
            WriteRoute.Compose(pastes: false),
            InputField.ComputeRoute(MakeFacts("你好", selectedText: null, selectionStart: 0, selectionLength: 2)));
        Assert.Equal(
            WriteRoute.Compose(pastes: false),
            InputField.ComputeRoute(MakeFacts("你好 world", selectedText: "world", selectionStart: null, selectionLength: null, hasSelectionInfo: false)));
        Assert.Equal(
            WriteRoute.Compose(pastes: false),
            InputField.ComputeRoute(MakeFacts("你好", selectedText: "你好", selectionStart: 0, selectionLength: 2) with { IsSelectionTruncated = true }));
        Assert.Equal(
            WriteRoute.Compose(pastes: false),
            InputField.ComputeRoute(MakeFacts("你好", selectedText: null, selectionStart: null, selectionLength: null, hasSelectionInfo: false)));
    }

    [Fact]
    public void InputField_ExplainsObstaclesHandlesPartialCrossAttachmentSelectionAndDetectsHolds()
    {
        Assert.Equal(InputFieldObstacle.NoChinese, InputField.ComputeObstacle(MakeFacts("Hello")));
        Assert.Equal(
            InputFieldObstacle.NoChinese,
            InputField.ComputeObstacle(MakeFacts("你好 Hello", selectedText: "Hello", selectionStart: 3, selectionLength: 5)));
        Assert.Equal(
            InputFieldObstacle.NeedsSelection,
            InputField.ComputeObstacle(MakeFacts("看图") with { HasAttachments = true }));
        Assert.Equal(
            InputFieldObstacle.ElevatedWindow,
            InputField.ComputeObstacle(MakeFacts("你好") with { IsElevated = true }));
        Assert.Equal(
            InputFieldObstacle.Unreadable,
            InputField.ComputeObstacle(MakeFacts("你好") with { TerminalKind = TerminalKind.Xterm }));

        var richDraft = new WritingDraft([WritingDraftPiece.Text("前文甲 "), WritingDraftPiece.Marker("[Image #1]"), WritingDraftPiece.Text(" 乙后文")]);
        var partialAcrossAttachment = MakeFacts("前文甲 [Image #1] 乙后文", selectedText: "甲 [Image #1] 乙", selectionStart: 2, selectionLength: 14) with
        {
            HasAttachments = true,
            Draft = richDraft,
        };
        Assert.False(partialAcrossAttachment.IsWholeMessage);
        Assert.Equal(WriteRoute.Compose(pastes: false), InputField.ComputeRoute(partialAcrossAttachment));

        var wholeSelectedRich = partialAcrossAttachment with
        {
            SelectedText = "前文甲 [Image #1] 乙后文",
            SelectionStart = 0,
            SelectionLength = 18,
        };
        Assert.True(wholeSelectedRich.IsWholeMessage);
        Assert.Equal(WriteRoute.Compose(pastes: false), InputField.ComputeRoute(wholeSelectedRich));

        var singleRunRich = partialAcrossAttachment with
        {
            SelectedText = "前文甲",
            SelectionStart = 0,
            SelectionLength = 3,
        };
        Assert.Equal(WriteRoute.Replace("前文甲", wholeField: false), InputField.ComputeRoute(singleRunRich));

        Assert.Equal(WriteRoute.Replace("Hello\n", wholeField: true), InputField.Holds("Hello", MakeFacts("Hello\n")));
        Assert.Equal(
            WriteRoute.Replace("Hello", wholeField: false),
            InputField.Holds("Hello", MakeFacts("Hello you", selectedText: "Hello", selectionStart: 0, selectionLength: 5)));
        Assert.Null(InputField.Holds("Hello", MakeFacts("Hello you")));
        Assert.Null(InputField.Holds("Hello", MakeFacts("Hello") with { HasAttachments = true }));
    }

    [Fact]
    public async Task InputField_LocateRejectsDuplicateTextAtDifferentOffsetAndPasteRejectsUnreadableSelection()
    {
        var handle = new FakeInputFieldHandle(
            MakeFacts("Hello / Hello", selectedText: "", selectionStart: 13, selectionLength: 0));
        var field = new InputField(handle);
        var record = new ReplacementRecord(
            RuntimeId: [1, 2],
            Hwnd: 0x100,
            ProcessId: 42,
            Original: "你好",
            Translation: "Hello",
            WholeField: false,
            ReplacedStart: 0,
            PrefixContext: null,
            SuffixContext: " / Hello");

        Assert.Null(await field.LocateAsync(record));

        handle.CurrentFacts = MakeFacts("Hello / Hello", selectedText: "", selectionStart: 5, selectionLength: 0);
        var atOriginal = new InputField(handle);
        var located = await atOriginal.LocateAsync(record);
        Assert.NotNull(located);
        Assert.False(located!.WholeField);
        Assert.Equal((0, 5), handle.LastSelectedRange);

        handle.CurrentFacts = MakeFacts("Hello", selectedText: null, selectionStart: null, selectionLength: null, hasSelectionInfo: false);
        Assert.False(await field.IsReadyForPasteAsync());
    }

    [Fact]
    public void InputField_NeverReplacesTerminalsUnknownElementsOrPasswords()
    {
        Assert.Equal(
            WriteRoute.Compose(pastes: true),
            InputField.ComputeRoute(MakeFacts("ls 你好") with { TerminalKind = TerminalKind.WindowsTerminal }));
        Assert.Equal(
            WriteRoute.Compose(pastes: true),
            InputField.ComputeRoute(MakeFacts("ls 你好") with { TerminalKind = TerminalKind.Xterm }));
        Assert.Equal(
            WriteRoute.Compose(pastes: false),
            InputField.ComputeRoute(MakeFacts("你好") with { ControlType = "ControlType.Group", AcceptsText = false }));
        Assert.Equal(WriteRoute.Compose(pastes: false), InputField.ComputeRoute(null));
        Assert.Equal(
            WriteRoute.Ignore,
            InputField.ComputeRoute(MakeFacts("你好") with { IsPassword = true }));

        Assert.False(InputField.IsAttachment("ControlType.Group", ""));
        Assert.True(InputField.IsAttachment("ControlType.Image", ""));
        Assert.True(InputField.IsAttachment("ControlType.Group", "skill-chip"));
        Assert.True(InputField.IsAttachment("ControlType.Group", "react-renderer node-nativeChatImageReference"));
    }

    [Theory]
    [InlineData("CASCADIA_HOSTING_WINDOW_CLASS", "TermControl", "TermControl", null, TerminalKind.WindowsTerminal)]
    [InlineData("ConsoleWindowClass", "ConsoleWindowClass", null, null, TerminalKind.Conhost)]
    [InlineData("org.wezfurlong.wezterm", "org.wezfurlong.wezterm", null, null, TerminalKind.WezTerm)]
    [InlineData("Alacritty", "Alacritty", null, null, TerminalKind.Alacritty)]
    [InlineData("mintty", "mintty", null, null, TerminalKind.Mintty)]
    [InlineData("Chrome_WidgetWin_1", "Chrome_RenderWidgetHostHWND", "xterm-helper-textarea", null, TerminalKind.Xterm)]
    [InlineData("Chrome_WidgetWin_1", "Chrome_RenderWidgetHostHWND", null, null, TerminalKind.None)]
    public void InputField_ClassifiesWindowsTerminalsAccurately(
        string windowClass,
        string focusClass,
        string? uiaClassName,
        string? automationId,
        TerminalKind expected)
    {
        Assert.Equal(expected, InputField.ClassifyTerminal(windowClass, focusClass, uiaClassName, automationId));
    }

    [Theory]
    [InlineData(50, 300)]
    [InlineData(3000, 3200)]
    [InlineData(-1, 1000)]
    public async Task FieldWriter_WaitsForReaderAndRestoresEvenWhenSelfRenderBumpsSequence(int readAtMs, int expectedMinRestoreMs)
    {
        var board = new FakeOfferBoard();
        var result = await board.RunPasteAsync(readAtMs: readAtMs);

        Assert.Equal(WriteResult.Sent, result);
        Assert.Equal("old", board.RestoredText);
        Assert.NotNull(board.RestoredAfterMs);
        Assert.InRange(board.RestoredAfterMs!.Value, expectedMinRestoreMs, expectedMinRestoreMs + 100);
    }

    [Fact]
    public async Task FieldWriter_HandlesExternalCopyRaceFailureRecoveryShutdownAndInstantLanding()
    {
        var clipManager = new FakeOfferBoard();
        Assert.Equal(WriteResult.Sent, await clipManager.RunPasteAsync(readAtMs: 50, readerPid: 9999, targetPid: 1234));
        Assert.NotNull(clipManager.RestoredAfterMs);
        Assert.True(clipManager.RestoredAfterMs!.Value >= FieldWriter.EarlyReadDelayMs);

        var newerCopy = new FakeOfferBoard();
        _ = await newerCopy.RunPasteAsync(readAtMs: null, copyAtMs: 100);
        Assert.Null(newerCopy.RestoredAfterMs);

        var raceBeforeOffer = new FakeOfferBoard { SimulateExternalCopyInsideOffer = true };
        Assert.Equal(WriteResult.Refused, await raceBeforeOffer.RunPasteAsync(readAtMs: 50));
        Assert.Equal("external", raceBeforeOffer.LiveClipboardText);
        Assert.Null(raceBeforeOffer.RestoredAfterMs);

        var failAfterEmpty = new FakeOfferBoard { CanOffer = false, MutatesBeforeFail = true };
        Assert.Equal(WriteResult.Refused, await failAfterEmpty.RunPasteAsync(readAtMs: 50));
        Assert.Equal("old", failAfterEmpty.RestoredText);

        using var shutdownCts = new CancellationTokenSource();
        shutdownCts.Cancel();
        var onShutdown = new FakeOfferBoard();
        Assert.Equal(WriteResult.Sent, await onShutdown.RunPasteAsync(readAtMs: 50, shutdownToken: shutdownCts.Token));
        Assert.Equal("old", onShutdown.RestoredText);
        Assert.True(onShutdown.RestoredAfterMs <= 100);

        Assert.Equal(WriteResult.Written, await new FakeOfferBoard().RunPasteAsync(readable: true, readAtMs: 50, landsAtMs: 400));
        Assert.Equal(WriteResult.Failed, await new FakeOfferBoard().RunPasteAsync(readable: true, readAtMs: 50));

        var late = new FakeOfferBoard();
        Assert.Equal(WriteResult.Written, await late.RunPasteAsync(readable: true, readAtMs: 275, landsAtMs: 290));
        Assert.Equal(300, late.ReportedLandingMs);
        Assert.NotNull(late.RestoredAfterMs);
        Assert.True(late.RestoredAfterMs!.Value >= 475);

        var unreadable = new FakeOfferBoard { CanSnapshot = false };
        Assert.Equal(WriteResult.Refused, await unreadable.RunPasteAsync(readAtMs: 50));
        Assert.Equal(0u, unreadable.SequenceNumber);

        var moved = new FakeOfferBoard { IsReady = false };
        Assert.Equal(WriteResult.Refused, await moved.RunPasteAsync(readAtMs: 50));
        Assert.Equal(0u, moved.SequenceNumber);
    }

    [Fact]
    public async Task DraftWriter_RefusesWithoutDeletingWhenClipboardUnreadableOrFocusSwitchesPanesAndNeverCopiesScrollback()
    {
        var keys = new RecordingKeySender();
        var board = new FakeOfferBoard { CanSnapshot = false };
        using var fw = new FieldWriter(board, keys);
        var dw = new DraftWriter(fw, keys);

        var termFacts = MakeFacts(null) with { TerminalKind = TerminalKind.WindowsTerminal };
        var plainScreen = $"{Rule}\n❯ 先跑测试\n{Rule}\n  status";
        var markerScreen = $"{Rule}\n❯ [Image #1]中文😀\n{Rule}\n  status";

        var plainHandle = new FakeInputFieldHandle(termFacts) { DirectScreen = (plainScreen, 60) };
        var plainDraft = WritingDraft.TryParseTerminalScreen(plainScreen, 60)!;
        var plainTarget = WritingDraft.FromMarkedText("Run tests");
        Assert.Equal(WriteResult.Refused, await dw.RewriteAsync(plainDraft, plainTarget, new InputField(plainHandle)));
        Assert.Equal(0, keys.CtrlUCount);
        Assert.Equal(0, keys.BackCount);

        var markerHandle = new FakeInputFieldHandle(termFacts) { DirectScreen = (markerScreen, 60) };
        var markerDraft = WritingDraft.TryParseTerminalScreen(markerScreen, 60)!;
        var markerTarget = markerDraft.ReplacingChinese(["English"]);
        Assert.Equal(WriteResult.Refused, await dw.RewriteAsync(markerDraft, markerTarget, new InputField(markerHandle)));
        Assert.Equal(0, keys.CtrlUCount);
        Assert.Equal(0, keys.BackCount);

        board.CanSnapshot = true;
        plainHandle.IsStillFocused = false;
        Assert.Equal(WriteResult.Refused, await dw.RewriteAsync(plainDraft, plainTarget, new InputField(plainHandle)));
        Assert.Equal(0, keys.CtrlUCount);
        Assert.Equal(0, keys.BackCount);

        plainHandle.IsStillFocused = true;
        plainHandle.DirectScreen = null;
        Assert.Null(await dw.ReadAsync(new InputField(plainHandle)));

        Assert.Equal(3, DraftWriter.CountTextElements("中文😀"));
        Assert.False(DraftWriter.HasAmbiguousCursorCluster("中文😀"));
        Assert.True(DraftWriter.HasAmbiguousCursorCluster("👨‍👩‍👧‍👦"));
    }

    [Fact]
    public void TriggerDecision_RoutesF8ToReplaceTextAndExcludesWritingSimulatedKeysFromKernelHotKeys()
    {
        var bindings = TriggerBindingSet.From(TriggerKeys.Default);
        var focus = new FocusSnapshot(IsEditableInput: true, IsImeComposing: false, IsElevatedTarget: false, ForegroundHwnd: 0x1000);
        var outcome = TriggerDecision.Decide(
            LogicalKeyChord.F8,
            bindings,
            () => focus,
            canReopenLastCapture: false);

        Assert.True(outcome.IsFire);
        Assert.Equal(TriggerActionKind.ReplaceText, outcome.ActionKind);

        Assert.True(VirtualKeyMapper.CanUseKernelHotKey(LogicalKeyChord.F8));
        Assert.False(VirtualKeyMapper.CanUseKernelHotKey(new LogicalKeyChord("V", Ctrl: true)));
        Assert.False(VirtualKeyMapper.CanUseKernelHotKey(new LogicalKeyChord("A", Ctrl: true)));
        Assert.False(VirtualKeyMapper.CanUseKernelHotKey(new LogicalKeyChord("E", Ctrl: true)));
        Assert.False(VirtualKeyMapper.CanUseKernelHotKey(new LogicalKeyChord("U", Ctrl: true)));
        Assert.False(VirtualKeyMapper.CanUseKernelHotKey(new LogicalKeyChord("Y", Ctrl: true)));
        Assert.False(VirtualKeyMapper.CanUseKernelHotKey(new LogicalKeyChord("V", Shift: true, Ctrl: true)));
        Assert.False(VirtualKeyMapper.CanUseKernelHotKey(new LogicalKeyChord("Insert", Shift: true)));
        Assert.False(VirtualKeyMapper.CanUseKernelHotKey(new LogicalKeyChord("Left")));
        Assert.False(VirtualKeyMapper.CanUseKernelHotKey(new LogicalKeyChord("Back")));
    }

    private sealed class RecordingKeySender : IWritingKeySender
    {
        public int CtrlUCount { get; private set; }
        public int BackCount { get; private set; }

        public bool AreHeldKeysReleased() => true;
        public void SendCtrlA() { }
        public void SendCtrlV() { }
        public void SendCtrlShiftV() { }
        public void SendShiftInsert() { }
        public void SendCtrlE() { }
        public void SendCtrlU(int repeat = 1) => CtrlUCount += repeat;
        public void SendCtrlY() { }
        public void SendKey(ushort vk, int repeat = 1)
        {
            if (vk == NativeMethods.VK_BACK) BackCount += repeat;
        }
    }

    private sealed class FakeInputFieldHandle(InputFieldFacts initialFacts) : IInputFieldHandle
    {
        public uint ProcessId => 42;
        public nint WindowHwnd => 0x10;
        public nint FocusHwnd => 0x100;
        public int[]? RuntimeId => [1, 2];
        public string AppName => "FakeApp";
        public InputFieldFacts Facts => CurrentFacts;
        public InputFieldFacts CurrentFacts { get; set; } = initialFacts;
        public bool IsStillFocused { get; set; } = true;
        public (string ScreenText, int? Columns)? DirectScreen { get; set; }
        public (int Start, int Length)? LastSelectedRange { get; private set; }

        public bool IsSameElement(IInputFieldHandle? other) => ReferenceEquals(this, other);
        public bool MatchesRecord(ReplacementRecord record) => record.ProcessId == ProcessId && record.Hwnd == FocusHwnd;
        public bool IsFrontmost() => true;
        public Task<bool> VerifyStillFocusedAsync(CancellationToken ct = default) => Task.FromResult(IsStillFocused);
        public Task<InputField?> RefreshCurrentAsync(CancellationToken ct = default) => Task.FromResult<InputField?>(new InputField(this));
        public Task<PixelRect?> GetAnchorRectAsync(CancellationToken ct = default) => Task.FromResult<PixelRect?>(new PixelRect(0, 0, 100, 20));
        public Task<PixelRect?> GetCaretRectAsync(CancellationToken ct = default) => Task.FromResult<PixelRect?>(new PixelRect(10, 10, 2, 16));
        public Task<bool> TrySelectRangeAsync(int start, int length, CancellationToken ct = default)
        {
            LastSelectedRange = (start, length);
            var val = CurrentFacts.Value ?? string.Empty;
            var sel = length > 0 && start >= 0 && start + length <= val.Length ? val.Substring(start, length) : string.Empty;
            CurrentFacts = CurrentFacts with { SelectedText = sel, SelectionStart = start, SelectionLength = length, HasSelectionInfo = true };
            return Task.FromResult(true);
        }

        public Task<bool> TrySelectAllViaPatternAsync(CancellationToken ct = default) => Task.FromResult(true);
        public Task<InputField?> TrySelectRunAsync(string run, int pieceIndex, CancellationToken ct = default) => Task.FromResult<InputField?>(null);
        public Task<(string ScreenText, int? Columns)?> TryReadTerminalScreenDirectAsync(CancellationToken ct = default) => Task.FromResult(DirectScreen);
    }

    private sealed class FakeOfferBoard : IPasteOfferBoard
    {
        private ClipboardSnapshot _snapshot = MakeTextSnapshot("old", 0);
        private uint _seq;
        private uint _offerSeq;
        private bool _owned;
        private long _nowMs;

        public bool CanSnapshot { get; set; } = true;
        public bool CanOffer { get; set; } = true;
        public bool MutatesBeforeFail { get; set; }
        public bool SimulateExternalCopyInsideOffer { get; set; }
        public bool IsReady { get; set; } = true;
        public long? LastReadAtMs { get; private set; }
        public uint LastReaderProcessId { get; private set; }
        public uint SequenceNumber => _seq;
        public bool IsOfferStillOwned => _owned && _seq == _offerSeq;
        public long? RestoredAfterMs { get; private set; }
        public long? ReportedLandingMs { get; private set; }
        public string? RestoredText => DecodeText(_snapshot);
        public string? LiveClipboardText { get; private set; } = "old";

        private static ClipboardSnapshot MakeTextSnapshot(string text, uint seq) =>
            new([new ClipboardFormatEntry(13, null, Encoding.Unicode.GetBytes(text + "\0"))], seq);

        private static string? DecodeText(ClipboardSnapshot snapshot)
        {
            var entry = snapshot.Entries.FirstOrDefault(e => e.FormatId == 13);
            return entry is null ? null : Encoding.Unicode.GetString(entry.Data).TrimEnd('\0');
        }

        public ClipboardSnapshot? TryCaptureSnapshot() => CanSnapshot ? _snapshot : null;

        public bool OfferText(string text, uint expectedSequenceNumber, out bool mutatedClipboard, uint targetProcessId = 0)
        {
            if (SimulateExternalCopyInsideOffer)
            {
                _seq++;
                LiveClipboardText = "external";
            }

            if (_seq != expectedSequenceNumber)
            {
                mutatedClipboard = false;
                return false;
            }

            if (!CanOffer)
            {
                if (MutatesBeforeFail)
                {
                    _seq++;
                    _owned = true;
                    _offerSeq = _seq;
                    LiveClipboardText = string.Empty;
                    mutatedClipboard = true;
                }
                else
                {
                    mutatedClipboard = false;
                }

                return false;
            }

            _seq++;
            _owned = true;
            _offerSeq = _seq;
            LiveClipboardText = text;
            LastReadAtMs = null;
            LastReaderProcessId = 0;
            mutatedClipboard = true;
            return true;
        }

        public bool TryRestoreOwnedSnapshot(ClipboardSnapshot snapshot)
        {
            if (!IsOfferStillOwned)
            {
                return false;
            }

            _snapshot = snapshot;
            LiveClipboardText = DecodeText(snapshot);
            _seq++;
            _owned = false;
            RestoredAfterMs = _nowMs;
            return true;
        }

        public void ClearOffer() => _owned = false;

        public void Dispose()
        {
        }

        public Task<WriteResult> RunPasteAsync(
            bool readable = false,
            int? readAtMs = null,
            int? landsAtMs = null,
            int? copyAtMs = null,
            uint targetPid = 1234,
            uint? readerPid = null,
            CancellationToken shutdownToken = default)
        {
            return FieldWriter.PostCoreAsync(
                text: "Hello",
                before: readable ? "你好" : null,
                readable: readable,
                targetProcessId: targetPid,
                board: this,
                isReady: () => Task.FromResult(IsReady),
                postPaste: () =>
                {
                    if (readAtMs == -1)
                    {
                        LastReadAtMs = -1;
                        LastReaderProcessId = readerPid ?? targetPid;
                        // WHY: Delayed rendering bumps sequence number on self-render while keeping ownership.
                        _seq++;
                        _offerSeq = _seq;
                    }
                },
                readValue: () => Task.FromResult<string?>(landsAtMs.HasValue && _nowMs >= landsAtMs.Value ? "Hello\n" : "你好"),
                onLanded: () => ReportedLandingMs ??= _nowMs,
                nowMsProvider: () => _nowMs,
                delayMsAsync: stepMs =>
                {
                    long before = _nowMs;
                    _nowMs += stepMs;
                    if (readAtMs is > 0 && before < readAtMs.Value && _nowMs >= readAtMs.Value)
                    {
                        LastReadAtMs = _nowMs;
                        LastReaderProcessId = readerPid ?? targetPid;
                        _seq++;
                        _offerSeq = _seq;
                    }

                    if (copyAtMs.HasValue && before < copyAtMs.Value && _nowMs >= copyAtMs.Value)
                    {
                        _seq++;
                        _owned = false;
                        LiveClipboardText = "user-new-copy";
                    }

                    return Task.CompletedTask;
                },
                shutdownToken: shutdownToken);
        }
    }
}
