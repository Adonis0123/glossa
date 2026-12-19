using Glossa.App.Interop;
using Glossa.App.Services;
using Glossa.App.ViewModels;
using Glossa.App.Views;
using Glossa.Capture;
using Glossa.Core;
using Glossa.Engines;
using Xunit;

namespace Glossa.App.Tests;

public sealed class SelectionFloatTests
{
    [Fact]
    public void RightClickDetector_AcceptsCleanRightClick_RejectsDragAndLongHold()
    {
        var detector = new RightClickDetector();

        var down = detector.OnRightDown(500, 300, 1000);
        Assert.True(detector.TryCompleteRightClick(504, 302, 1120, out var click));
        Assert.Equal(down.GestureId, click.GestureId);
        Assert.Equal(new PhysicalPoint(504, 302), click.Point);

        detector.OnRightDown(500, 300, 2000);
        Assert.False(detector.TryCompleteRightClick(540, 300, 2100, out _));

        detector.OnRightDown(500, 300, 3000);
        Assert.False(detector.TryCompleteRightClick(500, 300, 5500, out _));

        Assert.False(detector.TryCompleteRightClick(500, 300, 5600, out _));
    }

    [Fact]
    public async Task SelectionFloatPolicy_ValidatesRightClickSelection_FormatsPreview_AndFindsContextMenuPopup()
    {
        Assert.Null(SelectionFloatPolicy.NormalizeCandidateText("   "));
        Assert.Null(SelectionFloatPolicy.NormalizeCandidateText("12345 - 67890"));
        Assert.Equal("Hello world", SelectionFloatPolicy.NormalizeCandidateText("  Hello world  "));
        Assert.Equal("你好世界", SelectionFloatPolicy.NormalizeCandidateText("你好世界"));
        Assert.Equal("We don't hate you…", SelectionFloatPolicy.FormatActionPreview("We don't\n  hate   you guys at all", maxRunes: 17));
        Assert.Equal("短句", SelectionFloatPolicy.FormatActionPreview("短句", maxRunes: 18));

        var calls = 0;
        var backend = new SequenceUiaBackend(() =>
        {
            calls++;
            return calls switch
            {
                1 => new UiaSelectionResult(UiaSelectionStatus.EmptySelectionNeedsFallback),
                2 => new UiaSelectionResult(UiaSelectionStatus.EmptySelectionInWebDocument),
                _ => new UiaSelectionResult(
                    UiaSelectionStatus.SelectedTextFound,
                    "We don't hate you guys",
                    [new PixelRect(350, 280, 200, 30)])
            };
        });

        var result = await SelectionFloatPolicy.ProbeUiaSelectionAsync(
            backend,
            new PhysicalPoint(430, 295),
            isChromiumHost: true,
            dpiScale: 1.0,
            delayAsync: (_, _) => Task.CompletedTask);
        Assert.Equal("We don't hate you guys", result);
        Assert.Equal(3, calls);

        var staleBackend = new SequenceUiaBackend(() =>
            new UiaSelectionResult(UiaSelectionStatus.SelectedTextFound, "Stale selection", [new PixelRect(200, 200, 300, 30)]));
        Assert.Null(await SelectionFloatPolicy.ProbeUiaSelectionAsync(
            staleBackend,
            new PhysicalPoint(1200, 900),
            isChromiumHost: true,
            dpiScale: 1.0,
            delayAsync: (_, _) => Task.CompletedTask));

        var chromeRect = new PixelRect(0, 0, 1920, 1080);
        var validHit = new SelectionPointHit(100, 2000, SelectionFloatPolicy.HtClient, chromeRect, "ControlType.Text");
        var coldWinHit = new SelectionPointHit(100, 2000, SelectionFloatPolicy.HtClient, chromeRect, "ControlType.Window");
        var ownHit = new SelectionPointHit(101, 9999, SelectionFloatPolicy.HtClient, chromeRect, "ControlType.Document");
        var captionHit = new SelectionPointHit(100, 2000, 2, chromeRect, "ControlType.Pane");
        var nowhereHit = new SelectionPointHit(100, 2000, 0, chromeRect, "ControlType.Pane");
        var scrollbarHit = new SelectionPointHit(100, 2000, SelectionFloatPolicy.HtClient, chromeRect, "ControlType.ScrollBar");

        Assert.True(SelectionFloatPolicy.ShouldAllowRightClick(9999, validHit));
        Assert.True(SelectionFloatPolicy.ShouldAllowRightClick(9999, coldWinHit));
        Assert.False(SelectionFloatPolicy.ShouldAllowRightClick(9999, ownHit));
        Assert.False(SelectionFloatPolicy.ShouldAllowRightClick(9999, captionHit));
        Assert.False(SelectionFloatPolicy.ShouldAllowRightClick(9999, nowhereHit));
        Assert.False(SelectionFloatPolicy.ShouldAllowRightClick(9999, scrollbarHit));

        var negLParam = SelectionFloatPolicy.MakeScreenPointLParam(new PhysicalPoint(-200, -100));
        Assert.Equal(0xFF9CFF38L, (long)negLParam);

        var candidates = new List<ContextMenuWindowCandidate>
        {
            new(11, 2000, "Chrome_WidgetWin_1", new PixelRect(0, 0, 1920, 1080), false),
            new(12, 2000, "Chrome_WidgetWin_2", new PixelRect(430, 295, 360, 480), true),
            new(13, 2000, "Chrome_WidgetWin_2", new PixelRect(1400, 900, 220, 140), true),
        };
        var matched = SelectionFloatPolicy.SelectBestContextMenuPopup(
            new PhysicalPoint(430, 295), candidates, chromeRect, dpiScale: 1.0);
        Assert.NotNull(matched);
        Assert.Equal((nint)12, matched!.Value.Hwnd);

        var pwCalls = 0;
        var pwBackend = new SequenceUiaBackend(() =>
        {
            pwCalls++;
            return new UiaSelectionResult(UiaSelectionStatus.PasswordProtected);
        });
        var pwResult = await SelectionFloatPolicy.ProbeRightClickSelectionAsync(
            pwBackend,
            new PhysicalPoint(400, 300),
            isChromiumHost: true,
            delayAsync: (_, _) => Task.CompletedTask);
        Assert.Null(pwResult.Text);
        Assert.False(pwResult.ShouldTryWindowDocumentFallback);
        Assert.Equal(1, pwCalls);

        var nativeEmpty = new SequenceUiaBackend(() => new UiaSelectionResult(UiaSelectionStatus.EmptySelectionInNativeControl));
        var nativeRes = await SelectionFloatPolicy.ProbeRightClickSelectionAsync(
            nativeEmpty,
            new PhysicalPoint(400, 300),
            isChromiumHost: true,
            delayAsync: (_, _) => Task.CompletedTask);
        Assert.Null(nativeRes.Text);
        Assert.False(nativeRes.ShouldTryWindowDocumentFallback);

        var coldUnavailable = new SequenceUiaBackend(() => new UiaSelectionResult(UiaSelectionStatus.Unavailable));
        var coldRes = await SelectionFloatPolicy.ProbeRightClickSelectionAsync(
            coldUnavailable,
            new PhysicalPoint(400, 300),
            isChromiumHost: true,
            delayAsync: (_, _) => Task.CompletedTask);
        Assert.Null(coldRes.Text);
        Assert.True(coldRes.ShouldTryWindowDocumentFallback);
    }

