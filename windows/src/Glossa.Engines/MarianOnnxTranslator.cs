using System.Buffers.Binary;
using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Glossa.Core;
using Microsoft.ML.OnnxRuntime;
using Microsoft.ML.OnnxRuntime.Tensors;

namespace Glossa.Engines;

public sealed class SentencePieceUnigramModel
{
    public const char SpaceSymbol = '\u2581';

    private sealed class TrieNode
    {
        public Dictionary<char, TrieNode>? Children;
        public string? Piece;
        public float Score;
        public bool HasPiece;
    }

    private readonly TrieNode _root = new();
    private readonly Dictionary<byte, string> _byteFallbackPieces = new();
    private readonly float _unkPenaltyScore;

    public int PieceCount { get; }

    private SentencePieceUnigramModel(List<(string Piece, float Score, int Type)> pieces)
    {
        PieceCount = pieces.Count;
        var minScore = 0f;

        foreach (var (piece, score, type) in pieces)
        {
            if (string.IsNullOrEmpty(piece))
            {
                continue;
            }

            // WHY: SentencePiece model files store these piece types as integers in the protobuf.
            if (type == 6 && TryParseBytePiece(piece, out var b))
            {
                _byteFallbackPieces[b] = piece;
                continue;
            }

            if (type is not (1 or 4))
            {
                continue;
            }

            if (score < minScore)
            {
                minScore = score;
            }

            var effectiveScore = type == 4 ? 0f : score;
            InsertTrie(piece, effectiveScore);
        }

        _unkPenaltyScore = minScore - 10.0f;
    }

    public static SentencePieceUnigramModel Load(string spmFilePath)
    {
        var bytes = File.ReadAllBytes(spmFilePath);
        return ParseFromProto(bytes);
    }

