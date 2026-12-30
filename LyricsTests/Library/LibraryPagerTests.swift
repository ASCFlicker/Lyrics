import Foundation
import Testing
@testable import Lyrics

@MainActor
@Suite("Library pager")
struct LibraryPagerTests {
    let spotify = StubSpotify()

    func makePager() -> LibraryPager<SavedTrack> {
        LibraryPager(api: spotify.api, itemID: \.track.id) { try await $0.savedTracks() }
    }

    func page(_ range: Range<Int>, of total: Int, hasNext: Bool = true) -> StubResponse {
        .json(LibraryTestData.savedTracksPage(range, total: total, hasNext: hasNext))
    }

    func ids(_ range: Range<Int>) -> [String] { range.map { "t\($0)" } }

    func song(_ index: Int) throws -> SavedTrack {
        let json = LibraryTestData.savedTracksPage(index..<(index + 1), total: 1, hasNext: false)
        return try #require(JSONDecoder().decode(Page<SavedTrack>.self, from: Data(json.utf8)).items.first)
    }

    var offsets: [String?] { spotify.requests("GET", "me/tracks").map { $0.query["offset"] } }

    // MARK: Loading

    @Test func repeatsWithinTheFirstAndLaterPagesAppearOnce() async {
        let pager = LibraryPager<String>(
            itemID: { $0 },
            firstPage: { _ in Page(items: ["a", "a", "b"], next: "next") },
            nextPage: { _, _ in Page(items: ["b", "c", "c"]) }
        )
        await pager.loadAll(upTo: 10)
        #expect(pager.items == ["a", "b", "c"])
    }

    @Test func pagingAfterEditsReflectsOnlyCurrentIDs() async {
        let pager = LibraryPager<String>(
            itemID: { $0 },
            firstPage: { _ in Page(items: ["a", "b"], next: "next") },
            nextPage: { _, _ in Page(items: ["c", "b", "a", "a"]) }
        )
        await pager.loadIfNeeded()
        pager.remove(1) { $0 == "a" }
        pager.insert("c")
        await pager.loadMore()
        #expect(pager.items == ["c", "b", "a"])
    }

    @Test func pagingWithoutAnIDKeepsRepeats() async {
        let pager = LibraryPager<String>(
            firstPage: { _ in Page(items: ["a", "a"], next: "next") },
            nextPage: { _, _ in Page(items: ["a", "b"]) }
        )
        await pager.loadAll(upTo: 10)
        #expect(pager.items == ["a", "a", "a", "b"])
    }

    @Test func failedRefreshKeepsIDsForTheNextPage() async {
        spotify.stub("GET", "me/tracks", page(0..<3, of: 5), .error(500), page(2..<5, of: 5, hasNext: false))
        let pager = makePager()
        await pager.loadIfNeeded()
        let failure = await pager.reload()
        #expect(failure != nil)
        await pager.loadMore()
        #expect(pager.items.map(\.track.id) == ids(0..<5))
    }

    @Test func pagingAfterStaleMergeKeepsTailIDsAndForgetsReplacedRows() async {
        spotify.stub("GET", "me/tracks", page(0..<3, of: 9), page(3..<6, of: 9),
                     page(1..<4, of: 8), page(0..<7, of: 8, hasNext: false))
        let pager = makePager()
        await pager.loadIfNeeded()
        await pager.loadMore()
        pager.markStale()
        await pager.loadIfNeeded()
        #expect(pager.items.map(\.track.id) == ids(1..<6))
        await pager.loadMore()
        #expect(pager.items.map(\.track.id) == ids(1..<6) + ["t0", "t6"])
    }

    @Test func refreshingWithDuplicatesKeepsTheRestOfTheList() async {
        spotify.stub("GET", "me/albums",
                     .json(LibraryTestData.savedAlbumsPage(["a", "b"], hasNext: true)),
                     .json(LibraryTestData.savedAlbumsPage(["c", "d"], hasNext: false)),
                     .json(LibraryTestData.savedAlbumsPage(["a", "a", "b"], hasNext: true)))
        let pager = LibraryPager<SavedAlbum>(api: spotify.api, itemID: \.album.id) { try await $0.savedAlbums() }
        await pager.loadAll(upTo: 10)
        pager.markStale()
        await pager.loadIfNeeded()
        #expect(pager.items.map(\.album.album.name) == ["a", "b", "c", "d"])
        #expect(!pager.hasMore)
    }

