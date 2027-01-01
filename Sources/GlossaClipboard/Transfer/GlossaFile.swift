import Foundation
import GlossaCore

struct GlossaFile: Codable {
    // WHY: Tells our file from any other JSON that also has a version, so only a real one can be reported as newer.
    private static let marker = "glossa-clips"

    private enum CodingKeys: String, CodingKey { case format, version }

    let archive: ClipArchive

    init(_ archive: ClipArchive) { self.archive = archive }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard try container.decode(String.self, forKey: .format) == Self.marker else { throw ClipTransferError.unknownFormat }
        // WHY: Checked before the rest, because a later version may hold values this one cannot decode.
        let version = try container.decode(Int.self, forKey: .version)
        guard version <= ClipArchive.currentVersion else { throw ClipTransferError.newerVersion }
        archive = try ClipArchive(from: decoder)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.marker, forKey: .format)
        try archive.encode(to: encoder)
    }

    static func read(_ data: Data) throws -> ClipArchive {
        do {
            return try JSONDecoder().decode(Self.self, from: data).archive
        } catch let error as ClipTransferError {
            throw error
        } catch {
            throw ClipTransferError.unknownFormat
        }
    }

    static func write(_ archive: ClipArchive) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(Self(archive))
    }
}
