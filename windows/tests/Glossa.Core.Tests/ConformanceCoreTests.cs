using System.Text;
using System.Text.Json;
using Glossa.Core;
using Xunit;

namespace Glossa.Core.Tests;

public sealed class ConformanceCoreTests
{
    private static string ConformanceDir => Path.Combine(AppContext.BaseDirectory, "conformance");

    private static JsonDocument LoadSuite(string fileName)
    {
        var path = Path.Combine(ConformanceDir, fileName);
        Assert.True(File.Exists(path), $"Missing conformance suite file: {path}");
        return JsonDocument.Parse(File.ReadAllBytes(path));
    }

    [Fact]
    public void ConformancePendingLedger_IsEmpty()
    {
        using var doc = LoadSuite("conformance-pending.json");
        Assert.Equal(JsonValueKind.Array, doc.RootElement.ValueKind);
        Assert.Equal(0, doc.RootElement.GetArrayLength());
    }

    [Fact]
    public void AllSixConformanceFiles_ArePresent()
    {
        string[] expectedFiles =
        [
            "language-rules.json",
            "sentence-locator.json",
            "cache-rules.json",
            "trigger-migration.json",
            "sse-parser.json",
            "http-errors.json",
            "speech-rules.json",
        ];

        foreach (var file in expectedFiles)
        {
            Assert.True(File.Exists(Path.Combine(ConformanceDir, file)), $"Expected conformance fixture '{file}' to exist.");
        }
    }

    [Fact]
    public void LanguageRules_ConformanceVectors_AllPass()
    {
        using var doc = LoadSuite("language-rules.json");
        var root = doc.RootElement;
        Assert.Equal("language-rules", root.GetProperty("suite").GetString());

        var targetVectors = root.GetProperty("targetLanguageVectors");
        Assert.True(targetVectors.GetArrayLength() > 0);
        foreach (var vec in targetVectors.EnumerateArray())
        {
            var id = vec.GetProperty("id").GetString()!;
            var text = vec.GetProperty("text").GetString()!;
            var expectedTarget = vec.GetProperty("expectedTarget").GetString()!;

            var actualTarget = TargetLanguageRule.TargetFor(text);
            Assert.True(
                string.Equals(expectedTarget, actualTarget, StringComparison.Ordinal),
                $"[{id}] Expected target '{expectedTarget}' for '{text}', got '{actualTarget}'.");

            if (vec.TryGetProperty("expectedDetectedSource", out var expectedSourceProp) &&
                expectedSourceProp.ValueKind == JsonValueKind.String)
            {
                var expectedSource = expectedSourceProp.GetString()!;
                var actualSource = TargetLanguageRule.Detect(text);
                Assert.True(
                    string.Equals(expectedSource, actualSource, StringComparison.Ordinal),
                    $"[{id}] Expected detected source '{expectedSource}' for '{text}', got '{actualSource}'.");
            }
        }

        var literalVectors = root.GetProperty("imageLiteralVectors");
        Assert.True(literalVectors.GetArrayLength() > 0);
        foreach (var vec in literalVectors.EnumerateArray())
        {
            var id = vec.GetProperty("id").GetString()!;
            var text = vec.GetProperty("text").GetString()!;
            var expectedLiteral = vec.GetProperty("expectedIsLiteral").GetBoolean();

            var actualLiteral = ImageLanguage.IsLiteral(text);
            Assert.True(
                expectedLiteral == actualLiteral,
                $"[{id}] Expected IsLiteral={expectedLiteral} for '{text}', got {actualLiteral}.");
        }
    }

