using System.Text;
using System.Text.RegularExpressions;
using Glossa.Core;

namespace Glossa.Capture;

public readonly record struct WordHitResult(
    int ParagraphIndex,
    int WordIndex,
    OcrWordBox Word,
    OcrParagraph Paragraph);

public static partial class OcrGeometry
{
    public const double DefaultHoverLogicalWidth = 900.0;
    public const double DefaultHoverLogicalHeight = 208.0;

    [GeneratedRegex(
        @"(?<![A-Za-z0-9_])(?:[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]{1,253}\.[A-Za-z]{2,63}|[0-9]{1,4}:[0-9]{1,2}(?::[0-9]{2})?|[0-9]{1,4}/[0-9]{1,4}(?:/[0-9]{1,4})?|(?=[A-Za-z0-9_-]{0,31}[0-9])[A-Za-z0-9]+(?:[-_][A-Za-z0-9]+)+)(?![A-Za-z0-9_])",
        RegexOptions.CultureInvariant)]
    private static partial Regex CompactSmartTokenRegex();

    public static ScreenPoint MapCursorToImagePoint(
        PhysicalPoint cursorPhysical,
        PixelRect capturedRegion,
        int imageWidth,
        int imageHeight)
    {
        double scaleX = capturedRegion.Width > 0 ? (double)imageWidth / capturedRegion.Width : 1.0;
        double scaleY = capturedRegion.Height > 0 ? (double)imageHeight / capturedRegion.Height : 1.0;
        return new ScreenPoint(
            (cursorPhysical.X - capturedRegion.X) * scaleX,
            (cursorPhysical.Y - capturedRegion.Y) * scaleY);
    }

    private static double DistanceSquared(ScreenPoint point, ScreenRect box, double reach)
    {
        if (box.IsEmpty || !double.IsFinite(box.Width) || !double.IsFinite(box.Height))
            return double.PositiveInfinity;
        double dx = HorizontalGap(point.X, box);
        double dy = Math.Max(0, Math.Max(box.MinY - point.Y, point.Y - box.MaxY));
        return dx <= reach && dy <= reach / 2 ? dx * dx + dy * dy : double.PositiveInfinity;
    }

    public static int? FindLineIndexAtPoint(ScreenPoint point, IReadOnlyList<ScreenRect> boxes)
    {
        int? best = null;
        double closest = double.PositiveInfinity;
        for (int i = 0; i < boxes.Count; i++)
        {
            double distance = DistanceSquared(point, boxes[i], Math.Abs(boxes[i].Height));
            if (distance >= closest) continue;
            best = i;
            closest = distance;
        }
        return best;
    }

    private static int OffsetAtX(double x, ScreenRect box, int start, int length)
    {
        double fraction = Math.Clamp((x - box.MinX) / Math.Abs(box.Width), 0, 1);
        return start + Math.Min(length - 1, (int)(fraction * length));
    }

    public static int? FindCharacterOffsetAtX(double x, IReadOnlyList<RecognizedSegment> segments, double reach)
    {
        int? best = null;
        double closest = double.PositiveInfinity;
        foreach (var segment in segments)
        {
            double gap = HorizontalGap(x, segment.Box);
            if (segment.Length <= 0 || segment.Box.IsEmpty || !(gap <= reach && gap < closest)) continue;
            closest = gap;
            best = OffsetAtX(x, segment.Box, segment.Start, segment.Length);
        }
        return best;
    }

