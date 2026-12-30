import Foundation
import Testing
@testable import Lyrics

/// A history in its own `UserDefaults` suite, so tests don't share or touch the app's.
@MainActor
func makeSearchHistory() -> SearchHistory {
    let suite = "SearchTests.\(UUID().uuidString)"
    return SearchHistory(defaults: UserDefaults(suiteName: suite)!)
}

@MainActor
@Suite("SearchModel")
struct SearchModelTests {
    let spotify = StubSpotify()

    func makeModel(debounce: Duration = .milliseconds(30)) -> SearchModel {
        SearchModel(api: spotify.api, history: makeSearchHistory(), debounce: debounce)
    }

    @Test func interruptedTransportStopsSearchingAndAllowsRetry() async {
        spotify.stub("GET", "search", .failure(.cancelled), .fixture("search_all"))
        let model = makeModel(debounce: .zero)
        model.query = "night"
        await model.waitForSearch()
        #expect(!model.isSearching)
        guard case .failed = model.state else {
            Issue.record("The interrupted query must offer a retry")
            return
        }
        model.retry()
        await model.waitForSearch()
        #expect(model.resultsQuery == "night")
    }

    @Test func typingSendsOneRequestAfterThePause() async throws {
        spotify.stub("GET", "search", fixture: "search_all")
        let model = makeModel()

        model.query = "n"
        model.query = "ni"
        model.query = "nig"
        model.query = "night"
        #expect(model.isSearching)
        await model.waitForSearch()

        let requests = spotify.requests("GET", "search")
        #expect(requests.count == 1)
        #expect(requests.first?.query["q"] == "night")
        #expect(model.resultsQuery == "night")
        #expect(model.state.value?[.track].items.count == 2)
        #expect(!model.isSearching)
    }

    @Test func nothingIsSentBeforeThePauseEnds() async throws {
        spotify.stub("GET", "search", fixture: "search_all")
        let model = makeModel(debounce: .seconds(30))

        model.query = "night"
        try await Task.sleep(for: .milliseconds(50))

        #expect(spotify.requests.isEmpty)
    }

    @Test func clearingTheQueryCancelsAndShowsRecentSearches() async throws {
        spotify.stub("GET", "search", fixture: "search_all")
        let model = makeModel(debounce: .seconds(30))

        model.query = "night"
        model.query = "   "

        #expect(model.trimmedQuery.isEmpty)
        #expect(model.state == .idle)
        #expect(!model.isSearching)
        await model.waitForSearch()
        #expect(spotify.requests.isEmpty)
    }

    @Test func submitSearchesAtOnceAndRemembersTheQuery() async throws {
        spotify.stub("GET", "search", fixture: "search_all")
        let model = makeModel(debounce: .seconds(30))

        model.query = "  night "
        model.submit()
        await model.waitForSearch()

        #expect(spotify.requests("GET", "search").count == 1)
        #expect(model.resultsQuery == "night")
        #expect(model.history.queries == ["night"])

        // Return again on the same results doesn't search again.
        model.submit()
        await model.waitForSearch()
        #expect(spotify.requests("GET", "search").count == 1)
    }

    @Test func submitWhileIdenticalQueryIsInFlightDoesNotSendDuplicate() async throws {
        spotify.stub("GET", "search", fixture: "search_all")
        let model = makeModel(debounce: .seconds(30))

        await spotify.tokens.hold()
        model.query = "night"
        model.submit()
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        model.submit()
        for _ in 0..<5 {
            await Task.yield()
        }
        #expect(await spotify.tokens.waiting == 1)

        await spotify.tokens.releaseAll()
        await model.waitForSearch()

        #expect(spotify.requests("GET", "search").count == 1)
        #expect(model.resultsQuery == "night")
    }

    @Test func whitespaceDoesNotReplaceAnInFlightQuery() async {
        spotify.stub("GET", "search", fixture: "search_all")
        let model = makeModel(debounce: .zero)
        await spotify.tokens.hold()
        model.query = "night"
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        model.query = " night "
        #expect(model.isSearching)
        await spotify.tokens.releaseAll()
        await model.waitForSearch()
        #expect(model.resultsQuery == "night")
        #expect(spotify.requests.count == 1)
    }

    @Test func spacesAtTheEndDontSearchAgain() async throws {
        spotify.stub("GET", "search", fixture: "search_all")
        let model = makeModel()
        model.query = "night"
        await model.waitForSearch()

        model.query = "night "
        await model.waitForSearch()

        #expect(spotify.requests("GET", "search").count == 1)
        #expect(!model.isSearching)
    }

