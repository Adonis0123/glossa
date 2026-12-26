using Glossa.Core;
using Xunit;

namespace Glossa.Capture.Tests;

public sealed class HoverAndMultiMonitorTests
{
    [Fact]
    public void CaretOnTheTrailingHalfOfAGlyphStaysWithThePointedWord()
    {
        var next = new System.Windows.Rect(100, 5, 22, 29);
        string? Hit(string text, int offset, double x) =>
            Win32UiaPointerBackend.LocateAtCaret(text, offset, next, new(x, 19))?.FocusWord;
        Assert.Equal("浏览器", Hit("浏览器设置", 3, 95));
        Assert.Equal("设置", Hit("浏览器设置", 3, 100));
        Assert.Equal("Open", Hit("Open    Settings", 4, 96));
        Assert.Null(Hit("Open    Settings", 4, 105));
        Assert.Null(Hit("Open\tSettings", 4, 105));
        Assert.Null(Hit("Open\nSettings", 4, 105));
        Assert.Null(Hit("Open    Settings", 4, 40));
        Assert.Null(Hit("Open", 5, 99));
    }

    private sealed class ManualTimeProvider(DateTimeOffset start) : TimeProvider
    {
        private DateTimeOffset _now = start;
        public Action? Expire { get; private set; }
        public override DateTimeOffset GetUtcNow() => _now;
        public void Advance(TimeSpan delta) => _now = _now.Add(delta);
        public override ITimer CreateTimer(TimerCallback callback, object? state, TimeSpan dueTime, TimeSpan period)
        {
            Assert.Equal(HoverRegionCache.DefaultTtl, dueTime);
            Assert.Equal(Timeout.InfiniteTimeSpan, period);
            Expire = () => callback(state);
            return new Timer(callback, state, Timeout.InfiniteTimeSpan, Timeout.InfiniteTimeSpan);
        }
    }

    [Fact]
    public async Task ExpiryReleasesPixelsWithoutAnotherLookupAndNeverRemovesANewerFrame()
    {
        var clock = new ManualTimeProvider(DateTimeOffset.UnixEpoch);
        var cache = new HoverRegionCache(timeProvider: clock);
        cache.SetEnabled(true);
        Task Read(byte red) => cache.GetOrRecognizeAsync(CapturedBitmap.CreateSolidColor(8, 8, 0, 0, red),
            new(0, 0, 8, 8), (_, _) => Task.FromResult<IReadOnlyList<RecognizedLine>>([]));
        await Read(1);
        var first = clock.Expire;
        Assert.NotNull(first);
        await Read(1);
        Assert.Same(first, clock.Expire);
        await Read(2);
        first();
        Assert.True(cache.HasActiveEntry);
        clock.Expire!();
        Assert.False(cache.HasActiveEntry);
    }

    [Fact]
    public void DetectorSkipsOnlyUniformMarginsAroundAnIsolatedLineOnTheOriginalGrid()
    {
        var frame = CapturedBitmap.CreateSolidColor(800, 192, 240, 240, 240);
        var full = new PixelRect(0, 0, 1600, 384);
        PixelRect Area() => RapidOcrOnnxEngine.HoverDetectorArea(frame, full.Width, full.Height);
        void Ink(int x, int y) => frame.BgraPixels[y * frame.Stride + 4 * x]--;

        Assert.True(Area().IsEmpty);
        Ink(201, 81);
        Ink(350, 86);
        Assert.Equal(full, Area());
        Ink(350, 96);
        var cropped = Area();
        Assert.True(cropped.Width < full.Width && cropped.Height < full.Height);
        Assert.True(cropped.Contains(new PixelRect(402, 162, 300, 32)));
        Assert.All(new[] { cropped.Left, cropped.Top, cropped.Right, cropped.Bottom }, v => Assert.Equal(0, v % 32));

        Ink(280, 132);
        Assert.Equal(full, Area());
        frame.BgraPixels[132 * frame.Stride + 4 * 280]++;
        Ink(799, 89);
        Assert.Equal(full, Area());
    }

