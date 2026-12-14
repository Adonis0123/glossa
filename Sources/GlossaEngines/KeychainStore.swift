import Foundation
import Security
import GlossaCore

public struct KeychainStore: SecretStoring {
    public init() {}
    private func query(_ key: SecretKey) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: AppIdentity.bundleID,
         kSecAttrAccount as String: key.rawValue]
    }
    public func secret(for key: SecretKey) throws -> String? {
        var query = query(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw EngineError.notConfigured("Keychain read failed (\(status))")
        }
        return value
    }
    public func setSecret(_ value: String?, for key: SecretKey) throws {
        let query = query(key)
        let status: OSStatus
        if let value {
            let attributes: [String: Any] = [kSecValueData as String: Data(value.utf8)]
            let updated = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if updated == errSecItemNotFound {
                var item = query.merging(attributes) { _, new in new }
                item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                status = SecItemAdd(item as CFDictionary, nil)
            } else { status = updated }
        } else {
            status = SecItemDelete(query as CFDictionary)
        }
        guard status == errSecSuccess || (value == nil && status == errSecItemNotFound) else {
            throw EngineError.notConfigured("Keychain write failed (\(status))")
        }
    }
}
