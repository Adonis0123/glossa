using Glossa.App.ViewModels;
using Glossa.Capture;
using Glossa.Core;
using Glossa.Engines;
using Xunit;

namespace Glossa.App.Tests;

public sealed class PopoverLookupTests
{
    private const string Sentence = "I read a book. Can I book a seat?";
    private const string Translation = "我读了一本书。我可以预订座位吗？";

    [Fact]
    public void AnExplicitlyMissingLinkDoesNotResurrectAGuessFromAnotherOccurrence()
    {
        var vm = new PopoverViewModel();
        vm.BeginLookup(new SourceText(Sentence, LookupOrigin.Hover, (21, 4)), EngineKind.OnDevice);
        vm.AppendStreamPiece(Translation);
        vm.CompleteLookup(new Dictionary<(int, int), (int, int)> { [(9, 4)] = (5, 1) });
        Assert.Null(vm.FocusedTargetMeaning);
        Assert.True(vm.FocusWordAt(10, vm.LookupVersion));
        Assert.Equal("书", vm.FocusedTargetMeaning);
        Assert.True(vm.FocusWordAt(21, vm.LookupVersion));
        Assert.Null(vm.DisplayedTargetRange);
    }

    [Fact]
    public void ConfirmedPhrasesExplainEitherMemberAndKeepTheSelectedWord()
    {
        const string text = "We take off now.";
        var vm = new PopoverViewModel();
        vm.BeginLookup(new SourceText(text, LookupOrigin.Hover, (8, 3)), EngineKind.OnDevice);
        vm.AppendStreamPiece("我们现在起飞。");
        vm.CompleteLookup(new Dictionary<(int, int), (int, int)>
        {
            [(3, 4)] = (4, 2), [(8, 3)] = (4, 2), [(3, 8)] = (4, 2)
        });
        Assert.Equal("off", vm.FocusedWord);
        Assert.Contains("take off", vm.WordLookupChipLabel);
        Assert.True(vm.FocusWordAt(3, vm.LookupVersion));
        Assert.Contains("take off", vm.WordLookupChipLabel);
        vm.RetranslateRequested += (_, _, _, _, _, _) => Assert.Fail("The original answer already has this meaning.");
        vm.ToggleWordLookup();
        Assert.Equal("take off", vm.SourceText);
        Assert.Equal("起飞", vm.TranslationText);
        vm.ToggleWordLookup();
        Assert.Equal(text, vm.SourceText);
        Assert.Equal("take", vm.FocusedWord);
        Assert.Contains("take off", vm.WordLookupChipLabel);
    }

    [Fact]
    public void ASeparatedParticleNeverIncludesTheObjectOrOverridesAnExplicitSelection()
    {
        const string text = "She took her coat off.";
        var vm = new PopoverViewModel();
        vm.BeginLookup(new SourceText(text, LookupOrigin.Hover, (18, 3)), EngineKind.OnDevice);
        vm.AppendStreamPiece("她脱了外套。");
        vm.CompleteLookup(new Dictionary<(int, int), (int, int)>
        {
            [(4, 4)] = (1, 1), [(18, 3)] = (1, 1), [(13, 4)] = (3, 2)
        });
        Assert.Contains("took … off", vm.WordLookupChipLabel);
        vm.ToggleWordLookup();
        Assert.Equal("took … off", vm.SourceText);
        Assert.Equal("脱", vm.TranslationText);
        vm.ToggleWordLookup();
        Assert.True(vm.FocusWordAt(5, vm.LookupVersion));
        Assert.Contains("took … off", vm.WordLookupChipLabel);
        vm.SelectSourceRange(13, 4);
        Assert.DoesNotContain("took", vm.WordLookupChipLabel);
        Assert.Equal((3, 2), vm.DisplayedTargetRange);
        vm.ToggleWordLookup();
        Assert.Equal("coat", vm.SourceText);
        Assert.Equal("外套", vm.TranslationText);
        vm.ToggleWordLookup();
        Assert.Equal("took", vm.FocusedWord);
        Assert.Contains("took … off", vm.WordLookupChipLabel);
    }

