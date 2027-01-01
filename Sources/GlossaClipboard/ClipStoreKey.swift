import Foundation
import Security

// WHY: Where the 32 random bytes that encrypt the store come from. The store knows only this type, so the key can move elsewhere later.
public struct ClipStoreKey: Sendable {
    static let length = 32

    // WHY: Nil means there is no usable key. A key that exists but cannot be read right now throws, so nobody replaces it.
    let load: @Sendable () throws -> Data?
    let create: @Sendable () throws -> Data

    public static func fixed(_ key: Data) -> Self { Self(load: { key }, create: { key }) }

    // WHY: A plain private file beside the database. A backup restored on another Mac opens again, and no login prompt ever appears.
    public static func file(_ url: URL) -> Self {
        Self(load: {
            do {
                let key = try Data(contentsOf: url)
                return key.count == length ? key : nil
            } catch CocoaError.fileReadNoSuchFile {
                return nil
            }
        }, create: {
            var key = Data(count: length)
            let status = key.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, length, $0.baseAddress!) }
            guard status == errSecSuccess else { throw CocoaError(.fileWriteUnknown) }
            let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
            defer { unlink(temporary.path) }
            let file = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
            guard file >= 0 else { throw CocoaError(.fileWriteUnknown) }
            let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
            try handle.write(contentsOf: key)
            // WHY: Losing the key loses the library, so it reaches the disk before anything is encrypted with it.
            try handle.synchronize()
            // WHY: link fails when a key is already there. An existing key is never overwritten.
            guard link(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteFileExists) }
            return key
        })
    }
}
