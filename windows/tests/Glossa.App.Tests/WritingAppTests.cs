using System.Net;
using System.Net.Http;
using System.Runtime.CompilerServices;
using System.Windows.Input;
using Glossa.App.Preview;
using Glossa.App.Services;
using Glossa.App.Theming;
using Glossa.App.ViewModels;
using Glossa.App.Views;
using Glossa.Capture;
using Glossa.Core;
using Glossa.Core.Generated;
using Glossa.Engines;
using Xunit;

namespace Glossa.App.Tests;

public sealed class WritingAppTests
{
    [Fact]
    public void WritingToast_PlacementCentersAboveAnchorFlipsBelowTopEdgeAndClampsHorizontally()
    {
        var workArea = new PixelRect(0, 0, 1920, 1040);

        var (xAbove, yAbove) = WritingToastWindow.ComputePhysicalPlacement(
            new PixelRect(800, 500, 400, 60),
            workArea,
            dpiScale: 1.0,
            windowWidthDip: 260,
            windowHeightDip: 56);
        Assert.InRange(xAbove, 860, 890);
        Assert.True(yAbove < 500);

        var (_, yBelow) = WritingToastWindow.ComputePhysicalPlacement(
            new PixelRect(800, 12, 400, 40),
            workArea,
            dpiScale: 1.0,
            windowWidthDip: 260,
            windowHeightDip: 56);
        Assert.True(yBelow >= 52 - 8);

        var (xClamped, _) = WritingToastWindow.ComputePhysicalPlacement(
            new PixelRect(1890, 500, 20, 40),
            workArea,
            dpiScale: 1.0,
            windowWidthDip: 260,
            windowHeightDip: 56);
        Assert.True(xClamped + 250 <= 1920);
    }

    [Fact]
    public void SettingsViewModel_ExposesWritingEngineAndReplaceShortcutSlot()
    {
        var settings = new Settings();
        var store = new InMemorySettingsPersistence(settings);
        var secrets = new InMemorySecretStore();
        secrets.SetSecret(SecretKeys.GeminiKey, "AIzaSyTestKey12345");
        var offline = new OfflineSetupViewModel(new StubOfflineModelCoordinator(isTranslationReady: true, isOcrReady: true));
        var vm = new SettingsViewModel(store, secrets, new StubStartupRegistration(), new AppUpdaterService(isStubMode: true), offline: offline, currentSettings: settings);

        Assert.Equal(0, vm.WritingEngineIndex);
        Assert.Equal(UIStrings.Settings.SameAsDefault, vm.WritingEngineDisplayNames[0]);

        Assert.True(vm.TrySelectWritingEngine(EngineKind.Gemini));
        Assert.Equal(EngineKind.Gemini, settings.Engines.Writing);
        Assert.True(vm.WritingEngineIndex > 0);

        Assert.False(vm.TrySelectWritingEngine(EngineKind.ApiKey));
        Assert.Equal(SettingsSection.Engines, vm.ActiveSection);
        Assert.Equal(EngineKind.ApiKey, vm.SelectedEngineForConfig);

        Assert.True(vm.TrySelectWritingEngine(null));
        Assert.Null(settings.Engines.Writing);
        Assert.Equal(0, vm.WritingEngineIndex);

        var replaceRow = Assert.Single(vm.ShortcutRows, r => r.SlotId == "replace");
        Assert.Equal(LogicalKeyChord.F8, replaceRow.Chord);

        vm.StartRecordingShortcut("replace");
        Assert.False(vm.RecordKeyPress(Key.F5, ModifierKeys.None));
        Assert.True(vm.HasShortcutError);

        Assert.True(vm.RecordKeyPress(Key.F9, ModifierKeys.None));
        Assert.Equal(new LogicalKeyChord("F9"), settings.Triggers.Replace);
    }

