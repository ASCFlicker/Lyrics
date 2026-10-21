import Foundation
import OSLog
import Security

enum KeychainStore {
    private static let service = "com.lyrics.app.spotify"
    private static let logger = Logger(subsystem: "lyrics.app", category: "Keychain")

    /// Saves `value`, updating the item in place if it's already there. False (and logged) when
    /// the keychain refuses it.
    @discardableResult
    static func set(_ value: String, forKey key: String) -> Bool {
        let data = Data(value.utf8)
        let query = itemQuery(forKey: key)
        let update: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            logger.error("Couldn't save \(key, privacy: .public): \(status, privacy: .public)")
            return false
        }
        return true
    }

    static func string(forKey key: String) -> String? {
        var query = itemQuery(forKey: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(forKey key: String) {
        let status = SecItemDelete(itemQuery(forKey: key) as CFDictionary)
        if status != errSecSuccess, status != errSecItemNotFound {
            logger.error("Couldn't delete \(key, privacy: .public): \(status, privacy: .public)")
        }
    }

    static func clearAll() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess, status != errSecItemNotFound {
            logger.error("Couldn't clear the keychain: \(status, privacy: .public)")
        }
    }

    private static func itemQuery(forKey key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
    }
}
