using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Glossa.App.Imaging;
using Glossa.App.Interop;
using Glossa.App.Preview;
using Glossa.App.Services;
using Glossa.App.Theming;
using Glossa.App.ViewModels;
using Glossa.App.Views;
using Glossa.Capture;
using Glossa.Core;
using Glossa.Core.Generated;
using Glossa.Engines;

namespace Glossa.App;

public partial class App : Application
{
    private SingleInstanceCoordinator? _singleInstance;
    private TrayIconService? _trayIcon;
    private TrayMenuWindow? _trayMenu;
    private PopoverWindow? _popoverWindow;
    private ImageWorkspaceWindow? _workspaceWindow;
    private readonly ScreenshotMemory _screenshots = new();
    private SettingsWindow? _settingsWindow;
    private OnboardingWindow? _onboardingWindow;

    private ISettingsPersistence? _settingsStore;
    private ISecretStore? _secretStore;
    private IStartupRegistration? _startupReg;
    private IAppClipboard? _clipboard;
    private AppUpdaterService? _updater;
    private OfflineSetupViewModel? _offline;
    private readonly CliOptions _options;

    internal App(CliOptions options) => _options = options;
    internal bool IsPreviewMode => _options.IsPreviewMode;

    private EngineProvider? _engineProvider;
    private IChatGptAccount? _stubChatGptAccount;
    private TranslationCache? _translationCache;
    private volatile bool _isShuttingDown;
    private volatile bool _isExiting;
    private IFocusStateTracker? _focusTracker;
    private IKeyboardHookMonitor? _keyboardHook;
    private PopoverLookup? _lookup;
    private IScreenCaptureService? _screenCapture;
    private IImageTextReader? _ocrReader;
    private ISpeechService? _speechService;

    private Settings _currentSettings = new();

    public static bool IsTransientClipboardException(Exception? exception)
    {
        for (var cur = exception; cur is not null; cur = cur.InnerException)
        {
            if (cur is ExternalException ext &&
                (ext.ErrorCode == unchecked((int)0x800401D0) || // CLIPBRD_E_CANT_OPEN
                 ext.ErrorCode == unchecked((int)0x800401D1) || // CLIPBRD_E_CANT_EMPTY
                 ext.ErrorCode == unchecked((int)0x800401D2) || // CLIPBRD_E_CANT_SET
                 ext.ErrorCode == unchecked((int)0x800401D3) || // CLIPBRD_E_BAD_DATA
                 ext.ErrorCode == unchecked((int)0x800401D4)))  // CLIPBRD_E_CANT_CLOSE
            {
                return true;
            }
        }

        return false;
    }

    private void OnAppDispatcherUnhandledException(object sender, DispatcherUnhandledExceptionEventArgs e)
    {
        if (IsTransientClipboardException(e.Exception))
        {
            e.Handled = true;
        }
    }

    protected override async void OnStartup(StartupEventArgs e)
    {
        DispatcherUnhandledException += OnAppDispatcherUnhandledException;
        base.OnStartup(e);

        var options = _options;
        if (options.IsPreviewMode || options.SoftwareRender)
        {
            // WHY: PrintWindow needs a software surface on systems without a usable GPU.
            RenderOptions.ProcessRenderMode = RenderMode.SoftwareOnly;
        }

        _singleInstance = SingleInstanceCoordinator.Acquire(
            options,
            onRemoteSignal: options.IsPreviewMode
                ? () =>
                {
                    Dispatcher.InvokeAsync(() =>
                    {
                        Shutdown(0);
                    });
                }
                : null,
            onRemoteCommand: options.IsPreviewMode
                ? null
                : cmd =>
                {
                    Dispatcher.InvokeAsync(() => HandleRemoteLaunchCommand(cmd));
                });

        if (!_singleInstance.IsPrimaryInstance)
        {
            _singleInstance.Dispose();
            Shutdown(0);
            return;
        }

        InitializeRuntimeServices(options);

        if (options.IsSnapshotMode)
        {
            ShutdownMode = ShutdownMode.OnExplicitShutdown;
            try
            {
                if (options.IsBatchSnapshotMode)
                {
                    SnapshotRenderer.RenderBatchFromManifest(options.BatchSnapshotsPath!);
                }
                else
                {
                    var scene = options.PreviewScene ?? "popover-hover";
                    SnapshotRenderer.RenderSceneToPng(scene, options.SnapshotPath!, options.SnapshotDpi);
                }

                Shutdown(0);
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine($"Snapshot render failed: {ex}");
                Environment.ExitCode = 1;
                Shutdown(1);
            }

            return;
        }

        if (!string.IsNullOrWhiteSpace(options.PreviewScene))
        {
            ShutdownMode = ShutdownMode.OnMainWindowClose;
            var previewWin = PreviewSceneFactory.CreateSceneWindow(
                options.PreviewScene,
                _clipboard,
                _secretStore,
                _settingsStore);
            MainWindow = previewWin;

            if (previewWin is PopoverWindow popover)
            {
                popover.ShowNearCursor(new Win32Interop.POINT { X = 320, Y = 240 });
            }
            else
            {
                previewWin.Show();
            }

            return;
        }

        ShutdownMode = ShutdownMode.OnExplicitShutdown;
        var updates = _updater!;
        updates.RestorePending();
        if (_currentSettings.AutomaticUpdates && !options.HasExplicitLaunchWindow &&
            updates.Phase == UpdatePhase.Ready &&
            await updates.ApplyAsync(restart: true, options.IsAutostart ? ["--autostart"] : null))
        {
            Shutdown(0);
            return;
        }

        StartProductionServices(options);
        updates.SetAutomatic(_currentSettings.AutomaticUpdates);
    }

