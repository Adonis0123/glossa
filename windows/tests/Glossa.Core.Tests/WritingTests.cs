using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using Glossa.Core;
using Xunit;

namespace Glossa.Core.Tests;

public sealed class WritingTests
{
    private static readonly string Rule = new('─', 60);

    [Theory]
    [InlineData("/code-review 帮我看下 `git push --force`", new[] { "/code-review", "`git push --force`" })]
    [InlineData("用 $impeccable 对比 [Image #1] 和 @src/用户列表.tsx", new[] { "$impeccable", "[Image #1]", "@src/用户列表.tsx" })]
    [InlineData("看 https://example.com/文档/安装，改 src/页面/用户.tsx", new[] { "https://example.com/文档/安装", "src/页面/用户.tsx" })]
    [InlineData("请改 /foo-bar/测试.swift，再跑 /fix", new[] { "/foo-bar/测试.swift", "/fix" })]
    [InlineData("这个接口每天/每周各调用一次，费用是 $20", new string[0])]
    [InlineData(@"改 D:\work\glossa\App.cs 和 .\scripts\run-dev.ps1", new[] { @"D:\work\glossa\App.cs", @".\scripts\run-dev.ps1" })]
    [InlineData(@"同步 \\fileserver\share\glossa 的 windows\src\App.cs", new[] { @"\\fileserver\share\glossa", @"windows\src\App.cs" })]
    public void WritingText_KeepsCodeSkillsPathsAndAttachmentsButTranslatesProse(string text, string[] expectedLiterals)
    {
        var writing = new WritingText(text);
        Assert.Equal(expectedLiterals, writing.Literals);

        var restorer = new WritingText.Restorer(writing.Literals);
        var pieces = new List<string>();
        foreach (char ch in writing.Masked)
        {
            pieces.Add(restorer.Add(ch.ToString()));
        }

        pieces.Add(restorer.Finish());
        Assert.DoesNotContain("⟦", string.Join("|", pieces), StringComparison.Ordinal);
        Assert.Equal(text, string.Concat(pieces));
    }

    [Fact]
    public void WritingText_RejectsTranslationsThatLostOrRepeatedCode()
    {
        const string source = "先用 /simplify 清理，再看 `a`";
        Assert.True(WritingText.IsComplete("Use /simplify first, then see `a`", source));
        Assert.True(WritingText.IsComplete("Use /fix.", "先跑 /fix"));
        Assert.True(WritingText.IsComplete("Update src/App.cs.", "改 src/App.cs"));
        Assert.True(WritingText.IsComplete("Ask @Ada.", "问 @Ada"));

        string[] badCases =
        [
            "Use /Simplify first, then see `a`",
            "/simplify /simplify `a`",
            "/simplify then ⟦1⟧",
            " \n",
        ];
        foreach (var bad in badCases)
        {
            Assert.False(WritingText.IsComplete(bad, source), bad);
        }

        Assert.False(WritingText.IsComplete("Run /fix-all", "跑 /fix"));
        Assert.False(WritingText.IsComplete("See src/App.cs.bak", "看 src/App.cs"));
        Assert.False(WritingText.IsComplete("Ask @Ada2", "问 @Ada"));

        var writing = new WritingText("/fix 然后 /fix");
        var restorer = new WritingText.Restorer(writing.Literals);
        var restored = restorer.Add("⟦0⟧ then ⟦0⟧") + restorer.Finish();
        Assert.False(WritingText.IsComplete(restored, "/fix 然后 /fix"));
    }

    [Fact]
    public async Task WritingEngine_TranslatesLineByLineAndKeepsBlankLines()
    {
        var inner = new BracketWritingTestEngine();
        var request = new TranslationRequest("\n先跑 `测试`\n\nnpm test\n再提交", null, TargetLanguageRule.English, false);
        var sb = new StringBuilder();

        await foreach (var ev in new Translator(new WritingEngine(inner)).TranslateAsync(request))
        {
            if (ev is TranslationEvent.Piece piece)
            {
                sb.Append(piece.Text);
            }
        }

        Assert.Equal("\n<先跑 `测试`>\n\nnpm test\n<再提交>", sb.ToString());
    }

