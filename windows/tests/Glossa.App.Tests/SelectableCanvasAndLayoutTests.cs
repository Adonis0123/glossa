using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Glossa.App.Imaging;
using Glossa.App.ViewModels;
using Glossa.App.Views;
using Glossa.Core;
using Xunit;

namespace Glossa.App.Tests;

public sealed class SelectableCanvasAndLayoutTests
{
    [Fact]
    public void TranslatedImageRenderer_SamplesDarkButtonInteriorGradientBanner_AndAvoidsAvatarOverlap()
    {
        StaTestRunner.Run(() =>
        {
            const int width = 640;
            const int height = 360;
            var visual = new DrawingVisual();
            using (var dc = visual.RenderOpen())
            {
                dc.DrawRectangle(Brushes.White, null, new Rect(0, 0, width, height));

                var gradient = new LinearGradientBrush(Color.FromRgb(25, 60, 140), Color.FromRgb(15, 125, 110), 0);
                dc.DrawRoundedRectangle(gradient, null, new Rect(20, 16, 600, 72), 10, 10);

                dc.DrawRoundedRectangle(new SolidColorBrush(Color.FromRgb(15, 20, 25)), null, new Rect(24, 120, 110, 34), 17, 17);

                dc.DrawEllipse(new SolidColorBrush(Color.FromRgb(45, 95, 155)), null, new Point(260, 210), 20, 20);
            }

            var rtb = new RenderTargetBitmap(width, height, 96, 96, PixelFormats.Pbgra32);
            rtb.Render(visual);
            rtb.Freeze();

            var hero = new OcrParagraph("hero", "Fast Native Translator Banner", 40, 34, 420, 28, [], BlockKind: LayoutBlockKind.Heading);
            var followBtn = new OcrParagraph("btn", "Follow", 48, 128, 62, 18, [], BlockKind: LayoutBlockKind.Button);
            var leftOfAvatar = new OcrParagraph("left", "Short label", 120, 198, 96, 18, [], BlockKind: LayoutBlockKind.UiLabel);

            var blocks = new List<ParagraphTranslationBlock>
            {
                new(hero, hero.Text, "原生高速桌面翻译横幅"),
                new(followBtn, followBtn.Text, "关注"),
                new(leftOfAvatar, leftOfAvatar.Text, "这是一段会被右侧头像挡住的较长标签文本"),
            };

            var computed = TranslatedImageRenderer.ComputeLayout(rtb, blocks);
            Assert.Equal(3, computed.SampledStyles.Count);

            Assert.NotNull(computed.SampledStyles[0].BackgroundEnd);
            Assert.True(computed.SampledStyles[0].Background.DistanceL1(computed.SampledStyles[0].BackgroundEnd!.Value) > 18);

            Assert.True(computed.SampledStyles[1].Background.Luminance < 0.08);
            Assert.True(computed.SampledStyles[1].Foreground.Luminance > 0.7);

            var avatarRect = new Rect(240, 190, 40, 40);
            var placedLeft = computed.PlacedTexts.Single(p => p.BlockIndex == 2);
            var avatarHit = Rect.Intersect(placedLeft.Placement.Rect, avatarRect);
            Assert.True(avatarHit.IsEmpty || avatarHit.Width <= 1.0);
        });
    }

    [Fact]
    public void SelectableImageCanvas_SelectsWrappedTranslatedTextAndSelectAllAcrossBlocks()
    {
        StaTestRunner.Run(() =>
        {
            var bmp = BitmapSource.Create(480, 240, 96, 96, PixelFormats.Bgra32, null, new byte[480 * 240 * 4], 480 * 4);
            bmp.Freeze();

            var p0 = new OcrParagraph("p0", "First wrapped paragraph", 20, 20, 160, 64, []);
            var p1 = new OcrParagraph("p1", "Second short line", 20, 120, 160, 24, []);
            var rows = new List<EditableParagraphRow>
            {
                new(0, p0, p0.Text, "这是会自动折行到第二行的中文译文内容用于测试选字"),
                new(1, p1, p1.Text, "第二段独立译文"),
            };

            var blocks = rows.Select(r => new ParagraphTranslationBlock(r.Paragraph, r.SourceText, r.TranslatedText)).ToList();
            var computed = TranslatedImageRenderer.ComputeLayout(bmp, blocks);

            var canvas = new SelectableImageCanvas { PaneSide = ImageCanvasPaneSide.Translated };
            canvas.SetContent(bmp, rows, computed.PlacedTexts, showOriginalOverlay: false);
            canvas.Measure(new Size(480, 240));
            canvas.Arrange(new Rect(0, 0, 480, 240));

            canvas.SelectAll();
            Assert.True(canvas.HasSelection);
            Assert.Contains("这是会自动折行到第二行的中文译文内容用于测试选字", canvas.SelectedText, StringComparison.Ordinal);
            Assert.Contains("第二段独立译文", canvas.SelectedText, StringComparison.Ordinal);
            Assert.Contains(Environment.NewLine + Environment.NewLine, canvas.SelectedText, StringComparison.Ordinal);

            var anchorRect = canvas.GetSelectionAnchorRectDip();
            Assert.False(anchorRect.IsEmpty);
            Assert.True(anchorRect.Height > 40);

            var p0Placement = computed.PlacedTexts.Single(p => p.BlockIndex == 0).Placement.Rect;
            var idxTopLeft = canvas.GetCharacterIndexAtPoint(new Point(p0Placement.Left + 2, p0Placement.Top + 6));
            var idxSecondLine = canvas.GetCharacterIndexAtPoint(new Point(p0Placement.Left + 48, p0Placement.Top + 30));
            Assert.True(idxSecondLine > idxTopLeft);

            canvas.ClearSelection();
            Assert.False(canvas.HasSelection);
            Assert.Equal(string.Empty, canvas.SelectedText);
        });
    }

