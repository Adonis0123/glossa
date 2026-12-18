using System.IO;
using System.Net.Http;
using System.Runtime.ExceptionServices;
using System.Security.Cryptography;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using Glossa.App.Imaging;
using Glossa.App.Interop;
using Glossa.App.Packaging;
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

internal static class StaTestRunner
{
    private static readonly object AppInitGate = new();

    public static void Run(Action action)
    {
        ExceptionDispatchInfo? captured = null;
        var thread = new Thread(() =>
        {
            try
            {
                EnsureSharedStylesAvailable();
                action();
            }
            catch (Exception ex)
            {
                captured = ExceptionDispatchInfo.Capture(ex);
            }
        });
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        thread.Join();
        captured?.Throw();
    }

    public static void RunAsync(Func<Task> asyncAction)
    {
        ExceptionDispatchInfo? captured = null;
        var thread = new Thread(() =>
        {
            var dispatcher = Dispatcher.CurrentDispatcher;
            SynchronizationContext.SetSynchronizationContext(new DispatcherSynchronizationContext(dispatcher));
            var frame = new DispatcherFrame();

            _ = ExecuteAsync();
            Dispatcher.PushFrame(frame);

            async Task ExecuteAsync()
            {
                try
                {
                    EnsureSharedStylesAvailable();
                    await asyncAction();
                }
                catch (Exception ex)
                {
                    captured = ExceptionDispatchInfo.Capture(ex);
                }
                finally
                {
                    frame.Continue = false;
                }
            }
        });
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        thread.Join();
        captured?.Throw();
    }

    private static void EnsureSharedStylesAvailable()
    {
        lock (AppInitGate)
        {
            if (Application.Current is null)
            {
                var app = new Application
                {
                    ShutdownMode = ShutdownMode.OnExplicitShutdown
                };
                app.Resources.MergedDictionaries.Add(new ResourceDictionary
                {
                    Source = new Uri("pack://application:,,,/Glossa;component/Theming/SharedStyles.xaml", UriKind.Absolute)
                });
                ThemeManager.Shared.Initialize(
                    ColorThemeId.Indigo,
                    AppearancePreference.Light,
                    targetResources: app.Resources,
                    hookSystemEvents: false);
            }
        }
    }
}

public sealed class GlossaAppIntegrationTests
{
    [Fact]
    public void Ed25519_PassesOfficialRfc8032TestVectors_AndDetectsTampering()
    {
        // WHY: RFC 8032 section 7.1, test 1 signs an empty message.
        var secret1 = Convert.FromHexString("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60");
        var expectedPub1 = Convert.FromHexString("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a");
        var expectedSig1 = Convert.FromHexString(
            "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155" +
            "5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b");

        var actualPub1 = UpdateSignatureVerifier.Ed25519.GetPublicKey(secret1);
        Assert.Equal(expectedPub1, actualPub1);

        var actualSig1 = UpdateSignatureVerifier.Ed25519.Sign(secret1, []);
        Assert.Equal(expectedSig1, actualSig1);
        Assert.True(UpdateSignatureVerifier.Ed25519.Verify(expectedPub1, [], expectedSig1));

        // WHY: RFC 8032 section 7.1, test 2 signs the single byte 0x72.
        var secret2 = Convert.FromHexString("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb");
        var expectedPub2 = Convert.FromHexString("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c");
        var msg2 = new byte[] { 0x72 };
        var expectedSig2 = Convert.FromHexString(
            "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da" +
            "085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00");

        Assert.Equal(expectedPub2, UpdateSignatureVerifier.Ed25519.GetPublicKey(secret2));
        Assert.True(UpdateSignatureVerifier.Ed25519.Verify(expectedPub2, msg2, expectedSig2));

        var forged = (byte[])expectedSig2.Clone();
        forged[10] ^= 0x01;
        Assert.False(UpdateSignatureVerifier.Ed25519.Verify(expectedPub2, msg2, forged));
    }

    [Fact]
    public void UpdateSignatureVerifier_ValidatesFeedAndArchive_AndFallsBackWhenUnsigned()
    {
        Assert.Equal(UpdateChannelKind.LocalUnsigned, UpdateSignatureVerifier.DetermineChannel(null, null));
        Assert.Equal(UpdateChannelKind.InvalidConfiguration, UpdateSignatureVerifier.DetermineChannel("bad", "http://insecure.example/feed"));
        Assert.False(UpdateSignatureVerifier.IsCanonicalFeedUrl("https://github.com/Adonis0123/glossa/releases/download/../../other/feed"));
        Assert.False(UpdateSignatureVerifier.IsCanonicalFeedUrl("https://user@github.com/Adonis0123/glossa/releases/download/win-v1.0.0/releases.win.json"));
        Assert.False(UpdateSignatureVerifier.IsCanonicalFeedUrl("https://github.com/Adonis0123/glossa/releases/download/win-v1.0.0/releases.win.json?token=1"));

        var seed = SHA256.HashData("glossa-test-release-seed"u8);
        var pubKey = UpdateSignatureVerifier.Ed25519.GetPublicKey(seed);
        var pubBase64 = Convert.ToBase64String(pubKey);
        Assert.Equal(
            UpdateChannelKind.Release,
            UpdateSignatureVerifier.DetermineChannel(pubBase64, "https://github.com/Adonis0123/glossa/releases/download/win-v1.0.0/releases.win.json"));

        var archive = "Glossa-1.0.0-full.nupkg-payload-bytes"u8.ToArray();
        var shaHex = Convert.ToHexString(SHA256.HashData(archive));
        var feedJson = Encoding.UTF8.GetBytes(
            $$"""
            {
              "Assets": [
                {
                  "FileName": "Glossa-1.0.0-full.nupkg",
                  "Version": "1.0.0",
                  "SHA256": "{{shaHex}}",
                  "Size": {{archive.Length}},
                  "Type": "Full"
                }
              ]
            }
            """);

        var feedSig = UpdateSignatureVerifier.Ed25519.Sign(seed, feedJson);
        var verified = UpdateSignatureVerifier.VerifyFeedAndArchive(feedJson, feedSig, archive, "Glossa-1.0.0-full.nupkg", pubKey);
        Assert.True(verified.IsValid);
        Assert.Equal("1.0.0", verified.Manifest?.Version);

        var tamperedArchive = (byte[])archive.Clone();
        tamperedArchive[0] ^= 0xFF;
        var rejectedArchive = UpdateSignatureVerifier.VerifyFeedAndArchive(feedJson, feedSig, tamperedArchive, "Glossa-1.0.0-full.nupkg", pubKey);
        Assert.False(rejectedArchive.IsValid);

        var tamperedFeed = Encoding.UTF8.GetBytes(Encoding.UTF8.GetString(feedJson).Replace("1.0.0", "9.9.9", StringComparison.Ordinal));
        var rejectedFeed = UpdateSignatureVerifier.VerifyFeedAndArchive(tamperedFeed, feedSig, archive, "Glossa-9.9.9-full.nupkg", pubKey);
        Assert.False(rejectedFeed.IsValid);
    }

    [Fact]
    public void CliOptions_AndSingleInstanceCoordinator_IsolatePreviewAndRefuseDuplicateProduction()
    {
        var parsed = CliOptions.Parse(["--preview", "settings-engines", "--dark", "--theme", "teal", "--lang", "zh-Hans"]);
        Assert.True(parsed.UseStubs);
        Assert.True(parsed.IsPreviewMode);
        Assert.Equal("settings-engines", parsed.PreviewScene);
        Assert.Equal(AppearancePreference.Dark, parsed.Appearance);
        Assert.Equal(ColorThemeId.Teal, parsed.ThemeOverride);
        Assert.Equal(InterfaceLanguageMode.SimplifiedChinese, parsed.LanguageOverride);

        var prodPrefix = @"Local\Glossa.TestProd." + Guid.NewGuid().ToString("N");
        var prevPrefix = @"Local\Glossa.TestPrev." + Guid.NewGuid().ToString("N");

        var activated = new ManualResetEventSlim(false);
        using var primary = SingleInstanceCoordinator.Acquire(
            new CliOptions { UseStubs = false },
            onRemoteSignal: () => activated.Set(),
            productionPrefix: prodPrefix,
            previewPrefix: prevPrefix);
        Assert.True(primary.IsPrimaryInstance);

        using var duplicate = SingleInstanceCoordinator.Acquire(
            new CliOptions { UseStubs = false },
            productionPrefix: prodPrefix,
            previewPrefix: prevPrefix);
        Assert.False(duplicate.IsPrimaryInstance);
        Assert.True(activated.Wait(TimeSpan.FromSeconds(2)));

        using var preview = SingleInstanceCoordinator.Acquire(
            new CliOptions { UseStubs = true, PreviewScene = "popover-hover" },
            productionPrefix: prodPrefix,
            previewPrefix: prevPrefix);
        Assert.True(preview.IsPrimaryInstance);
        Assert.True(preview.IsIsolatedPreview);
    }