    [Fact]
    public void PointerHitUsesTheWordUnderThePointerEvenInsideAnotherLinesGap()
    {
        var region = new PixelRect(-500, 0, 500, 200);
        var row = new ScreenRect(0, 30, 360, 20);
        var toolbar = new RecognizedLine("Home Settings", row,
        [
            new(0, 4, new ScreenRect(0, 30, 40, 20)),
            new(5, 8, new ScreenRect(280, 30, 80, 20))
        ]);
        var button = new RecognizedLine("Retry…", new ScreenRect(104, 31, 75, 18));
        string? Hit(int x, params RecognizedLine[] lines) =>
            OcrGeometry.LocateHoverSentence(new PhysicalPoint(x - 500, 39), region, 500, 200, lines)?.FocusWord;

        Assert.Equal("Retry", Hit(117, toolbar, button));
        Assert.Equal("Retry", Hit(117, button, toolbar));
        Assert.Null(Hit(225, toolbar, button));
        Assert.Null(Hit(140, new RecognizedLine("Copy/Paste", row)));
        Assert.Equal("文件", Hit(285, new RecognizedLine("打开文件", row)));
        Assert.Equal("Retry", Hit(105, new RecognizedLine("“Retry…”", row)));
        Assert.Equal("Retry", Hit(145, new RecognizedLine("phantom text", row, [new(int.MaxValue, 2, row)]), button));
    }

    [Fact]
    public void HoverKeepsStackedMenuLabelsSeparateAndPreservesWrappedProse()
    {
        static string Hover(string first, string second, int width, int nextWidth)
        {
            var lines = new RecognizedLine[]
            {
                new(first, new ScreenRect(10, 0, width, 16)),
                new(second, new ScreenRect(10, 21, nextWidth, 16))
            };
            return OcrGeometry.BuildWrappedParagraphAround(0, lines).Text;
        }

        Assert.Equal("History", Hover("History", "Close the current window", 47, 168));
        Assert.Equal("New tab", Hover("New tab", "New window", 64, 88));
        Assert.Equal("Sign in with email", Hover("Sign in with email", "Close the current window", 105, 168));
        Assert.Equal("已同步最新版本", Hover("已同步最新版本", "Close the current window", 85, 168));
        Assert.Equal("设置", Hover("设置", "搜索", 30, 30));
        Assert.Equal("I left my book on the train.", Hover("I left my book", "on the train.", 95, 78));
        Assert.Equal("The flight to New York is late.", Hover("The flight to", "New York is late.", 80, 108));
        Assert.Equal("今天的会议已经结束。", Hover("今天的会议", "已经结束。", 70, 70));
    }

    [Fact]
    public void HoverDoesNotAppendAnUnrelatedBilingualRowToTheFocusedSentence()
    {
        var lines = new RecognizedLine[]
        {
            new("在此输入关键字以获取搜索结果，", new ScreenRect(8, 0, 224, 18)),
            new("The plane will take off", new ScreenRect(8, 22, 182, 18)),
            new("at noon.", new ScreenRect(8, 44, 75, 18)),
            new("请选择要打开的文件", new ScreenRect(8, 66, 150, 18))
        };
        Assert.Equal(("The plane will take off at noon.", 0), OcrGeometry.BuildWrappedParagraphAround(1, lines));
        Assert.Equal(("The plane will take off at noon.", 24), OcrGeometry.BuildWrappedParagraphAround(2, lines));
        Assert.Equal((lines[0].Text, 0), OcrGeometry.BuildWrappedParagraphAround(0, lines));
        Assert.Equal((lines[3].Text, 0), OcrGeometry.BuildWrappedParagraphAround(3, lines));
        var mixed = new RecognizedLine[]
        {
            new("点击 Save 以保存", new ScreenRect(8, 0, 170, 18)),
            new("the current file.", new ScreenRect(8, 22, 130, 18))
        };
        Assert.Equal("点击 Save 以保存 the current file.", OcrGeometry.BuildWrappedParagraphAround(0, mixed).Text);
    }

