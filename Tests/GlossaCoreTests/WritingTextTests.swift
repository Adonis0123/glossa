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
        var restorer = WritingText.Restorer(literals)
        let pieces = writing.masked.map { restorer.add(String($0)) } + [restorer.finish()]
        #expect(!pieces.joined(separator: "|").contains("⟦") && pieces.joined() == text)
    }

    @Test func rejectsTranslationsThatLostOrRepeatedCode() {
        let source = "先用 /simplify 清理，再看 `a`"
        #expect(WritingText.isComplete("Use /simplify first, then see `a`", of: source))
        for bad in ["Use /Simplify first, then see `a`", "/simplify /simplify `a`", "/simplify then ⟦1⟧", " \n"] {
            #expect(!WritingText.isComplete(bad, of: source))
        }
        var restorer = WritingText.Restorer(WritingText("/fix 然后 /fix").literals)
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
        let request = TranslationRequest(text: "\n先跑 `测试`\n\nnpm test\n再提交", target: TargetLanguageRule.english)
        for try await event in Translator(primary: WritingEngine(Upper()), fallback: nil).translate(request) {
            if case .piece(let piece) = event { result += piece }
        }
        #expect(result == "\n<先跑 `测试`>\n\nnpm test\n<再提交>")
    }
}