    [Fact]
    public void WritingDraft_ReadsOnlyMessageBoxOfAgentAndNormalizesCrLf()
    {
        var claude = $"❯ 以前发过的\r\n\r\n{Rule}\r\n❯ 看看这张图 [Image #1] 哪里不对\r\n{Rule}\r\n  [cc] ➜ glossa ✗\r\n  ⏵⏵ bypass";
        var parsedClaude = WritingDraft.TryParseTerminalScreen(claude);
        Assert.NotNull(parsedClaude);
        Assert.Equal(
            [WritingDraftPiece.Text("看看这张图 "), WritingDraftPiece.Marker("[Image #1]"), WritingDraftPiece.Text(" 哪里不对")],
            parsedClaude!.Pieces);

        var codex = "› 以前发过的\r\n\r\n› 第一行说明\r\n\r\n  › 第二行 fetchUser\r\n\r\n  GPT-6.3 Astra · ~/glossa\r\n  f2 to view\r\n\r\n";
        Assert.Equal("第一行说明\n\n› 第二行 fetchUser", WritingDraft.TryParseTerminalScreen(codex)?.Text);

        string[] nonBoxes =
        [
            "➜ glossa ✗ 先跑测试",
            "要继续吗？\n❯ 1. 现在开始\n  2. 稍后",
            "要继续吗？\n\n› 1. 现在开始\n  2. 稍后\n\n  按回车确认",
            "› 旧消息\n\n$ ls",
            $"{Rule}\n❯ 先跑测试\n{Rule}\n  status\n➜ glossa ✗",
            "› 后半句 ↑\n  还有\n\n  GPT-6.3 Astra · ~/glossa",
            "",
        ];
        foreach (var screen in nonBoxes)
        {
            Assert.Null(WritingDraft.TryParseTerminalScreen(screen));
        }
    }

    [Fact]
    public void WritingDraft_JoinsWrappedRowsAndHandlesHistoryAndBlankRows()
    {
        const string row = "请改 fetchUser 的超时，先跑测试再告诉我哪些失败了最后把";
        var screen = $"{Rule}\n❯ {row}\n  retryCount 从 3 改成 5\n  另起一行\n{Rule}\n  status";
        Assert.Equal($"{row} retryCount 从 3 改成 5\n另起一行", WritingDraft.TryParseTerminalScreen(screen)?.Text);

        const string url = "https://github.com/Adonis0123/sideby/blob/main/docs/overview.md";
        var head = url[..53];
        var tail = url[53..];
        var urlScreen = $"{Rule}\n❯ 看 {head}\n  {tail} 里的说明\n{Rule}\n  status";
        Assert.Equal($"看 {url} 里的说明", WritingDraft.TryParseTerminalScreen(urlScreen)?.Text);

        Assert.Equal(["1\n2\n", "3\n4"], WritingDraft.FromMarkedText("1\n2\n3\n4").PasteParts);

        var acrossSurrogate = new string('a', 779) + "😀tail";
        var parts = WritingDraft.FromMarkedText(acrossSurrogate).PasteParts;
        Assert.Equal(2, parts.Count);
        Assert.False(char.IsHighSurrogate(parts[0][^1]));
        Assert.False(char.IsLowSurrogate(parts[1][0]));
        Assert.Equal(acrossSurrogate, string.Concat(parts));

        var codex = WritingDraft.TryParseTerminalScreen("› 1. 看日志 [Pasted Content 1520 chars] 修复\n\n  GPT-6.3 Astra · ~/glossa");
        Assert.NotNull(codex);
        Assert.Equal(
            [WritingDraftPiece.Text("1. 看日志 "), WritingDraftPiece.Marker("[Pasted Content 1520 chars]"), WritingDraftPiece.Text(" 修复")],
            codex!.Pieces);

        Assert.Equal("可以的", WritingDraft.TryParseTerminalScreen($"─── History 8/9 ───\n❯ 可以的\n{Rule}\n  status")?.Text);

        var blankRows = WritingDraft.TryParseTerminalScreen($"{Rule}\n❯ 可以的\n\n\n\n\n{Rule}\n  status");
        Assert.NotNull(blankRows);
        Assert.Equal("可以的", blankRows!.Text);
        Assert.True(blankRows.RowPresses >= 10);
    }

    [Fact]
    public void WritingDraft_TranslatesAroundMarkersWithoutMovingThem()
    {
        var draft = WritingDraft.FromMarkedText("看看这张图 [Image #1] ok [Image #2] 哪里不对");
        Assert.Equal(["看看这张图 ", " 哪里不对"], draft.Chinese);
        Assert.Equal(
            ["Look at this ", " what is wrong"],
            draft.ExtractChineseFromMarkedTranslation("Look at this [Image #1] ok [Image #2] what is wrong"));

        string[] moved =
        [
            "[Image #1] Look at this ok [Image #2] what is wrong",
            "Look [Image #2] ok [Image #1] wrong",
            "Look at this [Image #1] ok",
        ];
        foreach (var bad in moved)
        {
            Assert.Null(draft.ExtractChineseFromMarkedTranslation(bad));
        }

        Assert.Equal(
            "Look at this [Image #1] ok [Image #2] What is wrong",
            draft.ReplacingChinese(["Look at this", "What is wrong\n"]).Text);
    }