    @Test func noResults() async throws {
        spotify.stub("GET", "search", fixture: "search_empty")
        let model = makeModel()

        model.query = "zzzzqx"
        await model.waitForSearch()

        #expect(model.state.value?.isEmpty == true)
        #expect(model.resultsQuery == "zzzzqx")
    }

    @Test func errorsShowAndTryAgainWorks() async throws {
        spotify.stub("GET", "search", .error(500, message: "Server error"), .fixture("search_all"))
        let model = makeModel()

        model.query = "night"
        await model.waitForSearch()
        guard case .failed(let message) = model.state else {
            Issue.record("Expected a failure, got \(model.state)")
            return
        }
        #expect(message.contains("500"))

        model.retry()
        await model.waitForSearch()
        #expect(model.state.value?.isEmpty == false)
    }

    @Test func rateLimitMessageComesFromTheTransport() async throws {
        spotify.stub("GET", "search", .rateLimited(retryAfter: 9))
        let model = makeModel()

        model.query = "night"
        await model.waitForSearch()

        #expect(model.state == .failed(SpotifyAPIError.rateLimited(seconds: 9).localizedDescription))
    }

    @Test func newResultsReplaceOldOnesWithoutASpinner() async throws {
        spotify.stub("GET", "search", .fixture("search_all"), .fixture("search_empty"))
        let model = makeModel()
        model.query = "night"
        await model.waitForSearch()

        model.query = "nights"
        // The old results stay up while the new search waits.
        #expect(model.state.value?.isEmpty == false)
        await model.waitForSearch()

        #expect(model.resultsQuery == "nights")
        #expect(model.state.value?.isEmpty == true)
    }

    @Test func usingAResultRemembersTheSearch() async throws {
        spotify.stub("GET", "search", fixture: "search_all")
        let model = makeModel()
        model.query = "night"
        await model.waitForSearch()

        model.recordQuery()

        #expect(model.history.queries == ["night"])
    }

    @Test func searchingAgainFromHistory() async throws {
        spotify.stub("GET", "search", fixture: "search_all")
        let model = makeModel(debounce: .seconds(30))
        model.history.add("older")
        model.history.add("night")

        model.searchAgain("older")
        await model.waitForSearch()

        #expect(model.query == "older")
        #expect(spotify.requests.first?.query["q"] == "older")
        #expect(model.history.queries == ["older", "night"])
    }
}

@MainActor
@Suite("SearchHistory")
struct SearchHistoryTests {
    @Test func newestFirstWithoutCaseDuplicates() {
        let history = makeSearchHistory()

        history.add("Daft Punk")
        history.add("  radiohead ")
        history.add("daft punk")
        history.add("")

        #expect(history.queries == ["daft punk", "radiohead"])
    }

    @Test func keepsTheLastTwenty() {
        let history = makeSearchHistory()

        for index in 1...25 {
            history.add("query \(index)")
        }

        #expect(history.queries.count == SearchHistory.limit)
        #expect(history.queries.first == "query 25")
        #expect(history.queries.last == "query 6")
    }

    @Test func savedOnTheDevice() {
        let defaults = UserDefaults(suiteName: "SearchTests.\(UUID().uuidString)")!
        SearchHistory(defaults: defaults).add("night")

        #expect(SearchHistory(defaults: defaults).queries == ["night"])
    }

    @Test func removeAndClear() {
        let defaults = UserDefaults(suiteName: "SearchTests.\(UUID().uuidString)")!
        let history = SearchHistory(defaults: defaults)
        history.add("one")
        history.add("two")
        history.add("three")

        history.remove("two")
        #expect(history.queries == ["three", "one"])

        history.clear()
        #expect(history.queries.isEmpty)
        #expect(SearchHistory(defaults: defaults).queries.isEmpty)
    }
}

@MainActor
@Suite("SearchCategoryLoader")
struct SearchCategoryLoaderTests {
    let spotify = StubSpotify()

    func overviewTracks() async throws -> SearchPage {
        spotify.stub("GET", "search", fixture: "search_all")
        let page = try await spotify.api.search("night")[.track]
        return page
    }

    @Test func refreshForgetsOldIDsAndKeepsServerOffsets() async {
        let song = SearchItem.track(UpNextTests.song("tr11"))
        let first = SearchPage(items: [song, song], offset: 0, limit: 10, total: 25, hasMore: true)
        let loader = SearchCategoryLoader(query: "night", type: .track, firstPage: first, api: spotify.api)
        #expect(loader.items == [song])
        spotify.stub("GET", "search", .fixture("search_all"), .failure(.cancelled), .fixture("search_tracks_page2"))
        await loader.reload()
        await loader.loadMore()
        await loader.loadMore()
        #expect(spotify.requests.map { $0.query["offset"] } == ["0", "10", "10"])
        #expect(loader.items.map(\.id) == ["spotify:track:tr1", "spotify:track:tr9", song.id])
    }