    [Theory]
    [InlineData(13, 11, 4, false)]
    [InlineData(13, 11, 7, false)]
    [InlineData(19, 19, 12, false)]
    [InlineData(13, 11, 10, true)]
    public void AShortLeadingWordSurvivesUnlessThereIsAnIconGutter(int height, int prefix, int gap, bool crop)
    {
        const int width = 76;
        var pixels = new byte[width * height * 4];
        for (int y = 2; y < height - 2; y++)
        for (int x = 2; x < width - 2; x++)
        {
            if (x >= prefix + 2 && x < prefix + 2 + gap) continue;
            pixels.AsSpan((y * width + x) * 4, 4).Fill(255);
        }
        var frame = new CapturedBitmap(pixels, width, height);
        var area = new PixelRect(0, 0, width, height);
        var result = RapidOcrOnnxEngine.TrimBoxToTextInk(frame, area);
        Assert.Equal(crop ? prefix + gap : 0, result.X);
        Assert.Equal(area.Right, result.Right);
    }

    [Theory]
    [InlineData(1, "file now")]
    [InlineData(4, "fi le now")]
    public void ACrampedSpaceNeedsVisibleSeparationAndFollowingHitBoxesStayInSync(int gap, string expected)
    {
        const int width = 74, height = 16;
        var pixels = new byte[width * height * 4];
        for (int y = 2; y < 14; y++)
        for (int x = 9; x <= 15; x++)
            if (x <= 10 || x > 10 + gap) pixels.AsSpan((y * width + x) * 4, 4).Fill(255);

        var frame = new CapturedBitmap(pixels, width, height);
        int[] centers = [4, 10, 13, 15, 22, 30, 39, 48, 57];
        var boxes = centers.Select((x, i) => (i, 1, new ScreenRect(x - 2, 0, 4, height))).ToList();
        string text = RapidOcrOnnxEngine.RefineSpacing(frame, "fi le now", boxes);
        Assert.Equal(expected, text);
        Assert.Equal(expected.Length, boxes.Count);
        Assert.Equal(39, boxes.Single(b => b.Item1 == text.IndexOf('n')).Item3.MidX);
    }

    [Fact]
    public async Task HoverRechecksAMissedBandEvenIfFullReadingHasTheSameLineCount()
    {
        var box = new ScreenRect(36, 30, 60, 18);
        var screen = new StubScreenCaptureService([MonitorInfo.Create(1, "Test", new PixelRect(0, 0, 900, 208), 96, 96, true)]);
        var ocr = new PartialOcrReader(new RecognizedLine("Retry", box));
        var reader = new HoverTextReader(new ScriptedUiaPointerBackend(
            _ => new(UiaPointLookupStatus.NoTextPattern), _ => { }), screen, ocr);
        reader.RegionCache.SetEnabled(true);

        Assert.Equal("Retry", (await reader.ReadHoverTextAsync(new(60, 38))).FocusWord);
        Assert.Equal("Retry", (await reader.ReadHoverTextAsync(new(64, 38))).FocusWord);
        Assert.Equal(1, ocr.FullReads);
    }

    private sealed class PartialOcrReader(RecognizedLine full) : IImageTextReader
    {
        public int FullReads { get; private set; }

        public Task<IReadOnlyList<RecognizedLine>> ReadHoverLinesAsync(CapturedBitmap bitmap, ScreenPoint cursor, CancellationToken ct) =>
            Task.FromResult<IReadOnlyList<RecognizedLine>>([new("Distant", new ScreenRect(300, 30, 95, 18))]);

        public Task<IReadOnlyList<RecognizedLine>> ReadLinesAsync(CapturedBitmap bitmap, CancellationToken ct)
        {
            FullReads++;
            return Task.FromResult<IReadOnlyList<RecognizedLine>>([full]);
        }

        public Task<IReadOnlyList<OcrParagraph>> ReadParagraphsAsync(CapturedBitmap bitmap, CancellationToken ct) =>
            throw new NotSupportedException();
    }