    [Fact]
    public void PopoverViewModel_PasteBackLifecycleSwitchesSubmitButtonAndFiresEvent()
    {
        var vm = new PopoverViewModel();
        string? pasted = null;
        vm.PasteBackRequested += text => pasted = text;

        vm.OpenEmptyDraft(targetLang: TargetLanguageRule.English, engine: EngineKind.ChatGpt, pasteTargetName: "Windows Terminal");
        Assert.True(vm.HasPasteTarget);
        Assert.Equal(UIStrings.Popover.PasteBackHelp, vm.EmptyDraftHint);
        Assert.False(vm.IsPasteBackReady);
        Assert.Equal(UIStrings.Popover.Submit, vm.SubmitLabel);

        vm.SourceText = "帮我跑测试";
        vm.DraftText = "帮我跑测试";
        vm.ResetTranslation("Please run the tests");
        vm.CompleteStream();

        Assert.True(vm.IsPasteBackReady);
        Assert.Equal(UIStrings.Popover.PasteBackInto("Windows Terminal"), vm.SubmitLabel);

        vm.SubmitDraft();
        Assert.Equal("Please run the tests", pasted);

        pasted = null;
        vm.SourceText = "先跑 /fix 再提交";
        vm.DraftText = "先跑 /fix 再提交";
        vm.ResetTranslation("Run the fix first then commit");
        vm.CompleteStream();
        vm.SubmitDraft();
        Assert.Null(pasted);
        Assert.Equal(UIStrings.Writing.ChangedCode, vm.PasteBackFailedNotice);

        vm.PasteBackFailedNotice = UIStrings.Popover.PasteBackFailed;
        Assert.True(vm.HasPasteBackFailedNotice);

        vm.DraftText = "帮我跑全部测试";
        Assert.False(vm.HasPasteBackFailedNotice);
        Assert.False(vm.IsPasteBackReady);
        Assert.Equal(UIStrings.Popover.Submit, vm.SubmitLabel);

        vm.BeginLookup(new SourceText("hello", LookupOrigin.Selection), EngineKind.OnDevice);
        Assert.False(vm.HasPasteTarget);
        Assert.Null(vm.PasteTargetName);
    }

    [Fact]
    public void PreviewScenes_NewWritingAndPasteBackScenesInstantiateCleanly()
    {
        string[] scenes =
        [
            "writing-working",
            "writing-replaced",
            "writing-restored",
            "writing-kept",
            "writing-hint",
            "popover-paste",
        ];

        StaTestRunner.Run(() =>
        {
            ThemeManager.Shared.Initialize(ColorThemeId.Indigo, AppearancePreference.Light, null, targetResources: null, hookSystemEvents: false);
            foreach (var scene in scenes)
            {
                var win = PreviewSceneFactory.CreateSceneWindow(scene);
                Assert.NotNull(win.Content);
                win.Close();
            }
        });
    }

    [Fact]
    public void InlineWriterCoordinator_SynchronousPopoverF8DoesNotJamSubsequentShortcuts()
    {
        StaTestRunner.Run(() =>
        {
            ThemeManager.Shared.Initialize(ColorThemeId.Indigo, AppearancePreference.Light, null, targetResources: null, hookSystemEvents: false);
            int f8Handled = 0;
            int composeOpened = 0;
            using var fw = new FieldWriter(new NoOpPasteBoard(), new NoOpKeys());
            var dw = new DraftWriter(fw, new NoOpKeys());
            using var coordinator = new InlineWriterCoordinator(
                dispatcher: System.Windows.Threading.Dispatcher.CurrentDispatcher,
                locator: new NullLocator(),
                fieldWriter: fw,
                draftWriter: dw,
                appClipboard: new StubAppClipboard(),
                getWritingEngine: () => EngineKind.OnDevice,
                setWritingEngine: _ => { },
                getReadyEngines: () => [EngineKind.OnDevice],
                createWritingTranslator: _ => throw new InvalidOperationException(),
                isPopoverActiveDraft: () => true,
                handlePopoverF8: () => { f8Handled++; return true; },
                openComposer: (_, _) => composeOpened++,
                hidePopover: () => { },
                showPopoverAgain: () => { },
                isPopoverFocused: () => true,
                openPopoverForSetup: (_, _, _) => { },
                openEngineSettings: () => { },
                onActiveCaptureChanged: _ => { });

            coordinator.Replace(new PhysicalPoint(10, 10));
            coordinator.Replace(new PhysicalPoint(10, 10));
            coordinator.ComposeAsync(new PhysicalPoint(10, 10), null).GetAwaiter().GetResult();

            Assert.Equal(2, f8Handled);
            Assert.Equal(1, composeOpened);
        });
    }