    public static SentencePieceUnigramModel ParseFromProto(ReadOnlySpan<byte> protoBytes)
    {
        var pieces = new List<(string Piece, float Score, int Type)>(32768);
        var pos = 0;

        while (pos < protoBytes.Length)
        {
            var tag = ReadVarint(protoBytes, ref pos);
            var fieldNumber = (int)(tag >> 3);
            var wireType = (int)(tag & 0x7);

            if (fieldNumber == 1 && wireType == 2)
            {
                var length = (int)ReadVarint(protoBytes, ref pos);
                if (length < 0 || pos + length > protoBytes.Length)
                {
                    throw new EngineException(EngineErrorKind.InvalidResponse, "Corrupted SentencePiece model file.");
                }

                var slice = protoBytes.Slice(pos, length);
                pos += length;
                pieces.Add(ParseSentencePieceEntry(slice));
            }
            else
            {
                SkipWireValue(protoBytes, wireType, ref pos);
            }
        }

        if (pieces.Count == 0)
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "SentencePiece model contained no vocabulary pieces.");
        }

        return new SentencePieceUnigramModel(pieces);
    }

    private static (string Piece, float Score, int Type) ParseSentencePieceEntry(ReadOnlySpan<byte> entryBytes)
    {
        var piece = string.Empty;
        var score = 0f;
        var type = 1;
        var pos = 0;

        while (pos < entryBytes.Length)
        {
            var tag = ReadVarint(entryBytes, ref pos);
            var fieldNumber = (int)(tag >> 3);
            var wireType = (int)(tag & 0x7);

            switch (fieldNumber)
            {
                case 1 when wireType == 2:
                {
                    var len = (int)ReadVarint(entryBytes, ref pos);
                    piece = Encoding.UTF8.GetString(entryBytes.Slice(pos, len));
                    pos += len;
                    break;
                }
                case 2 when wireType == 5:
                {
                    score = BinaryPrimitives.ReadSingleLittleEndian(entryBytes.Slice(pos, 4));
                    pos += 4;
                    break;
                }
                case 3 when wireType == 0:
                {
                    type = (int)ReadVarint(entryBytes, ref pos);
                    break;
                }
                default:
                    SkipWireValue(entryBytes, wireType, ref pos);
                    break;
            }
        }

        return (piece, score, type);
    }

    private static ulong ReadVarint(ReadOnlySpan<byte> buffer, ref int pos)
    {
        ulong result = 0;
        var shift = 0;
        while (pos < buffer.Length)
        {
            var b = buffer[pos++];
            result |= (ulong)(b & 0x7F) << shift;
            if ((b & 0x80) == 0)
            {
                return result;
            }
            shift += 7;
            if (shift >= 64)
            {
                throw new EngineException(EngineErrorKind.InvalidResponse, "Malformed varint in SentencePiece protobuf.");
            }
        }

        throw new EngineException(EngineErrorKind.InvalidResponse, "Unexpected EOF in SentencePiece protobuf.");
    }

    private static void SkipWireValue(ReadOnlySpan<byte> buffer, int wireType, ref int pos)
    {
        switch (wireType)
        {
            case 0:
                _ = ReadVarint(buffer, ref pos);
                break;
            case 1:
                pos += 8;
                break;
            case 2:
                var len = (int)ReadVarint(buffer, ref pos);
                pos += len;
                break;
            case 5:
                pos += 4;
                break;
            default:
                throw new EngineException(EngineErrorKind.InvalidResponse, $"Unsupported protobuf wire type {wireType}.");
        }
    }

    private static bool TryParseBytePiece(string piece, out byte value)
    {
        if (piece.Length == 6 &&
            piece.StartsWith("<0x", StringComparison.Ordinal) &&
            piece.EndsWith('>') &&
            byte.TryParse(piece.AsSpan(3, 2), NumberStyles.HexNumber, CultureInfo.InvariantCulture, out value))
        {
            return true;
        }

        value = 0;
        return false;
    }

    private void InsertTrie(string piece, float score)
    {
        var node = _root;
        foreach (var ch in piece)
        {
            node.Children ??= new Dictionary<char, TrieNode>();
            if (!node.Children.TryGetValue(ch, out var next))
            {
                next = new TrieNode();
                node.Children[ch] = next;
            }
            node = next;
        }

        if (!node.HasPiece || score > node.Score)
        {
            node.Piece = piece;
            node.Score = score;
            node.HasPiece = true;
        }
    }

    public static string NormalizeInput(string text)
    {
        if (string.IsNullOrWhiteSpace(text))
        {
            return string.Empty;
        }

        // WHY: Match SentencePiece's NFKC normalization, collapsed whitespace and dummy prefix.
        var nfkc = text.Normalize(NormalizationForm.FormKC);
        var sb = new StringBuilder(nfkc.Length + 2);
        var previousWasSpace = true;

        foreach (var ch in nfkc)
        {
            if (char.IsControl(ch) && ch is not ('\t' or '\n' or '\r'))
            {
                continue;
            }

            if (char.IsWhiteSpace(ch))
            {
                if (!previousWasSpace)
                {
                    sb.Append(' ');
                    previousWasSpace = true;
                }
            }
            else
            {
                sb.Append(ch);
                previousWasSpace = false;
            }
        }

        if (sb.Length > 0 && sb[^1] == ' ')
        {
            sb.Length--;
        }

        if (sb.Length == 0)
        {
            return string.Empty;
        }

        var prefixed = new StringBuilder(sb.Length + 1);
        prefixed.Append(SpaceSymbol);
        for (var i = 0; i < sb.Length; i++)
        {
            prefixed.Append(sb[i] == ' ' ? SpaceSymbol : sb[i]);
        }

        return prefixed.ToString();
    }

    public IReadOnlyList<string> EncodePieces(string text)
    {
        var normalized = NormalizeInput(text);
        if (normalized.Length == 0)
        {
            return [];
        }

        var n = normalized.Length;
        var bestScore = new float[n + 1];
        var backStart = new int[n + 1];
        var backPiece = new string?[n + 1];

        Array.Fill(bestScore, float.NegativeInfinity);
        bestScore[0] = 0f;

        var i = 0;
        while (i < n)
        {
            var baseScore = bestScore[i];
            if (!float.IsNegativeInfinity(baseScore))
            {
                var matchedAny = false;
                var node = _root;
                for (var j = i; j < n; j++)
                {
                    if (node.Children is null || !node.Children.TryGetValue(normalized[j], out var next))
                    {
                        break;
                    }

                    node = next;
                    if (node.HasPiece)
                    {
                        matchedAny = true;
                        var endIdx = j + 1;
                        var candidateScore = baseScore + node.Score;
                        if (candidateScore > bestScore[endIdx])
                        {
                            bestScore[endIdx] = candidateScore;
                            backStart[endIdx] = i;
                            backPiece[endIdx] = node.Piece;
                        }
                    }
                }

                var runeLen = char.IsHighSurrogate(normalized[i]) && i + 1 < n && char.IsLowSurrogate(normalized[i + 1]) ? 2 : 1;
                var unkEnd = i + runeLen;
                if (!matchedAny || float.IsNegativeInfinity(bestScore[unkEnd]))
                {
                    var unkScore = baseScore + _unkPenaltyScore;
                    if (unkScore > bestScore[unkEnd])
                    {
                        bestScore[unkEnd] = unkScore;
                        backStart[unkEnd] = i;
                        backPiece[unkEnd] = normalized.Substring(i, runeLen);
                    }
                }
            }

            // WHY: An unknown non-BMP character still occupies a single Unicode scalar.
            i += char.IsHighSurrogate(normalized[i]) && i + 1 < n && char.IsLowSurrogate(normalized[i + 1]) ? 2 : 1;
        }

        var reversed = new List<string>();
        var cursor = n;
        while (cursor > 0)
        {
            var start = backStart[cursor];
            var piece = backPiece[cursor] ?? normalized[start..cursor];

            reversed.Add(piece);
            cursor = start;
        }

        reversed.Reverse();

        if (_byteFallbackPieces.Count == 0)
        {
            return reversed;
        }

        var finalPieces = new List<string>(reversed.Count);
        foreach (var p in reversed)
        {
            if (ContainsExactPiece(p))
            {
                finalPieces.Add(p);
            }
            else
            {
                foreach (var b in Encoding.UTF8.GetBytes(p))
                {
                    finalPieces.Add(_byteFallbackPieces.TryGetValue(b, out var bp) ? bp : p);
                }
            }
        }

        return finalPieces;
    }

    private bool ContainsExactPiece(string piece)
    {
        var node = _root;
        foreach (var ch in piece)
        {
            if (node.Children is null || !node.Children.TryGetValue(ch, out var next))
            {
                return false;
            }
            node = next;
        }
        return node.HasPiece;
    }
}

