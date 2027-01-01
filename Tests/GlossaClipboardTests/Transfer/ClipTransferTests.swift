import Foundation
import GlossaCore
import Testing
@testable import GlossaClipboard

// WHY: Every name, note and number here is invented. No real TickTick backup or Raycast export was available.
@Suite struct ClipTransferTests {
    private static let password = "caf\u{E9} 口令"

    private static let archive: ClipArchive = {
        var picture = ClipArchive.Item(title: "封面", text: "", category: "证件", kind: .image)
        picture.createdAt = Date(timeIntervalSinceReferenceDate: 812_345_678.123_456_7)
        picture.items = [.init(representations: [.init(type: "public.png", data: Data((0...255).map { UInt8($0) }))])]
        var prompt = ClipArchive.Item(title: "审核, \"严格\"", text: "先读「规则」\n再说 \"完成\"，\r\n别急\r好 👩‍👩‍👧", category: "提示词")
        prompt.editedAt = Date(timeIntervalSince1970: 1_790_000_000.1)
        return ClipArchive(
            categories: [.init(name: "提示词", symbol: "text.quote", tint: .blue), .init(name: "证件", isPrivate: true)],
            items: [picture, prompt, .init(text: "\n  first words\nsecond line")]
        )
    }()

    private func error(_ data: Data, password: String? = nil) -> ClipTransferError? {
        #expect(throws: ClipTransferError.self) { try ClipTransfer.read(data, password: password) }
    }

    @Test(arguments: [ClipExportFormat.glossa, .encrypted])
    func ownFormatsLoseNothing(format: ClipExportFormat) throws {
        let data = try ClipTransfer.write(Self.archive, as: format, password: Self.password)
        // WHY: The same password as another keyboard may type it, with the accent as a character of its own.
        let result = try ClipTransfer.read(data, password: "cafe\u{301} 口令")
        #expect(result.archive == Self.archive && result.source == .glossa)
    }

    @Test func csvKeepsWordsAndDisarmsFormulas() throws {
        let signs = ["=HYPERLINK(\"x\")", "+86 138", "- item", "@name", "＝1", "\n =1", "'=1", "''- quoted", "'plain"]
        var archive = Self.archive
        archive.items += signs.map { .init(title: $0, text: $0, category: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let data = try ClipTransfer.write(archive, as: .csv)
        #expect(data.starts(with: [0xEF, 0xBB, 0xBF]))
        let cells = String(decoding: data, as: UTF8.self)
        #expect(cells.contains("\"'=HYPERLINK(\"\"x\"\")\"") && cells.contains("\"'- item\"") && cells.contains("\"'plain\""))
        let result = try ClipTransfer.read(data)
        #expect(result.source == .csv)
        #expect(result.archive.items == archive.items.dropFirst().map { .init(title: $0.title, text: $0.text, category: $0.category) })
        // WHY: In a file of another app the apostrophe may be part of the text.
        #expect(try ClipTransfer.read(Data("name,text\nflag,'-rf' deletes".utf8)).archive.items.first?.text == "'-rf' deletes")
    }

    @Test func raycastKeepsWordsAndNamesUntitledClips() throws {
        let result = try ClipTransfer.read(ClipTransfer.write(Self.archive, as: .raycast))
        #expect(result.source == .raycast)
        #expect(result.archive.items == [
            .init(title: Self.archive.items[1].title, text: Self.archive.items[1].text),
            .init(text: Self.archive.items[2].text),
        ])
        #expect(String(decoding: try ClipTransfer.write(Self.archive, as: .raycast), as: UTF8.self).contains("\"first words\""))
    }

    @Test func markdownKeepsWordsFoldersAndDates() throws {
        var archive = Self.archive
        archive.items += [
            .init(title: "审核, \"严格\"", text: "---\nnot: ours\n---\n", category: "提示词"), .init(title: "a/b: c", text: "x", category: "工作/私人"),
            .init(title: "a/b: C", text: "y", category: "工作-私人"),
        ]
        let data = try ClipTransfer.write(archive, as: .markdown), result = try ClipTransfer.read(data)
        #expect(result.source == .markdown)
        #expect(result.archive.items.map { [$0.title, $0.text, $0.category] } == archive.items.dropFirst().map { [$0.title, $0.text, $0.category] })
        #expect(result.archive.items[0].editedAt == Date(timeIntervalSince1970: 1_790_000_000))
        let paths = try ZipFile.read(data) { _ in true }.map(\.path)
        #expect(paths == ["提示词/审核, -严格-.md", "first words.md", "提示词/审核, -严格- 2.md", "工作-私人/a-b- c.md", "工作-私人 2/a-b- C.md"])
    }

