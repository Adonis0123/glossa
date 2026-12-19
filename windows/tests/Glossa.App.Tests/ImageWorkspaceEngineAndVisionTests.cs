using System.Runtime.CompilerServices;
using Glossa.App.Imaging;
using Glossa.App.ViewModels;
using Glossa.Core;
using Xunit;

namespace Glossa.App.Tests;

public sealed class ImageWorkspaceEngineAndVisionTests
{
    [Fact]
    public async Task ImageWorkspace_SwitchesEngineAndModel_MakesDefault_AndOpensSettingsForUnconfigured()
    {
        var fixture = SampleFixtures.CreateWorkspaceSample();
        var calls = new List<(EngineKind Engine, string? Model, bool BypassCache)>();
        var openedSettings = new List<EngineKind>();
        var savedDefaults = new List<(EngineKind Engine, string Model)>();

        var vm = new ImageWorkspaceViewModel(
            fixture.Bitmap,
            fixture.Paragraphs,
            ImageCaptureMode.ImageTranslate,
            fixture.StubTranslations)
        {
            DefaultEngine = EngineKind.OnDevice,
            ActiveEngine = EngineKind.OnDevice,
            ConfiguredEngines = new HashSet<EngineKind> { EngineKind.OnDevice, EngineKind.Gemini },
            UseVisionAssist = false,
            TranslateBatchWithModelAsync = (requests, engine, model, bypassCache, ct) =>
            {
                calls.Add((engine, model, bypassCache));
                return StreamStubAsync(requests, engine, model, ct);
            }
        };

        vm.OpenEngineSettingsRequested += kind => openedSettings.Add(kind);
        vm.MakeDefaultRequested += (engine, model) => savedDefaults.Add((engine, model));

        Assert.False(vm.HasModelChoices);
        Assert.False(vm.CanMakeActiveDefault);
        Assert.False(vm.ShowVisionAssistToggle);

        // Clicking an unconfigured engine opens settings without mutating active engine or retranslating.
        await vm.SwitchEngineAsync(EngineKind.ChatGpt);
        Assert.Equal([EngineKind.ChatGpt], openedSettings);
        Assert.Equal(EngineKind.OnDevice, vm.ActiveEngine);
        Assert.Empty(calls);

        // Switching to a configured AI engine updates controls, enables vision toggle, and retranslates.
        await vm.SwitchEngineAsync(EngineKind.Gemini);
        Assert.Equal(EngineKind.Gemini, vm.ActiveEngine);
        Assert.True(vm.HasModelChoices);
        Assert.True(vm.CanMakeActiveDefault);
        Assert.True(vm.ShowVisionAssistToggle);
        Assert.Single(calls);
        Assert.Equal((EngineKind.Gemini, null, true), calls[0]);

        // Switching to a specific model sets temporary override and retranslates with that model.
        await vm.SwitchModelAsync("gemini-4-neon");
        Assert.Equal("gemini-4-neon", vm.ActiveModelOverride);
        Assert.Equal("Gemini 4 Neon", vm.ActiveModelDisplayName);
        Assert.Equal(2, calls.Count);
        Assert.Equal((EngineKind.Gemini, "gemini-4-neon", true), calls[1]);

        // Making default persists engine + model and clears temporary override.
        vm.MakeActiveEngineDefault();
        Assert.Equal([(EngineKind.Gemini, "gemini-4-neon")], savedDefaults);
        Assert.Equal(EngineKind.Gemini, vm.DefaultEngine);
        Assert.Null(vm.ActiveModelOverride);
        Assert.False(vm.CanMakeActiveDefault);
    }

