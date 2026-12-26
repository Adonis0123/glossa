using Glossa.Core;
using Glossa.Engines;
using Xunit;

namespace Glossa.Engines.Tests;

public sealed class ContextualAlignmentTests
{
    private sealed class EnZhFactAttribute : FactAttribute
    {
        public EnZhFactAttribute()
        {
            if (!new BergamotPackManager().IsNeuralPackInstalled("en-zh"))
                Skip = "Requires the installed English to Chinese CPU model.";
        }
    }

    [EnZhFact]
    public async Task TheInstalledModelDistinguishesSensesWithoutChangingTheSentence()
    {
        using var engine = new OnDeviceTranslationEngine(useStubs: false);

        (string Sentence, string Word, string Expected)[] cases =
        [
            ("The plane will take off at noon.", "off", "起飞"),
            ("The patient is in stable condition.", "patient", "病人"),
            ("Please be patient with the child.", "patient", "耐心"),
            ("Please charge the battery overnight.", "charge", "充电"),
            ("We found a hot spring in the mountains.", "spring", "温泉"),
            ("The children played on the river bed.", "bed", "河床"),
            ("We ran out of time before lunch.", "out", "没"),
            ("I am running out of time.", "time", "时间"),
        ];
        foreach (var (sentence, word, expected) in cases)
        {
            var request = new TranslationRequest(sentence, "en", "zh-Hans");
            var answer = await engine.TranslateWithAlignmentAsync(request);
            var translation = "";
            await foreach (var piece in engine.TranslateAsync(request)) translation += piece;
            Assert.Equal(translation, answer.Text);
            var range = (sentence.IndexOf(word, StringComparison.Ordinal), word.Length);
            Assert.True(answer.Alignment!.TryGetValue(range, out var target), word);
            Assert.Equal(expected, answer.Text.Substring(target.Start, target.Length));
            var term = new TranslationRequest(word, "en", "zh-Hans", true) { ContextSentence = sentence };
            Assert.Equal(expected, (await engine.TranslateWithAlignmentAsync(term)).Text);
        }
    }

    [EnZhFact]
    public async Task TwoSentencesCanGiveTheSameWordDifferentMeaningsAtTheirOriginalPositions()
    {
        using var engine = new OnDeviceTranslationEngine(useStubs: false);
        const string sentence = "  The patient is in stable condition.   Please be patient with the child.  ";
        var answer = await engine.TranslateWithAlignmentAsync(new(sentence, "en", "zh-Hans"));
        Assert.Equal("病人", Meaning(answer, (sentence.IndexOf("patient", StringComparison.Ordinal), 7)));
        Assert.Equal("耐心", Meaning(answer, (sentence.LastIndexOf("patient", StringComparison.Ordinal), 7)));

        const string repeated = "She took her coat off. She took her coat off.";
        var twice = await engine.TranslateWithAlignmentAsync(new(repeated, "en", "zh-Hans"));
        int first = repeated.IndexOf("off", StringComparison.Ordinal);
        int second = repeated.LastIndexOf("off", StringComparison.Ordinal);
        Assert.Equal("脱", Meaning(twice, (first, 3)));
        Assert.Equal("脱", Meaning(twice, (second, 3)));
        Assert.True(twice.Alignment![(first, 3)].Start < twice.Alignment[(second, 3)].Start);
    }

    [EnZhFact]
    public async Task EncoderHintsPreserveTheClickedOccurrenceWhenTheTranslationReordersIt()
    {
        using var engine = new OnDeviceTranslationEngine(useStubs: false);
        const string mixed = "She lit a match after the football match.";
        var answer = await engine.TranslateWithAlignmentAsync(new(mixed, "en", "zh-Hans"));
        Assert.Equal("火柴", Meaning(answer, (mixed.IndexOf("match", StringComparison.Ordinal), 5)));
        Assert.Equal("比赛", Meaning(answer, (mixed.LastIndexOf("match", StringComparison.Ordinal), 5)));
        const string technical = "We may run out of memory.";
        var memory = await engine.TranslateWithAlignmentAsync(new(technical, "en", "zh-Hans"));
        Assert.Equal("内存", Meaning(memory, (technical.IndexOf("memory", StringComparison.Ordinal), 6)));
        Assert.DoesNotContain("内存", (await engine.TranslateWithAlignmentAsync(
            new("The memory of that summer still makes me happy.", "en", "zh-Hans"))).Text);
    }

