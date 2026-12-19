using Glossa.Capture;

namespace Glossa.App.Services;

public static class SelectionFloatPolicy
{
    public const int MaxSelectionLength = 16_384;

    public static string? NormalizeCandidateText(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw))
        {
            return null;
        }

        var trimmed = raw.Trim();
        if (trimmed.Length == 0 || trimmed.Length > MaxSelectionLength)
        {
            return null;
        }

        // WHY: Require at least one letter/CJK rune so dragging over whitespace, pure numbers, or UI separators never pops a float pill.
        var hasLetter = false;
        foreach (var rune in trimmed.EnumerateRunes())
        {
            if (System.Text.Rune.IsLetter(rune))
            {
                hasLetter = true;
                break;
            }
        }

        return hasLetter ? trimmed : null;
    }

    public static async Task<string?> ProbeUiaSelectionAsync(
        IUiaSelectionBackend uiaBackend,
        PhysicalPoint releasePoint,
        bool isChromiumHost,
        Func<TimeSpan, CancellationToken, Task>? delayAsync = null,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(uiaBackend);
        var sleep = delayAsync ?? ((span, token) => Task.Delay(span, token));

        var first = uiaBackend.QueryActiveSelection(releasePoint);
        if (first.Status == UiaSelectionStatus.SelectedTextFound)
        {
            return NormalizeCandidateText(first.Text);
        }

        if (first.Status is UiaSelectionStatus.PasswordProtected or UiaSelectionStatus.EmptySelectionInNativeControl)
        {
            return null;
        }

        // WHY: Chromium builds its accessibility tree lazily; QueryActiveSelection above triggers warmup, so one short retry resolves Chrome selections with zero Ctrl+C.
        if (isChromiumHost &&
            first.Status is UiaSelectionStatus.EmptySelectionNeedsFallback or UiaSelectionStatus.Unavailable)
        {
            await sleep(TimeSpan.FromMilliseconds(65), ct).ConfigureAwait(false);
            ct.ThrowIfCancellationRequested();
            var second = uiaBackend.QueryActiveSelection(releasePoint);
            if (second.Status == UiaSelectionStatus.SelectedTextFound)
            {
                return NormalizeCandidateText(second.Text);
            }
        }

        return null;
    }
}
