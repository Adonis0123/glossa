using System.Net.Http;
using System.Windows;
using Glossa.App.Imaging;
using Glossa.App.Services;
using Glossa.App.ViewModels;
using Glossa.App.Views;
using Glossa.Core;
using Glossa.Core.Generated;
using Glossa.Engines;

namespace Glossa.App.Preview;

public static class PreviewSceneFactory
{
    public const string SampleHoverSentence = "Can I book a window seat?";
    public const string SampleHoverWord = "book";
    public const string SampleHoverTranslation = "我可以预订靠窗的座位吗？";
    public const string SampleHoverMeaning = "预订";

    public static Window CreateSceneWindow(
        string scene,
        IAppClipboard? clipboard = null,
        ISecretStore? secrets = null,
        ISettingsPersistence? settingsPersistence = null)
    {
        var normalized = scene.Trim().ToLowerInvariant();
        var clip = clipboard ?? new StubAppClipboard(SampleFixtures.CreatePracticeTicket().Bitmap);
        var secretStore = secrets ?? new InMemorySecretStore();
        var initialSettings = new Settings
        {
            Theme = Theming.ThemeManager.Shared.CurrentTheme,
            InterfaceLanguage = UIStrings.IsChinese
                ? InterfaceLanguageMode.SimplifiedChinese
                : InterfaceLanguageMode.English
        };
        var persistence = settingsPersistence ?? new InMemorySettingsPersistence(initialSettings);
        var startup = new StubStartupRegistration();
        var updater = new AppUpdaterService(isStubMode: true);

        SettingsWindow SettingsScene(SettingsSection section) =>
            CreateSettings(persistence, secretStore, startup, updater, section, clip);

        Window root = normalized switch
        {
            "popover-hover" => CreatePopoverHover(clip),
            "popover-draft" => CreatePopoverDraft(clip),
            "popover-paste" => CreatePopoverPasteBack(clip),
            "popover-fallback" => CreatePopoverFallback(clip),
            "popover-error" => CreatePopoverError(clip, offline =>
                CreateOnboarding(clip, initialSettings, persistence, secretStore, startup, updater, offline)),
            "writing-working" => CreateWritingToast(clip, WritingToastState.Working),
            "writing-replaced" => CreateWritingToast(clip, WritingToastState.Replaced(
                EngineKind.ChatGpt,
                [EngineKind.ChatGpt, EngineKind.ClaudeCode, EngineKind.Gemini, EngineKind.OnDevice])),
            "writing-restored" => CreateWritingToast(clip, WritingToastState.Restored),
            "writing-kept" => CreateWritingToast(clip, WritingToastState.Kept(
                UIStrings.Writing.NotTaken,
                WritingToastCopyKind.Original,
                "帮我把登录超时改成 30 秒，别动现有的重试逻辑。")),
            "writing-hint" => CreateWritingToast(clip, WritingToastState.Hint(UIStrings.Writing.ElevatedField)),
            "image-translate" => CreateImageWorkspace(clip, ImageCaptureMode.ImageTranslate),
            "capture-text" => CreateImageWorkspace(clip, ImageCaptureMode.CaptureText),
            "tray-menu" or "tray-menu-ready" => CreateTrayMenu(normalized == "tray-menu-ready", clip),
            "right-click-bar" => CreateRightClickBar(),
            "region-picker" => CreateRegionPicker(),
            "settings-general" => SettingsScene(SettingsSection.General),
            "settings-shortcuts" => SettingsScene(SettingsSection.Shortcuts),
            "settings-screenshots" => SettingsScene(SettingsSection.Screenshots),
            "settings-engines" => SettingsScene(SettingsSection.Engines),
            "settings-engines-gemini" => CreateEngineSettingsPreview(persistence, secretStore, startup, updater, clip, EngineKind.Gemini),
            "settings-engines-chatgpt" => CreateEngineSettingsPreview(persistence, secretStore, startup, updater, clip, EngineKind.ChatGpt),
            "settings-engines-apikey" => CreateEngineSettingsPreview(persistence, secretStore, startup, updater, clip, EngineKind.ApiKey),
            "settings-engines-claude" => CreateEngineSettingsPreview(persistence, secretStore, startup, updater, clip, EngineKind.ClaudeCode),
            "settings-privacy" => SettingsScene(SettingsSection.Privacy),
            "settings-read-aloud" => SettingsScene(SettingsSection.ReadAloud),
            "settings-updates" => SettingsScene(SettingsSection.Updates),
            _ when normalized.StartsWith("onboarding", StringComparison.Ordinal) && CliOptions.SupportedScenes.Contains(normalized)
                => CreateOnboarding(clip, initialSettings, persistence, secretStore, startup, updater, PreviewOfflineSetup(normalized)),
            _ => throw new ArgumentException($"Unsupported preview scene '{scene}'.", nameof(scene))
        };
        if (root is OnboardingWindow guide)
        {
            // WHY: Previews have no tray session to own a paused mock download.
            root.Closed += (_, _) => guide.ViewModel.Offline.Dispose();
        }
        return root;
    }

