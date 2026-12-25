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

        var fast = new FakeOfferBoard();
        Assert.Equal(WriteResult.Written, await fast.RunPasteAsync(readable: true, readAtMs: 8, landsAtMs: 10));
        Assert.NotNull(fast.ReportedLandingMs);
        Assert.InRange(fast.ReportedLandingMs!.Value, 10, 16);

        var late = new FakeOfferBoard();
        Assert.Equal(WriteResult.Written, await late.RunPasteAsync(readable: true, readAtMs: 275, landsAtMs: 290));
        Assert.NotNull(late.ReportedLandingMs);
        Assert.InRange(late.ReportedLandingMs!.Value, 290, 298);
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
        var dw = new DraftWriter(fw, keys, () => new FakeAbortMonitor());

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

        var touchedMonitor = new FakeAbortMonitor { IsUntouched = false };
        var touchedDw = new DraftWriter(fw, keys, () => touchedMonitor);
        plainHandle.DirectScreen = (plainScreen, 60);
        Assert.Equal(WriteResult.Refused, await touchedDw.RewriteAsync(plainDraft, plainTarget, new InputField(plainHandle)));
        Assert.Equal(0, keys.CtrlUCount);
    }

    [Fact]
    public async Task DraftWriter_ExpandsFoldedLongClaudePasteInTwoPastes()
    {
        var keys = new RecordingKeySender();
        var board = new InstantOfferBoard();
        using var fw = new FieldWriter(board, keys);
        var dw = new DraftWriter(fw, keys, () => new FakeAbortMonitor());

        var termFacts = MakeFacts(null) with { TerminalKind = TerminalKind.WindowsTerminal };
        var oldScreen = $"{Rule}\n❯ 第一行\n  第二行\n  第三行\n  第四行\n  第五行\n  第六行\n{Rule}\n  status";
        var oldDraft = WritingDraft.TryParseTerminalScreen(oldScreen, 60)!;
        var longEnglish = "Line 1\nLine 2\nLine 3\nLine 4\nLine 5\nLine 6\nLine 7";
        var newDraft = WritingDraft.FromMarkedText(longEnglish);
        Assert.True(newDraft.PasteParts.Count > 2);

        var foldedScreen = $"{Rule}\n❯ [Pasted text #1 +6 lines]\n{Rule}\n  paste again to expand";
        var expandedScreen = $"{Rule}\n❯ Line 1\n  Line 2\n  Line 3\n  Line 4\n  Line 5\n  Line 6\n  Line 7\n{Rule}\n  status";

        var handle = new FakeInputFieldHandle(termFacts)
        {
            DirectScreenProvider = () => board.OfferCount switch
            {
                0 => (oldScreen, 60),
                1 => (foldedScreen, 60),
                _ => (expandedScreen, 60),
            },
        };

        var result = await dw.RewriteAsync(oldDraft, newDraft, new InputField(handle));
        Assert.Equal(WriteResult.Written, result);
        Assert.Equal(2, board.OfferCount);
    }

    [Fact]
    public async Task DraftWriter_StopsPastingOnLateUserInputReturnsFailedAfterPartialClearAndProtectsMarkersOnFailedExpand()
    {
        var termFacts = MakeFacts(null) with { TerminalKind = TerminalKind.WindowsTerminal };
        var twoLineScreen = $"{Rule}\n❯ 第一行\n  第二行\n{Rule}\n  status";
        var twoLineDraft = WritingDraft.TryParseTerminalScreen(twoLineScreen, 60)!;
        var twoLineTarget = WritingDraft.FromMarkedText("Line one\nLine two");

        var lateMonitor = new FakeAbortMonitor();
        var lateBoard = new InstantOfferBoard();
        var lateKeys = new RecordingKeySender
        {
            OnCtrlU = total =>
            {
                if (total >= twoLineDraft.RowPresses)
                {
                    lateMonitor.IsUntouched = false;
                }
            },
        };
        using var lateFw = new FieldWriter(lateBoard, lateKeys);
        var lateDw = new DraftWriter(lateFw, lateKeys, () => lateMonitor);
        var lateHandle = new FakeInputFieldHandle(termFacts) { DirectScreen = (twoLineScreen, 60) };
        Assert.Equal(WriteResult.Failed, await lateDw.RewriteAsync(twoLineDraft, twoLineTarget, new InputField(lateHandle)));
        Assert.Equal(0, lateBoard.OfferCount);

        var partialMonitor = new FakeAbortMonitor();
        var partialBoard = new InstantOfferBoard();
        var partialKeys = new RecordingKeySender
        {
            OnCtrlU = total =>
            {
                if (total >= 4)
                {
                    partialMonitor.IsUntouched = false;
                }
            },
        };
        using var partialFw = new FieldWriter(partialBoard, partialKeys);
        var partialDw = new DraftWriter(partialFw, partialKeys, () => partialMonitor);
        var partialHandle = new FakeInputFieldHandle(termFacts) { DirectScreen = (twoLineScreen, 60) };
        Assert.Equal(WriteResult.Failed, await partialDw.RewriteAsync(twoLineDraft, twoLineTarget, new InputField(partialHandle)));
        Assert.True(partialKeys.CtrlUCount > 0 && partialKeys.CtrlUCount < twoLineDraft.RowPresses);
        Assert.Equal(0, partialBoard.OfferCount);

        var longScreen = $"{Rule}\n❯ 第一行\n  第二行\n  第三行\n  第四行\n  第五行\n  第六行\n{Rule}\n  status";
        var longDraft = WritingDraft.TryParseTerminalScreen(longScreen, 60)!;
        var longTarget = WritingDraft.FromMarkedText("Line 1\nLine 2\nLine 3\nLine 4\nLine 5\nLine 6\nLine 7");
        var stuckFolded = $"{Rule}\n❯ [Pasted text #1 +6 lines]\n{Rule}\n  status";
        var stuckBoard = new InstantOfferBoard();
        var stuckKeys = new RecordingKeySender();
        using var stuckFw = new FieldWriter(stuckBoard, stuckKeys);
        var stuckDw = new DraftWriter(stuckFw, stuckKeys, () => new FakeAbortMonitor());
        var stuckHandle = new FakeInputFieldHandle(termFacts)
        {
            DirectScreenProvider = () => stuckBoard.OfferCount == 0 ? (longScreen, 60) : (stuckFolded, 60),
        };
        Assert.NotEqual(WriteResult.Written, await stuckDw.RewriteAsync(longDraft, longTarget, new InputField(stuckHandle)));

        var imageOnly = $"{Rule}\n❯ [Image #1]\n{Rule}\n  status";
        var imgBoard = new InstantOfferBoard();
        var imgKeys = new RecordingKeySender();
        using var imgFw = new FieldWriter(imgBoard, imgKeys);
        var imgDw = new DraftWriter(imgFw, imgKeys, () => new FakeAbortMonitor());
        var imgHandle = new FakeInputFieldHandle(termFacts)
        {
            DirectScreenProvider = () => imgBoard.OfferCount == 0 ? (longScreen, 60) : (imageOnly, 60),
        };
        Assert.Equal(WriteResult.Failed, await imgDw.RewriteAsync(longDraft, longTarget, new InputField(imgHandle)));
        Assert.Equal(longDraft.RowPresses, imgKeys.CtrlUCount);

        var dupScreen = $"{Rule}\n❯ Line 1\n  Line 2\n  Line 3\n  Line 4\n  Line 5\n  Line 6\n  Line 7\n  Line 1\n  Line 2\n  Line 3\n  Line 4\n  Line 5\n  Line 6\n  Line 7\n{Rule}\n  status";
        var dupBoard = new InstantOfferBoard();
        var dupKeys = new RecordingKeySender();
        using var dupFw = new FieldWriter(dupBoard, dupKeys);
        var dupDw = new DraftWriter(dupFw, dupKeys, () => new FakeAbortMonitor());
        var dupHandle = new FakeInputFieldHandle(termFacts)
        {
            DirectScreenProvider = () => dupBoard.OfferCount switch
            {
                0 => (longScreen, 60),
                1 => (stuckFolded, 60),
                _ => (dupScreen, 60),
            },
        };
        Assert.NotEqual(WriteResult.Written, await dupDw.RewriteAsync(longDraft, longTarget, new InputField(dupHandle)));

        var raceMonitor = new FakeAbortMonitor();
        var raceBoard = new InstantOfferBoard { OnOfferText = () => raceMonitor.IsUntouched = false };
        var raceKeys = new RecordingKeySender();
        using var raceFw = new FieldWriter(raceBoard, raceKeys);
        var raceDw = new DraftWriter(raceFw, raceKeys, () => raceMonitor);
        var raceHandle = new FakeInputFieldHandle(termFacts) { DirectScreen = (twoLineScreen, 60) };
        Assert.Equal(WriteResult.Failed, await raceDw.RewriteAsync(twoLineDraft, twoLineTarget, new InputField(raceHandle)));
        Assert.Equal(0, raceKeys.PasteKeyCount);

        var verifyRaceMonitor = new FakeAbortMonitor();
        var verifyRaceBoard = new InstantOfferBoard();
        var verifyRaceKeys = new RecordingKeySender();
        using var verifyRaceFw = new FieldWriter(verifyRaceBoard, verifyRaceKeys);
        var verifyRaceDw = new DraftWriter(verifyRaceFw, verifyRaceKeys, () => verifyRaceMonitor);
        var verifyAfterMove = 0;
        var verifyRaceHandle = new FakeInputFieldHandle(termFacts)
        {
            DirectScreen = (twoLineScreen, 60),
            OnVerifyStillFocused = () =>
            {
                // WHY: Trigger user input inside PressCtrlUAsync's VerifyStillFocusedAsync await right before the first Ctrl+U key.
                if (verifyRaceKeys.CtrlECount == twoLineDraft.RowPresses + 1 && ++verifyAfterMove == 2)
                {
                    verifyRaceMonitor.IsUntouched = false;
                }
            },
        };
        Assert.Equal(WriteResult.Refused, await verifyRaceDw.RewriteAsync(twoLineDraft, twoLineTarget, new InputField(verifyRaceHandle)));
        Assert.Equal(2, verifyAfterMove);
        Assert.Equal(0, verifyRaceKeys.CtrlUCount);
        Assert.Equal(0, verifyRaceKeys.CtrlKCount);
        Assert.Equal(0, verifyRaceKeys.BackCount);
        Assert.Equal(0, verifyRaceKeys.DeleteCount);
    }

    [Fact]
    public async Task InputFieldAndFieldWriter_PreserveLongDocTruncationCrlfSelectionNewAttachmentsFocusCheckAndHookGuard()
    {
        var truncatedSel = Win32InputFieldLocator.ComputeWin32EditSelection(
            new string('a', InputField.MaxReadCharacters),
            isValueTruncated: true,
            emStart: 17000,
            emEnd: 17005);
        Assert.True(truncatedSel.IsSelectionTruncated);
        Assert.False(truncatedSel.HasSelectionInfo);
        var truncatedHandle = new FakeInputFieldHandle(MakeFacts("doc") with
        {
            IsValueTruncated = true,
            IsSelectionTruncated = truncatedSel.IsSelectionTruncated,
            HasSelectionInfo = truncatedSel.HasSelectionInfo,
            SelectedText = truncatedSel.SelectedText,
        });
        Assert.False(await new InputField(truncatedHandle).IsReadyForPasteAsync());

        Assert.True(Win32InputFieldLocator.TryNormalizeWin32EditSelectionBounds(66000u, 66005u, out int wideStart, out int wideEnd));
        Assert.Equal((66000, 66005), (wideStart, wideEnd));
        Assert.False(Win32InputFieldLocator.TryNormalizeWin32EditSelectionBounds(uint.MaxValue, uint.MaxValue, out _, out _));

        var doc70k = new string('a', 66000) + "你好世界!" + new string('b', 3995);
        var selPast65k = Win32InputFieldLocator.ComputeWin32EditSelection(doc70k, isValueTruncated: false, wideStart, wideEnd);
        Assert.True(selPast65k.HasSelectionInfo);
        Assert.Equal("你好世界!", selPast65k.SelectedText);
        var pasteGuardHandle = new FakeInputFieldHandle(MakeFacts(doc70k, selectedText: "", selectionStart: 0, selectionLength: 0));
        var pasteGuardField = new InputField(pasteGuardHandle);
        pasteGuardHandle.NextRefreshFacts = pasteGuardHandle.CurrentFacts with
        {
            SelectedText = selPast65k.SelectedText,
            SelectionStart = selPast65k.SelectionStart,
            SelectionLength = selPast65k.SelectionLength,
            HasSelectionInfo = selPast65k.HasSelectionInfo,
            IsSelectionTruncated = selPast65k.IsSelectionTruncated,
        };
        Assert.False(await pasteGuardField.IsReadyForPasteAsync());

        var clipMgrLongBoard = new FakeOfferBoard();
        Assert.Equal(
            WriteResult.Failed,
            await clipMgrLongBoard.RunPasteAsync(readable: true, readAtMs: 50, landsAtMs: null, readerPid: 9999, targetPid: 42));

        var longDocInstantBoard = new InstantOfferBoard { ReaderProcessId = 9999 };
        var longDocKeys = new RecordingKeySender();
        using var longDocFw = new FieldWriter(longDocInstantBoard, longDocKeys);
        var longDocFacts = MakeFacts(new string('a', InputField.MaxReadCharacters), selectedText: "你好", selectionStart: null, selectionLength: 2) with
        {
            IsValueTruncated = true,
        };
        var longDocHandle = new FakeInputFieldHandle(longDocFacts)
        {
            CaretWindowProvider = () => "...上下文你好上下文...",
        };
        Assert.Equal(WriteResult.Failed, await longDocFw.ReplaceAsync("Hello", new InputField(longDocHandle), wholeField: false));

        var collapsedWindowBoard = new InstantOfferBoard { ReaderProcessId = 9999 };
        var collapsedWindowKeys = new RecordingKeySender();
        using var collapsedWindowFw = new FieldWriter(collapsedWindowBoard, collapsedWindowKeys);
        var collapsedWindowHandle = new FakeInputFieldHandle(longDocFacts)
        {
            // WHY: Simulate collapsing "你好" next to existing "Hello" without pasting (window shifts/shrinks, Hello count stays 1).
            CaretWindowProvider = () => collapsedWindowKeys.PasteKeyCount > 0 ? "..Hello你好上下文..." : "...Hello你好上下文...",
        };
        Assert.Equal(WriteResult.Failed, await collapsedWindowFw.ReplaceAsync("Hello", new InputField(collapsedWindowHandle), wholeField: false));

        var pastedLongBoard = new InstantOfferBoard { ReaderProcessId = 42 };
        var pastedLongKeys = new RecordingKeySender();
        using var pastedLongFw = new FieldWriter(pastedLongBoard, pastedLongKeys);
        var pastedLongHandle = new FakeInputFieldHandle(longDocFacts)
        {
            CaretWindowProvider = () => pastedLongKeys.PasteKeyCount > 0 ? "...HelloHello上下文..." : "...Hello你好上下文...",
        };
        Assert.Equal(WriteResult.Written, await pastedLongFw.ReplaceAsync("Hello", new InputField(pastedLongHandle), wholeField: false));

        var longTranslation = new string('E', 9000);
        int? observedLookback = null;
        var longTrBoard = new InstantOfferBoard { ReaderProcessId = 42 };
        var longTrKeys = new RecordingKeySender();
        using var longTrFw = new FieldWriter(longTrBoard, longTrKeys);
        var longTrHandle = new FakeInputFieldHandle(longDocFacts)
        {
            CaretWindowProviderWithLookback = lb =>
            {
                observedLookback = lb;
                return longTrKeys.PasteKeyCount > 0 ? $"...{longTranslation}..." : "...你好...";
            },
        };
        Assert.Equal(WriteResult.Written, await longTrFw.ReplaceAsync(longTranslation, new InputField(longTrHandle), wholeField: false));
        Assert.True(observedLookback >= longTranslation.Length);

        var doc18k = new string('x', 200) + "你好" + new string('y', 3298) + "你好" + new string('z', 14498);
        Assert.Equal(200, Win32InputFieldLocator.TryComputeTextPatternSelectionStart(doc18k[..200]));
        Assert.Equal(3500, Win32InputFieldLocator.TryComputeTextPatternSelectionStart(doc18k[..3500]));
        Assert.Null(Win32InputFieldLocator.TryComputeTextPatternSelectionStart(doc18k[..(InputField.MaxReadCharacters + 1)]));
        bool hasSel18k = true;
        bool truncSel18k = false;
        int? start18k = null;
        int? len18k = 2;
        string? text18k = "你好";
        Win32InputFieldLocator.ResolveClassicEditSelection(
            focusHwnd: 0,
            isPlainEdit: true,
            rawValueFromPattern: doc18k,
            fallbackNormalizedValue: doc18k[..InputField.MaxReadCharacters],
            isValueTruncated: true,
            emStart: 200,
            emEnd: 202,
            ref hasSel18k,
            ref truncSel18k,
            ref start18k,
            ref len18k,
            ref text18k);
        Assert.Equal(200, start18k);

        var doc5k = new string('x', 200) + "你好" + new string('y', 3298) + "你好" + new string('z', 1498);
        var sel5kAt200 = Win32InputFieldLocator.ComputeWin32EditSelection(doc5k, isValueTruncated: false, emStart: 200, emEnd: 202);
        Assert.Equal(200, sel5kAt200.SelectionStart);
        var doc5kFacts = MakeFacts(doc5k, selectedText: "你好", selectionStart: 200, selectionLength: 2) with { IsClassicWin32Edit = true };
        var doc5kHandle = new FakeInputFieldHandle(doc5kFacts);
        var doc5kField = new InputField(doc5kHandle);
        doc5kHandle.NextRefreshFacts = doc5kFacts with
        {
            SelectionStart = sel5kAt200.SelectionStart,
            SelectionLength = sel5kAt200.SelectionLength,
            SelectedText = sel5kAt200.SelectedText,
        };
        Assert.True(await doc5kField.IsUnchangedAsync());
        doc5kHandle.NextRefreshFacts = doc5kFacts with { SelectionStart = 3500 };
        Assert.False(await doc5kField.IsUnchangedAsync());

        var crlfSel = Win32InputFieldLocator.ComputeWin32EditSelection("甲\r\n乙丙", isValueTruncated: false, emStart: 3, emEnd: 4);
        Assert.True(crlfSel.HasSelectionInfo);
        Assert.Equal("乙", crlfSel.SelectedText);
        Assert.Equal(2, crlfSel.SelectionStart);
        Assert.Equal(1, crlfSel.SelectionLength);

        const string rawMulti = "甲\r\nXYB丙";
        Assert.True(Win32InputFieldLocator.TryMapNormalizedRangeToRaw(rawMulti, isTruncated: false, normalizedStart: 4, normalizedLength: 1, out int rawStart, out int rawEnd));
        Assert.Equal("B", rawMulti[rawStart..rawEnd]);
        Assert.False(Win32InputFieldLocator.TryMapNormalizedRangeToRaw(null, isTruncated: false, normalizedStart: 4, normalizedLength: 1, out _, out _));
        Assert.False(Win32InputFieldLocator.TryMapNormalizedRangeToRaw(rawMulti, isTruncated: true, normalizedStart: 4, normalizedLength: 1, out _, out _));

        var attachKeys = new RecordingKeySender();
        var attachBoard = new InstantOfferBoard();
        using var attachFw = new FieldWriter(attachBoard, attachKeys);
        var attachHandle = new FakeInputFieldHandle(MakeFacts("你好"));
        var attachField = new InputField(attachHandle);
        attachHandle.NextRefreshFacts = MakeFacts("你好") with { HasAttachments = true };
        Assert.Equal(WriteResult.Refused, await attachFw.ReplaceAsync("Hello", attachField, wholeField: true));
        Assert.Equal(0, attachBoard.OfferCount);

        var focusKeys = new RecordingKeySender();
        var focusBoard = new InstantOfferBoard();
        using var focusFw = new FieldWriter(focusBoard, focusKeys);
        var classicFacts = MakeFacts("你好") with { IsClassicWin32Edit = true };
        var focusHandle = new FakeInputFieldHandle(classicFacts);
        var refreshCount = 0;
        focusHandle.OnSelectAllPattern = () => false;
        focusHandle.OnRefresh = () =>
        {
            // WHY: Simulate switching to a different edit box in the SAME process (IsFrontmost stays true, live control focus turns false).
            if (++refreshCount == 2)
            {
                focusHandle.IsStillFocused = false;
            }
        };
        Assert.Equal(WriteResult.Refused, await focusFw.ReplaceAsync("Hello", new InputField(focusHandle), wholeField: true));
        Assert.Equal(0, focusKeys.CtrlACount);

        var unhooked = new List<nint>();
        using var kbdFail = new Win32UserInputAbortMonitor(
            installHook: (_, _) => 0,
            removeHook: h => unhooked.Add(h));
        Assert.False(kbdFail.IsUntouched);

        using var mouseFail = new Win32UserInputAbortMonitor(
            installHook: (id, _) => id == NativeMethods.WH_KEYBOARD_LL ? new nint(101) : 0,
            removeHook: h => unhooked.Add(h));
        Assert.False(mouseFail.IsUntouched);
        Assert.Contains(new nint(101), unhooked);

        using var initGate = new ManualResetEventSlim(false);
        using var timeoutMon = new Win32UserInputAbortMonitor(
            installHook: (id, _) =>
            {
                initGate.Wait(TimeSpan.FromMilliseconds(200));
                return new nint(200 + id);
            },
            removeHook: h => unhooked.Add(h),
            readyTimeoutMs: 15);
        Assert.False(timeoutMon.IsUntouched);
        initGate.Set();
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
        Assert.False(VirtualKeyMapper.CanUseKernelHotKey(new LogicalKeyChord("K", Ctrl: true)));
        Assert.False(VirtualKeyMapper.CanUseKernelHotKey(new LogicalKeyChord("U", Ctrl: true)));
        Assert.False(VirtualKeyMapper.CanUseKernelHotKey(new LogicalKeyChord("Y", Ctrl: true)));
        Assert.False(VirtualKeyMapper.CanUseKernelHotKey(new LogicalKeyChord("V", Shift: true, Ctrl: true)));
        Assert.False(VirtualKeyMapper.CanUseKernelHotKey(new LogicalKeyChord("Insert", Shift: true)));
        Assert.False(VirtualKeyMapper.CanUseKernelHotKey(new LogicalKeyChord("Left")));
        Assert.False(VirtualKeyMapper.CanUseKernelHotKey(new LogicalKeyChord("Back")));
    }

    private sealed class FakeAbortMonitor : IUserInputAbortMonitor
    {
        public bool IsUntouched { get; set; } = true;
        public void Dispose() { }
    }

    private sealed class InstantOfferBoard : IPasteOfferBoard
    {
        private uint _seq;
        private bool _owned;
        public int OfferCount { get; private set; }
        public Action? OnOfferText { get; set; }
        public uint SequenceNumber => _seq;
        public bool IsOfferStillOwned => _owned;
        public long? LastReadAtMs { get; private set; }
        public uint ReaderProcessId { get; set; } = 42;
        public uint LastReaderProcessId => ReaderProcessId;

        public ClipboardSnapshot? TryCaptureSnapshot() => new([], _seq);

        public bool OfferText(string text, uint expectedSequenceNumber, out bool mutatedClipboard, uint targetProcessId = 0)
        {
            _seq++;
            _owned = true;
            OfferCount++;
            LastReadAtMs = Environment.TickCount64;
            mutatedClipboard = true;
            OnOfferText?.Invoke();
            return true;
        }

        public bool TryRestoreOwnedSnapshot(ClipboardSnapshot snapshot)
        {
            _owned = false;
            return true;
        }

        public void ClearOffer() => _owned = false;
    }

    private sealed class RecordingKeySender : IWritingKeySender
    {
        public int CtrlACount { get; private set; }
        public int CtrlECount { get; private set; }
        public int CtrlUCount { get; private set; }
        public int CtrlKCount { get; private set; }
        public int PasteKeyCount { get; private set; }
        public int BackCount { get; private set; }
        public int DeleteCount { get; private set; }
        public Action<int>? OnCtrlU { get; set; }

        public bool AreHeldKeysReleased() => true;
        public void SendCtrlA() => CtrlACount++;
        public void SendCtrlV() => PasteKeyCount++;
        public void SendCtrlShiftV() => PasteKeyCount++;
        public void SendShiftInsert() => PasteKeyCount++;
        public void SendCtrlE() => CtrlECount++;
        public void SendCtrlK(int repeat = 1) => CtrlKCount += repeat;
        public void SendCtrlU(int repeat = 1)
        {
            CtrlUCount += repeat;
            OnCtrlU?.Invoke(CtrlUCount);
        }
        public void SendCtrlY() { }
        public void SendKey(ushort vk, int repeat = 1)
        {
            if (vk == NativeMethods.VK_BACK) BackCount += repeat;
            if (vk == NativeMethods.VK_DELETE) DeleteCount += repeat;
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
        public InputFieldFacts? NextRefreshFacts { get; set; }
        public bool IsStillFocused { get; set; } = true;
        public bool IsFrontmostValue { get; set; } = true;
        public Func<bool>? OnSelectAllPattern { get; set; }
        public Action? OnRefresh { get; set; }
        public Action? OnVerifyStillFocused { get; set; }
        public (string ScreenText, int? Columns)? DirectScreen { get; set; }
        public Func<(string ScreenText, int? Columns)?>? DirectScreenProvider { get; set; }
        public Func<string?>? CaretWindowProvider { get; set; }
        public Func<int, string?>? CaretWindowProviderWithLookback { get; set; }
        public (int Start, int Length)? LastSelectedRange { get; private set; }

        public bool IsSameElement(IInputFieldHandle? other) => ReferenceEquals(this, other);
        public bool MatchesRecord(ReplacementRecord record) => record.ProcessId == ProcessId && record.Hwnd == FocusHwnd;
        public bool IsFrontmost() => IsFrontmostValue;
        public Task<bool> VerifyStillFocusedAsync(CancellationToken ct = default)
        {
            OnVerifyStillFocused?.Invoke();
            return Task.FromResult(IsStillFocused);
        }

        public Task<InputField?> RefreshCurrentAsync(CancellationToken ct = default)
        {
            OnRefresh?.Invoke();
            if (NextRefreshFacts is { } next)
            {
                return Task.FromResult<InputField?>(new InputField(new FakeInputFieldHandle(next)
                {
                    IsStillFocused = IsStillFocused,
                    IsFrontmostValue = IsFrontmostValue,
                }));
            }

            return Task.FromResult<InputField?>(new InputField(this));
        }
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

        public Task<bool> TrySelectAllViaPatternAsync(CancellationToken ct = default) =>
            Task.FromResult(OnSelectAllPattern is not null ? OnSelectAllPattern() : true);
        public Task<InputField?> TrySelectRunAsync(string run, int pieceIndex, CancellationToken ct = default) => Task.FromResult<InputField?>(null);
        public Task<(string ScreenText, int? Columns)?> TryReadTerminalScreenDirectAsync(CancellationToken ct = default) =>
            Task.FromResult(DirectScreenProvider is not null ? DirectScreenProvider() : DirectScreen);
        public Task<string?> ReadCaretWindowAsync(int lookbackChars, CancellationToken ct = default) =>
            Task.FromResult(CaretWindowProviderWithLookback is not null
                ? CaretWindowProviderWithLookback(lookbackChars)
                : CaretWindowProvider?.Invoke());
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