    [Fact]
    public void SafeHttp_RequestsHttp2ForLowerTranslationLatency()
    {
        using var client = SafeHttp.CreateClient();
        Assert.Equal(HttpVersion.Version20, client.DefaultRequestVersion);
        Assert.Equal(HttpVersionPolicy.RequestVersionOrLower, client.DefaultVersionPolicy);

        using var post = SafeHttp.CreateJsonPost(new Uri("https://generativelanguage.googleapis.com/v1beta/models/test"), "{}");
        Assert.Equal(HttpVersion.Version20, post.Version);
        Assert.Equal(HttpVersionPolicy.RequestVersionOrLower, post.VersionPolicy);
    }

    [Fact]
    public async Task InlineWriterCoordinator_TranslatesFallbackMultiPieceDraftConcurrentlyInOrder()
    {
        var maxConcurrent = 0;
        var active = 0;
        var gate = new object();
        var done = new TaskCompletionSource<IReadOnlyList<string>>(TaskCreationOptions.RunContinuationsAsynchronously);

        var tcs = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        StaTestRunner.Run(() =>
        {
            ThemeManager.Shared.Initialize(ColorThemeId.Indigo, AppearancePreference.Light, null, targetResources: null, hookSystemEvents: false);
            var draft = new WritingDraft(
            [
                WritingDraftPiece.Text("第一段"),
                WritingDraftPiece.Marker("[Image #1]"),
                WritingDraftPiece.Text("第二段"),
                WritingDraftPiece.Marker("[Image #2]"),
                WritingDraftPiece.Text("第三段"),
            ]);
            var handle = new MultiPieceRichHandle(draft, onAllReplaced: results => done.TrySetResult(results));
            var locator = new SingleFieldLocator(new InputField(handle));
            using var fw = new FieldWriter(new InstantBoardForAppTest(), new NoOpKeys());
            var dw = new DraftWriter(fw, new NoOpKeys());

            var engine = new ConcurrentTrackingEngine(
                onEnter: () =>
                {
                    lock (gate)
                    {
                        active++;
                        if (active > maxConcurrent) maxConcurrent = active;
                    }
                },
                onExit: () =>
                {
                    lock (gate)
                    {
                        active--;
                    }
                });

            using var coordinator = new InlineWriterCoordinator(
                dispatcher: System.Windows.Threading.Dispatcher.CurrentDispatcher,
                locator: locator,
                fieldWriter: fw,
                draftWriter: dw,
                appClipboard: new StubAppClipboard(),
                getWritingEngine: () => EngineKind.Gemini,
                setWritingEngine: _ => { },
                getReadyEngines: () => [EngineKind.Gemini],
                createWritingTranslator: _ => new Translator(engine),
                isPopoverActiveDraft: () => false,
                handlePopoverF8: () => false,
                openComposer: (_, _) => { },
                hidePopover: () => { },
                showPopoverAgain: () => { },
                isPopoverFocused: () => false,
                openPopoverForSetup: (_, _, _) => { },
                openEngineSettings: () => { },
                onActiveCaptureChanged: activeFlag =>
                {
                    if (!activeFlag)
                    {
                        tcs.TrySetResult();
                    }
                });

            coordinator.Replace(new PhysicalPoint(10, 10));
            var deadline = DateTime.UtcNow.AddSeconds(5);
            while (!tcs.Task.IsCompleted && DateTime.UtcNow < deadline)
            {
                var frame = new System.Windows.Threading.DispatcherFrame();
                System.Windows.Threading.Dispatcher.CurrentDispatcher.BeginInvoke(
                    System.Windows.Threading.DispatcherPriority.Background,
                    new Action(() => frame.Continue = false));
                System.Windows.Threading.Dispatcher.PushFrame(frame);
                Thread.Sleep(5);
            }
        });

        await tcs.Task.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.True(maxConcurrent >= 2, $"Expected concurrent piece translation (>=2), saw {maxConcurrent}");
        Assert.Equal(["EN:第三段", "EN:第二段", "EN:第一段"], await done.Task.WaitAsync(TimeSpan.FromSeconds(2)));
    }