    private void InitializeRuntimeServices(CliOptions options)
    {
        var isStub = options.IsPreviewMode;
        _settingsStore = isStub ? new InMemorySettingsPersistence() : new FileSettingsPersistence();
        _currentSettings = _settingsStore.Load();

        if (options.ThemeOverride.HasValue)
        {
            _currentSettings.Theme = options.ThemeOverride.Value;
        }

        if (options.LanguageOverride.HasValue)
        {
            _currentSettings.InterfaceLanguage = options.LanguageOverride.Value;
        }

        InterfaceLanguage.Apply(_currentSettings.InterfaceLanguage);

        ThemeManager.Shared.Initialize(
            initialTheme: _currentSettings.Theme,
            appearance: options.Appearance,
            highContrastOverride: options.HighContrastOverride,
            targetResources: Resources,
            hookSystemEvents: !options.IsSnapshotMode);

        _secretStore = isStub ? new InMemorySecretStore() : new DpapiSecretStore();
        _startupReg = isStub ? new StubStartupRegistration() : new RegistryStartupRegistration();
        _clipboard = isStub
            ? new StubAppClipboard(SampleFixtures.CreatePracticeTicket().Bitmap)
            : new SystemAppClipboard();
        _updater = new AppUpdaterService(isStubMode: isStub);
    }

    private void StartProductionServices(CliOptions options)
    {
        var useStubs = options.UseStubs;
        _engineProvider = new EngineProvider(_secretStore, useStubs: useStubs);
        _engineProvider.ChatGptAccount.AuthStateChanged += RetireTranslationCache;
        _translationCache = new TranslationCache();

        _trayIcon = new TrayIconService();
        _trayIcon.LeftClicked += () => Dispatcher.InvokeAsync(ShowTrayMenuNearCursor);
        _trayIcon.RightClicked += pt => Dispatcher.InvokeAsync(() => ShowTrayMenuAt(pt));
        _trayIcon.Start("Glossa");

        Win32ClipboardBackend? liveClipboardBackend = useStubs
            ? null
            : new Win32ClipboardBackend(
                ownerWindowProvider: () => _trayIcon?.MessageWindowHandle ?? 0,
                updateStateProvider: () => _trayIcon?.GetClipboardUpdateState() ?? (0, 0),
                updateListenerActiveProvider: () => _trayIcon?.IsClipboardListenerActive == true,
                syncClipboardNotifications: () =>
                {
                    if (_isExiting || Dispatcher.HasShutdownStarted || Dispatcher.CheckAccess())
                    {
                        return false;
                    }

                    try
                    {
                        // WHY: Background priority drains queued Win32 WM_CLIPBOARDUPDATE messages before evaluating burst count.
                        Dispatcher.Invoke(() => { }, DispatcherPriority.Background, CancellationToken.None, TimeSpan.FromMilliseconds(150));
                        return true;
                    }
                    catch (Exception ex) when (ex is TimeoutException or TaskCanceledException or OperationCanceledException)
                    {
                        return false;
                    }
                });

        _speechService = useStubs ? new StubSpeechService() : new SpeechSynthesizerService();
        _screenCapture = useStubs
            ? new StubScreenCaptureService()
            : new ScreenCaptureService(clipboardBackend: liveClipboardBackend);
        _ocrReader = useStubs ? new StubImageTextReader() : new LocalOcrReader();
        _lookup = new PopoverLookup(
            useStubs
                ? new StubSelectionTextReader()
                : new SelectionTextReader(clipboardBackend: liveClipboardBackend),
            useStubs ? new StubHoverTextReader() : new HoverTextReader(screenCapture: _screenCapture, ocrReader: _ocrReader));
        _focusTracker = useStubs ? new StubFocusStateTracker() : new FocusStateTracker();
        _focusTracker.Start();

        _offline = new OfflineSetupViewModel(useStubs
            ? new StubOfflineModelCoordinator()
            : new LiveOfflineModelCoordinator());
        _offline.TranslationBecameReady += () =>
        {
            if (_popoverWindow is { IsVisible: true }) _popoverWindow.ViewModel.RetryMissingOfflineTranslation();
        };

        _keyboardHook = useStubs
            ? new StubKeyboardHookMonitor()
            : new KeyboardHookMonitor(
                _focusTracker,
                ConvertPhysicalToLogicalPoint,
                new System.Windows.Threading.DispatcherSynchronizationContext(Dispatcher));
        _screenshots.Enabled = _currentSettings.Screenshots.KeepLastCapture;
        _keyboardHook.CanReopenLastCapture = false;
        _screenshots.AvailabilityChanged += available => _keyboardHook.CanReopenLastCapture = available;
        _keyboardHook.UnpinnedLookupEscapeObserved += () =>
            Dispatcher.InvokeAsync(() => _popoverWindow?.DismissTransientLookup());
        _keyboardHook.Start(
            _currentSettings.Triggers.EffectiveListeningKeys(_currentSettings.Screenshots.KeepLastCapture),
            action => Dispatcher.InvokeAsync(() => HandleTriggerActionAsync(action)));

        if (options.HasExplicitLaunchWindow)
        {
            ApplyExplicitLaunchWindowFlags(
                options.OpenSettingsOnLaunch,
                options.OpenEnginesOnLaunch,
                options.OpenComposerOnLaunch,
                options.OpenImagePath);
        }
        else if (!options.IsAutostart)
        {
            OpenDefaultWindow();
        }
    }