    [Fact]
    public void SentenceLocator_ConformanceVectors_AllPass()
    {
        using var doc = LoadSuite("sentence-locator.json");
        var root = doc.RootElement;
        Assert.Equal("sentence-locator", root.GetProperty("suite").GetString());

        var vectors = root.GetProperty("vectors");
        Assert.True(vectors.GetArrayLength() > 0);

        foreach (var vec in vectors.EnumerateArray())
        {
            var id = vec.GetProperty("id").GetString()!;
            var text = vec.GetProperty("text").GetString()!;
            var pointerIndex = vec.GetProperty("pointerIndex").GetInt32();
            var expectedProp = vec.GetProperty("expected");

            var actual = SentenceLocator.Locate(text, pointerIndex);

            if (expectedProp.ValueKind == JsonValueKind.Null)
            {
                Assert.True(actual is null, $"[{id}] Expected null at index {pointerIndex} in '{text}', got '{actual?.Text}' ('{actual?.FocusWord}').");
                continue;
            }

            Assert.NotNull(actual);
            Assert.Equal(LookupOrigin.Hover, actual.Origin);

            var expectedSentence = expectedProp.GetProperty("sentence").GetString()!;
            var expectedWord = expectedProp.GetProperty("focusWord").GetString()!;
            var rangeObj = expectedProp.GetProperty("focusRange");
            var expectedStart = rangeObj.GetProperty("start").GetInt32();
            var expectedLength = rangeObj.GetProperty("length").GetInt32();

            Assert.True(
                expectedSentence == actual.Text,
                $"[{id}] Expected sentence '{expectedSentence}', got '{actual.Text}'.");
            Assert.True(
                expectedWord == actual.FocusWord,
                $"[{id}] Expected focusWord '{expectedWord}', got '{actual.FocusWord}'.");
            Assert.Equal((expectedStart, expectedLength), actual.FocusRange);
        }
    }

    [Fact]
    public void CacheRules_ConformanceScenarios_AllPass()
    {
        using var doc = LoadSuite("cache-rules.json");
        var root = doc.RootElement;
        Assert.Equal("cache-rules", root.GetProperty("suite").GetString());

        var constants = root.GetProperty("constants");
        Assert.Equal(TranslationCache.DefaultCapacity, constants.GetProperty("defaultCapacity").GetInt32());
        Assert.Equal(TranslationCache.DefaultLifetimeSeconds, constants.GetProperty("defaultLifetimeSeconds").GetInt32());
        Assert.Equal(TranslationCache.MaxInputBytes, constants.GetProperty("maxInputBytes").GetInt32());
        Assert.Equal(TranslationCache.MaxResultBytes, constants.GetProperty("maxResultBytes").GetInt32());

        var scenarios = root.GetProperty("scenarios");
        Assert.True(scenarios.GetArrayLength() > 0);

        foreach (var scenario in scenarios.EnumerateArray())
        {
            var id = scenario.GetProperty("id").GetString()!;
            var capacity = scenario.GetProperty("capacity").GetInt32();
            var lifetimeSeconds = scenario.GetProperty("lifetimeSeconds").GetInt32();
            var cache = new TranslationCache(capacity, TimeSpan.FromSeconds(lifetimeSeconds));

            var stepIdx = 0;
            foreach (var step in scenario.GetProperty("steps").EnumerateArray())
            {
                var op = step.GetProperty("op").GetString()!;
                switch (op)
                {
                    case "retire":
                        cache.Retire();
                        break;

                    case "store":
                    {
                        var text = ResolveStepText(step);
                        var source = step.TryGetProperty("source", out var sp) && sp.ValueKind == JsonValueKind.String ? sp.GetString() : null;
                        var target = step.GetProperty("target").GetString()!;
                        var engine = Enum.Parse<EngineKind>(step.GetProperty("engine").GetString()!, ignoreCase: true);
                        var isTermLookup = step.TryGetProperty("isTermLookup", out var tp) && tp.GetBoolean();
                        var answer = step.GetProperty("answer").GetString()!;

                        var request = new TranslationRequest(text, source, target, isTermLookup);
                        cache.Store(answer, request, engine);
                        break;
                    }

                    case "lookup":
                    {
                        var text = ResolveStepText(step);
                        var source = step.TryGetProperty("source", out var sp) && sp.ValueKind == JsonValueKind.String ? sp.GetString() : null;
                        var target = step.GetProperty("target").GetString()!;
                        var engine = Enum.Parse<EngineKind>(step.GetProperty("engine").GetString()!, ignoreCase: true);
                        var isTermLookup = step.TryGetProperty("isTermLookup", out var tp) && tp.GetBoolean();
                        var expectedProp = step.GetProperty("expectedAnswer");
                        var expected = expectedProp.ValueKind == JsonValueKind.Null ? null : expectedProp.GetString();

                        var request = new TranslationRequest(text, source, target, isTermLookup);
                        var actual = cache.GetResult(request, engine);
                        Assert.True(
                            expected == actual,
                            $"[{id} step {stepIdx}] Expected '{expected ?? "<null>"}', got '{actual ?? "<null>"}'.");
                        break;
                    }

                    case "storeRepeated":
                    {
                        var unit = step.GetProperty("repeatUnit").GetString()!;
                        var count = step.GetProperty("repeatCount").GetInt32();
                        var target = step.GetProperty("target").GetString()!;
                        var engine = Enum.Parse<EngineKind>(step.GetProperty("engine").GetString()!, ignoreCase: true);
                        var ansUnit = step.GetProperty("answerRepeatUnit").GetString()!;
                        var ansCount = step.GetProperty("answerRepeatCount").GetInt32();

                        var text = Repeat(unit, count);
                        var answer = Repeat(ansUnit, ansCount);
                        cache.Store(answer, new TranslationRequest(text, null, target), engine);
                        break;
                    }

                    case "lookupRepeated":
                    {
                        var unit = step.GetProperty("repeatUnit").GetString()!;
                        var count = step.GetProperty("repeatCount").GetInt32();
                        var target = step.GetProperty("target").GetString()!;
                        var engine = Enum.Parse<EngineKind>(step.GetProperty("engine").GetString()!, ignoreCase: true);
                        var expectedHit = step.GetProperty("expectedHit").GetBoolean();

                        var text = Repeat(unit, count);
                        var actual = cache.GetResult(new TranslationRequest(text, null, target), engine);
                        Assert.True(
                            expectedHit == (actual is not null),
                            $"[{id} step {stepIdx}] Expected hit={expectedHit}, got hit={actual is not null}.");
                        break;
                    }

                    default:
                        Assert.Fail($"Unknown cache conformance op '{op}' in scenario '{id}'.");
                        break;
                }

                stepIdx++;
            }
        }
    }