    [Fact]
    public void SelectionFloatWindow_DocksFlushAboveBelowOrBesideContextMenu()
    {
        var workArea4k = new PixelRect(0, 0, 3840, 2064);
        var chromeMenu = new PixelRect(1200, 600, 720, 960);

        var (_, _, visAbove) = SelectionFloatWindow.ComputeDockedPhysicalPlacement(
            new PhysicalPoint(1200, 600), chromeMenu, workArea4k, dpiScale: 2.0, windowWidthDip: 220, windowHeightDip: 50);
        Assert.Equal(1200, visAbove.X);
        Assert.True(visAbove.Bottom < chromeMenu.Y);

        var topMenu = new PixelRect(1200, 16, 720, 900);
        var (_, _, visBelow) = SelectionFloatWindow.ComputeDockedPhysicalPlacement(
            new PhysicalPoint(1200, 16), topMenu, workArea4k, dpiScale: 2.0, windowWidthDip: 220, windowHeightDip: 50);
        Assert.Equal(1200, visBelow.X);
        Assert.True(visBelow.Y > topMenu.Bottom);

        var tallMenu = new PixelRect(1200, 12, 720, 2040);
        var (_, _, visBeside) = SelectionFloatWindow.ComputeDockedPhysicalPlacement(
            new PhysicalPoint(1200, 400), tallMenu, workArea4k, dpiScale: 2.0, windowWidthDip: 220, windowHeightDip: 50);
        Assert.True(visBeside.X > tallMenu.Right);

        var (_, _, visFallback) = SelectionFloatWindow.ComputeDockedPhysicalPlacement(
            new PhysicalPoint(1200, 600), menuBounds: null, workArea4k, dpiScale: 2.0, windowWidthDip: 220, windowHeightDip: 50);
        Assert.True(visFallback.Bottom < 600);
    }

    [Fact]
    public void Settings_ShowRightClickTranslate_DefaultsFalse_AndPersistsViaSettingsViewModel()
    {
        var defaults = Settings.FromJson("{}");
        Assert.False(defaults.ShowRightClickTranslate);

        var persistence = new InMemorySettingsPersistence(defaults);
        var vm = new SettingsViewModel(
            persistence,
            new InMemorySecretStore(),
            new StubStartupRegistration(),
            new AppUpdaterService(isStubMode: true));

        Assert.False(vm.ShowRightClickTranslate);
        vm.ShowRightClickTranslate = true;
        Assert.True(persistence.Load().ShowRightClickTranslate);
    }

    private sealed class SequenceUiaBackend(Func<UiaSelectionResult> next) : IUiaSelectionBackend
    {
        public UiaSelectionResult QueryActiveSelection() => next();
        public UiaSelectionResult QueryActiveSelection(PhysicalPoint? cursorPhysical) => next();
    }
}
