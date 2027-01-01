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
    [InlineData("帮我用/cua-driver更新，并改一下src/App.cs看看", new[] { "/cua-driver", "src/App.cs" })]
    [InlineData("改一下src/App.cs", new[] { "src/App.cs" })]
    [InlineData("帮我用/cua-driver更新，并改一下./src/App.cs看看", new[] { "/cua-driver", "./src/App.cs" })]
    [InlineData("用$impeccable优化界面，打开D:\\work\\glossa\\App.cs", new[] { "$impeccable", @"D:\work\glossa\App.cs" })]
    [InlineData(@"看 文档/报告.md 和 文档\报告.md 的内容", new[] { "文档/报告.md", @"文档\报告.md" })]
    [InlineData(@"看 项目-v2/报告.md 和 项目-v2\报告.md 的内容", new[] { "项目-v2/报告.md", @"项目-v2\报告.md" })]
    [InlineData(@"看 项目A/报告.md 和 项目A\报告.md 的内容", new[] { "项目A/报告.md", @"项目A\报告.md" })]
    [InlineData(@"看（项目A/报告.md）和（项目A\报告.md）", new[] { "项目A/报告.md", @"项目A\报告.md" })]
    [InlineData(@"看（项目-v2/报告.md）和（项目-v2\报告.md）", new[] { "项目-v2/报告.md", @"项目-v2\报告.md" })]
    [InlineData("升级到 v0.2 后 foo/bar 每天/每周正常，花费 $20", new string[0])]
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
        Assert.True(WritingText.IsComplete("Check 文档/报告.md and 文档\\报告.md", @"看 文档/报告.md 和 文档\报告.md"));
        Assert.False(WritingText.IsComplete("Check 文件/报告.md", "看 文档/报告.md"));
        Assert.False(WritingText.IsComplete("Check the report", @"看 文档\报告.md"));
        Assert.True(WritingText.IsComplete("Check 项目-v2/报告.md and 项目-v2\\报告.md", @"看 项目-v2/报告.md 和 项目-v2\报告.md"));
        Assert.False(WritingText.IsComplete("Check 归档-v2/报告.md", "看 项目-v2/报告.md"));
        Assert.False(WritingText.IsComplete(@"Check 归档-v2\报告.md", @"看 项目-v2\报告.md"));
        Assert.False(WritingText.IsComplete("Check (归档-v2/报告.md)", "看（项目-v2/报告.md）"));
        Assert.False(WritingText.IsComplete("Check (A/报告.md)", "看（项目A/报告.md）"));
        Assert.False(WritingText.IsComplete(@"Check (A\报告.md)", @"看（项目A\报告.md）"));
        var sentenceInitial = new WritingText("改一下src/App.cs");
        Assert.Equal("改一下⟦0⟧", sentenceInitial.Masked);
        Assert.True(WritingText.HasChinese(sentenceInitial.Masked));
        var rootedAdj = new WritingText("改一下./src/App.cs");
        Assert.Equal("改一下⟦0⟧", rootedAdj.Masked);
        Assert.True(WritingText.HasChinese(rootedAdj.Masked));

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
        Assert.Equal(TriggerKeys.Default, migrated.Triggers);
        migrated.Triggers.Primary = LogicalKeyChord.F5;
        Assert.Equal(LogicalKeyChord.F5, Settings.FromJson(migrated.ToJson()).Triggers.Primary);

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

    [Fact]
    public void WritingDraft_ParsesFullScreenCodexGuardsStatusImageAndDistinguishesMarkerModes()
    {
        var claude = WritingDraft.TryParseTerminalScreen($"{Rule}\n❯ 看 [Image #1] 问题\n{Rule}\n  status");
        Assert.NotNull(claude);
        Assert.True(claude!.KeepsMarkersByName);

        var codex = WritingDraft.TryParseTerminalScreen("› 看 [Image #1] · 问题\n\n  GPT-6.3 Astra · ~/glossa");
        Assert.NotNull(codex);
        Assert.False(codex!.KeepsMarkersByName);

        var codexImageParagraph = "› 前半句\n\n  看看这张图 · [Image #1]\n\n  GPT-6.3 Astra · ~/glossa";
        var parsedImagePara = WritingDraft.TryParseTerminalScreen(codexImageParagraph);
        Assert.NotNull(parsedImagePara);
        Assert.Contains("[Image #1]", parsedImagePara!.Text, StringComparison.Ordinal);

        var fullScreenRows = Enumerable.Range(1, 9).Select(i => i == 1 ? $"› 第 {i} 行内容" : $"  第 {i} 行内容").ToList();
        var fullScreenCodex = "\n" + string.Join("\n", fullScreenRows);
        var parsedFull = WritingDraft.TryParseTerminalScreen(fullScreenCodex);
        Assert.NotNull(parsedFull);
        Assert.True(parsedFull!.Rows >= 18);
        Assert.False(parsedFull.KeepsMarkersByName);

        var fullScreenWithImage = "\n" + string.Join("\n", fullScreenRows.Select((l, i) => i == 4 ? "  看看 [Image #1]" : l));
        Assert.Null(WritingDraft.TryParseTerminalScreen(fullScreenWithImage));
    }

    [Fact]
    public async Task MarkerRewrite_ReplacesClaudeAndCodexDraftsWithoutDeletingImagesOrSkills()
    {
        var claudeOld = WritingDraft.TryParseTerminalScreen($"{Rule}\n❯ 用 /fix 修 [Image #1] 的问题\n{Rule}\n  status")!;
        var claudeNew = claudeOld.ReplacingChinese(["Use /fix to fix ", " issue"]);
        var claudeTerminal = new SimulatedDraftTerminal(claudeOld.Text, isClaude: true);
        Assert.True(await MarkerRewrite.RunAsync(claudeOld, claudeNew, claudeTerminal));
        Assert.Equal("Use /fix to fix [Image #1] issue", claudeTerminal.BufferText);

        var codexOld = WritingDraft.TryParseTerminalScreen("› 看看这张图 [Image #1] 哪里不对\n\n  GPT-6.3 Astra · ~/glossa")!;
        var codexNew = codexOld.ReplacingChinese(["Look at this", "what is wrong"]);
        var codexTerminal = new SimulatedDraftTerminal(codexOld.Text, isClaude: false);
        Assert.True(await MarkerRewrite.RunAsync(codexOld, codexNew, codexTerminal));
        Assert.Equal("Look at this [Image #1] what is wrong", codexTerminal.BufferText);
        Assert.True(codexTerminal.MarkerNeverDeleted);

        var interrupted = new SimulatedDraftTerminal(codexOld.Text, isClaude: false) { FailAfterPresses = 2 };
        Assert.False(await MarkerRewrite.RunAsync(codexOld, codexNew, interrupted));
        Assert.True(interrupted.MarkerNeverDeleted);

        var droppedChunkTerminal = new DroppedFirstChunkOverflowTerminal(claudeOld);
        Assert.False(await MarkerRewrite.RunAsync(claudeOld, claudeNew, droppedChunkTerminal));
        Assert.Equal(0, droppedChunkTerminal.ClearAfterCount);
        Assert.Contains("[Image #1]", droppedChunkTerminal.BufferText, StringComparison.Ordinal);

        var corruptedMarkerTerminal = new SimulatedDraftTerminal(claudeOld.Text, isClaude: true, corruptPastedMarkerSpace: true);
        Assert.False(await MarkerRewrite.RunAsync(claudeOld, claudeNew, corruptedMarkerTerminal));
        Assert.Equal(0, corruptedMarkerTerminal.ClearAfterCount);
        Assert.Equal(claudeOld.Text, corruptedMarkerTerminal.BufferText);

        var scrollOld = WritingDraft.FromMarkedText("甲\n乙\n看图[Image #1]", keepsMarkersByName: true);
        var scrollNew = scrollOld.ReplacingChinese(["A\nB\nSee image"]);
        var atomicScrollTerminal = new SimulatedDraftTerminal(scrollOld.Text, isClaude: true, visibleHeight: 3, atomicMarkers: true);
        Assert.True(await MarkerRewrite.RunAsync(scrollOld, scrollNew, atomicScrollTerminal));
        Assert.True(atomicScrollTerminal.MarkerAlwaysPresent);
        Assert.Equal("A\nB\nSee image[Image #1]", atomicScrollTerminal.BufferText);

        var charStepScrollTerminal = new SimulatedDraftTerminal(scrollOld.Text, isClaude: true, visibleHeight: 3, atomicMarkers: false);
        Assert.True(await MarkerRewrite.RunAsync(scrollOld, scrollNew, charStepScrollTerminal));
        Assert.True(charStepScrollTerminal.MarkerAlwaysPresent);
        Assert.Equal("A\nB\nSee image[Image #1]", charStepScrollTerminal.BufferText);

        var trailingBlankOld = WritingDraft.FromRows(["甲", "乙", "看图[Image #1]", ""], width: 60, isClaude: true);
        var trailingBlankNew = trailingBlankOld.ReplacingChinese(["A\nB\nSee image"]);
        var trailingBlankTerminal = new SimulatedDraftTerminal(scrollOld.Text + "\n", isClaude: true, visibleHeight: 3, atomicMarkers: false);
        Assert.True(await MarkerRewrite.RunAsync(trailingBlankOld, trailingBlankNew, trailingBlankTerminal));
        Assert.True(trailingBlankTerminal.MarkerAlwaysPresent);
        Assert.Equal("A\nB\nSee image[Image #1]", trailingBlankTerminal.BufferText);

        var shortFirstScreenOld = WritingDraft.FromMarkedText("甲\n乙\n丙\n看图[Image #1]", keepsMarkersByName: true);
        var shortFirstScreenNew = shortFirstScreenOld.ReplacingChinese(["A\nB\nC\nSee image"]);
        var shortAtomic = new SimulatedDraftTerminal(shortFirstScreenOld.Text, isClaude: true, visibleHeight: 3, atomicMarkers: true);
        Assert.True(await MarkerRewrite.RunAsync(shortFirstScreenOld, shortFirstScreenNew, shortAtomic));
        Assert.True(shortAtomic.MarkerAlwaysPresent);
        Assert.Equal("A\nB\nC\nSee image[Image #1]", shortAtomic.BufferText);

        var shortCharStep = new SimulatedDraftTerminal(shortFirstScreenOld.Text, isClaude: true, visibleHeight: 3, atomicMarkers: false);
        Assert.True(await MarkerRewrite.RunAsync(shortFirstScreenOld, shortFirstScreenNew, shortCharStep));
        Assert.True(shortCharStep.MarkerAlwaysPresent);
        Assert.Equal("A\nB\nC\nSee image[Image #1]", shortCharStep.BufferText);

        var brokenProbeScrollTerminal = new SimulatedDraftTerminal(scrollOld.Text, isClaude: true, visibleHeight: 3, atomicMarkers: true)
        {
            DropSingleCharProbePaste = true,
        };
        Assert.False(await MarkerRewrite.RunAsync(scrollOld, scrollNew, brokenProbeScrollTerminal));
        Assert.Equal(0, brokenProbeScrollTerminal.ClearAfterCount);
        Assert.True(brokenProbeScrollTerminal.MarkerAlwaysPresent);
        Assert.Equal(scrollOld.Text, brokenProbeScrollTerminal.BufferText);

        var midOld = WritingDraft.FromMarkedText("请检查\n版本\n42\n\n再发布[Image #1]", keepsMarkersByName: true);
        var midNew = WritingDraft.FromMarkedText("Please check\nversion\n42\n\nbefore release[Image #1]", keepsMarkersByName: true);
        var dropMiddleTerminal = new SimulatedDraftTerminal(midOld.Text, isClaude: true, visibleHeight: 5, atomicMarkers: true)
        {
            DropPastePartIndex = 1,
        };
        Assert.False(await MarkerRewrite.RunAsync(midOld, midNew, dropMiddleTerminal));
        Assert.Equal(0, dropMiddleTerminal.ClearAfterCount);
        Assert.True(dropMiddleTerminal.MarkerAlwaysPresent);
        Assert.Equal(midOld.Text, dropMiddleTerminal.BufferText);
    }

    [Fact]
    public async Task PagedDraft_ReadsScrolledClaudeAndCodexDraftsAndPreservesCodexHistoryBoundary()
    {
        var claudeLines = Enumerable.Range(1, 14).Select(i => $"第 {i} 行内容").ToList();
        var claudePager = new SimulatedPagedTerminal(claudeLines, visibleHeight: 5, isClaude: true);
        var claudeDraft = await PagedDraft.ReadAsync(claudePager.RenderScreen(), claudePager);
        Assert.NotNull(claudeDraft);
        Assert.Equal(string.Join("\n", claudeLines), claudeDraft!.Text);

        var codexLines = Enumerable.Range(1, 12).Select(i => $"说明 {i:D2}").ToList();
        var codexPager = new SimulatedPagedTerminal(codexLines, visibleHeight: 5, isClaude: false, earlierHistory: ["更早的历史草稿 1", "更早的历史草稿 2"]);
        var codexDraft = await PagedDraft.ReadAsync(codexPager.RenderScreen(), codexPager);
        Assert.NotNull(codexDraft);
        Assert.Equal(string.Join("\n", codexLines), codexDraft!.Text);
        Assert.False(codexPager.SwitchedToHistory);

        var slowSixLines = Enumerable.Range(1, 6).Select(i => $"慢绘 {i:D2}").ToList();
        var slowPager = new SimulatedPagedTerminal(slowSixLines, visibleHeight: 5, isClaude: false, earlierHistory: ["旧历史"], staleFramesAfterFirstUp: 10);
        var slowDraft = await PagedDraft.ReadAsync(slowPager.RenderScreen(), slowPager);
        Assert.NotNull(slowDraft);
        Assert.Equal(string.Join("\n", slowSixLines), slowDraft!.Text);
        Assert.False(slowPager.SwitchedToHistory);

        List<string> blankEdgeLines = ["", "一", "二", "三", "四", ""];
        var blankEdgePager = new SimulatedPagedTerminal(blankEdgeLines, visibleHeight: 5, isClaude: false, earlierHistory: ["更早历史"]);
        var blankEdgeDraft = await PagedDraft.ReadAsync(blankEdgePager.RenderScreen(), blankEdgePager);
        Assert.NotNull(blankEdgeDraft);
        Assert.Equal("\n一\n二\n三\n四", blankEdgeDraft!.Text);
        Assert.Equal(6, blankEdgeDraft.Rows);
        Assert.False(blankEdgePager.SwitchedToHistory);

        var ultraStaleBlankPager = new SimulatedPagedTerminal(blankEdgeLines, visibleHeight: 5, isClaude: false, earlierHistory: ["更早历史"], staleFramesAfterFirstUp: 31);
        Assert.Null(await PagedDraft.ReadAsync(ultraStaleBlankPager.RenderScreen(), ultraStaleBlankPager));
        Assert.False(ultraStaleBlankPager.SwitchedToHistory);

        var repeatingLines = Enumerable.Repeat("重复的一行", 12).ToList();
        var repeatingPager = new SimulatedPagedTerminal(repeatingLines, visibleHeight: 5, isClaude: false);
        Assert.Null(await PagedDraft.ReadAsync(repeatingPager.RenderScreen(), repeatingPager));
    }

    private sealed class SimulatedDraftTerminal : IDraftTerminal
    {
        private readonly bool _isClaude;
        private readonly bool _corruptPastedMarkerSpace;
        private readonly int? _visibleHeight;
        private readonly bool _atomicMarkers;
        private readonly List<string> _tokens = [];
        private int _caret;
        private int _topRow;
        private int _pressCount;

        public int? FailAfterPresses { get; set; }
        public bool DropSingleCharProbePaste { get; set; }
        public int? DropPastePartIndex { get; set; }
        public int ClearAfterCount { get; private set; }
        public bool MarkerNeverDeleted { get; private set; } = true;
        public bool MarkerAlwaysPresent { get; private set; } = true;
        public string BufferText => string.Concat(_tokens);

        public SimulatedDraftTerminal(
            string initial,
            bool isClaude,
            bool corruptPastedMarkerSpace = false,
            int? visibleHeight = null,
            bool atomicMarkers = true)
        {
            _isClaude = isClaude;
            _corruptPastedMarkerSpace = corruptPastedMarkerSpace;
            _visibleHeight = visibleHeight;
            _atomicMarkers = atomicMarkers;
            var draft = WritingDraft.FromMarkedText(initial, keepsMarkersByName: isClaude);
            foreach (var piece in draft.Pieces)
            {
                if (piece.IsMarker && _atomicMarkers)
                {
                    _tokens.Add(piece.Value);
                }
                else
                {
                    foreach (var ch in piece.Value)
                    {
                        _tokens.Add(ch.ToString());
                    }
                }
            }

            _caret = _tokens.Count;
            SyncViewport();
        }

        private void RecordMarkerPresence()
        {
            if (!BufferText.Contains("[Image #1]", StringComparison.Ordinal))
            {
                MarkerAlwaysPresent = false;
            }
        }

        private (int Row, int Col) GetCaretRowCol()
        {
            var row = 0;
            var col = 0;
            for (var i = 0; i < _caret && i < _tokens.Count; i++)
            {
                if (_tokens[i] == "\n")
                {
                    row++;
                    col = 0;
                }
                else
                {
                    col++;
                }
            }

            return (row, col);
        }

        private void MoveCaretToRowCol(int targetRow, int targetCol)
        {
            var row = 0;
            var col = 0;
            for (var i = 0; i < _tokens.Count; i++)
            {
                if (row == targetRow && col == targetCol)
                {
                    _caret = i;
                    return;
                }

                if (_tokens[i] == "\n")
                {
                    if (row == targetRow)
                    {
                        _caret = i;
                        return;
                    }

                    row++;
                    col = 0;
                }
                else
                {
                    col++;
                }
            }

            _caret = _tokens.Count;
        }

        private void SyncViewport()
        {
            if (_visibleHeight is not { } height)
            {
                return;
            }

            var totalRows = BufferText.Split('\n').Length;
            var (caretRow, _) = GetCaretRowCol();
            if (caretRow < _topRow)
            {
                _topRow = caretRow;
            }
            else if (caretRow >= _topRow + height)
            {
                _topRow = caretRow - height + 1;
            }

            _topRow = Math.Max(0, Math.Min(_topRow, Math.Max(0, totalRows - height)));
        }

        public Task<bool> PressAsync(DraftKey key, int times)
        {
            for (var i = 0; i < times; i++)
            {
                if (FailAfterPresses is { } limit && ++_pressCount > limit)
                {
                    return Task.FromResult(false);
                }

                switch (key)
                {
                    case DraftKey.Left:
                        _caret = Math.Max(0, _caret - 1);
                        break;
                    case DraftKey.Right:
                        _caret = Math.Min(_tokens.Count, _caret + 1);
                        break;
                    case DraftKey.Up:
                    {
                        var (row, col) = GetCaretRowCol();
                        if (row > 0)
                        {
                            MoveCaretToRowCol(row - 1, col);
                        }

                        break;
                    }
                    case DraftKey.DeleteBefore:
                        if (_caret > 0)
                        {
                            var removed = _tokens[_caret - 1];
                            if (removed.StartsWith("[Image #", StringComparison.Ordinal))
                            {
                                MarkerNeverDeleted = false;
                            }

                            _tokens.RemoveAt(_caret - 1);
                            _caret--;
                        }
                        break;
                    case DraftKey.DeleteAfter:
                        if (_caret < _tokens.Count)
                        {
                            var removed = _tokens[_caret];
                            if (removed.StartsWith("[Image #", StringComparison.Ordinal))
                            {
                                MarkerNeverDeleted = false;
                            }

                            _tokens.RemoveAt(_caret);
                        }
                        break;
                    case DraftKey.ClearAfter:
                        ClearAfterCount++;
                        while (_caret < _tokens.Count)
                        {
                            if (_tokens[_caret] == "\n")
                            {
                                _tokens.RemoveAt(_caret);
                                break;
                            }

                            _tokens.RemoveAt(_caret);
                        }
                        break;
                    case DraftKey.PastLineEnd:
                        _caret = _tokens.Count;
                        break;
                }

                RecordMarkerPresence();
                SyncViewport();
            }

            return Task.FromResult(true);
        }

        public Task<bool> PasteAsync(WritingDraft draft)
        {
            if (DropSingleCharProbePaste && draft.Text.Length == 1 && !draft.HasMarkers)
            {
                return Task.FromResult(true);
            }

            var effectiveDraft = draft;
            if (DropPastePartIndex is { } dropIdx && draft.PasteParts.Count > dropIdx)
            {
                // WHY: Simulate a multi-part bracketed paste where one middle chunk returns Sent but never lands in the box.
                var kept = string.Concat(draft.PasteParts.Where((_, i) => i != dropIdx));
                effectiveDraft = WritingDraft.FromMarkedText(kept, keepsMarkersByName: _isClaude);
            }

            var inserted = new List<string>();
            foreach (var piece in effectiveDraft.Pieces)
            {
                if (piece.IsMarker && _atomicMarkers)
                {
                    inserted.Add(_corruptPastedMarkerSpace ? piece.Value.Replace(" ", string.Empty, StringComparison.Ordinal) : piece.Value);
                }
                else
                {
                    var text = piece.IsMarker && _corruptPastedMarkerSpace
                        ? piece.Value.Replace(" ", string.Empty, StringComparison.Ordinal)
                        : piece.Value;
                    foreach (var ch in text)
                    {
                        inserted.Add(ch.ToString());
                    }
                }
            }

            _tokens.InsertRange(_caret, inserted);
            _caret += inserted.Count;
            RecordMarkerPresence();
            SyncViewport();
            return Task.FromResult(true);
        }

        public Task<string?> ReadScreenAsync()
        {
            var lines = BufferText.Split('\n');
            if (_isClaude && _visibleHeight is { } height && lines.Length > height)
            {
                SyncViewport();
                var above = _topRow;
                var below = Math.Max(0, lines.Length - (_topRow + height));
                var slice = lines.Skip(_topRow).Take(height).ToList();
                var topRule = above > 0 ? $"─── ↑ {above} more ".PadRight(60, '─') : Rule;
                var bottomRule = below > 0 ? $"─── ↓ {below} more ".PadRight(60, '─') : Rule;
                var formattedSlice = slice.Select((line, idx) => above == 0 && idx == 0 ? $"❯ {line}" : $"  {line}");
                return Task.FromResult<string?>($"{topRule}\n{string.Join("\n", formattedSlice)}\n{bottomRule}\n  status");
            }

            var formatted = new List<string>(lines.Length);
            for (var i = 0; i < lines.Length; i++)
            {
                formatted.Add(i == 0 ? $"{(_isClaude ? '❯' : '›')} {lines[i]}" : $"  {lines[i]}");
            }

            if (_isClaude)
            {
                return Task.FromResult<string?>($"{Rule}\n{string.Join("\n", formatted)}\n{Rule}\n  status");
            }

            return Task.FromResult<string?>($"\n{string.Join("\n", formatted)}\n\n  GPT-6.3 Astra · ~/glossa");
        }

        public Task PauseAsync() => Task.CompletedTask;
    }

    private sealed class DroppedFirstChunkOverflowTerminal : IDraftTerminal
    {
        private readonly string _oldText;
        private readonly bool _preserveAllContent;
        private string _probePrefix = string.Empty;
        private string _pastedTail = string.Empty;
        private bool _pasted;
        public int ClearAfterCount { get; private set; }
        public string BufferText => _pastedTail + _oldText;

        public DroppedFirstChunkOverflowTerminal(WritingDraft oldDraft, bool preserveAllContent = false)
        {
            _oldText = oldDraft.Text;
            _preserveAllContent = preserveAllContent;
        }

        public Task<bool> PressAsync(DraftKey key, int times)
        {
            if (key == DraftKey.ClearAfter)
            {
                ClearAfterCount += times;
            }
            else if (key == DraftKey.DeleteBefore && _probePrefix.Length > 0)
            {
                _probePrefix = string.Empty;
            }

            return Task.FromResult(true);
        }

        public Task<bool> PasteAsync(WritingDraft draft)
        {
            if (!_pasted && draft.Text.Length == 1 && !draft.HasMarkers)
            {
                _probePrefix = draft.Text;
                return Task.FromResult(true);
            }

            // WHY: Simulate overflowed screen either with a dropped leading chunk or full content overflowing box height.
            var text = draft.Text;
            var markerEnd = text.IndexOf(']');
            _pastedTail = !_preserveAllContent && markerEnd >= 0 && markerEnd + 1 < text.Length ? text[(markerEnd + 1)..] : text;
            _pasted = true;
            return Task.FromResult(true);
        }

        public Task<string?> ReadScreenAsync()
        {
            if (!_pasted)
            {
                return Task.FromResult<string?>($"{Rule}\n❯ {_probePrefix}{_oldText}\n{Rule}\n  status");
            }

            var topRule = "─── ↑ 4 more " + new string('─', 47);
            return Task.FromResult<string?>($"{topRule}\n  {_pastedTail}{_oldText}\n{Rule}\n  status");
        }

        public Task PauseAsync() => Task.CompletedTask;
    }

    private sealed class SimulatedPagedTerminal : IDraftTerminal
    {
        private List<string> _rows;
        private readonly List<string>? _earlierHistory;
        private readonly int _height;
        private readonly bool _isClaude;
        private int _caretRow;
        private int _caretCol;
        private int _topRow;
        private int _staleRemaining;
        private string? _frozenStaleScreen;
        private bool _hasMovedUpOnce;
        public bool SwitchedToHistory { get; private set; }

        public SimulatedPagedTerminal(
            List<string> rows,
            int visibleHeight,
            bool isClaude,
            List<string>? earlierHistory = null,
            int staleFramesAfterFirstUp = 0)
        {
            _rows = rows;
            _earlierHistory = earlierHistory;
            _height = visibleHeight;
            _isClaude = isClaude;
            _caretRow = rows.Count - 1;
            _caretCol = rows[^1].Length;
            _topRow = Math.Max(0, rows.Count - visibleHeight);
            _staleRemaining = staleFramesAfterFirstUp;
        }

        public Task<bool> PressAsync(DraftKey key, int times)
        {
            if (key == DraftKey.Up && !_hasMovedUpOnce && _staleRemaining > 0)
            {
                _hasMovedUpOnce = true;
                _frozenStaleScreen = RenderScreen();
            }

            for (var i = 0; i < times; i++)
            {
                if (key == DraftKey.PastLineEnd)
                {
                    if (_caretRow < _rows.Count - 1)
                    {
                        _caretRow++;
                        _caretCol = 0;
                    }
                    else
                    {
                        _caretCol = _rows[_caretRow].Length;
                    }
                }
                else if (key == DraftKey.Left)
                {
                    if (_caretCol > 0)
                    {
                        _caretCol--;
                    }
                    else if (_caretRow > 0)
                    {
                        _caretRow--;
                        _caretCol = _rows[_caretRow].Length;
                    }
                }
                else if (key == DraftKey.Up)
                {
                    // WHY: Mirror Codex chat_composer_history.rs:414-431, which switches history on Up at cursor==0 OR cursor==text.len().
                    var atStart = _caretRow == 0 && _caretCol == 0;
                    var atEnd = _caretRow == _rows.Count - 1 && _caretCol == _rows[_caretRow].Length;
                    if (_earlierHistory is not null && (atStart || atEnd || _caretRow == 0))
                    {
                        SwitchedToHistory = true;
                        _rows = _earlierHistory;
                        _caretRow = 0;
                        _caretCol = 0;
                        _topRow = 0;
                        continue;
                    }

                    _caretRow = Math.Max(0, _caretRow - 1);
                    _caretCol = Math.Min(_caretCol, _rows[_caretRow].Length);
                }

                if (_caretRow < _topRow)
                {
                    _topRow = _caretRow;
                }
                else if (_caretRow >= _topRow + _height)
                {
                    _topRow = _caretRow - _height + 1;
                }
            }

            return Task.FromResult(true);
        }

        public Task<bool> PasteAsync(WritingDraft draft) => Task.FromResult(false);

        public Task<string?> ReadScreenAsync()
        {
            if (_frozenStaleScreen is not null && _staleRemaining > 0)
            {
                _staleRemaining--;
                return Task.FromResult<string?>(_frozenStaleScreen);
            }

            return Task.FromResult<string?>(RenderScreen());
        }

        public Task PauseAsync() => Task.CompletedTask;

        public string RenderScreen()
        {
            var above = _topRow;
            var visible = _rows.Skip(_topRow).Take(_height).ToList();
            var below = Math.Max(0, _rows.Count - (_topRow + visible.Count));

            if (_isClaude)
            {
                static string MakeRule(string label) => label + new string('─', Math.Max(1, 60 - WritingDraft.DisplayWidth(label)));
                var topRule = above > 0 ? MakeRule($"─── ↑ {above} more ") : Rule;
                var botRule = below > 0 ? MakeRule($"─── ↓ {below} more ") : Rule;
                var formatted = visible.Select((r, idx) => idx == 0 && above == 0 ? $"❯ {r}" : $"  {r}");
                return $"{topRule}\n{string.Join("\n", formatted)}\n{botRule}\n  status";
            }

            const int edge = 40;
            var codexFormatted = new List<string>(visible.Count);
            for (var i = 0; i < visible.Count; i++)
            {
                var prefix = i == 0 ? "› " : "  ";
                var line = prefix + visible[i];
                if (i == 0 && above > 0)
                {
                    var pad = Math.Max(1, edge - WritingDraft.DisplayWidth(line) - 1);
                    line += new string(' ', pad) + "↑";
                }
                else if (i == visible.Count - 1 && below > 0)
                {
                    var pad = Math.Max(1, edge - WritingDraft.DisplayWidth(line) - 1);
                    line += new string(' ', pad) + "↓";
                }

                codexFormatted.Add(line);
            }

            return $"\n{string.Join("\n", codexFormatted)}\n{new string('─', edge)}";
        }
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