    [Fact]
    public async Task HoverRegionCache_Enforces4MiBLimit_2sTtl_ExactPixelMatch_AndInFlightClearInvalidation()
    {
        var clock = new ManualTimeProvider(new DateTimeOffset(2026, 12, 16, 12, 0, 0, TimeSpan.Zero));
        var cache = new HoverRegionCache(ttl: TimeSpan.FromSeconds(2), timeProvider: clock);
        var region = new PixelRect(-900, -80, 100, 50);
        var redBitmap = CapturedBitmap.CreateSolidColor(100, 50, b: 0, g: 0, r: 255);
        var redClone = CapturedBitmap.CreateSolidColor(100, 50, b: 0, g: 0, r: 255);
        var dimmedRed = CapturedBitmap.CreateSolidColor(100, 50, b: 0, g: 0, r: 254); // 1-bit pixel difference!

        int ocrCalls = 0;
        Task<IReadOnlyList<RecognizedLine>> FakeOcr(CapturedBitmap _, CancellationToken __)
        {
            int n = Interlocked.Increment(ref ocrCalls);
            return Task.FromResult<IReadOnlyList<RecognizedLine>>(
            [
                new RecognizedLine($"run-{n}", new ScreenRect(0, 0, 100, 50)),
            ]);
        }

        _ = await cache.GetOrRecognizeAsync(redBitmap, region, FakeOcr);
        _ = await cache.GetOrRecognizeAsync(redClone, region, FakeOcr);
        Assert.Equal(2, ocrCalls);

        cache.SetEnabled(true);
        var first = await cache.GetOrRecognizeAsync(redBitmap, region, FakeOcr);
        var second = await cache.GetOrRecognizeAsync(redClone, region, FakeOcr);
        Assert.Equal(3, ocrCalls);
        Assert.Equal(first[0].Text, second[0].Text);

        var changed = await cache.GetOrRecognizeAsync(dimmedRed, region, FakeOcr);
        Assert.Equal(4, ocrCalls);
        Assert.NotEqual(second[0].Text, changed[0].Text);

        var moved = await cache.GetOrRecognizeAsync(dimmedRed, region.Offset(4, 0), FakeOcr);
        Assert.Equal(5, ocrCalls);
        Assert.NotEqual(changed[0].Text, moved[0].Text);

        clock.Advance(TimeSpan.FromSeconds(2.1));
        _ = await cache.GetOrRecognizeAsync(dimmedRed, region.Offset(4, 0), FakeOcr);
        Assert.Equal(6, ocrCalls);

        var oversized = CapturedBitmap.CreateSolidColor(1200, 1000, b: 10, g: 20, r: 30);
        Assert.False(HoverRegionCache.IsEligibleFrame(oversized));
        _ = await cache.GetOrRecognizeAsync(oversized, new PixelRect(0, 0, 1200, 1000), FakeOcr);
        _ = await cache.GetOrRecognizeAsync(oversized, new PixelRect(0, 0, 1200, 1000), FakeOcr);
        Assert.Equal(8, ocrCalls);

        _ = await cache.GetOrRecognizeAsync(redBitmap, region, (_, _) =>
        {
            cache.Clear();
            Interlocked.Increment(ref ocrCalls);
            return Task.FromResult<IReadOnlyList<RecognizedLine>>(
            [
                new RecognizedLine("stale-in-flight", new ScreenRect(0, 0, 100, 50)),
            ]);
        });
        Assert.False(cache.HasActiveEntry);
    }