    // WHY: A wide line rectangle can straddle another label. Compare actual word
    // boxes across all nearby lines before reconstructing just the winning paragraph.
    private static (int Line, int Offset)? FindWord(ScreenPoint point, IReadOnlyList<RecognizedLine> lines)
    {
        (int, int)? best = null;
        double closest = double.PositiveInfinity;
        for (int i = 0; i < lines.Count; i++)
        {
            var line = lines[i];
            double reach = line.Box.Height;
            double rowDistance = DistanceSquared(point, line.Box, reach);
            if (!double.IsFinite(rowDistance) || string.IsNullOrEmpty(line.Text)) continue;

            if (line.EffectiveSegments.Count == 0)
            {
                if (rowDistance >= closest) continue;
                int? index = line.Text.All(IsCjkChar)
                    ? OffsetAtX(point.X, line.Box, 0, line.Text.Length)
                    : PointerText.OnlyWordOffset(line.Text);
                if (index is null) continue;
                closest = rowDistance;
                best = (i, index.Value);
                continue;
            }

            foreach (var segment in line.EffectiveSegments)
            {
                if (segment.Start < 0 || segment.Length <= 0 || segment.Start > line.Text.Length - segment.Length) continue;
                double distance = DistanceSquared(point, segment.Box, reach);
                if (distance >= closest) continue;
                closest = distance;
                best = (i, OffsetAtX(point.X, segment.Box, segment.Start, segment.Length));
            }
        }

        return best;
    }

    public static IReadOnlyList<int> ReadingOrderIndices(IReadOnlyList<ScreenRect> boxes)
    {
        int[] indices = Enumerable.Range(0, boxes.Count).ToArray();
        Array.Sort(indices, (a, b) =>
        {
            ScreenRect lhs = boxes[a].Standardized;
            ScreenRect rhs = boxes[b].Standardized;
            double overlap = Math.Min(lhs.MaxY, rhs.MaxY) - Math.Max(lhs.MinY, rhs.MinY);
            if (overlap > 0.5 * Math.Min(lhs.Height, rhs.Height))
            {
                return lhs.MinX.CompareTo(rhs.MinX);
            }

            return lhs.MinY.CompareTo(rhs.MinY);
        });
        return indices;
    }

    public static (string Text, int LineStart) BuildWrappedParagraphAround(
        int targetIndex,
        IReadOnlyList<RecognizedLine> lines)
    {
        var chain = new List<int> { targetIndex };

        while (chain.Count < lines.Count)
        {
            int? above = FindNearestLine(lines, chain[0], i => ContinuesLine(lines[i], lines[chain[0]]), chain);
            if (above is null) break;
            chain.Insert(0, above.Value);
        }

        while (chain.Count < lines.Count)
        {
            int? below = FindNearestLine(lines, chain[^1], i => ContinuesLine(lines[chain[^1]], lines[i]), chain);
            if (below is null) break;
            chain.Add(below.Value);
        }

        var sb = new StringBuilder();
        int lineStart = 0;
        for (int pos = 0; pos < chain.Count; pos++)
        {
            int idx = chain[pos];
            string nextText = lines[idx].Text;
            if (pos > 0)
            {
                if (sb.Length > 1 && nextText.Length > 0 && sb[^1] == '-' && char.IsLower(nextText[0]) && char.IsLetter(sb[^2]))
                {
                    sb.Length -= 1;
                }
                else
                {
                    sb.Append(SeparatorBetween(sb.ToString(), nextText));
                }
            }

            if (idx == targetIndex)
            {
                lineStart = sb.Length;
            }

            sb.Append(nextText);
        }

        return (sb.ToString(), lineStart);
    }

    public static SourceText? LocateHoverSentence(
        PhysicalPoint cursorPhysical,
        PixelRect capturedRegion,
        int imageWidth,
        int imageHeight,
        IReadOnlyList<RecognizedLine> lines)
    {
        var pixel = MapCursorToImagePoint(cursorPhysical, capturedRegion, imageWidth, imageHeight);
        if (FindWord(pixel, lines) is not { } hit) return null;
        var (text, lineStart) = BuildWrappedParagraphAround(hit.Line, lines);
        return PointerText.Locate(text, lineStart + hit.Offset);
    }