    private void OpenDefaultWindow()
    {
        _offline?.Refresh();
        if (_onboardingWindow is { IsLoaded: true } ||
            ShouldOpenGuide(_currentSettings, _offline?.CanTranslate == true))
        {
            OpenOrActivateOnboarding();
        }
        else
        {
            OpenOrActivateSettings();
        }
    }

    internal static bool ShouldOpenGuide(Settings settings, bool canTranslate) =>
        !settings.HasShownOnboarding || (settings.Engines.Preferred == EngineKind.OnDevice && !canTranslate);

    private ScreenPoint ConvertPhysicalToLogicalPoint(PhysicalPoint physicalPoint)
    {
        try
        {
            if (_screenCapture is not null)
            {
                var monitors = _screenCapture.EnumerateMonitors();
                if (monitors.Count > 0)
                {
                    return VirtualDesktopGeometry.PhysicalToLogicalPointForPerMonitorDPI(physicalPoint, monitors);
                }
            }

            var pt = new Win32Interop.POINT { X = physicalPoint.X, Y = physicalPoint.Y };
            var hMon = Win32Interop.MonitorFromPoint(pt, Win32Interop.MONITOR_DEFAULTTONEAREST);
            if (hMon != 0 && Win32Interop.GetDpiForMonitor(hMon, 0, out var dpiX, out var dpiY) == 0 && dpiX > 0 && dpiY > 0)
            {
                return new ScreenPoint(physicalPoint.X / (dpiX / 96.0), physicalPoint.Y / (dpiY / 96.0));
            }
        }
        catch
        {
        }

        return new ScreenPoint(physicalPoint.X, physicalPoint.Y);
    }

    private void ShowTrayMenuNearCursor()
    {
        Win32Interop.GetCursorPos(out var pt);
        ShowTrayMenuAt(pt);
    }

    private void ShowTrayMenuAt(Win32Interop.POINT pt)
    {
        if (_trayMenu is null)
        {
            _trayMenu = new TrayMenuWindow();
            _trayMenu.Dismissed += () => _trayIcon?.RestoreFocus();
        }
        var state = new TrayMenuState(
            _currentSettings.Triggers,
            HasClipboardImage: _clipboard?.ContainsImage() == true,
            HasLastScreenshot: _screenshots.Last is not null,
            HasUpdateAvailable: !string.IsNullOrWhiteSpace(_updater?.AvailableVersion));

        var actions = new TrayMenuActions(
            TranslateText: OpenTranslateTextComposer,
            CaptureAndTranslate: () => _ = StartRegionCaptureAsync(ImageCaptureMode.ImageTranslate),
            CaptureText: () => _ = StartRegionCaptureAsync(ImageCaptureMode.CaptureText),
            TranslateClipboardImage: () => _ = OpenClipboardImageWorkspaceAsync(ImageCaptureMode.ImageTranslate),
            SelectClipboardText: () => _ = OpenClipboardImageWorkspaceAsync(ImageCaptureMode.CaptureText),
            ReopenLastScreenshot: ReopenLastScreenshot,
            ForgetLastScreenshot: ForgetLastScreenshot,
            OpenSettings: () => OpenOrActivateSettings(),
            OpenShortcutSettings: () => OpenOrActivateSettings(SettingsSection.Shortcuts),
            CheckForUpdates: () =>
            {
                OpenOrActivateSettings(SettingsSection.Updates);
                _ = _updater?.CheckForUpdatesAsync();
            },
            OpenSetupGuide: OpenOrActivateOnboarding,
            Quit: QuitFromTray);

        _trayMenu.ShowAtCursor(pt, state, actions);
    }

    private async void QuitFromTray()
    {
        if (_updater?.Phase == UpdatePhase.Installing) return;
        if (_currentSettings.AutomaticUpdates && _updater?.Phase == UpdatePhase.Ready)
            await _updater.ApplyAsync(restart: false);
        Shutdown(0);
    }

