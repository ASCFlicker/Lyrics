import Foundation

/// A library list loaded a page at a time, like `PagedLoader`, with two additions the library
/// needs: a custom way to fetch the next page (followed artists come wrapped in an `artists`
/// object, so `SpotifyAPI.nextPage(after:)` can't read them), and `loadAll(upTo:)` for sorting
/// a whole list alphabetically. Only one request is ever in flight.
@MainActor
final class LibraryPager<Item: Decodable & Sendable>: ObservableObject {
    typealias FirstPage = (SpotifyAPI) async throws -> Page<Item>?
    typealias NextPage = (SpotifyAPI, Page<Item>) async throws -> Page<Item>?

    @Published private(set) var items: [Item] = []
    @Published private(set) var state = LoadState<Void>.idle
    /// A later page is loading (the first page uses `state`).
    @Published private(set) var isLoadingMore = false
    /// Spotify's count of everything in the list, when it gives one.
    @Published private(set) var total: Int?

    private let api: SpotifyAPI
    private let firstPage: FirstPage
    private let nextPage: NextPage
    private let itemID: ((Item) -> String)?
    private var lastPage: Page<Item>?
    /// Bumped by `reload`, so a page still loading for the old list is dropped.
    private var generation = 0
    /// Set by `markStale`, so the next `loadIfNeeded` loads the list again.
    private var isStale = false
    /// In-flight next-page request, shared with `loadAll` if sorting switches mid-page.
    private var moreTask: Task<Bool, Never>?

    /// Starts loading more this many rows before the end.
    static var prefetchDistance: Int { 5 }

    init(
        api: SpotifyAPI = .shared,
        itemID: ((Item) -> String)? = nil,
        firstPage: @escaping FirstPage,
        nextPage: @escaping NextPage = { api, page in try await api.nextPage(after: page) }
    ) {
        self.api = api
        self.itemID = itemID
        self.firstPage = firstPage
        self.nextPage = nextPage
    }

    var hasMore: Bool { lastPage?.hasMore ?? false }

    func loadIfNeeded() async {
        if case .idle = state {
            await reload()
        } else if isStale {
            await reload()
        }
    }

    /// The list changed on Spotify (something was saved or removed): the next `loadIfNeeded`
    /// loads it again, keeping what's shown until then.
    func markStale() {
        if case .idle = state { return }
        isStale = true
    }

    /// Loads the first page again, replacing the list (pull to refresh).
    func reload() async {
        generation += 1
        let generation = generation
        let wasStale = isStale
        isStale = false
        moreTask?.cancel()
        moreTask = nil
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
                // Whoever asked went away (another filter was picked, the page closed). That
                // isn't a failure: the next `loadIfNeeded` starts over.
                if state.isLoading { state = .idle }
                isStale = wasStale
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

    /// Loads the next page, if there is one and none is loading. If one is already in flight,
    /// waits for it instead of failing so `loadAll` continues smoothly. Returns whether it added any.
    @discardableResult
    func loadMore() async -> Bool {
        if let moreTask {
            return await moreTask.value
        }
        guard let page = lastPage, page.hasMore else { return false }
        let generation = generation
        isLoadingMore = true
        let task = Task<Bool, Never> { [weak self] in
            guard let self else { return false }
            defer {
                if generation == self.generation {
                    self.moreTask = nil
                    self.isLoadingMore = false
                }
            }
            do {
                guard let next = try await self.nextPage(self.api, page), generation == self.generation else { return false }
                self.lastPage = next
                if let itemID = self.itemID {
                    let known = Set(self.items.map(itemID))
                    self.items += next.items.filter { !known.contains(itemID($0)) }
                } else {
                    self.items += next.items
                }
                self.total = next.total ?? self.total
                return !next.items.isEmpty
            } catch {
                // Leaves the list as it is; scrolling to the end tries again.
                return false
            }
        }
        moreTask = task
        return await task.value
    }

    /// Loads pages one after another until the list has at least `count` items or ends.
    func loadAll(upTo count: Int) async {
        await loadIfNeeded()
        while items.count < count, hasMore, !Task.isCancelled {
            guard await loadMore() else { return }
        }
    }
}