    [EnZhFact]
    public async Task ContextHintsStayLocalToOneOccurrenceAndKeepNegativeControls()
    {
        using var engine = new OnDeviceTranslationEngine(useStubs: false);
        async Task<string> Translate(string source, string word)
        {
            var a = await engine.TranslateWithAlignmentAsync(new(source, "en", "zh-Hans"));
            return Meaning(a, (source.IndexOf(word, StringComparison.Ordinal), word.Length));
        }

        Assert.Equal("鼠标", await Translate("My mouse stopped working after the update.", "mouse"));
        Assert.Equal("老鼠", await Translate("The mouse ate the cheese.", "mouse"));
        Assert.Equal("起重机", await Translate("The crane was lifting steel beams.", "crane"));
        Assert.Equal("鹤", await Translate("The crane flew over the lake.", "crane"));
        Assert.Equal("延伸", await Translate("The road runs along the river.", "runs"));
        Assert.Equal("回家", await Translate("They went home after school.", "went"));
        Assert.Equal("投射", await Translate("The screen can project an image onto the wall.", "project"));
    }

    [EnZhFact]
    public async Task DeviceAndActionHintsCanInsertAndRemoveWordsInTheSameSentence()
    {
        using var engine = new OnDeviceTranslationEngine(useStubs: false);
        const string text = "My mouse stopped working after the update, so please roll back the last change.";
        var answer = await engine.TranslateWithAlignmentAsync(new(text, "en", "zh-Hans"));
        Assert.Equal("鼠标", Meaning(answer, (text.IndexOf("mouse", StringComparison.Ordinal), 5)));
        Assert.Equal("撤销", Meaning(answer, (text.IndexOf("roll back", StringComparison.Ordinal), 9)));
        Assert.Equal("撤销", Meaning(answer, (text.IndexOf("back", StringComparison.Ordinal), 4)));
        Assert.Equal("更改", Meaning(answer, (text.IndexOf("change", StringComparison.Ordinal), 6)));
        var carpet = await engine.TranslateWithAlignmentAsync(new("Please roll back the carpet.", "en", "zh-Hans"));
        Assert.DoesNotContain("撤销", carpet.Text);
        var account = await engine.TranslateWithAlignmentAsync(new("Please sign in to your account.", "en", "zh-Hans"));
        Assert.Equal("登录", Meaning(account, (7, 7)));
        var guest = await engine.TranslateWithAlignmentAsync(new("Please sign in the guest book.", "en", "zh-Hans"));
        Assert.DoesNotContain("登录", guest.Text);
    }

    [EnZhFact]
    public async Task FixingABugDoesNotReuseTheSurveillanceMeaning()
    {
        using var engine = new OnDeviceTranslationEngine(useStubs: false);
        const string source = "The programmer fixed the bug yesterday. The spy planted a bug under the desk.";
        var answer = await engine.TranslateWithAlignmentAsync(new(source, "en", "zh-Hans"));
        Assert.Equal("错误", Meaning(answer, (source.IndexOf("bug", StringComparison.Ordinal), 3)));
        Assert.Equal("窃听器", Meaning(answer, (source.LastIndexOf("bug", StringComparison.Ordinal), 3)));
        Assert.Equal("程序员", Meaning(answer, (4, 10)));
    }

    [Theory]
    [InlineData("The spy planted a bug but I fixed the bug.", "The spy planted a bug but I fixed the error.")]
    [InlineData("File a bug report about bug spray.", "File a defect report about bug spray.")]
    [InlineData("Correct bugs in the code, keep bug.json.", "Correct errors in the code, keep bug.json.")]
    [InlineData("Hold down the space bar. Hold down the fort.", "Press and hold the spacebar Key. Hold down the fort.")]
    [InlineData("Please press and hold down the space key.", "Please press and hold the spacebar Key.")]
    [InlineData("Press the space key to explore space.", "Press the spacebar KEY to explore space.")]
    [InlineData("Tap the space bar, then tap the drum.", "Press the spacebar KEY, then tap the drum.")]
    [InlineData("Hit the space key to hit the ball.", "Press the spacebar KEY to hit the ball.")]
    [InlineData("The developer reported another bug.", "The developer reported another defect.")]
    public void EncoderHintsAreLocalToTheQualifiedOccurrence(string source, string expected) =>
        Assert.Equal(expected, MarianOnnxTranslator.PrepareEnglishForChinese(source));

