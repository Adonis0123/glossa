using System.Text;
using Glossa.Core;
using Glossa.Core.Generated;
using Glossa.Engines;
using WordMap = System.Collections.Generic.IReadOnlyDictionary<(int Start, int Length), (int Start, int Length)>;

namespace Glossa.App.ViewModels;

public sealed partial class PopoverViewModel
{
    // WHY: A partial translation is never a restorable answer. The provider that
    // actually received the sentence can differ from the requested one.
    private sealed record SentenceSnapshot(
        string Text, (int Start, int Length)? Focus, (int Start, int Length)? TargetFocus,
        string? SourceLanguage, string TargetLanguage, EngineKind Requested, EngineKind Answered,
        string? Fallback, TranslationAnswer? Answer, TranslationCache? Session);

    private SentenceSnapshot? _sentence;
    private LookupOrigin _lookupOrigin;
    private WordMap? _wordAlignment;
    private TranslationCache? _answerSession;
    private (int Start, int Length)? _selectedSourceRange;
    private string? _context;
    internal int LookupVersion { get; private set; }

    public string? ActiveLookupContextSentence =>
        !IsEditableMode && _sentence is { Answer: not null } saved &&
        saved.Session?.IsRetired != true && saved.Answered == RequestedEngine && saved.SourceLanguage == PickedSourceLanguage &&
        saved.TargetLanguage == TargetLanguage ? _context : null;

    private bool IsFinished => Phase is PopoverPhase.Result or PopoverPhase.FallbackResult &&
                               !HasOfflinePreview && !string.IsNullOrWhiteSpace(TranslationText);

    internal bool CanFocusWord => IsFinished && IsNonActivatingLookup && !IsLookingUpFocusedWord &&
        _lookupOrigin is LookupOrigin.Hover or LookupOrigin.Selection &&
        SourceText.Length is > 0 and <= TranslationCache.MaxInputBytes &&
        Encoding.UTF8.GetByteCount(SourceText) <= TranslationCache.MaxInputBytes &&
        SentenceLocator.WordRangeAt(SourceText, 0)?.Length != SourceText.Length;

    public string SourceInteractionHint => CanFocusWord
        ? UIStrings.Text("Click a word to focus it. Drag to select and copy.", "单击切换查词，拖动选择文字后可复制。")
        : UIStrings.Text("Drag to select and copy.", "拖动选择文字后可复制。");

    public string WordFocusHint => !HasWordLookupChip && CanFocusWord
        ? UIStrings.Text("Click a word", "点击原文查词") : string.Empty;

    private void RaiseWordFocusHints()
    {
        OnPropertyChanged(nameof(SourceInteractionHint));
        OnPropertyChanged(nameof(WordFocusHint));
    }

    internal bool HasSourceSelection => _selectedSourceRange is not null || _selectedSourcePhrase is not null;

    public (int Start, int Length)? DisplayedTargetRange =>
        !HasSourceSelection ? TargetFocusRange :
        _selectedSourceRange is { } selected ? LookupTarget(selected) : null;

    internal bool CanAlignWords => IsNonActivatingLookup && !IsLookingUpFocusedWord &&
        !HasPasteTarget && (_lookupOrigin switch
        {
            LookupOrigin.Hover => FocusRange is not null && Encoding.UTF8.GetByteCount(SourceText) <= TranslationCache.MaxInputBytes,
            LookupOrigin.Selection => SourceText.Length <= 128 && Encoding.UTF8.GetByteCount(SourceText) <= 128 &&
                                      !SourceText.Contains('\r') && !SourceText.Contains('\n'),
            _ => false
        });

    internal void ShowCachedLookup(TranslationAnswer answer, bool aligned, TranslationCache session)
    {
        ResetRequestStatus();
        OfflinePreviewNote = null;
        if (TranslationText == answer.Text) ResetResultSelection();
        else ResetTranslation(answer.Text);
        CompleteLookup(aligned ? answer.Alignment : null, session);
        RaiseWordFocusHints();
    }

