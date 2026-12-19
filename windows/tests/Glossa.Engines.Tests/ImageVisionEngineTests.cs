using System.Net;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Glossa.Core;
using Glossa.Engines;
using Xunit;

namespace Glossa.Engines.Tests;

public sealed class ImageVisionEngineTests
{
    [Fact]
    public void ImageVisionProtocol_NormalizesBoxes_ParsesFencedJson_AndPreservesUserEditedSource()
    {
        var inputs = new List<ImageParagraphInput>
        {
            new(0, "Yeah, the UL was copied.", new ScreenRect(100, 200, 400, 100), "zh-Hans", IsSourceCorrected: false),
            new(1, "Manual fixed line", new ScreenRect(100, 400, 400, 100), "zh-Hans", IsSourceCorrected: true),
        };

        var userPrompt = ImageVisionProtocol.BuildUserPrompt(inputs, 1000, 1000);
        Assert.Contains("[200,100,300,500]", userPrompt, StringComparison.Ordinal);
        Assert.Contains("\"userEdited\":true", userPrompt, StringComparison.Ordinal);

        var fenced = """
        ```json
        {
          "paragraphs": [
            { "index": 0, "source": "Yeah, the UI was copied.", "translation": "是的，UI 是复制的。" },
            { "index": 1, "source": "Model tried to overwrite", "translation": "手动修正的行" },
            { "index": 99, "source": "Ignored", "translation": "Ignored" }
          ]
        }
        ```
        """;

        var parsed = ImageVisionProtocol.ParseResponse(fenced, inputs);
        Assert.Equal(2, parsed.Count);
        Assert.Equal("Yeah, the UI was copied.", parsed[0].CorrectedSourceText);
        Assert.Equal("是的，UI 是复制的。", parsed[0].TranslatedText);
        Assert.Null(parsed[1].CorrectedSourceText);
        Assert.Equal("手动修正的行", parsed[1].TranslatedText);

        Assert.True(ImageVisionProtocol.IsLikelyVisionUnsupportedError(new EngineException(EngineErrorKind.Network, "HTTP 400")));
        Assert.True(ImageVisionProtocol.IsLikelyVisionUnsupportedError(new EngineException(EngineErrorKind.InvalidResponse, "rejected")));
        Assert.False(ImageVisionProtocol.IsLikelyVisionUnsupportedError(new EngineException(EngineErrorKind.Unauthorized, "401")));
        Assert.False(ImageVisionProtocol.IsLikelyVisionUnsupportedError(new EngineException(EngineErrorKind.RateLimited, "429")));
    }

    [Fact]
    public void ModelCatalog_SupportsImageInput_DistinguishesVisionAndTextOnlyEngines()
    {
        Assert.False(ModelCatalog.SupportsImageInput(EngineKind.OnDevice));
        Assert.False(ModelCatalog.SupportsImageInput(EngineKind.GoogleCloud));
        Assert.True(ModelCatalog.SupportsImageInput(EngineKind.Gemini, "gemini-3.5-flash-lite"));
        Assert.True(ModelCatalog.SupportsImageInput(EngineKind.ChatGpt, ""));
        Assert.True(ModelCatalog.SupportsImageInput(EngineKind.ClaudeCode, "haiku"));

        Assert.True(ModelCatalog.SupportsImageInput(EngineKind.ApiKey, "gpt-6-luna", "https://api.openai.com/v1"));
        Assert.False(ModelCatalog.SupportsImageInput(EngineKind.ApiKey, "deepseek-flash", "https://api.deepseek.com"));
        Assert.False(ModelCatalog.SupportsImageInput(EngineKind.ApiKey, "qwen3:4b", "http://localhost:11434/v1"));
        Assert.True(ModelCatalog.SupportsImageInput(EngineKind.ApiKey, "qwen2.5-vl:7b", "http://localhost:11434/v1"));
    }

    [Fact]
    public async Task AllAiEngines_BuildExpectedMultimodalPayloads_AndParseVisionSseResponses()
    {
        var payload = new ImagePayload([0x89, 0x50, 0x4E, 0x47], "image/png", 800, 600);
        var paragraphs = new List<ImageParagraphInput>
        {
            new(0, "UL was copied", new ScreenRect(10, 20, 200, 40), "zh-Hans"),
        };

        var expectedBase64 = Convert.ToBase64String(payload.Bytes);

        // 1. Gemini payload + SSE roundtrip
        var secrets = new InMemorySecretStore();
        secrets.SetSecret(SecretKeys.GeminiKey, "gemini-vision-key");
        string? geminiCapturedBody = null;
        using var geminiClient = SafeHttp.CreateClient(new TestStubHandler(async (req, ct) =>
        {
            geminiCapturedBody = await req.Content!.ReadAsStringAsync(ct);
            var jsonPayload = JsonSerializer.Serialize("""{"paragraphs":[{"index":0,"source":"UI was copied","translation":"UI 是复制的"}]}""");
            var sse = $"data: {{\"candidates\":[{{\"content\":{{\"parts\":[{{\"text\":{jsonPayload}}}]}},\"finishReason\":\"STOP\"}}]}}\n\n";
            return new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent(sse, Encoding.UTF8, "text/event-stream"),
            };
        }));