    [Fact]
    public void ThemeManager_UpdatesBrushesInPlace_DistinctGreenSuccess_AndPreservesTextSelection()
    {
        StaTestRunner.Run(() =>
        {
            var dict = new ResourceDictionary();
            ThemeManager.Shared.Initialize(ColorThemeId.Indigo, AppearancePreference.Light, highContrastOverride: false, targetResources: dict, hookSystemEvents: false);

            var primaryBrushBefore = (SolidColorBrush)dict["Brush.Primary"];
            var successBrush = (SolidColorBrush)dict["Brush.Success"];
            Assert.NotEqual(primaryBrushBefore.Color, successBrush.Color);

            foreach (var theme in new[] { ColorThemeId.Indigo, ColorThemeId.Teal, ColorThemeId.Sky })
            {
                foreach (var dark in new[] { false, true })
                {
                    foreach (var hc in new[] { false, true })
                    {
                        ThemeManager.Shared.SetTheme(theme, dict);
                        ThemeManager.Shared.SetAppearance(dark ? AppearancePreference.Dark : AppearancePreference.Light, hc, dict);

                        var currentPrimary = (SolidColorBrush)dict["Brush.Primary"];
                        var currentSuccess = (SolidColorBrush)dict["Brush.Success"];
                        Assert.Same(primaryBrushBefore, currentPrimary);
                        Assert.NotEqual(currentPrimary.Color, currentSuccess.Color);
                    }
                }
            }

            ThemeManager.Shared.Initialize(ColorThemeId.Indigo, AppearancePreference.Light, targetResources: Application.Current!.Resources, hookSystemEvents: false);
            var tb = new TextBox { Text = "Can I book a window seat?" };
            tb.Select(6, 4);
            ThemeManager.Shared.SetTheme(ColorThemeId.Teal, Application.Current.Resources);
            Assert.Equal("book", tb.SelectedText);
        });
    }

    [Fact]
    public void UnfocusedLookup_OutsideClickDismissesOnlyWhileTransient()
    {
        StaTestRunner.Run(() =>
        {
            var vm = new PopoverViewModel();
            vm.ConfigureHoverLookup("The train is here.", null, "火车到了。");
            var win = new PopoverWindow(vm, new StubAppClipboard())
            {
                ShowActivated = false, Topmost = false, Opacity = 0, ReuseOnDismiss = true
            };
            var listening = new List<bool>();
            win.TransientLookupChanged += listening.Add;
            try
            {
                win.Show();
                Assert.False(win.IsActive);
                vm.SwitchEngine(EngineKind.Gemini);
                win.DismissTransientLookup(win.Handle);
                Assert.True(win.IsVisible);

                vm.IsPinned = true;
                win.DismissTransientLookup(nint.Zero);
                Assert.True(win.IsVisible);
                vm.IsPinned = false;
                win.DismissTransientLookup(nint.Zero);
                Assert.False(win.IsVisible);

                vm.BeginEditOriginal();
                vm.DraftText = "An unfinished draft";
                win.Show();
                win.DismissTransientLookup(nint.Zero);
                Assert.True(win.IsVisible);
                Assert.Equal("An unfinished draft", vm.DraftText);

                vm.CancelEditOriginal();
                win.DismissTransientLookup();
                Assert.False(win.IsVisible);
                Assert.Equal([true, false, true, false, true, false], listening);
            }
            finally
            {
                win.Close();
            }
        });
    }

    [Fact]
    public void PopoverWindow_NonActivatingLookup_SplitAt640px_StreamingSelection_AndAllFiveStates()
    {
        StaTestRunner.Run(() =>
        {
            var clipboard = new StubAppClipboard();
            var vm = new PopoverViewModel();
            vm.ConfigureHoverLookup(
                "Can I book a window seat?",
                (6, 4),
                "我可以预订靠窗的座位吗？",
                (3, 2));

            var win = new PopoverWindow(vm, clipboard);
            try
            {
                Assert.True(vm.IsNonActivatingLookup);
                Assert.Equal(Win32Interop.MA_NOACTIVATE, win.ProcessWindowMessage(Win32Interop.WM_MOUSEACTIVATE, out var handledLookup));
                Assert.True(handledLookup);

                vm.WindowWidth = 432;
                Assert.False(vm.IsTwoPaneLayout);
                vm.WindowWidth = 640;
                Assert.True(vm.IsTwoPaneLayout);
                vm.WindowWidth = 432;

                Assert.Equal("book", vm.FocusedWord);
                string? lookedUpTerm = null;
                bool wasTermLookup = false;
                vm.RetranslateRequested += (term, _, _, _, isTerm) =>
                {
                    lookedUpTerm = term;
                    wasTermLookup = isTerm;
                    vm.ResetTranslation("预订；书籍");
                    vm.Phase = PopoverPhase.Result;
                };
                vm.ToggleWordLookup();
                Assert.Equal("book", lookedUpTerm);
                Assert.True(wasTermLookup);
                Assert.True(vm.IsLookingUpFocusedWord);
                Assert.Equal("book", vm.SourceText);
                vm.ToggleWordLookup();
                Assert.False(vm.IsLookingUpFocusedWord);
                Assert.Equal("Can I book a window seat?", vm.SourceText);

                vm.BeginStreaming(offlinePreviewText: "本地预览译文", waitingEngineName: "Google Cloud");
                Assert.True(vm.HasOfflinePreview);
                vm.AppendStreamPiece("我可以预订");
                Assert.False(vm.HasOfflinePreview);
                win.TranslationResultBox.Select(0, 2);
                vm.AppendStreamPiece("靠窗的座位吗？");
                Assert.Equal("我可以预订靠窗的座位吗？", vm.TranslationText);
                Assert.Equal("我可", win.TranslationResultBox.SelectedText);

                vm.ConfigureFallbackResult("Hello", "你好", EngineKind.OnDevice, "Timeout");
                Assert.Equal(PopoverPhase.FallbackResult, vm.Phase);
                Assert.True(vm.HasFallbackNotice);

                vm.ConfigureUipiElevatedError();
                Assert.Equal(PopoverPhase.Error, vm.Phase);
                Assert.Equal(PopoverErrorActionKind.CaptureScreenRegion, vm.ErrorActionKind);

                vm.OpenEmptyDraft();
                Assert.Equal(PopoverPhase.EmptyDraft, vm.Phase);
                Assert.True(vm.IsTwoPaneLayout);
                vm.WindowWidth = 380;
                Assert.True(vm.IsSingleColumnLayout);
                Assert.False(vm.CanSubmitDraft);
                Assert.False(vm.IsNonActivatingLookup);
                Assert.Equal(Win32Interop.MA_ACTIVATE, win.ProcessWindowMessage(Win32Interop.WM_MOUSEACTIVATE, out var handledEdit));
                Assert.False(handledEdit);
            }
            finally
            {
                win.Close();
            }
        });
    }

    [Fact]
    public void RegionPickerController_SupportsSpacePan_AltLoupe_Arrow1Px10Px_TabMode_AndCancel()
    {
        var picker = new RegionPickerController(new Rect(0, 0, 1920, 1080), ImageCaptureMode.ImageTranslate, dpiScale: 1.0);
        picker.BeginDrag(new Point(100, 100));
        picker.MovePointer(new Point(300, 220));
        Assert.Equal(200, picker.PixelWidth);
        Assert.Equal(120, picker.PixelHeight);

        picker.HandleKeyDown(Key.Space, ModifierKeys.None);
        picker.MovePointer(new Point(350, 250));
        picker.HandleKeyUp(Key.Space, ModifierKeys.None);
        Assert.Equal(150, picker.SelectionRect.Left);
        Assert.Equal(130, picker.SelectionRect.Top);
        Assert.Equal(200, picker.PixelWidth);
        Assert.Equal(120, picker.PixelHeight);

        picker.HandleKeyDown(Key.Right, ModifierKeys.None);
        Assert.Equal(201, picker.PixelWidth);
        picker.HandleKeyDown(Key.Down, ModifierKeys.Shift);
        Assert.Equal(130, picker.PixelHeight);

        picker.HandleKeyDown(Key.LeftAlt, ModifierKeys.Alt);
        Assert.True(picker.IsAltMagnifierVisible);
        picker.HandleKeyUp(Key.LeftAlt, ModifierKeys.None);
        Assert.False(picker.IsAltMagnifierVisible);

        picker.HandleKeyDown(Key.Tab, ModifierKeys.None);
        Assert.Equal(ImageCaptureMode.CaptureText, picker.Mode);

        picker.HandleKeyDown(Key.Escape, ModifierKeys.None);
        Assert.True(picker.IsCanceled);
        Assert.False(picker.IsCommitted);
    }

