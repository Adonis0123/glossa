using System.IO;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using Glossa.Core;
using Xunit;

namespace Glossa.Capture.Tests;

public sealed class OcrAndSpeechTests
{
    [Fact]
    public void OcrGeometry_SmartTokens_MergeEmailsTimesRatiosAndIdentifiersIntoSingleWordBoxes()
    {
        const string text = "Meet at 9:30 or email dev@glossa.app about ticket-42 (3/4).";
        int cursor = 0;
        var segments = new List<RecognizedSegment>
        {
            Seg(text, "Meet", 10, ref cursor),
            Seg(text, "at", 60, ref cursor),
            Seg(text, "9", 90, ref cursor),
            Seg(text, ":", 102, ref cursor),
            Seg(text, "30", 108, ref cursor),
            Seg(text, "or", 140, ref cursor),
            Seg(text, "email", 170, ref cursor),
            Seg(text, "dev", 230, ref cursor),
            Seg(text, "@", 260, ref cursor),
            Seg(text, "glossa", 275, ref cursor),
            Seg(text, ".", 330, ref cursor),
            Seg(text, "app", 336, ref cursor),
            Seg(text, "about", 380, ref cursor),
            Seg(text, "ticket", 440, ref cursor),
            Seg(text, "-", 495, ref cursor),
            Seg(text, "42", 505, ref cursor),
            Seg(text, "3", 545, ref cursor),
            Seg(text, "/", 555, ref cursor),
            Seg(text, "4", 565, ref cursor),
        };

        var line = new RecognizedLine(text, new ScreenRect(10, 20, 580, 24), segments);
        IReadOnlyList<OcrWordBox> mergedWords = OcrGeometry.ExtractSmartWordsFromLine(line);
        var tokenTexts = mergedWords.Select(w => w.Text).ToList();

        Assert.Contains("9:30", tokenTexts);
        Assert.Contains("dev@glossa.app", tokenTexts);
        Assert.Contains("ticket-42", tokenTexts);
        Assert.Contains("3/4", tokenTexts);
    }

    [Fact]
    public void OcrGeometry_HitTesting_LocatesRetinaWord_SkipsWideGaps_AndRespectsAdjacentColumns()
    {
        var region = new PixelRect(100, 200, 900, 160);
        const string lineText = "Hello brave world. Bye now.";
        var lines = new List<RecognizedLine>
        {
            new(
                lineText,
                new ScreenRect(100, 100, 520, 40),
                [
                    new RecognizedSegment(0, 5, new ScreenRect(100, 100, 100, 40)),
                    new RecognizedSegment(6, 5, new ScreenRect(220, 100, 100, 40)),
                    new RecognizedSegment(12, 5, new ScreenRect(340, 100, 100, 40)),
                    new RecognizedSegment(19, 3, new ScreenRect(480, 100, 60, 40)),
                    new RecognizedSegment(23, 3, new ScreenRect(560, 100, 60, 40)),
                ]),
        };

        SourceText? located = OcrGeometry.LocateHoverSentence(
            new PhysicalPoint(225, 260),
            region,
            imageWidth: 1800,
            imageHeight: 320,
            lines);

        Assert.NotNull(located);
        Assert.Equal("Hello brave world.", located.Text);
        Assert.Equal("brave", located.FocusWord);

        var leftSeg = new RecognizedSegment(0, 4, new ScreenRect(0, 0, 40, 16));
        var farRightSeg = new RecognizedSegment(5, 5, new ScreenRect(200, 0, 50, 16));
        Assert.Null(OcrGeometry.FindCharacterOffsetAtX(100, [leftSeg, farRightSeg], reach: 16));
        Assert.Equal(3, OcrGeometry.FindCharacterOffsetAtX(45, [leftSeg, farRightSeg], reach: 16));

        var paragraphs = OcrGeometry.GroupIntoParagraphs(lines);
        WordHitResult? directHit = OcrGeometry.HitTestWordAtPoint(new ScreenPoint(250, 120), paragraphs);
        Assert.NotNull(directHit);
        Assert.Equal("brave", directHit.Value.Word.Text);

        WordHitResult? nearEdgeHit = OcrGeometry.HitTestWordAtPoint(new ScreenPoint(220, 90), paragraphs); // 10px <= 40 * 0.3 (12px)
        Assert.NotNull(nearEdgeHit);
        Assert.Equal("brave", nearEdgeHit.Value.Word.Text);

        Assert.Null(OcrGeometry.HitTestWordAtPoint(new ScreenPoint(250, 20), paragraphs)); // Empty space far above line

        var multiColumn = new List<RecognizedLine>
        {
            new("I left my book", new ScreenRect(455, 72, 140, 20)),
            new("Sidebar item", new ScreenRect(0, 80, 120, 20)),
            new("on the train.", new ScreenRect(457, 97, 130, 20)),
        };
        var order = OcrGeometry.ReadingOrderIndices(multiColumn.Select(l => l.Box).ToList());
        var ordered = order.Select(i => multiColumn[i]).ToList();
        int secondLineIdx = ordered.FindIndex(l => l.Text.StartsWith("on the", StringComparison.Ordinal));
        var (paraText, lineStart) = OcrGeometry.BuildWrappedParagraphAround(secondLineIdx, ordered);
        Assert.Equal("I left my book on the train.", paraText);
        Assert.Equal(15, lineStart);
    }

