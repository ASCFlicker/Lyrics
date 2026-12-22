import Foundation
@testable import Lyrics

/// Keeps a sign-in's tokens in memory, so tests stay away from the real one in the keychain.
final class MemoryTokenStorage: TokenStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String]

    init(_ values: [String: String] = [:]) {
        self.values = values
    }

    /// A signed-in session whose access token lasts until `expiresAt`.
    static func signedIn(expiresAt: Date = .distantFuture, scope: String? = nil) -> MemoryTokenStorage {
        var values = [
            "access_token": "saved-token",
            "refresh_token": "saved-refresh",
            "expires_at": String(expiresAt.timeIntervalSince1970)
        ]
        values["scope"] = scope
        return MemoryTokenStorage(values)
    }

    func set(_ value: String, forKey key: String) -> Bool {
        lock.withLock { values[key] = value }
        return true
    }

    func string(forKey key: String) -> String? {
        lock.withLock { values[key] }
    }

    func delete(forKey key: String) {
        lock.withLock { values[key] = nil }
    }

    func clearAll() {
        lock.withLock { values = [:] }
    }
}