    internal void CompleteLookup(WordMap? alignment, TranslationCache? session = null)
    {
        // WHY: Changing accounts or endpoints retires the session even when
        // the engine name stays the same and translation reuse is disabled.
        _answerSession = session;
        _wordAlignment = alignment is { Count: <= TranslationAnswer.WordLimit } ? alignment : null;
        TargetFocusRange = ResolveFocus();
        OnPropertyChanged(nameof(WordLookupChipLabel));
        if (HasSourceSelection) OnPropertyChanged(nameof(DisplayedTargetRange));
        CompleteStream();
    }

    private static bool IsValidRange(string text, (int Start, int Length) range) =>
        range.Start >= 0 && range.Length > 0 && range.Start <= text.Length - range.Length &&
        !char.IsLowSurrogate(text[range.Start]) && !char.IsHighSurrogate(text[range.Start + range.Length - 1]);

    private (int Start, int Length)? AlignedRange((int Start, int Length) range) =>
        IsValidRange(SourceText, range) && _wordAlignment?.TryGetValue(range, out var target) == true &&
        IsValidRange(TranslationText, target) ? target : null;

    private (int Start, int Length)? ResolveFocus()
    {
        if (FocusRange is not { } range || !IsValidRange(SourceText, range)) return null;
        if (_wordAlignment is not null) return AlignedRange(range);
        // WHY: Remote engines do not supply word positions. A local match in
        // their displayed answer costs no extra request.
        return OnDeviceTranslationEngine.TryAlignWordInTranslation(
            FocusedWord!, TranslationText, (range.Start + range.Length * 0.5) / SourceText.Length);
    }

    private (int Start, int Length)? LookupTarget((int Start, int Length) range)
    {
        // WHY: Dragging just "off" is an explicit request for that word,
        // whereas pointing at it can open the meaning of "take off".
        if (HasSourceSelection && PhraseAt(range) is not null) return null;
        return AlignedRange(range);
    }

    private string? PhraseAt((int Start, int Length)? rangeAtPointer)
    {
        if (_wordAlignment is null || rangeAtPointer is not { } focus || AlignedRange(focus) is not { } meaning ||
            SentenceLocator.WordRangeAt(SourceText, focus.Start) != focus)
            return null;

        (int Start, int Length)? partner = null;
        foreach (var (range, target) in _wordAlignment)
        {
            if (target != meaning || range == focus || !IsValidRange(SourceText, range)) continue;
            if (range.Start <= focus.Start && range.Start + range.Length >= focus.Start + focus.Length)
                return SourceText.Substring(range.Start, range.Length);

            // WHY: Only the two members of a separated verb share its target.
            // The intervening object must remain independently selectable.
            if (SentenceLocator.WordRangeAt(SourceText, range.Start) == range) partner = range;
        }
        if (partner is not { } other) return null;
        var (first, last) = focus.Start < other.Start ? (focus, other) : (other, focus);
        string particle = SourceText.Substring(last.Start, last.Length);
        if (particle.ToLowerInvariant() is not ("off" or "on" or "up" or "down" or "out" or "back") ||
            first.Start + first.Length >= last.Start || last.Start - first.Start > 48) return null;
        string verb = SourceText.Substring(first.Start, first.Length);
        return verb.Equals(particle, StringComparison.OrdinalIgnoreCase) ? null : $"{verb} … {particle}";
    }

    internal bool HasWordAlignment => _wordAlignment is not null;

    internal bool FocusWordAt(int offset, int version)
    {
        if (version != LookupVersion || !CanFocusWord ||
            SentenceLocator.WordRangeAt(SourceText, offset) is not { } word ||
            !SourceText.Substring(word.Start, word.Length).EnumerateRunes().Any(Rune.IsLetter)) return false;
        SelectedSourcePhrase = null;
        FocusRange = word;
        TargetFocusRange = ResolveFocus();
        return true;
    }

    internal void SelectSourceRange(int start, int length)
    {
        if (!IsValidRange(SourceText, (start, length)))
        {
            SelectedSourcePhrase = null;
            return;
        }
        var span = SourceText.AsSpan(start, length);
        start += span.Length - span.TrimStart().Length;
        span = span.Trim();
        if (span.IsEmpty) SelectedSourcePhrase = null;
        // WHY: Selecting the entire source changes Copy, but looking up the
        // same sentence a second time would not be useful.
        else SetSourceSelection(span.SequenceEqual(SourceText.AsSpan().Trim()) ? null : span.ToString(),
            (start, span.Length));
    }