public sealed class MarianModelConfig
{
    public int DecoderStartTokenId { get; init; } = 65000;
    public int PadTokenId { get; init; } = 65000;
    public int EosTokenId { get; init; } = 0;
    public int UnkTokenId { get; init; } = 1;
    public int MaxLength { get; init; } = 512;
    public int VocabSize { get; init; } = 65001;
    public HashSet<int> BadTokenIds { get; init; } = [65000];

    public static MarianModelConfig Load(string configJsonPath)
    {
        using var doc = JsonDocument.Parse(File.ReadAllBytes(configJsonPath));
        var root = doc.RootElement;

        var decStart = GetInt(root, "decoder_start_token_id", 65000);
        var pad = GetInt(root, "pad_token_id", 65000);
        var eos = GetInt(root, "eos_token_id", 0);
        var maxLen = Math.Clamp(GetInt(root, "max_length", 512), 32, 512);
        var vocabSize = GetInt(root, "decoder_vocab_size", GetInt(root, "vocab_size", 65001));

        var badIds = new HashSet<int> { pad };
        if (root.TryGetProperty("bad_words_ids", out var badArr) && badArr.ValueKind == JsonValueKind.Array)
        {
            foreach (var seq in badArr.EnumerateArray())
            {
                if (seq.ValueKind == JsonValueKind.Array && seq.GetArrayLength() == 1 && seq[0].TryGetInt32(out var badId))
                {
                    badIds.Add(badId);
                }
            }
        }

        return new MarianModelConfig
        {
            DecoderStartTokenId = decStart,
            PadTokenId = pad,
            EosTokenId = eos,
            MaxLength = maxLen,
            VocabSize = vocabSize,
            BadTokenIds = badIds,
        };
    }

    private static int GetInt(JsonElement root, string name, int fallback) =>
        root.TryGetProperty(name, out var prop) && prop.TryGetInt32(out var val) ? val : fallback;
}

public sealed class MarianOnnxTranslator : IDisposable
{
    private readonly InferenceSession _encoderSession;
    private readonly InferenceSession _decoderSession;
    private readonly SentencePieceUnigramModel _sourceSpm;
    private readonly Dictionary<string, int> _tokenToId;
    private readonly string?[] _idToToken;
    private readonly MarianModelConfig _config;
    private int _disposed;

    public string PairDirectory { get; }

    private MarianOnnxTranslator(
        string pairDirectory,
        InferenceSession encoderSession,
        InferenceSession decoderSession,
        SentencePieceUnigramModel sourceSpm,
        Dictionary<string, int> tokenToId,
        string?[] idToToken,
        MarianModelConfig config)
    {
        PairDirectory = pairDirectory;
        _encoderSession = encoderSession;
        _decoderSession = decoderSession;
        _sourceSpm = sourceSpm;
        _tokenToId = tokenToId;
        _idToToken = idToToken;
        _config = config;
    }

    public static MarianOnnxTranslator LoadFromDirectory(string pairDirectory)
    {
        var encoderPath = Path.Combine(pairDirectory, BergamotPackManager.EncoderFileName);
        var decoderPath = Path.Combine(pairDirectory, BergamotPackManager.DecoderFileName);
        var vocabPath = Path.Combine(pairDirectory, BergamotPackManager.VocabJsonFileName);
        var sourceSpmPath = Path.Combine(pairDirectory, BergamotPackManager.SourceSpmFileName);
        var configPath = Path.Combine(pairDirectory, BergamotPackManager.ConfigJsonFileName);

        var config = MarianModelConfig.Load(configPath);
        var sourceSpm = SentencePieceUnigramModel.Load(sourceSpmPath);
        var (tokenToId, idToToken) = LoadVocabJson(vocabPath, config.VocabSize);

        using var sessionOptions = new SessionOptions
        {
            GraphOptimizationLevel = GraphOptimizationLevel.ORT_ENABLE_ALL,
            ExecutionMode = ExecutionMode.ORT_SEQUENTIAL,
            IntraOpNumThreads = Math.Clamp(Environment.ProcessorCount / 2, 1, 4),
            InterOpNumThreads = 1,
            LogSeverityLevel = OrtLoggingLevel.ORT_LOGGING_LEVEL_ERROR,
        };

        var encoder = new InferenceSession(encoderPath, sessionOptions);
        try
        {
            var decoder = new InferenceSession(decoderPath, sessionOptions);
            return new MarianOnnxTranslator(pairDirectory, encoder, decoder, sourceSpm, tokenToId, idToToken, config);
        }
        catch
        {
            encoder.Dispose();
            throw;
        }
    }

