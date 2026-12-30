import Foundation

/// A library list loaded a page at a time, like `PagedLoader`, with what the library needs on
/// top: a custom way to fetch the next page (followed artists come wrapped in an `artists`
/// object, so `SpotifyAPI.nextPage(after:)` can't read them), `loadAll(upTo:)` for sorting a
/// whole list alphabetically, and changes made in this app shown in place, without cutting a
/// long list back to its first page. Only one request is ever in flight.
@MainActor
final class LibraryPager<Item: Decodable & Sendable>: ObservableObject {
    typealias FirstPage = (SpotifyAPI) async throws -> Page<Item>?
    typealias NextPage = (SpotifyAPI, Page<Item>) async throws -> Page<Item>?

    @Published private(set) var items: [Item] = []
    @Published private(set) var state = LoadState<Void>.idle
    /// A later page is loading (the first page uses `state`).
    @Published private(set) var isLoadingMore = false
    /// A later page failed to load, so the list stops short of its end until it's tried again.
    @Published private(set) var loadingMoreFailed = false
    /// Several pages in a row had no new rows to ask for the next one.
    @Published private(set) var loadingMorePaused = false
    /// Spotify's count of everything in the list, when it gives one.
    @Published private(set) var total: Int?

    private let api: SpotifyAPI
    private let firstPage: FirstPage
    private let nextPage: NextPage
    private let itemID: ((Item) -> String)?
    /// IDs of the visible items, empty when this pager allows repeats.
    private var knownIDs = Set<String>()
    private var lastPage: Page<Item>?
    /// Bumped by each load of the first page, so a page still loading for the old list is dropped.
    private var generation = 0
    /// Set by `markStale`, so the next `loadIfNeeded` asks for the list again.
    private var isStale = false
    /// The first page is loading, and what waits for it: a page asked for meanwhile would
    /// follow the old list.
    private var isReloading = false
    /// The first page is loading because the list was out of date.
    private var isReloadingStale = false
    /// A later page was loading when the first page's load stopped it, so it's asked for again:
    /// the rows that wanted it may still be up, and wouldn't.
    private var stoppedLoadingMore = false
    private var reloadWaiters: [CheckedContinuation<Void, Never>] = []
    /// Bumped when a change made here could invalidate an answer on its way.
    private var localChanges = 0
    /// Items removed from further down than the list has loaded that Spotify's count, now or in
    /// the answer on its way, may or may not have included.
    private var uncertainRemovals = 0
    /// In-flight next-page request, shared with `loadAll` if sorting switches mid-page.
    private var moreTask: Task<Bool, Never>?

    /// Starts loading more this many rows before the end.
    static var prefetchDistance: Int { 5 }
    /// Pages in a row with nothing new before waiting for the next scroll.
    static var maxPagesWithoutNew: Int { 4 }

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

    // MARK: Loading

    /// Keep the first occurrence of each row, including when Spotify repeats it on one page.
    private func newItems(_ incoming: [Item]) -> [Item] {
        guard let itemID else { return incoming }
        return incoming.filter { knownIDs.insert(itemID($0)).inserted }
    }

    /// Loads the list if it hasn't been, didn't load last time, or is out of date.
    func loadIfNeeded() async {
        switch state {
        case .idle, .failed, .loading:
            // While it's loading too: whoever asked first may be gone by now (another sort order
            // was picked), and their load ends with them.
            await loadFirstPage(keepingPlace: false)
        case .loaded:
            // It's loading for that already, but maybe only until the one who asked is gone.
            if isReloadingStale { await reloadFinished() }
            if isStale { await loadFirstPage(keepingPlace: true) }
        }
    }

    /// The list changed on Spotify (something was saved): the next `loadIfNeeded` asks for it
    /// again, keeping what's shown until then.
    func markStale() {
        if case .idle = state { return }
        isStale = true
    }

    /// Loads the first page again, replacing the list (pull to refresh). Returns what went
    /// wrong, if anything; a list that had loaded stays up.
    @discardableResult
    func reload() async -> String? {
        await loadFirstPage(keepingPlace: false, retryAfterEdit: true)
    }