    private static TrayMenuWindow CreateTrayMenu(bool ready, IAppClipboard clipboard)
    {
        var menu = new TrayMenuWindow();
        var state = new TrayMenuState(new TriggerKeys(), ready, ready, ready);

        void Open(string scene)
        {
            var child = CreateSceneWindow(scene, clipboard);
            child.Closed += (_, _) => menu.Show();
            child.Show();
        }

        void Populate() => menu.Populate(state, new TrayMenuActions(
            () => Open("popover-draft"), () => Open("image-translate"), () => Open("capture-text"),
            () => Open("image-translate"), () => Open("capture-text"), () => Open("image-translate"),
            Forget, () => Open("settings-general"), () => Open("settings-shortcuts"),
            () => Open("settings-updates"), () => Open("onboarding"), menu.Close,
            OpenImage: () => Open("capture-text")));
        Populate();
        return menu;

        void Forget()
        {
            state = state with { HasLastScreenshot = false };
            Populate();
            menu.Show();
        }
    }

    private static SelectionFloatWindow CreateRightClickBar()
    {
        var win = new SelectionFloatWindow();
        win.SetPreviewText("We don't hate you guys at all.");
        return win;
    }

    private static RegionPickerOverlay CreateRegionPicker()
    {
        var image = SampleFixtures.CreateWorkspaceSample().Bitmap;
        return new RegionPickerOverlay(image, new Rect(0, 0, image.Width, image.Height), ImageCaptureMode.ImageTranslate);
    }

    private static PopoverWindow CreatePopoverHover(IAppClipboard clipboard)
    {
        var vm = new PopoverViewModel();
        var wordIdx = SampleHoverSentence.IndexOf(SampleHoverWord, StringComparison.Ordinal);
        using var offline = new OnDeviceTranslationEngine(useStubs: true);
        var answer = offline.TranslateWithAlignmentAsync(new TranslationRequest(SampleHoverSentence, "en", "zh-Hans"))
            .GetAwaiter().GetResult();
        vm.ConfigureHoverLookup(
            SampleHoverSentence,
            wordIdx >= 0 ? (wordIdx, SampleHoverWord.Length) : null,
            answer.Text,
            detectedSource: UIStrings.Text("English", "英语"),
            targetLang: "zh-Hans",
            engine: EngineKind.OnDevice);
        vm.CompleteLookup(answer.Alignment);
        WireStubPopoverRetranslate(vm);
        return new PopoverWindow(vm, clipboard);
    }

    private static PopoverWindow CreatePopoverDraft(IAppClipboard clipboard)
    {
        var vm = new PopoverViewModel();
        vm.OpenEmptyDraft(targetLang: "zh-Hans", engine: EngineKind.OnDevice);
        WireStubPopoverRetranslate(vm);
        return new PopoverWindow(vm, clipboard);
    }

    private static PopoverWindow CreatePopoverPasteBack(IAppClipboard clipboard)
    {
        var vm = new PopoverViewModel();
        vm.OpenEmptyDraft(targetLang: TargetLanguageRule.English, engine: EngineKind.ChatGpt, pasteTargetName: "Windows Terminal");
        var source = "帮我把登录超时改成 30 秒，别动现有的重试逻辑。";
        vm.SourceText = source;
        vm.DraftText = source;
        vm.ApplyDetectedLanguagesIfAuto(source);
        vm.ResetTranslation("Change the login timeout to 30 seconds without touching the existing retry logic.");
        vm.CompleteStream();
        WireStubPopoverRetranslate(vm);
        return new PopoverWindow(vm, clipboard);
    }

    private static WritingToastWindow CreateWritingToast(IAppClipboard clipboard, WritingToastState state)
    {
        var win = new WritingToastWindow(clipboard);
        win.SetPreviewState(state);
        return win;
    }