    private static (Dictionary<string, int> TokenToId, string?[] IdToToken) LoadVocabJson(string vocabPath, int configuredVocabSize)
    {
        using var doc = JsonDocument.Parse(File.ReadAllBytes(vocabPath));
        var map = new Dictionary<string, int>(configuredVocabSize, StringComparer.Ordinal);
        var maxId = configuredVocabSize - 1;

        foreach (var prop in doc.RootElement.EnumerateObject())
        {
            if (prop.Value.TryGetInt32(out var id) && id >= 0)
            {
                map[prop.Name] = id;
                if (id > maxId) maxId = id;
            }
        }

        var reverse = new string?[maxId + 1];
        foreach (var (tok, id) in map)
        {
            reverse[id] = tok;
        }

        return (map, reverse);
    }

    public string Translate(string text, string targetLanguage, int beamSize = 2, CancellationToken ct = default)
    {
        ObjectDisposedException.ThrowIf(Volatile.Read(ref _disposed) != 0, this);
        ct.ThrowIfCancellationRequested();

        if (string.IsNullOrWhiteSpace(text))
        {
            return text;
        }

        var targetIsChinese = TargetLanguageRule.IsChineseId(targetLanguage);
        var lines = text.Replace("\r\n", "\n", StringComparison.Ordinal).Split('\n');
        var translatedLines = new List<string>(lines.Length);

        foreach (var line in lines)
        {
            ct.ThrowIfCancellationRequested();
            if (string.IsNullOrWhiteSpace(line))
            {
                translatedLines.Add(string.Empty);
                continue;
            }

            if (ImageLanguage.IsLiteral(line.Trim()))
            {
                translatedLines.Add(line.Trim());
                continue;
            }

            var segments = SplitIntoSentences(line);
            var segOutputs = new List<string>(segments.Count);
            foreach (var seg in segments)
            {
                ct.ThrowIfCancellationRequested();
                if (ImageLanguage.IsLiteral(seg))
                {
                    segOutputs.Add(seg);
                    continue;
                }

                var outSeg = TranslatePreservingCodes(seg, targetLanguage, beamSize, ct);
                if (!string.IsNullOrWhiteSpace(outSeg))
                {
                    segOutputs.Add(outSeg);
                }
            }

            var joiner = targetIsChinese ? string.Empty : " ";
            if (targetIsChinese && segOutputs.Count > 1)
            {
                for (var s = 0; s < segOutputs.Count - 1; s++)
                {
                    var segText = segOutputs[s];
                    if (segText.Length > 0 && !EndsWithSentencePunctuation(segText[^1]))
                    {
                        segOutputs[s] = segText + "。";
                    }
                }
            }
            translatedLines.Add(string.Join(joiner, segOutputs));
        }

        return string.Join("\n", translatedLines);
    }

    private static readonly Regex InlineCode = new(
        @"(?<![A-Za-z0-9_@/-])[A-Z0-9][A-Z0-9_-]{2,30}[A-Z0-9](?![A-Za-z0-9_@/-])");

    private string TranslatePreservingCodes(string sentence, string targetLanguage, int beamSize, CancellationToken ct)
    {
        if (!sentence.AsSpan().ContainsAnyInRange('0', '9'))
        {
            return TranslateSingleSentence(sentence, targetLanguage, beamSize, ct);
        }

        // WHY: Marian can translate or drop letters inside booking codes. Short neutral labels
        // keep the surrounding sentence intact without asking the model to spell the code.
        var codes = new Dictionary<string, string>(StringComparer.Ordinal);
        var masked = InlineCode.Replace(sentence, match =>
        {
            var text = match.Value;
            if (!text.Any(char.IsAsciiLetterUpper) || !ImageLanguage.IsLiteral(text))
            {
                return text;
            }

            var label = FormattableString.Invariant($"ZX{codes.Count + 1:D2}");
            codes.Add(label, text);
            return label;
        });

        if (codes.Count > 0)
        {
            var translation = TranslateSingleSentence(masked, targetLanguage, beamSize, ct);
            var invalid = false;
            var restored = InlineCode.Replace(translation, match =>
            {
                if (codes.Remove(match.Value, out var code))
                {
                    return code;
                }

                invalid |= match.Value.StartsWith("ZX", StringComparison.Ordinal);
                return match.Value;
            });

            // WHY: If a label was lost or duplicated, discard the masked attempt entirely.
            if (!invalid && codes.Count == 0)
            {
                return restored;
            }
            ct.ThrowIfCancellationRequested();
        }

        return TranslateSingleSentence(sentence, targetLanguage, beamSize, ct);
    }