    [Fact]
    public async Task ImageWorkspace_VisionAssist_CorrectsOcrWithoutManualEditFlag_AndFallsBackGracefully()
    {
        var fixture = SampleFixtures.CreateWorkspaceSample();
        var paragraphs = new List<OcrParagraph>
        {
            new("p0", "Yeah, the UL was copied.", 20, 20, 200, 28, []),
            new("p1", "Canvas design is original.", 20, 60, 200, 28, []),
        };

        var visionMode = "partial";
        var textFallbacks = new List<string>();
        var vm = new ImageWorkspaceViewModel(
            fixture.Bitmap,
            paragraphs,
            ImageCaptureMode.ImageTranslate,
            pretranslated: null,
            deferInitialTranslation: true)
        {
            DefaultEngine = EngineKind.Gemini,
            ActiveEngine = EngineKind.Gemini,
            ConfiguredEngines = new HashSet<EngineKind> { EngineKind.Gemini },
            UseVisionAssist = true,
            TranslateImageVisionAsync = (_, inputs, _, _, _) =>
            {
                if (visionMode == "unsupported")
                {
                    throw new EngineException(EngineErrorKind.Network, "HTTP 400");
                }

                if (visionMode == "unauthorized")
                {
                    throw new EngineException(EngineErrorKind.Unauthorized, "Invalid API key");
                }

                // Partial vision answer: answers row 0 with OCR fix, leaves row 1 for text fallback.
                IReadOnlyList<ImageParagraphTranslation> result =
                [
                    new(0, "Yeah, the UI was copied.", "是的，UI 是复制的。"),
                ];
                return Task.FromResult(result);
            },
            TranslateBatchWithModelAsync = (requests, engine, model, _, ct) =>
            {
                foreach (var req in requests) textFallbacks.Add(req.Text);
                return StreamStubAsync(requests, engine, model, ct);
            }
        };

        await vm.TranslatePendingParagraphsAsync();
        Assert.Equal(1, vm.VisionEngineRequestCount);
        Assert.Equal("Yeah, the UI was copied.", vm.Paragraphs[0].SourceText);
        Assert.Equal("是的，UI 是复制的。", vm.Paragraphs[0].TranslatedText);
        Assert.False(vm.Paragraphs[0].IsSourceCorrected);
        Assert.False(vm.HasManualEdits);
        // Missing paragraph 1 fell back seamlessly to text translation.
        Assert.Equal(["Canvas design is original."], textFallbacks);
        Assert.Contains("Canvas design is original.", vm.Paragraphs[1].TranslatedText, StringComparison.Ordinal);

        // Unsupported image error falls back to text-only and surfaces a non-blocking notice.
        textFallbacks.Clear();
        visionMode = "unsupported";
        await vm.RetranslateImageAsync();
        Assert.True(vm.HasVisionFallbackNotice);
        Assert.Equal(2, textFallbacks.Count);
        Assert.False(vm.HasFailedParagraphs);

        // Real auth error must NOT silently fall back to text-only.
        textFallbacks.Clear();
        visionMode = "unauthorized";
        await vm.RetranslateImageAsync();
        Assert.Empty(textFallbacks);
        Assert.True(vm.HasFailedParagraphs);
        Assert.False(vm.HasVisionFallbackNotice);

        // Turning off AI Vision skips vision entirely and uses text translation.
        textFallbacks.Clear();
        var visionBeforeToggle = vm.VisionEngineRequestCount;
        await vm.ToggleVisionAssistAsync(false);
        Assert.Equal(visionBeforeToggle, vm.VisionEngineRequestCount);
        Assert.Equal(2, textFallbacks.Count);

        // Reopening Last Screenshot keeps AI-corrected source non-manual and preserves global UseVisionAssist.
        Assert.True(vm.ReopenLastScreenshot());
        Assert.Equal("Yeah, the UI was copied.", vm.Paragraphs[0].SourceText);
        Assert.False(vm.Paragraphs[0].IsSourceCorrected);
        Assert.False(vm.HasManualEdits);
        Assert.False(vm.UseVisionAssist);

        // Switching engine while all rows are manually edited and keeping edits must not leave any row pending.
        vm.UpdateTranslatedParagraphLocally(0, "手动译文 0");
        vm.UpdateTranslatedParagraphLocally(1, "手动译文 1");
        vm.Paragraphs[0].IsPending = true;
        vm.ConfiguredEngines = new HashSet<EngineKind> { EngineKind.Gemini, EngineKind.OnDevice };
        await vm.SwitchEngineAsync(EngineKind.OnDevice, replaceEditedTranslations: false);
        Assert.False(vm.Paragraphs[0].IsPending);
        Assert.False(vm.IsTranslating);
    }

    private static async IAsyncEnumerable<ParagraphAnswer> StreamStubAsync(
        IReadOnlyList<TranslationRequest> requests,
        EngineKind engine,
        string? model,
        [EnumeratorCancellation] CancellationToken ct)
    {
        for (var i = 0; i < requests.Count; i++)
        {
            ct.ThrowIfCancellationRequested();
            await Task.Yield();
            var label = string.IsNullOrEmpty(model) ? engine.ToWireId() : $"{engine.ToWireId()}:{model}";
            yield return new ParagraphAnswer(i, $"[{label}] {requests[i].Text}");
        }
    }
}