    public void ToggleWordLookup(string? stubWordMeaning = null)
    {
        if (IsEditableMode) return;
        if (_selectedSourcePhrase is null && _sentence is { } previous)
        {
            ReturnToSentence(previous);
            return;
        }

        var word = _selectedSourcePhrase ?? FocusedWord;
        if (string.IsNullOrWhiteSpace(word) || word == SourceText) return;
        var range = _selectedSourcePhrase is null ? FocusRange : _selectedSourceRange;
        bool term = TranslationRequest.IsSingleTermText(word);
        string? meaning = null;
        if (!IsLookingUpFocusedWord)
        {
            _sentence = new SentenceSnapshot(SourceText, FocusRange, TargetFocusRange, PickedSourceLanguage,
                TargetLanguage, RequestedEngine, ActiveEngine, FallbackNotice,
                IsFinished ? new TranslationAnswer(TranslationText, _wordAlignment) : null, _answerSession);
            if (term && IsFinished && ActiveEngine == EngineKind.OnDevice && RequestedEngine == ActiveEngine &&
                range is { } selected && LookupTarget(selected) is { } target &&
                SourceText.AsSpan(selected.Start, selected.Length).SequenceEqual(word))
            {
                meaning = TranslationText.Substring(target.Start, target.Length);
                if (!HasSourceSelection) word = PhraseAt(selected) ?? word;
            }
        }

        _context = term && _sentence is { Answer: not null } saved && !IsLookingUpFocusedWord &&
            !(saved.Answered == EngineKind.OnDevice && saved.Answer.Alignment is not null)
            ? ContextAt(saved.Text, word, range) : null;
        IsLookingUpFocusedWord = true;
        FocusRange = null;
        TargetFocusRange = null;
        SourceText = word;
        ActiveEngine = RequestedEngine;
        if ((stubWordMeaning ?? meaning) is { } local)
        {
            DraftSuperseded?.Invoke();
            BeginStreaming();
            ResetTranslation(local);
            CompleteStream();
            return;
        }

        RetranslateRequested?.Invoke(word, PickedSourceLanguage, TargetLanguage, RequestedEngine, term, false);
    }

    private void ReturnToSentence(SentenceSnapshot saved)
    {
        DraftSuperseded?.Invoke();
        IsLookingUpFocusedWord = false;
        SourceText = saved.Text;
        FocusRange = saved.Focus;
        BeginStreaming();
        if (saved.Answer is not { } answer || saved.Requested != RequestedEngine ||
            saved.SourceLanguage != PickedSourceLanguage || saved.TargetLanguage != TargetLanguage)
        {
            RetranslateRequested?.Invoke(saved.Text, PickedSourceLanguage, TargetLanguage, RequestedEngine,
                TranslationRequest.IsSingleTermText(saved.Text), false);
            return;
        }

        SyncDisplayedEngine(saved.Answered);
        FallbackNotice = saved.Fallback;
        ResetTranslation(answer.Text);
        _answerSession = saved.Session;
        _wordAlignment = answer.Alignment;
        TargetFocusRange = saved.TargetFocus;
        OnPropertyChanged(nameof(WordLookupChipLabel));
        CompleteStream();
    }

    private static string? ContextAt(string text, string word, (int Start, int Length)? range)
    {
        int index = range?.Start ?? text.IndexOf(word, StringComparison.Ordinal);
        if (index < 0 || index > text.Length - word.Length || !text.AsSpan(index, word.Length).SequenceEqual(word))
            return null;
        if (range is null && text.LastIndexOf(word, StringComparison.Ordinal) != index) return null;
        var sentence = SentenceLocator.Locate(text, index)?.Text;
        return sentence is { Length: <= 400 } && sentence != word && sentence.Contains(word, StringComparison.Ordinal)
            ? sentence : null;
    }
}
