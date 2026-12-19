using System.Net;
using System.Text;
using System.Text.Json;
using Glossa.Core;
using Glossa.Core.Generated;
using Glossa.Engines;
using Xunit;

namespace Glossa.Engines.Tests;

public sealed class ModelSelectionTests
{
    [Fact]
    public void ModelCatalog_ResolvesThinkingModesNormalizationAndTextFiltering()
    {
        Assert.Equal(GeminiThinkingMode.LevelMinimal, ModelCatalog.ResolveGeminiThinkingMode(""));
        Assert.Equal(GeminiThinkingMode.LevelMinimal, ModelCatalog.ResolveGeminiThinkingMode("gemini-3.5-flash-lite"));
        Assert.Equal(GeminiThinkingMode.LevelMinimal, ModelCatalog.ResolveGeminiThinkingMode("gemini-helium"));
        Assert.Equal(GeminiThinkingMode.LevelMinimal, ModelCatalog.ResolveGeminiThinkingMode("models/gemini-helium"));
        Assert.Equal(GeminiThinkingMode.LevelLow, ModelCatalog.ResolveGeminiThinkingMode("gemini-4-hydrogen"));
        Assert.Equal(GeminiThinkingMode.LevelLow, ModelCatalog.ResolveGeminiThinkingMode("gemini-4-neon"));
        Assert.Equal(GeminiThinkingMode.LevelLow, ModelCatalog.ResolveGeminiThinkingMode("gemini-4-carbon"));
        Assert.Equal(GeminiThinkingMode.LevelLow, ModelCatalog.ResolveGeminiThinkingMode("gemini-3.8-flash"));
        Assert.Equal(GeminiThinkingMode.BudgetZero, ModelCatalog.ResolveGeminiThinkingMode("gemini-2.5-flash-lite"));
        Assert.Equal(GeminiThinkingMode.Omit, ModelCatalog.ResolveGeminiThinkingMode("gemini-custom-preview"));

        Assert.True(ModelCatalog.TryNormalizeGeminiModelId("", out var defaultId));
        Assert.Equal(EngineDefaults.GeminiModel, defaultId);
        Assert.True(ModelCatalog.TryNormalizeGeminiModelId("  models/gemini-helium  ", out var stripped));
        Assert.Equal("gemini-helium", stripped);

        foreach (var bad in new[] { "../other", "gemini?alt=sse", "gemini#frag", "bad/model", "bad model", "foo:generateContent" })
        {
            Assert.False(ModelCatalog.TryNormalizeGeminiModelId(bad, out _));
        }

        foreach (var good in new[] { "gemini-3.5-flash-lite", "gemini-helium", "gemini-4-neon", "gpt-6-luna", "claude-haiku-5-5", "deepseek-flash", "qwen3:0.6b" })
        {
            Assert.True(ModelCatalog.IsSupportedTextModelId(good), $"Expected {good} to be allowed");
        }

        foreach (var excluded in new[] { "text-embedding-004", "whisper-1", "tts-1-hd", "dall-e-3", "imagen-3.0-generate", "veo-2.0", "gemini-2.5-flash-native-audio", "babbage-002", "rerank-english-v3" })
        {
            Assert.False(ModelCatalog.IsSupportedTextModelId(excluded), $"Expected {excluded} to be excluded");
        }
    }

    [Fact]
    public void LegacySettingsJson_WithoutGeminiModel_DefaultsToFastestGemini()
    {
        var legacyJson = """{"engines":{"preferred":"gemini","chatGPTModel":"","claudeCodeModel":"haiku"}}""";
        var loaded = Settings.FromJson(legacyJson);
        Assert.Equal(EngineKind.Gemini, loaded.Engines.Preferred);
        Assert.Equal(string.Empty, loaded.Engines.GeminiModel);
        Assert.Equal("gemini-3.5-flash-lite", ModelCatalog.ResolveGeminiModelId(loaded.Engines.GeminiModel));
    }

    [Fact]
    public async Task GeminiEngine_UsesSelectedModelEndpointAndThinkingConfig()
    {
        var secrets = new InMemorySecretStore();
        secrets.SetSecret(SecretKeys.GeminiKey, "test-gemini-key");

        Uri? capturedUri = null;
        string? capturedBody = null;
        string? capturedHeaderKey = null;

        using var client = SafeHttp.CreateClient(new TestStubHandler(async (req, ct) =>
        {
            capturedUri = req.RequestUri;
            capturedHeaderKey = req.Headers.GetValues("x-goog-api-key").Single();
            capturedBody = await req.Content!.ReadAsStringAsync(ct);
            var sse = "data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"你好\"}]},\"finishReason\":\"STOP\"}]}\n\n";
            return new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent(sse, Encoding.UTF8, "text/event-stream"),
            };
        }));