    [Fact]
    public void LastScreenshot_SurvivesWorkspaceRecreationUntilClearedOrDisabled()
    {
        StaTestRunner.Run(() =>
        {
            var sample = SampleFixtures.CreateWorkspaceSample();
            var ticket = SampleFixtures.CreatePracticeTicket();
            var memory = new ScreenshotMemory();
            var changes = new List<bool>();
            memory.AvailabilityChanged += changes.Add;
            ImageWorkspaceViewModel NewWorkspace() =>
                new(ticket.Bitmap, memory, null, null, ImageViewMode.SideBySide);

            var capture = NewWorkspace();
            capture.ActiveEngine = EngineKind.Gemini;
            capture.LoadDocument(sample.Bitmap, sample.Paragraphs, ImageCaptureMode.CaptureText);
            capture.UpdateSourceParagraphLocally(0, "Corrected text");
            capture.CancelActiveTranslation();

            var clipboard = NewWorkspace();
            clipboard.PasteClipboardDocument(ticket.Bitmap, ticket.Paragraphs, ticket.StubTranslations);
            Assert.True(clipboard.ReopenLastScreenshot());
            Assert.Equal(EngineKind.OnDevice, clipboard.ActiveEngine);
            Assert.Same(sample.Bitmap, clipboard.OriginalBitmap);
            Assert.Equal("Corrected text", clipboard.Paragraphs[0].SourceText);
            Assert.Equal(0, clipboard.ParagraphEngineRequestCount);
            Assert.Equal([true], changes);

            clipboard.ForgetLastScreenshot();
            clipboard.UpdateSourceParagraphLocally(0, "More edits");
            Assert.False(NewWorkspace().ReopenLastScreenshot());
            clipboard.LoadDocument(sample.Bitmap, sample.Paragraphs, ImageCaptureMode.CaptureText);
            clipboard.KeepLastScreenshot = false;
            clipboard.LoadDocument(ticket.Bitmap, ticket.Paragraphs, ImageCaptureMode.CaptureText);
            clipboard.KeepLastScreenshot = true;
            Assert.False(NewWorkspace().ReopenLastScreenshot());
            Assert.Equal([true, false, true, false], changes);
        });
    }

    [Fact]
    public void ImageWorkspace_RetriesOnlyMissingParagraphsAndDiscardsLateSelectionResults()
    {
        StaTestRunner.RunAsync(async () =>
        {
            var sample = SampleFixtures.CreateWorkspaceSample();
            var pending = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
            var calls = new List<string>();
            var vm = new ImageWorkspaceViewModel(
                sample.Bitmap, sample.Paragraphs.Take(2).ToArray(),
                translateSingleParagraphAsync: (text, _, _, _) =>
                {
                    calls.Add(text);
                    if (calls.Count == 2) return Task.FromException<string>(new IOException("offline"));
                    return text == "first selection" ? pending.Task : Task.FromResult("译文");
                },
                deferInitialTranslation: true);

            Assert.True(vm.ReopenLastScreenshot());
            Assert.True(vm.ShowTranslationAction);
            Assert.Empty(calls);
            await vm.TranslatePendingParagraphsAsync();
            Assert.Equal(2, calls.Count);
            Assert.NotNull(vm.Paragraphs[1].ErrorMessage);
            Assert.True(vm.ReopenLastScreenshot());
            Assert.True(vm.ShowTranslationAction);
            Assert.Equal(2, calls.Count);
            await vm.TranslateActiveSelectionAsync();
            Assert.Equal([vm.Paragraphs[0].SourceText, vm.Paragraphs[1].SourceText, vm.Paragraphs[1].SourceText], calls);
            Assert.Null(vm.Paragraphs[1].ErrorMessage);
            await vm.TranslateActiveSelectionAsync();
            Assert.Equal(3, calls.Count);

            vm.SelectedText = "first selection";
            var translation = vm.TranslateActiveSelectionAsync();
            vm.SelectedText = "next selection";
            pending.SetResult("stale");
            await translation;
            Assert.Null(vm.InlineSelectionTranslation);
        });
    }

    [Fact]
    public void TranslatedImage_KeepsTheTimeUnderAnOverlappingLabelIntact()
    {
        StaTestRunner.Run(() =>
        {
            var ticket = SampleFixtures.CreatePracticeTicket();
            var label = new OcrParagraph("label", "Departure time", 29, 270, 145, 36, []);
            var time = new OcrParagraph("time", "09:24", 25, 296, 118, 52, []);
            var result = TranslatedImageRenderer.Render(ticket.Bitmap, [
                new(label, label.Text, "列车的出发时间"),
                new(time, time.Text, time.Text)
            ]);

            var area = new Int32Rect(24, 309, 135, 41);
            var expected = new byte[area.Width * area.Height * 4];
            var actual = new byte[expected.Length];
            ticket.Bitmap.CopyPixels(area, expected, area.Width * 4, 0);
            result.Image.CopyPixels(area, actual, area.Width * 4, 0);
            Assert.Equal(expected, actual);
        });
    }

    [Fact]
    public void ImageWorkspace_PreservesOriginalPixels_RetranslatesSingleParagraph_AndRetainsLastScreenshotInMemory()
    {
        StaTestRunner.Run(() =>
        {
            var sample = SampleFixtures.CreateWorkspaceSample();
            var originalBytesBefore = TranslatedImageRenderer.ExtractBgraPixels(sample.Bitmap, out _, out _, out _);

            var vm = new ImageWorkspaceViewModel(
                sample.Bitmap,
                sample.Paragraphs,
                ImageCaptureMode.ImageTranslate,
                sample.StubTranslations,
                (text, _, _, _) => Task.FromResult($"重译：{text}"),
                isScreenCapture: true);

            Assert.NotNull(vm.TranslatedBitmap);
            Assert.True(vm.HasLastScreenshot);

            var originalBytesAfter = TranslatedImageRenderer.ExtractBgraPixels(vm.OriginalBitmap, out _, out _, out _);
            Assert.Equal(originalBytesBefore, originalBytesAfter);

            vm.IsImageCopied = true;
            vm.IsTextCopied = true;
            vm.UpdateTranslatedParagraphLocally(0, "手动润色标题");
            Assert.Equal(0, vm.ParagraphEngineRequestCount);
            Assert.False(vm.IsImageCopied);
            Assert.False(vm.IsTextCopied);

            vm.UpdateSourceParagraphAndRetranslateAsync(1, "Updated Heading").GetAwaiter().GetResult();
            Assert.Equal(1, vm.ParagraphEngineRequestCount);
            Assert.Equal("重译：Updated Heading", vm.Paragraphs[1].TranslatedText);

            var ticket = SampleFixtures.CreatePracticeTicket();
            vm.ViewMode = ImageViewMode.TextComparison;
            vm.PasteClipboardDocument(ticket.Bitmap, ticket.Paragraphs, ticket.StubTranslations);
            Assert.Equal("Vancouver to Jasper", vm.Paragraphs[0].SourceText);

            vm.IsImageCopied = true;
            vm.IsTextCopied = true;
            vm.ShowOriginalOverlay = true;
            Assert.True(vm.ReopenLastScreenshot());
            Assert.False(vm.IsImageCopied);
            Assert.False(vm.IsTextCopied);
            Assert.False(vm.ShowOriginalOverlay);
            Assert.Same(sample.Bitmap, vm.OriginalBitmap);
            Assert.Equal(ImageViewMode.TextComparison, vm.ViewMode);
            Assert.Equal(1, vm.ParagraphEngineRequestCount);
            Assert.Equal("手动润色标题", vm.Paragraphs[0].TranslatedText);
            Assert.Equal("重译：Updated Heading", vm.Paragraphs[1].TranslatedText);

            vm.ForgetLastScreenshot();
            Assert.False(vm.HasLastScreenshot);
        });
    }