    [Fact]
    public async Task InlineWriterCoordinator_KeepsClaudeCodeSerialAndCancelsQueuedCloudPiecesOnFirstFailure()
    {
        var serialLock = new SemaphoreSlim(1, 1);
        var claudeDone = new TaskCompletionSource<IReadOnlyList<string>>(TaskCreationOptions.RunContinuationsAsynchronously);
        var claudeFinished = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var claudeMaxConcurrent = 0;
        var claudeActive = 0;

        StaTestRunner.Run(() =>
        {
            ThemeManager.Shared.Initialize(ColorThemeId.Indigo, AppearancePreference.Light, null, targetResources: null, hookSystemEvents: false);
            var draft = new WritingDraft(
            [
                WritingDraftPiece.Text("第一段"),
                WritingDraftPiece.Marker("[Image #1]"),
                WritingDraftPiece.Text("第二段"),
                WritingDraftPiece.Marker("[Image #2]"),
                WritingDraftPiece.Text("第三段"),
            ]);
            var handle = new MultiPieceRichHandle(draft, onAllReplaced: results => claudeDone.TrySetResult(results));
            using var fw = new FieldWriter(new InstantBoardForAppTest(), new NoOpKeys());
            var dw = new DraftWriter(fw, new NoOpKeys());
            var serialEngine = new SerialLockedClaudeEngine(serialLock, () =>
            {
                var cur = Interlocked.Increment(ref claudeActive);
                int prev;
                do
                {
                    prev = Volatile.Read(ref claudeMaxConcurrent);
                } while (cur > prev && Interlocked.CompareExchange(ref claudeMaxConcurrent, cur, prev) != prev);
            }, () => Interlocked.Decrement(ref claudeActive));

            using var coordinator = new InlineWriterCoordinator(
                dispatcher: System.Windows.Threading.Dispatcher.CurrentDispatcher,
                locator: new SingleFieldLocator(new InputField(handle)),
                fieldWriter: fw,
                draftWriter: dw,
                appClipboard: new StubAppClipboard(),
                getWritingEngine: () => EngineKind.ClaudeCode,
                setWritingEngine: _ => { },
                getReadyEngines: () => [EngineKind.ClaudeCode],
                createWritingTranslator: _ => new Translator(serialEngine, noFallbackTimeout: TimeSpan.FromMilliseconds(160)),
                isPopoverActiveDraft: () => false,
                handlePopoverF8: () => false,
                openComposer: (_, _) => { },
                hidePopover: () => { },
                showPopoverAgain: () => { },
                isPopoverFocused: () => false,
                openPopoverForSetup: (_, _, _) => { },
                openEngineSettings: () => { },
                onActiveCaptureChanged: activeFlag => { if (!activeFlag) claudeFinished.TrySetResult(); });

            coordinator.Replace(new PhysicalPoint(10, 10));
            PumpUntil(claudeFinished.Task);
        });

        await claudeFinished.Task.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal(1, claudeMaxConcurrent);
        Assert.Equal(["EN:第三段", "EN:第二段", "EN:第一段"], await claudeDone.Task.WaitAsync(TimeSpan.FromSeconds(2)));

        var failStarted = 0;
        var failFinished = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        StaTestRunner.Run(() =>
        {
            ThemeManager.Shared.Initialize(ColorThemeId.Indigo, AppearancePreference.Light, null, targetResources: null, hookSystemEvents: false);
            var pieces = new List<WritingDraftPiece>();
            for (int i = 1; i <= 10; i++)
            {
                if (i > 1) pieces.Add(WritingDraftPiece.Marker($"[Image #{i - 1}]"));
                pieces.Add(WritingDraftPiece.Text($"段落{i}"));
            }

            var draft = new WritingDraft(pieces);
            var handle = new MultiPieceRichHandle(draft, onAllReplaced: _ => { });
            using var fw = new FieldWriter(new InstantBoardForAppTest(), new NoOpKeys());
            var dw = new DraftWriter(fw, new NoOpKeys());
            var failingEngine = new FailFastCloudEngine(() => Interlocked.Increment(ref failStarted));

            using var coordinator = new InlineWriterCoordinator(
                dispatcher: System.Windows.Threading.Dispatcher.CurrentDispatcher,
                locator: new SingleFieldLocator(new InputField(handle)),
                fieldWriter: fw,
                draftWriter: dw,
                appClipboard: new StubAppClipboard(),
                getWritingEngine: () => EngineKind.Gemini,
                setWritingEngine: _ => { },
                getReadyEngines: () => [EngineKind.Gemini],
                createWritingTranslator: _ => new Translator(failingEngine),
                isPopoverActiveDraft: () => false,
                handlePopoverF8: () => false,
                openComposer: (_, _) => { },
                hidePopover: () => { },
                showPopoverAgain: () => { },
                isPopoverFocused: () => false,
                openPopoverForSetup: (_, _, _) => { },
                openEngineSettings: () => { },
                onActiveCaptureChanged: activeFlag => { if (!activeFlag) failFinished.TrySetResult(); });

            coordinator.Replace(new PhysicalPoint(10, 10));
            PumpUntil(failFinished.Task);
        });

        await failFinished.Task.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.True(failStarted <= 4, $"Expected queued pieces to cancel on first failure, but {failStarted} pieces started.");
    }