    private string TranslateSingleSentence(string sentence, string targetLanguage, int beamSize, CancellationToken ct)
    {
        var inputIds = EncodeInputIds(sentence, targetLanguage);
        if (inputIds.Length == 0)
        {
            return string.Empty;
        }

        var seqLen = inputIds.Length;
        var attentionMask = new long[seqLen];
        Array.Fill(attentionMask, 1L);

        var inputIdsTensor = new DenseTensor<long>(inputIds, [1, seqLen]);
        var attentionMaskTensor = new DenseTensor<long>(attentionMask, [1, seqLen]);

        var encoderInputs = new List<NamedOnnxValue>(2)
        {
            NamedOnnxValue.CreateFromTensor("input_ids", inputIdsTensor),
            NamedOnnxValue.CreateFromTensor("attention_mask", attentionMaskTensor),
        };

        float[] encoderHiddenFlat;
        int hiddenSize;
        using (var encResults = _encoderSession.Run(encoderInputs, ["last_hidden_state"]))
        {
            var hiddenTensor = encResults[0].AsTensor<float>();
            hiddenSize = hiddenTensor.Dimensions[2];
            encoderHiddenFlat = hiddenTensor.ToArray();
        }

        ct.ThrowIfCancellationRequested();

        var maxGenTokens = Math.Clamp(seqLen * 3 + 24, 32, Math.Min(256, _config.MaxLength));
        var effectiveBeam = Math.Clamp(beamSize, 1, 4);
        var generatedIds = effectiveBeam <= 1
            ? RunGreedyDecode(encoderHiddenFlat, attentionMask, seqLen, hiddenSize, maxGenTokens, ct)
            : RunBeamSearchDecode(encoderHiddenFlat, attentionMask, seqLen, hiddenSize, maxGenTokens, effectiveBeam, ct);

        return DecodeTokens(generatedIds, TargetLanguageRule.IsChineseId(targetLanguage));
    }

    private long[] EncodeInputIds(string sentence, string targetLanguage)
    {
        var pieces = _sourceSpm.EncodePieces(sentence);
        if (pieces.Count == 0)
        {
            return [];
        }

        var maxPieces = _config.MaxLength - 3;
        var count = Math.Min(pieces.Count, maxPieces);
        var ids = new List<long>(count + 2);

        // WHY: The English-to-Chinese model chooses its script from the leading language token.
        var languageTag = ResolveTargetLanguageTag(targetLanguage);
        if (languageTag is not null && _tokenToId.TryGetValue(languageTag, out var tagId))
        {
            ids.Add(tagId);
        }

        var unkId = _tokenToId.GetValueOrDefault("<unk>", _config.UnkTokenId);
        for (var i = 0; i < count; i++)
        {
            ids.Add(_tokenToId.GetValueOrDefault(pieces[i], unkId));
        }

        ids.Add(_config.EosTokenId);
        return ids.ToArray();
    }

    private string? ResolveTargetLanguageTag(string targetLanguage)
    {
        var norm = TargetLanguageRule.NormalizeLanguageId(targetLanguage);
        if (string.Equals(norm, TargetLanguageRule.TraditionalChinese, StringComparison.OrdinalIgnoreCase))
        {
            if (_tokenToId.ContainsKey(">>cmn_Hant<<")) return ">>cmn_Hant<<";
            if (_tokenToId.ContainsKey(">>zho_Hant<<")) return ">>zho_Hant<<";
        }
        else if (TargetLanguageRule.IsChineseId(norm))
        {
            if (_tokenToId.ContainsKey(">>cmn_Hans<<")) return ">>cmn_Hans<<";
            if (_tokenToId.ContainsKey(">>zho_Hans<<")) return ">>zho_Hans<<";
        }

        return null;
    }

    private List<int> RunGreedyDecode(
        float[] encoderHiddenFlat,
        long[] encoderAttentionMask,
        int encSeqLen,
        int hiddenSize,
        int maxSteps,
        CancellationToken ct)
    {
        var encHiddenTensor = new DenseTensor<float>(encoderHiddenFlat, [1, encSeqLen, hiddenSize]);
        var encMaskTensor = new DenseTensor<long>(encoderAttentionMask, [1, encSeqLen]);

        var decoderIds = new List<long>(maxSteps + 1) { _config.DecoderStartTokenId };
        var outputIds = new List<int>(maxSteps);

        for (var step = 0; step < maxSteps; step++)
        {
            ct.ThrowIfCancellationRequested();
            var decLen = decoderIds.Count;
            var decInputTensor = new DenseTensor<long>(decoderIds.ToArray(), [1, decLen]);

            var decInputs = new List<NamedOnnxValue>(3)
            {
                NamedOnnxValue.CreateFromTensor("encoder_attention_mask", encMaskTensor),
                NamedOnnxValue.CreateFromTensor("input_ids", decInputTensor),
                NamedOnnxValue.CreateFromTensor("encoder_hidden_states", encHiddenTensor),
            };

            int bestToken;
            using (var results = _decoderSession.Run(decInputs, ["logits"]))
            {
                var logits = results[0].AsTensor<float>();
                var vocabSize = logits.Dimensions[2];
                bestToken = PickArgMaxToken(logits, batchIdx: 0, timeIdx: decLen - 1, vocabSize, forbidEos: step == 0, outputIds);
            }

            if (bestToken == _config.EosTokenId)
            {
                break;
            }

            outputIds.Add(bestToken);
            decoderIds.Add(bestToken);
        }

        return outputIds;
    }