    [Fact]
    public void MixedDpiAndNegativeCoordinateVirtualDesktop_ComputesExactPointsAndCrops()
    {
        var primary150 = MonitorInfo.Create(
            monitorHandle: 1,
            deviceName: "DISPLAY1",
            physicalBounds: new PixelRect(0, 0, 2880, 1800),
            dpiX: 144,
            dpiY: 144,
            isPrimary: true,
            explicitLogicalBounds: new ScreenRect(0, 0, 1920, 1200));

        var left100 = MonitorInfo.Create(
            monitorHandle: 2,
            deviceName: "DISPLAY2",
            physicalBounds: new PixelRect(-1920, -180, 1920, 1080),
            dpiX: 96,
            dpiY: 96,
            isPrimary: false,
            explicitLogicalBounds: new ScreenRect(-1920, -180, 1920, 1080));

        var topRight200 = MonitorInfo.Create(
            monitorHandle: 3,
            deviceName: "DISPLAY3",
            physicalBounds: new PixelRect(2880, -1080, 3840, 2160),
            dpiX: 192,
            dpiY: 192,
            isPrimary: false,
            explicitLogicalBounds: new ScreenRect(1920, -540, 1920, 1080));

        IReadOnlyList<MonitorInfo> layout = [primary150, left100, topRight200];

        Assert.Equal(
            new PhysicalPoint(1500, 900),
            VirtualDesktopGeometry.LogicalToPhysicalPointForPerMonitorDPI(new ScreenPoint(1000, 600), layout));

        Assert.Equal(
            new PhysicalPoint(-1500, -100),
            VirtualDesktopGeometry.LogicalToPhysicalPointForPerMonitorDPI(new ScreenPoint(-1500, -100), layout));

        Assert.Equal(
            new PhysicalPoint(3880, -580),
            VirtualDesktopGeometry.LogicalToPhysicalPointForPerMonitorDPI(new ScreenPoint(2420, -290), layout));

        Assert.Equal(
            new ScreenPoint(2420, -290),
            VirtualDesktopGeometry.PhysicalToLogicalPointForPerMonitorDPI(new PhysicalPoint(3880, -580), layout));

        PixelRect primaryCrop = VirtualDesktopGeometry.ComputeHoverCropPixelRect(new PhysicalPoint(100, 50), primary150);
        Assert.Equal(new PixelRect(0, 0, 1350, 240), primaryCrop);

        PixelRect leftNegativeCrop = VirtualDesktopGeometry.ComputeHoverCropPixelRect(new PhysicalPoint(-1910, -175), left100);
        Assert.Equal(new PixelRect(-1920, -180, 900, 160), leftNegativeCrop);

        PixelRect seamCrop = VirtualDesktopGeometry.ComputeHoverCropPixelRect(new PhysicalPoint(-5, -90), left100);
        Assert.Equal(new PixelRect(-900, -170, 900, 160), seamCrop);

        PixelRect retinaCrop = VirtualDesktopGeometry.ComputeHoverCropPixelRect(new PhysicalPoint(4000, -500), topRight200);
        Assert.Equal(1800, retinaCrop.Width);
        Assert.Equal(320, retinaCrop.Height);
        Assert.True(topRight200.PhysicalBounds.Contains(retinaCrop));

        var frozen = new FrozenScreenCapture(
            Displays:
            [
                new FrozenDisplaySnapshot(left100, CapturedBitmap.CreateSolidColor(1920, 1080, b: 200, g: 10, r: 10, dpiScale: 1.0)),
                new FrozenDisplaySnapshot(primary150, CapturedBitmap.CreateSolidColor(2880, 1800, b: 10, g: 200, r: 10, dpiScale: 1.5)),
            ],
            VirtualBounds: VirtualDesktopGeometry.ComputeVirtualBounds([left100, primary150]),
            CapturedAt: DateTimeOffset.UtcNow);

        CapturedBitmap? negCrop = frozen.CropVirtualRegion(new PixelRect(-500, -100, 200, 100));
        Assert.NotNull(negCrop);
        Assert.Equal(200, negCrop.PixelWidth);
        Assert.Equal(100, negCrop.PixelHeight);
        Assert.Equal(200, negCrop.BgraPixels[0]); // Blue from left100

        CapturedBitmap? spanningCrop = frozen.CropVirtualRegion(new PixelRect(-100, 20, 250, 80));
        Assert.NotNull(spanningCrop);
        Assert.Equal(250, spanningCrop.PixelWidth);
        Assert.Equal(80, spanningCrop.PixelHeight);
        Assert.Equal(200, spanningCrop.BgraPixels[0]); // Left pixel (x=0 -> virtual -100) is blue
        Assert.Equal(200, spanningCrop.BgraPixels[(249 * 4) + 1]); // Right pixel (x=249 -> virtual +149) is green
    }

