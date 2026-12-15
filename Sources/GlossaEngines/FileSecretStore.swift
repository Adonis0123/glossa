import Foundation
import GlossaCore

// ADR-0003: File permissions and one-time migration avoid repeated login prompts.
public final class FileSecretStore: SecretStoring, @unchecked Sendable {
    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Glossa", isDirectory: true)
            .appendingPathComponent("secrets.json")
    }

    private struct Contents: Codable {
        var secrets: [String: String] = [:]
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
            // WHY: Gemini never had a legacy entry. Probing for one can trigger a password prompt.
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
            // WHY: An old entry must never resurrect a deleted secret or replace a new one.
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
            // WHY: Create the private file before renaming so readers never see a partial write or broader permissions.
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
