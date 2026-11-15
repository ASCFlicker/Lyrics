import Foundation

/// Recent searches, newest first, kept on this device only (in `UserDefaults`).
@MainActor
@Observable
final class SearchHistory {
    static let shared = SearchHistory()

    /// How many searches are kept.
    static let limit = 20

    private(set) var queries: [String]

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key: String

    init(defaults: UserDefaults = .standard, key: String = "recentSearches") {
        self.defaults = defaults
        self.key = key
        queries = defaults.stringArray(forKey: key) ?? []
    }

    /// Puts `query` at the top, dropping an older copy that differs only in case and the
    /// oldest searches past `limit`.
    func add(_ query: String) {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        queries.removeAll { $0.caseInsensitiveCompare(query) == .orderedSame }
        queries.insert(query, at: 0)
        if queries.count > Self.limit {
            queries.removeLast(queries.count - Self.limit)
        }
        save()
    }

    func remove(_ query: String) {
        queries.removeAll { $0 == query }
        save()
    }

    func clear() {
        queries = []
        save()
    }

    private func save() {
        defaults.set(queries, forKey: key)
    }
}