    [Fact]
    public void VoicePicker_RetainsMissingPreferencesButOnlyOffersPlayableVoices()
    {
        var voices = new SpeechVoiceInfo[]
        {
            new("en-id", "Local English", "en-US", "en"),
            new("en-disabled", "Unavailable", "en-GB", "en", IsDirectlySelectableInSapi: false),
            new("zh-id", "Local Chinese", "zh-CN", "zh-Hans")
        };
        using var speech = new StubSpeechService(voices);
        var settings = new SpeechSettings();
        settings.Voices["en"] = "uninstalled";
        var saves = 0;
        var picker = new VoicePickerViewModel("en", settings, speech, () => saves++);
        Assert.True(picker.IsLoading);
        picker.SetVoices([]);
        Assert.False(picker.CanPreview);
        Assert.NotNull(picker.Hint);
        picker.Preview.Execute(null);
        Assert.False(speech.IsSpeaking);

        picker.SetVoices(voices);
        Assert.Equal([SpeechLanguageMapper.AutomaticVoicePreference, "en-id"], picker.Choices.Select(v => v.Id));
        Assert.Equal(0, picker.SelectedIndex);
        Assert.Equal("uninstalled", settings.Voices["en"]);
        picker.SelectedIndex = -1;
        Assert.Equal(0, saves);
        picker.SelectedIndex = 1;
        Assert.Equal("en-id", settings.Voices["en"]);
        picker.Preview.Execute(null);
        Assert.Equal("en-id", speech.LastSelectedVoice?.Id);
        Assert.Equal(UIStrings.Popover.StopReading, picker.PreviewLabel);
        picker.SelectedIndex = 0;
        Assert.False(speech.IsSpeaking);
        Assert.False(settings.Voices.ContainsKey("en"));
        Assert.Equal(2, saves);

        settings.Voices["en"] = "Local English";
        picker.SetVoices(voices);
        Assert.Equal(1, picker.SelectedIndex);
        Assert.Equal(2, saves);
    }

    [Fact]
    public void KeySetup_OnlyOffersOfficialPagesAndClearsFeedbackWhenSwitchingEngines()
    {
        var vm = new SettingsViewModel(new InMemorySettingsPersistence(), new InMemorySecretStore(),
            new StubStartupRegistration(), new AppUpdaterService(isStubMode: true));
        try
        {
            vm.SelectedEngineForConfig = EngineKind.Gemini;
            Assert.Equal("https://aistudio.google.com/api-keys", vm.KeyPageUrl);
            vm.ShowKeyPageAddress = true;
            Assert.False(vm.SaveSecretForSelectedEngine());
            Assert.True(vm.HasSecretError);

            var changed = new HashSet<string?>();
            vm.PropertyChanged += (_, e) => changed.Add(e.PropertyName);
            vm.SelectedEngineForConfig = EngineKind.GoogleCloud;
            Assert.Contains(nameof(vm.KeyPageUrl), changed);
            Assert.Contains(nameof(vm.HasSecretFeedback), changed);
            Assert.Equal("https://console.cloud.google.com/apis/credentials", vm.KeyPageUrl);
            Assert.False(vm.ShowKeyPageAddress);
            Assert.False(vm.HasSecretFeedback);
            Assert.False(vm.SaveSecretForSelectedEngine());
            Assert.True(vm.HasSecretError);

            vm.ApiKeyBaseUrl = "https://example.invalid/v1";
            foreach (var engine in Enum.GetValues<EngineKind>().Except([EngineKind.Gemini, EngineKind.GoogleCloud]))
            {
                vm.SelectedEngineForConfig = engine;
                Assert.Null(vm.KeyPageUrl);
                Assert.False(vm.HasSecretFeedback);
            }
        }
        finally
        {
            vm.Detach();
        }
    }

    [Fact]
    public void Settings_Onboarding_TrayMenu_AndSnapshotRenderer_WorkEndToEnd()
    {
        StaTestRunner.Run(() =>
        {
            var persistence = new InMemorySettingsPersistence();
            var secrets = new InMemorySecretStore();
            var startup = new StubStartupRegistration();
            var updater = new AppUpdaterService(isStubMode: true);
            var clipboard = new StubAppClipboard();

            var settingsVm = new SettingsViewModel(persistence, secrets, startup, updater);

            settingsVm.DefaultScreenshotViewIndex = 2;
            settingsVm.DefaultScreenshotViewIndex = -1;
            Assert.Equal(ImageViewMode.TextComparison, settingsVm.CurrentSettings.Screenshots.DefaultView);

            Assert.False(settingsVm.TrySelectDefaultEngine(EngineKind.Gemini));
            Assert.Equal(SettingsSection.Engines, settingsVm.ActiveSection);
            Assert.Equal(EngineKind.OnDevice, settingsVm.CurrentSettings.Engines.Preferred);

            settingsVm.StartRecordingShortcut("primary");
            Assert.True(settingsVm.RecordKeyPress(Key.T, ModifierKeys.None));
            Assert.True(settingsVm.ShortcutRows[0].ShowPlainKeyWarning);

            settingsVm.ToggleClearOrUndoAllShortcuts();
            Assert.True(settingsVm.CurrentSettings.Triggers.IsEmpty);
            Assert.True(settingsVm.CanUndoClearShortcuts);
            settingsVm.ToggleClearOrUndoAllShortcuts();
            Assert.Equal("T", settingsVm.CurrentSettings.Triggers.Primary?.Key);

            settingsVm.SelectedEngineForConfig = EngineKind.OnDevice;
            settingsVm.RunOrCancelTestTranslationAsync().GetAwaiter().GetResult();
            Assert.True(settingsVm.IsTrialSuccess);
            Assert.Equal(EngineDefaults.ExpectedStubChinese, settingsVm.TrialOutputText);
            Assert.True(settingsVm.LastTrialTtftMs >= 1);
            Assert.True(settingsVm.LastTrialTotalMs >= settingsVm.LastTrialTtftMs);

            var onboardingVm = new OnboardingViewModel(clipboard);
            onboardingVm.CopyPracticeBookingCode();
            Assert.True(onboardingVm.IsBookingCodeCopied);
            Assert.Equal("MAPLE42", clipboard.LastCopiedText);

            UIStrings.IsChinese = true;
            var zhItems = TrayMenuWindow.BuildItems(
                new TrayMenuState(new TriggerKeys(), HasClipboardImage: true, HasLastScreenshot: true, HasUpdateAvailable: false),
                new TrayMenuActions(() => { }, () => { }, () => { }, () => { }, () => { }, () => { }, () => { }, () => { }, () => { }, () => { }, () => { }, () => { }));
            Assert.Contains(zhItems, i => i.Title == "输入翻译…");
            Assert.Contains(zhItems, i => i.Title == "退出 Glossa");
            UIStrings.IsChinese = false;

            foreach (var scene in CliOptions.SupportedScenes)
            {
                var tempPng = Path.Combine(Path.GetTempPath(), $"glossa-test-{scene}-{Guid.NewGuid():N}.png");
                try
                {
                    SnapshotRenderer.RenderSceneToPng(scene, tempPng, dpi: 96.0);
                    Assert.True(File.Exists(tempPng), $"Missing PNG for scene {scene}");
                    var bytes = File.ReadAllBytes(tempPng);
                    Assert.True(bytes.Length > 2048, $"PNG too small for scene {scene}");
                    Assert.Equal(0x89, bytes[0]);
                    Assert.Equal(0x50, bytes[1]);
                    Assert.Equal(0x4E, bytes[2]);
                    Assert.Equal(0x47, bytes[3]);
                }
                finally
                {
                    if (File.Exists(tempPng))
                    {
                        File.Delete(tempPng);
                    }
                }
            }
        });
    }