    public static IReadOnlyList<OcrWordBox> ExtractSmartWordsFromLine(RecognizedLine line)
    {
        string trimmed = line.Text.Trim();
        if (string.IsNullOrEmpty(trimmed) || line.Box.IsEmpty)
        {
            return [];
        }

        if (line.EffectiveSegments.Count == 0)
        {
            return SynthesizeWordBoxesFromText(trimmed, line.Box);
        }

        int skip = line.Text.IndexOf(trimmed, StringComparison.Ordinal);
        if (skip < 0) skip = 0;

        var rawWords = new List<(int Start, int End, OcrWordBox Box)>(line.EffectiveSegments.Count);
        foreach (var seg in line.EffectiveSegments)
        {
            if (seg.Length <= 0 || seg.Box.IsEmpty)
            {
                continue;
            }

            int start = seg.Start - skip;
            int end = seg.End - skip;
            if (start < 0 || end > trimmed.Length || start >= end)
            {
                continue;
            }

            ScreenRect clampedBox = seg.Box.Intersection(line.Box) ?? seg.Box;
            if (clampedBox.IsEmpty)
            {
                continue;
            }

            string slice = trimmed[start..end];
            rawWords.Add((
                start,
                end,
                new OcrWordBox(slice, clampedBox.MinX, clampedBox.MinY, clampedBox.Width, clampedBox.Height)));
        }

        if (rawWords.Count == 0)
        {
            return SynthesizeWordBoxesFromText(trimmed, line.Box);
        }

        rawWords.Sort((a, b) =>
        {
            int cmp = a.Start.CompareTo(b.Start);
            return cmp != 0 ? cmp : a.End.CompareTo(b.End);
        });

        return MergeSmartTokensInTrimmedLine(trimmed, rawWords);
    }

    internal static IReadOnlyList<OcrWordBox> MergeSmartTokensInTrimmedLine(
        string trimmed,
        IReadOnlyList<(int Start, int End, OcrWordBox Box)> words)
    {
        if (words.Count <= 1 || trimmed.IndexOfAny(['@', ':', '/', '-', '_']) < 0)
        {
            return words.Select(w => w.Box).ToList();
        }

        MatchCollection matches = CompactSmartTokenRegex().Matches(trimmed);
        if (matches.Count == 0)
        {
            return words.Select(w => w.Box).ToList();
        }

        var result = new List<OcrWordBox>(words.Count);
        int index = 0;

        foreach (Match match in matches)
        {
            int matchStart = match.Index;
            int matchEnd = match.Index + match.Length;

            while (index < words.Count && words[index].End <= matchStart)
            {
                result.Add(words[index].Box);
                index++;
            }

            // WHY: A single OCR token can span several neighboring word boxes.
            if (index >= words.Count || words[index].Start != matchStart)
            {
                continue;
            }

            int end = index;
            ScreenRect mergedRect = words[index].Box.Bounds;
            float minConf = words[index].Box.Confidence;

            while (end < words.Count && words[end].End <= matchEnd)
            {
                mergedRect = mergedRect.Union(words[end].Box.Bounds);
                minConf = Math.Min(minConf, words[end].Box.Confidence);
                end++;
            }

            if (end > index + 1 && words[end - 1].End == matchEnd)
            {
                result.Add(new OcrWordBox(
                    Text: trimmed[matchStart..matchEnd],
                    X: mergedRect.MinX,
                    Y: mergedRect.MinY,
                    Width: mergedRect.Width,
                    Height: mergedRect.Height,
                    Confidence: minConf));
                index = end;
            }
        }

        while (index < words.Count)
        {
            result.Add(words[index].Box);
            index++;
        }

        return result;
    }

    public static IReadOnlyList<OcrWordBox> SynthesizeWordBoxesFromText(string text, ScreenRect lineBox)
    {
        if (string.IsNullOrWhiteSpace(text) || lineBox.IsEmpty)
        {
            return [];
        }

        var segments = BuildProportionalSegments(text, lineBox);
        return segments
            .Select(s => new OcrWordBox(
                text.Substring(s.Start, s.Length),
                s.Box.MinX,
                s.Box.MinY,
                s.Box.Width,
                s.Box.Height))
            .ToList();
    }

