using System.IO;
using System.Runtime.InteropServices;
using System.Text;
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
    private SelectionFloatWindow? _selectionFloatWindow;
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
    private static readonly bool RightClickTranslateFeatureEnabled = false;
    private SelectionMouseMonitor? _selectionMouseMonitor;
    private readonly Win32UiaSelectionBackend _selectionFloatUia = new();
    private CancellationTokenSource? _selectionFloatProbeCts;
    private long _selectionFloatGeneration;
    private long _lastShownFloatGeneration;
    private readonly object _rightClickGate = new();
    private long _latestRightClickGestureId;
    private nint _activeRightClickRootHwnd;
    private PendingRightClickCapture? _pendingRightClick;

    private sealed record RightClickCaptureOutcome(
        nint TargetHwnd,
        uint TargetPid,
        bool IsChromium,
        double DpiScale,
        string? SelectedText,
        bool ShouldTryWindowDocumentFallback);

    private sealed record PendingRightClickCapture(
        long GestureId,
        long Generation,
        PhysicalPoint DownPoint,
        Task<RightClickCaptureOutcome?> CaptureTask);
    private PopoverLookup? _lookup;
    private InlineWriterCoordinator? _inlineWriter;
    private PasteTarget? _activePasteTarget;
    private IScreenCaptureService? _screenCapture;
    private IImageTextReader? _ocrReader;
    private ISpeechService? _speechService;
    private bool _isCapturingRegion;
    private readonly ImageLoadCoordinator _imageLoads = new();
    private bool _isChoosingImageFile;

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
        _speechService.ConfigureEngines(
            _engineProvider,
            () => _currentSettings.Speech,
            () => _currentSettings.Engines);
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
        _focusTracker.ForegroundWindowChanged += OnForegroundWindowChangedForFloat;
        _focusTracker.Start();

        _offline = new OfflineSetupViewModel(useStubs
            ? new StubOfflineModelCoordinator()
            : new LiveOfflineModelCoordinator());
        _offline.TranslationBecameReady += () =>
        {
            if (_popoverWindow is not null)
            {
                SyncPopoverRuntimeMetadata(_popoverWindow.ViewModel);
                if (_popoverWindow.IsVisible) _popoverWindow.ViewModel.RetryMissingOfflineTranslation();
            }
            if (_workspaceWindow is not null)
            {
                SyncWorkspaceRuntimeMetadata(_workspaceWindow.ViewModel);
            }
        };

        if (!useStubs)
        {
            BrowserExtensionHost.EnsureRegisteredForCurrentExecutable();
            BrowserExtensionHost.CleanupStaleTempImages();
            // WHY: Warm up the hidden popover visual tree, WIC bitmap factory, DXGI D3D11 device, local OCR, local en-zh ONNX session (when used), and ChatGPT catalog off the F5/F6 hot paths.
            _ = EnsurePopoverWindow();
            _ = BitmapSource.Create(1, 1, 96, 96, PixelFormats.Bgr32, null, new byte[4], 4);
            (_screenCapture as ScreenCaptureService)?.WarmupInBackground();
            (_ocrReader as LocalOcrReader)?.WarmupInBackground();
            if (_currentSettings.Engines.Preferred is EngineKind.OnDevice or EngineKind.GoogleCloud ||
                _currentSettings.Engines.EffectiveWritingEngine == EngineKind.OnDevice)
            {
                _engineProvider.OnDevice.WarmupInBackground();
            }
            if (_currentSettings.Engines.Preferred == EngineKind.ChatGpt && _engineProvider.ChatGptAccount.IsSignedIn)
            {
                WarmupChatGptCatalogInBackground();
            }
            // WHY: Pre-establish TLS/HTTP2 sockets for active online lookup & F8 writing engines off the hot path.
            _engineProvider.WarmupConnectionInBackground(_currentSettings.Engines.Preferred, _currentSettings.Engines);
            _engineProvider.WarmupConnectionInBackground(_currentSettings.Engines.EffectiveWritingEngine, _currentSettings.Engines);
        }

        _keyboardHook = useStubs
            ? new StubKeyboardHookMonitor()
            : new KeyboardHookMonitor(
                _focusTracker,
                ConvertPhysicalToLogicalPoint,
                dispatchContext: null);

        var writingFieldWriter = new FieldWriter();
        var writingDraftWriter = new DraftWriter(writingFieldWriter);
        _inlineWriter = new InlineWriterCoordinator(
            dispatcher: Dispatcher,
            locator: new Win32InputFieldLocator(),
            fieldWriter: writingFieldWriter,
            draftWriter: writingDraftWriter,
            appClipboard: _clipboard ?? new SystemAppClipboard(),
            getWritingEngine: () => _currentSettings.Engines.EffectiveWritingEngine,
            setWritingEngine: kind =>
            {
                _currentSettings.Engines.Writing = kind;
                _settingsStore?.Save(_currentSettings);
                _settingsWindow?.ViewModel.SyncWritingEngineFromExternal(kind);
                _engineProvider?.WarmupConnectionInBackground(kind, _currentSettings.Engines);
            },
            getReadyEngines: ComputeReadyEnginesOrdered,
            createWritingTranslator: CreateWritingTranslator,
            isPopoverActiveDraft: () => _popoverWindow is { IsVisible: true, IsActive: true, ViewModel.IsEditableMode: true },
            handlePopoverF8: HandlePopoverF8,
            openComposer: (cursor, target) => OpenTranslateTextComposer(cursor, target),
            hidePopover: () => _popoverWindow?.Hide(),
            showPopoverAgain: () => _popoverWindow?.ShowAgain(),
            isPopoverFocused: () => _popoverWindow is { IsVisible: true, IsActive: true },
            openPopoverForSetup: (text, cursor, engine) => _ = OpenPopoverForWritingSetupAsync(text, cursor, engine),
            openEngineSettings: () => OpenOrActivateSettings(SettingsSection.Engines, _currentSettings.Engines.EffectiveWritingEngine),
            onActiveCaptureChanged: active =>
            {
                if (_keyboardHook is not null)
                {
                    _keyboardHook.TryCancelActiveCapture = active
                        ? () => _inlineWriter?.TryCancelActiveReplacement() == true
                        : null;
                }
            });

        _screenshots.Enabled = _currentSettings.Screenshots.KeepLastCapture;
        _keyboardHook.CanReopenLastCapture = false;
        _screenshots.AvailabilityChanged += available => _keyboardHook.CanReopenLastCapture = available;
        _keyboardHook.UnpinnedLookupEscapeObserved += () =>
            Dispatcher.InvokeAsync(() => _popoverWindow?.DismissTransientLookup());
        _keyboardHook.SelectionFloatDismissKeyObserved += CancelSelectionFloatFromBackground;
        _keyboardHook.Start(
            _currentSettings.Triggers.EffectiveListeningKeys(_currentSettings.Screenshots.KeepLastCapture),
            action => Dispatcher.InvokeAsync(() => HandleTriggerActionAsync(action)));

        if (!useStubs && RightClickTranslateFeatureEnabled)
        {
            _selectionMouseMonitor = new SelectionMouseMonitor();
            _selectionMouseMonitor.RightClickDownObserved += OnRightClickDownObserved;
            _selectionMouseMonitor.RightClickCompleted += OnRightClickCompleted;
            _selectionMouseMonitor.CompanionBarClicked += () =>
                Dispatcher.InvokeAsync(() => _selectionFloatWindow?.TryInvokeTranslateFromHook());
            _selectionMouseMonitor.DismissRequested += CancelSelectionFloatFromBackground;
            SyncSelectionFloatState();
        }

        if (options.HasExplicitLaunchWindow)
        {
            ApplyExplicitLaunchWindowFlags(SingleInstanceLaunchCommand.FromOptions(options));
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
            HasUpdateAvailable: !string.IsNullOrWhiteSpace(_updater?.AvailableVersion),
            IsOpeningImage: _isChoosingImageFile || _imageLoads.IsOpeningImageFile);

        var actions = new TrayMenuActions(
            TranslateText: () => OpenTranslateTextComposer(),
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
            Quit: QuitFromTray,
            OpenImage: () => _ = ChooseAndOpenImageFileAsync());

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
        var hasPopoverDraft = _popoverWindow is { IsVisible: true, ViewModel.IsEditableMode: true } pop &&
                              !string.IsNullOrWhiteSpace(pop.ViewModel.DraftText);
        var hasWorkspaceDraft = _workspaceWindow is { IsVisible: true, HasOpenDraftOrEdits: true };
        var hasRetainedEdits = _screenshots.HasRetainedManualEdits;
        if ((hasPopoverDraft || hasWorkspaceDraft || hasRetainedEdits) &&
            MessageBox.Show(_settingsWindow!, UIStrings.Text(
                "Restarting will discard your open draft or image edits. Restart now?",
                "重启会丢弃正在编辑的草稿或图片修改。仍要重启吗？"),
                "Glossa", MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes)
            return;

        if (await _updater.ApplyAsync(restart: true)) Shutdown(0);
    }

    private async Task HandleTriggerActionAsync(Glossa.Capture.TriggerAction action)
    {
        if (_isShuttingDown) return;
        DismissSelectionFloat();
        if (action.Kind is not (TriggerActionKind.EnterText or TriggerActionKind.ReplaceText))
        {
            _inlineWriter?.CancelIfActive();
        }
        switch (action.Kind)
        {
            case TriggerActionKind.Translate:
                await PerformPointOrSelectionLookupAsync(action);
                break;
            case TriggerActionKind.EnterText:
                if (_inlineWriter is not null)
                {
                    await _inlineWriter.ComposeAsync(action.PhysicalCursor, _activePasteTarget);
                }
                else
                {
                    OpenTranslateTextComposer(action.PhysicalCursor, null);
                }
                break;
            case TriggerActionKind.ReplaceText:
                _inlineWriter?.Replace(action.PhysicalCursor);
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
        SyncPopoverRuntimeMetadata(vm);
        var point = new Win32Interop.POINT { X = action.PhysicalCursor.X, Y = action.PhysicalCursor.Y };

        using var revealCts = new CancellationTokenSource();
        if (!vm.IsEditableMode)
        {
            var revealToken = revealCts.Token;
            _ = Task.Run(async () =>
            {
                try
                {
                    await Task.Delay(25, revealToken).ConfigureAwait(false);
                }
                catch (OperationCanceledException)
                {
                    return;
                }

                _ = Dispatcher.InvokeAsync(() =>
                {
                    if (revealToken.IsCancellationRequested || _isShuttingDown || vm.IsEditableMode)
                    {
                        return;
                    }

                    vm.BeginCapturing(_currentSettings.Engines.Preferred);
                    popover.ShowNearCursor(point);
                });
            }, CancellationToken.None);
        }

        SourceText? source;
        try
        {
            source = await _lookup.ReadAsync(action, vm, _currentSettings.Triggers.Primary?.ToCanonicalString() ?? "F5");
        }
        catch (OperationCanceledException)
        {
            revealCts.Cancel();
            return;
        }
        finally
        {
            revealCts.Cancel();
        }

        if (source is null)
        {
            if (!vm.IsEditableMode || !popover.IsVisible) popover.ShowNearCursor(point);
            return;
        }

        var ct = _lookup.BeginTranslation();
        var analysis = vm.BeginLookup(source, _currentSettings.Engines.Preferred);
        popover.ShowNearCursor(point);

        var isTerm = TranslationRequest.IsSingleTermText(source.Text);
        await StreamTranslationIntoPopoverAsync(vm, source.Text, null, analysis.Target, vm.RequestedEngine, isTerm, ct);
    }

    private HashSet<EngineKind>? ComputeConfiguredEngines()
    {
        if (_engineProvider is null)
        {
            return null;
        }

        var offlineReady = _offline?.CanTranslate ?? (_engineProvider.OnDevice.IsConfigured == true);
        var ready = new HashSet<EngineKind>();
        if (offlineReady) ready.Add(EngineKind.OnDevice);
        if (_options.UseStubs || _engineProvider.ChatGptAccount.IsSignedIn) ready.Add(EngineKind.ChatGpt);
        if (_engineProvider.GetEngine(EngineKind.ApiKey, _currentSettings.Engines).IsConfigured) ready.Add(EngineKind.ApiKey);
        if (_engineProvider.GetEngine(EngineKind.GoogleCloud, _currentSettings.Engines).IsConfigured) ready.Add(EngineKind.GoogleCloud);
        if (_engineProvider.GetEngine(EngineKind.Gemini, _currentSettings.Engines).IsConfigured) ready.Add(EngineKind.Gemini);
        if (_options.UseStubs || !string.IsNullOrEmpty(ClaudeCodeEngine.LocateBinary(_currentSettings.Engines, allowPathSearch: true)))
        {
            ready.Add(EngineKind.ClaudeCode);
        }

        return ready;
    }

    private IReadOnlyList<EngineKind> ComputeReadyEnginesOrdered()
    {
        var ready = ComputeConfiguredEngines();
        EngineKind[] order =
        [
            EngineKind.OnDevice,
            EngineKind.ChatGpt,
            EngineKind.Gemini,
            EngineKind.ClaudeCode,
            EngineKind.GoogleCloud,
            EngineKind.ApiKey
        ];
        if (ready is null)
        {
            return order;
        }

        return order.Where(ready.Contains).ToList();
    }

    private Translator CreateWritingTranslator(EngineKind engineKind)
    {
        var provider = _engineProvider ?? throw new InvalidOperationException("Engine provider is not initialized.");
        var primary = new WritingEngine(provider.GetEngine(engineKind, _currentSettings.Engines));
        var fallback = engineKind == EngineKind.GoogleCloud
            ? new WritingEngine(provider.GetEngine(EngineKind.OnDevice, _currentSettings.Engines))
            : null;
        return new Translator(primary, fallback)
        {
            Cache = _currentSettings.Privacy.ReuseTranslations ? _translationCache : null,
        };
    }

    private bool HandlePopoverF8()
    {
        if (_popoverWindow is not { IsVisible: true, ViewModel: { IsEditableMode: true } vm })
        {
            return false;
        }

        if (!vm.CanSubmitDraft)
        {
            _popoverWindow.DismissPopover();
        }
        else
        {
            vm.SubmitDraft();
        }

        return true;
    }

    private async Task OpenPopoverForWritingSetupAsync(string text, PhysicalPoint cursor, EngineKind engine)
    {
        if (_isShuttingDown || _lookup is null)
        {
            return;
        }

        var trimmed = text.Trim();
        if (string.IsNullOrEmpty(trimmed))
        {
            return;
        }

        _activePasteTarget = null;
        var popover = EnsurePopoverWindow();
        var vm = popover.ViewModel;
        SyncPopoverRuntimeMetadata(vm);

        var point = new Win32Interop.POINT { X = cursor.X, Y = cursor.Y };
        var source = new SourceText(trimmed, LookupOrigin.Selection);
        var ct = _lookup.BeginTranslation();
        vm.BeginLookup(source, engine);
        popover.ShowNearCursor(point);
        await StreamTranslationIntoPopoverAsync(vm, source.Text, TargetLanguageRule.Chinese, TargetLanguageRule.English, engine, isTermLookup: false, ct);
    }

    private async Task PerformPasteBackAsync(PopoverViewModel vm, string translation)
    {
        var target = _activePasteTarget;
        if (target is null || string.IsNullOrWhiteSpace(translation))
        {
            return;
        }

        if (!WritingText.IsComplete(translation, vm.SourceText))
        {
            vm.PasteBackFailedNotice = UIStrings.Writing.ChangedCode;
            return;
        }

        vm.IsPastingBack = true;
        vm.PasteBackFailedNotice = null;
        try
        {
            var result = await target.PasteAsync(translation);
            if (result is WriteResult.Written or WriteResult.Sent)
            {
                _activePasteTarget = null;
                vm.PasteTargetName = null;
                vm.PasteBackFailedNotice = null;
            }
            else
            {
                vm.PasteBackFailedNotice = UIStrings.Popover.PasteBackFailed;
            }
        }
        catch
        {
            vm.PasteBackFailedNotice = UIStrings.Popover.PasteBackFailed;
            _popoverWindow?.ShowAgain();
        }
        finally
        {
            vm.IsPastingBack = false;
        }
    }

    private void SyncPopoverRuntimeMetadata(PopoverViewModel vm)
    {
        vm.DefaultEngine = _currentSettings.Engines.Preferred;
        vm.RecentTargets = _currentSettings.RecentTargets;
        var offlineReady = _offline?.CanTranslate ?? (_engineProvider?.OnDevice.IsConfigured == true);
        vm.IsOfflineEngineReady = offlineReady;

        if (ComputeConfiguredEngines() is { } ready)
        {
            vm.ConfiguredEngines = ready;
        }
    }

    private void SyncWorkspaceRuntimeMetadata(ImageWorkspaceViewModel vm)
    {
        vm.DefaultEngine = _currentSettings.Engines.Preferred;
        vm.EngineSettingsSnapshot = _currentSettings.Engines with { ApiKey = _currentSettings.Engines.ApiKey with { } };
        vm.UseVisionAssist = _currentSettings.Screenshots.UseVisionForAiEngines;
        if (ComputeConfiguredEngines() is { } ready)
        {
            vm.ConfiguredEngines = ready;
        }
    }

    private void WarmupChatGptCatalogInBackground()
    {
        var provider = _engineProvider;
        if (provider is null || _options.UseStubs) return;
        _ = Task.Run(async () =>
        {
            try
            {
                using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(10));
                var token = await provider.ChatGptAccount.GetAccessTokenAsync(cts.Token).ConfigureAwait(false);
                _ = await provider.ChatGptAccount.GetModelCatalogAsync(token, ct: cts.Token).ConfigureAwait(false);
            }
            catch
            {
            }
        });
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
            ActiveEngine = _currentSettings.Engines.Preferred,
            RecentTargets = _currentSettings.RecentTargets,
        };
        vm.SetInitialTextSize(new ReadingSize(_currentSettings.PopoverTextSize));
        SyncPopoverRuntimeMetadata(vm);

        vm.DraftSuperseded += () => _lookup?.Cancel();
        vm.TextSizeChanged += size =>
        {
            _currentSettings.PopoverTextSize = size.Percent;
            _settingsStore?.Save(_currentSettings);
        };
        vm.MakeDefaultRequested += kind =>
        {
            _currentSettings.Engines.Preferred = kind;
            _settingsStore?.Save(_currentSettings);
            if (_settingsWindow?.ViewModel is { } svm)
            {
                svm.TrySelectDefaultEngine(kind);
            }
            if (_workspaceWindow is { } ws)
            {
                ws.ViewModel.ActiveEngine = kind;
                ws.ViewModel.ActiveModelOverride = null;
                SyncWorkspaceRuntimeMetadata(ws.ViewModel);
            }
        };
        vm.TargetLanguagePicked += lang =>
        {
            _currentSettings.RecentTargets = LanguageCatalog.UpdateRecents(_currentSettings.RecentTargets, lang);
            _settingsStore?.Save(_currentSettings);
        };
        vm.RetranslateRequested += (text, srcLang, dstLang, engine, isTerm, bypassCacheReads) =>
        {
            if (_lookup is null) return;
            var ct = _lookup.BeginTranslation();
            _ = StreamTranslationIntoPopoverAsync(vm, text, srcLang, dstLang, engine, isTerm, ct, bypassCacheReads);
        };
        vm.PasteBackRequested += translation => _ = PerformPasteBackAsync(vm, translation);

        vm.ErrorActionRequested += kind =>
        {
            switch (kind)
            {
                case PopoverErrorActionKind.OpenEngineSettings:
                    OpenOrActivateSettings(SettingsSection.Engines, vm.RequestedEngine);
                    break;
                case PopoverErrorActionKind.DownloadLanguagePacks:
                    OpenOrActivateOnboarding();
                    break;
                case PopoverErrorActionKind.CaptureScreenRegion:
                    _ = StartRegionCaptureAsync(ImageCaptureMode.ImageTranslate);
                    break;
                case PopoverErrorActionKind.TryEnglish:
                    vm.PickSourceLanguage("en");
                    break;
            }
        };

        _popoverWindow = new PopoverWindow(
            vm,
            _clipboard ?? new SystemAppClipboard(),
            (text, lang, side) => _speechService?.ToggleSpeak(text, lang, vm, side, _currentSettings.Speech.Voices),
            toggleSlowSpeechCallback: ToggleSlowShadowingFromWindow)
        {
            ReuseOnDismiss = true
        };
        _popoverWindow.UpdateSpeechSpeedLabel(_currentSettings.Speech.SlowShadowing);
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
            if (e.NewValue is false)
            {
                _speechService?.StopForOwner(vm);
                if (!vm.IsPastingBack)
                {
                    _activePasteTarget = null;
                    vm.PasteTargetName = null;
                    vm.PasteBackFailedNotice = null;
                }
            }
        };
        return _popoverWindow;
    }

    private void ToggleSlowShadowingFromWindow()
    {
        _currentSettings.Speech.SlowShadowing = !_currentSettings.Speech.SlowShadowing;
        _settingsStore?.Save(_currentSettings);
        _speechService?.RetireCache();
        _popoverWindow?.UpdateSpeechSpeedLabel(_currentSettings.Speech.SlowShadowing);
        _workspaceWindow?.UpdateSpeechSpeedLabel(_currentSettings.Speech.SlowShadowing);
        if (_settingsWindow?.ViewModel is { } settingsVm)
        {
            settingsVm.SlowShadowing = _currentSettings.Speech.SlowShadowing;
        }
    }

    private async Task StreamTranslationIntoPopoverAsync(
        PopoverViewModel vm,
        string text,
        string? sourceLanguage,
        string targetLanguage,
        EngineKind engineKind,
        bool isTermLookup,
        CancellationToken ct,
        bool bypassCacheReads = false)
    {
        if (_engineProvider is null)
        {
            return;
        }

        SyncPopoverRuntimeMetadata(vm);

        var analysis = sourceLanguage is null
            ? (_currentSettings.Privacy.ReuseTranslations ? _translationCache?.GetAnalysis(text) : null) ?? TargetLanguageRule.Analyze(text)
            : null;
        // WHY: PopoverViewModel already resolves auto-target on fresh lookups while preserving explicit Target Language Menu selections.
        var effectiveTarget = !string.IsNullOrWhiteSpace(targetLanguage)
            ? targetLanguage
            : (analysis?.Target ?? TargetLanguageRule.Chinese);
        var isWritingPasteBack = vm.HasPasteTarget &&
                                 vm.IsEditableMode &&
                                 string.Equals(TargetLanguageRule.NormalizeLanguageId(effectiveTarget), TargetLanguageRule.English, StringComparison.OrdinalIgnoreCase);
        var align = !isTermLookup && !isWritingPasteBack && engineKind == EngineKind.OnDevice && vm.FocusRange is not null;
        var request = new TranslationRequest(text, sourceLanguage, effectiveTarget, isTermLookup)
        {
            Analysis = analysis,
            ContextSentence = isTermLookup ? vm.ActiveLookupContextSentence : null,
            IsWriting = isWritingPasteBack,
        };

        // WHY: Publish a cache hit within the current frame so repeated lookups never flash a loading bar.
        if (!bypassCacheReads &&
            _currentSettings.Privacy.ReuseTranslations &&
            _translationCache?.GetAnswer(request, engineKind, aligned: align) is { } cachedHit)
        {
            vm.SyncDisplayedEngine(engineKind);
            vm.OfflinePreviewNote = null;
            vm.FallbackNotice = null;
            vm.ErrorMessage = null;
            vm.ErrorActionLabel = null;
            vm.ErrorActionKind = PopoverErrorActionKind.None;
            vm.ResetTranslation(cachedHit.Text);
            if (align && cachedHit.Alignment is not null && vm.FocusRange is { } fr &&
                cachedHit.Alignment.TryGetValue(fr, out var cachedTargetRange))
            {
                vm.TargetFocusRange = cachedTargetRange;
            }
            else if (vm.FocusRange is { } cfr && vm.TargetFocusRange is null && vm.FocusedWord is { } cfw)
            {
                double rel = text.Length > 0 ? (cfr.Start + cfr.Length * 0.5) / text.Length : 0.5;
                vm.TargetFocusRange = OnDeviceTranslationEngine.TryAlignWordInTranslation(cfw, cachedHit.Text, rel);
            }
            vm.CompleteStream();
            return;
        }

        vm.BeginStreaming();

        using var auxCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        var auxToken = auxCts.Token;

        // WHY: Offer an explicit switch to Offline Translation after 1.5 s when waiting on a remote AI engine (spec §Engines).
        if (engineKind.IsAi())
        {
            _ = Task.Run(async () =>
            {
                try
                {
                    await Task.Delay(1500, auxToken).ConfigureAwait(false);
                }
                catch (OperationCanceledException)
                {
                    return;
                }

                _ = Dispatcher.InvokeAsync(() =>
                {
                    if (!auxToken.IsCancellationRequested && vm.Phase == PopoverPhase.Loading)
                    {
                        vm.IsSlowRemoteRequest = true;
                    }
                });
            }, CancellationToken.None);
        }

        // WHY: For short en <-> zh-Hans requests on Google Cloud, show a labeled Offline Preview after 80 ms while waiting.
        if (engineKind == EngineKind.GoogleCloud &&
            !bypassCacheReads &&
            vm.IsOfflineEngineReady &&
            Encoding.UTF8.GetByteCount(text) <= 256 &&
            vm.CanUseOfflineForCurrentPair)
        {
            var waitingLabel = UIStrings.Engines.Name(EngineKind.GoogleCloud.ToWireId());
            _ = Task.Run(async () =>
            {
                try
                {
                    await Task.Delay(80, auxToken).ConfigureAwait(false);
                    var localAns = await _engineProvider.OnDevice.TranslateWithAlignmentAsync(request, auxToken).ConfigureAwait(false);
                    if (auxToken.IsCancellationRequested || string.IsNullOrWhiteSpace(localAns.Text))
                    {
                        return;
                    }

                    _ = Dispatcher.InvokeAsync(() =>
                    {
                        if (!auxToken.IsCancellationRequested)
                        {
                            vm.ShowOfflinePreview(localAns.Text, waitingLabel);
                        }
                    });
                }
                catch
                {
                }
            }, CancellationToken.None);
        }

        try
        {
            var rawPrimary = _engineProvider.GetEngine(engineKind, _currentSettings.Engines);
            var rawFallback = engineKind == EngineKind.GoogleCloud
                ? _engineProvider.GetEngine(EngineKind.OnDevice, _currentSettings.Engines)
                : null;
            var primary = isWritingPasteBack ? new WritingEngine(rawPrimary) : rawPrimary;
            var fallback = rawFallback is not null
                ? (isWritingPasteBack ? new WritingEngine(rawFallback) : rawFallback)
                : null;

            var translator = new Translator(primary, fallback)
            {
                Cache = _currentSettings.Privacy.ReuseTranslations ? _translationCache : null,
                BypassCacheReads = bypassCacheReads,
                AlignsWords = align
            };

            await foreach (var ev in translator.TranslateAsync(request, ct))
            {
                ct.ThrowIfCancellationRequested();
                switch (ev)
                {
                    case TranslationEvent.Started started:
                        vm.SyncDisplayedEngine(started.Engine);
                        break;
                    case TranslationEvent.Piece piece:
                        auxCts.Cancel();
                        vm.AppendStreamPiece(piece.Text);
                        break;
                    case TranslationEvent.FellBack fellBack:
                        auxCts.Cancel();
                        vm.ApplyFallback(
                            fellBack.To,
                            UIStrings.Popover.FellBack(
                                UIStrings.Engines.Name(fellBack.To.ToWireId()),
                                fellBack.Message));
                        break;
                    case TranslationEvent.WordAlignment alignEv:
                        if (vm.FocusRange is { } fr && alignEv.Map.TryGetValue(fr, out var targetRange))
                        {
                            vm.TargetFocusRange = targetRange;
                        }

                        break;
                }
            }

            ct.ThrowIfCancellationRequested();
            if (vm.FocusRange is { } finFr && vm.TargetFocusRange is null && vm.FocusedWord is { } finFw &&
                !string.IsNullOrWhiteSpace(vm.TranslationText))
            {
                // WHY: Populate in-sentence meaning on the Hover chip for Cloud AI engines too without an extra API round-trip.
                double rel = text.Length > 0 ? (finFr.Start + finFr.Length * 0.5) / text.Length : 0.5;
                vm.TargetFocusRange = OnDeviceTranslationEngine.TryAlignWordInTranslation(finFw, vm.TranslationText, rel);
            }
            vm.CompleteStream();
            PrewarmHoverTermCacheIfLocal(vm, engineKind);
        }
        catch (Exception) when (ct.IsCancellationRequested)
        {
            // WHY: Editing the draft or starting a lookup invalidates the previous stream.
        }
        catch (EngineException engineEx)
        {
            var canOfferTryEnglish = vm.PickedSourceLanguage is null &&
                                     engineEx.Kind is EngineErrorKind.UnsupportedLanguage or EngineErrorKind.InvalidResponse &&
                                     text.Any(static c => c is (>= 'A' and <= 'Z') or (>= 'a' and <= 'z'));
            var actionKind = engineEx.Kind == EngineErrorKind.LanguagePackMissing
                ? PopoverErrorActionKind.DownloadLanguagePacks
                : (canOfferTryEnglish ? PopoverErrorActionKind.TryEnglish : PopoverErrorActionKind.OpenEngineSettings);
            var actionLabel = actionKind switch
            {
                PopoverErrorActionKind.DownloadLanguagePacks => UIStrings.Errors.DownloadLanguagePacks,
                PopoverErrorActionKind.TryEnglish => UIStrings.Popover.TryEnglish,
                _ => UIStrings.Errors.OpenEngineSettings,
            };
            var message = actionKind == PopoverErrorActionKind.DownloadLanguagePacks
                ? UIStrings.Onboarding.OfflineMissing
                : engineEx.Message;
            vm.ConfigureError(text, message, actionLabel, actionKind);
        }
        catch (OperationCanceledException)
        {
        }
        catch (Exception ex)
        {
            vm.ConfigureError(text, ex.Message, UIStrings.Errors.OpenEngineSettings, PopoverErrorActionKind.OpenEngineSettings);
        }
        finally
        {
            auxCts.Cancel();
        }
    }

    private void PrewarmHoverTermCacheIfLocal(PopoverViewModel vm, EngineKind engineKind)
    {
        if (engineKind != EngineKind.OnDevice ||
            !_currentSettings.Privacy.ReuseTranslations ||
            _engineProvider is null ||
            _translationCache is null ||
            vm.IsLookingUpFocusedWord ||
            vm.FocusedWord is not { } word ||
            !TranslationRequest.IsSingleTermText(word))
        {
            return;
        }

        var srcLang = vm.PickedSourceLanguage;
        var tgtLang = vm.TargetLanguage;
        var ctx = vm.SourceText;
        var termReq = new TranslationRequest(word, srcLang, tgtLang, IsTermLookup: true)
        {
            ContextSentence = ctx,
        };
        var targetCache = _translationCache;
        if (targetCache.GetAnswer(termReq, EngineKind.OnDevice, aligned: false) is not null)
        {
            return;
        }

        _ = Task.Run(async () =>
        {
            try
            {
                var ans = await _engineProvider.OnDevice.TranslateWithAlignmentAsync(termReq).ConfigureAwait(false);
                if (!string.IsNullOrWhiteSpace(ans.Text) && _currentSettings.Privacy.ReuseTranslations)
                {
                    targetCache.Store(ans, termReq, EngineKind.OnDevice);
                }
            }
            catch
            {
            }
        });
    }

    private void OpenTranslateTextComposer(PhysicalPoint? cursor = null, PasteTarget? pasteTarget = null)
    {
        var pop = EnsurePopoverWindow();
        SyncPopoverRuntimeMetadata(pop.ViewModel);
        _activePasteTarget = pasteTarget;
        if (!pop.ViewModel.IsEditableMode || !pop.ViewModel.CanSubmitDraft)
        {
            _lookup?.Cancel();
            pop.ViewModel.OpenEmptyDraft(
                targetLang: pasteTarget is not null
                    ? TargetLanguageRule.English
                    : (_currentSettings.RecentTargets.FirstOrDefault() ?? "zh-Hans"),
                engine: pasteTarget is not null
                    ? _currentSettings.Engines.EffectiveWritingEngine
                    : _currentSettings.Engines.Preferred,
                pasteTargetName: pasteTarget?.AppName);
        }
        else
        {
            pop.ViewModel.PasteTargetName = pasteTarget?.AppName;
        }

        Win32Interop.POINT? pt = cursor is { } c ? new Win32Interop.POINT { X = c.X, Y = c.Y } : null;
        pop.ShowNearCursor(pt);
    }

    private async Task StartRegionCaptureAsync(ImageCaptureMode initialMode)
    {
        if (_screenCapture is null || _isCapturingRegion)
        {
            return;
        }

        _isCapturingRegion = true;
        CancelPendingImageLoad();
        try
        {
            var frozen = await _screenCapture.CaptureFrozenDesktopAsync();
            var fullCapture = frozen.BuildOverlayPreview();
            if (fullCapture is null)
            {
                return;
            }

            // WHY: Bgr32 skips alpha compositing for the opaque desktop freeze backdrop, and skipping speculative 4K full-screen OCR keeps CPU 100% idle for the overlay and crop.
            var wpfFrozen = BitmapSource.Create(
                fullCapture.PixelWidth,
                fullCapture.PixelHeight,
                96.0 * fullCapture.DpiScale,
                96.0 * fullCapture.DpiScale,
                PixelFormats.Bgr32,
                null,
                fullCapture.BgraPixels,
                fullCapture.Stride);
            wpfFrozen.Freeze();

            var dipBounds = new Rect(
                SystemParameters.VirtualScreenLeft,
                SystemParameters.VirtualScreenTop,
                SystemParameters.VirtualScreenWidth,
                SystemParameters.VirtualScreenHeight);

            var monitors = frozen.Displays.Select(d => d.Monitor).ToList();
            var picker = new RegionPickerOverlay(
                wpfFrozen,
                dipBounds,
                initialMode,
                fullCapture.DpiScale,
                virtualPhysicalBounds: frozen.VirtualBounds,
                monitors: monitors);
            picker.ShowDialog();

            if (!picker.Controller.IsCommitted)
            {
                return;
            }

            var selectionPhysical = picker.Controller.SelectionPhysicalRect;
            var captured = frozen.CropVirtualRegion(selectionPhysical);
            if (captured is null)
            {
                return;
            }

            var croppedWpf = BitmapSource.Create(
                captured.PixelWidth,
                captured.PixelHeight,
                96.0 * captured.DpiScale,
                96.0 * captured.DpiScale,
                PixelFormats.Bgra32,
                null,
                captured.BgraPixels,
                captured.Stride);
            croppedWpf.Freeze();

            if (picker.Controller.Mode == ImageCaptureMode.ImageTranslate && _currentSettings.Screenshots.CopyCapturedImage)
            {
                _ = _screenCapture.CopyImageToClipboardAsync(captured);
            }

            // WHY: Open the workspace immediately with the captured bitmap so the user gets instant visual feedback while OCR finishes.
            var vm = GetWorkspace(croppedWpf);
            vm.PreferredTranslateViewMode = _currentSettings.Screenshots.DefaultView;
            vm.BeginReadingCapture(croppedWpf, picker.Controller.Mode);
            ShowWorkspace(vm);
            var captureDocVersion = vm.DocumentVersion;

            IReadOnlyList<OcrParagraph> paragraphs = [];
            IReadOnlyList<SampledParagraphStyle>? preSampledStyles = null;
            IReadOnlyList<Rect>? preVisualObstacles = null;
            try
            {
                if (_ocrReader is not null)
                {
                    var captureMode = picker.Controller.Mode;
                    (paragraphs, preSampledStyles, preVisualObstacles) = await Task.Run(async () =>
                    {
                        var readParagraphs = await _ocrReader.ReadParagraphsAsync(captured).ConfigureAwait(false);
                        if (captureMode != ImageCaptureMode.ImageTranslate || readParagraphs.Count == 0)
                        {
                            return (readParagraphs, (IReadOnlyList<SampledParagraphStyle>?)null, (IReadOnlyList<Rect>?)null);
                        }

                        // WHY: Pre-sample text styles and visual obstacles off-thread using captured.BgraPixels directly so LoadDocument stays under 5ms on the UI thread.
                        var styles = TranslatedImageRenderer.SampleStylesOffThread(
                            captured.BgraPixels, captured.PixelWidth, captured.PixelHeight, readParagraphs);
                        var obstacles = TranslatedImageRenderer.DetectVisualObstacles(
                            captured.BgraPixels, captured.PixelWidth, captured.PixelHeight, readParagraphs);
                        return (readParagraphs, styles, obstacles);
                    });
                }
            }
            catch (OperationCanceledException)
            {
                if (!_isShuttingDown && _workspaceWindow is { IsLoaded: true } cancelWs &&
                    ReferenceEquals(cancelWs.ViewModel, vm) && vm.DocumentVersion == captureDocVersion)
                {
                    vm.FailReadingCapture(UIStrings.Image.ReadFailed);
                }

                return;
            }
            catch
            {
                if (!_isShuttingDown && _workspaceWindow is { IsLoaded: true } failWs &&
                    ReferenceEquals(failWs.ViewModel, vm) && vm.DocumentVersion == captureDocVersion)
                {
                    vm.FailReadingCapture(UIStrings.Image.ReadFailed);
                }

                return;
            }

            if (_isShuttingDown || _workspaceWindow is not { IsLoaded: true } activeWs ||
                !ReferenceEquals(activeWs.ViewModel, vm) || vm.DocumentVersion != captureDocVersion)
            {
                return;
            }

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

            await OpenOrUpdateWorkspaceAsync(
                croppedWpf,
                paragraphs,
                picker.Controller.Mode,
                isScreenCapture: true,
                preExtractedBgra: captured.BgraPixels,
                preSampledStyles: preSampledStyles,
                preVisualObstacles: preVisualObstacles);
        }
        catch
        {
        }
        finally
        {
            _isCapturingRegion = false;
        }
    }

    private void HandleRemoteLaunchCommand(SingleInstanceLaunchCommand? cmd)
    {
        // WHY: A second launch can arrive while startup is awaiting a pending update.
        if (_engineProvider is null || _updater?.Phase == UpdatePhase.Installing) return;
        if (cmd is null || !cmd.HasPayload)
        {
            OpenDefaultWindow();
            return;
        }

        ApplyExplicitLaunchWindowFlags(cmd);
    }

    private void ApplyExplicitLaunchWindowFlags(SingleInstanceLaunchCommand cmd)
    {
        if (cmd.OpenEngines)
        {
            OpenOrActivateSettings(SettingsSection.Engines);
        }
        else if (cmd.OpenSettings)
        {
            OpenOrActivateSettings(SettingsSection.General);
        }

        if (cmd.OpenComposer)
        {
            OpenTranslateTextComposer();
        }

        if (!string.IsNullOrWhiteSpace(cmd.TranslateText))
        {
            _ = TranslateExternalTextAsync(cmd.TranslateText);
        }

        if (!string.IsNullOrWhiteSpace(cmd.OpenImagePath))
        {
            var mode = cmd.OpenImageInTranslateMode
                ? ImageCaptureMode.ImageTranslate
                : ImageCaptureMode.CaptureText;
            _ = OpenExternalImageFileWorkspaceAsync(
                cmd.OpenImagePath,
                offerRepickOnFailure: false,
                owner: null,
                mode: mode,
                deleteAfterLoad: cmd.DeleteImageAfterLoad);
        }
    }

    private void SyncSelectionFloatState()
    {
        if (_selectionMouseMonitor is null)
        {
            return;
        }

        if (RightClickTranslateFeatureEnabled && _currentSettings.ShowRightClickTranslate && !_isShuttingDown)
        {
            _selectionMouseMonitor.Start();
        }
        else
        {
            _selectionMouseMonitor.Stop();
            DismissSelectionFloat();
        }
    }

    private long InvalidateSelectionFloatProbes()
    {
        long generation;
        CancellationTokenSource? prev;
        lock (_rightClickGate)
        {
            generation = Interlocked.Increment(ref _selectionFloatGeneration);
            _pendingRightClick = null;
            _activeRightClickRootHwnd = 0;
            prev = _selectionFloatProbeCts;
            _selectionFloatProbeCts = null;
        }

        if (prev is not null)
        {
            // WHY: Only signal cancellation here; the probe task owns disposing its CancellationTokenSource in finally.
            try { prev.Cancel(); } catch (ObjectDisposedException) { }
        }

        return generation;
    }

    private void OnForegroundWindowChangedForFloat(nint newForegroundHwnd)
    {
        lock (_rightClickGate)
        {
            if (newForegroundHwnd != 0 && _activeRightClickRootHwnd == newForegroundHwnd)
            {
                return;
            }
        }

        CancelSelectionFloatFromBackground();
    }

    private void CancelSelectionFloatFromBackground()
    {
        var dismissGen = InvalidateSelectionFloatProbes();
        _ = Dispatcher.InvokeAsync(() =>
        {
            if (_lastShownFloatGeneration < dismissGen)
            {
                _selectionFloatWindow?.HideFloat();
            }
        });
    }

    private void DismissSelectionFloat()
    {
        _ = InvalidateSelectionFloatProbes();
        _selectionFloatWindow?.HideFloat();
    }

    private SelectionFloatWindow EnsureSelectionFloatWindow()
    {
        if (_selectionFloatWindow is not null)
        {
            return _selectionFloatWindow;
        }

        var win = new SelectionFloatWindow
        {
            IsPointerHeldProvider = () => _selectionMouseMonitor?.IsCompanionBarPointerHeld == true
        };
        win.VisibleBarStateChanged += (hwnd, visibleRect) =>
        {
            _selectionMouseMonitor?.SetVisibleCompanionBar(hwnd, visibleRect);
            if (_keyboardHook is not null) _keyboardHook.IsSelectionFloatOpen = hwnd != 0;
        };
        win.TranslateRequested += (text, pt) => _ = TranslateExternalTextAsync(text, pt);
        _selectionFloatWindow = win;
        return win;
    }

    private PendingRightClickCapture StartRightClickPreCaptureLocked(
        long gestureId,
        PhysicalPoint downPoint,
        out CancellationTokenSource? previousCts)
    {
        var generation = Interlocked.Increment(ref _selectionFloatGeneration);
        var cts = new CancellationTokenSource();
        var token = cts.Token;
        previousCts = _selectionFloatProbeCts;
        _selectionFloatProbeCts = cts;
        _activeRightClickRootHwnd = 0;

        _ = Dispatcher.InvokeAsync(() =>
        {
            if (_lastShownFloatGeneration < generation)
            {
                _selectionFloatWindow?.HideFloat();
            }
        });

        var captureTask = Task.Run<RightClickCaptureOutcome?>(async () =>
        {
            try
            {
                if (Volatile.Read(ref _selectionFloatGeneration) != generation || token.IsCancellationRequested || _isShuttingDown || _isCapturingRegion)
                {
                    return null;
                }

                var ownPid = (uint)Environment.ProcessId;
                var clickHit = SelectionFloatPolicy.InspectLivePoint(downPoint);
                var targetHwnd = clickHit.RootHwnd != 0 ? clickHit.RootHwnd : clickHit.Hwnd;
                if (targetHwnd == 0 ||
                    clickHit.ProcessId == 0 ||
                    !SelectionFloatPolicy.ShouldAllowRightClick(ownPid, clickHit) ||
                    UipiInspector.IsBlockedByUipi(targetHwnd) ||
                    SelectionTextReader.IsTerminalWindowClass(clickHit.RootClassName))
                {
                    return null;
                }

                lock (_rightClickGate)
                {
                    if (Volatile.Read(ref _selectionFloatGeneration) == generation)
                    {
                        _activeRightClickRootHwnd = targetHwnd;
                    }
                }

                var fgTarget = ForegroundCopyTarget.CaptureLive();
                var isTargetForeground = fgTarget.Hwnd == targetHwnd || fgTarget.ProcessId == clickHit.ProcessId;
                var monitor = MonitorWorkArea.Near(new Win32Interop.POINT { X = downPoint.X, Y = downPoint.Y });
                var dpiScale = monitor.Scale > 0 ? monitor.Scale : 1.0;
                var isChromium =
                    Win32UiaPointerBackend.IsChromiumWindowClass(clickHit.RootClassName ?? string.Empty) ||
                    (isTargetForeground && Win32UiaPointerBackend.IsChromiumWindowClass(fgTarget.FocusClassName ?? string.Empty));

                var probe = await SelectionFloatPolicy.ProbeRightClickSelectionAsync(
                    _selectionFloatUia,
                    downPoint,
                    isChromium,
                    dpiScale,
                    ct: token,
                    queryOverride: isTargetForeground
                        ? null
                        : () => _selectionFloatUia.QuerySelectionAtPoint(downPoint, clickHit.ProcessId, includeBounds: true))
                    .ConfigureAwait(false);

                return new RightClickCaptureOutcome(
                    targetHwnd,
                    clickHit.ProcessId,
                    isChromium,
                    dpiScale,
                    probe.Text,
                    probe.ShouldTryWindowDocumentFallback);
            }
            catch (OperationCanceledException)
            {
                return null;
            }
            catch
            {
                return null;
            }
            finally
            {
                lock (_rightClickGate)
                {
                    if (ReferenceEquals(_selectionFloatProbeCts, cts))
                    {
                        _selectionFloatProbeCts = null;
                    }
                }
                cts.Dispose();
            }
        }, CancellationToken.None);

        return new PendingRightClickCapture(gestureId, generation, downPoint, captureTask);
    }

    private void OnRightClickDownObserved(RightClickEvent downEvent)
    {
        if (_isShuttingDown || !_currentSettings.ShowRightClickTranslate || _isCapturingRegion)
        {
            return;
        }

        CancellationTokenSource? previousCts = null;
        lock (_rightClickGate)
        {
            if (downEvent.GestureId <= _latestRightClickGestureId)
            {
                return;
            }

            _latestRightClickGestureId = downEvent.GestureId;
            _pendingRightClick = StartRightClickPreCaptureLocked(downEvent.GestureId, downEvent.Point, out previousCts);
        }

        if (previousCts is not null)
        {
            try { previousCts.Cancel(); } catch (ObjectDisposedException) { }
        }
    }

    private void OnRightClickCompleted(RightClickEvent clickEvent)
    {
        if (_isShuttingDown || !_currentSettings.ShowRightClickTranslate || _isCapturingRegion)
        {
            return;
        }

        PendingRightClickCapture? pending;
        CancellationTokenSource? previousCts = null;
        lock (_rightClickGate)
        {
            if (_pendingRightClick is { } existing && existing.GestureId == clickEvent.GestureId)
            {
                pending = existing;
                _pendingRightClick = null;
            }
            else if (clickEvent.GestureId > _latestRightClickGestureId)
            {
                _latestRightClickGestureId = clickEvent.GestureId;
                pending = StartRightClickPreCaptureLocked(clickEvent.GestureId, clickEvent.Point, out previousCts);
                _pendingRightClick = null;
            }
            else
            {
                return;
            }
        }

        if (previousCts is not null)
        {
            try { previousCts.Cancel(); } catch (ObjectDisposedException) { }
        }

        if (Volatile.Read(ref _selectionFloatGeneration) != pending.Generation)
        {
            return;
        }

        var generation = pending.Generation;
        var upPoint = clickEvent.Point;
        _ = Task.Run(async () =>
        {
            CancellationTokenSource? showCts = null;
            try
            {
                var outcome = await pending.CaptureTask.ConfigureAwait(false);
                if (outcome is null || Volatile.Read(ref _selectionFloatGeneration) != generation || _isShuttingDown || _isCapturingRegion)
                {
                    return;
                }

                showCts = new CancellationTokenSource();
                var showToken = showCts.Token;
                lock (_rightClickGate)
                {
                    if (Volatile.Read(ref _selectionFloatGeneration) != generation)
                    {
                        return;
                    }
                    _selectionFloatProbeCts = showCts;
                }

                var selectedText = outcome.SelectedText;
                if (string.IsNullOrEmpty(selectedText) &&
                    outcome.ShouldTryWindowDocumentFallback &&
                    outcome.IsChromium &&
                    outcome.TargetHwnd != 0)
                {
                    var docProbe = _selectionFloatUia.QuerySelectionInWindow(outcome.TargetHwnd, includeBounds: true, showToken);
                    if (docProbe.Status == UiaSelectionStatus.SelectedTextFound &&
                        SelectionFloatPolicy.IsRightClickNearSelectionBounds(pending.DownPoint, docProbe.SelectionBounds, outcome.DpiScale))
                    {
                        selectedText = SelectionFloatPolicy.NormalizeCandidateText(docProbe.Text);
                    }
                }

                if (string.IsNullOrEmpty(selectedText) ||
                    Volatile.Read(ref _selectionFloatGeneration) != generation ||
                    showToken.IsCancellationRequested ||
                    _isShuttingDown)
                {
                    return;
                }

                var ownPid = (uint)Environment.ProcessId;
                var ownFloatHwnd = _selectionFloatWindow?.WindowHandle ?? 0;
                ContextMenuPopupMatch? menuMatch = null;
                int[] pollDelaysMs = [20, 40, 75];
                foreach (var waitMs in pollDelaysMs)
                {
                    await Task.Delay(waitMs, showToken).ConfigureAwait(false);
                    if (Volatile.Read(ref _selectionFloatGeneration) != generation || _isShuttingDown || _isCapturingRegion)
                    {
                        return;
                    }

                    menuMatch = SelectionFloatPolicy.FindOpenContextMenuNear(
                        upPoint,
                        outcome.TargetPid,
                        ownPid,
                        outcome.TargetHwnd,
                        ownFloatHwnd,
                        outcome.DpiScale);
                    if (menuMatch is not null)
                    {
                        break;
                    }
                }

                if (Volatile.Read(ref _selectionFloatGeneration) != generation ||
                    showToken.IsCancellationRequested ||
                    _isShuttingDown ||
                    _isCapturingRegion)
                {
                    return;
                }

                var finalText = selectedText;
                var finalMenu = menuMatch;
                _ = Dispatcher.InvokeAsync(() =>
                {
                    if (Volatile.Read(ref _selectionFloatGeneration) != generation ||
                        _isShuttingDown ||
                        !_currentSettings.ShowRightClickTranslate ||
                        _isCapturingRegion)
                    {
                        return;
                    }

                    _lastShownFloatGeneration = generation;
                    EnsureSelectionFloatWindow().ShowDockedNearContextMenu(finalText, upPoint, finalMenu);
                });
            }
            catch (OperationCanceledException)
            {
            }
            catch
            {
            }
            finally
            {
                if (showCts is not null)
                {
                    lock (_rightClickGate)
                    {
                        if (ReferenceEquals(_selectionFloatProbeCts, showCts))
                        {
                            _selectionFloatProbeCts = null;
                        }
                        if (Volatile.Read(ref _selectionFloatGeneration) == generation)
                        {
                            _activeRightClickRootHwnd = 0;
                        }
                    }
                    showCts.Dispose();
                }
                else
                {
                    lock (_rightClickGate)
                    {
                        if (Volatile.Read(ref _selectionFloatGeneration) == generation)
                        {
                            _activeRightClickRootHwnd = 0;
                        }
                    }
                }
            }
        }, CancellationToken.None);
    }

    private async Task TranslateExternalTextAsync(string text, Win32Interop.POINT? anchorOverride = null)
    {
        if (_isShuttingDown || _lookup is null)
        {
            return;
        }

        var trimmed = text.Trim();
        if (string.IsNullOrEmpty(trimmed))
        {
            return;
        }

        DismissSelectionFloat();
        var popover = EnsurePopoverWindow();
        var vm = popover.ViewModel;
        SyncPopoverRuntimeMetadata(vm);

        Win32Interop.POINT point;
        if (anchorOverride is { } explicitPoint)
        {
            point = explicitPoint;
        }
        else
        {
            Win32Interop.GetCursorPos(out point);
        }

        var source = new SourceText(trimmed, LookupOrigin.Selection);
        var ct = _lookup.BeginTranslation();
        var analysis = vm.BeginLookup(source, _currentSettings.Engines.Preferred);
        popover.ShowNearCursor(point);

        var isTerm = TranslationRequest.IsSingleTermText(source.Text);
        await StreamTranslationIntoPopoverAsync(vm, source.Text, null, analysis.Target, vm.RequestedEngine, isTerm, ct);
    }

    private void CancelPendingImageLoad() => _imageLoads.Cancel(_workspaceWindow?.ViewModel);

    internal static async Task RunImageFilePickerLoopAsync(
        Func<bool> canContinue,
        Func<string?> pickFile,
        Func<string, Task<bool>> openFile,
        Action<bool>? setDialogOpen = null)
    {
        while (canContinue())
        {
            string? path;
            setDialogOpen?.Invoke(true);
            try
            {
                path = pickFile();
            }
            finally
            {
                setDialogOpen?.Invoke(false);
            }

            if (string.IsNullOrWhiteSpace(path))
            {
                return;
            }

            if (!await openFile(path))
            {
                return;
            }
        }
    }

    private async Task ChooseAndOpenImageFileAsync(Window? owner = null)
    {
        if (_isCapturingRegion || _isChoosingImageFile || _imageLoads.IsOpeningImageFile)
        {
            return;
        }

        // WHY: Hold _isChoosingImageFile only while the file dialog itself is open so cancelling a slow background
        // decode (F7 / F6→Esc) immediately allows opening another image before the old decode thread unwinds.
        await RunImageFilePickerLoopAsync(
            canContinue: () => !_isShuttingDown && !_isCapturingRegion && !_isChoosingImageFile && !_imageLoads.IsOpeningImageFile,
            pickFile: () =>
            {
                var dlg = new Microsoft.Win32.OpenFileDialog
                {
                    Title = UIStrings.Menu.OpenImage,
                    Filter = ImageFileLoader.OpenFileDialogFilter,
                    CheckFileExists = true
                };
                var activeOwner = owner is { IsLoaded: true } ? owner : null;
                var picked = activeOwner is not null ? dlg.ShowDialog(activeOwner) : dlg.ShowDialog();
                return picked == true && !string.IsNullOrWhiteSpace(dlg.FileName) ? dlg.FileName : null;
            },
            openFile: path =>
            {
                var activeOwner = owner is { IsLoaded: true } ? owner : null;
                return OpenExternalImageFileWorkspaceAsync(path, offerRepickOnFailure: true, owner: activeOwner);
            },
            setDialogOpen: open => _isChoosingImageFile = open);
    }

    private async Task<bool> OpenExternalImageFileWorkspaceAsync(
        string imagePath,
        bool offerRepickOnFailure = false,
        Window? owner = null,
        ImageCaptureMode mode = ImageCaptureMode.CaptureText,
        bool deleteAfterLoad = false)
    {
        if (_isCapturingRegion)
        {
            MessageBox.Show(
                UIStrings.Text("Finish capturing before opening an image.", "请先完成截图，再打开图片。"),
                UIStrings.AppName,
                MessageBoxButton.OK,
                MessageBoxImage.Information);
            return false;
        }

        var originWindow = _workspaceWindow;
        var lease = _imageLoads.Begin(isFileLoad: true, originWindow?.ViewModel);
        var token = lease.Token;

        bool IsStillCurrent() =>
            _imageLoads.IsCurrent(lease, _workspaceWindow?.ViewModel, _workspaceWindow?.IsLoaded == true);

        void ReportError(string message)
        {
            if (!IsStillCurrent()) return;
            if (originWindow is { IsLoaded: true } ws && ReferenceEquals(_workspaceWindow, ws))
            {
                ws.ViewModel.ActionError = message;
                BringWindowToFront(ws);
            }
            else if (originWindow is null)
            {
                MessageBox.Show(message, UIStrings.AppName, MessageBoxButton.OK, MessageBoxImage.Warning);
            }
        }

        try
        {
            var loadedBitmap = await ImageFileLoader.LoadAsync(imagePath, token);
            if (!IsStillCurrent()) return false;

            if (loadedBitmap is null)
            {
                var shortDetail = UIStrings.Text(
                    "Choose a readable image up to 256 MB and 64 megapixels.",
                    "请选择可读取的图片，文件不超过 256 MB，像素不超过 6400 万。");
                var detail = UIStrings.Text("Couldn’t open the image.", "无法打开图片。") + "\n\n" + shortDetail;
                if (offerRepickOnFailure)
                {
                    var retryPrompt = detail + "\n\n" + UIStrings.Text("Choose another image?", "要重新选择图片吗？");
                    var activeOwner = owner is { IsLoaded: true } ? owner : null;
                    var res = activeOwner is not null
                        ? MessageBox.Show(activeOwner, retryPrompt, UIStrings.AppName, MessageBoxButton.YesNo, MessageBoxImage.Warning)
                        : MessageBox.Show(retryPrompt, UIStrings.AppName, MessageBoxButton.YesNo, MessageBoxImage.Warning);
                    return res == MessageBoxResult.Yes && IsStillCurrent();
                }

                ReportError(originWindow is not null ? shortDetail : detail);
                return false;
            }

            if (_isCapturingRegion || !IsStillCurrent())
            {
                return false;
            }

            var bgra = TranslatedImageRenderer.ExtractBgraPixels(loadedBitmap, out var pxW, out var pxH, out _);
            var dpiScale = loadedBitmap.DpiX > 0 ? loadedBitmap.DpiX / 96.0 : 1.0;
            var captured = new CapturedBitmap(bgra, pxW, pxH, dpiScale);
            var paragraphs = _ocrReader is not null
                ? await Task.Run(() => _ocrReader.ReadParagraphsAsync(captured, token), token)
                : [];
            if (!IsStillCurrent()) return false;

            // WHY: Opening a local image runs OCR locally without translating, touching the clipboard, or replacing Last Screenshot.
            // Browser right-click image translation explicitly opts into ImageTranslate mode.
            await OpenOrUpdateWorkspaceAsync(loadedBitmap, paragraphs, mode, isScreenCapture: false);
            return false;
        }
        catch (OperationCanceledException)
        {
            return false;
        }
        catch
        {
            ReportError(UIStrings.Image.ReadFailed);
            return false;
        }
        finally
        {
            if (deleteAfterLoad)
            {
                BrowserExtensionHost.TryDeleteTempImageIfSafe(imagePath);
            }
            _imageLoads.Complete(lease, _workspaceWindow?.ViewModel);
        }
    }

    private async Task OpenClipboardImageWorkspaceAsync(ImageCaptureMode mode)
    {
        if (_isCapturingRegion) return;
        var originWindow = _workspaceWindow;
        var lease = _imageLoads.Begin(isFileLoad: false, originWindow?.ViewModel);
        var token = lease.Token;

        bool IsStillCurrent() =>
            _imageLoads.IsCurrent(lease, _workspaceWindow?.ViewModel, _workspaceWindow?.IsLoaded == true);

        void ShowFailure(string message)
        {
            if (!IsStillCurrent()) return;
            if (originWindow is { IsLoaded: true } ws && ReferenceEquals(_workspaceWindow, ws))
            {
                ws.ViewModel.ActionError = message;
                BringWindowToFront(ws);
            }
            else if (originWindow is null)
            {
                MessageBox.Show(message, UIStrings.AppName, MessageBoxButton.OK, MessageBoxImage.Information);
            }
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
            var paragraphs = _ocrReader is not null ? await _ocrReader.ReadParagraphsAsync(captured, token) : [];
            if (IsStillCurrent())
                await OpenOrUpdateWorkspaceAsync(clipImg, paragraphs, mode, isScreenCapture: false);
        }
        catch (OperationCanceledException)
        {
        }
        catch (Exception)
        {
            ShowFailure(UIStrings.Image.ReadFailed);
        }
        finally
        {
            _imageLoads.Complete(lease, _workspaceWindow?.ViewModel);
        }
    }

    private Task OpenOrUpdateWorkspaceAsync(
        BitmapSource bitmap,
        IReadOnlyList<OcrParagraph> paragraphs,
        ImageCaptureMode mode,
        bool isScreenCapture,
        byte[]? preExtractedBgra = null,
        IReadOnlyList<SampledParagraphStyle>? preSampledStyles = null,
        IReadOnlyList<Rect>? preVisualObstacles = null)
    {
        var deferTranslate = mode == ImageCaptureMode.ImageTranslate && _engineProvider is not null;

        var vm = GetWorkspace(bitmap);
        vm.PreferredTranslateViewMode = _currentSettings.Screenshots.DefaultView;
        vm.LoadDocument(
            bitmap,
            paragraphs,
            mode,
            saveAsLastScreenshot: isScreenCapture,
            deferTranslation: deferTranslate,
            preExtractedBgra: preExtractedBgra,
            preSampledStyles: preSampledStyles,
            preVisualObstacles: preVisualObstacles);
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
            SyncWorkspaceRuntimeMetadata(window.ViewModel);
            return window.ViewModel;
        }

        var vm = new ImageWorkspaceViewModel(bitmap, _screenshots, TranslateSingleWorkspaceParagraphAsync,
            StreamWorkspaceParagraphBatchAsync, _currentSettings.Screenshots.DefaultView)
        {
            ActiveEngine = _currentSettings.Engines.Preferred,
            TranslateBatchWithModelAsync = StreamWorkspaceParagraphBatchWithModelAsync,
            TranslateSingleWithModelAsync = TranslateSingleWorkspaceParagraphWithModelAsync,
            TranslateImageVisionAsync = TranslateWorkspaceImageVisionAsync,
            StreamImageVisionAsync = StreamWorkspaceImageVisionAsync,
        };
        vm.SetInitialImageTextSize(new ReadingSize(_currentSettings.ImageTextSize));
        SyncWorkspaceRuntimeMetadata(vm);
        vm.ImageTextSizeChanged += size =>
        {
            _currentSettings.ImageTextSize = size.Percent;
            _settingsStore?.Save(_currentSettings);
        };
        vm.MakeDefaultRequested += (engine, model) =>
        {
            _currentSettings.Engines = _currentSettings.Engines.WithModel(engine, model) with { Preferred = engine };
            _settingsStore?.Save(_currentSettings);
            RetireTranslationCache();
            if (_settingsWindow?.ViewModel is { } svm)
            {
                svm.SyncEngineDefaultFromExternal(engine, model);
            }
            if (_popoverWindow is not null)
            {
                SyncPopoverRuntimeMetadata(_popoverWindow.ViewModel);
            }
            SyncWorkspaceRuntimeMetadata(vm);
        };
        vm.OpenEngineSettingsRequested += kind => OpenOrActivateSettings(SettingsSection.Engines, kind);
        vm.VisionAssistChanged += enabled =>
        {
            _currentSettings.Screenshots.UseVisionForAiEngines = enabled;
            _settingsStore?.Save(_currentSettings);
        };
        return vm;
    }

    private void ShowWorkspace(ImageWorkspaceViewModel vm)
    {
        if (_workspaceWindow is null)
        {
            _workspaceWindow = new ImageWorkspaceWindow(
                vm,
                _clipboard ?? new SystemAppClipboard(),
                (text, lang, side) => _speechService?.ToggleSpeak(text, lang, vm, side, _currentSettings.Speech.Voices),
                pasteClipboardCallback: () => OpenClipboardImageWorkspaceAsync(vm.Mode),
                openImageCallback: path => string.IsNullOrWhiteSpace(path)
                    ? ChooseAndOpenImageFileAsync(_workspaceWindow)
                    : OpenExternalImageFileWorkspaceAsync(path, offerRepickOnFailure: false, owner: _workspaceWindow),
                reopenLastScreenshotCallback: ReopenLastScreenshot,
                toggleSlowSpeechCallback: ToggleSlowShadowingFromWindow);
            _workspaceWindow.UpdateSpeechSpeedLabel(_currentSettings.Speech.SlowShadowing);
            _workspaceWindow.Closed += (_, _) =>
            {
                CancelPendingImageLoad();
                _speechService?.StopForOwner(vm);
                _workspaceWindow = null;
            };
        }

        BringWindowToFront(_workspaceWindow);
    }

    private EngineSettings ResolveWorkspaceEngineSettings(EngineKind engineKind, string? modelOverride) =>
        modelOverride is null
            ? _currentSettings.Engines
            : _currentSettings.Engines.WithModel(engineKind, modelOverride);

    private async Task<IReadOnlyList<ImageParagraphTranslation>> TranslateWorkspaceImageVisionAsync(
        ImagePayload image,
        IReadOnlyList<ImageParagraphInput> paragraphs,
        EngineKind engineKind,
        string? modelOverride,
        CancellationToken ct)
    {
        if (_engineProvider is null || paragraphs.Count == 0)
        {
            return [];
        }

        var effectiveSettings = ResolveWorkspaceEngineSettings(engineKind, modelOverride);
        var engine = _engineProvider.GetEngine(engineKind, effectiveSettings);
        if (engine is not IImageTranslationEngine visionEngine || !visionEngine.SupportsImageInput)
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "Selected model does not support direct image input.");
        }

        return await visionEngine.TranslateImageParagraphsAsync(image, paragraphs, ct);
    }

    private async IAsyncEnumerable<ImageParagraphTranslation> StreamWorkspaceImageVisionAsync(
        ImagePayload image,
        IReadOnlyList<ImageParagraphInput> paragraphs,
        EngineKind engineKind,
        string? modelOverride,
        [System.Runtime.CompilerServices.EnumeratorCancellation] CancellationToken ct)
    {
        if (_engineProvider is null || paragraphs.Count == 0)
        {
            yield break;
        }

        var effectiveSettings = ResolveWorkspaceEngineSettings(engineKind, modelOverride);
        var engine = _engineProvider.GetEngine(engineKind, effectiveSettings);
        if (engine is not IImageTranslationEngine visionEngine || !visionEngine.SupportsImageInput)
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "Selected model does not support direct image input.");
        }

        await foreach (var item in visionEngine.StreamImageParagraphsAsync(image, paragraphs, ct))
        {
            yield return item;
        }
    }

    private IAsyncEnumerable<ParagraphAnswer> StreamWorkspaceParagraphBatchAsync(
        IReadOnlyList<TranslationRequest> requests,
        EngineKind engineKind,
        bool bypassCacheReads,
        CancellationToken ct) =>
        StreamWorkspaceParagraphBatchWithModelAsync(requests, engineKind, modelOverride: null, bypassCacheReads, ct);

    private async IAsyncEnumerable<ParagraphAnswer> StreamWorkspaceParagraphBatchWithModelAsync(
        IReadOnlyList<TranslationRequest> requests,
        EngineKind engineKind,
        string? modelOverride,
        bool bypassCacheReads,
        [System.Runtime.CompilerServices.EnumeratorCancellation] CancellationToken ct)
    {
        if (_engineProvider is null || requests.Count == 0)
        {
            yield break;
        }

        var effectiveSettings = ResolveWorkspaceEngineSettings(engineKind, modelOverride);
        var primary = _engineProvider.GetEngine(engineKind, effectiveSettings);
        var fallback = engineKind == EngineKind.GoogleCloud
            ? _engineProvider.GetEngine(EngineKind.OnDevice, effectiveSettings)
            : null;

        var translator = new Translator(primary, fallback)
        {
            Cache = _currentSettings.Privacy.ReuseTranslations && modelOverride is null ? _translationCache : null,
            BypassCacheReads = bypassCacheReads || modelOverride is not null
        };

        await foreach (var answer in translator.TranslateParagraphsAsync(requests, ct: ct))
        {
            yield return answer;
        }
    }

    private Task<string> TranslateSingleWorkspaceParagraphAsync(
        string text,
        string targetLanguage,
        EngineKind engineKind,
        bool bypassCacheReads,
        CancellationToken ct) =>
        TranslateSingleWorkspaceParagraphWithModelAsync(text, targetLanguage, engineKind, modelOverride: null, bypassCacheReads, ct);

    private async Task<string> TranslateSingleWorkspaceParagraphWithModelAsync(
        string text,
        string targetLanguage,
        EngineKind engineKind,
        string? modelOverride,
        bool bypassCacheReads,
        CancellationToken ct)
    {
        if (_engineProvider is null)
        {
            return text;
        }

        var effectiveSettings = ResolveWorkspaceEngineSettings(engineKind, modelOverride);
        var primary = _engineProvider.GetEngine(engineKind, effectiveSettings);
        var fallback = engineKind == EngineKind.GoogleCloud
            ? _engineProvider.GetEngine(EngineKind.OnDevice, effectiveSettings)
            : null;
        var translator = new Translator(primary, fallback)
        {
            Cache = _currentSettings.Privacy.ReuseTranslations && modelOverride is null ? _translationCache : null,
            BypassCacheReads = bypassCacheReads || modelOverride is not null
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
        CancelPendingImageLoad();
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

    private void OpenOrActivateSettings(SettingsSection section = SettingsSection.General, EngineKind? engine = null)
    {
        _offline?.Refresh();
        if (_settingsWindow is { IsLoaded: true })
        {
            _settingsWindow.ViewModel.ActiveSection = section;
            if (engine is { } targetEngine)
            {
                _settingsWindow.ViewModel.SelectedEngineForConfig = targetEngine;
            }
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
                : _engineProvider?.ChatGptAccount,
            modelFetcher: _options.UseStubs || _engineProvider is null
                ? null
                : (kind, engineSettings, ct) => _engineProvider.FetchAvailableModelsAsync(kind, engineSettings, ct),
            speechPackManager: _options.UseStubs ? null : _engineProvider?.SpeechPackManager)
        {
            ActiveSection = section
        };
        if (engine is { } selectedEngine)
        {
            vm.SelectedEngineForConfig = selectedEngine;
        }

        vm.ChatGptAccountChanged += () =>
        {
            RetireTranslationCache();
            if (_popoverWindow is not null) SyncPopoverRuntimeMetadata(_popoverWindow.ViewModel);
            if (_workspaceWindow is not null) SyncWorkspaceRuntimeMetadata(_workspaceWindow.ViewModel);
        };

        vm.SettingsSaved += updated =>
        {
            _currentSettings = updated;
            if (_workspaceWindow is { } ws)
            {
                ws.ViewModel.KeepLastScreenshot = updated.Screenshots.KeepLastCapture;
                ws.ViewModel.ActiveEngine = updated.Engines.Preferred;
                ws.ViewModel.ActiveModelOverride = null;
                SyncWorkspaceRuntimeMetadata(ws.ViewModel);
                ws.ViewModel.RefreshLocalization();
            }
            else _screenshots.Enabled = updated.Screenshots.KeepLastCapture;
            _onboardingWindow?.ViewModel.RefreshLocalization();
            if (_popoverWindow is not null)
            {
                SyncPopoverRuntimeMetadata(_popoverWindow.ViewModel);
                _popoverWindow.ViewModel.RefreshLocalization();
            }
            if (_keyboardHook is not null)
            {
                _keyboardHook.IsSuspended = vm.RecordingSlotId is not null;
                _keyboardHook.UpdateBindings(updated.Triggers.EffectiveListeningKeys(updated.Screenshots.KeepLastCapture));
            }
            SyncSelectionFloatState();
            _selectionFloatWindow?.RefreshLocalization();
            _speechService?.RetireCache();
            _popoverWindow?.UpdateSpeechSpeedLabel(updated.Speech.SlowShadowing);
            _workspaceWindow?.UpdateSpeechSpeedLabel(updated.Speech.SlowShadowing);
            // WHY: SettingsViewModel mutates _settings in place; retire cached answers so changed models/endpoints take effect immediately.
            RetireTranslationCache();
        };

        vm.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(SettingsViewModel.RecordingSlotId) && _keyboardHook is not null)
            {
                _keyboardHook.IsSuspended = vm.RecordingSlotId is not null;
            }
        };

        vm.OpenOnboardingRequested += OpenOrActivateOnboarding;
        vm.Updates.RestartRequested += RestartForUpdate;

        _settingsWindow = new SettingsWindow(vm);
        _settingsWindow.Closed += (_, _) =>
        {
            if (_keyboardHook is not null) _keyboardHook.IsSuspended = false;
            _settingsWindow = null;
        };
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
            CancelPendingImageLoad();
            var ticket = SampleFixtures.CreatePracticeTicket();
            _ = OpenOrUpdateWorkspaceAsync(ticket.Bitmap, ticket.Paragraphs, ImageCaptureMode.CaptureText, isScreenCapture: false);
        };
        vm.OpenEngineSettingsRequested += () => OpenOrActivateSettings(SettingsSection.Engines);
        vm.OpenTranslateTextRequested += () => OpenTranslateTextComposer();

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
        _selectionMouseMonitor?.Dispose();
        DismissSelectionFloat();
        _selectionFloatWindow?.Close();
        _updater?.Dispose();
        _lookup?.Dispose();
        CancelPendingImageLoad();
        WaitForPendingClipboardRestore();
        _inlineWriter?.Dispose();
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
        (_screenCapture as IDisposable)?.Dispose();
        _engineProvider?.Dispose();
        ThemeManager.Shared.Dispose();
        _singleInstance?.Dispose();
        base.OnExit(e);
    }

    private void WaitForPendingClipboardRestore()
    {
        var tasks = new List<Task>(2);
        if (_lookup is not null)
        {
            var lookupIdle = _lookup.WaitForIdleAsync();
            if (!lookupIdle.IsCompleted) tasks.Add(lookupIdle);
        }

        if (_inlineWriter is not null)
        {
            var writerIdle = _inlineWriter.FlushForExitAsync();
            if (!writerIdle.IsCompleted) tasks.Add(writerIdle);
        }

        if (tasks.Count == 0)
        {
            return;
        }

        var idle = Task.WhenAll(tasks);

        // WHY: Keep the WPF message loop pumping during late clipboard restore so WM_CLIPBOARDUPDATE stays deliverable.
        var frame = new DispatcherFrame();
        _ = Task.WhenAny(idle, Task.Delay(TimeSpan.FromMilliseconds(2500)))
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

internal sealed class ImageLoadCoordinator
{
    private CancellationTokenSource? _activeCts;
    private volatile bool _isOpeningImageFile;

    public bool IsOpeningImageFile => _isOpeningImageFile;

    public readonly record struct Lease(
        CancellationTokenSource Cts,
        ImageWorkspaceViewModel? OriginWorkspace,
        int? OriginVersion)
    {
        public CancellationToken Token => Cts.Token;
    }

    public Lease Begin(bool isFileLoad, ImageWorkspaceViewModel? workspace)
    {
        var next = new CancellationTokenSource();
        var previous = Interlocked.Exchange(ref _activeCts, next);
        _isOpeningImageFile = isFileLoad;
        if (previous is not null)
        {
            try { previous.Cancel(); } catch (ObjectDisposedException) { }
        }

        if (workspace is not null)
        {
            workspace.ActionError = null;
            workspace.ReadingImage = true;
        }

        return new Lease(next, workspace, workspace?.DocumentVersion);
    }

    public bool IsCurrent(Lease lease, ImageWorkspaceViewModel? currentWorkspace, bool isCurrentLoaded) =>
        !lease.Token.IsCancellationRequested &&
        ReferenceEquals(_activeCts, lease.Cts) &&
        (lease.OriginWorkspace is null ||
         (ReferenceEquals(currentWorkspace, lease.OriginWorkspace) &&
          isCurrentLoaded &&
          lease.OriginWorkspace.DocumentVersion == lease.OriginVersion));

    // WHY: Pure cancellation (F7, F6→Esc, window close) hands off no successor task, so it clears ReadingImage immediately;
    // each async load still owns and disposes its own CTS in Complete() to avoid racing cts.Token.
    public void Cancel(ImageWorkspaceViewModel? currentWorkspace)
    {
        var previous = Interlocked.Exchange(ref _activeCts, null);
        _isOpeningImageFile = false;
        if (previous is not null)
        {
            try { previous.Cancel(); } catch (ObjectDisposedException) { }
        }

        if (currentWorkspace is not null)
        {
            currentWorkspace.ReadingImage = false;
        }
    }

    public void Complete(Lease lease, ImageWorkspaceViewModel? currentWorkspace)
    {
        if (Interlocked.CompareExchange(ref _activeCts, null, lease.Cts) == lease.Cts)
        {
            _isOpeningImageFile = false;
            if (lease.OriginWorkspace is not null && ReferenceEquals(currentWorkspace, lease.OriginWorkspace))
            {
                lease.OriginWorkspace.ReadingImage = false;
            }
        }

        lease.Cts.Dispose();
    }
}