    [Fact]
    public void RapidOcr_ColumnGapsSeparateFieldsButNotWordsOnTheSameLine()
    {
        var boxes = RapidOcrOnnxEngine.MergeHorizontallyCollinearFragments([
            new(17, 178, 102, 28), new(154, 176, 41, 32), new(201, 176, 54, 32), new(288, 176, 48, 30)
        ]);
        Assert.Equal([new PixelRect(17, 178, 102, 28), new PixelRect(154, 176, 101, 32), new PixelRect(288, 176, 48, 30)],
            boxes.OrderBy(b => b.X));
    }

    [Fact]
    public void OcrGeometry_SeparatesTheHeadingAndKeepsWrappedBodyLinesTogether()
    {
        var paragraphs = OcrGeometry.GroupIntoParagraphs([
            new("Hover & Selection Lookup", new ScreenRect(48, 149, 276, 40)),
            new("Point at any sentence on screen and press F5.", new ScreenRect(49, 190, 420, 34)),
            new("Glossa translates it right next to your pointer.", new ScreenRect(47, 220, 423, 37))
        ]);
        Assert.Equal(["Hover & Selection Lookup",
            "Point at any sentence on screen and press F5. Glossa translates it right next to your pointer."],
            paragraphs.Select(p => p.Text));
    }

    [Fact]
    public void OcrGeometry_KeepsTicketColumnsSeparateFromTheHeading()
    {
        var paragraphs = OcrGeometry.GroupIntoParagraphs([
            new("Vancouver to Jasper", new ScreenRect(28, 188, 404, 51)),
            new("Train platform", new ScreenRect(237, 269, 140, 38)),
            new("Departure time", new ScreenRect(29, 270, 145, 36)),
            new("09:24", new ScreenRect(25, 296, 118, 52)),
            new("12", new ScreenRect(234, 297, 65, 51))
        ]);
        Assert.Equal(["Vancouver to Jasper", "Departure time", "09:24", "Train platform", "12"],
            paragraphs.Select(p => p.Text));
    }

