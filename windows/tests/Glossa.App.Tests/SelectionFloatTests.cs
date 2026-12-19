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
    public void SelectionGestureDetector_DetectsDragDoubleClickAndTripleClick_IgnoresSingleClick()
    {
        var detector = new SelectionGestureDetector(doubleClickWindowMs: 400);

        detector.OnLeftDown(100, 100, 1000);
        Assert.False(detector.TryCompleteGesture(102, 101, 1060, out _));

        detector.OnLeftDown(103, 101, 1200);
        Assert.True(detector.TryCompleteGesture(103, 101, 1250, out var dbl));
        Assert.True(dbl.IsMultiClick);

        detector.OnLeftDown(104, 101, 1400);
        Assert.True(detector.TryCompleteGesture(104, 101, 1450, out var triple));
        Assert.True(triple.IsMultiClick);

        detector.OnLeftDown(200, 200, 3000);
        Assert.False(detector.OnLeftUp(200, 200, 3040));
        detector.OnLeftDown(200, 200, 3600);
        Assert.False(detector.OnLeftUp(200, 200, 3650));

        detector.OnLeftDown(300, 300, 5000);
        Assert.True(detector.TryCompleteGesture(340, 305, 5250, out var drag));
        Assert.False(drag.IsMultiClick);
        Assert.Equal(new PhysicalPoint(300, 300), drag.DownPoint);
        Assert.Equal(new PhysicalPoint(340, 305), drag.ReleasePoint);
    }

    [Fact]
    public async Task SelectionFloatPolicy_RetriesColdChromium_FiltersChromeDrags_AndValidatesSelectionBounds()
    {
        Assert.Null(SelectionFloatPolicy.NormalizeCandidateText("   "));
        Assert.Null(SelectionFloatPolicy.NormalizeCandidateText("12345 - 67890"));
        Assert.Equal("Hello world", SelectionFloatPolicy.NormalizeCandidateText("  Hello world  "));
        Assert.Equal("你好世界", SelectionFloatPolicy.NormalizeCandidateText("你好世界"));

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

        var nearGesture = new SelectionGesture(new PhysicalPoint(360, 295), new PhysicalPoint(520, 295), IsMultiClick: false);
        var result = await SelectionFloatPolicy.ProbeUiaSelectionAsync(
            backend,
            nearGesture,
            isChromiumHost: true,
            dpiScale: 1.0,
            delayAsync: (_, _) => Task.CompletedTask);
        Assert.Equal("We don't hate you guys", result);
        Assert.Equal(3, calls);

        var farGesture = new SelectionGesture(new PhysicalPoint(1500, 1200), new PhysicalPoint(1510, 1400), IsMultiClick: false);
        var staleBackend = new SequenceUiaBackend(() =>
            new UiaSelectionResult(UiaSelectionStatus.SelectedTextFound, "Stale selection", [new PixelRect(200, 200, 300, 30)]));
        Assert.Null(await SelectionFloatPolicy.ProbeUiaSelectionAsync(
            staleBackend,
            farGesture,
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

        Assert.True(SelectionFloatPolicy.ShouldAllowGesture(nearGesture, 9999, validHit, validHit, 1.0));
        Assert.True(SelectionFloatPolicy.ShouldAllowGesture(nearGesture, 9999, coldWinHit, coldWinHit, 1.0));
        Assert.False(SelectionFloatPolicy.ShouldAllowGesture(nearGesture, 9999, ownHit, ownHit, 1.0));
        Assert.False(SelectionFloatPolicy.ShouldAllowGesture(nearGesture, 9999, captionHit, captionHit, 1.0));
        Assert.False(SelectionFloatPolicy.ShouldAllowGesture(nearGesture, 9999, nowhereHit, nowhereHit, 1.0));
        Assert.False(SelectionFloatPolicy.ShouldAllowGesture(nearGesture, 9999, validHit, scrollbarHit, 1.0));

        var negLParam = SelectionFloatPolicy.MakeScreenPointLParam(new PhysicalPoint(-200, -100));
        Assert.Equal(0xFF9CFF38L, (long)negLParam);

        var rightEdgeDrag = new SelectionGesture(new PhysicalPoint(1910, 200), new PhysicalPoint(1912, 500), IsMultiClick: false);
        Assert.False(SelectionFloatPolicy.ShouldAllowGesture(rightEdgeDrag, 9999, validHit, validHit, 1.0));

        var pwCalls = 0;
        var pwBackend = new SequenceUiaBackend(() =>
        {
            pwCalls++;
            return new UiaSelectionResult(UiaSelectionStatus.PasswordProtected);
        });
        var pwResult = await SelectionFloatPolicy.ProbeUiaSelectionAsync(
            pwBackend,
            new PhysicalPoint(400, 300),
            isChromiumHost: true,
            delayAsync: (_, _) => Task.CompletedTask);
        Assert.Null(pwResult);
        Assert.Equal(1, pwCalls);
    }

    [Fact]
    public void SelectionFloatWindow_ComputesMixedDpiPhysicalOrigin()
    {
        var workArea4k = new PixelRect(0, 0, 3840, 2064);
        var (x, y) = SelectionFloatWindow.ComputeClampedPhysicalOrigin(
            new PhysicalPoint(1200, 900),
            workArea4k,
            dpiScale: 2.0,
            windowWidthDip: 96,
            windowHeightDip: 46);
        Assert.Equal(1200, x);
        Assert.Equal(912, y);

        var (_, flippedY) = SelectionFloatWindow.ComputeClampedPhysicalOrigin(
            new PhysicalPoint(1200, 2050),
            workArea4k,
            dpiScale: 2.0,
            windowWidthDip: 96,
            windowHeightDip: 46);
        Assert.True(flippedY < 2000);

        var secondaryMonitor = new PixelRect(3840, 0, 1920, 1040);
        var (secX, _) = SelectionFloatWindow.ComputeClampedPhysicalOrigin(
            new PhysicalPoint(5750, 400),
            secondaryMonitor,
            dpiScale: 1.0,
            windowWidthDip: 96,
            windowHeightDip: 46);
        Assert.True(secX >= 3840 && secX < 5750);
    }

    [Fact]
    public void Settings_ShowSelectionFloat_DefaultsTrue_AndPersistsViaSettingsViewModel()
    {
        var defaults = Settings.FromJson("{}");
        Assert.True(defaults.ShowSelectionFloat);

        var persistence = new InMemorySettingsPersistence(defaults);
        var vm = new SettingsViewModel(
            persistence,
            new InMemorySecretStore(),
            new StubStartupRegistration(),
            new AppUpdaterService(isStubMode: true));

        Assert.True(vm.ShowSelectionFloat);
        vm.ShowSelectionFloat = false;
        Assert.False(persistence.Load().ShowSelectionFloat);
    }

    private sealed class SequenceUiaBackend(Func<UiaSelectionResult> next) : IUiaSelectionBackend
    {
        public UiaSelectionResult QueryActiveSelection() => next();
        public UiaSelectionResult QueryActiveSelection(PhysicalPoint? cursorPhysical) => next();
    }
}