    public static IReadOnlyList<RecognizedSegment> BuildProportionalSegments(string text, ScreenRect lineBox)
    {
        if (string.IsNullOrEmpty(text) || lineBox.IsEmpty)
        {
            return [];
        }

        var tokenRanges = new List<(int Start, int Length)>();
        var smartSpans = new List<(int Start, int End)>();
        foreach (Match m in CompactSmartTokenRegex().Matches(text))
        {
            smartSpans.Add((m.Index, m.Index + m.Length));
        }

        int i = 0;
        int smartIdx = 0;
        while (i < text.Length)
        {
            while (smartIdx < smartSpans.Count && smartSpans[smartIdx].End <= i)
            {
                smartIdx++;
            }

            if (smartIdx < smartSpans.Count && smartSpans[smartIdx].Start == i)
            {
                int len = smartSpans[smartIdx].End - i;
                tokenRanges.Add((i, len));
                i = smartSpans[smartIdx].End;
                continue;
            }

            char ch = text[i];
            if (char.IsWhiteSpace(ch))
            {
                i++;
                continue;
            }

            if (IsCjkChar(ch))
            {
                tokenRanges.Add((i, 1));
                i++;
                continue;
            }

            if (char.IsLetterOrDigit(ch))
            {
                int start = i;
                while (i < text.Length &&
                       !char.IsWhiteSpace(text[i]) &&
                       !IsCjkChar(text[i]) &&
                       (char.IsLetterOrDigit(text[i]) || text[i] is '\'' or '’'))
                {
                    if (smartIdx < smartSpans.Count && i == smartSpans[smartIdx].Start)
                    {
                        break;
                    }

                    i++;
                }

                tokenRanges.Add((start, i - start));
                continue;
            }

            i++;
        }

        if (tokenRanges.Count == 0)
        {
            return [new RecognizedSegment(0, text.Length, lineBox)];
        }

        double totalWeight = 0;
        double[] prefixWeights = new double[text.Length + 1];
        for (int c = 0; c < text.Length; c++)
        {
            totalWeight += IsCjkChar(text[c]) ? 1.8 : 1.0;
            prefixWeights[c + 1] = totalWeight;
        }

        if (totalWeight <= 0) totalWeight = 1.0;

        var result = new List<RecognizedSegment>(tokenRanges.Count);
        foreach (var (start, len) in tokenRanges)
        {
            double x0 = lineBox.MinX + (prefixWeights[start] / totalWeight) * lineBox.Width;
            double x1 = lineBox.MinX + (prefixWeights[start + len] / totalWeight) * lineBox.Width;
            result.Add(new RecognizedSegment(
                start,
                len,
                new ScreenRect(x0, lineBox.MinY, Math.Max(1.0, x1 - x0), lineBox.Height)));
        }

        return result;
    }

