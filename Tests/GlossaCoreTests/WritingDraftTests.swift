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

    @Test @MainActor func readsAMessageTallerThanItsBoxPageByPage() async throws {
        let agent = AgentBox((1...23).map { "第 \($0) 行" }.joined(separator: "\n") + "\n\n", isClaude: true)
        agent.height = 5
        let draft = try #require(await PagedDraft.read(agent.screen() ?? "", in: agent))
        #expect(draft.text == (1...23).map { "第 \($0) 行" }.joined(separator: "\n") && draft.rowPresses == 52 && agent.caret == agent.cells.count)
        #expect(WritingDraft(terminalScreen: await agent.screen() ?? "") == nil && !agent.leftTheMessage)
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

    @Test(arguments: [true, false]) @MainActor func keepsTheImageWhenTheWordsAroundItChange(isClaude: Bool) async throws {
        let agent = AgentBox("/systematic-debugging \n\n排查并且修复这个问题\n[Image #1]  \n看 https://www.tapd.cn/x  \n再说\n\n", isClaude: isClaude)
        let chinese = try #require(agent.draft)
        let english = chinese.replacingChinese(with: ["/systematic-debugging\n\nInvestigate and fix this", "see https://www.tapd.cn/x\nthen talk"])
        for goal in [english, chinese] {
            #expect(await MarkerRewrite.run(try #require(agent.draft), as: goal, in: agent))
            #expect(agent.draft?.text.replacing(" ", with: "") == goal.text.replacing(" ", with: "") && agent.cells.contains("[Image #1]"))
        }
        let before = agent.cells
        agent.takesPaste = false
        #expect(await !MarkerRewrite.run(chinese, as: english, in: agent) && agent.cells == before)
    }
}

// WHY: An attached image is one cell. Claude Code finds it again by its name while it is still attached, and Codex never does.
// Claude Code clears nothing when a row wraps right behind the caret. A busy Codex keeps showing what it was told to delete.
@MainActor private final class AgentBox: DraftTerminal {
    var cells: [String] = [], caret = 0, takesPaste = true, marked = "", stale = (reads: 0, screen: "")
    let isClaude: Bool

    init(_ text: String, isClaude: Bool) {
        self.isClaude = isClaude
        cells = WritingDraft(marking: text).pieces.flatMap { if case .marker(let name) = $0 { [name] } else { $0.text.map(String.init) } }
    }
    var draft: WritingDraft? { WritingDraft(terminalScreen: drawn) }
    // WHY: Claude Code shows only the rows around the caret, and one step up from the first row opens an older message.
    var height = 100, leftTheMessage = false
    private var row: Int { cells[..<caret].count { $0 == "\n" } }
    private var drawn: String {
        let rule = String(repeating: "─", count: 90), rows = cells.joined().replacing(#/ +(?=\n|$)/#, with: "").replacing("\n", with: "\n  ")
        let all = cells.joined().components(separatedBy: "\n")
        if all.count > height {
            let top = min(max(0, row - height / 2), all.count - height), below = all.count - height - top
            let shown = all[top..<(top + height)].map { "  " + $0 }.joined(separator: "\n")
            return (top > 0 ? "─── ↑ \(top) more \(rule)" : rule) + "\n" + (top > 0 ? shown : "❯" + shown.dropFirst()) + "\n" + (below > 0 ? "─── ↓ \(below) more \(rule)" : rule) + "\n  status"
        }
        return isClaude ? "\(rule)\n❯ \(rows)\n\(rule)\n  status" : "› \(rows)\n\n  GPT-6.3 Astra \(rule) · ~/glossa"
    }
    func press(_ key: DraftKey, _ times: Int) async -> Bool {
        if key == .deleteAfter, !isClaude { stale = (20, marked) }
        for _ in 0..<times {
            switch key {
            case .left: caret = max(0, caret - 1)
            case .up:
                if row == 0 { leftTheMessage = true }
                caret = cells[..<caret].lastIndex(of: "\n") ?? 0
            case .pastLineEnd: caret = min(cells.count, (cells[caret...].firstIndex(of: "\n") ?? cells.count) + 1)
            case .right: caret = min(cells.count, caret + 1)
            case .deleteBefore: if caret > 0 { caret -= 1; cells.remove(at: caret) }
            case .deleteAfter: if caret < cells.count { cells.remove(at: caret) }
            case .clearAfter: break
            }
        }
        return true
    }
    func paste(_ draft: WritingDraft) async -> Bool {
        guard takesPaste else { return false }
        let new = draft.pieces.flatMap { if case .marker(let name) = $0, isClaude, cells.contains(name) { [name] } else { $0.text.map(String.init) } }
        cells.insert(contentsOf: new, at: caret)
        caret += new.count
        marked = drawn
        return true
    }
    func screen() async -> String? {
        stale.reads -= 1
        return stale.reads > 0 ? stale.screen : drawn
    }
    func pause() async {}
}
