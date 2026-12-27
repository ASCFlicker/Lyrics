import Foundation
import Testing
@testable import Lyrics

@MainActor
@Suite("Artist page")
struct ArtistPageModelTests {
    let spotify = StubSpotify()

    nonisolated static let emptyPage = StubResponse.json(#"{"items": [], "next": null, "offset": 0, "total": 0}"#)

    func makeModel() -> ArtistPageModel {
        ArtistPageModel(id: "ar1", api: spotify.api, playService: PlayService(api: spotify.api) {})
    }

    /// The artist, not followed, with albums (two pages), a single, no compilations, and one
    /// album it appears on. The sections load in page order, so the responses play in that
    /// order too.
    func stubArtist(following: String = "[false]") {
        spotify.stub("GET", "artists/ar1", fixture: "artist")
        spotify.stub("GET", "me/library/contains", json: following)
        spotify.stub(
            "GET", "artists/ar1/albums",
            .fixture("artist_albums_album"),
            .fixture("artist_albums_single"),
            Self.emptyPage,
            .fixture("artist_albums_appears_on"),
            .fixture("artist_albums_album_page2")
        )
    }

    @Test func loadsTheArtistAndEachSectionInOrder() async {
        stubArtist()
        let model = makeModel()

        await model.load()

        #expect(model.state.value != nil)
        #expect(model.artist?.name == "The Testers")
        let groups = spotify.requests("GET", "artists/ar1/albums").map { $0.query["include_groups"] }
        #expect(groups == ["album", "single", "compilation", "appears_on"])
        #expect(model.albums(in: .album).map(\.id) == ["al1", "al0"])
        #expect(model.albums(in: .single).map(\.id) == ["sg1"])
        #expect(model.albums(in: .appearsOn).map(\.id) == ["cp9"])
        // Empty sections aren't shown.
        #expect(model.visibleGroups == [.album, .single, .appearsOn])
        #expect(!model.isLoadingShelves)
    }

    /// A refresh that fails while the first load is still at the sections.
    @Test func aFailedRefreshDoesntLeaveTheSectionsLoading() async {
        stubArtist()
        spotify.stub("GET", "artists/ar1", .fixture("artist"), .failure(.notConnectedToInternet))
        // The follow check, which the sections wait for, goes through a Spotify of its own.
        let library = StubSpotify()
        library.stub("GET", "me/library/contains", json: "[false]")
        await library.tokens.hold()
        let store = LibraryStore(api: library.api, isDemo: false)
        let model = ArtistPageModel(id: "ar1", api: spotify.api, playService: PlayService(api: spotify.api) {}, store: store, isDemo: false)
        let first = Task { await model.load() }
        #expect(await waitUntil { model.isLoadingShelves })

        let refresh = Task { await model.load() }
        #expect(await waitUntil { spotify.requests("GET", "artists/ar1").count == 2 })
        await library.tokens.releaseAll()
        await first.value
        await refresh.value

        #expect(model.state.value != nil)
        #expect(!model.isLoadingShelves)
        // It doesn't say the artist has none.
        #expect(model.visibleGroups.isEmpty)
        #expect(model.releasesFailed)

        spotify.stub("GET", "artists/ar1", fixture: "artist")
        await model.load()
        #expect(!model.releasesFailed)
        #expect(!model.visibleGroups.isEmpty)
    }

    @Test func sectionsThatAllFailArentMistakenForNoReleases() async {
        stubArtist()
        spotify.stub("GET", "artists/ar1/albums", .error(500))
        let model = makeModel()

        await model.load()

        #expect(model.state.value != nil)
        #expect(model.visibleGroups.isEmpty)
        #expect(model.releasesFailed)
    }

    @Test func neverAsksForTopTracks() async {
        stubArtist()
        let model = makeModel()

        await model.load()

        #expect(!spotify.requests.contains { $0.path.contains("top-tracks") })
    }

    @Test func latestReleaseIsTheNewestAlbumOrSingle() async {
        stubArtist()
        let model = makeModel()

        await model.load()

        #expect(model.latestRelease?.id == "sg1")
    }

    @Test func genresAreCapitalized() async {
        stubArtist()
        let model = makeModel()

        await model.load()

        #expect(model.artist.flatMap(ArtistPageModel.genresText) == "Indie Pop, Dream Pop")
    }

    @Test func aFailedSectionIsLeftOut() async {
        spotify.stub("GET", "artists/ar1", fixture: "artist")
        spotify.stub("GET", "me/library/contains", json: "[false]")
        spotify.stub(
            "GET", "artists/ar1/albums",
            .error(500, message: "Oops"),
            .fixture("artist_albums_single"),
            Self.emptyPage,
            Self.emptyPage
        )
        let model = makeModel()

        await model.load()

        #expect(model.state.value != nil)
        #expect(model.visibleGroups == [.single])
    }

    @Test func aFailedArtistShowsTheError() async {
        spotify.stub("GET", "artists/ar1", .error(404, message: "Non existing id"))
        let model = makeModel()

        await model.load()

        guard case .failed = model.state else {
            Issue.record("Expected a failure, got \(model.state)")
            return
        }
        // Without the artist, the sections aren't fetched.
        #expect(spotify.requests("GET", "artists/ar1/albums").isEmpty)
    }

    @Test func scrollingToTheEndLoadsTheNextPageWithoutRepeats() async {
        stubArtist()
        let model = makeModel()
        await model.load()

        await model.loadMore(.album)

        // "al0" came back on the second page too, and is shown once.
        #expect(model.albums(in: .album).map(\.id) == ["al1", "al0", "alx"])
        #expect(model.shelves[.album]?.hasMore == false)
        let last = spotify.requests("GET", "artists/ar1/albums").last
        #expect(last?.query["offset"] == "10")

        // Nothing more to load.
        let count = spotify.requests.count
        await model.loadMore(.album)
        #expect(spotify.requests.count == count)
    }

    @Test func aRowsNextPageThatFailsSaysSoUntilItsTriedAgain() async {
        stubArtist()
        let model = makeModel()
        await model.load()
        spotify.stub("GET", "artists/ar1/albums", .error(500), .fixture("artist_albums_album_page2"))

        await model.loadMore(.album)
        #expect(model.shelves[.album]?.loadingMoreFailed == true)
        #expect(model.albums(in: .album).map(\.id) == ["al1", "al0"])

        await model.loadMore(.album)
        #expect(model.shelves[.album]?.loadingMoreFailed == false)
        #expect(model.albums(in: .album).map(\.id) == ["al1", "al0", "alx"])
    }

    @Test func repeatedAlbumsWithinPagesAndAnEntireRepeatedPageAreSkipped() async {
        stubArtist()
        spotify.stub("GET", "artists/ar1/albums",
                     .json(#"{"items":[{"id":"a"},{"id":"a"}],"next":"https://api.spotify.com/v1/artists/ar1/albums?offset=2"}"#),
                     Self.emptyPage, Self.emptyPage, Self.emptyPage,
                     .json(#"{"items":[{"id":"a"}],"next":"https://api.spotify.com/v1/artists/ar1/albums?offset=3"}"#),
                     .json(#"{"items":[{"id":"a"},{"id":"b"},{"id":"b"}]}"#))
        let model = makeModel()
        await model.load()
        #expect(model.albums(in: .album).map(\.id) == ["a"])

        await model.loadMore(.album)

        #expect(model.albums(in: .album).map(\.id) == ["a", "b"])
        #expect(model.shelves[.album]?.hasMore == false)
        #expect(model.shelves[.album]?.loadingMoreFailed == false)
    }

    @Test func pagingStartedDuringARefreshCantAppendToAReplacementShelf() async {
        stubArtist()
        let library = StubSpotify()
        library.stub("GET", "me/library/contains", json: "[false]")
        let store = LibraryStore(api: library.api, isDemo: false)
        let model = ArtistPageModel(id: "ar1", api: spotify.api, playService: PlayService(api: spotify.api) {}, store: store)
        await model.load()
        spotify.stub("GET", "artists/ar1/albums") { request in
            if request.query["offset"] == "10" { return .fixture("artist_albums_album_page2") }
            return .json(#"{"items":[{"id":"new"}]}"#)
        }
        // The artist is back, but its old albums row is still on screen.
        await library.tokens.hold()
        let refresh = Task { await model.load() }
        #expect(await waitUntil { model.isLoadingShelves })
        await spotify.tokens.hold()
        let more = Task { await model.loadMore(.album) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        await library.tokens.releaseAll()
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        // The songs come first, then the albums.
        await spotify.tokens.releaseNewest()
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        await spotify.tokens.releaseNewest()
        #expect(await waitUntil { model.albums(in: .album).first?.id == "new" })
        await spotify.tokens.releaseAll()
        await refresh.value
        await more.value

        #expect(model.albums(in: .album).map(\.id) == ["new"])
        #expect(model.shelves[.album]?.isLoadingMore == false)
    }

    @Test func followStateComesFromTheLibrary() async throws {
        stubArtist(following: "[true]")
        let model = makeModel()

        await model.load()

        #expect(model.isFollowing == true)
        let check = try #require(spotify.requests("GET", "me/library/contains").first)
        #expect(check.query["uris"] == "spotify:artist:ar1")
    }

    @Test func followButtonIsHiddenWhenSpotifyWontSay() async {
        stubArtist()
        spotify.stub("GET", "me/library/contains", .error(403, message: "Insufficient client scope"))
        let model = makeModel()

        await model.load()

        #expect(model.isFollowing == nil)
        #expect(model.state.value != nil)
    }

    @Test func followingAndUnfollowing() async {
        stubArtist()
        spotify.stub("PUT", "me/library", .noContent)
        spotify.stub("DELETE", "me/library", .noContent)
        let model = makeModel()
        await model.load()

        await model.toggleFollow()
        #expect(model.isFollowing == true)
        await model.toggleFollow()
        #expect(model.isFollowing == false)

        #expect(spotify.requests("PUT", "me/library").first?.query["uris"] == "spotify:artist:ar1")
        #expect(spotify.requests("DELETE", "me/library").first?.query["uris"] == "spotify:artist:ar1")
        #expect(model.followError == nil)
    }

    @Test func aRefusedFollowIsUndone() async {
        stubArtist()
        spotify.stub("PUT", "me/library", .error(403, message: "Insufficient client scope"))
        let model = makeModel()
        await model.load()

        await model.toggleFollow()

        #expect(model.isFollowing == false)
        #expect(model.followError == "Couldn't follow The Testers")
        #expect(!model.isUpdatingFollow)
    }

    @Test func playAndShufflePlayTheArtistContext() async throws {
        stubArtist()
        spotify.stub("PUT", "me/player/play", .noContent)
        spotify.stub("PUT", "me/player/shuffle", .noContent)
        let model = makeModel()
        await model.load()

        await model.play()
        await model.shuffle()

        let plays = spotify.requests("PUT", "me/player/play").compactMap(\.json)
        #expect(plays.count == 2)
        #expect(plays.allSatisfy { $0["context_uri"] as? String == "spotify:artist:ar1" })
        #expect(spotify.requests("PUT", "me/player/shuffle").count == 1)
    }

    @Test func refreshingDropsStaleLoadMore() async {
        stubArtist()
        let model = makeModel()
        await model.load()

        await spotify.tokens.hold()
        let more = Task { await model.loadMore(.album) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        // Pull to refresh runs before the older loadMore finishes, whose page is out of date.
        spotify.stub(
            "GET", "artists/ar1/albums",
            .fixture("artist_albums_appears_on"),
            .fixture("artist_albums_album"),
            .fixture("artist_albums_single"),
            Self.emptyPage,
            .fixture("artist_albums_appears_on"),
            .fixture("artist_albums_album_page2")
        )
        let refresh = Task { await model.load() }
        #expect(await waitUntil { await spotify.tokens.waiting >= 2 })
        await spotify.tokens.releaseAll()
        await more.value
        await refresh.value

        // The old page isn't added, and the refreshed row goes on by itself.
        #expect(await waitUntil { model.albums(in: .album).map(\.id) == ["al1", "al0", "alx"] })
        #expect(model.shelves[.album]?.isLoadingMore == false)
    }

    @Test func interruptedArtistRetryPreservesEarlierShelfInterruption() async {
        spotify.stub("GET", "artists/ar1", .fixture("artist"), .failure(.cancelled), .fixture("artist"))
        spotify.stub("GET", "me/library/contains", json: "[false]")
        spotify.stub(
            "GET", "artists/ar1/albums",
            .fixture("artist_albums_album"),
            .failure(.cancelled),
            .fixture("artist_albums_album"),
            .fixture("artist_albums_single"),
            Self.emptyPage,
            Self.emptyPage
        )
        let model = makeModel()

        await model.loadIfNeeded()
        #expect(model.visibleGroups == [.album])

        // Cancelled while loading the artist itself on the next visit.
        await model.loadIfNeeded()
        #expect(model.visibleGroups == [.album])

        // Third visit still finishes loading the missing sections.
        await model.loadIfNeeded()
        #expect(model.visibleGroups == [.album, .single])
    }

    /// Left for Now Playing and straight back, while the follow check was still on its way: the
    /// new visit is there before the old load has found out that it's over.
    @Test func comingStraightBackLoadsTheSectionsAgain() async {
        stubArtist()
        let library = StubSpotify()
        library.stub("GET", "me/library/contains", json: "[false]")
        let store = LibraryStore(api: library.api, isDemo: false)
        let model = ArtistPageModel(id: "ar1", api: spotify.api, playService: PlayService(api: spotify.api) {}, store: store)
        await library.tokens.hold()
        let first = Task { await model.loadIfNeeded() }
        #expect(await waitUntil { model.artist != nil })
        // Rather than "No releases to show."
        #expect(model.isLoadingShelves)

        first.cancel()
        let second = Task { await model.loadIfNeeded() }
        #expect(await waitUntil { spotify.requests("GET", "artists/ar1").count == 2 })
        await library.tokens.releaseAll()
        await first.value
        await second.value

        #expect(model.visibleGroups == [.album, .single, .appearsOn])
    }

    @Test func toggleFollowSyncsWithLibraryStore() async {
        stubArtist()
        spotify.stub("PUT", "me/library", .noContent)
        let store = LibraryStore(api: spotify.api, isDemo: false)
        let model = ArtistPageModel(id: "ar1", api: spotify.api, playService: PlayService(api: spotify.api) {}, store: store)
        await model.load()

        await model.toggleFollow()

        #expect(model.isFollowing == true)
        #expect(store.savedState(for: "spotify:artist:ar1") == true)
        #expect(store.revision == 1)
    }

    @Test func refreshThatCantReloadARowStillLoadsTheRestOfIt() async {
        stubArtist()
        let model = makeModel()
        await model.load()

        await spotify.tokens.hold()
        let more = Task { await model.loadMore(.album) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        // Pull to refresh while the albums row loads more, and the row's first page fails.
        spotify.stub(
            "GET", "artists/ar1/albums",
            .fixture("artist_albums_album_page2"),
            .error(500, message: "Down"),
            .fixture("artist_albums_single"),
            Self.emptyPage,
            .fixture("artist_albums_appears_on"),
            .fixture("artist_albums_album_page2")
        )
        let refresh = Task { await model.load() }
        #expect(await waitUntil { await spotify.tokens.waiting >= 2 })
        await spotify.tokens.releaseAll()
        await more.value
        await refresh.value

        // The row the refresh couldn't replace isn't stuck loading: it asks for its page again.
        #expect(await waitUntil { model.albums(in: .album).map(\.id) == ["al1", "al0", "alx"] })
        #expect(model.shelves[.album]?.isLoadingMore == false)
        #expect(spotify.requests("GET", "artists/ar1/albums").count == 10)
    }

    /// The row's last tile is on screen and won't ask again, so the refresh has to.
    @Test(arguments: [true, false]) func aRefreshGoesOnWithARowThatStoppedShort(failed: Bool) async {
        stubArtist()
        let model = makeModel()
        await model.load()
        spotify.stub("GET", "artists/ar1/albums") { request in
            if request.query["include_groups"] == "single" { return .fixture("artist_albums_single") }
            guard request.query["include_groups"] == "album" else { return Self.emptyPage }
            return .fixture(request.query["offset", default: "0"] == "0" ? "artist_albums_album" : "artist_albums_album_page2")
        }
        await spotify.tokens.hold()
        let more = Task { await model.loadMore(.album) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        if failed {
            await spotify.tokens.fail(with: URLError(.notConnectedToInternet))
            await spotify.tokens.releaseAll()
            await more.value
            await spotify.tokens.fail(with: nil)
            #expect(model.shelves[.album]?.loadingMoreFailed == true)
        }

        let refresh = Task { await model.load() }
        if !failed {
            #expect(await waitUntil { await spotify.tokens.waiting >= 2 })
            await spotify.tokens.releaseAll()
        }
        await more.value
        await refresh.value

        #expect(await waitUntil { model.albums(in: .album).map(\.id) == ["al1", "al0", "alx"] })
        #expect(model.shelves[.album]?.loadingMoreFailed == false)
    }

    /// The second refresh takes over from the first, which had already cut the row off.
    @Test func twoRefreshesInARowStillGoOnWithTheRow() async {
        stubArtist()
        let model = makeModel()
        await model.load()
        spotify.stub("GET", "artists/ar1/albums") { request in
            guard request.query["include_groups"] == "album" else { return Self.emptyPage }
            return .fixture(request.query["offset", default: "0"] == "0" ? "artist_albums_album" : "artist_albums_album_page2")
        }
        await spotify.tokens.hold()
        let more = Task { await model.loadMore(.album) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        let first = Task { await model.load() }
        #expect(await waitUntil { await spotify.tokens.waiting >= 2 })
        let second = Task { await model.load() }
        #expect(await waitUntil { await spotify.tokens.waiting >= 3 })
        await spotify.tokens.releaseAll()
        await more.value
        await first.value
        await second.value

        #expect(await waitUntil { model.albums(in: .album).map(\.id) == ["al1", "al0", "alx"] })
        #expect(model.shelves[.album]?.isLoadingMore == false)
    }

    /// The row's next page is asked for, or shown, while the page refreshes. The refresh puts
    /// back the same first page, whose last tile is on screen and won't ask again.
    @Test(arguments: [true, false]) func aRowThatGotLongerDuringARefreshGoesOnAgain(isShown: Bool) async {
        let library = StubSpotify()
        library.stub("GET", "me/library/contains", json: "[false]")
        let store = LibraryStore(api: library.api, isDemo: false)
        let model = ArtistPageModel(id: "ar1", api: spotify.api, playService: PlayService(api: spotify.api) {}, store: store)
        spotify.stub("GET", "artists/ar1", fixture: "artist")
        spotify.stub("GET", "artists/ar1/albums") { request in
            guard request.query["include_groups"] == "album" else { return Self.emptyPage }
            return .fixture(request.query["offset", default: "0"] == "0" ? "artist_albums_album" : "artist_albums_album_page2")
        }
        await model.load()
        // The sections wait for the follow check.
        await library.tokens.hold()
        let refresh = Task { await model.load() }
        #expect(await waitUntil { model.isLoadingShelves })
        if !isShown { await spotify.tokens.hold() }
        let more = Task { await model.loadMore(.album) }
        if isShown {
            await more.value
            #expect(model.albums(in: .album).count == 3)
        } else {
            #expect(await waitUntil { await spotify.tokens.waiting == 1 })
            // Lets the refresh past the page that's still waiting.
            await spotify.tokens.hold(after: 20)
        }
        await library.tokens.releaseAll()
        await refresh.value
        await spotify.tokens.releaseAll()
        await more.value

        #expect(await waitUntil { model.albums(in: .album).map(\.id) == ["al1", "al0", "alx"] })
        #expect(await waitUntil { model.shelves[.album]?.isLoadingMore == false })
    }

    @Test func aRefreshClearsAnOldFollowError() async {
        stubArtist()
        spotify.stub("PUT", "me/library", .error(500))
        let model = makeModel()
        await model.load()
        await model.toggleFollow()
        #expect(model.followError != nil)

        await model.load()

        #expect(model.followError == nil)
    }

    @Test func unfollowingElsewhereShowsHere() async throws {
        stubArtist(following: "[true]")
        spotify.stub("DELETE", "me/library", .noContent)
        let store = LibraryStore(api: spotify.api, isDemo: false)
        let model = ArtistPageModel(id: "ar1", api: spotify.api, playService: PlayService(api: spotify.api) {}, store: store)
        await model.load()
        #expect(model.isFollowing == true)

        try await store.setSaved(false, uris: ["spotify:artist:ar1"])

        #expect(model.isFollowing == false)
    }

    @Test(arguments: [true, false]) func aLateFollowAnswerDoesntUndoATap(followFinishesFirst: Bool) async {
        stubArtist()
        spotify.stub("PUT", "me/library", .noContent)
        let model = makeModel()
        await model.load()

        // Pull to refresh asks again, and Follow is tapped before it answers "no".
        await spotify.tokens.hold()
        let refresh = Task { await model.load() }
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        let follow = Task { await model.toggleFollow() }
        #expect(await waitUntil { await spotify.tokens.waiting == 3 })
        if followFinishesFirst {
            await spotify.tokens.releaseNewest()
            #expect(await waitUntil { !model.isUpdatingFollow })
        }
        await spotify.tokens.releaseAll()
        await refresh.value
        await follow.value

        #expect(model.isFollowing == true)
    }

    @Test func refreshingNoticesAFollowMadeInSpotify() async {
        stubArtist()
        let model = makeModel()
        await model.load()
        #expect(model.isFollowing == false)

        spotify.stub("GET", "me/library/contains", json: "[true]")
        await model.load()

        #expect(model.isFollowing == true)
    }

    @Test func anOldArtistPageDoesntRepopulateTheLibraryAfterSignOut() async {
        stubArtist(following: "[true]")
        let store = LibraryStore(api: spotify.api, isDemo: false)
        let model = ArtistPageModel(id: "ar1", api: spotify.api, playService: PlayService(api: spotify.api) {}, store: store)
        await model.load()
        #expect(model.isFollowing == true)

        store.clear()
        await model.toggleFollow()
        for _ in 0..<5 { await Task.yield() }

        #expect(model.isFollowing == nil)
        #expect(store.savedStates.isEmpty)
        #expect(spotify.requests("GET", "me/library/contains").count == 1)
        #expect(spotify.requests("DELETE", "me/library").isEmpty)
    }

    @Test func theFollowButtonStaysWhenTheStoreLetsItsAnswerGo() async {
        stubArtist(following: "[true]")
        let store = LibraryStore(api: spotify.api, isDemo: false)
        let model = ArtistPageModel(id: "ar1", api: spotify.api, playService: PlayService(api: spotify.api) {}, store: store)
        await model.load()

        store.remember((0..<LibraryStore.cacheLimit).map { "spotify:track:\($0)" }, saved: false)

        #expect(model.isFollowing == true)
        // And it's asked about again.
        #expect(await waitUntil { store.savedState(for: "spotify:artist:ar1") == true })
        #expect(spotify.requests("GET", "me/library/contains").count == 2)
    }

    @Test func theDemoArtistNeverCallsSpotify() async throws {
        let model = ArtistPageModel(id: "demo-ar1", api: spotify.api, playService: PlayService(api: spotify.api) {}, isDemo: true)

        await model.loadIfNeeded()

        #expect(model.artist?.name == "The Testers")
        #expect(model.albums(in: .album).map(\.id) == ["demo-al1"])
        #expect(await waitUntil { model.isFollowing == true })
        await model.toggleFollow()
        #expect(model.isFollowing == false)
        #expect(spotify.requests.isEmpty)
    }
}