    public static IReadOnlyList<OcrParagraph> GroupIntoParagraphs(
        IReadOnlyList<RecognizedLine> lines,
        CapturedBitmap? bitmap = null)
    {
        var usable = lines
            .Where(l => !string.IsNullOrWhiteSpace(l.Text) && l.Box.Width > 0 && l.Box.Height > 0)
            .OrderBy(l => l.Box.MinY)
            .ThenBy(l => l.Box.MinX)
            .ToList();

        if (usable.Count == 0)
        {
            return [];
        }

        var values = usable.Where(l => IsValueCell(l.Text.Trim())).ToArray();
        var rawBlocks = new List<List<RecognizedLine>>();
        foreach (var line in usable)
        {
            int bestBlock = -1;
            double bestGap = double.PositiveInfinity;

            for (int b = 0; b < rawBlocks.Count; b++)
            {
                var lastLine = rawBlocks[b][^1];
                if (LineBelongsAfter(line, lastLine, bitmap))
                {
                    double gap = Math.Abs(line.Box.MinY - lastLine.Box.MaxY);
                    if (gap < bestGap)
                    {
                        bestGap = gap;
                        bestBlock = b;
                    }
                }
            }

            // WHY: Pair a label with the number under it before the heading above can absorb it.
            if (bestBlock >= 0 && !values.Any(value => IsAlignedLabelValuePair(line, value)))
            {
                rawBlocks[bestBlock].Add(line);
            }
            else
            {
                rawBlocks.Add([line]);
            }
        }

        var orderedBlocks = OrderParagraphBlocks(rawBlocks);
        var paragraphs = new List<OcrParagraph>(orderedBlocks.Count);

        for (int idx = 0; idx < orderedBlocks.Count; idx++)
        {
            var blockLines = orderedBlocks[idx];
            ScreenRect bounds = blockLines[0].Box;
            var words = new List<OcrWordBox>();

            for (int i = 0; i < blockLines.Count; i++)
            {
                if (i > 0) bounds = bounds.Union(blockLines[i].Box);
                words.AddRange(ExtractSmartWordsFromLine(blockLines[i]));
            }

            string joinedText = JoinBlockLines(blockLines.Select(l => l.Text.Trim()).ToList());
            var kind = VisualLayoutAnalyzer.ClassifyBlock(blockLines, joinedText, bitmap);
            paragraphs.Add(new OcrParagraph(
                Id: $"p{idx + 1}",
                Text: joinedText,
                X: bounds.MinX,
                Y: bounds.MinY,
                Width: bounds.Width,
                Height: bounds.Height,
                Words: words,
                Lines: blockLines,
                BlockKind: kind));
        }

        return paragraphs;
    }

    public static WordHitResult? HitTestWordAtPoint(
        ScreenPoint imagePoint,
        IReadOnlyList<OcrParagraph> paragraphs)
    {
        WordHitResult? best = null;
        double bestDistance = double.PositiveInfinity;

        for (int p = 0; p < paragraphs.Count; p++)
        {
            var paragraph = paragraphs[p];
            for (int w = 0; w < paragraph.Words.Count; w++)
            {
                var word = paragraph.Words[w];
                ScreenRect box = word.Bounds;
                if (box.IsEmpty) continue;

                double dx = Math.Max(0.0, Math.Max(box.MinX - imagePoint.X, imagePoint.X - box.MaxX));
                double dy = Math.Max(0.0, Math.Max(box.MinY - imagePoint.Y, imagePoint.Y - box.MaxY));
                double distance = Math.Sqrt(dx * dx + dy * dy);

                if (distance <= box.Height * 0.3 && distance < bestDistance)
                {
                    bestDistance = distance;
                    best = new WordHitResult(p, w, word, paragraph);
                }
            }
        }

        return best;
    }

    public static IReadOnlyList<PixelRect> ComputeSpeculativeBands(
        int imageWidth,
        int imageHeight,
        double targetBandPixels = 2_000_000.0,
        int overlapPixels = 160)
    {
        if (imageWidth <= 0 || imageHeight <= 0)
        {
            return [];
        }

        int maxByOverlap = Math.Max(1, imageHeight / Math.Max(1, overlapPixels * 2));
        int wanted = (int)Math.Ceiling((double)imageWidth * imageHeight / Math.Max(250_000.0, targetBandPixels));
        int count = Math.Clamp(wanted, 1, Math.Min(4, maxByOverlap));

        if (count == 1)
        {
            return [new PixelRect(0, 0, imageWidth, imageHeight)];
        }

        double step = (double)imageHeight / count;
        var bands = new List<PixelRect>(count);
        for (int i = 0; i < count; i++)
        {
            int top = i == 0 ? 0 : Math.Max(0, (int)Math.Round(i * step - overlapPixels * 0.5));
            int bottom = i == count - 1
                ? imageHeight
                : Math.Min(imageHeight, (int)Math.Round((i + 1) * step + overlapPixels * 0.5));
            bands.Add(new PixelRect(0, top, imageWidth, Math.Max(1, bottom - top)));
        }

        return bands;
    }

