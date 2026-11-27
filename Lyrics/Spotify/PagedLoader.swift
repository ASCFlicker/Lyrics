import Foundation

/// A Spotify list loaded a page at a time, as the user scrolls: call `loadIfNeeded()` when the
/// list appears and `loadMore(after:)` from each row's `onAppear`. Only one request is ever in
/// flight, and nothing is fetched until it's about to be shown, to stay well under Spotify's
/// app-wide rate limit.
@MainActor
final class PagedLoader<Item: Decodable & Sendable>: ObservableObject {
    @Published private(set) var items: [Item] = []
    @Published private(set) var state = LoadState<Void>.idle
    /// A later page is loading (the first page uses `state`).
    @Published private(set) var isLoadingMore = false
    /// Spotify's count of everything in the list, when it gives one.
    @Published private(set) var total: Int?

    private let api: SpotifyAPI
    private let firstPage: (SpotifyAPI) async throws -> Page<Item>?
    private var lastPage: Page<Item>?
    /// Bumped by `reload`, so a page still loading for the old list is dropped.
    private var generation = 0

    /// Starts loading more this many rows before the end.
    static var prefetchDistance: Int { 5 }

    /// `firstPage` fetches the first page, e.g. `{ try await $0.get("me/playlists", query: …) }`.
    init(api: SpotifyAPI = .shared, firstPage: @escaping (SpotifyAPI) async throws -> Page<Item>?) {
        self.api = api
        self.firstPage = firstPage
    }

    var hasMore: Bool { lastPage?.hasMore ?? false }

    func loadIfNeeded() async {
        if case .idle = state { await reload() }
    }

    /// Loads the first page again, replacing the list (pull to refresh).
    func reload() async {
        generation += 1
        let generation = generation
        // A page still loading for the old list won't clear this itself, and would otherwise
        // stop the new list from ever loading more.
        isLoadingMore = false
        if items.isEmpty { state = .loading }
        do {
            let page = try await firstPage(api)
            guard generation == self.generation else { return }
            lastPage = page
            items = page?.items ?? []
            total = page?.total
            state = .loaded(())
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

    func loadMore() async {
        guard let page = lastPage, page.hasMore, !isLoadingMore else { return }
        let generation = generation
        isLoadingMore = true
        defer { if generation == self.generation { isLoadingMore = false } }
        do {
            guard let next = try await api.nextPage(after: page), generation == self.generation else { return }
            lastPage = next
            items += next.items
            total = next.total ?? total
        } catch {
            // Leaves the list as it is; scrolling to the end tries again.
        }
    }
}
