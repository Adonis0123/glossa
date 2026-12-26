using System.Buffers;
using System.Buffers.Binary;
using System.Globalization;
using System.Numerics;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Glossa.Core;
using Microsoft.ML.OnnxRuntime;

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
    internal int[] BadTokenIdsArray { get; init; } = [65000];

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
            BadTokenIdsArray = badIds.OrderBy(static x => x).ToArray(),
        };
    }

    private static int GetInt(JsonElement root, string name, int fallback) =>
        root.TryGetProperty(name, out var prop) && prop.TryGetInt32(out var val) ? val : fallback;
}

public sealed class MarianOnnxTranslator : IDisposable
{
    private readonly InferenceSession _encoderSession;
    private readonly InferenceSession _decoderSession;
    private readonly bool _supportsAlignment;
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
        MarianModelConfig config,
        bool supportsAlignment)
    {
        PairDirectory = pairDirectory;
        _encoderSession = encoderSession;
        _decoderSession = decoderSession;
        _supportsAlignment = supportsAlignment;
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
            EnableCpuMemArena = true,
            // WHY: Autoregressive decoding grows sequence length every step; disabling pattern caching avoids per-shape overhead.
            EnableMemoryPattern = false,
            IntraOpNumThreads = Math.Clamp(Environment.ProcessorCount / 4, 2, 8),
            InterOpNumThreads = 1,
            LogSeverityLevel = OrtLoggingLevel.ORT_LOGGING_LEVEL_ERROR,
        };

        var encoder = new InferenceSession(encoderPath, sessionOptions);
        try
        {
            var aligned = tokenToId.ContainsKey(">>cmn_Hans<<")
                ? MarianAlignmentGraph.TryOpen(decoderPath, sessionOptions) : null;
            var decoder = aligned ?? new InferenceSession(decoderPath, sessionOptions);
            return new MarianOnnxTranslator(pairDirectory, encoder, decoder, sourceSpm, tokenToId, idToToken,
                config, supportsAlignment: aligned is not null);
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

    private static readonly string[] EncoderInputNames = ["input_ids", "attention_mask"];
    private static readonly string[] EncoderOutputNames = ["last_hidden_state"];
    private static readonly string[] DecoderInputNames = ["encoder_attention_mask", "input_ids", "encoder_hidden_states"];
    private static readonly string[] DecoderOutputNames = ["logits"];
    private static readonly Regex ListItemPrefix = new(@"^\s*(?:[-*•▪▸]|\d{1,3}[.)])\s+", RegexOptions.Compiled);
    private static readonly Regex DenominalImperativeEnToZh = new(
        @"^(?:Superpower|Supercharge|Turbocharge)\s+(?=(?:your|our|my|their|his|her|its|the)\b)",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);
    private static readonly Regex WindowSeatEnToZh = new(
        @"\bwindow(?= seat\b| seats(?:$|[.,;:!?]| (?:are|were|can|will|have|in|on|for|after|before)\b))" +
        @"|(?<=\b(?:the|these|those|which|some|any|more|no|\d+) )window(?= seats\b)",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);
    private static readonly Regex PullRequestEnToZh = new(
        @"^pull(?= requests? (?:is|are|was|were|has|have|comments?|reviews?)\b)" +
        @"|(?<=\b(?:a|the|this|that|these|those|my|your|his|her|our|their|all|new|latest|open|closed|pending|draft|create|review|merge|submit) )pull(?= requests?\b)",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

    private static readonly Regex LitMatch = new(
        @"(?<=\b(?:lit|light|lights|lighting|lighted|strike|strikes|struck|striking) (?:a|one|another) )match\b",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);
    private static readonly Regex OutOfMemory = new(
        @"(?<=\b(?:run|runs|ran|running) out of )memory\b(?=\s*(?:$|[.,;:!?])|\s+(?:when|while|if|and|before|after|again|because)\b)",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

    private static readonly Regex MouseDevice = new(
        @"(?<!computer )\bmouse(?= (?:stop(?:s|ped)? (?:working|responding)|is (?:not responding|connected to (?:my |the )?(?:computer|laptop|keyboard))|does not work)\b)",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);
    private static readonly Regex HoistingCrane = new(
        @"(?<!construction )\bcrane(?= (?:(?:is|was|will) )?(?:lift|hoist)(?:s|ed|ing)? (?:a |the )?(?:steel|concrete|heavy) (?:beams?|loads?|equipment|blocks?|panels?)\b)",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);
    private static readonly Regex RoadDirection = new(
        @"(?<=\b(?:road|path|trail|highway|street|railway|route) )runs(?= along\b)",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);
    private static readonly Regex AccountSignIn = new(
        @"\bsign(?= in (?:to|with|using) (?:(?:my|your|our|the|an) )?(?:account|password|email|credentials|username)\b)",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);
    private static readonly Regex UndoChange = new(
        @"\broll back(?= (?:(?:the|this|these|all|our|my|your) )?(?:(?:last|latest|recent|previous|most recent) )?(?:code )?(?:changes?|updates?|deployments?|commits?|patch(?:es)?)\b)",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);
    private const string BugNoun = @"\b(?:(?:a|another) bug|bugs?)\b";
    private static readonly Regex SoftwareBug = new(
        BugNoun + @"(?= (?:in (?:(?:the|my|your|our|this) )?(?:source code|code|program|firmware)|on GitHub|reports?)\b)" +
        @"|(?<=\b(?:(?:fix(?:es|ed|ing)?|reproduc(?:e|es|ed|ing)|resolv(?:e|es|ed|ing)" +
        @"|(?:developer|programmer|tester) report(?:s|ed)?) (?:(?:a|the|this|that|these|those|another) )?" +
        @"(?:(?:crash|critical|minor|major) )?|known ))" + BugNoun +
        @"(?=$|[,;:!?]|\.(?!\w)| (?:before|after|today|yesterday|tomorrow|now|again|that|which|affecting)\b)",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);
    private static readonly Regex KeyboardSpace = new(
        @"\b(?:(?<longPress>press[ \t]+and[ \t]+hold(?: down)?|hold down)" +
        @"|(?<action>press|pressing|pressed|hit|tap|use|using|release|hold)) " +
        @"(?<article>the |your )?space (?:bar|key)\b" +
        @"|\bspace (?:bar|key)(?= on (?:(?:the|this|your|my) )?keyboard\b)",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

    private static string SpaceKeyHint(Match match)
    {
        // WHY: This export reads "bar" as a counter. Case affects its output
        // for a long press. Keep two encoder words for the two parts of the key.
        string article = match.Groups["article"].Value;
        string press = match.Index == 0 ? "Press" : "press";
        if (match.Groups["longPress"].Success) return $"{press} and hold {article}spacebar Key";
        string action = match.Groups["action"].Value;
        return action.ToLowerInvariant() switch
        {
            "" => "spacebar KEY",
            "hit" or "tap" => $"{press} {article}spacebar KEY",
            _ => $"{action} {article}spacebar KEY",
        };
    }

    internal static string PrepareEnglishForChinese(string sentence)
    {
        // WHY: The bundled Marian model reads these idioms literally. Only change encoder input,
        // after masking code, so source offsets and the user's original words stay intact.
        var text = DenominalImperativeEnToZh.Replace(sentence.TrimStart(), "Strengthen ");
        if (text.Contains('`') || text.Contains("://", StringComparison.Ordinal)) return text;
        if (text.Contains("match", StringComparison.OrdinalIgnoreCase))
            text = LitMatch.Replace(text, "matchstick");
        if (text.Contains("memory", StringComparison.OrdinalIgnoreCase))
            text = OutOfMemory.Replace(text, "RAM");

        if (text.Contains("mouse", StringComparison.OrdinalIgnoreCase))
            text = MouseDevice.Replace(text, "computer mouse");
        if (text.Contains("crane", StringComparison.OrdinalIgnoreCase))
            text = HoistingCrane.Replace(text, "construction crane");
        if (text.Contains("runs", StringComparison.OrdinalIgnoreCase))
            text = RoadDirection.Replace(text, "extends");
        if (text.Contains("sign in", StringComparison.OrdinalIgnoreCase))
            text = AccountSignIn.Replace(text, "log");
        if (text.Contains("roll back", StringComparison.OrdinalIgnoreCase))
            text = UndoChange.Replace(text, "undo");
        if (text.Contains("bug", StringComparison.OrdinalIgnoreCase))
            text = SoftwareBug.Replace(text, static m => m.Value.ToLowerInvariant() switch
            {
                "bug" => "error",
                "bugs" => "errors",
                _ => m.Value[..^3] + "defect",
            });
        if (text.Contains("space ", StringComparison.OrdinalIgnoreCase))
            text = KeyboardSpace.Replace(text, SpaceKeyHint);

        if (text.Contains("window seat", StringComparison.OrdinalIgnoreCase))
        {
            text = WindowSeatEnToZh.Replace(text, "$&-side");
        }

        // WHY: "We pull requests" uses a verb. Keep explicit comparisons of the two terms distinct.
        if (text.Contains("pull request", StringComparison.OrdinalIgnoreCase) &&
            !text.Contains("merge request", StringComparison.OrdinalIgnoreCase))
        {
            text = PullRequestEnToZh.Replace(text, "merge");
        }
        return text;
    }

    public string Translate(string text, string targetLanguage, int beamSize = 0, CancellationToken ct = default) =>
        Translate(text, targetLanguage, beamSize, ct, null);

    internal string Translate(string text, string targetLanguage, int beamSize, CancellationToken ct,
        MarianWordAlignment? alignment) =>
        string.Concat(TranslateStreaming(text, targetLanguage, beamSize, ct, alignment));

    private sealed class BatchParentState(int key, string originalText, int lineCount)
    {
        public int Key { get; } = key;
        public string OriginalText { get; } = originalText;
        public string?[][] LineSlots { get; } = new string?[lineCount][];
        public int RemainingCount;
    }

    private sealed record BatchSentenceJob(
        BatchParentState Parent,
        int LineIndex,
        int SegmentIndex,
        string OriginalSegment,
        Dictionary<string, string>? CodeMasks,
        long[] InputIds,
        bool AppendPeriod);

    // WHY: Flattening every paragraph's sentences into length-sorted [B, seq] batches amortizes the 60MB INT8 decoder weights across all sentences including multi-sentence and digit-bearing blocks.
    public void TranslateBatchGreedy(
        IReadOnlyList<(int Key, string Text)> items,
        string targetLanguage,
        Action<int, string> onItemCompleted,
        CancellationToken ct = default)
    {
        ObjectDisposedException.ThrowIf(Volatile.Read(ref _disposed) != 0, this);
        ArgumentNullException.ThrowIfNull(items);
        ArgumentNullException.ThrowIfNull(onItemCompleted);
        ct.ThrowIfCancellationRequested();

        if (items.Count == 0)
        {
            return;
        }

        var targetIsChinese = TargetLanguageRule.IsChineseId(targetLanguage);
        var maxPieces = _config.MaxLength - 3;
        var sentenceJobs = new List<BatchSentenceJob>(items.Count * 2);
        var oversizedJobs = new List<(BatchParentState Parent, int LineIndex, int SegmentIndex, string Segment, bool AppendPeriod)>();

        foreach (var (key, text) in items)
        {
            ct.ThrowIfCancellationRequested();
            if (string.IsNullOrWhiteSpace(text))
            {
                continue;
            }

            var trimmed = text.Trim();
            if (ImageLanguage.IsLiteral(trimmed))
            {
                onItemCompleted(key, trimmed);
                continue;
            }

            var lines = CoalesceSoftWrappedLines(text);
            var parent = new BatchParentState(key, text, lines.Count);

            for (var lineIdx = 0; lineIdx < lines.Count; lineIdx++)
            {
                var line = lines[lineIdx];
                if (string.IsNullOrWhiteSpace(line))
                {
                    parent.LineSlots[lineIdx] = [];
                    continue;
                }

                if (ImageLanguage.IsLiteral(line.Trim()))
                {
                    parent.LineSlots[lineIdx] = [line.Trim()];
                    continue;
                }

                var segments = SplitIntoSentences(line);
                parent.LineSlots[lineIdx] = new string?[segments.Count];

                for (var segIdx = 0; segIdx < segments.Count; segIdx++)
                {
                    var seg = segments[segIdx];
                    if (ImageLanguage.IsLiteral(seg))
                    {
                        parent.LineSlots[lineIdx][segIdx] = seg;
                        continue;
                    }

                    var appendPeriod = targetIsChinese && (segIdx < segments.Count - 1 || EndsWithDeclarativePeriod(seg));
                    var (textToEncode, codeMasks) = MaskInlineCodesForBatch(seg);
                    var normalizedInput = targetIsChinese ? PrepareEnglishForChinese(textToEncode) : textToEncode;
                    var pieces = _sourceSpm.EncodePieces(normalizedInput);
                    if (pieces.Count == 0)
                    {
                        parent.LineSlots[lineIdx][segIdx] = seg;
                        continue;
                    }

                    if (pieces.Count > maxPieces)
                    {
                        parent.RemainingCount++;
                        oversizedJobs.Add((parent, lineIdx, segIdx, seg, appendPeriod));
                        continue;
                    }

                    var inputIds = EncodeInputIdsFromPieces(pieces, targetLanguage);
                    if (inputIds.Length == 0)
                    {
                        parent.LineSlots[lineIdx][segIdx] = seg;
                        continue;
                    }

                    parent.RemainingCount++;
                    sentenceJobs.Add(new BatchSentenceJob(parent, lineIdx, segIdx, seg, codeMasks, inputIds, appendPeriod));
                }
            }

            if (parent.RemainingCount == 0)
            {
                EmitCompletedParent(parent, targetIsChinese, onItemCompleted);
            }
        }

        var batchSize = Environment.ProcessorCount >= 16 ? 24 : (Environment.ProcessorCount >= 8 ? 16 : 8);
        var dop = Environment.ProcessorCount >= 16 ? 2 : 1;

        var buckets = new List<List<BatchSentenceJob>>();
        if (sentenceJobs.Count > 0)
        {
            sentenceJobs.Sort(static (a, b) => a.InputIds.Length.CompareTo(b.InputIds.Length));
            for (var i = 0; i < sentenceJobs.Count; i += batchSize)
            {
                buckets.Add(sentenceJobs.GetRange(i, Math.Min(batchSize, sentenceJobs.Count - i)));
            }
        }

        if (buckets.Count == 1 && oversizedJobs.Count == 0)
        {
            RunBatchedGreedyBucket(buckets[0], targetLanguage, targetIsChinese, onItemCompleted, ct);
            return;
        }

        var workItems = new List<Action>(buckets.Count + oversizedJobs.Count);
        foreach (var bucket in buckets)
        {
            var capturedBucket = bucket;
            workItems.Add(() => RunBatchedGreedyBucket(capturedBucket, targetLanguage, targetIsChinese, onItemCompleted, ct));
        }

        foreach (var oversized in oversizedJobs)
        {
            var captured = oversized;
            workItems.Add(() =>
            {
                var translated = TranslatePreservingCodes(captured.Segment, targetLanguage, beamSize: 1, ct);
                if (string.IsNullOrWhiteSpace(translated))
                {
                    translated = captured.Segment;
                }
                else if (captured.AppendPeriod && !EndsWithSentencePunctuation(translated[^1]))
                {
                    translated += "。";
                }

                CompleteParentSegment(captured.Parent, captured.LineIndex, captured.SegmentIndex, translated, targetIsChinese, onItemCompleted);
            });
        }

        Parallel.For(
            0,
            workItems.Count,
            new ParallelOptions { MaxDegreeOfParallelism = dop, CancellationToken = ct },
            idx => workItems[idx]());
    }

    private static (string Masked, Dictionary<string, string>? Codes) MaskInlineCodesForBatch(string sentence)
    {
        if (!sentence.AsSpan().ContainsAnyInRange('0', '9') &&
            !sentence.Contains('`') &&
            !sentence.Contains("://", StringComparison.Ordinal))
        {
            return (sentence, null);
        }

        Dictionary<string, string>? codes = null;
        var masked = InlineCode.Replace(sentence, match =>
        {
            var text = match.Value;
            bool isUrlOrCodeOrVer = text[0] == '`' ||
                                    text.StartsWith("http://", StringComparison.OrdinalIgnoreCase) ||
                                    text.StartsWith("https://", StringComparison.OrdinalIgnoreCase) ||
                                    (text.Length >= 4 && (text[0] is 'v' or 'V') && char.IsAsciiDigit(text[1]) && text.Contains('.'));
            if (!isUrlOrCodeOrVer && (!text.Any(char.IsAsciiLetterUpper) || !ImageLanguage.IsLiteral(text)))
            {
                return text;
            }

            codes ??= new Dictionary<string, string>(StringComparer.Ordinal);
            var label = FormattableString.Invariant($"ZX{codes.Count + 1:D2}");
            codes.Add(label, text);
            return label;
        });

        return codes is { Count: > 0 } ? (masked, codes) : (sentence, null);
    }

    private void RunBatchedGreedyBucket(
        List<BatchSentenceJob> bucket,
        string targetLanguage,
        bool targetIsChinese,
        Action<int, string> onItemCompleted,
        CancellationToken ct)
    {
        var bsz = bucket.Count;
        var maxEnc = 0;
        for (var i = 0; i < bsz; i++)
        {
            if (bucket[i].InputIds.Length > maxEnc)
            {
                maxEnc = bucket[i].InputIds.Length;
            }
        }

        var encIds = new long[bsz * maxEnc];
        var encMask = new long[bsz * maxEnc];
        Array.Fill(encIds, (long)_config.PadTokenId);
        for (var r = 0; r < bsz; r++)
        {
            var src = bucket[r].InputIds;
            Array.Copy(src, 0, encIds, r * maxEnc, src.Length);
            var rowOffset = r * maxEnc;
            for (var c = 0; c < src.Length; c++)
            {
                encMask[rowOffset + c] = 1L;
            }
        }

        using var runOptions = new RunOptions();
        float[] curHidden;
        int hiddenSize;
        using (var inputIdsOrt = OrtValue.CreateTensorValueFromMemory(encIds, [bsz, maxEnc]))
        using (var attnMaskOrt = OrtValue.CreateTensorValueFromMemory(encMask, [bsz, maxEnc]))
        using (var encResults = _encoderSession.Run(runOptions, EncoderInputNames, [inputIdsOrt, attnMaskOrt], EncoderOutputNames))
        {
            var hiddenOrt = encResults[0];
            var dims = hiddenOrt.GetTensorTypeAndShape().Shape;
            hiddenSize = (int)dims[2];
            curHidden = hiddenOrt.GetTensorDataAsSpan<float>().ToArray();
        }

        ct.ThrowIfCancellationRequested();

        var curMask = encMask;
        var active = new List<int>(bsz);
        var generated = new List<int>[bsz];
        var maxGenPerRow = new int[bsz];
        var maxBatchSteps = 0;
        for (var r = 0; r < bsz; r++)
        {
            active.Add(r);
            var rowMax = Math.Clamp(bucket[r].InputIds.Length * 2 + 16, 16, Math.Min(256, _config.MaxLength));
            maxGenPerRow[r] = rowMax;
            if (rowMax > maxBatchSteps)
            {
                maxBatchSteps = rowMax;
            }

            generated[r] = new List<int>(Math.Min(rowMax, 32));
        }

        var decIdsBuf = new long[bsz * (maxBatchSteps + 1)];
        var scratchPool = ArrayPool<float>.Shared.Rent(_config.VocabSize + 64);
        var nextActive = new List<int>(bsz);
        var hiddenRowStride = maxEnc * hiddenSize;

        try
        {
            for (var step = 0; step < maxBatchSteps && active.Count > 0; step++)
            {
                ct.ThrowIfCancellationRequested();
                var curB = active.Count;
                var decLen = step + 1;

                for (var a = 0; a < curB; a++)
                {
                    var row = active[a];
                    var dstBase = a * decLen;
                    decIdsBuf[dstBase] = _config.DecoderStartTokenId;
                    var gen = generated[row];
                    for (var t = 0; t < gen.Count; t++)
                    {
                        decIdsBuf[dstBase + 1 + t] = gen[t];
                    }
                }

                nextActive.Clear();
                using (var encMaskOrt = OrtValue.CreateTensorValueFromMemory(OrtMemoryInfo.DefaultInstance, curMask.AsMemory(0, curB * maxEnc), [curB, maxEnc]))
                using (var decInputOrt = OrtValue.CreateTensorValueFromMemory(OrtMemoryInfo.DefaultInstance, decIdsBuf.AsMemory(0, curB * decLen), [curB, decLen]))
                using (var encHiddenOrt = OrtValue.CreateTensorValueFromMemory(OrtMemoryInfo.DefaultInstance, curHidden.AsMemory(0, curB * hiddenRowStride), [curB, maxEnc, hiddenSize]))
                using (var results = _decoderSession.Run(runOptions, DecoderInputNames, [encMaskOrt, decInputOrt, encHiddenOrt], DecoderOutputNames))
                {
                    var logitsOrt = results[0];
                    var vocabSize = (int)logitsOrt.GetTensorTypeAndShape().Shape[2];
                    if (scratchPool.Length < vocabSize)
                    {
                        ArrayPool<float>.Shared.Return(scratchPool);
                        scratchPool = ArrayPool<float>.Shared.Rent(vocabSize);
                    }

                    var logitsSpan = logitsOrt.GetTensorDataAsSpan<float>();
                    for (var a = 0; a < curB; a++)
                    {
                        var row = active[a];
                        var stepOffset = ((a * decLen) + (decLen - 1)) * vocabSize;
                        var stepSlice = logitsSpan.Slice(stepOffset, vocabSize);
                        var bestToken = PickArgMaxToken(stepSlice, forbidEos: step == 0, generated[row], scratchPool.AsSpan(0, vocabSize));

                        if (bestToken == _config.EosTokenId || generated[row].Count + 1 >= maxGenPerRow[row])
                        {
                            if (bestToken != _config.EosTokenId)
                            {
                                generated[row].Add(bestToken);
                            }

                            EmitDecodedBatchRow(bucket[row], generated[row], targetLanguage, targetIsChinese, onItemCompleted, ct);
                        }
                        else
                        {
                            generated[row].Add(bestToken);
                            nextActive.Add(row);
                        }
                    }
                }

                // WHY: Compact finished sentences out of the batch tensors immediately so short UI labels never pay for long sentences' remaining steps.
                if (nextActive.Count > 0 && nextActive.Count < curB)
                {
                    var writeIdx = 0;
                    for (var oldIdx = 0; oldIdx < curB && writeIdx < nextActive.Count; oldIdx++)
                    {
                        if (active[oldIdx] != nextActive[writeIdx])
                        {
                            continue;
                        }

                        if (writeIdx != oldIdx)
                        {
                            Array.Copy(curMask, oldIdx * maxEnc, curMask, writeIdx * maxEnc, maxEnc);
                            Array.Copy(curHidden, oldIdx * hiddenRowStride, curHidden, writeIdx * hiddenRowStride, hiddenRowStride);
                        }

                        writeIdx++;
                    }
                }

                (active, nextActive) = (nextActive, active);
            }

            foreach (var row in active)
            {
                EmitDecodedBatchRow(bucket[row], generated[row], targetLanguage, targetIsChinese, onItemCompleted, ct);
            }
        }
        finally
        {
            ArrayPool<float>.Shared.Return(scratchPool);
        }
    }

    private void EmitDecodedBatchRow(
        BatchSentenceJob job,
        List<int> tokenIds,
        string targetLanguage,
        bool targetIsChinese,
        Action<int, string> onItemCompleted,
        CancellationToken ct)
    {
        var decoded = DecodeTokens(tokenIds, targetIsChinese);
        if (job.CodeMasks is { Count: > 0 } masks)
        {
            var remaining = new Dictionary<string, string>(masks, StringComparer.Ordinal);
            var invalid = false;
            var restored = MaskLabelPattern.Replace(decoded, match =>
            {
                if (remaining.Remove(match.Value, out var code))
                {
                    return code;
                }

                invalid = true;
                return match.Value;
            });

            decoded = !invalid && remaining.Count == 0
                ? restored
                : TranslateSingleSentence(job.OriginalSegment, targetLanguage, beamSize: 1, ct);
        }

        if (string.IsNullOrWhiteSpace(decoded))
        {
            var trimmed = job.OriginalSegment.Trim();
            if (trimmed.Length >= 2 && char.IsAsciiLetterUpper(trimmed[0]) && !trimmed.Contains(' '))
            {
                decoded = TranslateSingleSentence(trimmed.ToLowerInvariant(), targetLanguage, beamSize: 1, ct);
            }

            if (string.IsNullOrWhiteSpace(decoded))
            {
                decoded = trimmed;
            }
        }
        else if (job.AppendPeriod && !EndsWithSentencePunctuation(decoded[^1]))
        {
            decoded += "。";
        }

        CompleteParentSegment(job.Parent, job.LineIndex, job.SegmentIndex, decoded, targetIsChinese, onItemCompleted);
    }

    private static void CompleteParentSegment(
        BatchParentState parent,
        int lineIndex,
        int segmentIndex,
        string decodedSegment,
        bool targetIsChinese,
        Action<int, string> onItemCompleted)
    {
        parent.LineSlots[lineIndex][segmentIndex] = decodedSegment;
        if (Interlocked.Decrement(ref parent.RemainingCount) == 0)
        {
            EmitCompletedParent(parent, targetIsChinese, onItemCompleted);
        }
    }

    private static void EmitCompletedParent(
        BatchParentState parent,
        bool targetIsChinese,
        Action<int, string> onItemCompleted)
    {
        var sb = new StringBuilder(parent.OriginalText.Length * 2);
        for (var lineIdx = 0; lineIdx < parent.LineSlots.Length; lineIdx++)
        {
            if (lineIdx > 0)
            {
                sb.Append('\n');
            }

            var segs = parent.LineSlots[lineIdx];
            var emitted = 0;
            for (var s = 0; s < segs.Length; s++)
            {
                var piece = segs[s];
                if (string.IsNullOrWhiteSpace(piece))
                {
                    continue;
                }

                if (!targetIsChinese && emitted > 0)
                {
                    sb.Append(' ');
                }

                sb.Append(piece);
                emitted++;
            }
        }

        var finalOut = sb.ToString();
        onItemCompleted(parent.Key, string.IsNullOrWhiteSpace(finalOut) ? parent.OriginalText.Trim() : finalOut);
    }

    public IEnumerable<string> TranslateStreaming(
        string text,
        string targetLanguage,
        int beamSize = 0,
        CancellationToken ct = default) =>
        TranslateStreaming(text, targetLanguage, beamSize, ct, null);

    private IEnumerable<string> TranslateStreaming(
        string text, string targetLanguage, int beamSize, CancellationToken ct, MarianWordAlignment? alignment)
    {
        ObjectDisposedException.ThrowIf(Volatile.Read(ref _disposed) != 0, this);
        ct.ThrowIfCancellationRequested();

        if (string.IsNullOrWhiteSpace(text))
        {
            yield return text;
            yield break;
        }

        var targetIsChinese = TargetLanguageRule.IsChineseId(targetLanguage);
        var lines = CoalesceSoftWrappedLines(text);
        // WHY: Wrapping can add or remove spaces. Project only segments
        // whose original offsets can be verified without normalization.
        if (!_supportsAlignment || !targetIsChinese || lines.Count != 1 || lines[0] != text) alignment = null;
        int sourceCursor = 0, targetCursor = 0;

        for (var lineIdx = 0; lineIdx < lines.Count; lineIdx++)
        {
            ct.ThrowIfCancellationRequested();
            if (lineIdx > 0)
            {
                yield return "\n";
            }

            var line = lines[lineIdx];
            if (string.IsNullOrWhiteSpace(line))
            {
                continue;
            }

            if (ImageLanguage.IsLiteral(line.Trim()))
            {
                yield return line.Trim();
                continue;
            }

            var segments = SplitIntoSentences(line);
            var emittedInLine = 0;
            for (var s = 0; s < segments.Count; s++)
            {
                ct.ThrowIfCancellationRequested();
                var seg = segments[s];
                MarianWordAlignment? segmentAlignment = null;
                if (alignment is not null)
                {
                    while (sourceCursor < text.Length && char.IsWhiteSpace(text[sourceCursor])) sourceCursor++;
                    if (text.AsSpan(sourceCursor).StartsWith(seg, StringComparison.Ordinal))
                    {
                        segmentAlignment = alignment.At(sourceCursor, targetCursor);
                        sourceCursor += seg.Length;
                    }
                    else alignment = null;
                }
                string outSeg;
                if (ImageLanguage.IsLiteral(seg))
                {
                    outSeg = seg;
                }
                else
                {
                    outSeg = TranslatePreservingCodes(seg, targetLanguage, beamSize, ct, segmentAlignment);
                }

                if (string.IsNullOrWhiteSpace(outSeg))
                {
                    continue;
                }

                if (targetIsChinese &&
                    (s < segments.Count - 1 || EndsWithDeclarativePeriod(seg)) &&
                    outSeg.Length > 0 &&
                    !EndsWithSentencePunctuation(outSeg[^1]))
                {
                    outSeg += "。";
                }

                if (!targetIsChinese && emittedInLine > 0)
                {
                    yield return " ";
                }

                emittedInLine++;
                targetCursor += outSeg.Length;
                yield return outSeg;
            }
        }
    }

    // WHY: Wrapped lines copied from PDFs or narrow web columns break grammar if translated as isolated fragments;
    // preserve explicit blank lines, list items, headings, and lines that already end at a sentence boundary.
    public static IReadOnlyList<string> CoalesceSoftWrappedLines(string text)
    {
        var rawLines = text.Replace("\r\n", "\n", StringComparison.Ordinal).Replace('\r', '\n').Split('\n');
        if (rawLines.Length <= 1)
        {
            return rawLines;
        }

        var result = new List<string>(rawLines.Length);
        var current = string.Empty;

        for (var i = 0; i < rawLines.Length; i++)
        {
            var trimmed = rawLines[i].Trim();
            if (trimmed.Length == 0)
            {
                if (current.Length > 0)
                {
                    result.Add(current);
                    current = string.Empty;
                }

                result.Add(string.Empty);
                continue;
            }

            if (current.Length == 0)
            {
                current = trimmed;
                continue;
            }

            if (EndsWithHardLineBoundary(current) ||
                ListItemPrefix.IsMatch(trimmed) ||
                ImageLanguage.IsLiteral(current) ||
                IsLikelyStandaloneUiLine(current, trimmed) ||
                (current.Length + trimmed.Length > 1000 && EndsWithClauseBoundary(current)))
            {
                result.Add(current);
                current = trimmed;
            }
            else
            {
                var joinWithSpace = !(TargetLanguageRule.IsHan(current[^1]) && TargetLanguageRule.IsHan(trimmed[0]));
                current = joinWithSpace ? $"{current} {trimmed}" : $"{current}{trimmed}";
            }
        }

        if (current.Length > 0)
        {
            result.Add(current);
        }

        return result;
    }

    private static bool EndsWithHardLineBoundary(string line)
    {
        var idx = line.Length - 1;
        while (idx >= 0 && line[idx] is '"' or '”' or '\'' or '’' or ')' or ']' or '」' or '』' or '）')
        {
            idx--;
        }

        if (idx < 0)
        {
            return true;
        }

        var last = line[idx];
        return last is '.' or '!' or '?' or ':' or ';' or '。' or '！' or '？' or '：' or '；' or '…';
    }

    private static bool EndsWithClauseBoundary(string line)
    {
        if (line.Length == 0)
        {
            return true;
        }

        return line[^1] is ',' or '，' or '、' or ')' or '）' or '—' or '-';
    }

    private static readonly HashSet<string> TrailingContinuationWords = new(StringComparer.OrdinalIgnoreCase)
    {
        "the", "a", "an", "to", "of", "in", "on", "at", "for", "with", "from", "by", "into", "onto",
        "and", "or", "but", "nor", "as", "than", "that", "which", "who", "whose", "when", "where",
        "while", "if", "because", "although", "is", "are", "was", "were", "be", "been", "has", "have",
        "had", "will", "would", "can", "could", "should", "may", "might", "must", "your", "our", "my",
        "their", "his", "her", "its", "this", "these", "those",
    };

    private static bool IsLikelyStandaloneUiLine(string current, string next)
    {
        if (current.Length > 36 || EndsWithClauseBoundary(current))
        {
            return false;
        }

        int lastSpace = current.LastIndexOf(' ');
        string lastWord = lastSpace >= 0 ? current[(lastSpace + 1)..] : current;
        if (TrailingContinuationWords.Contains(lastWord))
        {
            return false;
        }

        int spaceCount = 0;
        foreach (char c in current)
        {
            if (c == ' ') spaceCount++;
        }

        if (spaceCount >= 4)
        {
            return false;
        }

        return next.Length > 0 && (char.IsAsciiLetterUpper(next[0]) || TargetLanguageRule.IsHan(next[0]));
    }

    private static bool EndsWithDeclarativePeriod(string segment)
    {
        if (!segment.Contains(' '))
        {
            return false;
        }

        var idx = segment.Length - 1;
        while (idx >= 0 && segment[idx] is '"' or '”' or '\'' or '’' or ')' or ']' or '」' or '』' or '）')
        {
            idx--;
        }

        return idx >= 0 && segment[idx] == '.';
    }

    private static readonly Regex InlineCode = new(
        @"`[^`\r\n]{1,48}`|https?://[A-Za-z0-9._~:/?#\[\]@!$&'*+,;=%-]*[A-Za-z0-9/#=-]|(?<![A-Za-z0-9_])[vV]\d+\.\d+(?:\.\d+)?(?:-[A-Za-z0-9._-]+)?(?![A-Za-z0-9_])|(?<![A-Za-z0-9_@/-])[A-Z0-9][A-Z0-9_-]{2,30}[A-Z0-9](?![A-Za-z0-9_@/-])",
        RegexOptions.Compiled);
    private static readonly Regex MaskLabelPattern = new(@"(?<![A-Za-z0-9_])ZX\d{2}(?![A-Za-z0-9_])", RegexOptions.Compiled);

    private string TranslatePreservingCodes(string sentence, string targetLanguage, int beamSize, CancellationToken ct,
        MarianWordAlignment? alignment = null)
    {
        if (!sentence.AsSpan().ContainsAnyInRange('0', '9') &&
            !sentence.Contains('`') &&
            !sentence.Contains("://", StringComparison.Ordinal))
        {
            return TranslateSingleSentence(sentence, targetLanguage, beamSize, ct, alignment);
        }

        // WHY: Marian can translate or drop characters inside booking codes, URLs, versions, and backtick code spans.
        var codes = new Dictionary<string, string>(StringComparer.Ordinal);
        var masked = InlineCode.Replace(sentence, match =>
        {
            var text = match.Value;
            bool isUrlOrCodeOrVer = text[0] == '`' ||
                                    text.StartsWith("http://", StringComparison.OrdinalIgnoreCase) ||
                                    text.StartsWith("https://", StringComparison.OrdinalIgnoreCase) ||
                                    (text.Length >= 4 && (text[0] is 'v' or 'V') && char.IsAsciiDigit(text[1]) && text.Contains('.'));
            if (!isUrlOrCodeOrVer && (!text.Any(char.IsAsciiLetterUpper) || !ImageLanguage.IsLiteral(text)))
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
            var restored = MaskLabelPattern.Replace(translation, match =>
            {
                if (codes.Remove(match.Value, out var code))
                {
                    return code;
                }

                invalid = true;
                return match.Value;
            });

            // WHY: If a label was lost or duplicated, discard the masked attempt entirely.
            if (!invalid && codes.Count == 0)
            {
                return restored;
            }
            ct.ThrowIfCancellationRequested();
        }

        return TranslateSingleSentence(sentence, targetLanguage, beamSize, ct, alignment);
    }

    private string TranslateSingleSentence(string sentence, string targetLanguage, int beamSize, CancellationToken ct,
        MarianWordAlignment? alignment = null)
    {
        var normalizedInput = TargetLanguageRule.IsChineseId(targetLanguage) ? PrepareEnglishForChinese(sentence) : sentence;
        var pieces = _sourceSpm.EncodePieces(normalizedInput);
        if (pieces.Count == 0)
        {
            return string.Empty;
        }

        var maxPieces = _config.MaxLength - 3;
        if (pieces.Count > maxPieces && TrySplitOversizedClause(sentence, out var leftClause, out var rightClause))
        {
            var leftOut = TranslateSingleSentence(leftClause, targetLanguage, beamSize, ct);
            var rightOut = TranslateSingleSentence(rightClause, targetLanguage, beamSize, ct);
            if (string.IsNullOrWhiteSpace(leftOut)) return rightOut;
            if (string.IsNullOrWhiteSpace(rightOut)) return leftOut;
            return TargetLanguageRule.IsChineseId(targetLanguage)
                ? $"{leftOut}{rightOut}"
                : $"{leftOut} {rightOut}";
        }

        var inputIds = EncodeInputIdsFromPieces(pieces, targetLanguage);
        if (inputIds.Length == 0)
        {
            return string.Empty;
        }

        var seqLen = inputIds.Length;
        var attentionMask = new long[seqLen];
        Array.Fill(attentionMask, 1L);

        using var runOptions = new RunOptions();
        float[] encoderHiddenFlat;
        int hiddenSize;
        using (var inputIdsOrt = OrtValue.CreateTensorValueFromMemory(inputIds, [1, seqLen]))
        using (var attnMaskOrt = OrtValue.CreateTensorValueFromMemory(attentionMask, [1, seqLen]))
        using (var encResults = _encoderSession.Run(runOptions, EncoderInputNames, [inputIdsOrt, attnMaskOrt], EncoderOutputNames))
        {
            var hiddenOrt = encResults[0];
            var dims = hiddenOrt.GetTensorTypeAndShape().Shape;
            hiddenSize = (int)dims[2];
            encoderHiddenFlat = hiddenOrt.GetTensorDataAsSpan<float>().ToArray();
        }

        ct.ThrowIfCancellationRequested();

        var maxGenTokens = Math.Clamp(seqLen * 2 + 16, 16, Math.Min(320, _config.MaxLength));
        // WHY: Concise sentences (<= 20 tokens) achieve virtually identical quality with greedy SIMD argmax in half the latency.
        var effectiveBeam = beamSize <= 0
            ? (seqLen <= 20 ? 1 : 2)
            : Math.Clamp(beamSize, 1, 4);
        if (seqLen != pieces.Count + 2 || seqLen > TranslationAnswer.WordLimit)
            alignment = null;
        var generatedIds = effectiveBeam <= 1
            ? RunGreedyDecode(runOptions, encoderHiddenFlat, attentionMask, seqLen, hiddenSize, maxGenTokens, ct, alignment)
            : RunBeamSearchDecode(runOptions, encoderHiddenFlat, attentionMask, seqLen, hiddenSize, maxGenTokens, effectiveBeam, ct, alignment);

        var translation = DecodeTokens(generatedIds, TargetLanguageRule.IsChineseId(targetLanguage));
        alignment?.Resolve(sentence, normalizedInput, pieces, translation, generatedIds, _idToToken);
        return translation;
    }

    public static bool TrySplitOversizedClause(string sentence, out string left, out string right)
    {
        var trimmed = sentence.Trim();
        if (trimmed.Length < 16)
        {
            left = string.Empty;
            right = string.Empty;
            return false;
        }

        var mid = trimmed.Length / 2;
        var window = Math.Max(8, trimmed.Length / 3);
        var lo = Math.Max(1, mid - window);
        var hi = Math.Min(trimmed.Length - 2, mid + window);

        int bestPunct = -1;
        int bestPunctDist = int.MaxValue;
        int bestSpace = -1;
        int bestSpaceDist = int.MaxValue;

        for (var idx = lo; idx <= hi; idx++)
        {
            var ch = trimmed[idx];
            var dist = Math.Abs(idx - mid);
            if (ch is ',' or ';' or ':' or '，' or '；' or '：' or '、')
            {
                if (dist < bestPunctDist)
                {
                    bestPunctDist = dist;
                    bestPunct = idx + 1;
                }
            }
            else if (char.IsWhiteSpace(ch))
            {
                if (dist < bestSpaceDist)
                {
                    bestSpaceDist = dist;
                    bestSpace = idx;
                }
            }
        }

        int splitAt = bestPunct > 0 ? bestPunct : (bestSpace > 0 ? bestSpace : mid);
        if (char.IsLowSurrogate(trimmed[splitAt]) && splitAt + 1 < trimmed.Length)
        {
            splitAt++;
        }

        left = trimmed[..splitAt].Trim();
        right = trimmed[splitAt..].Trim();
        return left.Length > 0 && right.Length > 0;
    }

    private long[] EncodeInputIdsFromPieces(IReadOnlyList<string> pieces, string targetLanguage)
    {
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
        RunOptions runOptions,
        float[] encoderHiddenFlat,
        long[] encoderAttentionMask,
        int encSeqLen,
        int hiddenSize,
        int maxSteps,
        CancellationToken ct,
        MarianWordAlignment? alignment)
    {
        using var encHiddenOrt = OrtValue.CreateTensorValueFromMemory(encoderHiddenFlat, [1, encSeqLen, hiddenSize]);
        using var encMaskOrt = OrtValue.CreateTensorValueFromMemory(encoderAttentionMask, [1, encSeqLen]);

        var decoderIdsBuf = new long[maxSteps + 1];
        decoderIdsBuf[0] = _config.DecoderStartTokenId;
        var outputIds = new List<int>(maxSteps);
        var scratchPool = ArrayPool<float>.Shared.Rent(_config.VocabSize + 64);

        try
        {
            for (var step = 0; step < maxSteps; step++)
            {
                ct.ThrowIfCancellationRequested();
                var decLen = step + 1;

                int bestToken;
                using (var decInputOrt = OrtValue.CreateTensorValueFromMemory(
                           OrtMemoryInfo.DefaultInstance,
                           decoderIdsBuf.AsMemory(0, decLen),
                           [1, decLen]))
                using (var results = _decoderSession.Run(
                           runOptions,
                           DecoderInputNames,
                           [encMaskOrt, decInputOrt, encHiddenOrt],
                           alignment is null ? DecoderOutputNames : MarianAlignmentGraph.Outputs))
                {
                    var logitsOrt = results[0];
                    var vocabSize = (int)logitsOrt.GetTensorTypeAndShape().Shape[2];
                    if (scratchPool.Length < vocabSize)
                    {
                        ArrayPool<float>.Shared.Return(scratchPool);
                        scratchPool = ArrayPool<float>.Shared.Rent(vocabSize);
                    }

                    var logitsSpan = logitsOrt.GetTensorDataAsSpan<float>();
                    var stepSlice = logitsSpan.Slice((decLen - 1) * vocabSize, vocabSize);
                    bestToken = PickArgMaxToken(stepSlice, forbidEos: step == 0, outputIds, scratchPool.AsSpan(0, vocabSize));
                    if (bestToken == _config.EosTokenId)
                        alignment?.Capture(results[1].GetTensorDataAsSpan<float>(), results[2].GetTensorDataAsSpan<float>(),
                            0, decLen, encSeqLen);
                }

                if (bestToken == _config.EosTokenId)
                {
                    break;
                }

                outputIds.Add(bestToken);
                decoderIdsBuf[decLen] = bestToken;
            }
        }
        finally
        {
            ArrayPool<float>.Shared.Return(scratchPool);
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
        RunOptions runOptions,
        float[] encoderHiddenFlat,
        long[] encoderAttentionMask,
        int encSeqLen,
        int hiddenSize,
        int maxSteps,
        int beamWidth,
        CancellationToken ct,
        MarianWordAlignment? alignment)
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
        double bestAlignedScore = double.NegativeInfinity;

        // WHY: Pre-tile encoder tensors once for batch=1 and batch=beamWidth instead of copying 100 KB+ per token step.
        using var singleMaskOrt = OrtValue.CreateTensorValueFromMemory(encoderAttentionMask, [1, encSeqLen]);
        using var singleHiddenOrt = OrtValue.CreateTensorValueFromMemory(encoderHiddenFlat, [1, encSeqLen, hiddenSize]);

        var tiledMask = new long[beamWidth * encSeqLen];
        var tiledHidden = new float[beamWidth * encoderHiddenFlat.Length];
        for (var b = 0; b < beamWidth; b++)
        {
            Array.Copy(encoderAttentionMask, 0, tiledMask, b * encSeqLen, encSeqLen);
            Array.Copy(encoderHiddenFlat, 0, tiledHidden, b * encoderHiddenFlat.Length, encoderHiddenFlat.Length);
        }

        using var beamMaskOrt = OrtValue.CreateTensorValueFromMemory(tiledMask, [beamWidth, encSeqLen]);
        using var beamHiddenOrt = OrtValue.CreateTensorValueFromMemory(tiledHidden, [beamWidth, encSeqLen, hiddenSize]);

        var batchedDecIds = new long[beamWidth * (maxSteps + 1)];
        var scratchPool = ArrayPool<float>.Shared.Rent(_config.VocabSize + 64);
        var topK = beamWidth * 2;
        Span<(int TokenId, double LogProb)> topTokensBuf = stackalloc (int, double)[16];

        try
        {
            for (var step = 0; step < maxSteps && activeBeams.Count > 0; step++)
            {
                ct.ThrowIfCancellationRequested();

                var batch = activeBeams.Count;
                var decLen = activeBeams[0].DecoderIds.Count;

                for (var b = 0; b < batch; b++)
                {
                    activeBeams[b].DecoderIds.CopyTo(batchedDecIds, b * decLen);
                }

                OrtValue? customMaskOrt = null;
                OrtValue? customHiddenOrt = null;
                OrtValue effectiveMaskOrt;
                OrtValue effectiveHiddenOrt;

                if (batch == 1)
                {
                    effectiveMaskOrt = singleMaskOrt;
                    effectiveHiddenOrt = singleHiddenOrt;
                }
                else if (batch == beamWidth)
                {
                    effectiveMaskOrt = beamMaskOrt;
                    effectiveHiddenOrt = beamHiddenOrt;
                }
                else
                {
                    customMaskOrt = OrtValue.CreateTensorValueFromMemory(
                        OrtMemoryInfo.DefaultInstance,
                        tiledMask.AsMemory(0, batch * encSeqLen),
                        [batch, encSeqLen]);
                    customHiddenOrt = OrtValue.CreateTensorValueFromMemory(
                        OrtMemoryInfo.DefaultInstance,
                        tiledHidden.AsMemory(0, batch * encoderHiddenFlat.Length),
                        [batch, encSeqLen, hiddenSize]);
                    effectiveMaskOrt = customMaskOrt;
                    effectiveHiddenOrt = customHiddenOrt;
                }

                var candidates = new List<BeamHypothesis>(batch * topK);

                try
                {
                    using var decInputOrt = OrtValue.CreateTensorValueFromMemory(
                        OrtMemoryInfo.DefaultInstance,
                        batchedDecIds.AsMemory(0, batch * decLen),
                        [batch, decLen]);
                    using var results = _decoderSession.Run(
                        runOptions,
                        DecoderInputNames,
                        [effectiveMaskOrt, decInputOrt, effectiveHiddenOrt],
                        alignment is null ? DecoderOutputNames : MarianAlignmentGraph.Outputs);

                    var logitsOrt = results[0];
                    var vocabSize = (int)logitsOrt.GetTensorTypeAndShape().Shape[2];
                    if (scratchPool.Length < vocabSize)
                    {
                        ArrayPool<float>.Shared.Return(scratchPool);
                        scratchPool = ArrayPool<float>.Shared.Rent(vocabSize);
                    }

                    var logitsSpan = logitsOrt.GetTensorDataAsSpan<float>();
                    var actualK = Math.Min(topK, topTokensBuf.Length);

                    for (var b = 0; b < batch; b++)
                    {
                        var beam = activeBeams[b];
                        var stepOffset = ((b * decLen) + (decLen - 1)) * vocabSize;
                        var stepSlice = logitsSpan.Slice(stepOffset, vocabSize);
                        var count = PickTopKLogProbs(
                            stepSlice,
                            actualK,
                            forbidEos: step == 0,
                            beam.Generated,
                            scratchPool.AsSpan(0, vocabSize),
                            topTokensBuf);

                        for (var t = 0; t < count; t++)
                        {
                            var (tokenId, tokenLogProb) = topTokensBuf[t];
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
                                if (alignment is not null && finishedBeams[^1].NormalizedScore > bestAlignedScore)
                                {
                                    bestAlignedScore = finishedBeams[^1].NormalizedScore;
                                    alignment.Capture(results[1].GetTensorDataAsSpan<float>(),
                                        results[2].GetTensorDataAsSpan<float>(), b, decLen, encSeqLen);
                                }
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
                finally
                {
                    customMaskOrt?.Dispose();
                    customHiddenOrt?.Dispose();
                }

                candidates.Sort(static (a, b) => b.LogProb.CompareTo(a.LogProb));
                activeBeams.Clear();
                for (var i = 0; i < candidates.Count && activeBeams.Count < beamWidth; i++)
                {
                    activeBeams.Add(candidates[i]);
                }

                if (finishedBeams.Count >= beamWidth && activeBeams.Count > 0)
                {
                    var bestFinished = finishedBeams.Max(static f => f.NormalizedScore);
                    var bestPossibleActive = activeBeams[0].LogProb / Math.Pow((5.0 + activeBeams[0].Generated.Count) / 6.0, 0.6);
                    if (bestFinished >= bestPossibleActive)
                    {
                        break;
                    }
                }
            }
        }
        finally
        {
            ArrayPool<float>.Shared.Return(scratchPool);
        }

        finishedBeams.AddRange(activeBeams);
        if (finishedBeams.Count == 0)
        {
            return [];
        }

        var winner = finishedBeams.MaxBy(static b => b.NormalizedScore)!;
        if (!winner.Finished) alignment?.Discard();
        return winner.Generated;
    }

    private int PickArgMaxToken(
        ReadOnlySpan<float> stepLogits,
        bool forbidEos,
        List<int> generatedSoFar,
        Span<float> scratch)
    {
        stepLogits.CopyTo(scratch);
        var vocabSize = scratch.Length;

        foreach (var badId in _config.BadTokenIdsArray)
        {
            if ((uint)badId < (uint)vocabSize)
            {
                scratch[badId] = float.NegativeInfinity;
            }
        }

        if (forbidEos && (uint)_config.EosTokenId < (uint)vocabSize)
        {
            scratch[_config.EosTokenId] = float.NegativeInfinity;
        }

        var blocked = GetNoRepeatBigramBlockedSet(generatedSoFar);
        if (blocked is not null)
        {
            foreach (var bId in blocked)
            {
                if ((uint)bId < (uint)vocabSize)
                {
                    scratch[bId] = float.NegativeInfinity;
                }
            }
        }

        var bestId = IndexOfMaxSimd(scratch);
        return bestId >= 0 && !float.IsNegativeInfinity(scratch[bestId]) ? bestId : _config.EosTokenId;
    }

    private int PickTopKLogProbs(
        ReadOnlySpan<float> stepLogits,
        int k,
        bool forbidEos,
        List<int> generatedSoFar,
        Span<float> scratch,
        Span<(int TokenId, double LogProb)> output)
    {
        stepLogits.CopyTo(scratch);
        var vocabSize = scratch.Length;

        foreach (var badId in _config.BadTokenIdsArray)
        {
            if ((uint)badId < (uint)vocabSize)
            {
                scratch[badId] = float.NegativeInfinity;
            }
        }

        var maxIdx = IndexOfMaxSimd(scratch);
        if (maxIdx < 0 || float.IsNegativeInfinity(scratch[maxIdx]))
        {
            output[0] = (_config.EosTokenId, -100.0);
            return 1;
        }

        var maxLogit = scratch[maxIdx];
        var cutoff = maxLogit - 25.0f;
        double sumExp = 0.0;
        var vecWidth = Vector<float>.Count;
        var cutoffVec = new Vector<float>(cutoff);
        var i = 0;
        ref float baseRef = ref MemoryMarshal.GetReference(scratch);

        if (Vector.IsHardwareAccelerated && vocabSize >= vecWidth)
        {
            for (; i <= vocabSize - vecWidth; i += vecWidth)
            {
                var v = Vector.LoadUnsafe(ref baseRef, (nuint)i);
                if (!Vector.GreaterThanAny(v, cutoffVec))
                {
                    continue;
                }

                for (var lane = 0; lane < vecWidth; lane++)
                {
                    var val = scratch[i + lane];
                    if (val > cutoff)
                    {
                        sumExp += MathF.Exp(val - maxLogit);
                    }
                }
            }
        }

        for (; i < vocabSize; i++)
        {
            var val = scratch[i];
            if (val > cutoff)
            {
                sumExp += MathF.Exp(val - maxLogit);
            }
        }

        var logDenominator = (double)maxLogit + Math.Log(Math.Max(sumExp, 1e-30));

        if (forbidEos && (uint)_config.EosTokenId < (uint)vocabSize)
        {
            scratch[_config.EosTokenId] = float.NegativeInfinity;
        }

        var blocked = GetNoRepeatBigramBlockedSet(generatedSoFar);
        if (blocked is not null)
        {
            foreach (var bId in blocked)
            {
                if ((uint)bId < (uint)vocabSize)
                {
                    scratch[bId] = float.NegativeInfinity;
                }
            }
        }

        var count = 0;
        var limit = Math.Min(k, output.Length);
        for (var pick = 0; pick < limit; pick++)
        {
            var idx = IndexOfMaxSimd(scratch);
            if (idx < 0)
            {
                break;
            }

            var val = scratch[idx];
            if (float.IsNegativeInfinity(val))
            {
                break;
            }

            scratch[idx] = float.NegativeInfinity;
            output[count++] = (idx, val - logDenominator);
        }

        if (count == 0)
        {
            output[0] = (_config.EosTokenId, -100.0);
            return 1;
        }

        return count;
    }

    public static int IndexOfMaxSimd(ReadOnlySpan<float> values)
    {
        if (values.IsEmpty)
        {
            return -1;
        }

        var n = values.Length;
        var vecWidth = Vector<float>.Count;
        var maxVal = float.NegativeInfinity;
        var i = 0;
        ref float baseRef = ref MemoryMarshal.GetReference(values);

        if (Vector.IsHardwareAccelerated && n >= vecWidth)
        {
            var maxVec = new Vector<float>(float.NegativeInfinity);
            for (; i <= n - vecWidth; i += vecWidth)
            {
                var v = Vector.LoadUnsafe(ref baseRef, (nuint)i);
                // WHY: x86 vmaxps propagates a right-hand NaN into maxVec; GreaterThan + ConditionalSelect ignores NaN lanes.
                var gt = Vector.GreaterThan(v, maxVec);
                maxVec = Vector.ConditionalSelect(gt, v, maxVec);
            }

            for (var lane = 0; lane < vecWidth; lane++)
            {
                if (maxVec[lane] > maxVal)
                {
                    maxVal = maxVec[lane];
                }
            }
        }

        for (; i < n; i++)
        {
            if (values[i] > maxVal)
            {
                maxVal = values[i];
            }
        }

        if (float.IsNegativeInfinity(maxVal))
        {
            return -1;
        }

        return values.IndexOf(maxVal);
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

            if (ch is ',' or '?' or '!' or ';' &&
                ((i > 0 && TargetLanguageRule.IsHan(text[i - 1])) ||
                 (i + 1 < text.Length && TargetLanguageRule.IsHan(text[i + 1]))))
            {
                sb.Append(ch switch
                {
                    ',' => '，',
                    '?' => '？',
                    ';' => '；',
                    _ => '！',
                });
                continue;
            }

            if (ch == ':' &&
                !(i > 0 && i + 1 < text.Length && char.IsAsciiDigit(text[i - 1]) && char.IsAsciiDigit(text[i + 1])) &&
                ((i > 0 && TargetLanguageRule.IsHan(text[i - 1])) ||
                 (i + 1 < text.Length && TargetLanguageRule.IsHan(text[i + 1]))))
            {
                sb.Append('：');
                continue;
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
            .Replace(" 's", "'s", StringComparison.Ordinal)
            .Replace(" 're", "'re", StringComparison.Ordinal)
            .Replace(" 've", "'ve", StringComparison.Ordinal)
            .Replace(" 'll", "'ll", StringComparison.Ordinal)
            .Replace(" 'd", "'d", StringComparison.Ordinal)
            .Replace(" 'm", "'m", StringComparison.Ordinal);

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
        "et al", "approx", "dept", "est", "ver", "vol", "ch", "sec",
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
            if (SentenceAbbreviations.Contains(preceding))
            {
                return false;
            }

            // WHY: Only treat a single capital letter ("J.") as a personal initial when not preceded by a label noun ("Plan B.").
            if (preceding.Length == 1 && char.IsAsciiLetterUpper(preceding[0]))
            {
                var beforeInitial = wordStart > 0 ? text[..wordStart].TrimEnd() : string.Empty;
                var prevSpaceIdx = beforeInitial.LastIndexOfAny([' ', '\t', '\n', '\r']);
                var prevWord = prevSpaceIdx >= 0 ? beforeInitial[(prevSpaceIdx + 1)..] : beforeInitial;
                if (prevWord.Length == 0 ||
                    SentenceAbbreviations.Contains(prevWord.Trim('.')) ||
                    (prevWord.Length == 1 && char.IsAsciiLetterUpper(prevWord[0])))
                {
                    return false;
                }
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
