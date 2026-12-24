import Testing
@testable import GlossaCore

@Suite struct WritingDraftTests {
    private let rule = String(repeating: "─", count: 60)

    @Test func readsOnlyTheMessageBoxOfAnAgent() {
        let claude = "❯ 以前发过的\n\n\(rule)\n❯ 看看这张图 [Image #1] 哪里不对\n\(rule)\n  [cc] ➜ glossa ✗\n  ⏵⏵ bypass"
        #expect(WritingDraft(terminalScreen: claude)?.pieces == [.text("看看这张图 "), .marker("[Image #1]"), .text(" 哪里不对")])
        let codex = "› 以前发过的\n\n› 第一行说明\n\n  › 第二行 fetchUser\n\n  GPT-6.3 Astra · ~/glossa\n  f2 to view\n\n"
        #expect(WritingDraft(terminalScreen: codex)?.text == "第一行说明\n\n› 第二行 fetchUser")
        for other in ["➜ glossa ✗ 先跑测试", "要继续吗？\n❯ 1. 现在开始\n  2. 稍后", "要继续吗？\n\n› 1. 现在开始\n  2. 稍后\n\n  按回车确认", "› 旧消息\n\n$ ls",
                      "\(rule)\n❯ 先跑测试\n\(rule)\n  status\n➜ glossa ✗", "› 后半句 ↑\n  还有\n\n  GPT-6.3 Astra · ~/glossa", ""] {
            #expect(WritingDraft(terminalScreen: other) == nil)
        }
    }

    @Test func joinsRowsTheAgentWrapped() {
        let row = "请改 fetchUser 的超时，先跑测试再告诉我哪些失败了最后把"
        let screen = "\(rule)\n❯ \(row)\n  retryCount 从 3 改成 5\n  另起一行\n\(rule)\n  status"
        #expect(WritingDraft(terminalScreen: screen)?.text == "\(row) retryCount 从 3 改成 5\n另起一行")
        let url = "https://github.com/Adonis0123/sideby/blob/main/docs/overview.md", cut = url.index(url.startIndex, offsetBy: 53)
        #expect(WritingDraft(terminalScreen: "\(rule)\n❯ 看 \(url[..<cut])\n  \(url[cut...]) 里的说明\n\(rule)\n  status")?.text == "看 \(url) 里的说明")
        #expect(WritingDraft(marking: "1\n2\n3\n4").pasteParts == ["1\n2\n", "3\n4"])
        let codex = WritingDraft(terminalScreen: "› 1. 看日志 [Pasted Content 1520 chars] 修复\n\n  GPT-6.3 Astra · ~/glossa")
        #expect(codex?.pieces == [.text("1. 看日志 "), .marker("[Pasted Content 1520 chars]"), .text(" 修复")])
        let blankRows = WritingDraft(terminalScreen: "\(rule)\n❯ 可以的\n\n\n\n\n\(rule)\n  status")
        #expect(WritingDraft(terminalScreen: "─── History 8/9 ───\n❯ 可以的\n\(rule)\n  status")?.text == "可以的")
        #expect(blankRows?.text == "可以的" && (blankRows?.rowPresses ?? 0) >= 10)
    }

    @Test func translatesAroundImagesWithoutMovingThem() {
        let draft = WritingDraft(marking: "看看这张图 [Image #1] ok [Image #2] 哪里不对")
        #expect(draft.chinese == ["看看这张图 ", " 哪里不对"])
        #expect(draft.chinese(in: "Look at this [Image #1] ok [Image #2] what is wrong") == ["Look at this ", " what is wrong"])
        for moved in ["[Image #1] Look at this ok [Image #2] what is wrong", "Look [Image #2] ok [Image #1] wrong", "Look at this [Image #1] ok"] {
            #expect(draft.chinese(in: moved) == nil)
        }
        #expect(draft.replacingChinese(with: ["Look at this", "What is wrong\n"]).text == "Look at this [Image #1] ok [Image #2] What is wrong")
    }
}
