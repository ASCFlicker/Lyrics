import Foundation

/// "See All" for one type of result: the results for `query` loaded 10 at a time with
/// `offset` as the list scrolls. Starts from the page the overview already has, so opening it
/// costs no request until the user scrolls near the end. One request at a time, like
/// `PagedLoader` (which can't be used here: search pages come wrapped in `{"tracks": …}`).
///
/// It goes in the navigation path (`AppRoute.searchCategory`), so the list is still there,
/// scrolled where it was, on the way back from a page opened from it.
@MainActor
@Observable
final class SearchCategoryLoader {
    let query: String
    let type: SearchType

    private(set) var items: [SearchItem] = []
    private(set) var state = LoadState<Void>.idle
    /// A later page is loading (the first uses `state`).
    private(set) var isLoadingMore = false
    /// Why the list stops short of its end. With every row on the screen there's no scrolling to
    /// ask for the rest, so it takes a tap.
    enum Stop {
        /// The next page failed to load.
        case failed
        /// The last few pages had nothing new.
        case nothingNew
    }

    private(set) var stoppedShort: Stop?
    private(set) var total: Int?
    /// How many pages have come. With each one, rows whose songs' likes couldn't be found out ask again.
    private(set) var pages = 0

    @ObservationIgnored private let api: SpotifyAPI
    /// The list outlives signing in again, but a load doesn't: one started under an earlier
    /// sign-in mustn't ask for its search with the next one's.
    @ObservationIgnored private let currentSignIn: @MainActor () -> Int?
    @ObservationIgnored private var nextOffset: Int? = 0
    @ObservationIgnored private var knownIDs = Set<String>()
    /// Bumped by `reload`, so a page still loading for the old list is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var resumePaging = false

    /// Starts loading more this many rows before the end.
    static let prefetchDistance = 3
    /// Pages in a row with nothing new before waiting for the next scroll.
    static let maxPagesWithoutNew = 4

    init(
        query: String,
        type: SearchType,
        firstPage: SearchPage? = nil,
        api: SpotifyAPI = .shared,
        currentSignIn: (@MainActor () -> Int?)? = nil
    ) {
        self.query = query
        self.type = type
        self.api = api
        self.currentSignIn = currentSignIn ?? { api === SpotifyAPI.shared ? SpotifyAuthService.shared.currentSignIn : nil }
        if let firstPage, firstPage.offset == 0 {
            apply(firstPage, replacing: true)
            state = .loaded(())
        }
    }

    var hasMore: Bool { nextOffset != nil }

    func loadIfNeeded() async {
        if case .idle = state { await reload() }
    }

    /// Loads the first page again, replacing the list.
    func reload() async {
        generation += 1
        let generation = generation
        // A superseded page cannot clear its own flag or append to the refreshed results.
        resumePaging = resumePaging || isLoadingMore
        isLoadingMore = false
        isRefreshing = true
        defer {
            if generation == self.generation {
                isRefreshing = false
                resumePaging = false
            }
        }
        if items.isEmpty { state = .loading }
        do {
            let page = try await fetch(offset: 0, signIn: currentSignIn())
            guard generation == self.generation else { return }
            stoppedShort = nil
            apply(page, replacing: true)
            state = .loaded(())
            // Visible rows may keep their identity across a refresh and never appear again.
            if resumePaging, !Task.isCancelled {
                isRefreshing = false
                resumePaging = false
                await loadMore()
            }
        } catch {
            guard generation == self.generation else { return }
            if error.isCancellation {
                // The page went away. That isn't a failure: the next `loadIfNeeded` starts over.
                if state.isLoading { state = .idle }
                return
            }
            state = .failed(error.localizedDescription)
        }
    }

    /// Loads the next page once `index` is within `prefetchDistance` of the end.
    func loadMore(after index: Int) async {
        guard index >= items.count - Self.prefetchDistance else { return }
        await loadMore()
    }

    /// Loads the next page, and the one after while a page only repeats what's shown: no new
    /// row would appear then to ask for it.
    func loadMore() async {
        if isRefreshing {
            resumePaging = true
            return
        }
        guard hasMore, !isLoadingMore, state.value != nil else { return }
        let generation = generation
        isLoadingMore = true
        stoppedShort = nil
        defer { if generation == self.generation { isLoadingMore = false } }
        let count = items.count
        let signIn = currentSignIn()
        for _ in 0..<Self.maxPagesWithoutNew {
            guard items.count == count, let offset = nextOffset, offset > 0 else { return }
            do {
                let page = try await fetch(offset: offset, signIn: signIn)
                guard generation == self.generation else { return }
                apply(page, replacing: false)
            } catch {
                // Leaves the list as it is; scrolling to the end or Try Again asks again. Also when
                // someone signed in again meanwhile, as rows that showed then didn't ask.
                if generation == self.generation, !error.isCancellation || signIn != currentSignIn() { stoppedShort = .failed }
                return
            }
        }
        if items.count == count, hasMore { stoppedShort = .nothingNew }
    }

    private func fetch(offset: Int, signIn: Int?) async throws -> SearchPage {
        let page = try await SpotifyAPI.$expectedSignIn.withValue(signIn) {
            try await api.search(query, types: [type], offset: offset)[type]
        }
        // The answer can also arrive after someone else signed in.
        guard signIn == currentSignIn() else { throw CancellationError() }
        return page
    }

    private func apply(_ page: SearchPage, replacing: Bool) {
        // Spotify's results can shift between pages (and repeat within one); show each once.
        if replacing { knownIDs.removeAll() }
        let fresh = page.items.filter { knownIDs.insert($0.id).inserted }
        if replacing {
            items = fresh
        } else {
            items.append(contentsOf: fresh)
        }
        total = replacing ? page.total : (page.total ?? total)
        nextOffset = page.nextOffset
        pages += 1
    }
}

// By identity, so the navigation path can hold it.
extension SearchCategoryLoader: Hashable {
    nonisolated static func == (lhs: SearchCategoryLoader, rhs: SearchCategoryLoader) -> Bool {
        lhs === rhs
    }

    nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}