    [Fact]
    public async Task StubImageTextReader_AndFrozenScreenTextSession_SupportTicketPairs2BandSeamJoinAndRegionDiscard()
    {
        var stubReader = new StubImageTextReader { Scene = StubOcrScene.SampleTicket };
        var ticketBmp = CapturedBitmap.CreateSolidColor(552, 360, 250, 250, 250);
        var ticketParagraphs = await stubReader.ReadParagraphsAsync(ticketBmp);

        var texts = ticketParagraphs.Select(p => p.Text).ToList();
        int labelIdx = texts.IndexOf("Booking code");
        int codeIdx = texts.IndexOf("MAPLE42");
        Assert.True(labelIdx >= 0 && codeIdx == labelIdx + 1,
            $"Expected 'Booking code' immediately followed by 'MAPLE42', got: {string.Join(" | ", texts)}");
        Assert.Contains("09:24", texts);

        var bands = OcrGeometry.ComputeSpeculativeBands(1920, 1200);
        Assert.Equal(2, bands.Count);
        Assert.True(bands[0].Bottom > bands[1].Top, "Speculative bands must overlap across the horizontal seam.");

        var monitor = MonitorInfo.Create(10, "DISPLAY1", new PixelRect(0, 0, 1440, 900), 144, 144, isPrimary: true);
        var displayBmp = StubScreenCaptureService.CreateSyntheticSampleBitmap(1440, 900, 1.5);
        var frozen = new FrozenScreenCapture(
            [new FrozenDisplaySnapshot(monitor, displayBmp)],
            monitor.PhysicalBounds,
            DateTimeOffset.UtcNow);

        stubReader.Scene = StubOcrScene.SampleScreenshot;
        using var session = new FrozenScreenTextSession(frozen, new PhysicalPoint(100, 100), stubReader);
        session.StartIfNeeded();
        Assert.True(session.IsSpeculativeReadStarted);

        var subRegion = new PixelRect(0, 0, 720, 120);
        CapturedBitmap cropped = displayBmp.Crop(subRegion)!;
        RegionOcrReading delivered = await session.DeliverRegionAndDiscardRestAsync(
            monitorHandle: 10,
            displayLocalRegion: subRegion,
            croppedBitmap: cropped,
            launchCloserCropProofread: false);

        Assert.NotEmpty(delivered.ImmediateLines);
        Assert.Null(session.TryGetReadyDisplayText(10));
    }

    [Fact]
    public void RapidOcrModelManager_ReportsMissingAndInstalledModelStatusAccurately()
    {
        string tempDir = Path.Combine(Path.GetTempPath(), "glossa-ocr-test-" + Guid.NewGuid().ToString("N"));
        try
        {
            var missing = RapidOcrModelManager.CheckStatus(tempDir);
            Assert.False(missing.IsInstalled);
            Assert.Equal(3, missing.RequiredAssets.Count);

            Directory.CreateDirectory(tempDir);
            File.WriteAllBytes(Path.Combine(tempDir, RapidOcrModelManager.DetectorModelFileName), [1, 2, 3, 4]);
            File.WriteAllBytes(Path.Combine(tempDir, RapidOcrModelManager.RecognizerModelFileName), [5, 6, 7, 8]);
            File.WriteAllText(Path.Combine(tempDir, RapidOcrModelManager.DictionaryFileName), "a\nb\n中\n");

            Assert.False(RapidOcrModelManager.CheckStatus(tempDir).IsInstalled);
            foreach (var asset in RapidOcrModelManager.RequiredAssets)
            {
                using var file = File.OpenWrite(Path.Combine(tempDir, asset.FileName));
                file.SetLength(asset.ExpectedBytes);
            }
            var installed = RapidOcrModelManager.CheckStatus(tempDir);
            Assert.True(installed.IsInstalled);
            Assert.True(installed.HasDetectorModel);
            Assert.True(installed.HasRecognizerModel);
            Assert.True(installed.HasDictionary);
            Assert.True(installed.TotalBytesOnDisk > 8);
        }
        finally
        {
            if (Directory.Exists(tempDir))
            {
                Directory.Delete(tempDir, recursive: true);
            }
        }
    }