    public static ScreenText JoinBandReadings(
        IReadOnlyList<(PixelRect Band, IReadOnlyList<RecognizedLine> Lines)> parts,
        int fullImageHeight)
    {
        static bool IsSameLineBox(ScreenRect a, ScreenRect b)
        {
            if (a.Intersection(b) is not { } shared) return false;
            return shared.Height > Math.Min(a.Height, b.Height) * 0.5 &&
                   shared.Width > Math.Min(a.Width, b.Width) * 0.5;
        }

        var merged = new List<RecognizedLine>();
        var cut = new List<ScreenRect>();

        foreach (var (band, found) in parts.OrderBy(p => p.Band.Y))
        {
            var earlier = merged.ToList();
            foreach (var rawLine in found)
            {
                ScreenRect globalBox = rawLine.Box.OffsetBy(band.X, band.Y);
                var globalSegments = rawLine.EffectiveSegments
                    .Select(s => new RecognizedSegment(s.Start, s.Length, s.Box.OffsetBy(band.X, band.Y)))
                    .ToList();

                if ((band.Top > 0 && globalBox.MinY < band.Top + 4) ||
                    (band.Bottom < fullImageHeight && globalBox.MaxY > band.Bottom - 4))
                {
                    cut.Add(globalBox);
                    continue;
                }

                var rivals = earlier.Where(e => IsSameLineBox(e.Box, globalBox)).ToList();
                double rivalWidthSum = rivals.Sum(r => r.Box.Width);
                if (rivals.Count > 0 && globalBox.Width <= rivalWidthSum + globalBox.Height * 0.3)
                {
                    continue;
                }

                foreach (var rival in rivals)
                {
                    merged.Remove(rival);
                }

                merged.Add(new RecognizedLine(rawLine.Text, globalBox, globalSegments));
            }
        }

        var order = ReadingOrderIndices(merged.Select(l => l.Box).ToList());
        var orderedLines = order.Select(idx => merged[idx]).ToList();
        var unresolvedCuts = cut.Where(c => !orderedLines.Any(l => IsSameLineBox(l.Box, c))).ToList();
        return new ScreenText(orderedLines, unresolvedCuts);
    }

    public static string JoinBlockLines(IReadOnlyList<string> lines)
    {
        var sb = new StringBuilder();
        foreach (string piece in lines)
        {
            if (string.IsNullOrEmpty(piece))
            {
                continue;
            }

            if (sb.Length == 0)
            {
                sb.Append(piece);
                continue;
            }

            char last = sb[^1];
            char first = piece[0];
            if (last == '-' && char.IsLower(first) && sb.Length > 1 && char.IsLetter(sb[^2]))
            {
                sb.Length -= 1;
            }
            else if (!(IsCjkChar(last) || IsCjkChar(first)))
            {
                sb.Append(' ');
            }

            sb.Append(piece);
        }

        return sb.ToString();
    }

    private static bool LineBelongsAfter(RecognizedLine line, RecognizedLine previous, CapturedBitmap? bitmap)
    {
        ScreenRect a = previous.Box;
        ScreenRect b = line.Box;
        double height = Math.Max(a.Height, b.Height);

        if (IsValueCell(line.Text) && previous.Text.Any(char.IsLetter))
        {
            return false;
        }

        double ratio = Math.Max(a.Height, b.Height) / Math.Max(1.0, Math.Min(a.Height, b.Height));
        if (ratio > 1.35)
        {
            return false;
        }

        double gap = b.MinY - a.MaxY;
        if (gap < -0.45 * height || gap >= 0.65 * height)
        {
            return false;
        }

        string trimmedNext = line.Text.TrimStart();
        if (a.Width < 0.7 * b.Width && trimmedNext.Length > 0 && char.IsUpper(trimmedNext[0]))
        {
            return false;
        }

        double overlap = Math.Min(a.MaxX, b.MaxX) - Math.Max(a.MinX, b.MinX);
        bool leftAligned = Math.Abs(a.MinX - b.MinX) < height;
        if (!(overlap > 0.3 * Math.Min(a.Width, b.Width) || leftAligned))
        {
            return false;
        }

        return !VisualLayoutAnalyzer.ShouldPreventMerge(previous, line, bitmap);
    }

