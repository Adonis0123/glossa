import Foundation
import Testing
import GlossaCore
@testable import GlossaEngines

struct FileSecretStoreTests {
    private final class CountingSecrets: SecretStoring, @unchecked Sendable {
        var values: [SecretKey: String] = [:]
        var reads = 0
        var fails = false
        func secret(for key: SecretKey) throws -> String? {
            reads += 1
            if fails { throw EngineError.notConfigured("denied") }
            return values[key]
        }
        func setSecret(_ value: String?, for key: SecretKey) throws { values[key] = value }
    }

    private func makeURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("glossa-secrets-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("secrets.json")
    }

    private func permissions(_ url: URL) throws -> Int {
        try (FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    @Test func geminiHasNoLegacyCredentialsToMigrate() throws {
        let url = makeURL()
        let legacy = CountingSecrets()
        legacy.values[.geminiKey] = "legacy"
        let store = FileSecretStore(url: url, legacy: legacy)
        #expect(try store.secret(for: .geminiKey) == nil)
        #expect(legacy.reads == 0)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func storesReadsAndDeletesWithOwnerOnlyPermissions() throws {
        let url = makeURL()
        let store = FileSecretStore(url: url, legacy: nil)
        try store.setSecret("sk-1", for: .apiKey)
        #expect(try store.secret(for: .apiKey) == "sk-1")
        #expect(try FileSecretStore(url: url, legacy: nil).secret(for: .apiKey) == "sk-1")
        #expect(try permissions(url) == 0o600)
        #expect(try permissions(url.deletingLastPathComponent()) == 0o700)
        try store.setSecret(nil, for: .apiKey)
        #expect(try store.secret(for: .apiKey) == nil)
    }

    @Test func movesALegacyValueOverOnceThenNeverAsksAgain() throws {
        let legacy = CountingSecrets()
        legacy.values[.chatGPTTokens] = "{\"t\":1}"
        let url = makeURL()
        let store = FileSecretStore(url: url, legacy: legacy)
        #expect(try store.secret(for: .chatGPTTokens) == "{\"t\":1}")
        #expect(try FileSecretStore(url: url, legacy: legacy).secret(for: .chatGPTTokens) == "{\"t\":1}")
        #expect(try store.secret(for: .apiKey) == nil)
        #expect(try store.secret(for: .apiKey) == nil)
        #expect(legacy.reads == 2) // once per key, never again
    }

    @Test func aDeniedLegacyReadIsNotRetried() throws {
        let legacy = CountingSecrets()
        legacy.fails = true
        let store = FileSecretStore(url: makeURL(), legacy: legacy)
        #expect(try store.secret(for: .apiKey) == nil)
        #expect(try store.secret(for: .apiKey) == nil)
        #expect(legacy.reads == 1)
    }

    @Test func aDeletionIsNotUndoneByTheLegacyCopy() throws {
        let legacy = CountingSecrets()
        legacy.values[.googleCloudKey] = "old"
        let store = FileSecretStore(url: makeURL(), legacy: legacy)
        try store.setSecret(nil, for: .googleCloudKey)
        #expect(try store.secret(for: .googleCloudKey) == nil)
        #expect(legacy.reads == 0)
    }

    @Test func aCorruptFileIsReportedNotSilentlyReplaced() throws {
        let url = makeURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        let store = FileSecretStore(url: url, legacy: nil)
        #expect(throws: EngineError.self) { try store.secret(for: .apiKey) }
        #expect(throws: EngineError.self) { try store.setSecret("x", for: .apiKey) }
    }
}