    private static PopoverWindow CreatePopoverFallback(IAppClipboard clipboard)
    {
        var vm = new PopoverViewModel();
        vm.ConfigureFallbackResult(
            SampleHoverSentence,
            SampleHoverTranslation,
            EngineKind.OnDevice,
            UIStrings.Errors.Timeout);
        WireStubPopoverRetranslate(vm);
        return new PopoverWindow(vm, clipboard);
    }

    private static PopoverWindow CreatePopoverError(
        IAppClipboard clipboard, Func<OfflineSetupViewModel, OnboardingWindow> createGuide)
    {
        var vm = new PopoverViewModel();
        var offline = PreviewOfflineSetup("onboarding-empty");
        var window = new PopoverWindow(vm, clipboard);
        OnboardingWindow? guide = null;
        vm.ApplyDetectedLanguagesIfAuto(SampleHoverSentence);
        vm.ConfigureError(
            SampleHoverSentence,
            UIStrings.Onboarding.OfflineMissing,
            UIStrings.Errors.DownloadLanguagePacks,
            PopoverErrorActionKind.DownloadLanguagePacks);
        vm.ErrorActionRequested += kind =>
        {
            if (kind != PopoverErrorActionKind.DownloadLanguagePacks) return;
            if (guide is { IsLoaded: true }) guide.Activate();
            else
            {
                guide = createGuide(offline);
                guide.Show();
            }
        };
        offline.TranslationBecameReady += () =>
        {
            if (window.IsVisible) vm.RetryMissingOfflineTranslation();
        };
        window.Closed += (_, _) => offline.Dispose();
        WireStubPopoverRetranslate(vm, offline);
        return window;
    }

    private static ImageWorkspaceWindow CreateImageWorkspace(IAppClipboard clipboard, ImageCaptureMode mode)
    {
        var fixture = mode == ImageCaptureMode.CaptureText
            ? SampleFixtures.CreatePracticeTicket()
            : SampleFixtures.CreateWorkspaceSample();

        var vm = new ImageWorkspaceViewModel(
            fixture.Bitmap,
            fixture.Paragraphs,
            mode,
            fixture.StubTranslations)
        {
            DefaultEngine = EngineKind.OnDevice,
            ActiveEngine = mode == ImageCaptureMode.ImageTranslate ? EngineKind.Gemini : EngineKind.OnDevice,
            ConfiguredEngines = new HashSet<EngineKind>
            {
                EngineKind.OnDevice,
                EngineKind.Gemini,
                EngineKind.ChatGpt,
                EngineKind.ClaudeCode,
            },
            UseVisionAssist = true,
        };

        if (mode == ImageCaptureMode.CaptureText)
        {
            vm.SelectedText = SampleFixtures.PracticeBookingCode;
        }

        return new ImageWorkspaceWindow(vm, clipboard);
    }

    private static SettingsWindow CreateSettings(
        ISettingsPersistence persistence,
        ISecretStore secrets,
        IStartupRegistration startup,
        AppUpdaterService updater,
        SettingsSection section,
        IAppClipboard clipboard,
        OfflineSetupViewModel? offline = null,
        Settings? settings = null)
    {
        var vm = new SettingsViewModel(persistence, secrets, startup, updater, offline: offline, currentSettings: settings)
        {
            ActiveSection = section
        };
        var win = new SettingsWindow(vm);
        vm.OpenOnboardingRequested += () =>
        {
            CreateOnboarding(clipboard, vm.CurrentSettings, persistence, secrets, startup, updater, vm.Offline).Show();
        };
        return win;
    }

    private static SettingsWindow CreateEngineSettingsPreview(
        ISettingsPersistence persistence,
        ISecretStore secrets,
        IStartupRegistration startup,
        AppUpdaterService updater,
        IAppClipboard clipboard,
        EngineKind engine)
    {
        var previewSecrets = new InMemorySecretStore();
        var previewSettings = persistence.Load();
        if (engine == EngineKind.Gemini)
        {
            previewSecrets.SetSecret(SecretKeys.GeminiKey, "AIzaSyPreviewStubKeyForScreenshots0001");
        }
        else if (engine == EngineKind.ApiKey)
        {
            previewSecrets.SetSecret(SecretKeys.ApiKey, "sk-preview-stub");
            previewSettings.Engines.ApiKey.BaseUrl = "https://api.openai.com/v1";
            previewSettings.Engines.ApiKey.Model = "gpt-6-luna";
        }

        var chatGptStub = new StubChatGptAccount { IsSignedIn = engine == EngineKind.ChatGpt };
        var vm = new SettingsViewModel(
            persistence,
            previewSecrets,
            startup,
            updater,
            currentSettings: previewSettings,
            chatGptAccount: chatGptStub)
        {
            ActiveSection = SettingsSection.Engines,
            SelectedEngineForConfig = engine,
        };
        var win = new SettingsWindow(vm);
        vm.OpenOnboardingRequested += () =>
        {
            CreateOnboarding(clipboard, vm.CurrentSettings, persistence, previewSecrets, startup, updater, vm.Offline).Show();
        };
        return win;
    }

