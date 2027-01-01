import Foundation
import GlossaCore

// WHY: Spreadsheets, other clipboard apps and TickTick all write tables. They differ only in where the header is and what its columns are called.
enum ClipTable {
    private static let ownHeader = ["Title", "Text", "Category"]

    private struct Columns {
        // WHY: In order of preference, for files that have several of them.
        private static let titles = ["title", "name", "label", "标题", "名称"]
        private static let texts = ["text", "content", "body", "snippet", "内容", "正文"]
        private static let categories = ["category", "folder", "list", "group", "分类", "清单"]
        // WHY: No official description of TickTick's backup exists, and its columns changed between versions. Any two of these identify it.
        private static let tickTickMarks: Set = [
            "folder name", "list name", "is check list", "is all day", "is floating", "column name", "column order",
            "view mode", "taskid", "parentid", "projectkind",
        ]

        let source: ClipImportSource
        let title: Int?, text: Int?, category: Int?
        let count: Int
        let isOwn: Bool

        init?(tickTick header: [String]) {
            let names = Self.normalized(header)
            guard Self.tickTickMarks.intersection(names).count >= 2 else { return nil }
            title = names.firstIndex(of: "title")
            text = names.firstIndex(of: "content")
            guard title != nil || text != nil else { return nil }
            source = .tickTick
            category = names.firstIndex(of: "list name")
            count = names.count
            isOwn = false
        }

        init?(csv header: [String]) {
            let names = Self.normalized(header)
            func find(_ known: [String]) -> Int? { known.lazy.compactMap { names.firstIndex(of: $0) }.first }
            text = find(Self.texts)
            guard text != nil else { return nil }
            source = .csv
            title = find(Self.titles)
            category = find(Self.categories)
            count = names.count
            isOwn = Set(header.filter { !$0.isEmpty }) == Set(ownHeader)
        }

        private static func normalized(_ header: [String]) -> [String] {
            header.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        }
    }

    static func read(_ data: Data) throws -> (archive: ClipArchive, source: ClipImportSource) {
        guard let decoded = decode(data) else { throw ClipTransferError.unknownFormat }
        let bytes = Array(decoded.utf8)
        // WHY: Spreadsheets write semicolons where the comma is the decimal sign, and tabs in their UTF-16 files.
        for delimiter in [",", ";", "\t"] as [Unicode.Scalar] {
            var reader = DelimitedReader(bytes, delimiter: UInt8(ascii: delimiter))
            guard let columns = findHeader(&reader) else { continue }
            var archive = ClipArchive()
            while let record = try reader.next() {
                if let item = try item(record, columns) { archive.items.append(item) }
            }
            return (archive, columns.source)
        }
        throw decoded.allSatisfy(\.isWhitespace) ? ClipTransferError.empty : ClipTransferError.unknownFormat
    }

    // WHY: TickTick writes a few lines about the file first, one of them a legend that spans several lines. Other tables start with their header.
    private static func findHeader(_ reader: inout DelimitedReader) -> Columns? {
        var isFirst = true
        for _ in 0..<50 {
            guard let record = try? reader.next() else { return nil }
            if let columns = Columns(tickTick: record) { return columns }
            guard isFirst, record.contains(where: { !$0.isEmpty }) else { continue }
            if let columns = Columns(csv: record) { return columns }
            isFirst = false
        }
        return nil
    }

    private static func item(_ record: [String], _ columns: Columns) throws -> ClipArchive.Item? {
        func value(_ column: Int?) -> String? {
            guard let column, record.indices.contains(column) else { return nil }
            let value = record[column]
            if columns.isOwn { return FormulaGuard.remove(from: value) }
            // WHY: TickTick separates records with LF, so it writes the line breaks inside a note as CR.
            guard columns.source == .tickTick, value.utf8.contains(UInt8(ascii: "\r")) else { return value }
            return value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        }
        // WHY: More values than columns means commas without quotes. Reading on would cut the text at the first comma without a word.
        if columns.source == .csv, record.dropFirst(columns.count).contains(where: { !$0.isEmpty }) { throw ClipTransferError.unknownFormat }
        return .init(title: value(columns.title), body: value(columns.text), category: value(columns.category))
    }

    static func write(_ items: [ClipArchive.Item]) -> Data {
        // WHY: Without the byte order mark, Excel reads Chinese as another encoding.
        var csv = "\u{FEFF}" + ownHeader.joined(separator: ",") + "\r\n"
        for item in items {
            csv += [item.title ?? "", item.text, item.category ?? ""]
                .map { "\"" + FormulaGuard.add(to: $0).replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
                .joined(separator: ",") + "\r\n"
        }
        return Data(csv.utf8)
    }

    static func decode(_ data: Data) -> String? {
        let head = Array(data.prefix(3))
        if head == [0xEF, 0xBB, 0xBF] { return String(data: data.dropFirst(3), encoding: .utf8) }
        if head.starts(with: [0xFF, 0xFE]) { return String(data: data.dropFirst(2), encoding: .utf16LittleEndian) }
        if head.starts(with: [0xFE, 0xFF]) { return String(data: data.dropFirst(2), encoding: .utf16BigEndian) }
        // WHY: GB18030 accepts almost any bytes, so UTF-8 has to fail first.
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .gb18030)
    }
}

// WHY: A clip can come from any web page, and a spreadsheet runs a cell that starts like a formula. A leading apostrophe makes it plain text.
// Prompts that start with "- " and phone numbers with "+" also survive a spreadsheet this way. Clips that already start with an apostrophe
// before such a sign get one more, so removing exactly one always gives back the original.
enum FormulaGuard {
    // WHY: Chinese and Japanese spreadsheets accept the full-width signs too.
    private static let signs: Set<Unicode.Scalar> = ["=", "+", "-", "@", "＝", "＋", "－", "＠"]

    static func add(to field: String) -> String { looksLikeFormula(field) ? "'" + field : field }

    static func remove(from field: String) -> String {
        guard field.unicodeScalars.first == "'", looksLikeFormula(field) else { return field }
        return String(field.unicodeScalars.dropFirst())
    }

    private static func looksLikeFormula(_ field: String) -> Bool {
        field.unicodeScalars.first { $0 != "'" && !$0.properties.isWhitespace }.map(signs.contains) ?? false
    }
}

extension String.Encoding {
    static let gb18030 = Self(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
}
