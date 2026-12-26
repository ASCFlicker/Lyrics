import Foundation

/// The Search screen's state: the query being typed, and the results for it. Searches wait
/// `debounce` after typing stops, and a new query cancels the search still in flight, so typing
/// a word costs one request rather than one per letter.
@MainActor
@Observable
final class SearchModel {
    /// What's in the search field.
    var query = "" {
        didSet {
            if trimmedQuery != oldValue.trimmingCharacters(in: .whitespacesAndNewlines) { queryChanged() }
        }
    }

    /// The results showing. While a new query loads, the last results stay up rather than
    /// flashing a spinner on every pause in typing.
    private(set) var state = LoadState<SearchResults>.idle
    /// The query `state`'s results are for.
    private(set) var resultsQuery: String?
    /// A search is in flight (or waiting out the debounce).
    private(set) var isSearching = false

    let history: SearchHistory
    @ObservationIgnored let api: SpotifyAPI
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var inFlightQuery: String?
    /// `-DemoSong` launches search made-up songs instead of Spotify (`LibraryDemo.search`).
    @ObservationIgnored private let isDemo: Bool

    init(
        api: SpotifyAPI = .shared,
        history: SearchHistory? = nil,
        debounce: Duration = .milliseconds(300),
        isDemo: Bool? = nil
    ) {
        self.api = api
        self.history = history ?? .shared
        self.debounce = debounce
        #if DEBUG
        self.isDemo = isDemo ?? DemoSong.isActive
        #else
        self.isDemo = isDemo ?? false
        #endif
    }

    /// The query without surrounding spaces; empty means "show recent searches".
    var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Return pressed in the search field: search now (unless these results are already up)
    /// and remember the query.
    func submit() {
        let query = trimmedQuery
        guard !query.isEmpty else { return }
        history.add(query)
        guard resultsQuery != query || state.value == nil else { return }
        // Don't cancel and re-send the exact search already awaiting Spotify.
        guard !(isSearching && inFlightQuery == query) else { return }
        search(query, after: nil)
    }

    /// Searches for a recent search again.
    func searchAgain(_ query: String) {
        self.query = query
        submit()
    }

    /// Try Again after an error.
    func retry() {
        let query = trimmedQuery
        guard !query.isEmpty else { return }
        search(query, after: nil)
    }

    /// The user opened or played a result, so the query was worth remembering.
    func recordQuery() {
        let query = resultsQuery ?? trimmedQuery
        if !query.isEmpty { history.add(query) }
    }

    /// Waits for the search in flight, for tests.
    func waitForSearch() async {
        await task?.value
    }

    private func queryChanged() {
        let query = trimmedQuery
        guard !query.isEmpty else {
            task?.cancel()
            inFlightQuery = nil
            task = nil
            isSearching = false
            state = .idle
            resultsQuery = nil
            return
        }
        // The user returned to the results still on screen.
        if query == resultsQuery, state.value != nil {
            task?.cancel()
            inFlightQuery = nil
            isSearching = false
            return
        }
        search(query, after: debounce)
    }

    private func search(_ query: String, after delay: Duration?) {
        task?.cancel()
        inFlightQuery = nil
        isSearching = true
        task = Task { [weak self] in
            if let delay {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled else { return }
            await self?.load(query)
        }
    }

    private func load(_ query: String) async {
        inFlightQuery = query
        defer { if !Task.isCancelled, inFlightQuery == query { inFlightQuery = nil } }
        if state.value == nil {
            state = .loading
        }
        do {
            let results = try await results(for: query)
            guard !Task.isCancelled else { return }
            state = .loaded(results)
            resultsQuery = query
        } catch {
            // Cancelled because the query changed: the newer search takes over.
            guard !Task.isCancelled else { return }
            if error.isCancellation {
                // The transport stopped independently. No newer task will replace the spinner.
                state = .failed("Search was interrupted. Try again.")
            } else {
                state = .failed(error.localizedDescription)
            }
            resultsQuery = query
        }
        isSearching = false
    }

    private func results(for query: String) async throws -> SearchResults {
        #if DEBUG
        if isDemo { return LibraryDemo.search(query) }
        #endif
        return try await api.search(query)
    }
}
