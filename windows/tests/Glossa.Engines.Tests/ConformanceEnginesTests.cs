using System.Text;
using System.Text.Json;
using Glossa.Core;
using Glossa.Engines;
using Xunit;

namespace Glossa.Engines.Tests;

public sealed class ConformanceEnginesTests
{
    private static string ConformanceDir => Path.Combine(AppContext.BaseDirectory, "conformance");

    private static JsonDocument LoadSuite(string fileName)
    {
        var path = Path.Combine(ConformanceDir, fileName);
        Assert.True(File.Exists(path), $"Missing conformance suite file: {path}");
        return JsonDocument.Parse(File.ReadAllBytes(path));
    }

    [Fact]
    public void SseParser_ConformanceVectors_AllPass()
    {
        using var doc = LoadSuite("sse-parser.json");
        var root = doc.RootElement;
        Assert.Equal("sse-parser", root.GetProperty("suite").GetString());

        var vectors = root.GetProperty("vectors");
        Assert.True(vectors.GetArrayLength() > 0);

        foreach (var vec in vectors.EnumerateArray())
        {
            var id = vec.GetProperty("id").GetString()!;
            var formatStr = vec.GetProperty("format").GetString()!;
            var format = formatStr.ToLowerInvariant() switch
            {
                "completions" => SseFormat.Completions,
                "responses" => SseFormat.Responses,
                "gemini" => SseFormat.Gemini,
                _ => throw new InvalidOperationException($"Unknown SSE format '{formatStr}'."),
            };

            var expectEofError = vec.TryGetProperty("expectEndOfStreamError", out var eofProp) && eofProp.GetBoolean();
            var expected = vec.GetProperty("expected");
            var expectedStatus = expected.GetProperty("status").GetString()!;

            var parser = new SseParser(format);
            var pieces = new List<string>();
            EngineException? caught = null;

            try
            {
                foreach (var chunk in vec.GetProperty("chunks").EnumerateArray())
                {
                    byte[] rawBytes;
                    if (chunk.TryGetProperty("hexBytes", out var hexProp))
                    {
                        rawBytes = Convert.FromHexString(hexProp.GetString()!);
                    }
                    else
                    {
                        rawBytes = Encoding.UTF8.GetBytes(chunk.GetProperty("utf8").GetString()!);
                    }

                    pieces.AddRange(parser.Append(rawBytes));
                }

                if (expectEofError)
                {
                    parser.CompleteStream();
                }
            }
            catch (EngineException ex)
            {
                caught = ex;
            }

            if (expectedStatus == "ok")
            {
                Assert.True(caught is null, $"[{id}] Expected success, but caught {caught?.Kind}: {caught?.Message}");
                var expectedPieces = expected.GetProperty("pieces")
                    .EnumerateArray()
                    .Select(e => e.GetString()!)
                    .ToList();
                var expectedText = expected.GetProperty("text").GetString()!;
                var expectedCompleted = expected.GetProperty("completed").GetBoolean();

                Assert.Equal(expectedPieces, pieces);
                Assert.Equal(expectedText, string.Concat(pieces));
                Assert.Equal(expectedCompleted, parser.Completed);
            }
            else
            {
                var expectedErrorKind = Enum.Parse<EngineErrorKind>(expected.GetProperty("errorKind").GetString()!, ignoreCase: true);
                Assert.True(caught is not null, $"[{id}] Expected EngineException({expectedErrorKind}), but stream succeeded.");
                Assert.True(
                    expectedErrorKind == caught.Kind,
                    $"[{id}] Expected error kind {expectedErrorKind}, got {caught.Kind} ({caught.Message}).");
            }
        }
    }

    [Fact]
    public void HttpErrors_And_EndpointValidation_ConformanceVectors_AllPass()
    {
        using var doc = LoadSuite("http-errors.json");
        var root = doc.RootElement;
        Assert.Equal("http-errors", root.GetProperty("suite").GetString());

        var statusVectors = root.GetProperty("httpStatusVectors");
        Assert.True(statusVectors.GetArrayLength() > 0);

        foreach (var vec in statusVectors.EnumerateArray())
        {
            var id = vec.GetProperty("id").GetString()!;
            var provider = vec.GetProperty("provider").GetString()!;
            var status = vec.GetProperty("status").GetInt32();
            var body = Encoding.UTF8.GetBytes(vec.GetProperty("body").GetString() ?? string.Empty);
            var expectedKind = Enum.Parse<EngineErrorKind>(vec.GetProperty("expectedErrorKind").GetString()!, ignoreCase: true);

            var mapped = SafeHttp.MapHttpFailure(status, body, provider);
            Assert.True(
                expectedKind == mapped.Kind,
                $"[{id}] Expected {expectedKind} for HTTP {status} ({provider}), got {mapped.Kind}.");

            if (vec.TryGetProperty("mustNotContainInMessage", out var forbiddenArr) &&
                forbiddenArr.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in forbiddenArr.EnumerateArray())
                {
                    var forbidden = item.GetString()!;
                    Assert.DoesNotContain(forbidden, mapped.Message, StringComparison.OrdinalIgnoreCase);
                }
            }
        }

        var endpointVectors = root.GetProperty("endpointValidationVectors");
        Assert.True(endpointVectors.GetArrayLength() > 0);

        foreach (var vec in endpointVectors.EnumerateArray())
        {
            var id = vec.GetProperty("id").GetString()!;
            var baseUrl = vec.GetProperty("baseUrl").GetString()!;
            var path = vec.GetProperty("path").GetString()!;
            var expectedValid = vec.GetProperty("expectedValid").GetBoolean();

            if (expectedValid)
            {
                var expectedUrl = vec.GetProperty("expectedResolvedUrl").GetString()!;
                var resolved = SafeHttp.ResolveEndpoint(baseUrl, path);
                Assert.True(
                    string.Equals(expectedUrl, resolved.AbsoluteUri, StringComparison.Ordinal),
                    $"[{id}] Expected URL '{expectedUrl}', got '{resolved.AbsoluteUri}'.");
            }
            else
            {
                var expectedKind = Enum.Parse<EngineErrorKind>(vec.GetProperty("expectedErrorKind").GetString()!, ignoreCase: true);
                var ex = Assert.Throws<EngineException>(() => SafeHttp.ResolveEndpoint(baseUrl, path));
                Assert.Equal(expectedKind, ex.Kind);
            }
        }
    }
}