    private static void PumpUntil(Task task)
    {
        var deadline = DateTime.UtcNow.AddSeconds(5);
        while (!task.IsCompleted && DateTime.UtcNow < deadline)
        {
            var frame = new System.Windows.Threading.DispatcherFrame();
            System.Windows.Threading.Dispatcher.CurrentDispatcher.BeginInvoke(
                System.Windows.Threading.DispatcherPriority.Background,
                new Action(() => frame.Continue = false));
            System.Windows.Threading.Dispatcher.PushFrame(frame);
            Thread.Sleep(5);
        }
    }

    private sealed class SerialLockedClaudeEngine(SemaphoreSlim gate, Action onEnter, Action onExit) : ITranslationEngine
    {
        public EngineKind Kind => EngineKind.ClaudeCode;
        public string DisplayName => "Claude Code";
        public bool IsConfigured => true;

        public async IAsyncEnumerable<string> TranslateAsync(
            TranslationRequest request,
            [EnumeratorCancellation] CancellationToken ct = default)
        {
            if (request.Text.Contains("[Image #", StringComparison.Ordinal))
            {
                yield return "broken without markers";
                yield break;
            }

            await gate.WaitAsync(ct).ConfigureAwait(false);
            onEnter();
            try
            {
                await Task.Delay(90, ct).ConfigureAwait(false);
                yield return "EN:" + request.Text;
            }
            finally
            {
                onExit();
                gate.Release();
            }
        }
    }

    private sealed class FailFastCloudEngine(Action onStartPiece) : ITranslationEngine
    {
        public EngineKind Kind => EngineKind.Gemini;
        public string DisplayName => "Gemini";
        public bool IsConfigured => true;

        public async IAsyncEnumerable<string> TranslateAsync(
            TranslationRequest request,
            [EnumeratorCancellation] CancellationToken ct = default)
        {
            if (request.Text.Contains("[Image #", StringComparison.Ordinal))
            {
                yield return "broken without markers";
                yield break;
            }

            onStartPiece();
            if (request.Text == "段落1")
            {
                throw new EngineException(EngineErrorKind.RateLimited, "Rate limit reached.");
            }

            await Task.Delay(400, ct).ConfigureAwait(false);
            yield return "EN:" + request.Text;
        }
    }

    private sealed class ConcurrentTrackingEngine(Action onEnter, Action onExit) : ITranslationEngine
    {
        public EngineKind Kind => EngineKind.Gemini;
        public string DisplayName => "Gemini";
        public bool IsConfigured => true;

