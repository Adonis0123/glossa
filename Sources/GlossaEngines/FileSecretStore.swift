import Foundation
import GlossaCore

/// Keeps keys and sign-in tokens in one JSON file only the user can read (folder 0700, file 0600).
///
/// Glossa is signed with a self-signed certificate without a Team ID, so the login Keychain can only trust
/// one build's code hash and asks for the login password after every update. A file avoids that prompt;
/// the owner accepted that any process running as them can read it (2026-11-02).
///
/// The first read of a key moves it over from `legacy` (the old Keychain store), which may prompt one last
/// time; the key is then marked migrated and the Keychain is never asked again, even if that read failed.
public final class FileSecretStore: SecretStoring, @unchecked Sendable {
    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Glossa", isDirectory: true)
            .appendingPathComponent("secrets.json")
    }

    private struct Contents: Codable {
        var secrets: [String: String] = [:]
        /// Keys already looked up in `legacy`.
        var migrated: Set<String> = []
    }

    private let url: URL
    private let legacy: (any SecretStoring)?
    private let lock = NSLock()

    public init(url: URL = FileSecretStore.defaultURL, legacy: (any SecretStoring)? = KeychainStore()) {
        self.url = url
        self.legacy = legacy
    }

    public func secret(for key: SecretKey) throws -> String? {
        try lock.withLock {
            var contents = try load()
            if let value = contents.secrets[key.rawValue] { return value }
            // Gemini was added after migration. A lookup must never trigger a legacy password prompt.
            guard key != .geminiKey, let legacy, !contents.migrated.contains(key.rawValue) else { return nil }
            let value = try? legacy.secret(for: key)
            contents.migrated.insert(key.rawValue)
            if let value { contents.secrets[key.rawValue] = value }
            try save(contents)
            return value
        }
    }

    public func setSecret(_ value: String?, for key: SecretKey) throws {
        try lock.withLock {
            var contents = try load()
            contents.secrets[key.rawValue] = value
            // A newer value, or a deletion, must not be overwritten later by the old Keychain copy.
            contents.migrated.insert(key.rawValue)
            try save(contents)
        }
    }

    private func load() throws -> Contents {
        guard let data = try? Data(contentsOf: url) else { return Contents() }
        do {
            return try JSONDecoder().decode(Contents.self, from: data)
        } catch {
            throw EngineError.notConfigured("Cannot read secrets file (\(url.path)): \(error.localizedDescription)")
        }
    }

    private func save(_ contents: Contents) throws {
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(contents)
            // Write a 0600 temporary file and rename it, so the file is never readable by others or half-written.
            let temporary = folder.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
            guard fm.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            if rename(temporary.path, url.path) != 0 {
                try? fm.removeItem(at: temporary)
                throw CocoaError(.fileWriteUnknown)
            }
        } catch {
            throw EngineError.notConfigured("Cannot write secrets file (\(url.path)): \(error.localizedDescription)")
        }
    }
}