    private sealed class BeamHypothesis
    {
        public required List<long> DecoderIds { get; init; }
        public required List<int> Generated { get; init; }
        public double LogProb { get; init; }
        public bool Finished { get; init; }

        public double NormalizedScore => LogProb / Math.Pow((5.0 + Generated.Count) / 6.0, 0.6);
    }

    private List<int> RunBeamSearchDecode(
        float[] encoderHiddenFlat,
        long[] encoderAttentionMask,
        int encSeqLen,
        int hiddenSize,
        int maxSteps,
        int beamWidth,
        CancellationToken ct)
    {
        var activeBeams = new List<BeamHypothesis>(beamWidth)
        {
            new()
            {
                DecoderIds = [_config.DecoderStartTokenId],
                Generated = [],
                LogProb = 0.0,
                Finished = false,
            },
        };

        var finishedBeams = new List<BeamHypothesis>(beamWidth * 2);

        for (var step = 0; step < maxSteps && activeBeams.Count > 0; step++)
        {
            ct.ThrowIfCancellationRequested();

            var batch = activeBeams.Count;
            var decLen = activeBeams[0].DecoderIds.Count;

            var batchedDecIds = new long[batch * decLen];
            var batchedMask = new long[batch * encSeqLen];
            var batchedHidden = new float[batch * encoderHiddenFlat.Length];

            for (var b = 0; b < batch; b++)
            {
                activeBeams[b].DecoderIds.CopyTo(batchedDecIds, b * decLen);
                Array.Copy(encoderAttentionMask, 0, batchedMask, b * encSeqLen, encSeqLen);
                Array.Copy(encoderHiddenFlat, 0, batchedHidden, b * encoderHiddenFlat.Length, encoderHiddenFlat.Length);
            }

            var decInputs = new List<NamedOnnxValue>(3)
            {
                NamedOnnxValue.CreateFromTensor("encoder_attention_mask", new DenseTensor<long>(batchedMask, [batch, encSeqLen])),
                NamedOnnxValue.CreateFromTensor("input_ids", new DenseTensor<long>(batchedDecIds, [batch, decLen])),
                NamedOnnxValue.CreateFromTensor("encoder_hidden_states", new DenseTensor<float>(batchedHidden, [batch, encSeqLen, hiddenSize])),
            };

            var candidates = new List<BeamHypothesis>(batch * beamWidth * 2);

            using (var results = _decoderSession.Run(decInputs, ["logits"]))
            {
                var logits = results[0].AsTensor<float>();
                var vocabSize = logits.Dimensions[2];
                var topK = beamWidth * 2;

                for (var b = 0; b < batch; b++)
                {
                    var beam = activeBeams[b];
                    var topTokens = PickTopKLogProbs(
                        logits,
                        batchIdx: b,
                        timeIdx: decLen - 1,
                        vocabSize,
                        k: topK,
                        forbidEos: step == 0,
                        beam.Generated);

                    foreach (var (tokenId, tokenLogProb) in topTokens)
                    {
                        var nextLogProb = beam.LogProb + tokenLogProb;
                        if (tokenId == _config.EosTokenId)
                        {
                            finishedBeams.Add(new BeamHypothesis
                            {
                                DecoderIds = beam.DecoderIds,
                                Generated = beam.Generated,
                                LogProb = nextLogProb,
                                Finished = true,
                            });
                        }
                        else
                        {
                            var nextDec = new List<long>(beam.DecoderIds.Count + 1);
                            nextDec.AddRange(beam.DecoderIds);
                            nextDec.Add(tokenId);

                            var nextGen = new List<int>(beam.Generated.Count + 1);
                            nextGen.AddRange(beam.Generated);
                            nextGen.Add(tokenId);

                            candidates.Add(new BeamHypothesis
                            {
                                DecoderIds = nextDec,
                                Generated = nextGen,
                                LogProb = nextLogProb,
                                Finished = false,
                            });
                        }
                    }
                }
            }

            candidates.Sort(static (a, b) => b.LogProb.CompareTo(a.LogProb));
            activeBeams.Clear();
            for (var i = 0; i < candidates.Count && activeBeams.Count < beamWidth; i++)
            {
                activeBeams.Add(candidates[i]);
            }

            if (finishedBeams.Count >= beamWidth && activeBeams.Count > 0)
            {
                var bestFinished = finishedBeams.Max(f => f.NormalizedScore);
                var bestPossibleActive = activeBeams[0].LogProb / Math.Pow((5.0 + activeBeams[0].Generated.Count) / 6.0, 0.6);
                if (bestFinished >= bestPossibleActive)
                {
                    break;
                }
            }
        }

        finishedBeams.AddRange(activeBeams);
        if (finishedBeams.Count == 0)
        {
            return [];
        }

        return finishedBeams
            .OrderByDescending(b => b.NormalizedScore)
            .First()
            .Generated;
    }

