using Glossa.Core;
using WordSpan = (int Start, int Length);

namespace Glossa.Engines;

internal sealed class MarianWordAlignment(Dictionary<WordSpan, WordSpan> links, int sourceOffset = 0, int targetOffset = 0)
{
    private const int Heads = 8;
    private const float MinimumWordWeight = 0.34f;
    private const float MinimumLead = 0.08f;
    private const float MinimumPhraseWeight = 0.28f;
    private float[]? _weights;

    internal MarianWordAlignment At(int sourceStart, int targetStart) =>
        sourceStart == 0 && targetStart == 0 ? this : new(links, sourceStart, targetStart);

    internal void Discard() => _weights = null;

    internal void Capture(ReadOnlySpan<float> early, ReadOnlySpan<float> late, int beam, int rows, int columns)
    {
        _weights = null;
        if (rows is < 2 or > 128 || columns is < 3 or > TranslationAnswer.WordLimit || beam is < 0 or > 3)
            return;
        int stride = rows * columns;
        if (early.Length != late.Length || early.Length % (Heads * stride) != 0 || early.Length < (beam + 1) * Heads * stride)
            return;

        // WHY: At EOS each decoder input row sees its own translated token.
        // Row zero sees only the start token. In this export the early heads
        // agree on ordinary words and late head zero resolves more particles.
        int start = beam * Heads * stride + columns;
        var weights = new float[stride - columns];
        for (int i = 0; i < weights.Length; i++)
        {
            float total = 0;
            for (int h = 0; h < Heads; h++) total += early[start + h * stride + i];
            weights[i] = 0.6f * total / Heads + 0.4f * late[start + i];
            if (!float.IsFinite(weights[i]) || weights[i] < 0) return;
        }
        _weights = weights;
    }

    internal void Resolve(string source, string encoderInput, IReadOnlyList<string> pieces, string translation,
        IReadOnlyList<int> ids, string?[] vocabulary)
    {
        int columns = pieces.Count + 2;
        if (_weights is null || _weights.Length != ids.Count * columns) return;
        var words = SentenceLocator.WordRanges(source);
        if (words.Count < 2) return;

        // WHY: The source language tag and EOS have no text position. A failed
        // round trip (unknown pieces, normalization, elision) invalidates offsets.
        var inputWords = encoderInput == source ? words : MatchEncoderWords(source, words, encoderInput);
        if (inputWords.Count != words.Count) return;
        var owners = new int[columns];
        Array.Fill(owners, -1);
        int cursor = 0, word = 0;
        for (int i = 0; i < pieces.Count; i++)
        {
            if (!Consume(encoderInput, pieces[i], ref cursor, out var span)) return;
            if (span.Length == 0) continue;
            while (word < words.Count && inputWords[word].Start + inputWords[word].Length <= span.Start) word++;
            if (word < words.Count && inputWords[word].Start <= span.Start && cursor <= inputWords[word].Start + inputWords[word].Length)
                owners[i + 1] = word;
        }
        if (cursor != encoderInput.Length) return;

        var scores = new float[words.Count];
        var candidates = new WordSpan[words.Count];
        var anchors = new WordSpan[words.Count];
        var strength = new float[words.Count];
        cursor = 0;
        for (int i = 0; i < ids.Count; i++)
        {
            int id = ids[i];
            if ((uint)id >= (uint)vocabulary.Length || vocabulary[id] is not { } piece ||
                !Consume(translation, piece, ref cursor, out var target)) return;
            if (target.Length == 0 || !IsChinese(translation.AsSpan(target.Start, target.Length))) continue;
            var (best, lead) = StrongestWord(_weights.AsSpan(i * columns, columns), owners, scores);
            target = TrimParticles(translation, target);
            if (target.Length == 0) continue;
            if (scores[best] >= MinimumPhraseWeight && scores[best] > strength[best])
            {
                anchors[best] = target;
                strength[best] = scores[best];
            }
            if (scores[best] < MinimumWordWeight || lead < MinimumLead) continue;

            ref var previous = ref candidates[best];
            if (previous.Length == 0) previous = target;
            else if (previous.Start + previous.Length == target.Start) previous.Length += target.Length;
            else previous = (-1, -1);
        }
        if (cursor != translation.Length) return;
        var local = sourceOffset == 0 && targetOffset == 0 ? links : new Dictionary<WordSpan, WordSpan>();
        for (int i = 0; i < words.Count; i++)
        {
            if (candidates[i].Length is < 1 or > 6 ||
                candidates[i].Length == 1 && translation[candidates[i].Start] is '者' or '们' or '性' or '化') continue;
            string token = source.Substring(words[i].Start, words[i].Length).ToLowerInvariant();
            if (token is "the" or "a" or "an" or "of" or "to" or "in" or "on" or "at" or "by" or "for" or "with" ||
                !token.All(char.IsAsciiLetter)) continue;
            local[words[i]] = candidates[i];
        }
        EnglishPhrases.Resolve(source, words, translation, local, anchors);
        // WHY: A decoder piece can contain an extra verb (提供免费).
        // Narrow only within this occurrence, after phrases have claimed
        // their particles, and never split a meaning shared by a phrase.
        foreach (var range in words)
        {
            if (!local.TryGetValue(range, out var hit) || hit.Length <= 2) continue;
            var token = source.Substring(range.Start, range.Length);
            var fused = translation.Substring(hit.Start, hit.Length);
            if (OnDeviceTranslationEngine.TryAlignWordInTranslation(token, fused) is { Length: >= 2 } part &&
                part.Length < hit.Length && !local.Any(other => other.Key != range && other.Value == hit))
                local[range] = (hit.Start + part.Start, part.Length);
        }
        if (local == links) return;
        foreach (var (wordSpan, hit) in local)
            links[(sourceOffset + wordSpan.Start, wordSpan.Length)] = (targetOffset + hit.Start, hit.Length);
    }