    [EnZhFact]
    public async Task BothWordsOfTheSpaceBarShareTheKeyWithoutStealingOuterSpace()
    {
        using var engine = new OnDeviceTranslationEngine(useStubs: false);
        const string source = "Press the space bar to jump. The rocket went into space.";
        var answer = await engine.TranslateWithAlignmentAsync(new(source, "en", "zh-Hans"));
        Assert.Equal("空格键", Meaning(answer, (10, 5)));
        Assert.Equal("空格键", Meaning(answer, (16, 3)));
        Assert.Equal("空格键", Meaning(answer, (10, 9)));
        Assert.Equal("太空", Meaning(answer, (source.LastIndexOf("space", StringComparison.Ordinal), 5)));

        var literals = await engine.TranslateWithAlignmentAsync(
            new("Press the space bar. Keep `fix the bug` and https://example.org/bug.", "en", "zh-Hans"));
        Assert.Equal("空格键", Meaning(literals, (10, 9)));
        Assert.Contains("`fix the bug`", literals.Text);
        Assert.Contains("https://example.org/bug", literals.Text);
    }

    [EnZhFact]
    public async Task HoldingDownAKeyKeepsBothPhrasesAndTheFollowingSentenceInPlace()
    {
        using var engine = new OnDeviceTranslationEngine(useStubs: false);
        foreach (string action in new[] { "Hold down", "Press and hold down" })
        {
            string source = $"{action} the space bar. Now roll back the last change.";
            var answer = await engine.TranslateWithAlignmentAsync(new(source, "en", "zh-Hans"));
            Assert.Equal("按住空格键。现在撤销最后的更改。", answer.Text);
            Assert.Equal("按住", Meaning(answer, (action.Length - 9, 9)));
            Assert.Equal("空格键", Meaning(answer, (source.IndexOf("space bar", StringComparison.Ordinal), 9)));
            Assert.Equal("撤销", Meaning(answer, (source.IndexOf("roll back", StringComparison.Ordinal), 9)));
            Assert.Equal("更改", Meaning(answer, (source.IndexOf("change", StringComparison.Ordinal), 6)));
        }
    }

    [EnZhFact]
    public async Task BatchedTermsWithTheSameSpellingUseTheirOwnContext()
    {
        using var engine = new OnDeviceTranslationEngine(useStubs: false);
        TranslationRequest[] requests =
        [
            new("patient", "en", "zh-Hans", true) { ContextSentence = "The patient is in stable condition." },
            new("patient", "en", "zh-Hans", true) { ContextSentence = "Please be patient with the child." },
        ];
        var results = new List<string>();
        await foreach (var answer in engine.TranslateBatchAsync(requests)) results.Add(answer.Text);
        Assert.Equal(["病人", "耐心"], results);

        var bare = new TranslationRequest("  patient  ", "en", "zh-Hans", true);
        var same = await engine.TranslateWithAlignmentAsync(bare with { ContextSentence = bare.Text });
        Assert.Equal((await engine.TranslateWithAlignmentAsync(bare)).Text, same.Text);
    }

    [Fact]
    public void AGlossaryTieMustNotPickAnArbitraryOccurrence()
    {
        Assert.Null(OnDeviceTranslationEngine.TryAlignWordInTranslation("book", "书和书"));
        Assert.Equal((2, 1), OnDeviceTranslationEngine.TryAlignWordInTranslation("book", "书和书", 0.8));
    }

    [Fact]
    public void TwoOccurrencesCannotClaimTheSameDictionaryHit()
    {
        var links = new Dictionary<(int, int), (int, int)>();
        OnDeviceTranslationEngine.PopulateWordAlignments("book a book", "一本书", links);
        Assert.Empty(links);
        links[(7, 4)] = (2, 1);
        OnDeviceTranslationEngine.PopulateWordAlignments("book a book", "一本书", links);
        Assert.Single(links);
        Assert.Equal((2, 1), links[(7, 4)]);
    }

