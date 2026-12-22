using System.Net;
using System.Text;
using System.Text.Json;
using Glossa.Core;
using Glossa.Engines;
using Xunit;

namespace Glossa.Engines.Tests;

public sealed class BatchStreamingEngineTests
{
    [Fact]
    public async Task GeminiAndOpenAi_StreamSingleRequestNdjsonBatch_AndProgressiveVision()
    {
        var secrets = new InMemorySecretStore();
        secrets.SetSecret(SecretKeys.GeminiKey, "gemini-test-key");
        secrets.SetSecret(SecretKeys.ApiKey, "openai-test-key");

        var geminiHttpCalls = 0;
        using var geminiClient = SafeHttp.CreateClient(new LocalStubHandler((_, _) =>
        {
            geminiHttpCalls++;
            var c1 = JsonSerializer.Serialize("{\"i\":0,\"t\":\"主页\"}\n");
            var c2 = JsonSerializer.Serialize("{\"i\":1,\"t\":\"关注\"}\n");
            var sse =
                $"data: {{\"candidates\":[{{\"content\":{{\"parts\":[{{\"text\":{c1}}}]}}}}]}}\n\n" +
                $"data: {{\"candidates\":[{{\"content\":{{\"parts\":[{{\"text\":{c2}}}]}},\"finishReason\":\"STOP\"}}]}}\n\n";
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent(sse, Encoding.UTF8, "text/event-stream"),
            });
        }));

        var gemini = new GeminiEngine(secrets, geminiClient, "gemini-4-neon");
        var batchReqs = new List<TranslationRequest>
        {
            new("Home", "en", "zh-Hans", false),
            new("Follow", "en", "zh-Hans", false),
        };

        var geminiAnswers = new List<ParagraphAnswer>();
        await foreach (var ans in gemini.TranslateBatchAsync(batchReqs))
        {
            geminiAnswers.Add(ans);
        }

        Assert.Equal(1, geminiHttpCalls);
        Assert.Equal(2, geminiAnswers.Count);
        Assert.Equal("主页", geminiAnswers[0].Text);
        Assert.Equal("关注", geminiAnswers[1].Text);

        var openAiHttpCalls = 0;
        using var openAiClient = SafeHttp.CreateClient(new LocalStubHandler((_, _) =>
        {
            openAiHttpCalls++;
            var p1 = JsonSerializer.Serialize("{\"paragraphs\":[{\"index\":0,\"source\":\"Home\",\"translation\":\"主页\"},");
            var p2 = JsonSerializer.Serialize("{\"index\":1,\"source\":\"Follow\",\"translation\":\"关注\"}]}");
            var sse =
                $"data: {{\"choices\":[{{\"delta\":{{\"content\":{p1}}},\"finish_reason\":null}}]}}\n\n" +
                $"data: {{\"choices\":[{{\"delta\":{{\"content\":{p2}}},\"finish_reason\":\"stop\"}}]}}\n\n" +
                "data: [DONE]\n\n";
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent(sse, Encoding.UTF8, "text/event-stream"),
            });
        }));

        var openAi = new OpenAiCompatibleEngine(
            new ApiKeyEngineSettings { BaseUrl = "https://api.openai.com/v1", Model = "gpt-6-luna" },
            secrets,
            openAiClient);

        var visionItems = new List<ImageParagraphTranslation>();
        await foreach (var item in openAi.StreamImageParagraphsAsync(
            new ImagePayload([0x89, 0x50, 0x4E, 0x47], "image/png", 640, 480),
            [
                new(0, "Home", new ScreenRect(10, 10, 80, 24), "zh-Hans"),
                new(1, "Follow", new ScreenRect(10, 50, 80, 24), "zh-Hans"),
            ]))
        {
            visionItems.Add(item);
        }

        Assert.Equal(1, openAiHttpCalls);
        Assert.Equal(2, visionItems.Count);
        Assert.Equal("主页", visionItems[0].TranslatedText);
        Assert.Equal("关注", visionItems[1].TranslatedText);
    }

    [Fact]
    public async Task GoogleCloudEngine_TranslateBatchAsync_SendsSingleMultiQueryPost()
    {
        var secrets = new InMemorySecretStore();
        secrets.SetSecret(SecretKeys.GoogleCloudKey, "gcloud-key");

        var httpCalls = 0;
        string? capturedBody = null;
        using var client = SafeHttp.CreateClient(new LocalStubHandler(async (req, ct) =>
        {
            httpCalls++;
            capturedBody = await req.Content!.ReadAsStringAsync(ct);
            const string json = """
            {"data":{"translations":[{"translatedText":"主页"},{"translatedText":"探索"},{"translatedText":"通知"}]}}
            """;
            return new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent(json, Encoding.UTF8, "application/json"),
            };
        }));

        var engine = new GoogleCloudEngine(secrets, client);
        var answers = new List<ParagraphAnswer>();
        await foreach (var ans in engine.TranslateBatchAsync([
            new("Home", "en", "zh-Hans", false),
            new("Explore", "en", "zh-Hans", false),
            new("Notifications", "en", "zh-Hans", false),
        ]))
        {
            answers.Add(ans);
        }

        Assert.Equal(1, httpCalls);
        Assert.Contains("\"Home\"", capturedBody, StringComparison.Ordinal);
        Assert.Contains("\"Notifications\"", capturedBody, StringComparison.Ordinal);
        Assert.Equal(["主页", "探索", "通知"], answers.Select(a => a.Text).ToArray());
    }

    private sealed class LocalStubHandler(
        Func<HttpRequestMessage, CancellationToken, Task<HttpResponseMessage>> handler) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
            handler(request, cancellationToken);
    }
}