    private static List<List<RecognizedLine>> OrderParagraphBlocks(List<List<RecognizedLine>> blocks)
    {
        static ScreenRect BlockBox(List<RecognizedLine> lines)
        {
            ScreenRect r = lines[0].Box;
            for (int i = 1; i < lines.Count; i++) r = r.Union(lines[i].Box);
            return r;
        }

        static double BlockMedianHeight(List<RecognizedLine> lines)
        {
            var heights = lines.Select(l => l.Box.Height).OrderBy(h => h).ToList();
            return heights.Count == 0 ? 0 : heights[heights.Count / 2];
        }

        var sorted = blocks
            .OrderBy(b => BlockBox(b).MinY)
            .ThenBy(b => BlockBox(b).MinX)
            .ToList();

        var rows = new List<List<List<RecognizedLine>>>();
        foreach (var block in sorted)
        {
            if (rows.Count > 0)
            {
                var firstInRow = rows[^1][0];
                double threshold = Math.Max(1.0, Math.Min(BlockMedianHeight(firstInRow), BlockMedianHeight(block)) * 0.5);
                if (BlockBox(block).MinY - BlockBox(firstInRow).MinY < threshold)
                {
                    rows[^1].Add(block);
                    continue;
                }
            }

            rows.Add([block]);
        }

        foreach (var row in rows)
        {
            row.Sort((a, b) => BlockBox(a).MinX.CompareTo(BlockBox(b).MinX));
        }

        var result = new List<List<RecognizedLine>>(blocks.Count);
        int rIdx = 0;
        while (rIdx < rows.Count)
        {
            var fields = rows[rIdx];
            if (fields.Count > 1 &&
                rIdx + 1 < rows.Count &&
                rows[rIdx + 1].Count == fields.Count &&
                AreAlignedLabelValuePairs(fields, rows[rIdx + 1]))
            {
                for (int c = 0; c < fields.Count; c++)
                {
                    result.Add(fields[c]);
                    result.Add(rows[rIdx + 1][c]);
                }

                rIdx += 2;
            }
            else
            {
                result.AddRange(fields);
                rIdx++;
            }
        }

        return result;
    }

    private static bool AreAlignedLabelValuePairs(
        List<List<RecognizedLine>> labels,
        List<List<RecognizedLine>> values)
    {
        for (int i = 0; i < labels.Count; i++)
        {
            if (labels[i].Count != 1 || values[i].Count != 1)
            {
                return false;
            }

            if (!IsAlignedLabelValuePair(labels[i][0], values[i][0]))
            {
                return false;
            }
        }

        return true;
    }

    private static bool IsAlignedLabelValuePair(RecognizedLine label, RecognizedLine value)
    {
        double h = Math.Max(label.Box.Height, value.Box.Height);
        return value.Box.MinY > label.Box.MidY &&
            Math.Abs(label.Box.MinX - value.Box.MinX) <= h &&
            Math.Abs(value.Box.MinY - label.Box.MaxY) <= h * 1.5 &&
            label.Text.Any(char.IsLetter) && !IsValueCell(label.Text.Trim()) && IsValueCell(value.Text.Trim());
    }

    private static bool IsValueCell(string text) =>
        Encoding.UTF8.GetByteCount(text) <= 32 &&
        text.Any(char.IsNumber) &&
        ImageLanguage.IsLiteral(text);