    [Fact]
    public void OnlyTheWinningBeamCanProvideReorderedLinks()
    {
        var links = new Dictionary<(int, int), (int, int)>();
        var alignment = new MarianWordAlignment(links);
        const int rows = 3, columns = 4;
        var scores = new float[2 * 8 * rows * columns];
        for (int h = 0; h < 16; h++)
        {
            scores[(h * rows + 1) * columns + (h >= 8 ? 2 : 1)] = 1;
            scores[(h * rows + 2) * columns + (h >= 8 ? 1 : 2)] = 1;
        }
        void Resolve(string answer) => alignment.Resolve("cats wait", "cats wait",
            ["▁cats", "▁wait"], answer, [0, 1], ["等待", "猫"]);

        alignment.Capture(scores, scores, 1, rows, columns);
        Resolve("等待猫");
        Assert.Equal((2, 1), links[(0, 4)]);
        Assert.Equal((0, 2), links[(5, 4)]);
        links.Clear();
        Resolve("等待狗");
        Assert.Empty(links);
        alignment.Discard();
        Resolve("等待猫");
        Assert.Empty(links);
        alignment.Capture(scores, scores, 1, rows, columns);
        alignment.Capture([], [], 1, rows, columns);
        Resolve("等待猫");
        Assert.Empty(links);
    }

    [Theory]
    [InlineData("open", "重新打开", "打开")]
    [InlineData("train", "乘火车", "火车")]
    [InlineData("book", "请预订", "预订")]
    [InlineData("free", "提供免费", "免费")]
    public void AConfirmedGlossCanNarrowAFusedTokenButCannotMoveToAnotherOccurrence(
        string word, string fused, string expected)
    {
        var links = new Dictionary<(int, int), (int Start, int Length)>();
        var alignment = new MarianWordAlignment(links);
        var scores = new float[8 * 3 * 4];
        for (int h = 0; h < 8; h++) scores[h * 12 + 9] = 1;
        alignment.Capture(scores, scores, 0, 3, 4);
        alignment.Resolve(word + " now", word + " now", ["▁" + word, "▁now"],
            expected + fused, [0, 1], [expected, fused]);
        var hit = links[(0, word.Length)];
        Assert.Equal(fused.Length, hit.Start);
        Assert.Equal(expected.Length, hit.Length);
    }

    [Theory]
    [InlineData(0.51f, 0.49f, "市场")]
    [InlineData(0.11f, 0.09f, "市场")]
    [InlineData(float.NaN, 0.5f, "市场")]
    [InlineData(0.9f, 0.1f, "者")]
    public void WeakOrUnusableLinksStayAbsent(float first, float second, string word)
    {
        var links = new Dictionary<(int, int), (int, int)>();
        var alignment = new MarianWordAlignment(links);
        var scores = new float[8 * 2 * 4];
        for (int h = 0; h < 8; h++)
        {
            scores[h * 8 + 5] = first;
            scores[h * 8 + 6] = second;
        }
        alignment.Capture(scores, scores, 0, 2, 4);
        alignment.Resolve("market news", "market news", ["▁market", "▁news"], word, [0], [word]);
        Assert.Empty(links);
    }

    [Theory]
    [InlineData("I like books.", "我喜欢", "喜欢")]
    [InlineData("We need help.", "我们需要", "需要")]
    [InlineData("My battery failed.", "的电池", "电池")]
    [InlineData("They found food.", "他们发现", "发现")]
    public void FusedTargetsKeepTheAdjacentSubjectOutOfTheMeaning(string source, string token, string meaning)
    {
        var words = SentenceLocator.WordRanges(source);
        var links = new Dictionary<(int, int), (int Start, int Length)> { [words[1]] = (0, token.Length) };
        EnglishPhrases.Resolve(source, words, token, links, new (int, int)[words.Count]);
        var hit = links[words[1]];
        Assert.Equal(meaning, token.Substring(hit.Start, hit.Length));
    }