        public async IAsyncEnumerable<string> TranslateAsync(
            TranslationRequest request,
            [EnumeratorCancellation] CancellationToken ct = default)
        {
            if (request.Text.Contains("[Image #", StringComparison.Ordinal))
            {
                // WHY: Force marked-text extraction to return null so the multi-piece concurrent fallback runs.
                yield return "broken without markers";
                yield break;
            }

            onEnter();
            try
            {
                await Task.Delay(80, ct).ConfigureAwait(false);
                yield return "EN:" + request.Text;
            }
            finally
            {
                onExit();
            }
        }
    }

    private sealed class SingleFieldLocator(InputField field) : IInputFieldLocator
    {
        public uint GetForegroundProcessId() => field.ProcessId;
        public Task<InputField?> GetFocusedAsync(uint? waitingForProcessId = null, CancellationToken ct = default) => Task.FromResult<InputField?>(field);
    }

    private sealed class InstantBoardForAppTest : IPasteOfferBoard
    {
        private uint _seq;
        private bool _owned;
        private readonly List<string> _offered = [];
        public IReadOnlyList<string> Offered => _offered;
        public uint SequenceNumber => _seq;
        public bool IsOfferStillOwned => _owned;
        public long? LastReadAtMs { get; private set; }
        public uint LastReaderProcessId => 42;
        public ClipboardSnapshot? TryCaptureSnapshot() => new([], _seq);
        public bool OfferText(string text, uint expectedSequenceNumber, out bool mutatedClipboard, uint targetProcessId = 0)
        {
            _seq++;
            _owned = true;
            _offered.Add(text);
            LastReadAtMs = Environment.TickCount64;
            mutatedClipboard = true;
            return true;
        }
        public bool TryRestoreOwnedSnapshot(ClipboardSnapshot snapshot) { _owned = false; return true; }
        public void ClearOffer() => _owned = false;
    }

    private sealed class MultiPieceRichHandle : IInputFieldHandle
    {
        private readonly Action<IReadOnlyList<string>> _onAllReplaced;
        private readonly List<string> _selectedRuns = [];
        private InputFieldFacts _facts;

        public MultiPieceRichHandle(WritingDraft draft, Action<IReadOnlyList<string>> onAllReplaced)
        {
            _onAllReplaced = onAllReplaced;
            _facts = new InputFieldFacts
            {
                ControlType = "ControlType.Edit",
                AcceptsText = true,
                Value = draft.Text,
                SelectedText = string.Empty,
                SelectionStart = 0,
                SelectionLength = 0,
                HasSelectionInfo = true,
                HasAttachments = true,
                Draft = draft,
            };
        }

        public uint ProcessId => 42;
        public nint WindowHwnd => 0x10;
        public nint FocusHwnd => 0x100;
        public int[]? RuntimeId => [1, 2];
        public string AppName => "FakeRich";
        public InputFieldFacts Facts => _facts;
        public bool IsSameElement(IInputFieldHandle? other) => ReferenceEquals(this, other);
        public bool MatchesRecord(ReplacementRecord record) => false;
        public bool IsFrontmost() => true;
        public Task<bool> VerifyStillFocusedAsync(CancellationToken ct = default) => Task.FromResult(true);
        public Task<InputField?> RefreshCurrentAsync(CancellationToken ct = default) => Task.FromResult<InputField?>(new InputField(this));
        public Task<string?> ReadCurrentValueAsync(CancellationToken ct = default) => Task.FromResult<string?>(_facts.Value);
        public Task<PixelRect?> GetAnchorRectAsync(CancellationToken ct = default) => Task.FromResult<PixelRect?>(new PixelRect(0, 0, 100, 20));
        public Task<PixelRect?> GetCaretRectAsync(CancellationToken ct = default) => Task.FromResult<PixelRect?>(null);
        public Task<bool> TrySelectRangeAsync(int start, int length, CancellationToken ct = default) => Task.FromResult(true);
        public Task<bool> TrySelectAllViaPatternAsync(CancellationToken ct = default) => Task.FromResult(true);
        public Task<(string ScreenText, int? Columns)?> TryReadTerminalScreenDirectAsync(CancellationToken ct = default) => Task.FromResult<(string, int?)?>(null);

