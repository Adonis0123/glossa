using System.Diagnostics;
using System.Globalization;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Xunit;
using Xunit.Abstractions;

namespace Glossa.Capture.Tests;

public sealed class LiveWindowsIntegrationTests(ITestOutputHelper output)
{
    private readonly ITestOutputHelper _output = output;
    [Fact]
    public void LiveWindows11_MonitorEnumeration_WgcProbe_SpeechDiscovery_AndFocusProbe_Succeed()
    {
        var capture = new ScreenCaptureService();
        var monitors = capture.EnumerateMonitors();
        Assert.NotEmpty(monitors);

        PixelRect virtualBounds = capture.GetVirtualScreenPhysicalBounds();
        Assert.False(virtualBounds.IsEmpty);
        Assert.All(monitors, m =>
        {
            Assert.False(m.PhysicalBounds.IsEmpty);
            Assert.True(m.DpiScale >= 0.5 && m.DpiScale <= 5.0);
        });

        _ = WgcFeatureProbe.IsWgcSupported;
        _ = WgcFeatureProbe.SupportsBorderlessCapture;

        FocusSnapshot snapshot = FocusStateTracker.ProbeLiveFocusSnapshot();
        _ = snapshot.IsEditableInput;

        using var speech = new SpeechSynthesizerService();
        var voices = speech.GetInstalledVoices();
        Assert.NotNull(voices);
    }

    [Fact]
    public async Task LiveWindows11_RapidOcrOnnxEngine_RecognizesBilingualEnglishAndChineseWithoutEdgeClipping()
    {
        var status = RapidOcrModelManager.CheckStatus();
        Assert.All(RapidOcrModelManager.RequiredAssets, asset =>
            Assert.StartsWith("https://", asset.DownloadUrl, StringComparison.OrdinalIgnoreCase));

        if (!status.IsInstalled)
        {
            _output.WriteLine($"RapidOCR models not installed at {status.ModelDirectory}; skipping live ONNX inference check.");
            return;
        }

        CapturedBitmap bilingual = RenderMultiLineBitmap(
            [
                "Welcome to Glossa — 欢迎使用 Glossa 9:30",
                "Booking code MAPLE42 · 会议在九点半开始",
            ],
            width: 860,
            height: 170);

        using var engine = new RapidOcrOnnxEngine();
        var coldSw = Stopwatch.StartNew();
        var coldLines = engine.Recognize(bilingual);
        coldSw.Stop();

        var warmSw = Stopwatch.StartNew();
        var warmLines = engine.Recognize(bilingual);
        warmSw.Stop();

        using var prodReader = new LocalOcrReader(forceStubs: false);
        var paragraphs = await prodReader.ReadParagraphsAsync(bilingual);

        string combined = string.Join(" | ", warmLines.Select(l => l.Text));
        _output.WriteLine($"RapidOCR PP-OCRv5 cold={coldSw.Elapsed.TotalMilliseconds:F1}ms, warm={warmSw.Elapsed.TotalMilliseconds:F1}ms");
        foreach (var l in warmLines)
        {
            _output.WriteLine($"  Line: '{l.Text}' box=({l.Box.X:F0},{l.Box.Y:F0},{l.Box.Width:F0}x{l.Box.Height:F0}) segs={l.EffectiveSegments.Count}");
        }

        Assert.NotEmpty(coldLines);
        Assert.NotEmpty(warmLines);
        Assert.NotEmpty(paragraphs);

        Assert.Contains("Welcome", combined, StringComparison.Ordinal);
        Assert.Contains("Glossa", combined, StringComparison.Ordinal);
        Assert.Contains("欢迎使用", combined, StringComparison.Ordinal);
        Assert.Contains("9:30", combined, StringComparison.Ordinal);
        Assert.Contains("Booking", combined, StringComparison.Ordinal);
        Assert.Contains("MAPLE42", combined, StringComparison.Ordinal);
        Assert.Contains("会议在九点半开始", combined, StringComparison.Ordinal);

        var allWords = paragraphs.SelectMany(p => p.Words).Select(w => w.Text).ToList();
        Assert.Contains("9:30", allWords);
        Assert.Contains("MAPLE42", allWords);
    }

    [Fact]
    public async Task LiveWindows11_WindowsMediaOcrAdapter_RecognizesRenderedBitmapWhenPackInstalled()
    {
        bool english = WindowsMediaOcrAdapter.IsAvailable("en-US");
        bool chinese = WindowsMediaOcrAdapter.IsAvailable("zh-Hans-CN");
        _output.WriteLine($"Windows.Media.Ocr packs: en-US={english}, zh-Hans-CN={chinese}");
        if (!english && !chinese)
        {
            return;
        }
        Assert.True(WindowsMediaOcrAdapter.IsAvailable());

        CapturedBitmap rendered = RenderMultiLineBitmap(
            ["欢迎使用 — 会议在九点半开始", "Booking code MAPLE42"],
            width: 620,
            height: 150);

        async Task<string> Recognize(string language)
        {
            var sw = Stopwatch.StartNew();
            var lines = await WindowsMediaOcrAdapter.RecognizeAsync(rendered, language);
            Assert.NotEmpty(lines);
            _output.WriteLine($"Windows.Media.Ocr {language}: {sw.Elapsed.TotalMilliseconds:F1} ms");
            return string.Join(" | ", lines.Select(l => l.Text));
        }

        if (english)
        {
            string text = await Recognize("en-US");
            Assert.Contains("Booking", text, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("MAPLE42", text, StringComparison.OrdinalIgnoreCase);
        }

        if (chinese)
        {
            string text = await Recognize("zh-Hans-CN");
            Assert.Contains("欢迎使用", text, StringComparison.Ordinal);
            Assert.Contains("会议在九点半开始", text, StringComparison.Ordinal);
        }
    }

    private static CapturedBitmap RenderMultiLineBitmap(IReadOnlyList<string> lines, int width, int height)
    {
        var visual = new DrawingVisual();
        using (DrawingContext dc = visual.RenderOpen())
        {
            dc.DrawRectangle(Brushes.White, null, new Rect(0, 0, width, height));
            var typeface = new Typeface(new FontFamily("Microsoft YaHei UI, Segoe UI"), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
            double y = 26;
            foreach (string line in lines)
            {
                var formatted = new FormattedText(
                    line,
                    CultureInfo.InvariantCulture,
                    FlowDirection.LeftToRight,
                    typeface,
                    28,
                    Brushes.Black,
                    pixelsPerDip: 1.0);
                dc.DrawText(formatted, new Point(28, y));
                y += 58;
            }
        }

        var rtb = new RenderTargetBitmap(width, height, 96, 96, PixelFormats.Pbgra32);
        rtb.Render(visual);

        int stride = width * 4;
        byte[] bgra = new byte[stride * height];
        rtb.CopyPixels(bgra, stride, 0);
        return new CapturedBitmap(bgra, width, height, dpiScale: 1.0);
    }
}
