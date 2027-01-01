import Foundation

// WHY: Works on bytes, because Swift treats CR LF as one Character and this format gives CR and LF separate meanings.
struct DelimitedReader {
    private static let quote = UInt8(ascii: "\""), lineFeed = UInt8(ascii: "\n"), carriageReturn = UInt8(ascii: "\r")

    private let bytes: [UInt8]
    private let delimiter: UInt8
    // WHY: Old Mac files end records with CR alone. Anywhere else a lone CR is part of the text.
    private let endsRecordsWithCR: Bool
    private var index = 0

    init(_ bytes: [UInt8], delimiter: UInt8) {
        self.bytes = bytes
        self.delimiter = delimiter
        endsRecordsWithCR = !bytes.contains(Self.lineFeed)
    }

    mutating func next() throws -> [String]? {
        guard index < bytes.count else { return nil }
        var record: [String] = []
        while true {
            record.append(try field())
            guard index < bytes.count else { return record }
            let end = bytes[index]
            index += 1
            if end == delimiter { continue }
            if end == Self.carriageReturn, index < bytes.count, bytes[index] == Self.lineFeed { index += 1 }
            return record
        }
    }

    private mutating func field() throws -> String {
        guard index < bytes.count, bytes[index] == Self.quote else {
            let start = index
            while index < bytes.count, !endsField(at: index) { index += 1 }
            return String(decoding: bytes[start..<index], as: UTF8.self)
        }
        index += 1
        var value: [UInt8] = []
        var start = index
        while index < bytes.count {
            guard bytes[index] == Self.quote else { index += 1; continue }
            let next = index + 1
            if next < bytes.count, bytes[next] == Self.quote {
                value += bytes[start...index]
                index += 2
                start = index
            } else if next == bytes.count || endsField(at: next) {
                value += bytes[start..<index]
                index = next
                return String(decoding: value, as: UTF8.self)
            } else {
                // WHY: Some apps forget to double a quote inside a field. Keeping it loses nothing.
                index += 1
            }
        }
        // WHY: The file was cut off, or everything after a stray quote was swallowed into one field.
        throw ClipTransferError.unknownFormat
    }

    private func endsField(at position: Int) -> Bool {
        let byte = bytes[position]
        if byte == delimiter || byte == Self.lineFeed { return true }
        guard byte == Self.carriageReturn else { return false }
        return endsRecordsWithCR || (position + 1 < bytes.count && bytes[position + 1] == Self.lineFeed)
    }
}