    @Test func notesOfOtherAppsAreRead() throws {
        func read(_ files: [(String, String)]) throws -> [ClipArchive.Item] { try ClipTransfer.read(files.map { ClipTextFile(path: $0.0, data: Data($0.1.utf8)) }).archive.items }
        let items = try read([
            ("Vault/Work/Deep/Plan.md", "---\r\ntitle: 'It''s on'\r\ntags:\r\n  - a\r\ncreated: 2026-05-01 16:40:00Z\r\nupdated: 2026-05-02\r\n---\r\n\r\nFirst\r\nsecond\r\n"),
            ("Vault/Note.md", "---\nA line, then text\n---\nmore"), ("Vault/Empty.md", "\n"),
        ])
        #expect(items.map { [$0.title, $0.text, $0.category] } == [["It's on", "First\r\nsecond", "Work"], ["Note", "---\nA line, then text\n---\nmore", nil]])
        #expect(items[0].createdAt == Date(timeIntervalSince1970: 1_777_653_600) && items[0].editedAt != nil)
        let dashes = "---\n# Tasks\n- Buy milk\n---"
        #expect(try read([("IDs/a.md", "---\ncategory:\n---\nx"), ("IDs/b.md", "---\ncategory: \"\"\n---\ny"), ("IDs/c.md", dashes), ("IDs/d.md", dashes + "\nMail")])
            .map { [$0.text, $0.category] } == [["x", "IDs"], ["y", "IDs"], [dashes, "IDs"], [dashes + "\nMail", "IDs"]])
        // WHY: One folder of notes is a category, not a library without any.
        #expect(try read([("Prompts/a.md", "x"), ("Prompts/b.md", "y")]).map(\.category) == ["Prompts", "Prompts"])
    }

    @Test func alfredSnippetsGoBothWays() throws {
        let result = try ClipTransfer.read(ClipTransfer.write(Self.archive, as: .alfred))
        #expect(result.source == .alfred)
        #expect(result.archive.items == [.init(title: Self.archive.items[1].title, text: Self.archive.items[1].text), .init(text: Self.archive.items[2].text)])
        // WHY: As Alfred writes it, with keys that mean nothing here.
        let own = ClipTextFile(path: "Date [5D99].json", data: Data("{\"alfredsnippet\":{\"snippet\":\"{date}\",\"dontautoexpand\":true,\"uid\":\"5D99\",\"name\":\"Date\",\"keyword\":\"dd\"}}".utf8))
        #expect(try ClipTransfer.read(ZipFile.write([own])).archive.items == [.init(title: "Date", text: "{date}")])
        #expect(try error(ZipFile.write([ClipTextFile(path: "other.json", data: Data("{}".utf8))])) == .unknownFormat)
        #expect(try error(ClipTransfer.write(Self.archive, as: .alfred).prefix(200)) == .unknownFormat)
    }

    @Test func exportsThatWouldHoldNothingFail() {
        let pictures = ClipArchive(items: [Self.archive.items[0]])
        #expect(throws: ClipTransferError.empty) { try ClipTransfer.write(pictures, as: .csv) }
        #expect(throws: ClipTransferError.empty) { try ClipTransfer.write(ClipArchive(), as: .glossa) }
        #expect(throws: ClipTransferError.needsPassword) { try ClipTransfer.write(pictures, as: .encrypted, password: "") }
    }

    @Test func sealedFileRefusesAnyChange() throws {
        let sealed = try ClipTransfer.write(Self.archive, as: .encrypted, password: Self.password)
        #expect(error(sealed) == .needsPassword)
        #expect(error(sealed, password: "cafe 口令") == .wrongPassword)
        #expect(error(sealed.prefix(20), password: Self.password) == .wrongPassword)
        #expect(error(sealed.dropLast(), password: Self.password) == .wrongPassword)
        // WHY: High and low byte of the round count, salt, nonce, ciphertext, tag.
        for position in [12, 15, 16, 32, 60, sealed.count - 1] {
            var changed = sealed
            changed[position] ^= 0x80
            #expect(error(changed, password: Self.password) == .wrongPassword, "byte \(position)")
        }
        var newer = sealed
        newer[11] = 2
        #expect(error(newer) == .newerVersion)
    }

    @Test func tickTickFindsItsHeaderAndLosesNoNote() throws {
        let preamble = "\u{FEFF}\"Date: 2026-01-02+0000\"\n\"Version: 7.2\"\n\"Status: \n0 Normal\n1 Completed, \"\"Title\"\"\n2 Archived\"\n"
        let current = preamble + """
        "Folder Name","List Name","Title","Kind","Tags","Content","Is Check list","Status","taskId","parentId","projectKind"
        "工作","提示词","审核","NOTE","","第一行\r第二行, ""引用""\r\r- 完","N","0","1","","NOTE"
        "","生日","小明 5 月 1 日","TEXT","","","N","2","2","","TASK"
        "","","","HOLOGRAM","","=1","N","0","3","","TASK"

        """
        let result = try ClipTransfer.read(Data(current.utf8))
        #expect(result.source == .tickTick)
        #expect(result.archive.items == [
            .init(title: "审核", text: "第一行\n第二行, \"引用\"\n\n- 完", category: "提示词"),
            .init(title: "小明 5 月 1 日", text: "小明 5 月 1 日", category: "生日"),
            .init(text: "=1"),
        ])
        let reordered = preamble + "\"taskId\",\"Content\",\"New Column\",\"Title\",\"List Name\"\n\"1\",\"b\",\"x\",\"a\",\"c\"\n\"2\",\"short\"\n"
        #expect(try ClipTransfer.read(Data(reordered.utf8)).archive.items == [.init(title: "a", text: "b", category: "c"), .init(text: "short")])
    }

    @Test func spreadsheetEncodingsAndSeparatorsAreRecognised() throws {
        // WHY: Bytes from the standard's tables, not from the decoder under test. The euro sign and 㐀 are where GB18030 differs from older encodings.
        let gb18030: [UInt8] = [
            0xB1, 0xEA, 0xCC, 0xE2, 0x2C, 0xC4, 0xDA, 0xC8, 0xDD, 0x0A, 0xCE, 0xCA, 0xBA, 0xF2, 0x2C, 0xC4, 0xE3, 0xBA, 0xC3,
            0xA3, 0xAC, 0xCA, 0xC0, 0xBD, 0xE7, 0x20, 0xA2, 0xE3, 0x81, 0x39, 0xEE, 0x39, 0x0A,
        ]
        #expect(try ClipTransfer.read(Data(gb18030)).archive.items == [.init(title: "问候", text: "你好，世界 €㐀")])
        let table = "名称\t正文\t分类\r\n问候\t\"你好\n世界\"\t常用\r\n"
        let expected = [ClipArchive.Item(title: "问候", text: "你好\n世界", category: "常用")]
        #expect(try ClipTransfer.read(Data([0xFF, 0xFE]) + #require(table.data(using: .utf16LittleEndian))).archive.items == expected)
        #expect(try ClipTransfer.read(Data([0xFE, 0xFF]) + #require(table.data(using: .utf16BigEndian))).archive.items == expected)
        let semicolons = "\u{FEFF}Snippet;Label;Group\r\"你好\n世界\";问候;常用"
        #expect(try ClipTransfer.read(Data(semicolons.replacingOccurrences(of: "\r", with: "\r\n").utf8)).archive.items == expected)
    }

    @Test(arguments: [
        ("", .empty), (" \n", .empty), ("[]", .empty), ("title,text\n", .empty),
        ("title,notes\na,b", .unknownFormat), ("[{\"name\":\"a\"},{\"id\":1}]", .unknownFormat), ("{\"items\":[]}", .unknownFormat),
        ("{\"format\":\"glossa-clips\",\"version\":1,\"items\":[{", .unknownFormat),
        // WHY: Later versions may add kinds this one cannot decode.
        ("{\"format\":\"glossa-clips\",\"version\":2,\"items\":[{\"kind\":\"video\"}]}", .newerVersion),
        // WHY: Reading on would swallow the rest of the file, or cut the text at its first comma.
        ("title,text\na,\"b\nc,d", .unknownFormat), ("title,text\na,b, and more", .unknownFormat),
    ] as [(String, ClipTransferError)])
    func unreadableFilesSayWhy(file: String, expected: ClipTransferError) {
        #expect(error(Data(file.utf8)) == expected)
    }
}