    [Fact]
    public void SelectableImageCanvas_PreservesSelectionWhenEarlierBlockArrivesOutOfOrder()
    {
        StaTestRunner.Run(() =>
        {
            var bmp = BitmapSource.Create(400, 200, 96, 96, PixelFormats.Bgra32, null, new byte[400 * 200 * 4], 400 * 4);
            bmp.Freeze();

            var p0 = new OcrParagraph("p0", "First", 20, 20, 120, 24, []);
            var p1 = new OcrParagraph("p1", "Second", 20, 80, 120, 24, []);
            var rows = new List<EditableParagraphRow>
            {
                new(0, p0, p0.Text, string.Empty) { IsPending = true },
                new(1, p1, p1.Text, "乙") { IsPending = false },
            };

            var canvas = new SelectableImageCanvas { PaneSide = ImageCanvasPaneSide.Translated };
            var layout1 = TranslatedImageRenderer.ComputeLayout(
                bmp,
                rows.Select(r => new ParagraphTranslationBlock(r.Paragraph, r.SourceText, r.TranslatedText, r.IsPending)).ToList());
            canvas.SetContent(bmp, rows, layout1.PlacedTexts, showOriginalOverlay: false);
            canvas.SelectAll();
            Assert.Equal("乙", canvas.SelectedText);

            rows[0].TranslatedText = "甲";
            rows[0].IsPending = false;
            var layout2 = TranslatedImageRenderer.ComputeLayout(
                bmp,
                rows.Select(r => new ParagraphTranslationBlock(r.Paragraph, r.SourceText, r.TranslatedText, r.IsPending)).ToList());
            canvas.SetContent(bmp, rows, layout2.PlacedTexts, showOriginalOverlay: false);

            Assert.True(canvas.HasSelection);
            Assert.Equal("乙", canvas.SelectedText);
        });
    }

    [Fact]
    public void ImageWorkspace_VisionFallbackProtectsManualEdits_F7KeepsCompletedRows_AndMixedLanguageTargetsCorrectly()
    {
        StaTestRunner.RunAsync(async () =>
        {
            var sample = SampleFixtures.CreateWorkspaceSample();
            var mixedLang = new ImageLanguage([
                "Open Tag",
                "The meeting starts with your project",
                "欢迎使用截图翻译",
                "测试功能",
            ]);
            var req = ImageWorkspaceViewModel.BuildParagraphTranslationRequest("Open Tag", mixedLang);
            Assert.Equal("en", req.SourceLanguage);
            Assert.Equal("zh-Hans", req.TargetLanguage);

            var paragraphs = new List<OcrParagraph>
            {
                new("p0", "First line", 20, 20, 160, 24, []),
                new("p1", "Second line", 20, 60, 160, 24, []),
            };
            var textFallbackInputs = new List<string>();
            var vm = new ImageWorkspaceViewModel(
                sample.Bitmap,
                paragraphs,
                ImageCaptureMode.ImageTranslate,
                pretranslated: null,
                deferInitialTranslation: true)
            {
                ActiveEngine = EngineKind.Gemini,
                DefaultEngine = EngineKind.Gemini,
                ConfiguredEngines = new HashSet<EngineKind> { EngineKind.Gemini },
                UseVisionAssist = true,
                TranslateBatchWithModelAsync = (requests, _, _, _, ct) =>
                {
                    foreach (var r in requests) textFallbackInputs.Add(r.Text);
                    return StreamSingleRowAsync(requests, ct);
                },
            };

            vm.StreamImageVisionAsync = (_, _, _, _, ct) => StreamOneThenFailAsync(vm, ct);

            await vm.TranslatePendingParagraphsAsync();
            Assert.Equal(["Second line"], textFallbackInputs);
            Assert.Equal("用户手动修改", vm.Paragraphs[0].TranslatedText);
            Assert.True(vm.Paragraphs[0].IsTranslationEdited);
            Assert.Equal("TXT:Second line", vm.Paragraphs[1].TranslatedText);

            vm.BeginReadingCapture(sample.Bitmap, ImageCaptureMode.ImageTranslate);
            Assert.True(vm.ReadingImage);
            vm.FailReadingCapture("OCR failed");
            Assert.False(vm.ReadingImage);
            Assert.True(vm.CanOpenImage);
            Assert.True(vm.CanPaste);
        });
    }

    private static async IAsyncEnumerable<ImageParagraphTranslation> StreamOneThenFailAsync(
        ImageWorkspaceViewModel vm,
        [System.Runtime.CompilerServices.EnumeratorCancellation] CancellationToken ct)
    {
        await Task.Yield();
        yield return new ImageParagraphTranslation(0, null, "视觉初稿");
        vm.UpdateTranslatedParagraphLocally(0, "用户手动修改");
        await Task.Yield();
        throw new EngineException(EngineErrorKind.InvalidResponse, "Truncated vision stream");
    }

    private static async IAsyncEnumerable<ParagraphAnswer> StreamSingleRowAsync(
        IReadOnlyList<TranslationRequest> requests,
        [System.Runtime.CompilerServices.EnumeratorCancellation] CancellationToken ct)
    {
        for (var i = 0; i < requests.Count; i++)
        {
            ct.ThrowIfCancellationRequested();
            await Task.Yield();
            yield return new ParagraphAnswer(i, $"TXT:{requests[i].Text}");
        }
    }
}