    private static (int Word, float Lead) StrongestWord(ReadOnlySpan<float> weights, int[] owners, float[] scores)
    {
        Array.Clear(scores);
        float other = 0;
        for (int j = 0; j < weights.Length; j++)
        {
            float score = weights[j];
            if (owners[j] >= 0) scores[owners[j]] += score;
            else other = Math.Max(other, score);
        }
        int best = 0;
        for (int j = 1; j < scores.Length; j++)
        {
            if (scores[j] > scores[best])
            {
                other = Math.Max(other, scores[best]);
                best = j;
            }
            else other = Math.Max(other, scores[j]);
        }
        return (best, scores[best] - other);
    }

    private static IReadOnlyList<WordSpan> MatchEncoderWords(string source, IReadOnlyList<WordSpan> words, string input)
    {
        var encoded = SentenceLocator.WordRanges(input);
        // WHY: Qualifiers and collapsed verbs can cancel out in the word
        // count. Reconcile each edit before attributing a translated token.
        var mapped = new List<WordSpan>(words.Count);
        foreach (var span in encoded)
        {
            if (mapped.Count == words.Count) return [];
            var word = words[mapped.Count];
            var original = source.AsSpan(word.Start, word.Length);
            var token = input.AsSpan(span.Start, span.Length);
            if (token is "computer" && original.Equals("mouse", StringComparison.OrdinalIgnoreCase) ||
                token is "construction" && original.Equals("crane", StringComparison.OrdinalIgnoreCase))
                continue;

            // WHY: Both "hold down" and "press and hold down" encode as
            // "press and hold". The first adds a word and the second loses one.
            if (token is "and" && original.Equals("down", StringComparison.OrdinalIgnoreCase) &&
                source.AsSpan(0, word.Start).EndsWith("hold ", StringComparison.OrdinalIgnoreCase) &&
                input.AsSpan(span.Start).StartsWith("and hold ", StringComparison.Ordinal))
                continue;
            mapped.Add(span);
            bool omittedDown = token is "hold" &&
                source.AsSpan(word.Start).StartsWith("hold down ", StringComparison.OrdinalIgnoreCase) &&
                !input.AsSpan(span.Start).StartsWith("hold down ", StringComparison.OrdinalIgnoreCase);
            if (omittedDown || token is "undo" && original.Equals("roll", StringComparison.OrdinalIgnoreCase))
            {
                if (mapped.Count == words.Count) return [];
                var next = words[mapped.Count];
                if (!source.AsSpan(next.Start, next.Length).Equals(omittedDown ? "down" : "back", StringComparison.OrdinalIgnoreCase)) return [];
                mapped.Add((span.Start + span.Length, 0));
            }
        }
        return mapped;
    }

    private static bool Consume(string text, string piece, ref int cursor, out WordSpan span)
    {
        span = default;
        int start = -1;
        foreach (char c in piece)
        {
            if (c == SentencePieceUnigramModel.SpaceSymbol) continue;
            while (cursor < text.Length && char.IsWhiteSpace(text[cursor])) cursor++;
            if (start < 0) start = cursor;
            if (cursor == text.Length || (text[cursor] != c &&
                !(c is ',' or '?' or '!' or ';' or ':' && text[cursor] == c + 0xfee0))) return false;
            cursor++;
        }
        if (start >= 0) span = (start, cursor - start);
        return true;
    }

    private static bool IsChinese(ReadOnlySpan<char> text)
    {
        foreach (char c in text)
            if (!TargetLanguageRule.IsHan(c)) return false;
        return true;
    }

    private static WordSpan TrimParticles(string translation, WordSpan span)
    {
        var text = translation.AsSpan(span.Start, span.Length);
        if (text is "把" or "将" or "将把" or "被" or "个" or "一个" or "一只" or "一场" or "我把" or "你把" or "他把" or "她把")
            return default;
        if (text.Length > 2 && text[0] is '这' or '那' or '一' && text[1] is '个' or '本' or '封' or '条' or '只' or '件' or '张' or '位')
        {
            span.Start += 2;
            span.Length -= 2;
        }
        if (text[^1] is '的' or '了' or '吗' or '呢' && text is not ("为了" or "目的" or "真的"))
            span.Length--;
        return span;
    }
}
