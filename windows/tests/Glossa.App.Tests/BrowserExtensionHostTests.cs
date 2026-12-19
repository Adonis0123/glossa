using System.IO;
using System.Text.Json;
using Glossa.App.Services;
using Xunit;

namespace Glossa.App.Tests;

public sealed class BrowserExtensionHostTests
{
    [Fact]
    public void CliOptions_DetectsChromeNativeMessagingOriginAndBrowserCommands()
    {
        var nativeArgs = CliOptions.Parse(
        [
            $"chrome-extension://{BrowserExtensionHost.DefaultExtensionId}/",
            "--parent-window=12345"
        ]);
        Assert.True(nativeArgs.IsNativeMessagingHost);
        Assert.Equal($"chrome-extension://{BrowserExtensionHost.DefaultExtensionId}/", nativeArgs.NativeMessagingOrigin);

        var textArgs = CliOptions.Parse(["--translate-text", "  Hello Chrome  "]);
        Assert.Equal("Hello Chrome", textArgs.TranslateTextOnLaunch);
        Assert.True(textArgs.HasExplicitLaunchWindow);

        var imgArgs = CliOptions.Parse(["--translate-image", "sample.png", "--delete-image-after-load"]);
        Assert.True(imgArgs.OpenImageInTranslateMode);
        Assert.True(imgArgs.DeleteImageAfterLoad);
        Assert.False(string.IsNullOrWhiteSpace(imgArgs.OpenImagePath));
    }

    [Fact]
    public void NativeMessaging_Framing_RoundTripsUtf8Payload()
    {
        var inputJson = "{\"action\":\"translateText\",\"text\":\"你好 Chrome 🌍\"}";
        using var stream = new MemoryStream();
        BrowserExtensionHost.WriteNativeMessage(stream, inputJson);
        stream.Position = 0;

        var decoded = BrowserExtensionHost.ReadNativeMessage(stream);
        Assert.Equal(inputJson, decoded);
        Assert.Null(BrowserExtensionHost.ReadNativeMessage(stream));
    }

    [Fact]
    public void BrowserExtensionHost_HandlesPingTranslateTextTranslateImageAndTempSafety()
    {
        var tempRoot = Path.Combine(Path.GetTempPath(), $"glossa-browser-test-{Guid.NewGuid():N}");
        try
        {
            var dispatched = new List<SingleInstanceLaunchCommand>();

            var pingResp = BrowserExtensionHost.HandleRequest(
                """{"action":"ping"}""",
                cmd => { dispatched.Add(cmd); return true; },
                () => true,
                tempRoot);
            using (var doc = JsonDocument.Parse(pingResp))
            {
                Assert.True(doc.RootElement.GetProperty("ok").GetBoolean());
                Assert.True(doc.RootElement.GetProperty("running").GetBoolean());
            }
            Assert.Empty(dispatched);

            var textResp = BrowserExtensionHost.HandleRequest(
                """{"action":"translateText","text":"  Bad publicity is still publicity  "}""",
                cmd => { dispatched.Add(cmd); return true; },
                () => true,
                tempRoot);
            Assert.Contains("\"ok\":true", textResp, StringComparison.Ordinal);
            Assert.Single(dispatched);
            Assert.Equal("Bad publicity is still publicity", dispatched[0].TranslateText);

            var pngBytes = Convert.ToBase64String([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
            var imageResp = BrowserExtensionHost.HandleRequest(
                $$"""{"action":"translateImage","mimeType":"image/png","imageBase64":"{{pngBytes}}"}""",
                cmd => { dispatched.Add(cmd); return true; },
                () => true,
                tempRoot);
            Assert.Contains("\"ok\":true", imageResp, StringComparison.Ordinal);
            Assert.Equal(2, dispatched.Count);
            var imgCmd = dispatched[1];
            Assert.True(imgCmd.OpenImageInTranslateMode);
            Assert.True(imgCmd.DeleteImageAfterLoad);
            Assert.True(File.Exists(imgCmd.OpenImagePath));
            Assert.True(BrowserExtensionHost.IsSafeTempImagePath(imgCmd.OpenImagePath, tempRoot));

            // Defense-in-depth: paths outside tempRoot must never be accepted for deletion.
            var outsidePath = Path.Combine(Path.GetTempPath(), "outside-file.png");
            Assert.False(BrowserExtensionHost.IsSafeTempImagePath(outsidePath, tempRoot));
            Assert.False(BrowserExtensionHost.IsSafeTempImagePath(Path.Combine(tempRoot, "..", "escape.png"), tempRoot));

            BrowserExtensionHost.TryDeleteTempImageIfSafe(imgCmd.OpenImagePath, tempRoot);
            Assert.False(File.Exists(imgCmd.OpenImagePath));

            // Manifest JSON contains the pinned extension ID and executable path.
            var manifest = BrowserExtensionHost.BuildManifestJson(@"C:\Apps\Glossa\Glossa.exe");
            using var manifestDoc = JsonDocument.Parse(manifest);
            Assert.Equal(BrowserExtensionHost.HostName, manifestDoc.RootElement.GetProperty("name").GetString());
            Assert.Equal(@"C:\Apps\Glossa\Glossa.exe", manifestDoc.RootElement.GetProperty("path").GetString());
            Assert.Equal("stdio", manifestDoc.RootElement.GetProperty("type").GetString());
            Assert.Equal(
                $"chrome-extension://{BrowserExtensionHost.DefaultExtensionId}/",
                manifestDoc.RootElement.GetProperty("allowed_origins")[0].GetString());
        }
        finally
        {
            if (Directory.Exists(tempRoot))
            {
                Directory.Delete(tempRoot, recursive: true);
            }
        }
    }

    [Fact]
    public void SingleInstanceCoordinator_ForwardsLongTranslateTextCommandOverMmf()
    {
        var prefix = $@"Local\Glossa.Test.Browser.{Guid.NewGuid():N}";
        SingleInstanceLaunchCommand? received = null;
        using var receivedEvent = new ManualResetEventSlim(false);

        using var primary = SingleInstanceCoordinator.Acquire(
            new CliOptions(),
            productionPrefix: prefix,
            onRemoteCommand: cmd =>
            {
                received = cmd;
                receivedEvent.Set();
            });

        Assert.True(primary.IsPrimaryInstance);
        Assert.True(SingleInstanceCoordinator.IsProductionInstanceRunning(prefix));

        var longText = new string('A', 12000);
        var sent = SingleInstanceCoordinator.TrySendCommandToRunningInstance(
            new SingleInstanceLaunchCommand(false, false, false, null, TranslateText: longText),
            prefix);
        Assert.True(sent);
        Assert.True(receivedEvent.Wait(TimeSpan.FromSeconds(3)));
        Assert.NotNull(received);
        Assert.Equal(longText, received!.TranslateText);
    }
}