        var heliumEngine = new GeminiEngine(secrets, client, "gemini-helium");
        var outHelium = new List<string>();
        await foreach (var piece in heliumEngine.TranslateAsync(new TranslationRequest("Hello", TargetLanguage: "zh-Hans")))
        {
            outHelium.Add(piece);
        }

        Assert.Equal(["你好"], outHelium);
        Assert.Equal("https://generativelanguage.googleapis.com/v1beta/models/gemini-helium:streamGenerateContent?alt=sse", capturedUri!.AbsoluteUri);
        Assert.Equal("test-gemini-key", capturedHeaderKey);
        using (var doc = JsonDocument.Parse(capturedBody!))
        {
            Assert.Equal("MINIMAL", doc.RootElement.GetProperty("generationConfig").GetProperty("thinkingConfig").GetProperty("thinkingLevel").GetString());
        }

        var neonBody = GeminiEngine.BuildRequestBody(new TranslationRequest("Hello"), "gemini-4-neon");
        Assert.Equal("LOW", neonBody["generationConfig"]?["thinkingConfig"]?["thinkingLevel"]?.GetValue<string>());

        var customBody = GeminiEngine.BuildRequestBody(new TranslationRequest("Hello"), "custom-future-model");
        Assert.Null(customBody["generationConfig"]?["thinkingConfig"]);
    }

    [Fact]
    public async Task GeminiAndOpenAi_FetchAvailableModels_FilterNonTextModels()
    {
        var secrets = new InMemorySecretStore();
        secrets.SetSecret(SecretKeys.GeminiKey, "gemini-key-1");
        secrets.SetSecret(SecretKeys.ApiKey, "openai-key-1");

        using var geminiClient = SafeHttp.CreateClient(new TestStubHandler((req, _) =>
        {
            Assert.Equal(HttpMethod.Get, req.Method);
            Assert.Equal("gemini-key-1", req.Headers.GetValues("x-goog-api-key").Single());
            Assert.DoesNotContain("gemini-key-1", req.RequestUri!.AbsoluteUri, StringComparison.Ordinal);
            var json = """
            {
              "models": [
                { "name": "models/gemini-3.5-flash-lite", "supportedGenerationMethods": ["generateContent"] },
                { "name": "models/gemini-helium", "supportedGenerationMethods": ["generateContent", "countTokens"] },
                { "name": "models/text-embedding-004", "supportedGenerationMethods": ["embedContent"] },
                { "name": "models/gemini-2.5-flash-native-audio", "supportedGenerationMethods": ["generateContent"] },
                { "name": "models/imagen-3.0-generate", "supportedGenerationMethods": ["generateContent"] }
              ]
            }
            """;
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent(json, Encoding.UTF8, "application/json"),
            });
        }));

        var geminiModels = await GeminiEngine.FetchAvailableModelsAsync(secrets, geminiClient);
        Assert.Equal(["gemini-3.5-flash-lite", "gemini-helium"], geminiModels);

        using var openAiClient = SafeHttp.CreateClient(new TestStubHandler((req, _) =>
        {
            Assert.Equal(HttpMethod.Get, req.Method);
            Assert.Equal("https://api.openai.com/v1/models", req.RequestUri!.AbsoluteUri);
            Assert.Equal("Bearer", req.Headers.Authorization?.Scheme);
            Assert.Equal("openai-key-1", req.Headers.Authorization?.Parameter);
            var json = """
            {
              "object": "list",
              "data": [
                { "id": "gpt-6-luna" },
                { "id": "text-embedding-3-small" },
                { "id": "whisper-1" },
                { "id": "tts-1" },
                { "id": "gpt-6.2-sol" }
              ]
            }
            """;
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent(json, Encoding.UTF8, "application/json"),
            });
        }));

        var openAiModels = await OpenAiCompatibleEngine.FetchAvailableModelsAsync("https://api.openai.com/v1", secrets, openAiClient);
        Assert.Equal(["gpt-6-luna", "gpt-6.2-sol"], openAiModels);

        var geminiShimHelium = OpenAiCompatibleEngine.BuildRequestBody(
            new Uri("https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"),
            "gemini-helium",
            new TranslationRequest("Hello"));
        Assert.Equal("minimal", geminiShimHelium["reasoning_effort"]?.GetValue<string>());

        var geminiShimCarbon = OpenAiCompatibleEngine.BuildRequestBody(
            new Uri("https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"),
            "gemini-4-carbon",
            new TranslationRequest("Hello"));
        Assert.Equal("low", geminiShimCarbon["reasoning_effort"]?.GetValue<string>());
    }

    private sealed class TestStubHandler(Func<HttpRequestMessage, CancellationToken, Task<HttpResponseMessage>> handler) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
            handler(request, cancellationToken);
    }
}
