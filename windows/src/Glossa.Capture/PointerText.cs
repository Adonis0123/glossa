using Glossa.Core;

namespace Glossa.Capture;

internal static class PointerText
{
    // WHY: UIA returns an insertion point, often just beyond the last letter.
    // Do not bridge a tab, line break or a gap separating adjacent controls.
    internal static SourceText? Locate(string text, int offset)
    {
        if (text.Length == 0 || offset < 0 || offset > text.Length) return null;
        int index = Math.Min(offset, text.Length - 1);
        if (SentenceLocator.Locate(text, index) is { } direct) return direct;
        if (index != offset) return null;
        if (text[index] == ' ')
        {
            if (index == 0 || index + 1 >= text.Length ||
                char.IsWhiteSpace(text[index - 1]) || char.IsWhiteSpace(text[index + 1])) return null;
        }
        else if (!char.IsPunctuation(text[index])) return null;

        return SentenceLocator.Locate(text, index - 1) ?? SentenceLocator.Locate(text, index + 1);
    }

    internal static int? OnlyWordOffset(string label)
    {
        int start = 0;
        while (start < label.Length && char.IsPunctuation(label[start])) start++;
        if (start == label.Length || SentenceLocator.Locate(label, start)?.FocusWord is not { } word) return null;
        int end = start + word.Length;
        while (end < label.Length && char.IsPunctuation(label[end])) end++;
        return end == label.Length ? start : null;
    }
}