    [Fact]
    public async Task RapidOcrModelManager_FollowsHttpsRedirectsWithoutAutoRedirect_AndBlocksHttpDowngradeOrLoops()
    {
        string tempDir = Path.Combine(Path.GetTempPath(), "glossa-ocr-dl-" + Guid.NewGuid().ToString("N"));
        try
        {
            var seenAuthHeaders = new List<string?>();
            var redirectHandler = new StubHttpHandler(req =>
            {
                seenAuthHeaders.Add(req.Headers.Authorization?.ToString());
                string url = req.RequestUri!.ToString();

                if (url.Contains("huggingface.co", StringComparison.OrdinalIgnoreCase))
                {
                    var r1 = new HttpResponseMessage(HttpStatusCode.Found);
                    r1.Headers.Location = new Uri("https://cdn-lfs.hf.co/step1/" + Path.GetFileName(req.RequestUri.LocalPath));
                    return r1;
                }

                if (url.Contains("/step1/", StringComparison.OrdinalIgnoreCase))
                {
                    var r2 = new HttpResponseMessage(HttpStatusCode.TemporaryRedirect);
                    r2.Headers.Location = new Uri("/final/" + Path.GetFileName(req.RequestUri.LocalPath), UriKind.Relative);
                    return r2;
                }

                return new HttpResponseMessage(HttpStatusCode.OK)
                {
                    Content = new ByteArrayContent([0x4F, 0x4E, 0x4E, 0x58]),
                };
            });

            using var noAutoRedirectClient = new HttpClient(redirectHandler);
            var digest = Convert.ToHexString(SHA256.HashData("ONNX"u8));
            var fixtures = RapidOcrModelManager.RequiredAssets
                .Select(a => a with { ExpectedBytes = 4, ExpectedSha256 = digest }).ToArray();
            var status = await RapidOcrModelManager.DownloadAssetsAsync(noAutoRedirectClient, tempDir, fixtures);

            Assert.True(status.IsInstalled);
            Assert.Equal(12, status.TotalBytesOnDisk);
            Assert.All(seenAuthHeaders, h => Assert.Null(h));
            Assert.Empty(Directory.GetFiles(tempDir, "*.downloading"));

            seenAuthHeaders.Clear();
            await RapidOcrModelManager.DownloadAssetsAsync(noAutoRedirectClient, tempDir, fixtures);
            Assert.Empty(seenAuthHeaders);

            var dictionary = Path.Combine(tempDir, RapidOcrModelManager.DictionaryFileName);
            File.WriteAllText(dictionary, "BAD!");
            using var corruptClient = new HttpClient(new StubHttpHandler(_ =>
                new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent("HTML"u8.ToArray()) }));
            await Assert.ThrowsAsync<InvalidDataException>(() =>
                RapidOcrModelManager.DownloadAssetsAsync(corruptClient, tempDir, fixtures));
            Assert.Equal("BAD!", File.ReadAllText(dictionary));
            Assert.Empty(Directory.GetFiles(tempDir, "*.downloading"));
            await RapidOcrModelManager.DownloadAssetsAsync(noAutoRedirectClient, tempDir, fixtures);
            Assert.Single(seenAuthHeaders);
            Assert.Equal("ONNX", File.ReadAllText(dictionary));

            var downgradeHandler = new StubHttpHandler(_ =>
            {
                var resp = new HttpResponseMessage(HttpStatusCode.Found);
                resp.Headers.Location = new Uri("http://insecure-cdn.example.com/model.onnx");
                return resp;
            });
            using var downgradeClient = new HttpClient(downgradeHandler);
            await Assert.ThrowsAsync<InvalidOperationException>(() =>
                RapidOcrModelManager.GetWithSafeHttpsRedirectsAsync(
                    downgradeClient,
                    "https://huggingface.co/model.onnx",
                    CancellationToken.None));

            await Assert.ThrowsAsync<InvalidOperationException>(() =>
                RapidOcrModelManager.GetWithSafeHttpsRedirectsAsync(
                    downgradeClient,
                    "http://huggingface.co/model.onnx",
                    CancellationToken.None));

            var loopHandler = new StubHttpHandler(req =>
            {
                var resp = new HttpResponseMessage(HttpStatusCode.Found);
                resp.Headers.Location = new Uri(req.RequestUri + "x");
                return resp;
            });
            using var loopClient = new HttpClient(loopHandler);
            await Assert.ThrowsAsync<HttpRequestException>(() =>
                RapidOcrModelManager.GetWithSafeHttpsRedirectsAsync(
                    loopClient,
                    "https://huggingface.co/loop",
                    CancellationToken.None));
        }
        finally
        {
            if (Directory.Exists(tempDir))
            {
                Directory.Delete(tempDir, recursive: true);
            }
        }
    }

    private sealed class StubHttpHandler(Func<HttpRequestMessage, HttpResponseMessage> responder) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
            Task.FromResult(responder(request));
    }

    [Fact]
    public void SpeechService_EnforcesSingleActiveUtterance_AutomaticFallback_StopOnEdit_AndFrontEndNormalization()
    {
        using var speech = new StubSpeechService();
        var windowA = new object();
        var windowB = new object();

        var preferences = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
        {
            ["en"] = "ms-hazel-en-gb",
            ["zh-Hans"] = "non-existent-uninstalled-voice",
        };

        speech.Speak("Departure time 09:24, Seat 8A.", "en", windowA, SpeechSide.Original, preferences);
        Assert.True(speech.IsSpeaking);
        Assert.Equal(SpeechPlaybackState.Speaking, speech.GetState(windowA, SpeechSide.Original));
        Assert.Equal("ms-hazel-en-gb", speech.LastSelectedVoice?.Id);
        Assert.Equal("Departure time 9 24, Seat 8 A.", speech.LastSpokenText);

        Assert.Equal("I read a book yesterday.", SpeechLanguageMapper.PrepareSpokenText("I read a book yesterday.", "en"));

        speech.Speak("会议在 09:30 开始。", "zh-Hans", windowB, SpeechSide.Translation, preferences);
        Assert.Equal(SpeechPlaybackState.Idle, speech.GetState(windowA, SpeechSide.Original));
        Assert.Equal(SpeechPlaybackState.Speaking, speech.GetState(windowB, SpeechSide.Translation));

        Assert.Equal("ms-huihui-zh-cn", speech.LastSelectedVoice?.Id);
        Assert.Equal("non-existent-uninstalled-voice", preferences["zh-Hans"]);

        speech.ToggleSpeak("会议在 09:30 开始。", "zh-Hans", windowB, SpeechSide.Translation, preferences);
        Assert.False(speech.IsSpeaking);
        Assert.Equal(SpeechPlaybackState.Idle, speech.GetState(windowB, SpeechSide.Translation));

        speech.Speak("Hello world", "en", windowA, SpeechSide.Translation);
        Assert.True(speech.IsSpeaking);
        speech.StopForOwner(windowA, keepOriginal: true);
        Assert.False(speech.IsSpeaking);

        byte[] pcm = WaveOutPcmAudioPlayer.FloatToPcm16Le([0.5f, -0.5f]);
        Assert.Equal(4, pcm.Length);
        byte[] wav = new byte[48];
        "RIFF"u8.CopyTo(wav);
        "WAVE"u8.CopyTo(wav.AsSpan(8));
        "fmt "u8.CopyTo(wav.AsSpan(12));
        BitConverter.TryWriteBytes(wav.AsSpan(16), 16u);
        BitConverter.TryWriteBytes(wav.AsSpan(20), (ushort)1);
        BitConverter.TryWriteBytes(wav.AsSpan(22), (ushort)1);
        BitConverter.TryWriteBytes(wav.AsSpan(24), 24000u);
        BitConverter.TryWriteBytes(wav.AsSpan(34), (ushort)16);
        "data"u8.CopyTo(wav.AsSpan(36));
        BitConverter.TryWriteBytes(wav.AsSpan(40), 4u);
        pcm.CopyTo(wav.AsSpan(44));
        var parsed = WinRtSpeechFallback.ParseWavToClip(wav);
        Assert.NotNull(parsed);
        Assert.Equal(24000, parsed.SampleRate);
        Assert.Equal(2, parsed.Samples.Length);
    }

    private static RecognizedSegment Seg(string fullText, string token, double x, ref int searchFrom)
    {
        int idx = fullText.IndexOf(token, searchFrom, StringComparison.Ordinal);
        Assert.True(idx >= 0, $"Token '{token}' not found in '{fullText}' from offset {searchFrom}");
        searchFrom = idx + token.Length;
        return new RecognizedSegment(idx, token.Length, new ScreenRect(x, 20, Math.Max(6, token.Length * 9), 24));
    }
}