    [Fact]
    public void FusedModalAndSubjectUseSeparateRangesAndDoNotCrossPunctuation()
    {
        const string source = "Can I wait?";
        var words = SentenceLocator.WordRanges(source);
        var links = new Dictionary<(int, int), (int, int)> { [words[1]] = (0, 3) };
        EnglishPhrases.Resolve(source, words, "我可以等吗？", links, new (int, int)[words.Count]);
        Assert.Equal((0, 1), links[words[1]]);
        Assert.Equal((1, 2), links[words[0]]);

        const string unrelated = "Can, I wait?";
        words = SentenceLocator.WordRanges(unrelated);
        links.Clear();
        links[words[1]] = (0, 3);
        EnglishPhrases.Resolve(unrelated, words, "我可以等吗？", links, new (int, int)[words.Count]);
        Assert.DoesNotContain(words[0], links.Keys);
    }

    [Fact]
    public void ConflictingAnchorsDoNotJoinTwoDifferentActions()
    {
        const string source = "Please turn it off.";
        var words = SentenceLocator.WordRanges(source);
        var links = new Dictionary<(int, int), (int, int)>();
        var anchors = new (int, int)[words.Count];
        anchors[1] = (0, 2);
        anchors[3] = (4, 1);
        EnglishPhrases.Resolve(source, words, "关闭灯再关门。", links, anchors);
        Assert.Empty(links);
    }

    [Fact]
    public void NegationCannotStealAVerbFromAPhraseAndTimeRemainsANoun()
    {
        const string source = "Do not turn on the light.";
        var words = SentenceLocator.WordRanges(source);
        var anchors = new (int, int)[words.Count];
        anchors[2] = (1, 1);
        var links = new Dictionary<(int, int), (int, int)> { [words[1]] = (0, 1), [words[2]] = (1, 1) };
        EnglishPhrases.Resolve(source, words, "别开灯。", links, anchors);
        Assert.Equal((0, 1), links[words[1]]);
        Assert.DoesNotContain((3, 8), links.Keys);
        Assert.Equal((1, 1), links[words[3]]);

        const string time = "We ran out of time.";
        words = SentenceLocator.WordRanges(time);
        links.Clear();
        links[words[4]] = (2, 3);
        EnglishPhrases.Resolve(time, words, "我们没时间了。", links, new (int, int)[words.Count]);
        Assert.Equal((2, 1), links[(3, 10)]);
        Assert.Equal((3, 2), links[words[4]]);
    }

    [Theory]
    [InlineData("She took her coat off.", "脱下", true)]
    [InlineData("She took her coat, off.", "脱下", false)]
    [InlineData("Please turn it off.", "关掉", true)]
    [InlineData("Please turn it off.", "离开", false)]
    [InlineData("Please look up at the sky.", "仰望", false)]
    [InlineData("They took off.", "脱身", false)]
    [InlineData("They took off.", "起飞", true)]
    [InlineData("They ran out of the house.", "跑出", false)]
    [InlineData("Press space bar.", "空格键", true)]
    [InlineData("Press space key.", "空格鍵", true)]
    [InlineData("Please hold down.", "按住", true)]
    public void AParticleRequiresMatchingSourceAndTargetEvidence(string source, string translation, bool expected)
    {
        var words = SentenceLocator.WordRanges(source);
        var anchors = new (int, int)[words.Count];
        var links = new Dictionary<(int, int), (int, int)>();
        anchors[1] = (0, translation.Length);
        EnglishPhrases.Resolve(source, words, translation, links, anchors);
        Assert.Equal(expected, links.ContainsKey(words[1]));
        if (!expected) return;
        Assert.Equal(links[words[1]], links[words[^1]]);
        Assert.Equal(words.Count == 3, links.ContainsKey((words[1].Start, source.Length - 1 - words[1].Start)));
        if (words.Count > 3) Assert.False(links.ContainsKey(words[2]));
    }

    private static string Meaning(TranslationAnswer answer, (int Start, int Length) source)
    {
        Assert.NotNull(answer.Alignment);
        Assert.True(answer.Alignment.TryGetValue(source, out var target), answer.Text);
        return answer.Text.Substring(target.Start, target.Length);
    }
}