    [Fact]
    public void DraggingOnlyOneWordInAPhraseRequestsThatWordByItself()
    {
        const string text = "We run out of time.";
        var vm = new PopoverViewModel();
        vm.BeginLookup(new SourceText(text, LookupOrigin.Hover, (11, 2)), EngineKind.OnDevice);
        vm.AppendStreamPiece("我们没有时间了。");
        vm.CompleteLookup(new Dictionary<(int, int), (int, int)>
        {
            [(3, 3)] = (2, 2), [(7, 3)] = (2, 2), [(11, 2)] = (2, 2), [(3, 10)] = (2, 2)
        });
        Assert.Contains("run out of", vm.WordLookupChipLabel);
        var requests = new List<string>();
        vm.RetranslateRequested += (word, _, _, _, _, _) => requests.Add(word);
        vm.SelectSourceRange(3, 10);
        Assert.Equal((2, 2), vm.DisplayedTargetRange);
        vm.ToggleWordLookup();
        Assert.Equal("run out of", vm.SourceText);
        Assert.Equal("没有", vm.TranslationText);
        Assert.Empty(requests);
        vm.ToggleWordLookup();
        vm.SelectSourceRange(7, 3);
        Assert.Null(vm.DisplayedTargetRange);
        vm.ToggleWordLookup();
        Assert.Equal("out", vm.SourceText);
        Assert.Equal(["out"], requests);
    }

    [Fact]
    public void MissingOfflineEvidenceDoesNotStartAnotherTranslationOfTheSentence()
    {
        const string text = "They took a break.";
        var vm = new PopoverViewModel();
        vm.BeginLookup(new SourceText(text, LookupOrigin.Hover, (5, 4)), EngineKind.OnDevice);
        vm.AppendStreamPiece("他们休息了。");
        vm.CompleteLookup(new Dictionary<(int, int), (int, int)>());
        Assert.Contains("took", vm.WordLookupChipLabel);
        Assert.Contains(Glossa.Core.Generated.UIStrings.Text("general meaning", "常见义"), vm.WordLookupChipLabel);
        var requests = new List<string>();
        vm.RetranslateRequested += (word, _, _, _, _, _) =>
        {
            Assert.Null(vm.ActiveLookupContextSentence);
            requests.Add(word);
        };
        vm.ToggleWordLookup();
        Assert.Equal(["took"], requests);
    }