    private int PickArgMaxToken(
        Tensor<float> logits,
        int batchIdx,
        int timeIdx,
        int vocabSize,
        bool forbidEos,
        List<int> generatedSoFar)
    {
        var blocked = GetNoRepeatBigramBlockedSet(generatedSoFar);
        var bestId = _config.EosTokenId;
        var bestVal = float.NegativeInfinity;

        for (var v = 0; v < vocabSize; v++)
        {
            if (_config.BadTokenIds.Contains(v) ||
                (forbidEos && v == _config.EosTokenId) ||
                (blocked is not null && blocked.Contains(v)))
            {
                continue;
            }

            var val = logits[batchIdx, timeIdx, v];
            if (val > bestVal)
            {
                bestVal = val;
                bestId = v;
            }
        }

        return bestId;
    }

    private List<(int TokenId, double LogProb)> PickTopKLogProbs(
        Tensor<float> logits,
        int batchIdx,
        int timeIdx,
        int vocabSize,
        int k,
        bool forbidEos,
        List<int> generatedSoFar)
    {
        var blocked = GetNoRepeatBigramBlockedSet(generatedSoFar);
        var maxLogit = float.NegativeInfinity;

        // WHY: Subtracting the maximum logit keeps the log-sum-exp calculation numerically stable.
        var top = new (int Id, float Val)[k];
        for (var i = 0; i < k; i++)
        {
            top[i] = (-1, float.NegativeInfinity);
        }

        for (var v = 0; v < vocabSize; v++)
        {
            var val = logits[batchIdx, timeIdx, v];
            if (val > maxLogit && !_config.BadTokenIds.Contains(v))
            {
                maxLogit = val;
            }

            if (_config.BadTokenIds.Contains(v) ||
                (forbidEos && v == _config.EosTokenId) ||
                (blocked is not null && blocked.Contains(v)))
            {
                continue;
            }

            if (val <= top[k - 1].Val)
            {
                continue;
            }

            var pos = k - 1;
            while (pos > 0 && val > top[pos - 1].Val)
            {
                top[pos] = top[pos - 1];
                pos--;
            }
            top[pos] = (v, val);
        }

        if (float.IsNegativeInfinity(maxLogit))
        {
            return [(_config.EosTokenId, -100.0)];
        }

        double sumExp = 0.0;
        for (var v = 0; v < vocabSize; v++)
        {
            if (_config.BadTokenIds.Contains(v))
            {
                continue;
            }
            sumExp += Math.Exp(logits[batchIdx, timeIdx, v] - maxLogit);
        }

        var logDenominator = maxLogit + Math.Log(Math.Max(sumExp, 1e-30));
        var results = new List<(int TokenId, double LogProb)>(k);
        for (var i = 0; i < k; i++)
        {
            if (top[i].Id >= 0)
            {
                results.Add((top[i].Id, top[i].Val - logDenominator));
            }
        }

        return results;
    }

    // WHY: Quantized models can otherwise repeat a short phrase until the generation limit.
    private static HashSet<int>? GetNoRepeatBigramBlockedSet(List<int> generated)
    {
        if (generated.Count < 2)
        {
            return null;
        }

        var prev2 = generated[^2];
        var prev1 = generated[^1];
        HashSet<int>? blocked = null;

        for (var i = 0; i + 2 < generated.Count; i++)
        {
            if (generated[i] == prev2 && generated[i + 1] == prev1)
            {
                blocked ??= [];
                blocked.Add(generated[i + 2]);
            }
        }

        return blocked;
    }

    private string DecodeTokens(IReadOnlyList<int> tokenIds, bool targetIsChinese)
    {
        if (tokenIds.Count == 0)
        {
            return string.Empty;
        }

        var sb = new StringBuilder(tokenIds.Count * 4);
        foreach (var id in tokenIds)
        {
            if (id == _config.EosTokenId ||
                id == _config.PadTokenId ||
                id < 0 ||
                id >= _idToToken.Length)
            {
                continue;
            }

            var tok = _idToToken[id];
            if (string.IsNullOrEmpty(tok) ||
                tok is "<unk>" or "<s>" or "</s>" or "<pad>" ||
                (tok.StartsWith(">>", StringComparison.Ordinal) && tok.EndsWith("<<", StringComparison.Ordinal)))
            {
                continue;
            }

            sb.Append(tok);
        }

        var raw = sb.ToString().Replace(SentencePieceUnigramModel.SpaceSymbol, ' ').Trim();
        if (raw.Length == 0)
        {
            return string.Empty;
        }

        return targetIsChinese ? CleanChineseSpacing(raw) : CleanEnglishSpacing(raw);
    }