    [Fact]
    public async Task HoverTextReader_RetriesChromiumLazyAccessibilityAfter60ms_AndBlocksPasswordOcrFallback()
    {
        var expectedSource = SentenceLocator.Locate("Can I book a window seat?", 6)!;
        int queryCount = 0;
        nint warmedUpHwnd = 0;
        var delays = new List<TimeSpan>();

        var chromiumBackend = new ScriptedUiaPointerBackend(
            onQuery: _ =>
            {
                int attempt = ++queryCount;
                return attempt == 1
                    ? new UiaPointLookupResult(
                        UiaPointLookupStatus.NoTextPattern,
                        TargetHwnd: 0xBEEF,
                        WindowClassName: "Chrome_WidgetWin_1")
                    : new UiaPointLookupResult(
                        UiaPointLookupStatus.TextLocated,
                        SourceText: expectedSource,
                        TargetHwnd: 0xBEEF,
                        WindowClassName: "Chrome_WidgetWin_1");
            },
            onWarmup: hwnd => warmedUpHwnd = hwnd);

        int ocrFallbacks = 0;
        var failingOcrIfCalled = new CallbackOcrReader((_, _) =>
        {
            ocrFallbacks++;
            throw new InvalidOperationException("OCR must not run when Chromium lazy-AX retry succeeds!");
        });

        var reader = new HoverTextReader(
            uiaBackend: chromiumBackend,
            screenCapture: new StubScreenCaptureService(),
            ocrReader: failingOcrIfCalled,
            delayAsync: (span, _) =>
            {
                delays.Add(span);
                return Task.CompletedTask;
            });

        SourceText actual = await reader.ReadHoverTextAsync(new PhysicalPoint(400, 300));
        Assert.Equal("Can I book a window seat?", actual.Text);
        Assert.Equal("book", actual.FocusWord);
        Assert.Equal(2, queryCount);
        Assert.Equal((nint)0xBEEF, warmedUpHwnd);
        Assert.Equal([TimeSpan.FromMilliseconds(60)], delays);
        Assert.Equal(0, ocrFallbacks);

        var passwordBackend = new ScriptedUiaPointerBackend(
            onQuery: _ => new UiaPointLookupResult(UiaPointLookupStatus.PasswordProtected, TargetHwnd: 0x1111),
            onWarmup: _ => { });

        var pwdReader = new HoverTextReader(
            uiaBackend: passwordBackend,
            screenCapture: new StubScreenCaptureService(),
            ocrReader: failingOcrIfCalled);

        var ex = await Assert.ThrowsAsync<CaptureException>(() => pwdReader.ReadHoverTextAsync(new PhysicalPoint(50, 50)));
        Assert.Equal(CaptureFailureKind.NoText, ex.Kind);
        Assert.Equal(0, ocrFallbacks);
    }

    [Fact]
    public async Task ScreenCaptureService_OffThreadPngCopy_RespectsNewerUserClipboardWrite_AndRoundtripsPng()
    {
        var bmp = CapturedBitmap.CreateSolidColor(64, 48, b: 0xF0, g: 0x80, r: 0x20, dpiScale: 1.5);
        byte[] png = bmp.PngBytes;
        Assert.True(png.Length > 32);

        var decoded = CapturedBitmap.FromPngBytes(png);
        Assert.Equal(64, decoded.PixelWidth);
        Assert.Equal(48, decoded.PixelHeight);
        Assert.Equal(0xF0, decoded.BgraPixels[0]);
        Assert.Equal(0x80, decoded.BgraPixels[1]);
        Assert.Equal(0x20, decoded.BgraPixels[2]);
        Assert.Equal(255, decoded.BgraPixels[3]);

        var clipboard = new InMemoryClipboardBackend();
        var service = new ScreenCaptureService(
            clipboardBackend: clipboard,
            pngEncoder: (b, _) =>
            {
                clipboard.SimulateExternalWrite("user copied while PNG was encoding");
                return Task.FromResult(b.PngBytes);
            });

        ClipboardImageCopyResult raceResult = await service.CopyImageToClipboardAsync(bmp);
        Assert.Equal(ClipboardImageCopyResult.Superseded, raceResult);
        Assert.Equal("user copied while PNG was encoding", clipboard.GetPlainText());

        var cleanService = new ScreenCaptureService(clipboardBackend: clipboard);
        Assert.Equal(ClipboardImageCopyResult.Copied, await cleanService.CopyImageToClipboardAsync(bmp));
    }