    private async void RestartForUpdate()
    {
        if (_updater?.Phase != UpdatePhase.Ready) return;
        if (_popoverWindow is { IsVisible: true, ViewModel.IsEditableMode: true } pop &&
            !string.IsNullOrWhiteSpace(pop.ViewModel.DraftText) &&
            MessageBox.Show(_settingsWindow!, UIStrings.Text(
                "Restarting will close the open draft. Restart now?",
                "重启会关闭正在编辑的草稿。仍要重启吗？"),
                "Glossa", MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes)
            return;

        if (await _updater.ApplyAsync(restart: true)) Shutdown(0);
    }

    private async Task HandleTriggerActionAsync(Glossa.Capture.TriggerAction action)
    {
        if (_isShuttingDown) return;
        switch (action.Kind)
        {
            case TriggerActionKind.Translate:
                await PerformPointOrSelectionLookupAsync(action);
                break;
            case TriggerActionKind.EnterText:
                OpenTranslateTextComposer();
                break;
            case TriggerActionKind.TranslateImage:
                await StartRegionCaptureAsync(ImageCaptureMode.ImageTranslate);
                break;
            case TriggerActionKind.SelectImageText:
                await StartRegionCaptureAsync(ImageCaptureMode.CaptureText);
                break;
            case TriggerActionKind.ReopenLastCapture:
                ReopenLastScreenshot();
                break;
        }
    }

    private async Task PerformPointOrSelectionLookupAsync(Glossa.Capture.TriggerAction action)
    {
        if (_isShuttingDown || _lookup is null) return;
        var popover = EnsurePopoverWindow();
        var vm = popover.ViewModel;
        var point = new Win32Interop.POINT { X = action.PhysicalCursor.X, Y = action.PhysicalCursor.Y };
        SourceText? source;
        try
        {
            source = await _lookup.ReadAsync(action, vm, _currentSettings.Triggers.Primary?.ToCanonicalString() ?? "F5");
        }
        catch (OperationCanceledException)
        {
            return;
        }

        if (source is null)
        {
            if (!vm.IsEditableMode || !popover.IsVisible) popover.ShowNearCursor(point);
            return;
        }

        var ct = _lookup.BeginTranslation();
        vm.IsEditableMode = false;
        vm.SourceText = source.Text;
        vm.FocusRange = source.FocusRange;
        vm.ActiveEngine = _currentSettings.Engines.Preferred;
        vm.BeginStreaming();
        popover.ShowNearCursor(point);

        var analysis = vm.ApplyDetectedLanguagesIfAuto(source.Text);
        await StreamTranslationIntoPopoverAsync(vm, source.Text, null, analysis.Target, vm.ActiveEngine, false, ct);
    }

    private PopoverWindow EnsurePopoverWindow()
    {
        if (_popoverWindow is not null)
        {
            return _popoverWindow;
        }

        var vm = new PopoverViewModel
        {
            DefaultEngine = _currentSettings.Engines.Preferred,
            ActiveEngine = _currentSettings.Engines.Preferred
        };

        vm.DraftSuperseded += () => _lookup?.Cancel();
        vm.RetranslateRequested += (text, srcLang, dstLang, engine, isTerm) =>
        {
            if (_lookup is null) return;
            var ct = _lookup.BeginTranslation();
            _ = StreamTranslationIntoPopoverAsync(vm, text, srcLang, dstLang, engine, isTerm, ct);
        };

        vm.ErrorActionRequested += kind =>
        {
            switch (kind)
            {
                case PopoverErrorActionKind.OpenEngineSettings:
                    OpenOrActivateSettings(SettingsSection.Engines);
                    break;
                case PopoverErrorActionKind.DownloadLanguagePacks:
                    OpenOrActivateOnboarding();
                    break;
                case PopoverErrorActionKind.CaptureScreenRegion:
                    _ = StartRegionCaptureAsync(ImageCaptureMode.ImageTranslate);
                    break;
            }
        };

        _popoverWindow = new PopoverWindow(
            vm,
            _clipboard ?? new SystemAppClipboard(),
            (text, lang, side) => _speechService?.ToggleSpeak(text, lang, vm, side, _currentSettings.Speech.Voices))
        {
            ReuseOnDismiss = true
        };
        _popoverWindow.TransientLookupChanged += transient =>
        {
            if (_keyboardHook is not null) _keyboardHook.IsUnpinnedLookupOpen = transient;
        };
        vm.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName is nameof(PopoverViewModel.SourceText) or nameof(PopoverViewModel.DraftText) or
                nameof(PopoverViewModel.TargetLanguageDisplay))
                _speechService?.StopForOwner(vm);
        };
        _popoverWindow.IsVisibleChanged += (_, e) =>
        {
            if (e.NewValue is false) _speechService?.StopForOwner(vm);
        };
        return _popoverWindow;
    }

    private async Task StreamTranslationIntoPopoverAsync(
        PopoverViewModel vm,
        string text,
        string? sourceLanguage,
        string targetLanguage,
        EngineKind engineKind,
        bool isTermLookup,
        CancellationToken ct)
    {
        if (_engineProvider is null)
        {
            return;
        }

        vm.BeginStreaming();
        try
        {
            var primary = _engineProvider.GetEngine(engineKind, _currentSettings.Engines);
            var fallback = engineKind == EngineKind.GoogleCloud
                ? _engineProvider.GetEngine(EngineKind.OnDevice, _currentSettings.Engines)
                : null;

            var translator = new Translator(primary, fallback)
            {
                Cache = _currentSettings.Privacy.ReuseTranslations ? _translationCache : null,
                AlignsWords = !isTermLookup && engineKind == EngineKind.OnDevice
            };

            var analysis = sourceLanguage is null ? TargetLanguageRule.Analyze(text) : null;
            var effectiveTarget = sourceLanguage is null && analysis is not null && !string.IsNullOrWhiteSpace(analysis.Source)
                ? analysis.Target
                : targetLanguage;
            var request = new TranslationRequest(text, sourceLanguage, effectiveTarget, isTermLookup)
            {
                Analysis = analysis
            };
            await foreach (var ev in translator.TranslateAsync(request, ct))
            {
                ct.ThrowIfCancellationRequested();
                switch (ev)
                {
                    case TranslationEvent.Piece piece:
                        vm.AppendStreamPiece(piece.Text);
                        break;
                    case TranslationEvent.FellBack fellBack:
                        vm.FallbackNotice = UIStrings.Popover.FellBack(
                            UIStrings.Engines.Name(fellBack.To.ToWireId()),
                            fellBack.Message);
                        vm.ActiveEngine = fellBack.To;
                        break;
                    case TranslationEvent.WordAlignment align:
                        if (vm.FocusRange is { } fr && align.Map.TryGetValue(fr, out var targetRange))
                        {
                            vm.TargetFocusRange = targetRange;
                        }

                        break;
                }
            }

            ct.ThrowIfCancellationRequested();
            vm.CompleteStream();
        }
        catch (Exception) when (ct.IsCancellationRequested)
        {
            // WHY: Editing the draft or starting a lookup invalidates the previous stream.
        }
        catch (EngineException engineEx)
        {
            var actionKind = engineEx.Kind == EngineErrorKind.LanguagePackMissing
                ? PopoverErrorActionKind.DownloadLanguagePacks
                : PopoverErrorActionKind.OpenEngineSettings;
            var actionLabel = engineEx.Kind == EngineErrorKind.LanguagePackMissing
                ? UIStrings.Errors.DownloadLanguagePacks
                : UIStrings.Errors.OpenEngineSettings;
            var message = actionKind == PopoverErrorActionKind.DownloadLanguagePacks
                ? UIStrings.Onboarding.OfflineMissing : engineEx.Message;
            vm.ConfigureError(text, message, actionLabel, actionKind);
        }
        catch (OperationCanceledException)
        {
        }
        catch (Exception ex)
        {
            vm.ConfigureError(text, ex.Message, UIStrings.Errors.OpenEngineSettings, PopoverErrorActionKind.OpenEngineSettings);
        }
    }

    private void OpenTranslateTextComposer()
    {
        var pop = EnsurePopoverWindow();
        if (!pop.ViewModel.IsEditableMode || !pop.ViewModel.CanSubmitDraft)
        {
            _lookup?.Cancel();
            pop.ViewModel.OpenEmptyDraft(
                targetLang: _currentSettings.RecentTargets.FirstOrDefault() ?? "zh-Hans",
                engine: _currentSettings.Engines.Preferred);
        }
        pop.ShowNearCursor();
    }

    private async Task StartRegionCaptureAsync(ImageCaptureMode initialMode)
    {
        if (_screenCapture is null)
        {
            return;
        }

        try
        {
            var frozen = await _screenCapture.CaptureFrozenDesktopAsync();
            var fullCapture = frozen.CropVirtualRegion(frozen.VirtualBounds);
            if (fullCapture is null)
            {
                return;
            }

            var wpfFrozen = BitmapSource.Create(
                fullCapture.PixelWidth,
                fullCapture.PixelHeight,
                96.0 * fullCapture.DpiScale,
                96.0 * fullCapture.DpiScale,
                PixelFormats.Bgra32,
                null,
                fullCapture.BgraPixels,
                fullCapture.Stride);
            wpfFrozen.Freeze();

            var dipBounds = new Rect(
                SystemParameters.VirtualScreenLeft,
                SystemParameters.VirtualScreenTop,
                SystemParameters.VirtualScreenWidth,
                SystemParameters.VirtualScreenHeight);

            var picker = new RegionPickerOverlay(wpfFrozen, dipBounds, initialMode, fullCapture.DpiScale);
            picker.ShowDialog();

            if (!picker.Controller.IsCommitted || picker.CropCommittedSelection() is not { } croppedWpf)
            {
                return;
            }

            var bgra = TranslatedImageRenderer.ExtractBgraPixels(croppedWpf, out var pxW, out var pxH, out _);
            var captured = new CapturedBitmap(bgra, pxW, pxH, fullCapture.DpiScale);

            if (picker.Controller.Mode == ImageCaptureMode.ImageTranslate && _currentSettings.Screenshots.CopyCapturedImage)
            {
                _ = _screenCapture.CopyImageToClipboardAsync(captured);
            }

            var paragraphs = _ocrReader is not null
                ? await _ocrReader.ReadParagraphsAsync(captured)
                : [];

            if (picker.Controller.Mode == ImageCaptureMode.CaptureText &&
                _currentSettings.Screenshots.CopyCapturedText &&
                paragraphs.Count > 0)
            {
                var recognizedText = string.Join(Environment.NewLine + Environment.NewLine, paragraphs.Select(p => p.Text).Where(t => !string.IsNullOrWhiteSpace(t)));
                if (!string.IsNullOrWhiteSpace(recognizedText))
                {
                    _clipboard?.SetText(recognizedText);
                }
            }

            await OpenOrUpdateWorkspaceAsync(croppedWpf, paragraphs, picker.Controller.Mode, isScreenCapture: true);
        }
        catch
        {
        }
    }

    private void HandleRemoteLaunchCommand(SingleInstanceLaunchCommand? cmd)
    {
        // WHY: A second launch can arrive while startup is awaiting a pending update.
        if (_engineProvider is null || _updater?.Phase == UpdatePhase.Installing) return;
        if (cmd is null ||
            (!cmd.OpenSettings && !cmd.OpenEngines && !cmd.OpenComposer && string.IsNullOrWhiteSpace(cmd.OpenImagePath)))
        {
            OpenDefaultWindow();
            return;
        }

        ApplyExplicitLaunchWindowFlags(cmd.OpenSettings, cmd.OpenEngines, cmd.OpenComposer, cmd.OpenImagePath);
    }

    private void ApplyExplicitLaunchWindowFlags(
        bool openSettings,
        bool openEngines,
        bool openComposer,
        string? openImagePath)
    {
        if (openEngines)
        {
            OpenOrActivateSettings(SettingsSection.Engines);
        }
        else if (openSettings)
        {
            OpenOrActivateSettings(SettingsSection.General);
        }

        if (openComposer)
        {
            OpenTranslateTextComposer();
        }

        if (!string.IsNullOrWhiteSpace(openImagePath))
        {
            _ = OpenExternalImageFileWorkspaceAsync(openImagePath);
        }
    }

    private async Task OpenExternalImageFileWorkspaceAsync(string imagePath)
    {
        try
        {
            var fullPath = Path.GetFullPath(imagePath);
            if (!File.Exists(fullPath))
            {
                return;
            }

            BitmapSource loadedBitmap;
            using (var fs = new FileStream(fullPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
            {
                var bmp = new BitmapImage();
                bmp.BeginInit();
                bmp.CacheOption = BitmapCacheOption.OnLoad;
                bmp.StreamSource = fs;
                bmp.EndInit();
                bmp.Freeze();
                loadedBitmap = bmp;
            }

            if (loadedBitmap.Format != PixelFormats.Bgra32)
            {
                var converted = new FormatConvertedBitmap(loadedBitmap, PixelFormats.Bgra32, null, 0);
                converted.Freeze();
                loadedBitmap = converted;
            }

            var bgra = TranslatedImageRenderer.ExtractBgraPixels(loadedBitmap, out var pxW, out var pxH, out _);
            var dpiScale = loadedBitmap.DpiX > 0 ? loadedBitmap.DpiX / 96.0 : 1.0;
            var captured = new CapturedBitmap(bgra, pxW, pxH, dpiScale);
            var paragraphs = _ocrReader is not null
                ? await Task.Run(() => _ocrReader.ReadParagraphsAsync(captured))
                : [];

            await OpenOrUpdateWorkspaceAsync(loadedBitmap, paragraphs, ImageCaptureMode.ImageTranslate, isScreenCapture: false);
        }
        catch
        {
        }
    }

    private async Task OpenClipboardImageWorkspaceAsync(ImageCaptureMode mode)
    {
        var workspace = _workspaceWindow;
        var vm = workspace?.ViewModel;
        var original = vm?.OriginalBitmap;
        if (vm is not null)
        {
            if (vm.ReadingImage) return;
            vm.ActionError = null;
            vm.ReadingImage = true;
        }

        bool IsCurrent() => workspace == _workspaceWindow && vm?.OriginalBitmap == original;
        void ShowFailure(string message)
        {
            if (!IsCurrent()) return;
            if (workspace is null)
            {
                MessageBox.Show(message, "Glossa", MessageBoxButton.OK, MessageBoxImage.Information);
                return;
            }

            workspace.ViewModel.ActionError = message;
            BringWindowToFront(workspace);
        }

        try
        {
            if (_clipboard?.GetImage() is not { } clipImg)
            {
                ShowFailure(UIStrings.Image.ClipboardEmpty);
                return;
            }

            var bgra = TranslatedImageRenderer.ExtractBgraPixels(clipImg, out var pxW, out var pxH, out _);
            var captured = new CapturedBitmap(bgra, pxW, pxH, clipImg.DpiX > 0 ? clipImg.DpiX / 96.0 : 1.0);
            var paragraphs = _ocrReader is not null ? await _ocrReader.ReadParagraphsAsync(captured) : [];
            if (IsCurrent())
                await OpenOrUpdateWorkspaceAsync(clipImg, paragraphs, mode, isScreenCapture: false);
        }
        catch (Exception)
        {
            ShowFailure(UIStrings.Image.ReadFailed);
        }
        finally
        {
            if (vm is not null) vm.ReadingImage = false;
        }
    }

    private Task OpenOrUpdateWorkspaceAsync(
        BitmapSource bitmap,
        IReadOnlyList<OcrParagraph> paragraphs,
        ImageCaptureMode mode,
        bool isScreenCapture)
    {
        var deferTranslate = mode == ImageCaptureMode.ImageTranslate && _engineProvider is not null;

        var vm = GetWorkspace(bitmap);
        vm.PreferredTranslateViewMode = _currentSettings.Screenshots.DefaultView;
        vm.LoadDocument(bitmap, paragraphs, mode, saveAsLastScreenshot: isScreenCapture, deferTranslation: deferTranslate);
        ShowWorkspace(vm);
        if (deferTranslate) _ = vm.TranslatePendingParagraphsAsync();
        return Task.CompletedTask;
    }

    private ImageWorkspaceViewModel GetWorkspace(BitmapSource bitmap)
    {
        if (_workspaceWindow is { } window)
        {
            window.CommitPendingEdit();
            _speechService?.StopForOwner(window.ViewModel);
            return window.ViewModel;
        }

        return new ImageWorkspaceViewModel(bitmap, _screenshots, TranslateSingleWorkspaceParagraphAsync,
            StreamWorkspaceParagraphBatchAsync, _currentSettings.Screenshots.DefaultView)
        {
            ActiveEngine = _currentSettings.Engines.Preferred
        };
    }

    private void ShowWorkspace(ImageWorkspaceViewModel vm)
    {
        if (_workspaceWindow is null)
        {
            _workspaceWindow = new ImageWorkspaceWindow(
                vm,
                _clipboard ?? new SystemAppClipboard(),
                (text, lang, side) => _speechService?.ToggleSpeak(text, lang, vm, side, _currentSettings.Speech.Voices),
                pasteClipboardCallback: () => OpenClipboardImageWorkspaceAsync(vm.Mode));
            _workspaceWindow.Closed += (_, _) =>
            {
                _speechService?.StopForOwner(vm);
                _workspaceWindow = null;
            };
        }

        BringWindowToFront(_workspaceWindow);
    }

    private async IAsyncEnumerable<ParagraphAnswer> StreamWorkspaceParagraphBatchAsync(
        IReadOnlyList<TranslationRequest> requests,
        EngineKind engineKind,
        [System.Runtime.CompilerServices.EnumeratorCancellation] CancellationToken ct)
    {
        if (_engineProvider is null || requests.Count == 0)
        {
            yield break;
        }

        var primary = _engineProvider.GetEngine(engineKind, _currentSettings.Engines);
        var fallback = engineKind == EngineKind.GoogleCloud
            ? _engineProvider.GetEngine(EngineKind.OnDevice, _currentSettings.Engines)
            : null;

        var translator = new Translator(primary, fallback)
        {
            Cache = _currentSettings.Privacy.ReuseTranslations ? _translationCache : null
        };

        await foreach (var answer in translator.TranslateParagraphsAsync(requests, ct: ct))
        {
            yield return answer;
        }
    }

    private async Task<string> TranslateSingleWorkspaceParagraphAsync(
        string text,
        string targetLanguage,
        EngineKind engineKind,
        CancellationToken ct)
    {
        if (_engineProvider is null)
        {
            return text;
        }

        var primary = _engineProvider.GetEngine(engineKind, _currentSettings.Engines);
        var fallback = engineKind == EngineKind.GoogleCloud
            ? _engineProvider.GetEngine(EngineKind.OnDevice, _currentSettings.Engines)
            : null;
        var translator = new Translator(primary, fallback)
        {
            Cache = _currentSettings.Privacy.ReuseTranslations ? _translationCache : null
        };

        var analysis = TargetLanguageRule.Analyze(text);
        var effectiveTarget = string.IsNullOrWhiteSpace(targetLanguage) ? analysis.Target : targetLanguage;
        var request = new TranslationRequest(text, null, effectiveTarget, false)
        {
            Analysis = analysis
        };

        var sb = new System.Text.StringBuilder();
        await foreach (var ev in translator.TranslateAsync(request, ct))
        {
            switch (ev)
            {
                case TranslationEvent.FellBack:
                    sb.Clear();
                    break;
                case TranslationEvent.Piece piece:
                    sb.Append(piece.Text);
                    break;
            }
        }

        return sb.ToString();
    }

    private void ReopenLastScreenshot()
    {
        if (_screenshots.Last is not { } last) return;
        var vm = GetWorkspace(last.OriginalBitmap);
        if (vm.ReopenLastScreenshot()) ShowWorkspace(vm);
    }

    private void ForgetLastScreenshot()
    {
        if (_workspaceWindow is { } window) window.ViewModel.ForgetLastScreenshot();
        else _screenshots.Replace(null);
    }

    private static void BringWindowToFront(Window win)
    {
        if (win.WindowState == WindowState.Minimized)
        {
            win.WindowState = WindowState.Normal;
        }

        win.Show();
        win.Topmost = true;
        win.Topmost = false;
        win.Activate();
    }

    private void OpenOrActivateSettings(SettingsSection section = SettingsSection.General)
    {
        _offline?.Refresh();
        if (_settingsWindow is { IsLoaded: true })
        {
            _settingsWindow.ViewModel.ActiveSection = section;
            BringWindowToFront(_settingsWindow);
            return;
        }

        var vm = new SettingsViewModel(
            _settingsStore ?? new InMemorySettingsPersistence(_currentSettings),
            _secretStore ?? new InMemorySecretStore(),
            _startupReg ?? new StubStartupRegistration(),
            _updater ?? new AppUpdaterService(isStubMode: true),
            trialRunner: RunLiveTrialStreamAsync,
            speech: _speechService,
            offline: _offline,
            currentSettings: _currentSettings,
            chatGptAccount: _options.UseStubs
                ? (_stubChatGptAccount ??= new StubChatGptAccount())
                : _engineProvider?.ChatGptAccount)
        {
            ActiveSection = section
        };

        vm.ChatGptAccountChanged += RetireTranslationCache;

        vm.SettingsSaved += updated =>
        {
            _currentSettings = updated;
            if (_workspaceWindow is { } ws)
            {
                ws.ViewModel.KeepLastScreenshot = updated.Screenshots.KeepLastCapture;
                ws.ViewModel.ActiveEngine = updated.Engines.Preferred;
            }
            else _screenshots.Enabled = updated.Screenshots.KeepLastCapture;
            _onboardingWindow?.ViewModel.RefreshLocalization();
            _popoverWindow?.ViewModel.RefreshLocalization();
            _keyboardHook?.UpdateBindings(updated.Triggers.EffectiveListeningKeys(updated.Screenshots.KeepLastCapture));
            if (!updated.Privacy.ReuseTranslations)
            {
                _translationCache?.Retire();
                _translationCache = new TranslationCache();
            }
        };

        vm.OpenOnboardingRequested += OpenOrActivateOnboarding;
        vm.Updates.RestartRequested += RestartForUpdate;

        _settingsWindow = new SettingsWindow(vm);
        _settingsWindow.Closed += (_, _) => _settingsWindow = null;
        BringWindowToFront(_settingsWindow);
    }

    private async IAsyncEnumerable<string> RunLiveTrialStreamAsync(
        EngineKind kind,
        string sentence,
        [System.Runtime.CompilerServices.EnumeratorCancellation] CancellationToken ct)
    {
        if (_options.UseStubs && kind == EngineKind.ChatGpt)
        {
            var stubAccount = _stubChatGptAccount ??= new StubChatGptAccount();
            if (!await stubAccount.IsSignedInAsync(ct))
            {
                throw new EngineException(EngineErrorKind.NotConfigured, "Sign in with ChatGPT.");
            }

            yield return EngineDefaults.ExpectedStubChinese;
            yield break;
        }

        if (_engineProvider is null)
        {
            yield return EngineDefaults.ExpectedStubChinese;
            yield break;
        }

        var engine = _engineProvider.GetEngine(kind, _currentSettings.Engines);
        var req = new TranslationRequest(sentence, "en", "zh-Hans", false);
        await foreach (var piece in engine.TranslateAsync(req, ct))
        {
            yield return piece;
        }
    }

    private void RetireTranslationCache()
    {
        var old = Interlocked.Exchange(ref _translationCache, new TranslationCache());
        old?.Retire();
    }

    private void OpenOrActivateOnboarding()
    {
        _offline?.Refresh();
        if (_onboardingWindow is { IsLoaded: true })
        {
            BringWindowToFront(_onboardingWindow);
            return;
        }

        var vm = new OnboardingViewModel(
            _clipboard ?? new SystemAppClipboard(),
            _currentSettings,
            _offline,
            _settingsStore,
            _engineProvider!.OnDevice);
        vm.LanguageChanged += () =>
        {
            _settingsWindow?.ViewModel.RefreshLocalization();
            _popoverWindow?.ViewModel.RefreshLocalization();
        };
        vm.OpenPracticeTicketWorkspaceRequested += () =>
        {
            var ticket = SampleFixtures.CreatePracticeTicket();
            _ = OpenOrUpdateWorkspaceAsync(ticket.Bitmap, ticket.Paragraphs, ImageCaptureMode.CaptureText, isScreenCapture: false);
        };
        vm.OpenEngineSettingsRequested += () => OpenOrActivateSettings(SettingsSection.Engines);
        vm.OpenTranslateTextRequested += OpenTranslateTextComposer;

        _onboardingWindow = new OnboardingWindow(vm);
        _onboardingWindow.Closed += (_, _) => _onboardingWindow = null;
        BringWindowToFront(_onboardingWindow);
        if (!_currentSettings.HasShownOnboarding)
        {
            _currentSettings.HasShownOnboarding = true;
            _settingsStore?.Save(_currentSettings);
        }
    }

    protected override void OnExit(ExitEventArgs e)
    {
        // WHY: Stop accepting hotkeys and queued lookups before pumping the nested frame for late clipboard restores.
        _isShuttingDown = true;
        _keyboardHook?.Dispose();
        _updater?.Dispose();
        _lookup?.Dispose();
        WaitForPendingClipboardRestore();
        _isExiting = true;
        if (_engineProvider is not null)
        {
            _engineProvider.ChatGptAccount.AuthStateChanged -= RetireTranslationCache;
        }
        _offline?.Dispose();
        _trayIcon?.Dispose();
        _screenshots.Enabled = false;
        _focusTracker?.Dispose();
        _speechService?.Dispose();
        (_ocrReader as IDisposable)?.Dispose();
        _engineProvider?.Dispose();
        ThemeManager.Shared.Dispose();
        _singleInstance?.Dispose();
        base.OnExit(e);
    }

    private void WaitForPendingClipboardRestore()
    {
        if (_lookup is null)
        {
            return;
        }

        var idle = _lookup.WaitForIdleAsync();
        if (idle.IsCompleted)
        {
            return;
        }

        // WHY: Keep the WPF message loop pumping during late clipboard restore so WM_CLIPBOARDUPDATE stays deliverable.
        var frame = new DispatcherFrame();
        _ = Task.WhenAny(idle, Task.Delay(TimeSpan.FromMilliseconds(1100)))
            .ContinueWith(_ => frame.Continue = false, CancellationToken.None, TaskContinuationOptions.None, TaskScheduler.Default);
        try
        {
            Dispatcher.PushFrame(frame);
        }
        catch
        {
        }
    }
}