    [Fact]
    public void ProductionCliFlags_AndPerMonitorV2PopoverClamping_KeepProductionModeClean()
    {
        var prodFlags = CliOptions.Parse(
            ["--software-render", "--open-engines", "--open-composer", "--dark", "--theme", "sky", "--lang", "en"]);
        Assert.True(prodFlags.SoftwareRender);
        Assert.True(prodFlags.OpenEnginesOnLaunch);
        Assert.True(prodFlags.OpenComposerOnLaunch);
        Assert.True(prodFlags.HasExplicitLaunchWindow);
        Assert.False(prodFlags.UseStubs);
        Assert.False(prodFlags.IsPreviewMode);
        Assert.False(prodFlags.IsSnapshotMode);

        var envFlags = CliOptions.Parse(
            ["--open-settings"],
            key => key == "GLOSSA_SOFTWARE_RENDER" ? "1" : null);
        Assert.True(envFlags.SoftwareRender);
        Assert.True(envFlags.OpenSettingsOnLaunch);
        Assert.False(envFlags.UseStubs);
        Assert.False(envFlags.IsPreviewMode);

        var autostartFlags = CliOptions.Parse(["--autostart"]);
        Assert.True(autostartFlags.IsAutostart);
        Assert.False(autostartFlags.HasExplicitLaunchWindow);
        Assert.False(autostartFlags.UseStubs);
        Assert.False(autostartFlags.IsPreviewMode);

        StaTestRunner.Run(() =>
        {
            var iconStream = Application.GetResourceStream(
                new Uri("pack://application:,,,/Glossa;component/Assets/AppIcon.ico", UriKind.Absolute));
            Assert.NotNull(iconStream);
            using (iconStream!.Stream)
            {
                var decoder = new System.Windows.Media.Imaging.IconBitmapDecoder(
                    iconStream.Stream,
                    System.Windows.Media.Imaging.BitmapCreateOptions.PreservePixelFormat,
                    System.Windows.Media.Imaging.BitmapCacheOption.OnLoad);
                var widths = decoder.Frames.Select(f => f.PixelWidth).OrderBy(w => w).ToArray();
                Assert.Equal(new[] { 16, 32, 48, 64, 128, 256 }, widths);
            }
        });

        var primaryWork = new PixelRect(0, 0, 2880, 1560);
        var (clampedX, clampedY) = PopoverWindow.ComputeClampedPhysicalOrigin(
            new PhysicalPoint(2850, 1540),
            primaryWork,
            dpiScale: 1.5,
            logicalWidth: 432,
            logicalHeight: 290);
        Assert.Equal(2880 - (int)Math.Round(432 * 1.5) - (int)Math.Round(8 * 1.5), clampedX);
        Assert.Equal(1560 - (int)Math.Round(290 * 1.5) - (int)Math.Round(8 * 1.5), clampedY);

        var leftMonitorWork = new PixelRect(-1920, -200, 1920, 1040);
        var (negX, negY) = PopoverWindow.ComputeClampedPhysicalOrigin(
            new PhysicalPoint(-1500, -120),
            leftMonitorWork,
            dpiScale: 1.0,
            logicalWidth: 432,
            logicalHeight: 290);
        Assert.Equal(-1500 + 12, negX);
        Assert.Equal(-120 + 16, negY);
    }

    [Fact]
    public void MissingPackAction_NotifiesExistingPopoverWhenActionBecomesAvailable()
    {
        var vm = new PopoverViewModel();
        var visible = false;
        vm.PropertyChanged += (_, change) =>
        {
            if (change.PropertyName == nameof(vm.HasErrorAction)) visible = vm.HasErrorAction;
        };

        vm.ConfigureError("Keep my text", "Missing", "Download", PopoverErrorActionKind.DownloadLanguagePacks);
        Assert.True(visible);
        vm.ErrorActionKind = PopoverErrorActionKind.None;
        Assert.False(visible);
        Assert.Equal("Keep my text", vm.SourceText);
    }

    [Fact]
    public void Draft_OldErrorCannotReplaceEdits_AndMissingPackKeepsTheSource()
    {
        var vm = new PopoverViewModel();
        vm.OpenEmptyDraft();
        vm.DraftText = "my original";
        vm.SubmitDraft();
        vm.BeginStreaming();
        vm.DraftText = "my original and the next words";
        vm.ConfigureError("my original", "Old request", "Setup", PopoverErrorActionKind.DownloadLanguagePacks);
        Assert.Equal("my original and the next words", vm.DraftText);
        Assert.False(vm.IsErrorVisible);
        Assert.False(vm.IsLoadingVisible);

        vm.IsEditableMode = false;
        vm.ConfigureError("lookup", "Missing", "Setup", PopoverErrorActionKind.DownloadLanguagePacks);
        vm.TriggerErrorAction();
        Assert.True(vm.IsEditableMode);
        Assert.Equal("lookup", vm.DraftText);
        var retried = new List<string>();
        vm.RetranslateRequested += (text, _, _, _, _) => retried.Add(text);
        vm.RetryMissingOfflineTranslation();
        vm.ActiveEngine = EngineKind.GoogleCloud;
        vm.RetryMissingOfflineTranslation();
        Assert.Equal(["lookup"], retried);
    }

    [Fact]
    public async Task FailedLookup_PreservesTheDraftAndThePendingTranslation()
    {
        var selection = new StubSelectionTextReader();
        var hover = new StubHoverTextReader { CannedResponse = new SourceText("", LookupOrigin.Hover) };
        using var lookup = new PopoverLookup(selection, hover);
        var vm = new PopoverViewModel();
        vm.OpenEmptyDraft();
        vm.DraftText = "Keep this draft";
        vm.SubmitDraft();
        vm.BeginStreaming();
        vm.AppendStreamPiece("保留");
        var translation = lookup.BeginTranslation();
        var key = new Glossa.Capture.TriggerAction(TriggerActionKind.Translate, default, default);
        foreach (var elevated in new[] { true, false })
        {
            Assert.Null(await lookup.ReadAsync(key with { IsTargetElevated = elevated }, vm, "F5"));
            Assert.False(translation.IsCancellationRequested);
            Assert.True(vm.IsEditableMode);
            Assert.True(vm.HasCaptureNotice);
            Assert.Equal("Keep this draft", vm.DraftText);
            Assert.Equal("保留", vm.TranslationText);
            Assert.Equal(PopoverPhase.Streaming, vm.Phase);
        }

        var requested = PopoverErrorActionKind.None;
        vm.ErrorActionRequested += action => requested = action;
        vm.RequestScreenCapture();
        Assert.Equal(PopoverErrorActionKind.CaptureScreenRegion, requested);
        Assert.False(vm.HasCaptureNotice);
        vm.AppendStreamPiece("草稿");
        Assert.Equal("保留草稿", vm.TranslationText);
        selection.ActiveSelection = "Next phrase";
        Assert.Equal("Next phrase", (await lookup.ReadAsync(key, vm, "F5"))?.Text);
        lookup.BeginTranslation();
        Assert.True(translation.IsCancellationRequested);
    }