    private static OfflineSetupViewModel PreviewOfflineSetup(string scene)
    {
        var firstAttempt = true;
        var setup = new OfflineSetupViewModel(new StubOfflineModelCoordinator(
            isTranslationReady: scene is "onboarding" or "onboarding-partial",
            isOcrReady: scene == "onboarding",
            hasRuntime: scene != "onboarding-runtime",
            customDownloadAction: async (progress, ct) =>
            {
                if (firstAttempt && scene is ("onboarding-error" or "onboarding-partial"))
                {
                    firstAttempt = false;
                    throw new HttpRequestException();
                }
                if (firstAttempt && scene == "onboarding-downloading")
                {
                    firstAttempt = false;
                    progress?.Report(0.35);
                    await Task.Delay(Timeout.Infinite, ct);
                }
                for (var step = 1; step <= 10; step++)
                {
                    await Task.Delay(250, ct);
                    progress?.Report(step / 10.0);
                }
            }));
        if (scene is "onboarding-downloading" or "onboarding-error" or "onboarding-partial")
            _ = setup.DownloadAsync();
        return setup;
    }

    private static OnboardingWindow CreateOnboarding(
        IAppClipboard clipboard,
        Settings settings,
        ISettingsPersistence persistence,
        ISecretStore secrets,
        IStartupRegistration startup,
        AppUpdaterService updater,
        OfflineSetupViewModel offline)
    {
        var vm = new OnboardingViewModel(clipboard, settings, offline, persistence);
        var win = new OnboardingWindow(vm);
        vm.OpenPracticeTicketWorkspaceRequested += () =>
        {
            var ticket = SampleFixtures.CreatePracticeTicket();
            var wsVm = new ImageWorkspaceViewModel(ticket.Bitmap, ticket.Paragraphs, ImageCaptureMode.CaptureText, ticket.StubTranslations, isScreenCapture: false);
            var wsWin = new ImageWorkspaceWindow(wsVm, clipboard);
            wsWin.Show();
        };
        vm.OpenEngineSettingsRequested += () =>
        {
            var sWin = CreateSettings(persistence, secrets, startup, updater, SettingsSection.Engines, clipboard, offline, settings);
            sWin.Show();
        };
        vm.OpenTranslateTextRequested += () =>
        {
            var pWin = CreatePopoverDraft(clipboard);
            pWin.ShowNearCursor();
        };
        return win;
    }

    private static void WireStubPopoverRetranslate(PopoverViewModel vm, OfflineSetupViewModel? offline = null)
    {
        vm.RetranslateRequested += (text, _, target, engine, isTerm, _) =>
        {
            var trimmed = text.Trim();
            if (engine == EngineKind.OnDevice && offline is { CanTranslate: false })
            {
                vm.ConfigureError(trimmed, UIStrings.Onboarding.OfflineMissing,
                    UIStrings.Errors.DownloadLanguagePacks, PopoverErrorActionKind.DownloadLanguagePacks);
                return;
            }
            string answer;
            if (string.Equals(trimmed, SampleHoverSentence, StringComparison.Ordinal))
            {
                answer = SampleHoverTranslation;
            }
            else if (string.Equals(trimmed, EngineDefaults.TestSentence, StringComparison.Ordinal))
            {
                answer = EngineDefaults.ExpectedStubChinese;
            }
            else if (string.Equals(trimmed, SampleHoverWord, StringComparison.OrdinalIgnoreCase))
            {
                answer = "预订；书籍";
            }
            else if (string.Equals(trimmed, SampleHoverTranslation, StringComparison.Ordinal))
            {
                answer = SampleHoverSentence;
            }
            else
            {
                answer = $"[{engine.ToWireId()} → {target}] {trimmed}";
            }

            vm.ResetTranslation(answer);
            vm.Phase = PopoverPhase.Result;
        };
    }
}