        var gemini = new GeminiEngine(secrets, geminiClient, "gemini-4-neon");
        Assert.True(gemini.SupportsImageInput);
        var geminiResults = await gemini.TranslateImageParagraphsAsync(payload, paragraphs);
        Assert.Single(geminiResults);
        Assert.Equal("UI was copied", geminiResults[0].CorrectedSourceText);
        Assert.Equal("UI 是复制的", geminiResults[0].TranslatedText);
        using (var doc = JsonDocument.Parse(geminiCapturedBody!))
        {
            var inlineData = doc.RootElement.GetProperty("contents")[0].GetProperty("parts")[0].GetProperty("inlineData");
            Assert.Equal("image/png", inlineData.GetProperty("mimeType").GetString());
            Assert.Equal(expectedBase64, inlineData.GetProperty("data").GetString());
        }

        // 2. OpenAI-compatible payload + SSE roundtrip
        secrets.SetSecret(SecretKeys.ApiKey, "openai-vision-key");
        string? openAiCapturedBody = null;
        using var openAiClient = SafeHttp.CreateClient(new TestStubHandler(async (req, ct) =>
        {
            openAiCapturedBody = await req.Content!.ReadAsStringAsync(ct);
            var jsonPayload = JsonSerializer.Serialize("""{"paragraphs":[{"index":0,"source":"UI was copied","translation":"UI 是复制的"}]}""");
            var sse = $"data: {{\"choices\":[{{\"delta\":{{\"content\":{jsonPayload}}},\"finish_reason\":null}}]}}\n\ndata: {{\"choices\":[{{\"delta\":{{}},\"finish_reason\":\"stop\"}}]}}\n\ndata: [DONE]\n\n";
            return new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent(sse, Encoding.UTF8, "text/event-stream"),
            };
        }));

        var openAi = new OpenAiCompatibleEngine(
            new ApiKeyEngineSettings { BaseUrl = "https://api.openai.com/v1", Model = "gpt-6-luna" },
            secrets,
            openAiClient);
        Assert.True(openAi.SupportsImageInput);
        var openAiResults = await openAi.TranslateImageParagraphsAsync(payload, paragraphs);
        Assert.Single(openAiResults);
        Assert.Equal("UI 是复制的", openAiResults[0].TranslatedText);
        using (var doc = JsonDocument.Parse(openAiCapturedBody!))
        {
            var imgPart = doc.RootElement.GetProperty("messages")[1].GetProperty("content")[0];
            Assert.Equal("image_url", imgPart.GetProperty("type").GetString());
            Assert.Equal($"data:image/png;base64,{expectedBase64}", imgPart.GetProperty("image_url").GetProperty("url").GetString());
        }

        // 3. ChatGPT Responses API multimodal payload schema
        var chatGptBody = ChatGptEngine.BuildImageRequestBody("gpt-6-luna", payload, paragraphs);
        var chatGptInputContent = chatGptBody["input"]![0]!["content"]!.AsArray();
        Assert.Equal("input_image", chatGptInputContent[0]!["type"]!.GetValue<string>());
        Assert.Equal($"data:image/png;base64,{expectedBase64}", chatGptInputContent[0]!["image_url"]!.GetValue<string>());
        Assert.Equal("input_text", chatGptInputContent[1]!["type"]!.GetValue<string>());

        // 4. Claude Code stream-json multimodal content blocks schema
        var claudeBlocks = ClaudeCodeEngine.BuildImageContentBlocks(payload, paragraphs);
        Assert.Equal("image", claudeBlocks[0]!["type"]!.GetValue<string>());
        Assert.Equal("base64", claudeBlocks[0]!["source"]!["type"]!.GetValue<string>());
        Assert.Equal("image/png", claudeBlocks[0]!["source"]!["media_type"]!.GetValue<string>());
        Assert.Equal(expectedBase64, claudeBlocks[0]!["source"]!["data"]!.GetValue<string>());
        Assert.Equal("text", claudeBlocks[1]!["type"]!.GetValue<string>());
    }

    private sealed class TestStubHandler(Func<HttpRequestMessage, CancellationToken, Task<HttpResponseMessage>> handler) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
            handler(request, cancellationToken);
    }
}