    /// `keepingPlace` puts the newest items on top of a longer list instead of replacing it.
    @discardableResult
    private func loadFirstPage(keepingPlace: Bool, retryAfterEdit: Bool = false) async -> String? {
        generation += 1
        let generation = generation
        let wasStale = isStale || isReloadingStale
        let settledRemovals = uncertainRemovals
        let changes = localChanges
        isStale = false
        isReloading = true
        isReloadingStale = wasStale
        defer { if generation == self.generation { reloadEnded() } }
        if moreTask != nil { stoppedLoadingMore = true }
        moreTask?.cancel()
        moreTask = nil
        isLoadingMore = false
        if items.isEmpty { state = .loading }
        do {
            var page = try await firstPage(api)
            guard generation == self.generation else {
                await reloadFinished()
                return nil
            }
            // Keep a removal, insertion or rename made while this answer was on its way.
            // A pull-to-refresh should still pick up other changes. Retry once, leaving
            // any further edits marked stale for the next visit.
            if changes != localChanges, state.value != nil {
                guard retryAfterEdit, !Task.isCancelled else { return nil }
                return await loadFirstPage(keepingPlace: keepingPlace)
            }
            knownIDs.removeAll()
            if let incoming = page?.items { page?.items = newItems(incoming) }
            if keepingPlace, let page, let itemID, let merged = Self.merging(page, into: items, itemID: itemID, totals: (total, page.total), uncertain: uncertainRemovals) {
                knownIDs.formUnion(merged.dropFirst(page.items.count).lazy.map(itemID))
                lastPage = lastPage?.movingNext(by: merged.count - items.count)
                items = merged
            } else {
                lastPage = page
                items = page?.items ?? []
            }
            total = page?.total
            uncertainRemovals -= settledRemovals
            loadingMoreFailed = false
            loadingMorePaused = false
            state = .loaded(())
            return nil
        } catch {
            guard generation == self.generation else {
                await reloadFinished()
                return nil
            }
            if error.isCancellation {
                // Whoever asked went away (another filter was picked, the page closed). That
                // isn't a failure: the next `loadIfNeeded` starts over.
                if state.isLoading { state = .idle }
                isStale = isStale || wasStale
                return nil
            }
            if state.value == nil {
                state = .failed(error.localizedDescription)
            } else {
                // What's shown is still good; the next visit asks again.
                isStale = true
            }
            return error.localizedDescription
        }
    }

    private func reloadEnded() {
        isReloading = false
        isReloadingStale = false
        let waiters = reloadWaiters
        reloadWaiters = []
        for waiter in waiters { waiter.resume() }
        if stoppedLoadingMore {
            stoppedLoadingMore = false
            Task { await loadMore() }
        }
    }

    /// Waits out a load of the first page, and any that replaces it.
    private func reloadFinished() async {
        while isReloading, !Task.isCancelled {
            await withCheckedContinuation { reloadWaiters.append($0) }
        }
    }

    /// Loads the next page once `index` is within `prefetchDistance` of the end.
    func loadMore(after index: Int) async {
        guard index >= items.count - Self.prefetchDistance else { return }
        await reloadFinished()
        // The list may be longer now.
        guard index >= items.count - Self.prefetchDistance else { return }
        await loadMore()
    }

    /// Loads the next page, if there is one and none is loading. If one is already in flight,
    /// or the list itself is, waits for it instead of failing so `loadAll` continues smoothly.
    /// Returns whether it added any.
    @discardableResult
    func loadMore() async -> Bool {
        await reloadFinished()
        guard !Task.isCancelled else { return false }
        if let moreTask {
            return await moreTask.value
        }
        guard hasMore else { return false }
        let generation = generation
        isLoadingMore = true
        loadingMoreFailed = false
        loadingMorePaused = false
        let task = Task<Bool, Never> { [weak self] in
            guard let self else { return false }
            defer {
                if generation == self.generation {
                    self.moreTask = nil
                    self.isLoadingMore = false
                }
            }
            do {
                var pagesWithoutNew = 0
                while let page = self.lastPage, page.hasMore {
                    let changes = self.localChanges
                    let next = try await self.nextPage(self.api, page)
                    guard generation == self.generation else { return false }
                    // Something was put in or taken out meanwhile, so this page may start in the
                    // wrong place: asks again from the right one.
                    guard changes == self.localChanges else { continue }
                    guard let next else { throw SpotifyAPIError.badResponse }
                    self.lastPage = next
                    let count = self.items.count
                    self.items += self.newItems(next.items)
                    self.total = next.total ?? self.total
                    if self.items.count > count { return true }
                    // Only repeats: no new row would show to ask for the page after.
                    pagesWithoutNew += 1
                    guard pagesWithoutNew < Self.maxPagesWithoutNew else {
                        self.loadingMorePaused = next.hasMore
                        return false
                    }
                }
                return false
            } catch {
                // Leaves the list as it is; scrolling to the end or Try Again asks again.
                if generation == self.generation, !error.isCancellation {
                    self.loadingMoreFailed = true
                }
                return false
            }
        }
        moreTask = task
        return await task.value
    }

