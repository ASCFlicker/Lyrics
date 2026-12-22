import Foundation
import OSLog
import Security

/// Where a sign-in's tokens are saved: the keychain, or memory in tests.
protocol TokenStorage: Sendable {
    @discardableResult
    func set(_ value: String, forKey key: String) -> Bool
    func string(forKey key: String) -> String?
    func delete(forKey key: String)
    func clearAll()
}

struct KeychainStore: TokenStorage {
    /// The Spotify sign-in.
    static let spotify = KeychainStore(service: "com.lyrics.app.spotify")

    private static let logger = Logger(subsystem: "lyrics.app", category: "Keychain")

    let service: String

    /// Saves `value`, updating the item in place if it's already there. False (and logged) when
    /// the keychain refuses it.
    @discardableResult
    func set(_ value: String, forKey key: String) -> Bool {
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
            Self.logger.error("Couldn't save \(key, privacy: .public): \(status, privacy: .public)")
            return false
        }
        return true
    }

    func string(forKey key: String) -> String? {
        var query = itemQuery(forKey: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func delete(forKey key: String) {
        let status = SecItemDelete(itemQuery(forKey: key) as CFDictionary)
        if status != errSecSuccess, status != errSecItemNotFound {
            Self.logger.error("Couldn't delete \(key, privacy: .public): \(status, privacy: .public)")
        }
    }

    /// Deletes everything saved under `service`. On iOS one delete takes every match; the Mac's
    /// file-based keychain takes one item per call, so this repeats until none is left.
    func clearAll() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        var status = errSecSuccess
        // Far more than the app saves; only there to end the loop whatever the keychain says.
        for _ in 0..<50 where status == errSecSuccess {
            status = SecItemDelete(query as CFDictionary)
        }
        if status != errSecSuccess, status != errSecItemNotFound {
            Self.logger.error("Couldn't clear the keychain: \(status, privacy: .public)")
        }
    }

    private func itemQuery(forKey key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
    }
}