    [Fact]
    public void FrozenScreenCapture_MixedScaleMonitors_ComputesCoveredBounds_UsesMaxScale_AndRejectsOversizedComposite()
    {
        var left = MonitorInfo.Create(1, "LEFT", new PixelRect(0, 0, 1920, 1080), 96, 96, isPrimary: true);
        var right = MonitorInfo.Create(2, "RIGHT", new PixelRect(1920, 0, 2560, 1440), 144, 144, isPrimary: false);
        var frozen = new FrozenScreenCapture(
            [
                new(left, CapturedBitmap.CreateSolidColor(1920, 1080, 10, 20, 30, dpiScale: 1.0)),
                new(right, CapturedBitmap.CreateSolidColor(2560, 1440, 40, 50, 60, dpiScale: 1.5)),
            ],
            new PixelRect(0, 0, 4480, 1440),
            DateTimeOffset.UtcNow);

        var sparseSelection = new PixelRect(1800, 1000, 300, 300);
        var covered = FrozenScreenCapture.ComputeCoveredVirtualBounds(sparseSelection, [left, right]);
        var cropped = frozen.CropVirtualRegion(sparseSelection);
        Assert.NotNull(cropped);
        Assert.Equal(covered.Width, cropped.PixelWidth);
        Assert.Equal(covered.Height, cropped.PixelHeight);
        Assert.Equal(1.5, cropped.DpiScale);

        var onlyGap = new PixelRect(100, 1200, 400, 200);
        Assert.True(FrozenScreenCapture.ComputeCoveredVirtualBounds(onlyGap, [left, right]).IsEmpty);
        Assert.Null(frozen.CropVirtualRegion(onlyGap));

        var hugeFar = MonitorInfo.Create(3, "FAR", new PixelRect(20000, 20000, 100, 100), 96, 96, isPrimary: false);
        var hugeFrozen = new FrozenScreenCapture(
            [
                new(left, CapturedBitmap.CreateSolidColor(1920, 1080, 10, 20, 30, dpiScale: 1.0)),
                new(hugeFar, CapturedBitmap.CreateSolidColor(100, 100, 40, 50, 60, dpiScale: 1.0)),
            ],
            new PixelRect(0, 0, 20100, 20100),
            DateTimeOffset.UtcNow);
        Assert.Null(hugeFrozen.CropVirtualRegion(new PixelRect(0, 0, 20100, 20100)));
        var preview = hugeFrozen.BuildOverlayPreview();
        Assert.NotNull(preview);
        Assert.True((long)preview.PixelWidth * preview.PixelHeight <= FrozenScreenCapture.MaxCompositePixels);
        var smallOnHuge = hugeFrozen.CropVirtualRegion(new PixelRect(10, 20, 100, 80));
        Assert.NotNull(smallOnHuge);
        Assert.Equal(100, smallOnHuge.PixelWidth);
        Assert.Equal(80, smallOnHuge.PixelHeight);

        var giantSingle = MonitorInfo.Create(4, "GIANT", new PixelRect(0, 0, 10000, 7000), 96, 96, isPrimary: true);
        var giantFrozen = new FrozenScreenCapture(
            [new(giantSingle, CapturedBitmap.CreateSolidColor(1, 1, 0, 0, 0))],
            giantSingle.PhysicalBounds,
            DateTimeOffset.UtcNow);
        Assert.Null(giantFrozen.CropVirtualRegion(new PixelRect(0, 0, 9600, 7000)));

        // WHY: Single-monitor BuildOverlayPreview must return the display snapshot directly without allocating a duplicate 4K pixel buffer, and SIMD alpha must fill every pixel.
        var singleMon = MonitorInfo.Create(5, "SINGLE", new PixelRect(0, 0, 128, 64), 192, 192, isPrimary: true);
        var singleBytes = new byte[128 * 64 * 4];
        DxgiDesktopCapturer.SetOpaqueAlphaSimd(singleBytes);
        Assert.Equal(255, singleBytes[3]);
        Assert.Equal(255, singleBytes[^1]);
        var singleBmp = CapturedBitmap.WrapOwnedPixels(singleBytes, 128, 64, 2.0);
        var singleFrozen = new FrozenScreenCapture([new(singleMon, singleBmp)], singleMon.PhysicalBounds, DateTimeOffset.UtcNow);
        Assert.Same(singleBmp, singleFrozen.BuildOverlayPreview());
    }