    [Fact]
    public async Task LateCapture_CannotOverwriteNewTypingOrAnExplicitTranslation()
    {
        var selection = new DeferredSelection();
        using var lookup = new PopoverLookup(selection, new StubHoverTextReader());
        var vm = new PopoverViewModel();
        vm.OpenEmptyDraft();
        var key = new Glossa.Capture.TriggerAction(TriggerActionKind.Translate, default, default);
        var pending = lookup.ReadAsync(key, vm, "F5");
        vm.DraftText = "New draft";
        selection.Complete();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => pending);
        var superseded = lookup.ReadAsync(key, vm, "F5");
        var translation = lookup.BeginTranslation();
        selection.Complete();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => superseded);
        Assert.Equal("New draft", vm.DraftText);
        Assert.False(translation.IsCancellationRequested);
    }

    private sealed class DeferredSelection : ISelectionTextReader
    {
        private TaskCompletionSource<SourceText?>? _pending;
        public Task<SourceText?> ReadSelectedTextAsync(CancellationToken ct = default)
        {
            _pending = new(TaskCreationOptions.RunContinuationsAsynchronously);
            return _pending.Task;
        }

        public void Complete() => _pending!.SetResult(new SourceText("Late result", LookupOrigin.Selection));
    }

    [Fact]
    public void Guide_ReopensForMissingDefaultTextPack_AndRemembersLanguage()
    {
        var persistence = new InMemorySettingsPersistence();
        var settings = persistence.Load();
        Assert.True(App.ShouldOpenGuide(settings, canTranslate: true));
        settings.HasShownOnboarding = true;
        settings.Engines.Preferred = EngineKind.OnDevice;
        Assert.True(App.ShouldOpenGuide(settings, canTranslate: false));
        Assert.False(App.ShouldOpenGuide(settings, canTranslate: true));
        settings.Engines.Preferred = EngineKind.GoogleCloud;
        Assert.False(App.ShouldOpenGuide(settings, canTranslate: false));

        var wasChinese = UIStrings.IsChinese;
        var guide = new OnboardingViewModel(new StubAppClipboard(), settings, persistence: persistence);
        try
        {
            guide.InterfaceLanguageIndex = 2;
            Assert.Equal(InterfaceLanguageMode.SimplifiedChinese, persistence.Load().InterfaceLanguage);
            Assert.Equal(EngineKind.GoogleCloud, persistence.Load().Engines.Preferred);
            Assert.True(UIStrings.IsChinese);
        }
        finally
        {
            guide.Detach();
            UIStrings.IsChinese = wasChinese;
        }
    }

    [Fact]
    public async Task OfflineSetup_CloseAndReopenKeepsTheSameDownloadAndTranslationSurvivesOcrFailure()
    {
        var finish = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        int calls = 0;
        var coordinator = new StubOfflineModelCoordinator(false, false, async (progress, ct) =>
        {
            Interlocked.Increment(ref calls);
            progress!.Report(0.35);
            started.TrySetResult();
            await finish.Task.WaitAsync(ct);
            throw new HttpRequestException("Do not display this signed CDN URL");
        });
        using var offline = new OfflineSetupViewModel(coordinator);
        var guide = new OnboardingViewModel(new StubAppClipboard(), offline: offline);
        var first = guide.Offline.DownloadAsync();
        await started.Task.WaitAsync(TimeSpan.FromSeconds(3));
        guide.Detach();
        var reopened = new OnboardingViewModel(new StubAppClipboard(), offline: offline);
        try
        {
            Assert.True(reopened.Offline.IsDownloading);
            Assert.Equal(35, reopened.Offline.ProgressPercent);
            var duplicate = reopened.Offline.DownloadAsync();
            Assert.Same(first, duplicate);
            Assert.Equal(1, calls);
            coordinator.SetState(true, false);
            Assert.True(reopened.Offline.CanTranslate);
            finish.TrySetResult();
            await Task.WhenAll(first, duplicate);
            Assert.True(reopened.Offline.CanTranslate);
            Assert.True(reopened.Offline.HasError);
            Assert.DoesNotContain("CDN URL", reopened.Offline.ErrorMessage);
            Assert.True(reopened.Offline.ShowDownload);
            await reopened.TryOfflineAsync();
            Assert.True(reopened.HasTranslation);
        }
        finally
        {
            finish.TrySetResult();
            await first;
            reopened.Detach();
        }
    }

    [Fact]
    public async Task OfflineModelDownload_SupportsProgress_Cancellation_ErrorRetry_AndImmediateEngineReadiness()
    {
        var tempRoot = Path.Combine(Path.GetTempPath(), $"glossa-offline-test-{Guid.NewGuid():N}");
        var emptyBergamot = Path.Combine(tempRoot, "bergamot");
        var emptyOcr = Path.Combine(tempRoot, "ocr");
        try
        {
            var liveEmpty = new LiveOfflineModelCoordinator(emptyBergamot, emptyOcr);
            var readiness = liveEmpty.CheckReadiness();
            Assert.False(readiness.IsTranslationReady);
            Assert.False(readiness.IsOcrReady);
            Assert.False(readiness.IsAllReady);
            Assert.False(readiness.HasPartialDownload);
            Assert.Equal(254, readiness.DownloadMegabytes);

            var pair = BergamotPackManager.SupportedPacks[0];
            var asset = pair.RequiredAssets.MinBy(a => a.ExpectedBytes)!;
            var pairDir = Directory.CreateDirectory(Path.Combine(emptyBergamot, pair.PairId));
            using (var file = File.Create(Path.Combine(pairDir.FullName, asset.FileName)))
                file.SetLength(asset.ExpectedBytes);
            var partial = liveEmpty.CheckReadiness();
            Assert.True(partial.HasPartialDownload);
            Assert.False(partial.IsTranslationReady);
            using var setup = new OfflineSetupViewModel(liveEmpty);
            Assert.Equal(UIStrings.Onboarding.ContinueDownload, setup.DownloadLabel);
        }
        finally
        {
            if (Directory.Exists(tempRoot))
            {
                Directory.Delete(tempRoot, recursive: true);
            }
        }

        var mode = "fail";
        IProgress<double>? previous = null;
        var cancelGate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var pauseObserved = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        var coordinator = new StubOfflineModelCoordinator(
            isTranslationReady: false,
            isOcrReady: false,
            customDownloadAction: async (progress, ct) =>
            {
                if (mode == "fail")
                {
                    progress?.Report(0.15);
                    await Task.Yield();
                    throw new HttpRequestException("Simulated offline model CDN failure.");
                }

                if (mode == "cancel")
                {
                    progress?.Report(0.35);
                    previous = progress;
                    pauseObserved.TrySetResult();
                    await cancelGate.Task.WaitAsync(ct);
                    return;
                }

                progress?.Report(0.25);
                previous?.Report(0.97);
                await Task.Yield();
                progress?.Report(0.75);
                await Task.Yield();
            });

        var persistence = new InMemorySettingsPersistence();
        var secrets = new InMemorySecretStore();
        var startup = new StubStartupRegistration();
        var updater = new AppUpdaterService(isStubMode: true);
        var clipboard = new StubAppClipboard();

        using var offline = new OfflineSetupViewModel(coordinator);
        var settingsVm = new SettingsViewModel(persistence, secrets, startup, updater, offline: offline)
        {
            SelectedEngineForConfig = EngineKind.OnDevice
        };
        var onboardingVm = new OnboardingViewModel(clipboard, settingsVm.CurrentSettings, offline);

        Assert.False(settingsVm.Offline.CanTranslate);
        Assert.False(settingsVm.IsSelectedEngineConfigured);
        Assert.True(settingsVm.Offline.ShowDownload);
        Assert.False(onboardingVm.Offline.CanTranslate);
        Assert.True(onboardingVm.Offline.ShowDownload);

        await settingsVm.Offline.DownloadAsync();
        Assert.True(settingsVm.Offline.HasError);
        Assert.Equal(UIStrings.Onboarding.NetworkError, settingsVm.Offline.ErrorMessage);
        Assert.Equal(UIStrings.Popover.Retry, settingsVm.Offline.DownloadLabel);
        Assert.False(settingsVm.IsSelectedEngineConfigured);

        mode = "cancel";
        var inflightCancelTask = settingsVm.Offline.DownloadAsync();
        await pauseObserved.Task;
        Assert.True(settingsVm.Offline.IsDownloading);
        Assert.Equal(35, settingsVm.Offline.ProgressPercent);
        Assert.True(settingsVm.Offline.CanCancel);

        settingsVm.Offline.Cancel();
        await inflightCancelTask;
        Assert.False(settingsVm.Offline.IsDownloading);
        Assert.False(settingsVm.Offline.HasError);
        Assert.False(settingsVm.IsSelectedEngineConfigured);

        mode = "succeed";
        var observedPercents = new List<int>();
        onboardingVm.Offline.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(OfflineSetupViewModel.ProgressPercent))
            {
                observedPercents.Add(onboardingVm.Offline.ProgressPercent);
            }
        };

        await onboardingVm.Offline.DownloadAsync();
        Assert.True(onboardingVm.Offline.CanTranslate);
        Assert.False(onboardingVm.Offline.ShowDownload);
        Assert.DoesNotContain(97, observedPercents);
        Assert.Contains(25, observedPercents);
        Assert.Contains(75, observedPercents);
        Assert.Contains(100, observedPercents);

        Assert.True(settingsVm.Offline.CanTranslate);
        Assert.True(settingsVm.Offline.IsOcrReady);
        Assert.True(settingsVm.IsSelectedEngineConfigured);
        Assert.False(settingsVm.Offline.ShowDownload);

        onboardingVm.Detach();
        settingsVm.Detach();
    }

    [Fact]
    public void AsyncImageWorkspace_UsesTargetLanguageRule_PreservesLiterals_StreamsParagraphBatch_AndCancelsCleanly()
    {
        StaTestRunner.RunAsync(async () =>
        {
            var ticket = SampleFixtures.CreatePracticeTicket();
            var paragraphs = new List<OcrParagraph>
            {
                new("p0", "Vancouver to Jasper", 24, 24, 200, 24, [new OcrWordBox("Vancouver", 24, 24, 90, 22), new OcrWordBox("Jasper", 140, 24, 70, 22)]),
                new("p1", "09:24", 24, 60, 56, 20, [new OcrWordBox("09:24", 24, 60, 56, 20)]),
                new("p2", "欢迎使用 Glossa 截图翻译", 24, 96, 200, 24, [new OcrWordBox("欢迎使用", 24, 96, 80, 22), new OcrWordBox("截图翻译", 110, 96, 80, 22)]),
                new("p3", "8A", 24, 132, 34, 20, [new OcrWordBox("8A", 24, 132, 34, 20)])
            };

            var recordedTargets = new Dictionary<string, string>(StringComparer.Ordinal);
            var releaseGate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

            var mockEngine = new ControlledBatchTestEngine(async (req, ct) =>
            {
                lock (recordedTargets)
                {
                    recordedTargets[req.Text] = req.TargetLanguage;
                }

                await releaseGate.Task.WaitAsync(ct);
                return req.TargetLanguage == "en"
                    ? "Welcome to Glossa Image Translate"
                    : "温哥华至贾斯珀";
            });

            var translator = new Translator(mockEngine);
            var vm = new ImageWorkspaceViewModel(
                ticket.Bitmap,
                paragraphs,
                ImageCaptureMode.ImageTranslate,
                pretranslated: null,
                isScreenCapture: true,
                translateBatchAsync: (reqs, _, ct) => translator.TranslateParagraphsAsync(reqs, ct: ct),
                deferInitialTranslation: true);

            Assert.Equal(4, vm.Paragraphs.Count);
            Assert.True(vm.Paragraphs[0].IsPending);
            Assert.False(vm.Paragraphs[1].IsPending);
            Assert.Equal("09:24", vm.Paragraphs[1].TranslatedText);
            Assert.True(vm.Paragraphs[2].IsPending);
            Assert.False(vm.Paragraphs[3].IsPending);
            Assert.Equal("8A", vm.Paragraphs[3].TranslatedText);

            var translateTask = vm.TranslatePendingParagraphsAsync();
            releaseGate.TrySetResult();
            await translateTask;

            Assert.Equal("zh-Hans", recordedTargets["Vancouver to Jasper"]);
            Assert.Equal("en", recordedTargets["欢迎使用 Glossa 截图翻译"]);
            Assert.False(recordedTargets.ContainsKey("09:24"));
            Assert.False(recordedTargets.ContainsKey("8A"));

            Assert.Equal("温哥华至贾斯珀", vm.Paragraphs[0].TranslatedText);
            Assert.Equal("09:24", vm.Paragraphs[1].TranslatedText);
            Assert.Equal("Welcome to Glossa Image Translate", vm.Paragraphs[2].TranslatedText);
            Assert.Equal("8A", vm.Paragraphs[3].TranslatedText);
            Assert.All(vm.Paragraphs, p => Assert.False(p.IsPending));

            var neverFinishingGate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            var enteredInFlight = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            CancellationToken observedToken = default;

            var blockingEngine = new ControlledBatchTestEngine(async (_, ct) =>
            {
                observedToken = ct;
                enteredInFlight.TrySetResult();
                await neverFinishingGate.Task.WaitAsync(ct);
                return "STALE";
            });
            var blockingTranslator = new Translator(blockingEngine);
            var cancelVm = new ImageWorkspaceViewModel(
                ticket.Bitmap,
                [paragraphs[0]],
                ImageCaptureMode.ImageTranslate,
                pretranslated: null,
                translateBatchAsync: (reqs, _, ct) => blockingTranslator.TranslateParagraphsAsync(reqs, ct: ct),
                deferInitialTranslation: true);

            var inflight = cancelVm.TranslatePendingParagraphsAsync();
            await enteredInFlight.Task;
            cancelVm.CancelActiveTranslation();
            await inflight;
            Assert.True(observedToken.IsCancellationRequested);
            Assert.NotEqual("STALE", cancelVm.Paragraphs[0].TranslatedText);
        });
    }

    [Fact]
    public void PopoverDraft_AutoDetectsEnglishAndChineseTargetLanguages_AndHonorsExplicitSwap()
    {
        var vm = new PopoverViewModel();
        vm.OpenEmptyDraft(targetLang: "zh-Hans", engine: EngineKind.OnDevice);

        var observed = new List<(string Text, string? Source, string Target)>();
        vm.RetranslateRequested += (text, src, dst, _, _) =>
        {
            observed.Add((text, src, dst));
            vm.ResetTranslation(dst == "en" ? "Distributed systems keep data consistent." : "分布式系统保持数据一致性。");
            vm.Phase = PopoverPhase.Result;
        };

        vm.DraftText = "分布式系统在发生网络故障时需要保持数据一致性。";
        Assert.Equal("en", vm.TargetLanguage);
        vm.SubmitDraft();
        Assert.Single(observed);
        Assert.Null(observed[0].Source);
        Assert.Equal("en", observed[0].Target);

        vm.DraftText = "Distributed systems fail in subtle ways when network partitions occur.";
        Assert.Equal("zh-Hans", vm.TargetLanguage);
        vm.SubmitDraft();
        Assert.Equal(2, observed.Count);
        Assert.Null(observed[1].Source);
        Assert.Equal("zh-Hans", observed[1].Target);

        vm.SwapLanguages();
        Assert.Equal(3, observed.Count);
        Assert.Equal("zh-Hans", observed[2].Source);
        Assert.Equal("en", observed[2].Target);
    }

    private static string GetCallerSourceDirectory([System.Runtime.CompilerServices.CallerFilePath] string callerPath = "")
        => Path.GetDirectoryName(callerPath) ?? AppContext.BaseDirectory;

    private static string? LocateBuiltReleasesDirectory()
    {
        foreach (var start in new[] { AppContext.BaseDirectory, Directory.GetCurrentDirectory(), GetCallerSourceDirectory() })
        {
            if (string.IsNullOrWhiteSpace(start) || !Directory.Exists(start))
            {
                continue;
            }

            var dir = new DirectoryInfo(start);
            while (dir is not null)
            {
                var candidate = Path.Combine(dir.FullName, "windows", "build", "releases");
                if (File.Exists(Path.Combine(candidate, "releases.win.json")))
                {
                    return candidate;
                }

                var siblingCandidate = Path.Combine(dir.FullName, "build", "releases");
                if (File.Exists(Path.Combine(siblingCandidate, "releases.win.json")))
                {
                    return siblingCandidate;
                }

                dir = dir.Parent;
            }
        }

        return null;
    }

    [Fact]
    public void SystemAppClipboard_RetriesOnClipbrdECantOpen_NeverCrashes_AndProvidesFrozenImageFallback()
    {
        const int clipbrdECantOpen = unchecked((int)0x800401D0);

        Assert.True(App.IsTransientClipboardException(new System.Runtime.InteropServices.COMException("CLIPBRD_E_CANT_OPEN", clipbrdECantOpen)));
        Assert.True(App.IsTransientClipboardException(new InvalidOperationException("Wrapped", new System.Runtime.InteropServices.COMException("CLIPBRD_E_CANT_OPEN", clipbrdECantOpen))));
        Assert.False(App.IsTransientClipboardException(new InvalidOperationException("Other error")));

        var textAttempts = 0;
        string? osStoredText = null;
        var imageAttempts = 0;
        System.Windows.Media.Imaging.BitmapSource? osStoredImage = null;

        var transientClipboard = new SystemAppClipboard(
            osSetText: t =>
            {
                if (++textAttempts < 3)
                {
                    throw new System.Runtime.InteropServices.COMException("CLIPBRD_E_CANT_OPEN", clipbrdECantOpen);
                }

                osStoredText = t;
            },
            osSetImage: bmp =>
            {
                if (++imageAttempts < 3)
                {
                    throw new System.Runtime.InteropServices.COMException("CLIPBRD_E_CANT_OPEN", clipbrdECantOpen);
                }

                osStoredImage = bmp;
            },
            osContainsImage: () => osStoredImage is not null,
            osGetImage: () => osStoredImage,
            maxWriteAttempts: 5,
            retryBackoffMs: 1);

        var sampleBmp = SampleFixtures.CreatePracticeTicket().Bitmap;
        Assert.True(transientClipboard.TrySetText("会议9:30开始。"));
        Assert.Equal(3, textAttempts);
        Assert.Equal("会议9:30开始。", osStoredText);

        Assert.True(transientClipboard.TrySetImage(sampleBmp));
        Assert.Equal(3, imageAttempts);
        Assert.NotNull(osStoredImage);
        osStoredImage = null;
        Assert.False(transientClipboard.ContainsImage());
        Assert.Null(transientClipboard.GetImage());

        var persistentTextCalls = 0;
        var persistentImageCalls = 0;
        var lockedClipboard = new SystemAppClipboard(
            osSetText: _ =>
            {
                persistentTextCalls++;
                throw new System.Runtime.InteropServices.COMException("CLIPBRD_E_CANT_OPEN", clipbrdECantOpen);
            },
            osSetImage: _ =>
            {
                persistentImageCalls++;
                throw new System.Runtime.InteropServices.COMException("CLIPBRD_E_CANT_OPEN", clipbrdECantOpen);
            },
            osContainsImage: () => throw new System.Runtime.InteropServices.COMException("CLIPBRD_E_CANT_OPEN", clipbrdECantOpen),
            osGetImage: () => throw new System.Runtime.InteropServices.COMException("CLIPBRD_E_CANT_OPEN", clipbrdECantOpen),
            maxWriteAttempts: 5,
            retryBackoffMs: 1);

        Assert.False(lockedClipboard.TrySetText("Never crash on locked clipboard"));
        Assert.Equal(5, persistentTextCalls);
        Assert.Equal("Never crash on locked clipboard", lockedClipboard.LastCopiedText);

        Assert.False(lockedClipboard.TrySetImage(sampleBmp));
        Assert.Equal(5, persistentImageCalls);
        Assert.True(lockedClipboard.ContainsImage());
        var fallbackImg = lockedClipboard.GetImage();
        Assert.NotNull(fallbackImg);
        Assert.True(fallbackImg!.IsFrozen);
        Assert.Equal(sampleBmp.PixelWidth, fallbackImg.PixelWidth);

        var imgFlags = CliOptions.Parse(["--software-render", "--open-image", @"C:\Temp\bilingual-probe.png"]);
        Assert.Equal(@"C:\Temp\bilingual-probe.png", imgFlags.OpenImagePath);
        Assert.True(imgFlags.HasExplicitLaunchWindow);
        Assert.False(imgFlags.UseStubs);
        Assert.False(imgFlags.IsPreviewMode);

        var ipcPrefix = @"Local\Glossa.TestIpc." + Guid.NewGuid().ToString("N");
        var prevPrefix = @"Local\Glossa.TestIpcPrev." + Guid.NewGuid().ToString("N");
        SingleInstanceLaunchCommand? receivedCmd = null;
        var cmdWait = new ManualResetEventSlim(false);

        using var primary = SingleInstanceCoordinator.Acquire(
            new CliOptions { IsAutostart = true },
            productionPrefix: ipcPrefix,
            previewPrefix: prevPrefix,
            onRemoteCommand: cmd =>
            {
                receivedCmd = cmd;
                cmdWait.Set();
            });
        Assert.True(primary.IsPrimaryInstance);

        using var secondary = SingleInstanceCoordinator.Acquire(
            imgFlags,
            productionPrefix: ipcPrefix,
            previewPrefix: prevPrefix);
        Assert.False(secondary.IsPrimaryInstance);
        Assert.True(cmdWait.Wait(TimeSpan.FromSeconds(2)));
        Assert.NotNull(receivedCmd);
        Assert.Equal(@"C:\Temp\bilingual-probe.png", receivedCmd!.OpenImagePath);
    }

    [Fact]
    public void VelopackReleaseFeed_PassesDetachedEd25519AndSha256Verification_WhenBuilt()
    {
        var releasesDir = LocateBuiltReleasesDirectory();
        if (releasesDir is null)
        {
            // WHY: Clean CI runners test the solution before producing installation bundles.
            return;
        }

        var feedPath = Path.Combine(releasesDir, "releases.win.json");
        var nupkgFile = Directory.GetFiles(releasesDir, "Glossa*-full.nupkg").OrderByDescending(f => f).FirstOrDefault();
        if (nupkgFile is null)
        {
            return;
        }

        var feedBytes = File.ReadAllBytes(feedPath);
        var archiveBytes = File.ReadAllBytes(nupkgFile);
        var expectedName = Path.GetFileName(nupkgFile);

        var seed = SHA256.HashData("glossa-v0.1.0-detached-sig-self-test"u8);
        var pubKey = UpdateSignatureVerifier.Ed25519.GetPublicKey(seed);
        var pubKeyBase64 = Convert.ToBase64String(pubKey);
        var detachedSig = UpdateSignatureVerifier.Ed25519.Sign(seed, feedBytes);

        var tempSigDir = Path.Combine(Path.GetTempPath(), $"glossa-sig-verify-{Guid.NewGuid():N}");
        Directory.CreateDirectory(tempSigDir);
        try
        {
            var sigPath = Path.Combine(tempSigDir, "releases.win.json.sig");
            File.WriteAllText(sigPath, Convert.ToBase64String(detachedSig) + "\n", new UTF8Encoding(false));
            var sigTextFromDisk = File.ReadAllText(sigPath, Encoding.UTF8).Trim();
            Assert.True(UpdateSignatureVerifier.VerifyDetachedBytes(feedBytes, sigTextFromDisk, pubKeyBase64));

            var hexSigText = Convert.ToHexString(detachedSig);
            Assert.True(UpdateSignatureVerifier.VerifyDetachedBytes(feedBytes, hexSigText, Convert.ToHexString(pubKey)));
        }
        finally
        {
            if (Directory.Exists(tempSigDir))
            {
                Directory.Delete(tempSigDir, recursive: true);
            }
        }

        var verified = UpdateSignatureVerifier.VerifyFeedAndArchive(
            feedBytes,
            detachedSig,
            archiveBytes,
            expectedName,
            pubKey);
        Assert.True(verified.IsValid, verified.Reason);
        Assert.NotNull(verified.Manifest);
        Assert.Equal(archiveBytes.Length, verified.Manifest!.SizeBytes);

        var forgedSig = (byte[])detachedSig.Clone();
        forgedSig[0] ^= 0x01;
        var rejected = UpdateSignatureVerifier.VerifyFeedAndArchive(
            feedBytes,
            forgedSig,
            archiveBytes,
            expectedName,
            pubKey);
        Assert.False(rejected.IsValid);
    }

    [Fact]
    public async Task SettingsViewModel_DelegatesChatGptAuthToAccountServiceWithoutWritingPlaceholder()
    {
        var secrets = new InMemorySecretStore();
        var account = new FakeChatGptAccount();
        var vm = new SettingsViewModel(
            new InMemorySettingsPersistence(),
            secrets,
            new StubStartupRegistration(),
            new AppUpdaterService(isStubMode: true),
            chatGptAccount: account);
        var accountChanges = 0;
        vm.ChatGptAccountChanged += () => accountChanges++;
        try
        {
            vm.SelectedEngineForConfig = EngineKind.ChatGpt;
            Assert.False(vm.ChatGptSignedIn);

            await vm.ToggleChatGptSignInAsync();
            Assert.Equal(1, account.SignInCalls);
            Assert.Equal(1, accountChanges);
            Assert.True(vm.ChatGptSignedIn);
            Assert.Null(secrets.GetSecret(SecretKeys.ChatGptOAuth));

            account.ThrowOnSignOut = new EngineException(EngineErrorKind.Network, "Signed out locally.");
            await vm.ToggleChatGptSignInAsync();
            Assert.Equal(1, account.SignOutCalls);
            Assert.Equal(2, accountChanges);
            Assert.False(vm.ChatGptSignedIn);
            Assert.True(vm.HasSecretError);
            Assert.Equal("Signed out locally.", vm.SecretStatusFeedback);

            vm.SelectedEngineForConfig = EngineKind.Gemini;
            Assert.False(vm.HasSecretFeedback);
            await vm.ToggleChatGptSignInAsync();
            Assert.False(vm.HasSecretFeedback);
        }
        finally
        {
            vm.Detach();
        }

        var errorAccount = new FakeChatGptAccount { ThrowOnIsSignedIn = true };
        var settingsForChatGpt = new Settings();
        settingsForChatGpt.Engines.Preferred = EngineKind.ChatGpt;
        var errorVm = new SettingsViewModel(
            new InMemorySettingsPersistence(settingsForChatGpt),
            secrets,
            new StubStartupRegistration(),
            new AppUpdaterService(isStubMode: true),
            currentSettings: settingsForChatGpt,
            chatGptAccount: errorAccount);
        try
        {
            Assert.False(errorVm.ChatGptSignedIn);
            Assert.True(errorVm.HasSecretError);
        }
        finally
        {
            errorVm.Detach();
        }
    }

    private sealed class FakeChatGptAccount : IChatGptAccount
    {
        private bool _signedIn;
        public int SignInCalls { get; private set; }
        public int SignOutCalls { get; private set; }
        public Exception? ThrowOnSignOut { get; set; }
        public bool ThrowOnIsSignedIn { get; set; }

        public Task<bool> IsSignedInAsync(CancellationToken ct = default)
        {
            if (ThrowOnIsSignedIn)
            {
                throw new EngineException(EngineErrorKind.NotConfigured, "Cannot read encrypted secrets store.");
            }

            return Task.FromResult(_signedIn);
        }

        public Task SignInAsync(CancellationToken ct = default)
        {
            SignInCalls++;
            _signedIn = true;
            return Task.CompletedTask;
        }

        public Task SignOutAsync(CancellationToken ct = default)
        {
            SignOutCalls++;
            _signedIn = false;
            if (ThrowOnSignOut is not null)
            {
                throw ThrowOnSignOut;
            }

            return Task.CompletedTask;
        }
    }

    private sealed class ControlledBatchTestEngine(Func<TranslationRequest, CancellationToken, Task<string>> handler) : ITranslationEngine
    {
        public EngineKind Kind => EngineKind.ApiKey;
        public string DisplayName => "Controlled Test Engine";
        public bool IsConfigured => true;

        public async IAsyncEnumerable<string> TranslateAsync(
            TranslationRequest request,
            [System.Runtime.CompilerServices.EnumeratorCancellation] CancellationToken ct = default)
        {
            yield return await handler(request, ct);
        }
    }
}