        public Task<InputField?> TrySelectRunAsync(string run, int pieceIndex, CancellationToken ct = default)
        {
            var runHandle = new SingleRunHandle(this, run, replaced =>
            {
                _selectedRuns.Add(replaced);
                if (_selectedRuns.Count == 3)
                {
                    _onAllReplaced(_selectedRuns);
                }
            });
            return Task.FromResult<InputField?>(new InputField(runHandle));
        }

        private sealed class SingleRunHandle(MultiPieceRichHandle parent, string run, Action<string> onWritten) : IInputFieldHandle
        {
            private readonly string _run = run;
            private string _value = run;
            private bool _written;
            public uint ProcessId => parent.ProcessId;
            public nint WindowHwnd => parent.WindowHwnd;
            public nint FocusHwnd => parent.FocusHwnd;
            public int[]? RuntimeId => parent.RuntimeId;
            public string AppName => parent.AppName;
            public InputFieldFacts Facts => new()
            {
                ControlType = "ControlType.Edit",
                AcceptsText = true,
                Value = _value,
                SelectedText = _run,
                SelectionStart = 0,
                SelectionLength = _run.Length,
                HasSelectionInfo = true,
            };
            public bool IsSameElement(IInputFieldHandle? other) => ReferenceEquals(this, other);
            public bool MatchesRecord(ReplacementRecord record) => false;
            public bool IsFrontmost() => true;
            public Task<bool> VerifyStillFocusedAsync(CancellationToken ct = default) => Task.FromResult(true);
            public Task<InputField?> RefreshCurrentAsync(CancellationToken ct = default) => Task.FromResult<InputField?>(new InputField(this));
            public Task<string?> ReadCurrentValueAsync(CancellationToken ct = default)
            {
                if (!_written)
                {
                    _written = true;
                    _value = "EN:" + _run;
                    onWritten(_value);
                }

                return Task.FromResult<string?>(_value);
            }
            public Task<PixelRect?> GetAnchorRectAsync(CancellationToken ct = default) => Task.FromResult<PixelRect?>(new PixelRect(0, 0, 100, 20));
            public Task<PixelRect?> GetCaretRectAsync(CancellationToken ct = default) => Task.FromResult<PixelRect?>(null);
            public Task<bool> TrySelectRangeAsync(int start, int length, CancellationToken ct = default) => Task.FromResult(true);
            public Task<bool> TrySelectAllViaPatternAsync(CancellationToken ct = default) => Task.FromResult(true);
            public Task<InputField?> TrySelectRunAsync(string r, int pieceIndex, CancellationToken ct = default) => Task.FromResult<InputField?>(null);
            public Task<(string ScreenText, int? Columns)?> TryReadTerminalScreenDirectAsync(CancellationToken ct = default) => Task.FromResult<(string, int?)?>(null);
        }
    }

    private sealed class NullLocator : IInputFieldLocator
    {
        public uint GetForegroundProcessId() => 0;
        public Task<InputField?> GetFocusedAsync(uint? waitingForProcessId = null, CancellationToken ct = default) => Task.FromResult<InputField?>(null);
    }

    private sealed class NoOpPasteBoard : IPasteOfferBoard
    {
        public uint SequenceNumber => 0;
        public bool IsOfferStillOwned => false;
        public long? LastReadAtMs => null;
        public uint LastReaderProcessId => 0;
        public ClipboardSnapshot? TryCaptureSnapshot() => null;
        public bool OfferText(string text, uint expectedSequenceNumber, out bool mutatedClipboard, uint targetProcessId = 0) { mutatedClipboard = false; return false; }
        public bool TryRestoreOwnedSnapshot(ClipboardSnapshot snapshot) => false;
        public void ClearOffer() { }
    }

    private sealed class NoOpKeys : IWritingKeySender
    {
        public bool AreHeldKeysReleased() => true;
        public void SendCtrlA() { }
        public void SendCtrlV() { }
        public void SendCtrlShiftV() { }
        public void SendShiftInsert() { }
        public void SendCtrlE() { }
        public void SendCtrlK(int repeat = 1) { }
        public void SendCtrlU(int repeat = 1) { }
        public void SendCtrlY() { }
        public void SendKey(ushort vk, int repeat = 1) { }
    }
}