    [Fact]
    public async Task HoverTextReader_WarmsChromiumOncePerHwnd_LocatesStaticLabels_DeHyphenatesWrappedOcr_AndRunsSimdArgMax()
    {
        const string label = "Superpower your trades with IG.";
        var bounds = new System.Windows.Rect(100, 200, 310, 24);
        int leftIdx = Win32UiaPointerBackend.EstimateCharIndexInSingleLineRect(label, bounds, 120);
        int midIdx = Win32UiaPointerBackend.EstimateCharIndexInSingleLineRect(label, bounds, 280);
        int rightIdx = Win32UiaPointerBackend.EstimateCharIndexInSingleLineRect(label, bounds, 392);
        static string? SliceFocus(SourceText? st) =>
            st?.FocusRange is { } r ? st.Text.Substring(r.Start, r.Length) : null;
        Assert.Equal("Superpower", SliceFocus(SentenceLocator.Locate(label, leftIdx)));
        Assert.Equal("trades", SliceFocus(SentenceLocator.Locate(label, midIdx)));
        Assert.Equal("IG", SliceFocus(SentenceLocator.Locate(label, rightIdx)));

        var lines = new List<RecognizedLine>
        {
            new("Unrelated distant header.", new ScreenRect(20, 94, 300, 20), []),
            new("Fast instant trans-", new ScreenRect(20, 100, 240, 20), []),
            new("lation on hover.", new ScreenRect(20, 124, 210, 20), []),
        };
        var (wrapped, lineStart) = OcrGeometry.BuildWrappedParagraphAround(2, lines);
        Assert.Equal("Fast instant translation on hover.", wrapped);
        Assert.Equal("Fast instant trans".Length, lineStart);

        var logits = Enumerable.Repeat(-5.0f, 512).ToArray();
        logits[337] = 14.25f;
        logits[337 + System.Numerics.Vector<float>.Count] = float.NaN;
        int argMax = RapidOcrOnnxEngine.ArgMaxSimd(logits, out float bestScore);
        Assert.Equal(337, argMax);
        Assert.Equal(14.25f, bestScore);

        int warmupCount = 0;
        int delayCount = 0;
        var uia = new ScriptedUiaPointerBackend(
            _ => new UiaPointLookupResult(UiaPointLookupStatus.NoTextPattern, TargetHwnd: 0x1234, WindowClassName: "Chrome_WidgetWin_1"),
            _ => warmupCount++);
        var ocr = new CallbackOcrReader((_, _) => Task.FromResult<IReadOnlyList<RecognizedLine>>(
        [
            new("Hover sentence here.", new ScreenRect(10, 10, 300, 28), OcrGeometry.BuildProportionalSegments("Hover sentence here.", new ScreenRect(10, 10, 300, 28))),
        ]));
        var hover = new HoverTextReader(
            uiaBackend: uia,
            screenCapture: new StubScreenCaptureService(),
            ocrReader: ocr,
            delayAsync: (_, _) => { delayCount++; return Task.CompletedTask; });

        _ = await hover.ReadHoverTextAsync(new PhysicalPoint(40, 40));
        _ = await hover.ReadHoverTextAsync(new PhysicalPoint(45, 40));
        Assert.Equal(1, warmupCount);
        Assert.Equal(1, delayCount);
    }

    private sealed class ScriptedUiaPointerBackend(
        Func<PhysicalPoint, UiaPointLookupResult> onQuery,
        Action<nint> onWarmup) : IUiaPointerBackend
    {
        public UiaPointLookupResult QueryTextAtPoint(PhysicalPoint cursorPhysical) => onQuery(cursorPhysical);
        public void TriggerChromiumAccessibilityWarmup(nint hwnd) => onWarmup(hwnd);
    }

    private sealed class CallbackOcrReader(
        Func<CapturedBitmap, CancellationToken, Task<IReadOnlyList<RecognizedLine>>> fn) : IImageTextReader
    {
        public Task<IReadOnlyList<RecognizedLine>> ReadLinesAsync(CapturedBitmap bitmap, CancellationToken ct = default) =>
            fn(bitmap, ct);

        public async Task<IReadOnlyList<OcrParagraph>> ReadParagraphsAsync(CapturedBitmap bitmap, CancellationToken ct = default) =>
            OcrGeometry.GroupIntoParagraphs(await fn(bitmap, ct));
    }
}
