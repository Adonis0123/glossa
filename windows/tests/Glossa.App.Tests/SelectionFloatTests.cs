using Glossa.App.Interop;
using Glossa.App.Services;
using Glossa.App.ViewModels;
using Glossa.Capture;
using Glossa.Core;
using Glossa.Engines;
using Xunit;

namespace Glossa.App.Tests;

public sealed class SelectionFloatTests
{
    [Fact]
    public void SelectionGestureDetector_DetectsDragAndDoubleClick_IgnoresSingleClick()
    {
        var detector = new SelectionGestureDetector(doubleClickWindowMs: 400);

        // Plain single click does not trigger.
        detector.OnLeftDown(100, 100, 1000);
        Assert.False(detector.OnLeftUp(102, 101, 1060));

        // Second click within double-click window and <= 6 px triggers.
        detector.OnLeftDown(103, 101, 1200);
        Assert.True(detector.OnLeftUp(103, 101, 1250));

        // Slow second click outside double-click window does not trigger.
        detector.OnLeftDown(200, 200, 3000);
        Assert.False(detector.OnLeftUp(200, 200, 3040));
        detector.OnLeftDown(200, 200, 3600);
        Assert.False(detector.OnLeftUp(200, 200, 3650));

        // Drag >= 10 px triggers.
        detector.OnLeftDown(300, 300, 5000);
        Assert.True(detector.OnLeftUp(340, 305, 5250));
    }

    [Fact]
    public async Task SelectionFloatPolicy_NormalizesText_AndRetriesOnceOnChromiumWarmup()
    {
        Assert.Null(SelectionFloatPolicy.NormalizeCandidateText("   "));
        Assert.Null(SelectionFloatPolicy.NormalizeCandidateText("12345 - 67890"));
        Assert.Equal("Hello world", SelectionFloatPolicy.NormalizeCandidateText("  Hello world  "));
        Assert.Equal("你好世界", SelectionFloatPolicy.NormalizeCandidateText("你好世界"));

        var calls = 0;
        var backend = new SequenceUiaBackend(() =>
        {
            calls++;
            return calls == 1
                ? new UiaSelectionResult(UiaSelectionStatus.EmptySelectionNeedsFallback)
                : new UiaSelectionResult(UiaSelectionStatus.SelectedTextFound, "We don't hate you guys");
        });

        var result = await SelectionFloatPolicy.ProbeUiaSelectionAsync(
            backend,
            new PhysicalPoint(400, 300),
            isChromiumHost: true,
            delayAsync: (_, _) => Task.CompletedTask);
        Assert.Equal("We don't hate you guys", result);
        Assert.Equal(2, calls);

        // Password fields never show float pill and never retry.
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
