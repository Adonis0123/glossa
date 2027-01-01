import CommonCrypto
import CryptoKit
import Foundation

// WHY: Layout: magic (11), version (1), PBKDF2 rounds (4, big endian), salt (16), then nonce, ciphertext and tag as AES-GCM combines them.
// The first four are readable without the password and authenticated with it.
enum SealedClips {
    private static let magic = Data("GLOSSACLIPS".utf8)
    private static let version: UInt8 = 1
    private static let saltCount = 16
    private static let headerCount = magic.count + 1 + 4 + saltCount
    // WHY: OWASP's minimum for PBKDF2-HMAC-SHA256.
    private static let rounds: UInt32 = 600_000
    // WHY: The count comes from the file. Without a ceiling, one changed byte could keep a core busy for 20 minutes.
    private static let acceptedRounds: ClosedRange<UInt32> = 1...10_000_000

    static func matches(_ data: Data) -> Bool { data.starts(with: magic) }

    static func seal(_ plain: Data, password: String?) throws -> Data {
        guard let password, !password.isEmpty else { throw ClipTransferError.needsPassword }
        let salt = (0..<saltCount).map { _ in UInt8.random(in: 0...255) }
        let header = magic + [version] + withUnsafeBytes(of: rounds.bigEndian) { Data($0) } + salt
        let box = try AES.GCM.seal(plain, using: key(password, salt: salt, rounds: rounds), authenticating: header)
        guard let sealed = box.combined else { throw ClipTransferError.unknownFormat }
        return header + sealed
    }

    static func open(_ data: Data, password: String?) throws -> Data {
        let header = Array(data.prefix(headerCount))
        if header.count > magic.count, header[magic.count] > version { throw ClipTransferError.newerVersion }
        guard let password, !password.isEmpty else { throw ClipTransferError.needsPassword }
        // WHY: Damage and a wrong password look the same to the cipher, so every failure from here on is one error.
        guard header.count == headerCount, header[magic.count] == version else { throw ClipTransferError.wrongPassword }
        let rounds = header[(magic.count + 1)..<(magic.count + 5)].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        guard acceptedRounds.contains(rounds) else { throw ClipTransferError.wrongPassword }
        do {
            let box = try AES.GCM.SealedBox(combined: data.dropFirst(headerCount))
            return try AES.GCM.open(box, using: key(password, salt: Array(header.suffix(saltCount)), rounds: rounds), authenticating: header)
        } catch {
            throw ClipTransferError.wrongPassword
        }
    }

    private static func key(_ password: String, salt: [UInt8], rounds: UInt32) throws -> SymmetricKey {
        // WHY: One accented letter has two spellings in Unicode, and which one a keyboard types differs between systems.
        let secret = password.precomposedStringWithCanonicalMapping.utf8.map { CChar(bitPattern: $0) }
        var derived = [UInt8](repeating: 0, count: 32)
        let status = CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2), secret, secret.count, salt, salt.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds, &derived, derived.count
        )
        guard status == kCCSuccess else { throw CocoaError(.coderInvalidValue) }
        return SymmetricKey(data: derived)
    }
}