    private static string CleanChineseSpacing(string text)
    {
        var sb = new StringBuilder(text.Length);
        for (var i = 0; i < text.Length; i++)
        {
            var ch = text[i];
            if (ch == ' ' && i > 0 && i + 1 < text.Length)
            {
                var prev = text[i - 1];
                var next = text[i + 1];
                if ((IsCjkOrFullwidthPunct(prev) && IsCjkOrFullwidthPunct(next)) ||
                    IsFullwidthPunct(prev) ||
                    IsFullwidthPunct(next) ||
                    (prev == ':' && i >= 2 && char.IsAsciiDigit(text[i - 2]) && char.IsAsciiDigit(next)))
                {
                    continue;
                }
            }
            sb.Append(ch);
        }
        return sb.ToString();
    }

    private static string CleanEnglishSpacing(string text) =>
        text.Replace(" ,", ",", StringComparison.Ordinal)
            .Replace(" .", ".", StringComparison.Ordinal)
            .Replace(" ?", "?", StringComparison.Ordinal)
            .Replace(" !", "!", StringComparison.Ordinal)
            .Replace(" ;", ";", StringComparison.Ordinal)
            .Replace(" :", ":", StringComparison.Ordinal)
            .Replace(" n't", "n't", StringComparison.Ordinal)
            .Replace(" 's", "'s", StringComparison.Ordinal);

    private static bool IsCjkOrFullwidthPunct(char c) =>
        TargetLanguageRule.IsHan(c) || IsFullwidthPunct(c);

    private static bool IsFullwidthPunct(char c) =>
        c is '，' or '。' or '！' or '？' or '；' or '：' or '、' or '（' or '）' or '“' or '”' or '‘' or '’' or '《' or '》' or '【' or '】';

    private static bool EndsWithSentencePunctuation(char c) =>
        c is '。' or '！' or '？' or '，' or '；' or '：' or '.' or '!' or '?' or ',' or ';' or ':' or '”' or '"' or '’' or ')' or '）';

    private static readonly HashSet<string> SentenceAbbreviations = new(StringComparer.OrdinalIgnoreCase)
    {
        "mr", "mrs", "ms", "dr", "prof", "sr", "jr", "vs", "etc", "e.g", "i.e",
        "st", "no", "fig", "inc", "ltd", "co", "a.m", "p.m", "u.s", "u.k",
    };

    public static IReadOnlyList<string> SplitIntoSentences(string line)
    {
        var trimmed = line.Trim();
        if (trimmed.Length == 0)
        {
            return [];
        }

        var parts = new List<string>();
        var start = 0;
        for (var i = 0; i < trimmed.Length; i++)
        {
            var ch = trimmed[i];
            if (i + 1 < trimmed.Length && trimmed[i + 1] is '.' or '!' or '?' or '。' or '！' or '？' or '…')
            {
                continue;
            }

            var isCjkEnd = ch is '。' or '！' or '？';
            var isAsciiEnd = ch is '.' or '!' or '?' && IsAsciiSentenceBoundary(trimmed, i);
            if (isCjkEnd || isAsciiEnd)
            {
                var end = AdvancePastClosingQuotes(trimmed, i + 1);
                var slice = trimmed[start..end].Trim();
                if (slice.Length > 0)
                {
                    parts.Add(slice);
                }

                start = end;
                i = end - 1;
            }
        }

        if (start < trimmed.Length)
        {
            var tail = trimmed[start..].Trim();
            if (tail.Length > 0)
            {
                parts.Add(tail);
            }
        }

        return parts.Count > 0 ? parts : [trimmed];
    }

    private static bool IsAsciiSentenceBoundary(string text, int pos)
    {
        if (text[pos] == '.')
        {
            if (pos > 0 && pos + 1 < text.Length && char.IsDigit(text[pos - 1]) && char.IsDigit(text[pos + 1]))
            {
                return false;
            }

            if (pos + 1 < text.Length && (char.IsLetterOrDigit(text[pos + 1]) || text[pos + 1] is '/' or '_' or '-'))
            {
                return false;
            }

            var wordStart = pos;
            while (wordStart > 0 && (char.IsAsciiLetter(text[wordStart - 1]) || text[wordStart - 1] == '.'))
            {
                wordStart--;
            }

            var preceding = text[wordStart..pos].Trim('.');
            if (SentenceAbbreviations.Contains(preceding) ||
                (preceding.Length == 1 && char.IsAsciiLetterUpper(preceding[0])))
            {
                return false;
            }
        }

        var afterQuotes = AdvancePastClosingQuotes(text, pos + 1);
        if (afterQuotes >= text.Length)
        {
            return true;
        }

        return char.IsWhiteSpace(text[afterQuotes]) || TargetLanguageRule.IsHan(text[afterQuotes]);
    }

    private static int AdvancePastClosingQuotes(string text, int pos)
    {
        while (pos < text.Length && text[pos] is '"' or '”' or '\'' or '’' or ')' or ']' or '」' or '』' or '）')
        {
            pos++;
        }
        return pos;
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0)
        {
            return;
        }

        _encoderSession.Dispose();
        _decoderSession.Dispose();
    }
}