    /// Loads pages one after another until the list has at least `count` items or ends.
    func loadAll(upTo count: Int) async {
        await reloadFinished()
        guard !Task.isCancelled else { return }
        await loadIfNeeded()
        while !Task.isCancelled {
            // A refresh can replace even a complete list with one that has more pages.
            await reloadFinished()
            guard items.count < count, hasMore else { return }
            let generation = generation
            let addedAny = await loadMore()
            // Loaded again meanwhile: goes on from the new list.
            if !addedAny, generation == self.generation { return }
        }
    }

    // MARK: Changes made here

    /// Takes out what was removed from the library, without asking for the list again. `count`
    /// is how many things were removed: those that aren't here are further down than the list
    /// has loaded, and only change its total.
    func remove(_ count: Int, where isRemoved: (Item) -> Bool) {
        let kept = items.filter { item in
            guard isRemoved(item) else { return true }
            if let itemID { knownIDs.remove(itemID(item)) }
            return false
        }
        let found = items.count - kept.count
        if found > 0 {
            items = kept
            shift(by: -found)
        }
        guard count > found else { return }
        // A page on its way may still have them.
        localChanges += 1
        if isReloading {
            isStale = true
            uncertainRemovals += count - found
        } else if isStale {
            // It gets its total from Spotify soon, and may never have counted these: a song liked
            // and unliked again.
            uncertainRemovals += count - found
        } else if hasMore {
            total = total.map { max(kept.count, $0 - (count - found)) }
        }
    }

    /// Shows an item just added at the top, where Spotify lists the newest.
    func insert(_ item: Item) {
        guard state.value != nil, let itemID else { return markStale() }
        guard knownIDs.insert(itemID(item)).inserted else { return update(item) }
        items.insert(item, at: 0)
        shift(by: 1)
    }

    /// Shows an item's new details, if it's in the list.
    func update(_ item: Item) {
        guard let itemID, let index = items.firstIndex(where: { itemID($0) == itemID(item) }) else { return }
        items[index] = item
        // An answer on its way may still have the old ones.
        if isReloading {
            localChanges += 1
            isStale = true
        }
    }

    private func shift(by count: Int) {
        total = total.map { max(0, $0 + count) }
        lastPage = lastPage?.movingNext(by: count)
        localChanges += 1
        // An answer on its way may be from before the change.
        if isReloading { isStale = true }
    }

    /// `page`, just loaded, followed by the rest of the longer list already loaded, so a list
    /// scrolled far down keeps its place. `nil` when they don't fit together, and the list has
    /// to start over from `page`: nothing in common, or Spotify's counts (`totals`, before and
    /// now) say something else changed further down. `uncertain` items were removed that the
    /// count before may not have had.
    nonisolated static func merging(
        _ page: Page<Item>,
        into items: [Item],
        itemID: ((Item) -> String)?,
        totals: (before: Int?, now: Int?),
        uncertain: Int = 0
    ) -> [Item]? {
        guard let itemID, page.hasMore, items.count > page.items.count else { return nil }
        let new = Set(page.items.map(itemID))
        let places = Dictionary(items.enumerated().map { (itemID($0.element), $0.offset) }, uniquingKeysWith: { first, _ in first })
        // The rest goes on after the last item both have.
        guard let last = page.items.reversed().lazy.compactMap({ places[itemID($0)] }).first else { return nil }
        let rest = items[(last + 1)...].filter { !new.contains(itemID($0)) }
        guard !rest.isEmpty else { return nil }
        let merged = page.items + rest
        let added = merged.count - items.count
        guard let before = totals.before, let now = totals.now, (added - uncertain...added).contains(now - before) else { return nil }
        return merged
    }
}
