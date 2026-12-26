using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Glossa.Core;
using Glossa.Core.Generated;
using Glossa.Engines;
using Xunit;
using Xunit.Abstractions;

namespace Glossa.Engines.Tests;

public sealed class EnginesAndSecurityTests(ITestOutputHelper testOutput)
{
    private sealed class StubHttpHandler(Func<HttpRequestMessage, CancellationToken, Task<HttpResponseMessage>> responder)
        : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
            responder(request, cancellationToken);
    }

    private sealed class SlowChunkStream(IReadOnlyList<byte[]> chunks) : Stream
    {
        private int _chunkIndex;
        private int _offsetInChunk;

        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();

        public override int Read(byte[] buffer, int offset, int count) =>
            ReadAsync(buffer.AsMemory(offset, count)).AsTask().GetAwaiter().GetResult();

        public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (_chunkIndex >= chunks.Count)
            {
                return ValueTask.FromResult(0);
            }

            var current = chunks[_chunkIndex];
            var available = current.Length - _offsetInChunk;
            var toCopy = Math.Min(buffer.Length, available);
            current.AsMemory(_offsetInChunk, toCopy).CopyTo(buffer);
            _offsetInChunk += toCopy;
            if (_offsetInChunk >= current.Length)
            {
                _chunkIndex++;
                _offsetInChunk = 0;
            }
            return ValueTask.FromResult(toCopy);
        }
    }

    [Theory]
    [InlineData("book", "我先读书再预订。", 0.30, "书")]
    [InlineData("book", "我先读书再预订。", 0.86, "预订")]
    [InlineData("book", "我预订了这本书。", 0.79, "书")]
    [InlineData("window", "我想坐在窗边。", 0.6, "窗边")]
    [InlineData("浏览器", "Open the browser settings.", 0.55, "browser")]
    public void WordMeaningTracksTheOccurrenceAcrossSynonyms(string word, string translation, double position, string expected)
    {
        var range = OnDeviceTranslationEngine.TryAlignWordInTranslation(word, translation, position);
        Assert.NotNull(range);
        Assert.Equal(expected, translation.Substring(range.Value.Start, range.Value.Length));
    }

    [Fact]
    public void DpapiSecretStore_EncryptsOnDisk_RoundTrips_AndRejectsWrongEntropy()
    {
        var tempDir = Path.Combine(Path.GetTempPath(), $"glossa-dpapi-test-{Guid.NewGuid():N}");
        var secretFile = Path.Combine(tempDir, "secrets.dat");
        try
        {
            var store = new DpapiSecretStore(secretFile);
            Assert.Null(store.GetSecret(SecretKeys.GeminiKey));

            const string sampleSecret = "AIzaSyTestSecretKeyValue_DoNotStorePlaintext_9912";
            store.SetSecret(SecretKeys.GeminiKey, $"  {sampleSecret}\r\n");
            store.SetSecret(SecretKeys.ApiKey, "sk-test-openai-key");

            Assert.True(File.Exists(secretFile));
            var rawBytes = File.ReadAllBytes(secretFile);
            var rawAscii = Encoding.UTF8.GetString(rawBytes);

            Assert.DoesNotContain(sampleSecret, rawAscii, StringComparison.Ordinal);
            Assert.DoesNotContain("sk-test-openai-key", rawAscii, StringComparison.Ordinal);
            Assert.DoesNotContain(SecretKeys.GeminiKey, rawAscii, StringComparison.Ordinal);

            var reopened = new DpapiSecretStore(secretFile);
            Assert.Equal(sampleSecret, reopened.GetSecret(SecretKeys.GeminiKey));
            Assert.Equal("sk-test-openai-key", reopened.GetSecret(SecretKeys.ApiKey));

            reopened.DeleteSecret(SecretKeys.GeminiKey);
            Assert.Null(reopened.GetSecret(SecretKeys.GeminiKey));
            Assert.Equal("sk-test-openai-key", reopened.GetSecret(SecretKeys.ApiKey));

            var wrongEntropyStore = new DpapiSecretStore(secretFile, Encoding.UTF8.GetBytes("wrong-entropy"));
            var ex = Assert.Throws<EngineException>(() => wrongEntropyStore.GetSecret(SecretKeys.ApiKey));
            Assert.Equal(EngineErrorKind.NotConfigured, ex.Kind);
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
    public async Task GeminiEngine_UsesHeaderNeverUrl_SkipsThoughts_AndValidatesKeyBeforeNetwork()
    {
        var secrets = new InMemorySecretStore();
        secrets.SetSecret(SecretKeys.ApiKey, "custom-key");
        secrets.SetSecret(SecretKeys.GoogleCloudKey, "cloud-key");

        var networkHitCount = 0;
        using var client = SafeHttp.CreateClient(new StubHttpHandler((req, _) =>
        {
            Interlocked.Increment(ref networkHitCount);
            Assert.Equal(HttpMethod.Post, req.Method);
            Assert.Equal(EngineDefaults.GeminiEndpoint, req.RequestUri!.AbsoluteUri);
            Assert.DoesNotContain("dedicated-gemini-key", req.RequestUri.AbsoluteUri, StringComparison.Ordinal);
            Assert.Null(req.Headers.Authorization);
            Assert.Equal("dedicated-gemini-key", req.Headers.GetValues("x-goog-api-key").Single());
            Assert.Equal("text/event-stream", req.Headers.GetValues("Accept").Single());

            var sse =
                "data: {\"usageMetadata\":{\"promptTokenCount\":20}}\r\n\r\n" +
                "data: {\"candidates\":[{\"index\":0,\"content\":{\"parts\":[{\"text\":\"hidden\",\"thought\":true},{\"text\":\"打\"},{\"text\":\"开\"}]}}]}\r\n\r\n" +
                "data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\" 42\"}]},\"finishReason\":\"STOP\"}]}\r\n\r\n";

            var byteChunks = Encoding.UTF8.GetBytes(sse).Select(b => new[] { b }).ToList();
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StreamContent(new SlowChunkStream(byteChunks)),
            });
        }));

        var engine = new GeminiEngine(secrets, client);
        Assert.False(engine.IsConfigured);

        foreach (var badKey in new[] { "", "   ", "key with spaces", "line1\nline2", new string('k', 513) })
        {
            Assert.False(SecretKeys.IsValidGeminiKey(badKey));
        }

        var unconfiguredEx = await Assert.ThrowsAsync<EngineException>(async () =>
        {
            await foreach (var _ in engine.TranslateAsync(new TranslationRequest("Open 42")))
            {
            }
        });
        Assert.Equal(EngineErrorKind.NotConfigured, unconfiguredEx.Kind);
        Assert.Equal(0, networkHitCount);

        secrets.SetSecret(SecretKeys.GeminiKey, "  dedicated-gemini-key\n");
        Assert.True(engine.IsConfigured);

        var pieces = new List<string>();
        await foreach (var p in engine.TranslateAsync(new TranslationRequest("Open 42", TargetLanguage: "zh-Hans")))
        {
            pieces.Add(p);
        }

        Assert.Equal(["打开", " 42"], pieces);
        Assert.Equal(1, networkHitCount);
    }

    [Fact]
    public async Task GoogleCloud_And_OpenAiCompatible_HandleEntitiesHostOptionsAndNoRedirect()
    {
        Assert.False(SafeHttp.CreateNoRedirectHandler().AllowAutoRedirect);

        Assert.Equal("A &amp; B &lt;3&gt; &quot;hi&quot; &#39;ok&#39;", GoogleCloudEngine.EscapeHtml("A & B <3> \"hi\" 'ok'"));
        var googleJson = Encoding.UTF8.GetBytes("{\"data\":{\"translations\":[{\"translatedText\":\"Tom &amp; Jerry &#39;2026&#39; &#x4E2D;\"}]}}");
        Assert.Equal("Tom & Jerry '2026' 中", GoogleCloudEngine.ParseResponse(googleJson));

        var req = new TranslationRequest("Hello");
        var openAiBody = OpenAiCompatibleEngine.BuildRequestBody(new Uri("https://api.openai.com/v1/chat/completions"), "gpt-6-luna", req);
        Assert.Equal("none", openAiBody["reasoning_effort"]?.GetValue<string>());

        var anthropicBody = OpenAiCompatibleEngine.BuildRequestBody(new Uri("https://api.anthropic.com/v1/chat/completions"), "claude-haiku-5-5", req);
        Assert.False(anthropicBody.ContainsKey("temperature"));

        var deepSeekBody = OpenAiCompatibleEngine.BuildRequestBody(new Uri("https://api.deepseek.com/chat/completions"), "deepseek-flash", req);
        Assert.Equal("disabled", deepSeekBody["thinking"]?["type"]?.GetValue<string>());

        var secrets = new InMemorySecretStore();
        using var redirectClient = SafeHttp.CreateClient(new StubHttpHandler((_, _) =>
            Task.FromResult(new HttpResponseMessage(HttpStatusCode.Redirect))));
        var localOllama = new OpenAiCompatibleEngine(
            new ApiKeyEngineSettings { BaseUrl = "http://localhost:11434/v1", Model = "qwen3:0.6b" },
            secrets,
            redirectClient);
        Assert.True(localOllama.IsConfigured);

        var redirEx = await Assert.ThrowsAsync<EngineException>(async () =>
        {
            await foreach (var _ in localOllama.TranslateAsync(req))
            {
            }
        });
        Assert.Equal(EngineErrorKind.Network, redirEx.Kind);
    }

    [Fact]
    public async Task OAuthPkce_JwtValidation_AccountService_And_MultibyteResponsesStream_AllPass()
    {
        // WHY: Use the independent PKCE challenge vector in RFC 7636 appendix B.
        const string rfcVerifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk";
        Assert.Equal("E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", OAuthPkce.ComputeS256Challenge(rfcVerifier));
        Assert.Equal(43, OAuthPkce.ComputeS256Challenge(OAuthPkce.GenerateRandomToken()).Length);

        using var rsa = RSA.Create(2048);
        var rsaParams = rsa.ExportParameters(includePrivateParameters: false);
        var jwksJson = new JsonObject
        {
            ["keys"] = new JsonArray
            {
                new JsonObject
                {
                    ["kty"] = "RSA",
                    ["kid"] = "test-kid",
                    ["alg"] = "RS256",
                    ["use"] = "sig",
                    ["n"] = OAuthPkce.Base64UrlEncode(rsaParams.Modulus!),
                    ["e"] = OAuthPkce.Base64UrlEncode(rsaParams.Exponent!),
                },
            },
        }.ToJsonString();

        string? capturedNonce = null;
        var authCalls = new List<Dictionary<string, string>>();
        var revoked = false;
        var damageJwtSignature = false;
        var modelCatalogFetches = 0;
        var largeAnswer = string.Concat(Enumerable.Repeat("字🙂", 600));

        var fakeBrowser = new FakeBrowserAuthorizer(parameters =>
        {
            capturedNonce = parameters["nonce"];
            authCalls.Add(new Dictionary<string, string>(parameters));
            Assert.Equal("S256", parameters["code_challenge_method"]);
            Assert.Equal(43, parameters["code_challenge"].Length);
            const string redirect = "http://127.0.0.1:54321/auth/callback";
            return (new Uri($"{redirect}?code=auth-code-1&state={parameters["state"]}&client_id=oaiapp_win_test"), redirect);
        });

        using var httpClient = SafeHttp.CreateClient(new StubHttpHandler((req, _) =>
        {
            var path = req.RequestUri!.AbsolutePath;
            switch (path)
            {
                case "/.well-known/jwks.json":
                    return Task.FromResult(JsonResponse(jwksJson));

                case "/.well-known/openid-configuration":
                    return Task.FromResult(JsonResponse("{\"revocation_endpoint\":\"https://auth.openai.com/api/accounts/oauth/revoke\"}"));

                case "/api/accounts/oauth/revoke":
                    revoked = true;
                    return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK));

                case "/api/accounts/oauth/token":
                {
                    var headerB64 = OAuthPkce.Base64UrlEncode(Encoding.UTF8.GetBytes("{\"alg\":\"RS256\",\"kid\":\"test-kid\"}"));
                    var nowSec = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                    var claimsJson = new JsonObject
                    {
                        ["iss"] = "https://auth.openai.com",
                        ["aud"] = "oaiapp_win_test",
                        ["sub"] = "user-subject-123",
                        ["nonce"] = capturedNonce,
                        ["exp"] = nowSec + 3600,
                        ["iat"] = nowSec,
                    }.ToJsonString();
                    var payloadB64 = OAuthPkce.Base64UrlEncode(Encoding.UTF8.GetBytes(claimsJson));
                    var signingInput = Encoding.UTF8.GetBytes($"{headerB64}.{payloadB64}");
                    var sig = rsa.SignData(signingInput, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
                    if (damageJwtSignature)
                    {
                        sig[0] ^= 0xFF;
                    }

                    var idToken = $"{headerB64}.{payloadB64}.{OAuthPkce.Base64UrlEncode(sig)}";
                    var tokenReply = new JsonObject
                    {
                        ["access_token"] = "access-tok-1",
                        ["refresh_token"] = "refresh-tok-1",
                        ["id_token"] = idToken,
                        ["token_type"] = "Bearer",
                        ["expires_in"] = 3600,
                        ["scope"] = "resource.invoke chatgpt.tokens.use.direct offline_access",
                    }.ToJsonString();
                    return Task.FromResult(JsonResponse(tokenReply));
                }

                case "/v1/models":
                    Interlocked.Increment(ref modelCatalogFetches);
                    return Task.FromResult(JsonResponse("{\"data\":[{\"id\":\"gpt-6-luna\"}]}"));

                case "/v1/responses":
                {
                    var sse = $"data: {{\"type\":\"response.output_text.delta\",\"delta\":\"{largeAnswer}\"}}\r\n\r\ndata: {{\"type\":\"response.completed\"}}\r\n\r\n";
                    var bytes = Encoding.UTF8.GetBytes(sse);
                    // WHY: A provider may split one UTF-8 scalar across network reads.
                    var split = 121;
                    var stream = new SlowChunkStream([bytes[..split], bytes[split..]]);
                    return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
                    {
                        Content = new StreamContent(stream),
                    });
                }

                default:
                    return Task.FromResult(new HttpResponseMessage(HttpStatusCode.NotFound));
            }
        }));

        var secrets = new InMemorySecretStore();
        var account = new ChatGptAccountService(secrets, httpClient, fakeBrowser);

        damageJwtSignature = true;
        var badJwtEx = await Assert.ThrowsAsync<EngineException>(() => account.SignInAsync());
        Assert.Equal(EngineErrorKind.Unauthorized, badJwtEx.Kind);
        Assert.False(account.IsSignedIn);
        Assert.True(revoked);

        revoked = false;
        damageJwtSignature = false;
        await account.SignInAsync();
        Assert.True(account.IsSignedIn);

        var chatEngine = new ChatGptEngine(account, httpClient: httpClient);
        var sb1 = new StringBuilder();
        await foreach (var p in chatEngine.TranslateAsync(new TranslationRequest("Hello")))
        {
            sb1.Append(p);
        }
        Assert.Equal(largeAnswer, sb1.ToString());

        var sb2 = new StringBuilder();
        await foreach (var p in chatEngine.TranslateAsync(new TranslationRequest("Again")))
        {
            sb2.Append(p);
        }
        Assert.Equal(1, modelCatalogFetches);

        await account.SignOutAsync();
        Assert.False(account.IsSignedIn);
        Assert.True(revoked);

        await account.SignInAsync();
        Assert.Equal("dynamic_agent_client", authCalls[1]["client_id"]);
        Assert.Equal("oaiapp_win_test", authCalls[2]["client_id"]);
        Assert.Equal(authCalls[1]["ext_agent_host_id"], authCalls[2]["ext_agent_host_id"]);
    }

    [Fact]
    public async Task ClaudeCodeEngine_SerializesTurns_VerifiesClearSession_AndSanitizesStderr()
    {
        var diag = Win32ClaudeProcess.SafeDiagnostic("Error: 'node' is not recognized while processing private-secret-sentence");
        Assert.DoesNotContain("private-secret-sentence", diag, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("Node.js", diag, StringComparison.Ordinal);

        // WHY: The translation subprocess must not use tools or persist sessions.
        var args = ClaudeCodeEngine.BuildCliArguments("haiku");
        Assert.Contains("--input-format", args);
        Assert.Contains("stream-json", args);
        Assert.Contains("--no-session-persistence", args);
        Assert.Contains("--strict-mcp-config", args);

        var tempFakeBin = Path.Combine(Path.GetTempPath(), $"fake-claude-{Guid.NewGuid():N}.exe");
        await File.WriteAllBytesAsync(tempFakeBin, [0x4D, 0x5A]);
        try
        {
            var launcher = new FakeClaudeLauncher();
            var settings = new EngineSettings
            {
                ClaudeCodePath = tempFakeBin,
                ClaudeCodeModel = "haiku",
            };

            using var engine = new ClaudeCodeEngine(settings, launcher, requestLimit: 20);
            Assert.True(engine.IsConfigured);

            var pieces = new List<string>();
            await foreach (var p in engine.TranslateAsync(new TranslationRequest("The meeting starts at 9:30.")))
            {
                pieces.Add(p);
            }

            Assert.Equal(["会议在 ", "9:30 开始。"], pieces);
            Assert.Equal(1, launcher.LaunchCount);
            Assert.Equal(2, launcher.LastProcess!.SentPrompts.Count);
            Assert.Contains("The meeting starts at 9:30.", launcher.LastProcess.SentPrompts[0], StringComparison.Ordinal);
            Assert.Contains("\"/clear\"", launcher.LastProcess.SentPrompts[1], StringComparison.Ordinal);
        }
        finally
        {
            if (File.Exists(tempFakeBin))
            {
                File.Delete(tempFakeBin);
            }
        }
    }

    [Fact]
    public async Task OnDeviceEngine_ReportsLanguagePackMissingWhenUninstalled_AndTranslatesWithManifestOrStubs()
    {
        var tempModelsDir = Path.Combine(Path.GetTempPath(), $"glossa-bergamot-test-{Guid.NewGuid():N}");
        try
        {
            var packMgr = new BergamotPackManager(tempModelsDir);
            var unconfigured = new OnDeviceTranslationEngine(packMgr, useStubs: false);
            Assert.False(unconfigured.IsConfigured);

            var missingEx = await Assert.ThrowsAsync<EngineException>(async () =>
            {
                await foreach (var _ in unconfigured.TranslateAsync(new TranslationRequest("hover", "en", "zh-Hans")))
                {
                }
            });
            Assert.Equal(EngineErrorKind.LanguagePackMissing, missingEx.Kind);
            Assert.Equal("en", missingEx.MissingSourceLanguage);
            Assert.Equal("zh-Hans", missingEx.MissingTargetLanguage);

            var enZhDir = packMgr.GetPairDirectory("en-zh");
            var zhEnDir = packMgr.GetPairDirectory("zh-en");
            Directory.CreateDirectory(enZhDir);
            Directory.CreateDirectory(zhEnDir);
            await File.WriteAllTextAsync(
                Path.Combine(enZhDir, "manifest.json"),
                "{\"pairId\":\"en-zh\",\"source\":\"en\",\"target\":\"zh-Hans\",\"phrases\":{\"Custom phrase\":\"自定义短语\",\"Home\":\"首页\"}}");
            await File.WriteAllTextAsync(
                Path.Combine(zhEnDir, "manifest.json"),
                "{\"pairId\":\"zh-en\",\"source\":\"zh-Hans\",\"target\":\"en\"}");

            Assert.True(packMgr.GetStatus().IsReady);
            Assert.True(unconfigured.IsConfigured);

            var answer = await unconfigured.TranslateWithAlignmentAsync(new TranslationRequest("Custom phrase", "en", "zh-Hans"));
            Assert.Equal("自定义短语", answer.Text);
            async Task<string> Lookup(string term) =>
                (await unconfigured.TranslateWithAlignmentAsync(new TranslationRequest(term, "en", "zh-Hans", true))).Text;
            Assert.Equal("首页", await Lookup("Home"));
            Assert.Equal("会员", await Lookup("Premium"));
            Assert.Equal("显示更多", await Lookup("Show more"));
            Assert.Equal("合并请求", await Lookup("Pull requests"));
            Assert.Equal("靠窗座位", await Lookup("Window seat"));
            Assert.Equal("推送通知", await Lookup("Push notifications"));
            Assert.Contains("预订", await Lookup("book"));

            var aligned = await unconfigured.TranslateWithAlignmentAsync(new TranslationRequest("Can I book a window seat?", "en", "zh-Hans"));
            Assert.Equal("我可以预订靠窗的座位吗？", aligned.Text);
            Assert.NotNull(aligned.Alignment);
            Assert.True(aligned.Alignment.ContainsKey((6, 4)));
        }
        finally
        {
            if (Directory.Exists(tempModelsDir))
            {
                Directory.Delete(tempModelsDir, recursive: true);
            }
        }
    }

    [Fact]
    public async Task EngineTrialRunner_MeasuresTtftAndTotalMs_BypassesCache_AndEnforces15sTimeoutWithoutFallback()
    {
        var runner = new EngineTrialRunner(firstPieceTimeout: TimeSpan.FromMilliseconds(120));
        var stubProvider = new StubEngineProvider();
        var settings = new EngineSettings();
        var progressEvents = new List<EngineTrialProgress>();
        var progress = new SynchronousProgress<EngineTrialProgress>(p => progressEvents.Add(p));

        var result = await runner.RunAsync(EngineKind.Gemini, stubProvider, settings, progress);
        Assert.Equal(EngineKind.Gemini, result.Engine);
        Assert.Equal(EngineDefaults.TestSentence, result.SampleSentence);
        Assert.Equal(EngineDefaults.ExpectedStubChinese, result.Translation);
        Assert.True(result.TimeToFirstTextMs >= 0);
        Assert.True(result.TotalDurationMs >= result.TimeToFirstTextMs);
        Assert.Contains(progressEvents, p => p.Phase == EngineTrialPhase.Waiting);
        Assert.Contains(progressEvents, p => p.Phase == EngineTrialPhase.Streaming);
        Assert.Contains(progressEvents, p => p.Phase == EngineTrialPhase.Finished);

        var hungEngine = new DelayedTestEngine(EngineKind.GoogleCloud, TimeSpan.FromSeconds(5));
        var timeoutEx = await Assert.ThrowsAsync<EngineException>(() => runner.RunAsync(hungEngine));
        Assert.Equal(EngineErrorKind.Timeout, timeoutEx.Kind);
    }

    [Fact]
    public async Task LoopbackChatGptAuthorizer_And_Win32ClaudeProcess_WorkLiveOnWindows()
    {
        Uri? launchedUrl = null;
        var loopback = new LoopbackChatGptAuthorizer(url =>
        {
            launchedUrl = url;
            _ = Task.Run(async () =>
            {
                var query = LoopbackChatGptAuthorizer.ParseQueryDictionary(url, allowDuplicates: true);
                var redirect = query["redirect_uri"];
                using var browserSim = new HttpClient();
                using var badResp = await browserSim.GetAsync($"{redirect}?code=bad&state=wrong-state");
                Assert.Equal(HttpStatusCode.BadRequest, badResp.StatusCode);

                using var okResp = await browserSim.GetAsync($"{redirect}?code=live-code&state=state-xyz&client_id=oaiapp_live");
                Assert.Equal(HttpStatusCode.OK, okResp.StatusCode);
            });
        });

        var (callbackUrl, redirectUri) = await loopback.AuthorizeAsync(new Dictionary<string, string>
        {
            ["client_id"] = "dynamic_agent_client",
            ["state"] = "state-xyz",
        });

        Assert.NotNull(launchedUrl);
        Assert.StartsWith("http://127.0.0.1:", redirectUri, StringComparison.Ordinal);
        var (code, clientId) = ChatGptAccountService.ValidateCallback(callbackUrl, "state-xyz", existingClientId: null);
        Assert.Equal("live-code", code);
        Assert.Equal("oaiapp_live", clientId);

        var spacedDir = Path.Combine(Path.GetTempPath(), $"Glossa Space Dir {Guid.NewGuid():N}");
        Directory.CreateDirectory(spacedDir);
        var tempCmd = Path.Combine(spacedDir, "claude code shim.cmd");
        var argsDumpFile = Path.Combine(spacedDir, "received args.txt");
        await File.WriteAllTextAsync(
            tempCmd,
            $"@echo off\r\n>\"{argsDumpFile}\" echo %*\r\nset /p INPUT_LINE=\r\necho {{\"type\":\"result\",\"is_error\":false,\"stop_reason\":\"end_turn\",\"session_id\":\"win32-live\"}}\r\n",
            new UTF8Encoding(false));
        try
        {
            var cliArgs = ClaudeCodeEngine.BuildCliArguments("haiku");
            using var proc = new Win32ClaudeProcess(tempCmd, cliArgs);
            Assert.True(proc.StartInfo.CreateNoWindow);
            Assert.False(proc.StartInfo.UseShellExecute);
            Assert.Empty(proc.StartInfo.StandardInputEncoding!.GetPreamble());
            Assert.Empty(proc.StartInfo.StandardOutputEncoding!.GetPreamble());

            await proc.SendLineAsync("{\"type\":\"user\"}");
            var line = await proc.ReadLineAsync();
            Assert.NotNull(line);
            var parsed = ClaudeStreamEvent.Parse(line);
            Assert.Equal(ClaudeEventKind.Done, parsed.Kind);
            Assert.Equal("win32-live", parsed.SessionId);

            var capturedArgs = (await File.ReadAllTextAsync(argsDumpFile)).Trim();
            Assert.Contains("--input-format stream-json", capturedArgs, StringComparison.Ordinal);
            Assert.Contains("--model haiku", capturedArgs, StringComparison.Ordinal);
            Assert.Contains("--tools \"\"", capturedArgs, StringComparison.Ordinal);
            Assert.Contains("--setting-sources \"\"", capturedArgs, StringComparison.Ordinal);
            Assert.Contains($"--system-prompt \"{EngineDefaults.ClaudeSystemPrompt}\"", capturedArgs, StringComparison.Ordinal);
            Assert.Contains("--no-session-persistence", capturedArgs, StringComparison.Ordinal);
        }
        finally
        {
            if (Directory.Exists(spacedDir))
            {
                Directory.Delete(spacedDir, recursive: true);
            }
        }
    }

    [Fact]
    public async Task BergamotPackManager_SafeHttpsRedirects_RejectsHttpDowngrade_AndVerifiesSha256()
    {
        var payload = Encoding.UTF8.GetBytes("verified-quantized-onnx-model-bytes");
        var expectedSha = Convert.ToHexString(SHA256.HashData(payload)).ToLowerInvariant();
        var tempDir = Path.Combine(Path.GetTempPath(), $"glossa-pack-dl-{Guid.NewGuid():N}");
        Directory.CreateDirectory(tempDir);

        try
        {
            var packMgr = new BergamotPackManager(tempDir);
            using var redirectClient = SafeHttp.CreateClient(new StubHttpHandler((req, _) =>
            {
                Assert.Null(req.Headers.Authorization);
                return req.RequestUri!.AbsoluteUri switch
                {
                    "https://huggingface.co/Xenova/model/resolve/main/file.onnx" =>
                        Task.FromResult(new HttpResponseMessage(HttpStatusCode.Found)
                        {
                            Headers = { Location = new Uri("/cdn-hop-1/file.onnx", UriKind.Relative) },
                        }),
                    "https://huggingface.co/cdn-hop-1/file.onnx" =>
                        Task.FromResult(new HttpResponseMessage(HttpStatusCode.TemporaryRedirect)
                        {
                            Headers = { Location = new Uri("https://cas-bridge.xethub.hf.co/file.onnx") },
                        }),
                    "https://cas-bridge.xethub.hf.co/file.onnx" =>
                        Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
                        {
                            Content = new ByteArrayContent(payload),
                        }),
                    "https://huggingface.co/downgrade" =>
                        Task.FromResult(new HttpResponseMessage(HttpStatusCode.Found)
                        {
                            Headers = { Location = new Uri("http://insecure-cdn.example/file.onnx") },
                        }),
                    "https://huggingface.co/loop" =>
                        Task.FromResult(new HttpResponseMessage(HttpStatusCode.Found)
                        {
                            Headers = { Location = new Uri("https://huggingface.co/loop") },
                        }),
                    _ => Task.FromResult(new HttpResponseMessage(HttpStatusCode.NotFound)),
                };
            }));

            var dst = Path.Combine(tempDir, "file.onnx");
            var progresses = new List<double>();
            await packMgr.DownloadFileVerifiedAsync(
                redirectClient,
                new Uri("https://huggingface.co/Xenova/model/resolve/main/file.onnx"),
                dst,
                expectedSha,
                new SynchronousProgress<double>(p => progresses.Add(p)));

            Assert.Equal(payload, await File.ReadAllBytesAsync(dst));
            Assert.Contains(1.0, progresses);

            foreach (var wrongSize in new[] { payload.Length - 1, payload.Length + 1 })
            {
                var sizeError = await Assert.ThrowsAsync<EngineException>(() =>
                    packMgr.DownloadFileVerifiedAsync(redirectClient,
                        new Uri("https://huggingface.co/Xenova/model/resolve/main/file.onnx"),
                        dst, expectedSha, expectedBytes: wrongSize));
                Assert.Equal(EngineErrorKind.InvalidResponse, sizeError.Kind);
                Assert.Equal(payload, await File.ReadAllBytesAsync(dst));
                Assert.Empty(Directory.GetFiles(tempDir, "*.part"));
            }

            var badShaEx = await Assert.ThrowsAsync<EngineException>(() =>
                packMgr.DownloadFileVerifiedAsync(
                    redirectClient,
                    new Uri("https://huggingface.co/Xenova/model/resolve/main/file.onnx"),
                    Path.Combine(tempDir, "bad.onnx"),
                    new string('0', 64)));
            Assert.Equal(EngineErrorKind.InvalidResponse, badShaEx.Kind);
            Assert.False(File.Exists(Path.Combine(tempDir, "bad.onnx")));

            var downgradeEx = await Assert.ThrowsAsync<EngineException>(() =>
                packMgr.DownloadFileVerifiedAsync(
                    redirectClient,
                    new Uri("https://huggingface.co/downgrade"),
                    Path.Combine(tempDir, "downgrade.onnx")));
            Assert.Equal(EngineErrorKind.NotConfigured, downgradeEx.Kind);

            var loopEx = await Assert.ThrowsAsync<EngineException>(() =>
                packMgr.DownloadFileVerifiedAsync(
                    redirectClient,
                    new Uri("https://huggingface.co/loop"),
                    Path.Combine(tempDir, "loop.onnx")));
            Assert.Equal(EngineErrorKind.Network, loopEx.Kind);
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
    public void SentencePieceUnigramModel_And_SplitIntoSentences_DeterministicUnitTest()
    {
        var proto = BuildSyntheticSpmProto(
            ("<unk>", 0.0f, 2),
            ("</s>", 0.0f, 3),
            ("▁Hello", -1.2f, 1),
            ("▁", -2.5f, 1),
            ("H", -4.0f, 1),
            ("e", -4.0f, 1),
            ("l", -4.0f, 1),
            ("o", -4.0f, 1),
            ("▁world", -1.4f, 1),
            ("w", -4.0f, 1),
            ("r", -4.0f, 1),
            ("d", -4.0f, 1),
            ("!", -2.0f, 1),
            ("<0xF0>", -5.0f, 6),
            ("<0x9F>", -5.0f, 6),
            ("<0x99>", -5.0f, 6),
            ("<0x82>", -5.0f, 6));

        var spm = SentencePieceUnigramModel.ParseFromProto(proto);
        Assert.Equal("▁Hello▁world!", SentencePieceUnigramModel.NormalizeInput("  Ｈｅｌｌｏ   world!  "));
        Assert.Equal(["▁Hello", "▁world", "!"], spm.EncodePieces("  Ｈｅｌｌｏ   world! "));
        Assert.Equal(["▁Hello", "<0xF0>", "<0x9F>", "<0x99>", "<0x82>"], spm.EncodePieces("Hello🙂"));

        Assert.Equal(
            ["Can I book a window seat?", "The meeting starts at 9:30."],
            MarianOnnxTranslator.SplitIntoSentences("Can I book a window seat? The meeting starts at 9:30."));
        Assert.Equal(
            ["Hover over any paragraph.", "Press F5 to see the translation immediately!"],
            MarianOnnxTranslator.SplitIntoSentences("Hover over any paragraph. Press F5 to see the translation immediately!"));
        Assert.Equal(
            ["Dr. Smith arrived at 9.5 a.m. e.g. early.", "Thank you!"],
            MarianOnnxTranslator.SplitIntoSentences("Dr. Smith arrived at 9.5 a.m. e.g. early. Thank you!"));
        Assert.Equal(
            ["按下快捷键。", "译文立即出现！"],
            MarianOnnxTranslator.SplitIntoSentences("按下快捷键。译文立即出现！"));
        Assert.Equal(
            ["Choose Plan B.", "Make your move."],
            MarianOnnxTranslator.SplitIntoSentences("Choose Plan B. Make your move."));
        Assert.Equal(
            ["Dr. J. Smith arrived.", "Welcome!"],
            MarianOnnxTranslator.SplitIntoSentences("Dr. J. Smith arrived. Welcome!"));

        Assert.Equal(
            ["Point at any sentence on screen and press the Trigger Key."],
            MarianOnnxTranslator.CoalesceSoftWrappedLines("Point at any sentence on screen and press the\nTrigger Key."));
        Assert.Equal(
            ["See an opportunity worth taking? Make your move with confidence.", "Superpower your trades with IG."],
            MarianOnnxTranslator.CoalesceSoftWrappedLines("See an opportunity worth taking? Make your move with confidence.\nSuperpower your trades with IG."));

        var verbCtxReq = new TranslationRequest("Superpower", "en", "zh-Hans", IsTermLookup: true)
        {
            ContextSentence = "Superpower your trades with IG.",
        };
        var nounCtxReq = new TranslationRequest("Superpower", "en", "zh-Hans", IsTermLookup: true)
        {
            ContextSentence = "The country became a superpower.",
        };
        Assert.Contains("\"Superpower your trades with IG.\"", SafeHttp.BuildInstructions(verbCtxReq), StringComparison.Ordinal);
        Assert.DoesNotContain("Context sentence", SafeHttp.BuildInstructions(new TranslationRequest("Superpower", "en", "zh-Hans", IsTermLookup: false)
        {
            ContextSentence = "Superpower your trades with IG.",
        }), StringComparison.Ordinal);

        var cache = new TranslationCache();
        cache.Store("大幅增强", verbCtxReq, EngineKind.ChatGpt);
        cache.Store("超级大国", nounCtxReq, EngineKind.ChatGpt);
        Assert.Equal("大幅增强", cache.GetResult(verbCtxReq, EngineKind.ChatGpt));
        Assert.Equal("超级大国", cache.GetResult(nounCtxReq, EngineKind.ChatGpt));

        var nanTestLogits = Enumerable.Repeat(-12.0f, 64).ToArray();
        nanTestLogits[3] = 9.75f;
        nanTestLogits[3 + System.Numerics.Vector<float>.Count * 2] = float.NaN;
        Assert.Equal(3, MarianOnnxTranslator.IndexOfMaxSimd(nanTestLogits));

        const string oversizedClause = "First long clause with commas, second long clause with details; third long clause that continues without periods";
        Assert.True(MarianOnnxTranslator.TrySplitOversizedClause(oversizedClause, out var leftPart, out var rightPart));
        Assert.Equal(oversizedClause, $"{leftPart} {rightPart}");

        Assert.Equal(["Dashboard", "Settings", "Updates"], MarianOnnxTranslator.CoalesceSoftWrappedLines("Dashboard\nSettings\nUpdates"));

        var zhSentence = "看到一个值得利用的机会吗？行动要有自信。强化与IG的交易。";
        var takingAlign = OnDeviceTranslationEngine.TryAlignWordInTranslation("taking", zhSentence, 0.25);
        Assert.NotNull(takingAlign);
        Assert.Equal("利用", zhSentence.Substring(takingAlign.Value.Start, takingAlign.Value.Length));
        var spAlign = OnDeviceTranslationEngine.TryAlignWordInTranslation("Superpower", zhSentence, 0.75);
        Assert.NotNull(spAlign);
        Assert.Equal("强化", zhSentence.Substring(spAlign.Value.Start, spAlign.Value.Length));
        var igAlign = OnDeviceTranslationEngine.TryAlignWordInTranslation("IG", zhSentence, 0.9);
        Assert.NotNull(igAlign);
        Assert.Equal("IG", zhSentence.Substring(igAlign.Value.Start, igAlign.Value.Length));

        var enSentence = "Press the shortcut to translate any sentence on the screen.";
        var zhToEnAlign = OnDeviceTranslationEngine.TryAlignWordInTranslation("快捷键", enSentence, 0.2);
        Assert.NotNull(zhToEnAlign);
        Assert.Equal("shortcut", enSentence.Substring(zhToEnAlign.Value.Start, zhToEnAlign.Value.Length));

        var gemini25Body = GeminiEngine.BuildRequestBody(new TranslationRequest("Hello", "en", "zh-Hans"), "gemini-2.5-flash");
        Assert.Equal(0, gemini25Body["generationConfig"]?["thinkingConfig"]?["thinkingBudget"]?.GetValue<int>());
        var gemini3Body = GeminiEngine.BuildRequestBody(new TranslationRequest("Hello", "en", "zh-Hans"), "gemini-3.5-flash-lite");
        Assert.Equal("MINIMAL", gemini3Body["generationConfig"]?["thinkingConfig"]?["thinkingLevel"]?.GetValue<string>());

        var geminiShimBody = OpenAiCompatibleEngine.BuildRequestBody(
            new Uri("https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"),
            "gemini-3.5-flash-lite",
            new TranslationRequest("Hello", "en", "zh-Hans"));
        Assert.Equal("minimal", geminiShimBody["reasoning_effort"]?.GetValue<string>());
        var gpt54Body = OpenAiCompatibleEngine.BuildRequestBody(
            new Uri("https://api.openai.com/v1/chat/completions"),
            "gpt-5.4-mini",
            new TranslationRequest("Hello", "en", "zh-Hans"));
        Assert.Equal("none", gpt54Body["reasoning_effort"]?.GetValue<string>());
        var gpt54ProBody = OpenAiCompatibleEngine.BuildRequestBody(
            new Uri("https://api.openai.com/v1/chat/completions"),
            "gpt-5.4-pro",
            new TranslationRequest("Hello", "en", "zh-Hans"));
        Assert.Null(gpt54ProBody["reasoning_effort"]);
    }

    [Fact]
    public async Task OfflineCompoundNounsRetainTheirMeaningAndOriginalWordOffsets()
    {
        using var engine = new OnDeviceTranslationEngine(useStubs: false);
        if (!engine.PackManager.IsNeuralPackInstalled("en-zh"))
        {
            testOutput.WriteLine("Local English to Chinese model is unavailable.");
            return;
        }

        const string source = "Can I book a window seat?";
        var answer = await engine.TranslateWithAlignmentAsync(new TranslationRequest(source, "en", "zh-Hans"));
        Assert.NotNull(answer.Alignment);
        var window = answer.Alignment[(source.IndexOf("window", StringComparison.Ordinal), 6)];
        Assert.Contains(answer.Text.Substring(window.Start, window.Length), new[] { "窗边", "靠窗" });
        var seat = answer.Alignment[(source.IndexOf("seat", StringComparison.Ordinal), 4)];
        Assert.Equal("座位", answer.Text.Substring(seat.Start, seat.Length));

        TranslationRequest[] batch =
        [
            new("Review the latest pull request.", "en", "zh-Hans"),
            new("Workers can pull requests from the server.", "en", "zh-Hans"),
            new("The label is `window seat`.", "en", "zh-Hans"),
            new("Pull requests are welcome.", "en", "zh-Hans"),
            new("I have three window seats.", "en", "zh-Hans"),
        ];
        var results = new Dictionary<int, string>();
        await foreach (var item in engine.TranslateBatchAsync(batch))
        {
            results[item.Index] = item.Text;
        }
        Assert.Contains("合并请求", results[0], StringComparison.Ordinal);
        Assert.DoesNotContain("合并", results[1], StringComparison.Ordinal);
        Assert.Contains("`window seat`", results[2], StringComparison.Ordinal);
        Assert.Contains("合并", results[3], StringComparison.Ordinal);
        Assert.Contains("边", results[4], StringComparison.Ordinal);
    }

    [Fact]
    public async Task MarianOnnxTranslator_And_OnDeviceEngine_RealNeuralCpuTranslation_UnseenBilingualSentences()
    {
        var defaultPackMgr = new BergamotPackManager();
        if (!defaultPackMgr.IsNeuralPackInstalled("en-zh") || !defaultPackMgr.IsNeuralPackInstalled("zh-en"))
        {
            testOutput.WriteLine($"Skipping live local neural CPU test: packs not pre-installed in '{defaultPackMgr.ModelsDirectory}'.");
            return;
        }

        double lastProgress = 0;
        var verifiedStatus = await defaultPackMgr.DownloadAllPacksAsync(
            progress: new SynchronousProgress<double>(p => lastProgress = p));
        Assert.True(verifiedStatus.IsReady);
        Assert.Equal(1.0, lastProgress, precision: 3);

        using var realEngine = new OnDeviceTranslationEngine(defaultPackMgr, useStubs: false);
        Assert.False(realEngine.UseStubs);
        Assert.True(realEngine.IsConfigured);

        var trialRunner = new EngineTrialRunner();
        var trialResult = await trialRunner.RunAsync(realEngine);
        testOutput.WriteLine($"[Real ONNX Trial] '{trialResult.SampleSentence}' -> '{trialResult.Translation}' (TTFT={trialResult.TimeToFirstTextMs}ms, Total={trialResult.TotalDurationMs}ms)");
        Assert.Contains("9:30", trialResult.Translation, StringComparison.Ordinal);
        Assert.Contains(trialResult.Translation.EnumerateRunes(), r => TargetLanguageRule.IsHan(r.Value));
        AssertForbiddenPlaceholdersAbsent(trialResult.Translation);

        const string unseenEn1 = "Distributed systems fail in subtle ways when network partitions occur.";
        var sw = Stopwatch.StartNew();
        var zhAns1 = await realEngine.TranslateWithAlignmentAsync(new TranslationRequest(unseenEn1, "en", "zh-Hans"));
        sw.Stop();
        testOutput.WriteLine($"[Real ONNX EN->ZH #1] ({sw.ElapsedMilliseconds}ms) '{unseenEn1}' -> '{zhAns1.Text}'");
        Assert.True(zhAns1.Text.EnumerateRunes().Count(r => TargetLanguageRule.IsHan(r.Value)) >= 6);
        AssertForbiddenPlaceholdersAbsent(zhAns1.Text);

        const string unseenEn2 = "Please save your unsaved documents before restarting the computer.";
        sw.Restart();
        var zhAns2 = await realEngine.TranslateWithAlignmentAsync(new TranslationRequest(unseenEn2, "en", "zh-Hans"));
        sw.Stop();
        testOutput.WriteLine($"[Real ONNX EN->ZH #2] ({sw.ElapsedMilliseconds}ms) '{unseenEn2}' -> '{zhAns2.Text}'");
        Assert.True(zhAns2.Text.EnumerateRunes().Count(r => TargetLanguageRule.IsHan(r.Value)) >= 5);
        AssertForbiddenPlaceholdersAbsent(zhAns2.Text);

        const string unseenZh1 = "按下快捷键即可在不打断当前工作的情况下翻译屏幕上的任意句子。";
        sw.Restart();
        var enAns1 = await realEngine.TranslateWithAlignmentAsync(new TranslationRequest(unseenZh1, "zh-Hans", "en"));
        sw.Stop();
        testOutput.WriteLine($"[Real ONNX ZH->EN #1] ({sw.ElapsedMilliseconds}ms) '{unseenZh1}' -> '{enAns1.Text}'");
        Assert.True(TargetLanguageRule.ExtractWordTokens(enAns1.Text).Count >= 6);
        Assert.DoesNotContain(enAns1.Text.EnumerateRunes(), r => TargetLanguageRule.IsHan(r.Value));
        AssertForbiddenPlaceholdersAbsent(enAns1.Text);

        const string unseenZh2 = "分布式系统在发生网络故障时需要保持数据一致性。";
        sw.Restart();
        var enAns2 = await realEngine.TranslateWithAlignmentAsync(new TranslationRequest(unseenZh2, "zh-Hans", "en"));
        sw.Stop();
        testOutput.WriteLine($"[Real ONNX ZH->EN #2] ({sw.ElapsedMilliseconds}ms) '{unseenZh2}' -> '{enAns2.Text}'");
        Assert.True(TargetLanguageRule.ExtractWordTokens(enAns2.Text).Count >= 5);
        Assert.DoesNotContain(enAns2.Text.EnumerateRunes(), r => TargetLanguageRule.IsHan(r.Value));
        AssertForbiddenPlaceholdersAbsent(enAns2.Text);

        const string multiShortEn1 = "Can I book a window seat? The meeting starts at 9:30.";
        sw.Restart();
        var multiZh1 = await realEngine.TranslateWithAlignmentAsync(new TranslationRequest(multiShortEn1, "en", "zh-Hans"));
        sw.Stop();
        testOutput.WriteLine($"[Real ONNX Multi-Sentence #1] ({sw.ElapsedMilliseconds}ms) '{multiShortEn1}' -> '{multiZh1.Text}'");
        Assert.Contains("座位", multiZh1.Text, StringComparison.Ordinal);
        Assert.Contains("9:30", multiZh1.Text, StringComparison.Ordinal);
        AssertForbiddenPlaceholdersAbsent(multiZh1.Text);

        const string multiShortEn2 = "Hover over any paragraph. Press F5 to see the translation immediately!";
        sw.Restart();
        var multiZh2 = await realEngine.TranslateWithAlignmentAsync(new TranslationRequest(multiShortEn2, "en", "zh-Hans"));
        sw.Stop();
        testOutput.WriteLine($"[Real ONNX Multi-Sentence #2] ({sw.ElapsedMilliseconds}ms) '{multiShortEn2}' -> '{multiZh2.Text}'");
        Assert.Contains("段落", multiZh2.Text, StringComparison.Ordinal);
        Assert.Contains("F5", multiZh2.Text, StringComparison.Ordinal);
        AssertForbiddenPlaceholdersAbsent(multiZh2.Text);

        var booking = await realEngine.TranslateWithAlignmentAsync(
            new TranslationRequest("我的车票预订码是 MAPLE42。", "zh-Hans", "en"));
        Assert.Contains("MAPLE42", booking.Text, StringComparison.Ordinal);
        var exchange = await realEngine.TranslateWithAlignmentAsync(
            new TranslationRequest("Change TODAY32 to TICKET7.", "en", "zh-Hans"));

        // WHY: Verify batched greedy decoding handles short UI labels ("Home", "Premium", "Post"), duplicates, digits, and multi-sentence inputs without aborting.
        var batchInputs = new List<TranslationRequest>
        {
            new("Home", "en", "zh-Hans", false),
            new("Premium", "en", "zh-Hans", false),
            new("Post", "en", "zh-Hans", false),
            new("Follow", "en", "zh-Hans", false),
            new("Follow", "en", "zh-Hans", false),
            new("Can I book a window seat? The meeting starts at 9:30.", "en", "zh-Hans", false),
            new("Change TODAY32 to TICKET7.", "en", "zh-Hans", false),
            new("Distributed systems fail in subtle ways when network partitions occur.", "en", "zh-Hans", false),
        };
        var batchAnswers = new Dictionary<int, string>();
        await foreach (var ans in realEngine.TranslateBatchAsync(batchInputs))
        {
            batchAnswers[ans.Index] = ans.Text;
        }
        Assert.Equal(batchInputs.Count, batchAnswers.Count);
        Assert.Equal("主页", batchAnswers[0]);
        Assert.Equal("会员", batchAnswers[1]);
        Assert.Equal("发布", batchAnswers[2]);
        Assert.Equal("关注", batchAnswers[3]);
        Assert.Equal("关注", batchAnswers[4]);
        Assert.Contains("9:30", batchAnswers[5], StringComparison.Ordinal);
        Assert.Contains("TODAY32", batchAnswers[6], StringComparison.Ordinal);
        Assert.Contains("TICKET7", batchAnswers[6], StringComparison.Ordinal);
        Assert.True(batchAnswers[7].EnumerateRunes().Count(r => TargetLanguageRule.IsHan(r.Value)) >= 5);
        Assert.Contains("TODAY32", exchange.Text, StringComparison.Ordinal);
        Assert.Contains("TICKET7", exchange.Text, StringComparison.Ordinal);

        const string realTweet = "See an opportunity worth taking? Make your move with confidence.\nSuperpower your trades with IG.";
        var realTweetAns = await realEngine.TranslateWithAlignmentAsync(new TranslationRequest(realTweet, "en", "zh-Hans"));
        testOutput.WriteLine($"[Real ONNX Tweet] '{realTweetAns.Text}'");
        Assert.Contains("\n", realTweetAns.Text, StringComparison.Ordinal);
        Assert.DoesNotContain("超能力你", realTweetAns.Text, StringComparison.Ordinal);
        Assert.EndsWith("。", realTweetAns.Text.Split('\n')[0], StringComparison.Ordinal);

        var cjkUrlAns = await realEngine.TranslateWithAlignmentAsync(
            new TranslationRequest("请访问https://glossa.app/docs查看文档。", "zh-Hans", "en"));
        Assert.Contains("https://glossa.app/docs", cjkUrlAns.Text, StringComparison.Ordinal);
        Assert.DoesNotContain("查看文档", cjkUrlAns.Text, StringComparison.Ordinal);
    }

    private static byte[] BuildSyntheticSpmProto(params (string Piece, float Score, int Type)[] entries)
    {
        using var outer = new MemoryStream();
        Span<byte> scoreBytes = stackalloc byte[4];
        foreach (var (piece, score, type) in entries)
        {
            using var entryStream = new MemoryStream();
            var pieceBytes = Encoding.UTF8.GetBytes(piece);
            // WHY: SentencePiece encodes piece text as a length-delimited field (1, wire type 2).
            entryStream.WriteByte(0x0A);
            WriteProtoVarint(entryStream, (ulong)pieceBytes.Length);
            entryStream.Write(pieceBytes);

            // WHY: The score uses a fixed-width float (2, wire type 5).
            entryStream.WriteByte(0x15);
            System.Buffers.Binary.BinaryPrimitives.WriteSingleLittleEndian(scoreBytes, score);
            entryStream.Write(scoreBytes);

            // WHY: The piece type is a varint (3, wire type 0).
            entryStream.WriteByte(0x18);
            WriteProtoVarint(entryStream, (ulong)type);

            var entryPayload = entryStream.ToArray();
            // WHY: ModelProto stores each piece as a nested message (1, wire type 2).
            outer.WriteByte(0x0A);
            WriteProtoVarint(outer, (ulong)entryPayload.Length);
            outer.Write(entryPayload);
        }

        return outer.ToArray();
    }

    private static void WriteProtoVarint(Stream stream, ulong value)
    {
        while (value >= 0x80)
        {
            stream.WriteByte((byte)((value & 0x7F) | 0x80));
            value >>= 7;
        }
        stream.WriteByte((byte)value);
    }

    private static void AssertForbiddenPlaceholdersAbsent(string translated)
    {
        Assert.False(string.IsNullOrWhiteSpace(translated));
        Assert.DoesNotContain("离线译文", translated, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("[Offline", translated, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("[stub", translated, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("[offline", translated, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void ClaudeCodeEngine_RejectsUnsafeModelNames_AndBatchShimInjectionCharacters()
    {
        foreach (var badModel in new[] { "haiku\" & calc", "haiku\ncalc", "haiku\rcalc", "%COMSPEC%", "-p", "haiku !var!", "claude-opus-4-6[1m", "claude-opus-4-6[1m]extra", "[1m]", "claude-opus-4-6[abc]" })
        {
            var ex = Assert.Throws<EngineException>(() => ClaudeCodeEngine.BuildCliArguments(badModel));
            Assert.Equal(EngineErrorKind.NotConfigured, ex.Kind);
        }

        Assert.Contains("claude-3-7-sonnet@20250219", ClaudeCodeEngine.BuildCliArguments("claude-3-7-sonnet@20250219"));
        Assert.Contains("claude-opus-4-6[1m]", ClaudeCodeEngine.BuildCliArguments("claude-opus-4-6[1m]"));
        Assert.Contains("claude-sonnet-4-5[200k]", ClaudeCodeEngine.BuildCliArguments("claude-sonnet-4-5[200k]"));

        foreach (var badArg in new[] { "a\"b", "a\nb", "a\rb", "%PATH%", "!TEMP!" })
        {
            Assert.Throws<EngineException>(() => Win32ClaudeProcess.FormatBatchShimArguments(@"C:\npm\claude.cmd", [badArg]));
        }

        Assert.Throws<EngineException>(() => Win32ClaudeProcess.FormatBatchShimArguments(@"C:\npm\bad""path.cmd", ["-p"]));
        Assert.Throws<EngineException>(() => Win32ClaudeProcess.FormatBatchShimArguments(@"C:\npm\%TEMP%\claude.cmd", ["-p"]));
    }

    [Fact]
    public async Task ClaudeCodeEngine_CancellationStopsAbandonedSubprocessDuringPromptAndClearAndSerializesNextTurn()
    {
        var tempFakeBin = Path.Combine(Path.GetTempPath(), $"fake-claude-cancel-{Guid.NewGuid():N}.exe");
        await File.WriteAllBytesAsync(tempFakeBin, [0x4D, 0x5A]);
        try
        {
            var firstStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            var releaseFirst = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            var secondLaunched = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            var launcher = new BlockingClaudeLauncher(firstStarted, releaseFirst, secondLaunched);
            var settings = new EngineSettings { ClaudeCodePath = tempFakeBin, ClaudeCodeModel = "haiku" };

            using var engine = new ClaudeCodeEngine(settings, launcher, requestLimit: 20);
            using var cancelFirst = new CancellationTokenSource();

            var firstTask = Task.Run(async () =>
            {
                await foreach (var _ in engine.TranslateAsync(new TranslationRequest("first"), cancelFirst.Token))
                {
                }
            });

            await firstStarted.Task.WaitAsync(TimeSpan.FromSeconds(5));
            cancelFirst.Cancel();
            await Assert.ThrowsAnyAsync<OperationCanceledException>(() => firstTask.WaitAsync(TimeSpan.FromSeconds(5)));
            Assert.True(launcher.FirstProcess!.IsTerminated);

            var secondEntered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            var secondPieces = new List<string>();
            var secondTask = Task.Run(async () =>
            {
                await using var enumerator = engine.TranslateAsync(new TranslationRequest("second")).GetAsyncEnumerator();
                var moveNext = enumerator.MoveNextAsync().AsTask();
                secondEntered.TrySetResult();
                while (await moveNext)
                {
                    secondPieces.Add(enumerator.Current);
                    moveNext = enumerator.MoveNextAsync().AsTask();
                }
            });

            await secondEntered.Task.WaitAsync(TimeSpan.FromSeconds(5));
            Assert.False(secondLaunched.Task.IsCompleted);
            releaseFirst.TrySetResult();
            await secondLaunched.Task.WaitAsync(TimeSpan.FromSeconds(5));
            await secondTask.WaitAsync(TimeSpan.FromSeconds(5));

            Assert.Equal(2, launcher.LaunchCount);
            Assert.Equal(["第二句译文"], secondPieces);

            var clearStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            var releaseClear = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            var clearLauncher = new ClearPhaseBlockingLauncher(clearStarted, releaseClear);
            using var clearEngine = new ClaudeCodeEngine(settings, clearLauncher, requestLimit: 20);
            using var cancelClear = new CancellationTokenSource();

            var clearPieces = new List<string>();
            await using (var enumerator = clearEngine.TranslateAsync(new TranslationRequest("hello"), cancelClear.Token).GetAsyncEnumerator(cancelClear.Token))
            {
                Assert.True(await enumerator.MoveNextAsync().AsTask().WaitAsync(TimeSpan.FromSeconds(5)));
                clearPieces.Add(enumerator.Current);
                var finishing = enumerator.MoveNextAsync().AsTask();
                await clearStarted.Task.WaitAsync(TimeSpan.FromSeconds(5));
                cancelClear.Cancel();
                await Assert.ThrowsAnyAsync<OperationCanceledException>(() => finishing.WaitAsync(TimeSpan.FromSeconds(5)));
            }

            Assert.Equal(["首段译文"], clearPieces);
            Assert.True(clearLauncher.FirstProcess!.IsTerminated);

            releaseClear.TrySetResult();
            var recoveredPieces = new List<string>();
            await foreach (var piece in clearEngine.TranslateAsync(new TranslationRequest("after-clear-cancel")))
            {
                recoveredPieces.Add(piece);
            }

            Assert.Equal(2, clearLauncher.LaunchCount);
            Assert.Equal(["第二句译文"], recoveredPieces);
        }
        finally
        {
            if (File.Exists(tempFakeBin)) File.Delete(tempFakeBin);
        }
    }

    [Fact]
    public async Task ChatGptOAuth_RecoversFromLegacyPlaceholder_PreservesSecretsOnReadError_AndHandlesIdleCallbacks()
    {
        var secrets = new InMemorySecretStore();
        secrets.SetSecret(SecretKeys.ChatGptOAuth, "oauth-session-active");
        using var httpClient = new HttpClient(new StubHttpHandler((_, _) => throw new InvalidOperationException()));
        var account = new ChatGptAccountService(secrets, httpClient);
        Assert.False(account.IsSignedIn);
        await account.SignOutAsync();
        Assert.Null(secrets.GetSecret(SecretKeys.ChatGptOAuth));

        var flakySecrets = new FlakySecretStore { FailReads = true };
        var enteredBrowser = false;
        var probeBrowser = new FakeBrowserAuthorizer(_ =>
        {
            enteredBrowser = true;
            throw new InvalidOperationException("Reached browser authorize after write recovery.");
        });
        var flakyAccount = new ChatGptAccountService(flakySecrets, httpClient, probeBrowser);
        var readEx = await Assert.ThrowsAsync<EngineException>(() => flakyAccount.SignInAsync());
        Assert.Equal(EngineErrorKind.NotConfigured, readEx.Kind);
        Assert.Equal(0, flakySecrets.DeleteCalls);
        await Assert.ThrowsAsync<EngineException>(() => flakyAccount.IsSignedInAsync());

        flakySecrets.FailReads = false;
        flakySecrets.FailWrites = true;
        await Assert.ThrowsAsync<EngineException>(() => flakyAccount.SignInAsync());
        flakySecrets.FailWrites = false;
        var retryEx = await Assert.ThrowsAsync<InvalidOperationException>(() => flakyAccount.SignInAsync());
        Assert.True(enteredBrowser);
        Assert.Contains("Reached browser authorize", retryEx.Message, StringComparison.Ordinal);

        Task? clientDriver = null;
        var loopback = new LoopbackChatGptAuthorizer(
            url =>
            {
                clientDriver = Task.Run(async () =>
                {
                    var query = LoopbackChatGptAuthorizer.ParseQueryDictionary(url, allowDuplicates: true);
                    var redirect = new Uri(query["redirect_uri"]);

                    using (var malformedClient = new TcpClient())
                    {
                        await malformedClient.ConnectAsync(IPAddress.Loopback, redirect.Port);
                        await using var rawStream = malformedClient.GetStream();
                        var badReq = Encoding.ASCII.GetBytes("GET /auth/callback?state=%ZZ HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n");
                        await rawStream.WriteAsync(badReq);
                    }

                    using var idleClient = new TcpClient();
                    await idleClient.ConnectAsync(IPAddress.Loopback, redirect.Port);
                    await Task.Delay(260);

                    using var browserSim = new HttpClient();
                    using var okResp = await browserSim.GetAsync($"{redirect}?code=clean-code&state=state-ok&client_id=oaiapp_clean");
                    Assert.Equal(HttpStatusCode.OK, okResp.StatusCode);
                });
            },
            connectionReadTimeout: TimeSpan.FromMilliseconds(150));

        var (callbackUrl, _) = await loopback.AuthorizeAsync(new Dictionary<string, string>
        {
            ["client_id"] = "dynamic_agent_client",
            ["state"] = "state-ok",
        });

        Assert.NotNull(clientDriver);
        await clientDriver!.WaitAsync(TimeSpan.FromSeconds(5));

        var (code, clientId) = ChatGptAccountService.ValidateCallback(callbackUrl, "state-ok", existingClientId: null);
        Assert.Equal("clean-code", code);
        Assert.Equal("oaiapp_clean", clientId);
    }

    private static HttpResponseMessage JsonResponse(string json) => new(HttpStatusCode.OK)
    {
        Content = new StringContent(json, Encoding.UTF8, "application/json"),
    };

    private sealed class SynchronousProgress<T>(Action<T> handler) : IProgress<T>
    {
        public void Report(T value) => handler(value);
    }

    private sealed class DelayedTestEngine(EngineKind kind, TimeSpan delay) : ITranslationEngine
    {
        public EngineKind Kind => kind;
        public string DisplayName => kind.ToString();
        public bool IsConfigured => true;

        public async IAsyncEnumerable<string> TranslateAsync(
            TranslationRequest request,
            [System.Runtime.CompilerServices.EnumeratorCancellation] CancellationToken ct = default)
        {
            await Task.Delay(delay, ct);
            yield return "too late";
        }
    }

    private sealed class FakeBrowserAuthorizer(
        Func<IReadOnlyDictionary<string, string>, (Uri Callback, string Redirect)> handler)
        : IChatGptBrowserAuthorizer
    {
        public Task<(Uri CallbackUrl, string RedirectUri)> AuthorizeAsync(
            IReadOnlyDictionary<string, string> parameters,
            CancellationToken ct = default) =>
            Task.FromResult(handler(parameters));
    }

    private sealed class FakeClaudeLauncher : IClaudeProcessLauncher
    {
        public int LaunchCount { get; private set; }
        public FakeClaudeProcess? LastProcess { get; private set; }

        public IClaudeProcess Launch(string executablePath, IReadOnlyList<string> arguments)
        {
            LaunchCount++;
            LastProcess = new FakeClaudeProcess();
            return LastProcess;
        }
    }

    private sealed class FakeClaudeProcess : IClaudeProcess
    {
        private readonly Queue<string> _outboundLines = new();
        private int _sessionCounter;
        public List<string> SentPrompts { get; } = [];
        public bool IsTerminated { get; private set; }

        public Task SendLineAsync(string jsonLine, CancellationToken ct = default)
        {
            SentPrompts.Add(jsonLine);
            _sessionCounter++;
            if (!jsonLine.Contains("\"/clear\"", StringComparison.Ordinal))
            {
                _outboundLines.Enqueue("{\"type\":\"stream_event\",\"event\":{\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"会议在 \"}}}");
                _outboundLines.Enqueue("{\"type\":\"stream_event\",\"event\":{\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"9:30 开始。\"}}}");
            }

            _outboundLines.Enqueue($"{{\"type\":\"result\",\"is_error\":false,\"stop_reason\":\"end_turn\",\"session_id\":\"sess-{_sessionCounter}\"}}");
            return Task.CompletedTask;
        }

        public Task<string?> ReadLineAsync(CancellationToken ct = default)
        {
            ct.ThrowIfCancellationRequested();
            return Task.FromResult(_outboundLines.Count > 0 ? _outboundLines.Dequeue() : null);
        }

        public void Terminate() => IsTerminated = true;
        public void Dispose() => Terminate();
    }

    private sealed class BlockingClaudeLauncher(
        TaskCompletionSource firstStarted,
        TaskCompletionSource releaseFirst,
        TaskCompletionSource secondLaunched)
        : IClaudeProcessLauncher
    {
        public int LaunchCount { get; private set; }
        public BlockingClaudeProcess? FirstProcess { get; private set; }

        public IClaudeProcess Launch(string executablePath, IReadOnlyList<string> arguments)
        {
            LaunchCount++;
            if (LaunchCount == 1)
            {
                FirstProcess = new BlockingClaudeProcess(firstStarted, releaseFirst);
                return FirstProcess;
            }

            secondLaunched.TrySetResult();
            return new CleanSecondClaudeProcess();
        }
    }

    private sealed class ClearPhaseBlockingLauncher(
        TaskCompletionSource clearStarted,
        TaskCompletionSource releaseClear)
        : IClaudeProcessLauncher
    {
        public int LaunchCount { get; private set; }
        public ClearPhaseBlockingProcess? FirstProcess { get; private set; }

        public IClaudeProcess Launch(string executablePath, IReadOnlyList<string> arguments)
        {
            LaunchCount++;
            if (LaunchCount == 1)
            {
                FirstProcess = new ClearPhaseBlockingProcess(clearStarted, releaseClear);
                return FirstProcess;
            }

            return new CleanSecondClaudeProcess();
        }
    }

    private sealed class ClearPhaseBlockingProcess(
        TaskCompletionSource clearStarted,
        TaskCompletionSource releaseClear)
        : IClaudeProcess
    {
        private readonly Queue<string> _lines = new();
        private bool _inClear;
        public bool IsTerminated { get; private set; }

        public Task SendLineAsync(string jsonLine, CancellationToken ct = default)
        {
            if (jsonLine.Contains("\"/clear\"", StringComparison.Ordinal))
            {
                _inClear = true;
                clearStarted.TrySetResult();
            }
            else
            {
                _lines.Enqueue("{\"type\":\"stream_event\",\"event\":{\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"首段译文\"}}}");
                _lines.Enqueue("{\"type\":\"result\",\"is_error\":false,\"stop_reason\":\"end_turn\",\"session_id\":\"first-1\"}");
            }

            return Task.CompletedTask;
        }

        public async Task<string?> ReadLineAsync(CancellationToken ct = default)
        {
            if (_inClear)
            {
                await releaseClear.Task.ConfigureAwait(false);
                ct.ThrowIfCancellationRequested();
                return null;
            }

            return _lines.Count > 0 ? _lines.Dequeue() : null;
        }

        public void Terminate() => IsTerminated = true;
        public void Dispose() => Terminate();
    }

    private sealed class FlakySecretStore : ISecretStore
    {
        private readonly Dictionary<string, string> _values = new(StringComparer.Ordinal);
        public bool FailReads { get; set; }
        public bool FailWrites { get; set; }
        public int DeleteCalls { get; private set; }

        public string? GetSecret(string key)
        {
            if (FailReads) throw new EngineException(EngineErrorKind.NotConfigured, "Cannot read encrypted secrets store.");
            return _values.GetValueOrDefault(key);
        }

        public void SetSecret(string key, string value)
        {
            if (FailWrites) throw new EngineException(EngineErrorKind.NotConfigured, "Cannot write encrypted secrets store.");
            _values[key] = value;
        }

        public void DeleteSecret(string key)
        {
            DeleteCalls++;
            _values.Remove(key);
        }
    }

    private sealed class BlockingClaudeProcess(TaskCompletionSource started, TaskCompletionSource release) : IClaudeProcess
    {
        public bool IsTerminated { get; private set; }

        public Task SendLineAsync(string jsonLine, CancellationToken ct = default)
        {
            started.TrySetResult();
            return Task.CompletedTask;
        }

        public async Task<string?> ReadLineAsync(CancellationToken ct = default)
        {
            await release.Task.ConfigureAwait(false);
            ct.ThrowIfCancellationRequested();
            return null;
        }

        public void Terminate() => IsTerminated = true;
        public void Dispose() => Terminate();
    }

    private sealed class CleanSecondClaudeProcess : IClaudeProcess
    {
        private readonly Queue<string> _lines = new();
        private int _session;

        public Task SendLineAsync(string jsonLine, CancellationToken ct = default)
        {
            _session++;
            if (!jsonLine.Contains("\"/clear\"", StringComparison.Ordinal))
            {
                _lines.Enqueue("{\"type\":\"stream_event\",\"event\":{\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"第二句译文\"}}}");
            }
            _lines.Enqueue($"{{\"type\":\"result\",\"is_error\":false,\"stop_reason\":\"end_turn\",\"session_id\":\"clean-{_session}\"}}");
            return Task.CompletedTask;
        }

        public Task<string?> ReadLineAsync(CancellationToken ct = default) =>
            Task.FromResult(_lines.Count > 0 ? _lines.Dequeue() : null);

        public void Terminate() { }
        public void Dispose() { }
    }
}