    /// Rows ask again about likes that couldn't be found out with every page, also one with nothing new.
    @Test func everyPageCounts() async throws {
        let first = try await overviewTracks()
        let loader = SearchCategoryLoader(query: "night", type: .track, firstPage: first, api: spotify.api)
        #expect(loader.pages == 1)
        spotify.stub("GET", "search", .failure(.notConnectedToInternet), .fixture("search_tracks_page2"), .fixture("search_all"))
        await loader.loadMore()
        #expect(loader.pages == 1)
        await loader.loadMore()
        #expect(loader.pages == 2)
        let items = loader.items
        await loader.reload()
        #expect(loader.pages == 3)
        #expect(loader.items != items)
    }

    @Test func reloadWhilePagingAllowsFurtherPages() async throws {
        let first = try await overviewTracks()
        let loader = SearchCategoryLoader(query: "night", type: .track, firstPage: first, api: spotify.api)
        await spotify.tokens.hold()
        let more = Task { await loader.loadMore() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        let refresh = Task { await loader.reload() }
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        spotify.stub("GET", "search") { request in
            .fixture(request.query["offset"] == "10" ? "search_tracks_page2" : "search_all")
        }
        await spotify.tokens.releaseAll()
        await more.value
        await refresh.value
        #expect(!loader.isLoadingMore)
        #expect(loader.items.last?.id == "spotify:track:tr11")
    }

    @Test func aVisibleRowCanRequestMoreDuringRefresh() async throws {
        let first = try await overviewTracks()
        let loader = SearchCategoryLoader(query: "night", type: .track, firstPage: first, api: spotify.api)
        spotify.stub("GET", "search", .fixture("search_all"), .fixture("search_tracks_page2"))
        await spotify.tokens.hold()
        let refresh = Task { await loader.reload() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        await loader.loadMore(after: 1)
        await spotify.tokens.releaseAll()
        await refresh.value
        #expect(loader.items.last?.id == "spotify:track:tr11")
    }

    /// Its next page is all repeats, so it goes on to the one after, but by then someone has
    /// signed in again. The list stays, and goes on when it's asked to.
    @Test func aLoadFromBeforeSigningInAgainStopsThere() async {
        var signIn = 0
        let first = SearchPage(
            items: [.track(UpNextTests.song("tr11")), .track(UpNextTests.song("tr1"))],
            offset: 0, limit: 10, total: 25, hasMore: true
        )
        let loader = SearchCategoryLoader(query: "night", type: .track, firstPage: first, api: spotify.api) { signIn }
        spotify.stub("GET", "search", .fixture("search_tracks_page2"), .fixture("search_tracks_last"))
        await spotify.tokens.hold(after: 1)
        let more = Task { await loader.loadMore(after: 1) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        #expect(spotify.requests("GET", "search").count == 1)

        signIn = 1
        await spotify.tokens.switchAccount()
        await spotify.tokens.releaseAll()
        await more.value
        #expect(spotify.requests("GET", "search").count == 1)
        #expect(loader.items.count == 2)
        #expect(loader.stoppedShort == .failed)

        await loader.loadMore()
        #expect(loader.items.last?.id == "spotify:track:tr21")
        #expect(loader.stoppedShort == nil)
    }

    /// Spotify had the request already when someone signed in again, so its answer is for the
    /// account before.
    @Test func anAnswerFromBeforeSigningInAgainIsDropped() async throws {
        @MainActor final class SignIn { var generation = 0 }
        let signIn = SignIn()
        let first = try await overviewTracks()
        let loader = SearchCategoryLoader(query: "night", type: .track, firstPage: first, api: spotify.api) { signIn.generation }
        spotify.stub("GET", "search") { _ in
            DispatchQueue.main.sync { MainActor.assumeIsolated { signIn.generation = 1 } }
            return .fixture("search_tracks_page2")
        }

        await loader.loadMore()

        #expect(loader.items.count == 2)
        #expect(loader.stoppedShort == .failed)
    }

    @Test func startsFromTheOverviewWithoutARequest() async throws {
        let first = try await overviewTracks()
        let before = spotify.requests.count
        let loader = SearchCategoryLoader(query: "night", type: .track, firstPage: first, api: spotify.api)

        await loader.loadIfNeeded()

        #expect(spotify.requests.count == before)
        #expect(loader.items.count == 2)
        #expect(loader.total == 25)
        #expect(loader.hasMore)
    }

    @Test func loadsTenMoreAtATimeNearTheEnd() async throws {
        let first = try await overviewTracks()
        let loader = SearchCategoryLoader(query: "night", type: .track, firstPage: first, api: spotify.api)
        spotify.stub("GET", "search", .fixture("search_tracks_page2"), .fixture("search_tracks_last"))

        await loader.loadMore(after: 1)

        let request = try #require(spotify.requests("GET", "search").last)
        #expect(request.query["type"] == "track")
        #expect(request.query["q"] == "night")
        #expect(request.query["offset"] == "10")
        #expect(request.query["limit"] == "10")
        // tr1 came back again on page 2 and is shown once.
        #expect(loader.items.map(\.id) == ["spotify:track:tr1", "spotify:track:tr9", "spotify:track:tr11"])

        await loader.loadMore(after: 2)
        #expect(spotify.requests("GET", "search").last?.query["offset"] == "20")
        #expect(loader.items.last?.id == "spotify:track:tr21")
        #expect(!loader.hasMore)

        let count = spotify.requests.count
        await loader.loadMore(after: 3)
        #expect(spotify.requests.count == count)
    }

    @Test func doesNotLoadMoreFarFromTheEnd() async throws {
        let first = try await overviewTracks()
        let loader = SearchCategoryLoader(query: "night", type: .track, firstPage: first, api: spotify.api)
        let count = spotify.requests.count

        // Only two rows, so any row is near the end; pretend one much earlier appeared.
        await loader.loadMore(after: -SearchCategoryLoader.prefetchDistance - 1)

        #expect(spotify.requests.count == count)
    }

    @Test func loadsTheFirstPageWhenOpenedWithoutOne() async throws {
        spotify.stub("GET", "search", fixture: "search_all")
        let loader = SearchCategoryLoader(query: "night", type: .artist, api: spotify.api)

        await loader.loadIfNeeded()

        #expect(spotify.requests.first?.query["type"] == "artist")
        #expect(spotify.requests.first?.query["offset"] == "0")
        #expect(loader.items.map(\.title) == ["The Testers"])
        #expect(!loader.hasMore)
    }

    @Test func firstPageFailureShowsTheError() async throws {
        spotify.stub("GET", "search", .error(503, message: "Unavailable"))
        let loader = SearchCategoryLoader(query: "night", type: .album, api: spotify.api)

        await loader.loadIfNeeded()

        guard case .failed(let message) = loader.state else {
            Issue.record("Expected a failure, got \(loader.state)")
            return
        }
        #expect(message.contains("503"))
    }

    /// In a tall window every row is on the screen, so no scrolling asks for the page again.
    @Test func aLaterPageThatFailsIsNotedUntilItLoads() async throws {
        let first = try await overviewTracks()
        let loader = SearchCategoryLoader(query: "night", type: .track, firstPage: first, api: spotify.api)
        spotify.stub("GET", "search", .error(500), .fixture("search_tracks_page2"))

        // The rows ask together as they come up, and only the first one's request goes out.
        await withTaskGroup { group in
            for index in 0..<2 { group.addTask { await loader.loadMore(after: index) } }
        }
        #expect(loader.stoppedShort == .failed)
        #expect(loader.items.count == 2)

        await loader.loadMore()
        #expect(loader.stoppedShort == nil)
        #expect(loader.items.count == 3)
    }

    @Test func pagesWithNothingNewStopWithAWayOn() async throws {
        let first = try await overviewTracks()
        let loader = SearchCategoryLoader(query: "night", type: .track, firstPage: first, api: spotify.api)
        spotify.stub("GET", "search", .fixture("search_all"))

        await loader.loadMore()

        #expect(loader.stoppedShort == .nothingNew)
        #expect(spotify.requests("GET", "search").count == 1 + SearchCategoryLoader.maxPagesWithoutNew)
    }

    @Test func aPageOfRepeatsGoesOnToTheNext() async throws {
        let first = try await overviewTracks()
        let loader = SearchCategoryLoader(query: "night", type: .track, firstPage: first, api: spotify.api)
        // The overview's songs again, then something new.
        spotify.stub("GET", "search", .fixture("search_all"), .fixture("search_tracks_last"))

        await loader.loadMore(after: 1)

        #expect(loader.items.last?.id == "spotify:track:tr21")
    }

    @Test func pagesOfRepeatsDontGoOnForever() async throws {
        let first = try await overviewTracks()
        let loader = SearchCategoryLoader(query: "night", type: .track, firstPage: first, api: spotify.api)
        let before = spotify.requests.count

        await loader.loadMore(after: 1)

        #expect(loader.items.count == 2)
        #expect(spotify.requests.count <= before + SearchCategoryLoader.maxPagesWithoutNew)
        #expect(!loader.isLoadingMore)
    }
}