    [Fact]
    public void TriggerMigration_ConformanceVectors_AllPass()
    {
        using var doc = LoadSuite("trigger-migration.json");
        var root = doc.RootElement;
        Assert.Equal("trigger-migration", root.GetProperty("suite").GetString());

        var vectors = root.GetProperty("vectors");
        Assert.True(vectors.GetArrayLength() > 0);

        foreach (var vec in vectors.EnumerateArray())
        {
            var id = vec.GetProperty("id").GetString()!;
            var legacyRaw = vec.GetProperty("legacyJson").GetRawText();
            var expectedObj = vec.GetProperty("expected");

            var migrated = JsonSerializer.Deserialize<TriggerKeys>(legacyRaw, Settings.JsonOptions);
            Assert.NotNull(migrated);

            AssertChordEquals(id, "primary", expectedObj.GetProperty("primary"), migrated.Primary);
            AssertChordEquals(id, "anywhere", expectedObj.GetProperty("anywhere"), migrated.Anywhere);
            AssertChordEquals(id, "input", expectedObj.GetProperty("input"), migrated.Input);
            AssertChordEquals(id, "image", expectedObj.GetProperty("image"), migrated.Image);
            AssertChordEquals(id, "selectText", expectedObj.GetProperty("selectText"), migrated.SelectText);
            AssertChordEquals(id, "reopen", expectedObj.GetProperty("reopen"), migrated.Reopen);
        }
    }

