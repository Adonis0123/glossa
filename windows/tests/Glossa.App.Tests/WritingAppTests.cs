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
        public void SendCtrlU(int repeat = 1) { }
        public void SendCtrlY() { }
        public void SendKey(ushort vk, int repeat = 1) { }
    }
}