    [Theory]
    [InlineData("Run the tests /go", WritingDraftOutcome.Landed)]
    [InlineData("先跑测试 /go", WritingDraftOutcome.Untouched)]
    [InlineData("再检查一下发送记录", WritingDraftOutcome.Missing)]
    [InlineData("", WritingDraftOutcome.Missing)]
    [InlineData("Run the tests /go谢谢", WritingDraftOutcome.Landed)]
    [InlineData("Run the tests /go/", WritingDraftOutcome.Landed)]
    [InlineData("Run the", WritingDraftOutcome.Partial)]
    [InlineData("先跑测Run the tests /go", WritingDraftOutcome.Mixed)]
    [InlineData("Run the 好 tests /go", WritingDraftOutcome.Mixed)]
    [InlineData("先跑测试", WritingDraftOutcome.Mixed)]
    [InlineData("[Pasted text #1 +9 lines]", WritingDraftOutcome.Landed)]
    public void WritingDraft_JudgeOutcome_MatchesAllReplacementStates(string box, WritingDraftOutcome expected)
    {
        var original = WritingDraft.FromMarkedText("先跑测试 /go");
        var target = WritingDraft.FromMarkedText("Run the tests /go");
        Assert.Equal(expected, WritingDraft.FromMarkedText(box).JudgeOutcome(original, target));
    }

    [Fact]
    public void Settings_MigratesReplaceKeyAndPreservesExplicitNullAndWritingEngine()
    {
        var legacyJson = """
        {
          "triggers": {
            "primary": { "key": "F5" },
            "input": { "key": "F5", "shift": true },
            "image": { "key": "F6" }
          }
        }
        """;
        var migrated = Settings.FromJson(legacyJson);
        Assert.Equal(LogicalKeyChord.F8, migrated.Triggers.Replace);

        var collidingJson = """
        {
          "triggers": {
            "primary": { "key": "F5" },
            "image": { "key": "F8" }
          }
        }
        """;
        var colliding = Settings.FromJson(collidingJson);
        Assert.Null(colliding.Triggers.Replace);

        var clearedJson = """
        {
          "triggers": {
            "primary": { "key": "F5" },
            "replace": null
          },
          "engines": {
            "preferred": "on-device",
            "writing": "chatgpt"
          }
        }
        """;
        var cleared = Settings.FromJson(clearedJson);
        Assert.Null(cleared.Triggers.Replace);
        Assert.Equal(EngineKind.ChatGpt, cleared.Engines.Writing);
        Assert.Equal(EngineKind.ChatGpt, cleared.Engines.EffectiveWritingEngine);
    }

    [Fact]
    public void TranslationCache_SeparatesWritingAndLookupEntries()
    {
        var cache = new TranslationCache();
        var lookupReq = new TranslationRequest("你好", "zh-Hans", "en", false) { IsWriting = false };
        var writingReq = new TranslationRequest("你好", "zh-Hans", "en", false) { IsWriting = true };

        cache.Store(new TranslationAnswer("Hello"), lookupReq, EngineKind.ChatGpt);
        Assert.Equal("Hello", cache.GetAnswer(lookupReq, EngineKind.ChatGpt, aligned: false)?.Text);
        Assert.Null(cache.GetAnswer(writingReq, EngineKind.ChatGpt, aligned: false));

        cache.Store(new TranslationAnswer("Hi there"), writingReq, EngineKind.ChatGpt);
        Assert.Equal("Hi there", cache.GetAnswer(writingReq, EngineKind.ChatGpt, aligned: false)?.Text);
        Assert.Equal("Hello", cache.GetAnswer(lookupReq, EngineKind.ChatGpt, aligned: false)?.Text);
    }

    private sealed class BracketWritingTestEngine : ITranslationEngine
    {
        public EngineKind Kind => EngineKind.OnDevice;
        public string DisplayName => "Test";
        public bool IsConfigured => true;

        public async IAsyncEnumerable<string> TranslateAsync(
            TranslationRequest request,
            [EnumeratorCancellation] CancellationToken ct = default)
        {
            await Task.Yield();
            yield return request.IsWriting ? $"<{request.Text}>" : string.Empty;
        }
    }
}