    [Fact]
    public void SpeechRules_ConformanceVectors_AllPass()
    {
        using var doc = LoadSuite("speech-rules.json");
        var root = doc.RootElement;

        foreach (var item in root.GetProperty("normalizationCases").EnumerateArray())
        {
            var id = item.GetProperty("id").GetString()!;
            var actual = SpeechTextFrontEnd.Normalize(item.GetProperty("input").GetString()!, item.GetProperty("lang").GetString()!);
            Assert.True(actual == item.GetProperty("expected").GetString()!, $"[{id}] Got '{actual}'.");
        }

        foreach (var item in root.GetProperty("chunkingCases").EnumerateArray())
        {
            var chunks = SpeechTextFrontEnd.ChunkForStreaming(item.GetProperty("input").GetString()!, item.GetProperty("lang").GetString()!);
            if (item.TryGetProperty("expectedChunks", out var exact))
            {
                Assert.Equal(exact.EnumerateArray().Select(e => e.GetString()!).ToArray(), chunks);
            }
            if (item.TryGetProperty("expectedMinChunks", out var minCount))
            {
                Assert.True(chunks.Count >= minCount.GetInt32());
            }
            if (item.TryGetProperty("firstChunkMaxLength", out var maxFirst))
            {
                Assert.True(chunks[0].Length <= maxFirst.GetInt32());
            }
        }

        foreach (var item in root.GetProperty("segmentationCases").EnumerateArray())
        {
            var segs = SpeechTextFrontEnd.SegmentByScript(item.GetProperty("input").GetString()!, item.GetProperty("hostLang").GetString()!);
            var expected = item.GetProperty("expectedLangs").EnumerateArray().Select(e => e.GetString()!).ToArray();
            Assert.Equal(expected, segs.Select(s => s.Language).ToArray());
        }

        foreach (var item in root.GetProperty("routingCases").EnumerateArray())
        {
            var packProp = item.GetProperty("installedNeuralPack");
            string? pack = packProp.ValueKind == JsonValueKind.String ? packProp.GetString() : null;
            var plan = SpeechRoutingPolicy.Plan(
                item.GetProperty("cloudSpeechEnabled").GetBoolean(),
                item.GetProperty("cloudProviderReady").GetBoolean(),
                pack is not null ? [pack] : [],
                pack,
                item.GetProperty("language").GetString()!);
            Assert.Equal(item.GetProperty("expectedPrimary").GetString(), SpeechCatalog.BackendProtocolName(plan.Primary));
            var expFb = item.GetProperty("expectedFallback");
            string? expectedFallback = expFb.ValueKind == JsonValueKind.String ? expFb.GetString() : null;
            Assert.Equal(expectedFallback, plan.Fallback is { } fb ? SpeechCatalog.BackendProtocolName(fb) : null);
            Assert.Equal(item.GetProperty("allowNetwork").GetBoolean(), plan.AllowNetwork);
        }

        var cache = new SpeechAudioCache(capacity: 2, maxTotalBytes: 32, lifetime: TimeSpan.FromSeconds(60));
        var k1 = SpeechAudioCache.CacheKey.TryCreate("a", "en", SpeechBackendKind.LocalNeural, "v", 1.0)!.Value;
        var k2 = SpeechAudioCache.CacheKey.TryCreate("A", "en", SpeechBackendKind.LocalNeural, "v", 1.0)!.Value;
        var k3 = SpeechAudioCache.CacheKey.TryCreate("b", "en", SpeechBackendKind.LocalNeural, "v", 1.0)!.Value;
        cache.Store(k1, new SpeechAudioClip([0.1f, 0.2f, 0.3f, 0.4f], 24000));
        cache.Store(k2, new SpeechAudioClip([0.5f, 0.6f, 0.7f, 0.8f], 24000));
        Assert.Equal(0.1f, cache.TryGet(k1)!.Samples[0]);
        Assert.Equal(0.5f, cache.TryGet(k2)!.Samples[0]);
        cache.Store(k3, new SpeechAudioClip([0.9f, 1.0f, 0.1f, 0.2f], 24000));
        Assert.Equal(2, cache.Count);
        Assert.Null(cache.TryGet(k1));
        Assert.NotNull(cache.TryGet(k2));
        cache.Retire();
        cache.Store(k1, new SpeechAudioClip([0.1f], 24000));
        Assert.Equal(0, cache.Count);
    }

    private static void AssertChordEquals(string id, string field, JsonElement expectedProp, LogicalKeyChord? actual)
    {
        if (expectedProp.ValueKind == JsonValueKind.Null)
        {
            Assert.True(actual is null, $"[{id}.{field}] Expected null, got '{actual}'.");
            return;
        }

        var expectedChord = LogicalKeyChord.Parse(expectedProp.GetString()!);
        Assert.True(
            expectedChord == actual,
            $"[{id}.{field}] Expected '{expectedChord}', got '{actual?.ToString() ?? "<null>"}'.");
    }

    private static string ResolveStepText(JsonElement step)
    {
        if (step.TryGetProperty("textUtf8Hex", out var hexProp) && hexProp.ValueKind == JsonValueKind.String)
        {
            var bytes = Convert.FromHexString(hexProp.GetString()!);
            return Encoding.UTF8.GetString(bytes);
        }

        return step.GetProperty("text").GetString()!;
    }

    private static string Repeat(string unit, int count)
    {
        var sb = new StringBuilder(unit.Length * count);
        for (var i = 0; i < count; i++)
        {
            sb.Append(unit);
        }
        return sb.ToString();
    }
}