    private static int? FindNearestLine(
        IReadOnlyList<RecognizedLine> lines,
        int anchorIndex,
        Func<int, bool> predicate,
        List<int> chain)
    {
        ScreenRect anchor = lines[anchorIndex].Box;
        int? bestIdx = null;
        double bestDist = double.PositiveInfinity;
        for (int i = 0; i < lines.Count; i++)
        {
            if (chain.Contains(i) || !predicate(i))
            {
                continue;
            }

            ScreenRect cand = lines[i].Box;
            double vDist = cand.MaxY <= anchor.MinY
                ? anchor.MinY - cand.MaxY
                : (cand.MinY >= anchor.MaxY ? cand.MinY - anchor.MaxY : 0.0);
            double hDist = Math.Abs(cand.MinX - anchor.MinX) * 0.25;
            double score = vDist + hDist;
            if (score < bestDist)
            {
                bestDist = score;
                bestIdx = i;
            }
        }

        return bestIdx;
    }

    private enum RowScript { Unknown, Cjk, Latin }

    private static RowScript DominantScript(ReadOnlySpan<char> text)
    {
        int latin = 0, cjk = 0;
        foreach (char c in text)
        {
            if (char.IsAsciiLetter(c)) latin++;
            else if (IsCjkChar(c) && char.IsLetter(c)) cjk++;
        }
        if (latin == 0 && cjk >= 4) return RowScript.Cjk;
        if (cjk == 0 && latin >= 6 && text.Contains(' ')) return RowScript.Latin;
        return RowScript.Unknown;
    }

    private static bool ContinuesLine(RecognizedLine line, RecognizedLine next)
    {
        double height = Math.Max(line.Box.Height, next.Box.Height);
        double gap = next.Box.MinY - line.Box.MaxY;
        bool overlapsHorizontally = Math.Min(line.Box.MaxX, next.Box.MaxX) > Math.Max(line.Box.MinX, next.Box.MinX);
        bool similarHeight = Math.Min(line.Box.Height, next.Box.Height) >= 0.7 * height;
        bool leftAligned = Math.Abs(line.Box.MinX - next.Box.MinX) <= 2.5 * height;
        if (gap < -0.3 * height || gap >= 0.8 * height || !overlapsHorizontally || !similarHeight || !leftAligned)
            return false;

        // WHY: Stacked commands share a left edge and line spacing with
        // paragraphs. A short label above a new title is not a wrapped line.
        var first = line.Text.AsSpan().Trim();
        var second = next.Text.AsSpan().Trim();
        if (first.IsEmpty || second.IsEmpty) return false;
        // WHY: A bilingual UI often stacks whole rows in different scripts.
        // A short or mixed row can still be part of a wrapped sentence.
        var scripts = (DominantScript(first), DominantScript(second));
        if (scripts is (RowScript.Cjk, RowScript.Latin) or (RowScript.Latin, RowScript.Cjk)) return false;
        if (first.Length <= 3 && second.Length <= 3 && IsCjkChar(first[0]) && IsCjkChar(second[0]))
            return false;
        if (!char.IsUpper(second[0])) return true;
        if (line.Box.Width < 0.7 * next.Box.Width) return false;
        return !char.IsUpper(first[0]) || first.Count(' ') > 1 ||
               line.Box.Width >= next.Box.Width && first.Contains(' ');
    }

    private static string SeparatorBetween(string previous, string next)
    {
        if (string.IsNullOrEmpty(previous) || string.IsNullOrEmpty(next))
        {
            return " ";
        }

        return IsCjkChar(previous[^1]) && IsCjkChar(next[0]) ? string.Empty : " ";
    }

    public static bool IsCjkChar(char ch) =>
        ch is (>= '\u3000' and <= '\u303F') or
            (>= '\u3040' and <= '\u30FF') or
            (>= '\u3400' and <= '\u4DBF') or
            (>= '\u4E00' and <= '\u9FFF') or
            (>= '\uAC00' and <= '\uD7AF') or
            (>= '\uF900' and <= '\uFAFF') or
            (>= '\uFF00' and <= '\uFFEF');

    private static double HorizontalGap(double x, ScreenRect box) =>
        Math.Max(0.0, Math.Max(box.MinX - x, x - box.MaxX));
}
