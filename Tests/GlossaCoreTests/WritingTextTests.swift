import Foundation
import Testing
@testable import GlossaCore

@Suite struct WritingTextTests {
    @Test(arguments: [
        ("/code-review 帮我看下 `git push --force`", ["/code-review", "`git push --force`"]),
        ("用 $impeccable 对比 [Image #1] 和 @src/用户列表.tsx", ["$impeccable", "[Image #1]", "@src/用户列表.tsx"]),
        ("看 https://example.com/文档/安装，改 src/页面/用户.tsx", ["https://example.com/文档/安装", "src/页面/用户.tsx"]),
        ("请改 /foo-bar/测试.swift，再跑 /fix", ["/foo-bar/测试.swift", "/fix"]),
        ("这个接口每天/每周各调用一次，费用是 $20", []),
    ])
    func keepsCodeSkillsAndAttachmentsButTranslatesProse(_ text: String, _ literals: [String]) {
        let writing = WritingText(text)
        #expect(writing.literals == literals)
        var restorer = WritingText.Restorer(literals); let pieces = writing.masked.map { restorer.add(String($0)) } + [restorer.finish()]
        #expect(!pieces.joined(separator: "|").contains("⟦") && pieces.joined() == text)
    }

    @Test func rejectsTranslationsThatLostOrRepeatedCode() {
        let source = "先用 /simplify 清理，再看 `a`"
        #expect(WritingText.isComplete("Use /simplify first, then see `a`", of: source))
        for bad in ["Use /Simplify first, then see `a`", "Use /simplifyThen see `a`", "Use /simplify__all first, then see `a`", "/simplify /simplify `a`", "/simplify then ⟦1⟧", " \n"] {
            #expect(!WritingText.isComplete(bad, of: source))
        }
        for (text, literals) in [("改一下src/a.ts", ["src/a.ts"]), ("用/fix修一下", ["/fix"]), ("看 /tmp/文档.7z", ["/tmp/文档.7z"]), ("看 /tmp/备份.7z.001", ["/tmp/备份.7z.001"]), ("看 /tmp/备份.001", ["/tmp/备份.001"]), ("改 目录A/file.txt", ["目录A/file.txt"]), ("看@src/a.ts", ["@src/a.ts"]), ("@张三帮我看一下这个PR", []), ("前端/后端都升级到v2.0", []), ("https://a.com打不开了", ["https://a.com"])] { #expect(WritingText(text).literals == literals, "\(text)") }
        for (text, isChinese) in [("登录失败了 ¯\\_(ツ)_/¯", true), ("标题「ログイン」改成「登录」", true), ("今日の会議", false), ("今日、ログインしてください", false)] { #expect(WritingText.hasChinese(text) == isChinese, "\(text)") }
        #expect(!WritingText.isComplete("Run /fix_all", of: "跑 /fix_")); var restorer = WritingText.Restorer(WritingText("/fix 然后 /fix").literals)
        #expect(!WritingText.isComplete(restorer.add("⟦0⟧ then ⟦0⟧"), of: "/fix 然后 /fix"))
    }

    @Test func translatesLineByLineAndKeepsBlankLines() async throws {
        struct Upper: TranslationEngine {
            let kind = EngineKind.apple, displayName = ""
            func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, Error> {
                AsyncThrowingStream { $0.yield(request.isWriting ? "<\(request.text)>" : ""); $0.finish() }
            }
        }
        var result = ""
        let request = TranslationRequest(text: "\n先跑`测试`\n\nnpm test\n  再提交", target: TargetLanguageRule.english)
        for try await event in Translator(primary: WritingEngine(Upper()), fallback: nil).translate(request) {
            if case .piece(let piece) = event { result += piece }
        }
        #expect(result == "\n<先跑 `测试`>\n\nnpm test\n  <再提交>")
    }

    private static let commands = ["...", "…"].flatMap { dots in ["", "`"].map { tick in
        "Orca codex chat ($principle-redesign-from-first-principles\(dots)), working directory /Users/Shared/work/app. "
            + "Message it with \(tick)orca orchestration send --type question --subject \"<subject>\" --body \"<text>\"\(tick). Answer the user in the language they write in.\n\n"
    } }

    @Test(arguments: commands.map { ($0, "给你盯着这个会话，你可以用 /swarm 要打造最好用的 ai 剪辑软件", "") } + [
        ("Header\r\n\r\n  ", "你好 /fix\r\n\r\nnpm test\r\n再试", " \t\r\n\r\nThanks\r\n"),
        ("", "你好", "\n  npm run `a`\n"),
        ("```\n一\n```\nok\n\t", "看 ```\nnpm test\n``` 这段", "\n`二`"),
        ("", "```\n一\n```\nnpm test", nil), ("Header\n", "你好 ⟦0⟧", nil), ("[Image #3]\n", "你好", nil), ("\n ", "你好\n再试", nil),
        ("Header\n", "查 /cafe\u{301} 和 /b，再看 ```\ninternalOnly(42)\n```", nil), ("Keep /a\n", "你好\nUse /cafe\u{301} and never deploy.", nil),
        ("Keep /a\n", "你好\rThanks", nil), ("Keep /a\n", "你好\u{2028}Thanks", nil), ("", "你好\n@reviewer\u{200B}", nil), ("Keep /a\n", "你好\n@reviewer\u{0600}\u{20}", nil),
        ("```\nok\n```\n", "看\n```\nnpm test\n```\n再试", nil),
    ])
    func splitsOffTheLinesAroundTheChinese(_ before: String, _ block: String, _ after: String?) {
        let split = WritingText.chineseBlock(of: before + block + (after ?? ""))
        #expect(split.map { [$0.before, $0.block, $0.after] } == after.map { [before, block, $0] })
    }

    @Test(arguments: [
        ("Use /swarm", "用 /swarm 做", true), ("One\n\nTwo", "一\n\n二", true), ("", "你好", false), ("``", "你好", false),
        ("Do it", "用 /swarm 做", false), ("Use /swarm /swarm", "用 /swarm 做", false), ("你好 (Hi)", "你好", false),
        ("Header\r\nHi", "你好", false), ("Header\nOne\nTwo", "一\n\n二", false), (" Run /test", "不要执行 /test", false), ("Check [Image #1]", "请检查", false),
        ("Check [docs]", "请检查【文档】", false), ("你好\n再见", "你好\r\n再见", false), ("Hi 再见", "你好，再见", false), ("See @用户.ts", "看 @用户.ts", true), ("Check @src and @src/用户.ts", "检查 @src 和 @src/用户.ts", true),
    ])
    func acceptsOnlyAWholeAnswerForTheBlock(_ answer: String, _ block: String, _ isAccepted: Bool) {
        #expect(WritingText.accepts("Name it “提交”", forBlock: "改成“提交”", before: "", after: "\nOK") && !WritingText.accepts("“提交”", forBlock: "改成“提交”", before: "", after: "\nOK")
            && WritingText.accepts(answer, forBlock: block, before: "Run\t/test\r\n[Image #1\r\n", after: "\n\nThanks") == isAccepted)
    }
}