    [Fact]
    public void ReplayingAnAnswerMovesFocusWithoutAFlashOrStaleCopyFeedback()
    {
        var vm = new PopoverViewModel();
        var session = new TranslationCache();
        var answer = new TranslationAnswer(Translation, new Dictionary<(int, int), (int, int)>
        {
            [(9, 4)] = (5, 1), [(21, 4)] = (10, 2)
        });
        vm.BeginLookup(new SourceText(Sentence, LookupOrigin.Hover, (9, 4)), EngineKind.OnDevice);
        vm.AppendStreamPiece(answer.Text);
        vm.CompleteLookup(answer.Alignment, session);
        var previous = vm.LookupVersion;
        Assert.Equal("书", vm.FocusedTargetMeaning);
        vm.IsTranslationCopied = true;
        vm.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(vm.Phase)) Assert.NotEqual(PopoverPhase.Loading, vm.Phase);
            if (e.PropertyName == nameof(vm.TranslationText)) Assert.Equal(Translation, vm.TranslationText);
            if (e.PropertyName == nameof(vm.TargetFocusRange)) Assert.NotNull(vm.TargetFocusRange);
        };
        vm.PrepareLookup(new SourceText(Sentence, LookupOrigin.Hover, (21, 4)), EngineKind.OnDevice);
        vm.ShowCachedLookup(answer, true, session);
        Assert.False(vm.IsTranslationCopied);
        Assert.Equal("预订", vm.FocusedTargetMeaning);
        Assert.False(vm.FocusWordAt(9, previous));
    }

    [Fact]
    public void SelectingAllCopiesTheSourceWithoutCreatingAWordAndRepeatedLookupClearsIt()
    {
        var vm = new PopoverViewModel();
        var source = new SourceText(Sentence, LookupOrigin.Selection);
        vm.BeginLookup(source, EngineKind.OnDevice);
        vm.AppendStreamPiece(Translation);
        vm.CompleteLookup(null);
        var copyTranslation = vm.CopyResultLabel;
        vm.SelectSourceRange(9, 4);
        var copySelection = vm.CopyResultLabel;
        Assert.NotEqual(copyTranslation, copySelection);
        vm.SelectSourceRange(0, Sentence.Length);
        Assert.False(vm.HasWordLookupChip);
        Assert.Equal(copySelection, vm.CopyResultLabel);
        vm.BeginLookup(source, EngineKind.OnDevice);
        Assert.Equal(copyTranslation, vm.CopyResultLabel);
        Assert.Null(vm.SelectedSourcePhrase);
    }

    [Fact]
    public void FocusAndDragResolveTheExactOccurrenceAndRestoreTheWordMapWithoutRequests()
    {
        var vm = new PopoverViewModel();
        vm.RetranslateRequested += (_, _, _, _, _, _) => Assert.Fail("Aligned words must not start another request.");
        vm.BeginLookup(new SourceText(Sentence, LookupOrigin.Selection), EngineKind.OnDevice);
        vm.AppendStreamPiece(Translation);
        Assert.False(vm.FocusWordAt(10, vm.LookupVersion));
        vm.CompleteLookup(new Dictionary<(int, int), (int, int)> { [(9, 4)] = (5, 1), [(21, 4)] = (10, 2) });

        int version = vm.LookupVersion;
        Assert.True(vm.FocusWordAt(10, version));
        Assert.Equal("书", vm.FocusedTargetMeaning);
        Assert.True(vm.FocusWordAt(24, version));
        Assert.Equal("预订", vm.FocusedTargetMeaning);
        Assert.False(vm.FocusWordAt(13, version));
        vm.SelectSourceRange(8, 5);
        Assert.Equal((5, 1), vm.DisplayedTargetRange);
        vm.ToggleWordLookup();
        Assert.Equal("书", vm.TranslationText);
        vm.ToggleWordLookup();
        Assert.Equal(Translation, vm.TranslationText);
        Assert.False(vm.FocusWordAt(9, version));
        Assert.Equal("预订", vm.FocusedTargetMeaning);
        vm.ToggleWordLookup();
        Assert.Equal("预订", vm.TranslationText);
    }

    [Fact]
    public void ChangingAnAccountUnderTheSameEngineRetiresSentenceContextEvenAfterGoingBack()
    {
        var vm = new PopoverViewModel();
        var session = new TranslationCache();
        vm.BeginLookup(new SourceText(Sentence, LookupOrigin.Hover, (21, 4)), EngineKind.ApiKey);
        vm.AppendStreamPiece(Translation);
        vm.CompleteLookup(null, session);
        vm.ToggleWordLookup();
        Assert.Equal("Can I book a seat?", vm.ActiveLookupContextSentence);
        session.Retire();
        Assert.Null(vm.ActiveLookupContextSentence);
        vm.ToggleWordLookup();
        vm.ToggleWordLookup();
        Assert.Null(vm.ActiveLookupContextSentence);
    }

    [Fact]
    public async Task CachedPreviewAppearsImmediatelyAndNeverReplacesANewerResultOrWritingDraft()
    {
        var vm = new PopoverViewModel();
        var cache = new TranslationCache();
        var request = new TranslationRequest(Sentence, "en", "zh-Hans");
        using var local = new OnDeviceTranslationEngine(useStubs: true);
        vm.BeginLookup(new SourceText(Sentence, LookupOrigin.Selection), EngineKind.GoogleCloud);
        cache.Store(Translation, request, EngineKind.OnDevice);
        var immediate = App.ShowOfflinePreviewAsync(vm, local, request, "Google", cache, default);
        Assert.True(immediate.IsCompletedSuccessfully);
        Assert.True(vm.HasOfflinePreview);
        Assert.Equal(Translation, vm.TranslationText);

        vm.BeginStreaming();
        var writing = request with { IsWriting = true };
        cache.Store("not a writing result", writing, EngineKind.OnDevice);
        await App.ShowOfflinePreviewAsync(vm, local, writing, "Google", cache, default);
        Assert.False(vm.HasOfflinePreview);
        using var cancelled = new CancellationTokenSource();
        var newer = request with { Text = "Next sentence." };
        var pending = App.ShowOfflinePreviewAsync(vm, local, newer, "Google", cache, cancelled.Token);
        cancelled.Cancel();
        vm.AppendStreamPiece("新结果");
        await pending;
        Assert.False(vm.HasOfflinePreview);
        Assert.Null(cache.GetResult(newer, EngineKind.OnDevice));
        Assert.Equal("新结果", vm.TranslationText);
    }

    [Fact]
    public async Task DismissingAPendingLookupCannotReopenItOrRestoreAStaleWord()
    {
        var vm = new PopoverViewModel();
        vm.ConfigureHoverLookup(Sentence, (21, 4), Translation);
        vm.ToggleWordLookup();
        var reader = new DeferredHover();
        using var lookup = new PopoverLookup(new StubSelectionTextReader(), reader);
        var key = new Glossa.Capture.TriggerAction(TriggerActionKind.Translate, default, default);
        var old = lookup.BeginTranslation();
        var revealed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var pending = lookup.ReadAsync(key, vm, "F5", () => revealed.SetResult());
        await revealed.Task.WaitAsync(TimeSpan.FromSeconds(3));
        Assert.True(old.IsCancellationRequested);
        lookup.Cancel();
        reader.Result.SetResult(new SourceText("late text", LookupOrigin.Hover));
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => pending);
        vm.ConfigureUipiElevatedError();
        Assert.False(vm.HasWordLookupChip);
        Assert.Null(vm.ActiveLookupContextSentence);
    }

    private sealed class DeferredHover : IHoverTextReader
    {
        public TaskCompletionSource<SourceText> Result { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public Task<SourceText> ReadHoverTextAsync(PhysicalPoint cursorPhysical, CancellationToken ct = default) => Result.Task;
    }

    [Fact]
    public void FocusUsesUtf16OffsetsEvenAfterEmojiAndBeyondTheAlignmentBudget()
    {
        var vm = new PopoverViewModel();
        var text = "📚 " + string.Concat(Enumerable.Repeat("word ", TranslationAnswer.WordLimit)) + "打开文件 123";
        vm.ConfigureHoverLookup(text, null, "Open the file.");
        Assert.True(vm.FocusWordAt(text.IndexOf('件'), vm.LookupVersion));
        Assert.Equal("文件", vm.FocusedWord);
        Assert.False(vm.FocusWordAt(text.Length - 1, vm.LookupVersion));
        Assert.False(vm.FocusWordAt(1, vm.LookupVersion));
        vm.ConfigureHoverLookup("Home", (0, 4), "主页");
        Assert.False(vm.CanFocusWord);
        Assert.False(vm.HasWordLookupChip);
    }

    [Fact]
    public void MalformedAlignmentCannotSplitSurrogatesOrIndexOutsideAnAnswer()
    {
        var vm = new PopoverViewModel();
        vm.BeginLookup(new SourceText("an example", LookupOrigin.Selection), EngineKind.OnDevice);
        vm.AppendStreamPiece("📚");
        vm.CompleteLookup(new Dictionary<(int, int), (int, int)> { [(0, 2)] = (0, 1), [(3, 7)] = (int.MaxValue, 10) });
        Assert.True(vm.FocusWordAt(0, vm.LookupVersion));
        Assert.Null(vm.FocusedTargetMeaning);
        Assert.True(vm.FocusWordAt(4, vm.LookupVersion));
        Assert.Null(vm.FocusedTargetMeaning);
    }

    [Theory]
    [InlineData(EngineKind.OnDevice, EngineKind.ChatGpt)]
    [InlineData(EngineKind.ChatGpt, EngineKind.Gemini)]
    public void ChangingEngineNeverSendsThePreviousSentence(EngineKind original, EngineKind next)
    {
        var vm = new PopoverViewModel();
        vm.ConfigureHoverLookup(Sentence, (21, 4), Translation, engine: original);
        var requests = new List<(string Text, string? Context)>();
        vm.RetranslateRequested += (text, _, _, _, _, _) => requests.Add((text, vm.ActiveLookupContextSentence));

        vm.ToggleWordLookup();
        Assert.Equal(("book", "Can I book a seat?"), requests[0]);
        vm.SwitchEngine(next);
        Assert.Equal("book", requests[1].Text);
        Assert.Null(requests[1].Context);
        vm.ToggleWordLookup();
        Assert.Equal(Sentence, requests[2].Text);
        Assert.Null(requests[2].Context);
    }

    [Fact]
    public void GoingBackCancelsTheWordAndRestoresTheActualAnsweringEngine()
    {
        var vm = new PopoverViewModel();
        vm.ConfigureFallbackResult(Sentence, Translation, EngineKind.OnDevice, "Timeout", EngineKind.GoogleCloud);
        vm.SelectedSourcePhrase = "seat";
        string? context = null;
        vm.RetranslateRequested += (_, _, _, _, _, _) =>
        {
            context = vm.ActiveLookupContextSentence;
            vm.BeginStreaming();
        };
        bool cancelled = false;
        vm.DraftSuperseded += () => cancelled = true;
        vm.ToggleWordLookup();
        Assert.Null(context);
        vm.AppendStreamPiece("partial");
        vm.ToggleWordLookup();
        Assert.True(cancelled);
        Assert.Equal(Sentence, vm.SourceText);
        Assert.Equal(Translation, vm.TranslationText);
        Assert.Equal(EngineKind.GoogleCloud, vm.RequestedEngine);
        Assert.Equal(EngineKind.OnDevice, vm.ActiveEngine);
        Assert.Equal(PopoverPhase.FallbackResult, vm.Phase);
        Assert.True(vm.HasFallbackNotice);
    }

    [Fact]
    public void ReturningToAnUnfinishedSentenceRequestsItAgainWithoutSendingContext()
    {
        var vm = new PopoverViewModel();
        vm.BeginLookup(new SourceText(Sentence, LookupOrigin.Hover, (21, 4)), EngineKind.ChatGpt);
        vm.AppendStreamPiece("partial");
        var requests = new List<string>();
        vm.RetranslateRequested += (text, _, _, _, _, _) =>
        {
            Assert.Null(vm.ActiveLookupContextSentence);
            requests.Add(text);
            vm.BeginStreaming();
        };
        vm.ToggleWordLookup();
        vm.ToggleWordLookup();
        Assert.Equal(["book", Sentence], requests);
        Assert.Equal(PopoverPhase.Loading, vm.Phase);
        Assert.Empty(vm.TranslationText);
    }

    [Fact]
    public void FallbackClearsPartialRemoteTextBeforeShowingLocalAnswer()
    {
        var vm = new PopoverViewModel();
        vm.BeginLookup(new SourceText(Sentence, LookupOrigin.Selection), EngineKind.GoogleCloud);
        vm.AppendStreamPiece("partial");
        vm.ApplyFallback(EngineKind.OnDevice, "Timeout");
        vm.AppendStreamPiece(Translation);
        vm.CompleteStream();
        Assert.Equal(Translation, vm.TranslationText);
    }

    [Fact]
    public async Task BothPrivacySwitchesAreRequiredForLiveHoverReuse()
    {
        var reader = new HoverTextReader();
        using var lookup = new PopoverLookup(new StubSelectionTextReader(), reader);
        var settings = new Settings();
        var cache = reader.RegionCache;
        foreach (var (reuse, retain) in new[] { (false, true), (true, false), (false, false) })
        {
            settings.Privacy.ReuseTranslations = settings.Screenshots.KeepLastCapture = true;
            lookup.UpdatePrivacy(settings);
            await cache.GetOrRecognizeAsync(CapturedBitmap.CreateSolidColor(2, 2, 0, 0, 0), new(0, 0, 2, 2),
                (_, _) => Task.FromResult<IReadOnlyList<RecognizedLine>>([]));
            Assert.True(cache.HasActiveEntry);
            settings.Privacy.ReuseTranslations = reuse;
            settings.Screenshots.KeepLastCapture = retain;
            lookup.UpdatePrivacy(settings);
            Assert.False(cache.IsEnabled);
            Assert.False(cache.HasActiveEntry);
        }
    }
}