    @Test func cancellationKeepsAnInvalidationMadeDuringARefresh() async {
        spotify.stub("GET", "me/tracks", page(1..<3, of: 2, hasNext: false), page(0..<3, of: 3, hasNext: false))
        let pager = makePager()
        await pager.loadIfNeeded()
        await spotify.tokens.hold()
        let refresh = Task { await pager.reload() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        pager.markStale()
        await spotify.tokens.fail(with: CancellationError())
        await spotify.tokens.releaseAll()
        _ = await refresh.value
        await spotify.tokens.fail(with: nil)

        await pager.loadIfNeeded()
        #expect(pager.items.map(\.track.id) == ids(0..<3))
        #expect(offsets.count == 2)
    }

    @Test func loadingAllWaitsEvenWhenTheOldListWasComplete() async {
        spotify.stub("GET", "me/tracks", page(0..<2, of: 2, hasNext: false),
                     page(0..<3, of: 5), page(3..<5, of: 5, hasNext: false))
        let pager = makePager()
        await pager.loadIfNeeded()
        await spotify.tokens.hold()
        let refresh = Task { await pager.reload() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        let all = Task { await pager.loadAll(upTo: 5) }
        for _ in 0..<5 { await Task.yield() }
        await spotify.tokens.releaseAll()
        _ = await refresh.value
        await all.value

        #expect(pager.items.map(\.track.id) == ids(0..<5))
        #expect(offsets == [nil, nil, "3"])
    }

    @Test func aLoadWhoseOwnerWentAwayDoesntHoldUpTheNext() async {
        spotify.stub("GET", "me/tracks", page(0..<3, of: 3, hasNext: false))
        let pager = makePager()
        await spotify.tokens.hold()
        let first = Task { await pager.loadIfNeeded() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        // Another sort order was picked while the list loaded: the old load is cancelled, and
        // the new one starts before that load has ended.
        first.cancel()
        let second = Task { await pager.loadIfNeeded() }
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        await spotify.tokens.releaseAll()
        await first.value
        await second.value

        #expect(pager.items.map(\.track.id) == ids(0..<3))
        #expect(pager.state.value != nil)
    }

    @Test func aPageAskedForDuringARefreshFollowsTheNewList() async {
        spotify.stub("GET", "me/tracks", page(0..<50, of: 120))
        let pager = makePager()
        await pager.loadIfNeeded()
        spotify.stub("GET", "me/tracks", page(0..<50, of: 120), page(50..<100, of: 120))

        await spotify.tokens.hold()
        let refresh = Task { await pager.reload() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        let more = Task { await pager.loadMore(after: 49) }
        for _ in 0..<5 { await Task.yield() }
        #expect(await spotify.tokens.waiting == 1)
        await spotify.tokens.releaseAll()
        _ = await refresh.value
        await more.value

        #expect(pager.items.map(\.track.id) == ids(0..<100))
        #expect(offsets == [nil, nil, "50"])
    }

    @Test func loadingAllWaitsForARefresh() async {
        spotify.stub("GET", "me/tracks", page(0..<50, of: 100))
        let pager = makePager()
        await pager.loadIfNeeded()
        spotify.stub("GET", "me/tracks", page(0..<50, of: 100), page(50..<100, of: 100, hasNext: false))

        await spotify.tokens.hold()
        let refresh = Task { await pager.reload() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        let all = Task { await pager.loadAll(upTo: 1000) }
        for _ in 0..<5 { await Task.yield() }
        await spotify.tokens.releaseAll()
        _ = await refresh.value
        await all.value

        #expect(pager.items.count == 100)
    }

    @Test func aFailedPageIsNotedUntilItLoads() async {
        spotify.stub("GET", "me/tracks", page(0..<50, of: 60), .error(500), page(50..<60, of: 60, hasNext: false))
        let pager = makePager()
        await pager.loadIfNeeded()

        await pager.loadMore()
        #expect(pager.loadingMoreFailed)
        #expect(pager.items.count == 50)

        await pager.loadMore()
        #expect(!pager.loadingMoreFailed)
        #expect(pager.items.count == 60)
    }

    @Test func aCancelledPageIsntAFailure() async {
        spotify.stub("GET", "me/tracks", page(0..<50, of: 60), .failure(.cancelled))
        let pager = makePager()
        await pager.loadIfNeeded()

        await pager.loadMore()

        #expect(!pager.loadingMoreFailed)
    }

    @Test func aPageOfRepeatsGoesOnToTheNext() async {
        spotify.stub("GET", "me/tracks", page(0..<50, of: 100), page(10..<50, of: 100), page(50..<60, of: 100, hasNext: false))
        let pager = makePager()
        await pager.loadIfNeeded()

        let addedAny = await pager.loadMore()

        #expect(addedAny)
        #expect(pager.items.map(\.track.id) == ids(0..<60))
    }

    @Test func tooManyRepeatedPagesOfferAWayToContinue() async {
        spotify.stub("GET", "me/tracks", page(0..<2, of: 3))
        let pager = makePager()
        await pager.loadIfNeeded()
        await pager.loadMore()

        #expect(pager.loadingMorePaused)
        #expect(!pager.loadingMoreFailed)
        #expect(offsets.count == 1 + LibraryPager<SavedTrack>.maxPagesWithoutNew)

        spotify.stub("GET", "me/tracks", page(2..<3, of: 3, hasNext: false))
        await pager.loadMore()
        #expect(!pager.loadingMorePaused)
        #expect(pager.items.map(\.track.id) == ids(0..<3))
    }

    // MARK: Changes made here

    @Test func removingASongMovesWhereTheNextPageStarts() async {
        spotify.stub("GET", "me/tracks", page(0..<50, of: 100), page(50..<100, of: 100, hasNext: false))
        let pager = makePager()
        await pager.loadIfNeeded()

        pager.remove(1) { $0.track.id == "t3" }
        #expect(pager.total == 99)
        await pager.loadMore()

        #expect(offsets == [nil, "49"])
    }

    @Test func aPageOnItsWayDuringARemovalIsAskedForAgain() async {
        spotify.stub("GET", "me/tracks", page(0..<50, of: 100))
        let pager = makePager()
        await pager.loadIfNeeded()
        // Removing a song shifts the rest up: song 50 is then at 49, on no page asked for.
        spotify.stub("GET", "me/tracks", page(51..<100, of: 99, hasNext: false), page(50..<100, of: 99, hasNext: false))

        await spotify.tokens.hold()
        let more = Task { await pager.loadMore() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        pager.remove(1) { $0.track.id == "t0" }
        await spotify.tokens.releaseAll()
        _ = await more.value

        #expect(pager.items.map(\.track.id) == ids(1..<100))
        #expect(offsets == [nil, "50", "49"])
    }

    @Test func aNewSongGoesOnTopOfALongListAndKeepsItsPlace() async {
        spotify.stub("GET", "me/tracks", page(1..<51, of: 119), page(51..<101, of: 119))
        let pager = makePager()
        await pager.loadIfNeeded()
        await pager.loadMore()
        #expect(pager.items.count == 100)
        // Song 0 was just liked.
        spotify.stub("GET", "me/tracks", page(0..<50, of: 120), page(101..<120, of: 120, hasNext: false))

        pager.markStale()
        await pager.loadIfNeeded()

        #expect(pager.items.map(\.track.id) == ids(0..<101))
        #expect(pager.total == 120)
        await pager.loadMore()
        #expect(offsets.last == "102")
    }

    @Test func aListThatChangedElsewhereStartsOver() async {
        spotify.stub("GET", "me/tracks", page(1..<51, of: 119), page(51..<101, of: 119))
        let pager = makePager()
        await pager.loadIfNeeded()
        await pager.loadMore()
        // One more on top, but five fewer in all: something further down is gone.
        spotify.stub("GET", "me/tracks", page(0..<50, of: 114))

        pager.markStale()
        await pager.loadIfNeeded()

        #expect(pager.items.map(\.track.id) == ids(0..<50))
    }

    @Test func pullToRefreshAlwaysStartsOver() async {
        spotify.stub("GET", "me/tracks", page(0..<50, of: 120), page(50..<100, of: 120), page(0..<50, of: 120))
        let pager = makePager()
        await pager.loadIfNeeded()
        await pager.loadMore()

        await pager.reload()

        #expect(pager.items.count == 50)
    }

    @Test func insertingPutsANewItemOnTopOnce() async throws {
        spotify.stub("GET", "me/tracks", page(1..<4, of: 3, hasNext: false))
        let pager = makePager()
        await pager.loadIfNeeded()

        pager.insert(try song(0))
        pager.insert(try song(0))

        #expect(pager.items.map(\.track.id) == ids(0..<4))
        #expect(pager.total == 4)
    }

    @Test func aRemovalDuringARefreshAsksOnceMore() async {
        spotify.stub("GET", "me/tracks", page(0..<3, of: 3, hasNext: false))
        let pager = makePager()
        await pager.loadIfNeeded()
        spotify.stub("GET", "me/tracks", page(0..<3, of: 3, hasNext: false), page(1..<4, of: 3, hasNext: false))
        await spotify.tokens.hold()
        let refresh = Task { await pager.reload() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        pager.remove(1) { $0.track.id == "t0" }
        await spotify.tokens.releaseAll()
        _ = await refresh.value
        // The refresh also discovers t3 without waiting for another visit.
        #expect(pager.items.map(\.track.id) == ids(1..<4))
        await pager.loadIfNeeded()

        #expect(offsets.count == 3)
    }

    /// Unliked from Now Playing, say, before the list got that far down.
    @Test func removingASongFurtherDownChangesTheTotal() async {
        spotify.stub("GET", "me/tracks", page(1..<51, of: 119), page(51..<101, of: 119))
        let pager = makePager()
        await pager.loadIfNeeded()
        await pager.loadMore()

        pager.remove(1) { $0.track.id == "t110" }
        #expect(pager.total == 118)

        // So the next like still fits on top of what's loaded.
        spotify.stub("GET", "me/tracks", page(0..<50, of: 119))
        pager.markStale()
        await pager.loadIfNeeded()
        #expect(pager.items.map(\.track.id) == ids(0..<101))
        #expect(pager.total == 119)
    }

    @Test func aLikeUndoneDuringTheReloadForItAsksOnceMore() async {
        spotify.stub("GET", "me/tracks", page(1..<51, of: 119))
        let pager = makePager()
        await pager.loadIfNeeded()
        // Song 0 is liked, and unliked again while the list is on its way with it on top.
        spotify.stub("GET", "me/tracks", page(0..<50, of: 120), page(1..<51, of: 119))
        pager.markStale()
        await spotify.tokens.hold()
        let reload = Task { await pager.loadIfNeeded() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        pager.remove(1) { $0.track.id == "t0" }
        await spotify.tokens.releaseAll()
        await reload.value
        await pager.loadIfNeeded()

        #expect(pager.items.map(\.track.id) == ids(1..<51))
        #expect(pager.total == 119)
    }

    /// In that order the count comes out the same, though there's a new song at the top.
    @Test func aLikeAndThenAnUnlikeFurtherDownKeepThePlace() async {
        spotify.stub("GET", "me/tracks", page(1..<51, of: 1000), page(51..<101, of: 1000))
        let pager = makePager()
        await pager.loadIfNeeded()
        await pager.loadMore()

        spotify.stub("GET", "me/tracks", page(0..<50, of: 1000))
        pager.markStale()
        pager.remove(1) { $0.track.id == "t500" }
        await pager.loadIfNeeded()
        #expect(pager.items.map(\.track.id) == ids(0..<101))
        #expect(pager.total == 1000)

        // Something else gone further down is still noticed.
        spotify.stub("GET", "me/tracks", page(0..<50, of: 999))
        pager.markStale()
        await pager.loadIfNeeded()
        #expect(pager.items.count == 50)
    }

    /// The answer on its way may be from before the unlike or from after it.
    @Test(arguments: [1001, 1000]) func anUnlikeWhileTheListReloadsKeepsThePlace(answered: Int) async {
        spotify.stub("GET", "me/tracks", page(1..<51, of: 1000), page(51..<101, of: 1000))
        let pager = makePager()
        await pager.loadIfNeeded()
        await pager.loadMore()
        spotify.stub("GET", "me/tracks", page(0..<50, of: answered), page(0..<50, of: 1000))
        pager.markStale()
        await spotify.tokens.hold()
        let reload = Task { await pager.loadIfNeeded() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        pager.remove(1) { $0.track.id == "t500" }
        await spotify.tokens.releaseAll()
        await reload.value
        await pager.loadIfNeeded()

        #expect(pager.items.map(\.track.id) == ids(0..<101))
        #expect(pager.total == 1000)
    }

    @Test func aLikeWhileTheNextPageLoadsGoesOnToThatPage() async {
        spotify.stub("GET", "me/tracks", page(1..<51, of: 200), page(51..<101, of: 200))
        let pager = makePager()
        await pager.loadIfNeeded()
        await pager.loadMore()
        spotify.stub("GET", "me/tracks") { request in
            let page = request.query["offset"] == nil
                ? LibraryTestData.savedTracksPage(0..<50, total: 201, hasNext: true)
                : LibraryTestData.savedTracksPage(101..<151, total: 201, hasNext: true)
            return .json(page)
        }

        await spotify.tokens.hold()
        let more = Task { await pager.loadMore(after: 99) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        pager.markStale()
        let reload = Task { await pager.loadIfNeeded() }
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        await spotify.tokens.releaseAll()
        await reload.value
        await more.value

        // The last rows are on the screen already, and don't ask twice.
        #expect(await waitUntil { pager.items.count == 151 })
        #expect(pager.items.map(\.track.id) == ids(0..<151))
        #expect(offsets.last == "102")
    }

    /// With only the first page loaded, the reload replaces it with rows that are up already.
    @Test func aRefreshWhileTheNextPageLoadsGoesOnToThatPage() async {
        spotify.stub("GET", "me/tracks") { request in
            .json(request.query["offset"] == nil
                ? LibraryTestData.savedTracksPage(0..<50, total: 120, hasNext: true)
                : LibraryTestData.savedTracksPage(50..<100, total: 120, hasNext: true))
        }
        let pager = makePager()
        await pager.loadIfNeeded()

        await spotify.tokens.hold()
        let more = Task { await pager.loadMore(after: 49) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        let reload = Task { await pager.reload() }
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        await spotify.tokens.releaseAll()
        _ = await reload.value
        await more.value

        #expect(await waitUntil { pager.items.count == 100 })
    }

    @Test func aSongRemovedWhileItsPageLoadsDoesntComeBack() async {
        spotify.stub("GET", "me/tracks", page(0..<50, of: 119))
        let pager = makePager()
        await pager.loadIfNeeded()
        spotify.stub("GET", "me/tracks", page(50..<100, of: 119), page(51..<101, of: 118))

        await spotify.tokens.hold()
        let more = Task { await pager.loadMore() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        pager.remove(1) { $0.track.id == "t50" }
        await spotify.tokens.releaseAll()
        _ = await more.value

        #expect(!pager.items.contains { $0.track.id == "t50" })
        #expect(pager.items.count == 100)
        #expect(pager.total == 118)
    }

    @Test func pickingAnotherOrderDuringAReloadStillGetsWhatsNew() async {
        spotify.stub("GET", "me/tracks", page(1..<4, of: 3, hasNext: false))
        let pager = makePager()
        await pager.loadIfNeeded()
        spotify.stub("GET", "me/tracks", page(0..<4, of: 4, hasNext: false))
        pager.markStale()
        await spotify.tokens.hold()
        let recents = Task { await pager.loadIfNeeded() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        recents.cancel()
        let alphabetical = Task { await pager.loadAll(upTo: 1000) }
        for _ in 0..<5 { await Task.yield() }
        await spotify.tokens.releaseAll()
        await recents.value
        await alphabetical.value

        #expect(pager.items.map(\.track.id) == ids(0..<4))
        // Whoever asks while it reloads for someone who stays doesn't ask Spotify twice.
        pager.markStale()
        await spotify.tokens.hold()
        let count = offsets.count
        let first = Task { await pager.loadIfNeeded() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        let second = Task { await pager.loadIfNeeded() }
        for _ in 0..<5 { await Task.yield() }
        await spotify.tokens.releaseAll()
        await first.value
        await second.value
        #expect(offsets.count == count + 1)
    }

    @Test func movingANextLinkKeepsTheRestOfIt() {
        let page = Page<SavedTrack>(items: [], next: "https://api.spotify.com/v1/me/tracks?offset=50&limit=50")
        #expect(page.movingNext(by: -1).next == "https://api.spotify.com/v1/me/tracks?offset=49&limit=50")
        #expect(page.movingNext(by: 0).next == page.next)
        // By cursor: nothing to move.
        let cursor = Page<SavedTrack>(items: [], next: "https://api.spotify.com/v1/me/following?type=artist&after=x")
        #expect(cursor.movingNext(by: 3).next == cursor.next)
    }
}
