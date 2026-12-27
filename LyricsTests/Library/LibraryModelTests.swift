import Foundation
import Testing
@testable import Lyrics

@MainActor
@Suite("Library model")
struct LibraryModelTests {
    let spotify = StubSpotify()

    func makeModel() -> (LibraryModel, LibraryStore) {
        let store = LibraryStore(api: spotify.api, isDemo: false)
        let playService = PlayService(api: spotify.api) {}
        let model = LibraryModel(
            api: spotify.api,
            playService: playService,
            store: store,
            playlistService: spotify.playlistService(),
            isDemo: false
        )
        return (model, store)
    }

    func isIdle(_ state: LoadState<Void>) -> Bool {
        if case .idle = state { return true }
        return false
    }

    // MARK: Loading

    @Test func loadsOnlyTheSectionShowing() async {
        spotify.stub("GET", "me/albums", fixture: "saved_albums")
        let (model, _) = makeModel()

        await model.load(.albums, sort: .recents)

        #expect(model.albums.items.map(\.album.id) == ["al2"])
        #expect(spotify.requests.map(\.path) == ["me/albums"])
        #expect(isIdle(model.playlists.state))
    }

    @Test func followedArtistsPageThroughTheirCursor() async {
        spotify.stub("GET", "me/following", fixture: "followed_artists")
        let (model, _) = makeModel()
        await model.load(.artists, sort: .recents)
        spotify.stub("GET", "me/following", fixture: "followed_artists_page2")

        await model.artists.loadMore(after: 0)

        #expect(model.artists.items.map(\.id) == ["ar1", "ar2"])
        #expect(!model.artists.hasMore)
    }

    @Test func podcastsLoad() async {
        spotify.stub("GET", "me/shows", fixture: "saved_shows")
        let (model, _) = makeModel()

        await model.load(.podcasts, sort: .recents)

        #expect(model.shows.items.map(\.show.name) == ["Songwriters Talk", "A Lyric a Day"])
    }

    @Test func alphabeticalOrderLoadsTheWholeList() async {
        spotify.stub(
            "GET", "me/albums",
            .json(LibraryTestData.savedAlbumsPage(["beta", "Alpha"], hasNext: true)),
            .json(LibraryTestData.savedAlbumsPage(["gamma"], hasNext: false))
        )
        let (model, _) = makeModel()

        await model.load(.albums, sort: .alphabetical)

        #expect(spotify.requests.count == 2)
        let sorted = LibraryModel.sorted(model.albums.items, by: .alphabetical) { $0.album.album.name }
        #expect(sorted.map(\.album.album.name) == ["Alpha", "beta", "gamma"])
    }

    @Test func pullToRefreshReloadsTheSectionAndTheShelf() async {
        spotify.stub("GET", "me/playlists", fixture: "playlists_page")
        spotify.stub("GET", "me/player/recently-played", fixture: "recently_played")
        let (model, _) = makeModel()
        await model.load(.playlists, sort: .recents)

        await model.refresh(.playlists, sort: .recents)

        #expect(spotify.requests("GET", "me/playlists").count == 2)
        #expect(spotify.requests("GET", "me/player/recently-played").count == 1)
        #expect(model.recentlyPlayed.value?.isEmpty == false)
    }

    @Test func savingAnAlbumReloadsOnlyTheAlbumsWhenNextShown() async throws {
        spotify.stub("GET", "me/albums", fixture: "saved_albums")
        spotify.stub("GET", "me/tracks", fixture: "saved_tracks")
        spotify.stub("PUT", "me/library", .noContent)
        let (model, store) = makeModel()
        await model.load(.albums, sort: .recents)
        await model.load(.albums, sort: .recents)
        await model.likedSongs.loadIfNeeded()
        #expect(spotify.requests("GET", "me/albums").count == 1)

        try await store.setSaved(true, uris: ["spotify:album:new"])
        await model.load(.albums, sort: .recents)
        await model.likedSongs.loadIfNeeded()

        #expect(spotify.requests("GET", "me/albums").count == 2)
        #expect(spotify.requests("GET", "me/tracks").count == 1)
        // Lists never shown stay unloaded.
        #expect(isIdle(model.playlists.state))
    }

    @Test func removingAnAlbumTakesItOutWithoutAskingAgain() async throws {
        spotify.stub("GET", "me/albums", .json(LibraryTestData.savedAlbumsPage(["Alpha", "Beta", "Gamma"], hasNext: false)))
        spotify.stub("DELETE", "me/library", .noContent)
        let (model, store) = makeModel()
        await model.load(.albums, sort: .recents)

        try await store.setSaved(false, uris: ["spotify:album:al-Beta"])
        await model.load(.albums, sort: .recents)

        #expect(model.albums.items.map(\.album.album.name) == ["Alpha", "Gamma"])
        #expect(model.albums.total == 2)
        #expect(spotify.requests("GET", "me/albums").count == 1)
    }

    @Test func aRefusedRemovalLeavesTheList() async {
        spotify.stub("GET", "me/albums", .json(LibraryTestData.savedAlbumsPage(["Alpha", "Beta"], hasNext: false)))
        spotify.stub("DELETE", "me/library", .error(500))
        let (model, _) = makeModel()
        await model.load(.albums, sort: .recents)

        await model.remove(uri: "spotify:album:al-Beta")

        #expect(model.albums.items.count == 2)
        #expect(model.message != nil)
    }

    @Test func playlistsMadeAndRenamedHereShowInTheList() async throws {
        spotify.stub("GET", "me/playlists", fixture: "playlists_page")
        let service = spotify.playlistService()
        let model = LibraryModel(
            api: spotify.api,
            playService: PlayService(api: spotify.api) {},
            store: LibraryStore(api: spotify.api, isDemo: false),
            playlistService: service,
            isDemo: false
        )
        await model.load(.playlists, sort: .recents)
        var renamed = try #require(model.playlists.items.last)
        var created = renamed
        created.id = "new"
        created.name = "Brand New"
        renamed.name = "Renamed"

        service.updates.send(.created(created))
        service.updates.send(.changed(renamed))

        #expect(model.playlists.items.map(\.id) == ["new", "pl1", "pl2"])
        #expect(model.playlists.items.last?.name == "Renamed")
        #expect(spotify.requests("GET", "me/playlists").count == 1)
    }

    @Test func aFailedRefreshKeepsTheListAndSaysWhy() async {
        spotify.stub("GET", "me/albums", .fixture("saved_albums"), .error(500, message: "Oops"), .fixture("saved_albums"))
        spotify.stub("GET", "me/player/recently-played", .fixture("recently_played"), .error(500, message: "Oops"))
        let (model, _) = makeModel()
        await model.load(.albums, sort: .recents)
        await model.loadRecentlyPlayedIfNeeded()

        await model.refresh(.albums, sort: .recents)

        #expect(model.albums.items.map(\.album.id) == ["al2"])
        #expect(model.albums.state.value != nil)
        #expect(model.message?.contains("500") == true)
        #expect(model.recentlyPlayed.value?.isEmpty == false)

        // The next visit asks again.
        await model.load(.albums, sort: .recents)
        #expect(spotify.requests("GET", "me/albums").count == 3)
    }

    @Test func aFailedLikedSongsRefreshKeepsTheSongs() async {
        spotify.stub("GET", "me/tracks", .fixture("saved_tracks"), .error(500, message: "Oops"))
        let (model, _) = makeModel()
        await model.likedSongs.loadIfNeeded()

        await model.refreshLikedSongs()

        #expect(!model.likedSongs.items.isEmpty)
        #expect(model.likedSongs.state.value != nil)
        #expect(model.message?.contains("500") == true)
    }

    @Test func tryAgainLoadsTheListAndTheShelf() async {
        spotify.stub("GET", "me/albums", .error(500), .fixture("saved_albums"))
        spotify.stub("GET", "me/player/recently-played", .error(500), .fixture("recently_played"))
        let (model, _) = makeModel()
        await model.load(.albums, sort: .recents)
        await model.loadRecentlyPlayedIfNeeded()

        await model.retry(.albums, sort: .recents)

        #expect(model.albums.items.count == 1)
        #expect(model.recentlyPlayed.value?.isEmpty == false)
    }

    @Test func tryAgainGoesOnWithAnAlphabeticalListThatStoppedShort() async {
        spotify.stub(
            "GET", "me/albums",
            .json(LibraryTestData.savedAlbumsPage(["Beta"], hasNext: true)),
            .error(500),
            .json(LibraryTestData.savedAlbumsPage(["Alpha"], hasNext: false))
        )
        let (model, _) = makeModel()
        await model.load(.albums, sort: .alphabetical)
        #expect(model.albums.loadingMoreFailed)
        #expect(model.albums.items.count == 1)

        await model.retry(.albums, sort: .alphabetical)

        #expect(model.albums.items.count == 2)
        #expect(!model.albums.loadingMoreFailed)
        #expect(spotify.requests("GET", "me/albums").count == 3)
    }

    /// The list is out of date and stopped short. Try Again refreshes it, and goes on.
    @Test func tryAgainGoesOnAfterAStaleListIsRefreshed() async {
        spotify.stub(
            "GET", "me/albums",
            .json(LibraryTestData.savedAlbumsPage(["a", "b"], hasNext: true)),
            .error(500),
            .error(500),
            .json(LibraryTestData.savedAlbumsPage(["a", "b"], hasNext: true)),
            .json(LibraryTestData.savedAlbumsPage(["c"], hasNext: false))
        )
        let (model, _) = makeModel()
        await model.load(.albums, sort: .recents)
        // A refresh that fails leaves the list out of date.
        await model.refresh(.albums, sort: .recents)
        await model.albums.loadMore()
        #expect(model.albums.loadingMoreFailed)

        await model.retry(.albums, sort: .recents)

        #expect(model.albums.items.map(\.album.id) == ["al-a", "al-b", "al-c"])
        #expect(!model.albums.loadingMoreFailed)
    }

    @Test func likedSongsTellTheStoreTheyreSaved() async {
        spotify.stub("GET", "me/tracks", fixture: "saved_tracks")
        let (model, store) = makeModel()

        await model.likedSongs.loadIfNeeded()

        #expect(store.savedState(for: "spotify:track:tr2") == true)
    }

    @Test func removingFromTheLibraryUsesTheStore() async {
        spotify.stub("DELETE", "me/library", .json("", status: 200))
        let (model, store) = makeModel()

        await model.remove(uri: "spotify:album:al2")

        #expect(spotify.requests("DELETE", "me/library").first?.query["uris"] == "spotify:album:al2")
        #expect(store.revision == 1)
        #expect(model.message == nil)
    }

    @Test func aFailedRemovalShowsAMessage() async {
        spotify.stub("DELETE", "me/library", .error(403, message: "Forbidden"))
        let (model, _) = makeModel()

        await model.remove(uri: "spotify:album:al2")

        #expect(model.message?.contains("403") == true)
    }

    // MARK: Liked Songs playback

    @Test func tappingALikedSongPlaysTheLoadedSongsFromIt() async throws {
        spotify.stub("GET", "me/tracks", .json(LibraryTestData.savedTracksPage(0..<50, total: 50, hasNext: false)))
        spotify.stub("PUT", "me/player/play", .noContent)
        let (model, _) = makeModel()
        await model.likedSongs.loadIfNeeded()

        await model.playLikedSong(at: 7)

        let json = try #require(spotify.requests("PUT", "me/player/play").first?.json)
        #expect((json["uris"] as? [String])?.count == 50)
        #expect((json["offset"] as? [String: Int]) == ["position": 7])
        #expect(json["context_uri"] == nil)
    }

    @Test func playLoadsAFullWindowFirst() async throws {
        spotify.stub(
            "GET", "me/tracks",
            .json(LibraryTestData.savedTracksPage(0..<50, total: 300, hasNext: true)),
            .json(LibraryTestData.savedTracksPage(50..<100, total: 300, hasNext: true)),
            .json(LibraryTestData.savedTracksPage(100..<150, total: 300, hasNext: true))
        )
        spotify.stub("PUT", "me/player/play", .noContent)
        let (model, _) = makeModel()
        await model.likedSongs.loadIfNeeded()

        await model.playLikedSongs()

        // Two pages give the 100 songs one play call can take; no more are fetched.
        #expect(spotify.requests("GET", "me/tracks").count == 2)
        let json = try #require(spotify.requests("PUT", "me/player/play").first?.json)
        let uris = try #require(json["uris"] as? [String])
        #expect(uris.count == LibraryModel.playWindow)
        #expect(uris.first == LibraryTestData.trackURI(0))
        #expect((json["offset"] as? [String: Int]) == ["position": 0])
    }

    @Test func shuffleTurnsShuffleOnAndPlaysARandomWindow() async throws {
        spotify.stub(
            "GET", "me/tracks",
            .json(LibraryTestData.savedTracksPage(0..<50, total: 120, hasNext: true)),
            .json(LibraryTestData.savedTracksPage(50..<100, total: 120, hasNext: true)),
            .json(LibraryTestData.savedTracksPage(100..<120, total: 120, hasNext: false))
        )
        spotify.stub("PUT", "me/player/shuffle", .noContent)
        spotify.stub("PUT", "me/player/play", .noContent)
        let (model, _) = makeModel()

        await model.shuffleLikedSongs()

        #expect(spotify.requests("GET", "me/tracks").count == 3)
        #expect(spotify.requests("PUT", "me/player/shuffle").first?.query["state"] == "true")
        let json = try #require(spotify.requests("PUT", "me/player/play").first?.json)
        let uris = try #require(json["uris"] as? [String])
        #expect(uris.count == LibraryModel.playWindow)
        #expect(Set(uris).count == uris.count)
        let all = Set((0..<120).map(LibraryTestData.trackURI))
        #expect(Set(uris).isSubset(of: all))
    }

    /// The songs already loaded are the last account's, which the next one didn't ask for.
    @Test(arguments: [true, false])
    func likedSongsStillLoadingDontPlayInTheNextAccount(shuffled: Bool) async {
        spotify.stub(
            "GET", "me/tracks",
            .json(LibraryTestData.savedTracksPage(0..<50, total: 100, hasNext: true)),
            .json(LibraryTestData.savedTracksPage(50..<100, total: 100, hasNext: false))
        )
        spotify.stub("PUT", "me/player/shuffle", .noContent)
        spotify.stub("PUT", "me/player/play", .noContent)
        let (model, store) = makeModel()
        await model.likedSongs.loadIfNeeded()
        await spotify.tokens.hold()
        let play = Task { shuffled ? await model.shuffleLikedSongs() : await model.playLikedSongs() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        store.clear()
        await spotify.tokens.releaseAll()
        await play.value

        #expect(spotify.requests.allSatisfy { $0.method == "GET" })
    }

    @Test(arguments: [true, false])
    func aSongPickedWhileLikedSongsLoadIsTheOneThatPlays(shuffled: Bool) async throws {
        spotify.stub(
            "GET", "me/tracks",
            .json(LibraryTestData.savedTracksPage(0..<50, total: 100, hasNext: true)),
            .json(LibraryTestData.savedTracksPage(50..<100, total: 100, hasNext: false))
        )
        spotify.stub("PUT", "me/player/shuffle", .noContent)
        spotify.stub("PUT", "me/player/play", .noContent)
        let (model, _) = makeModel()
        await model.likedSongs.loadIfNeeded()
        await spotify.tokens.hold()
        let all = Task { shuffled ? await model.shuffleLikedSongs() : await model.playLikedSongs() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        let one = Task { await model.playLikedSong(at: 3) }
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        await spotify.tokens.releaseAll()
        await all.value
        await one.value

        let played = spotify.requests("PUT", "me/player/play")
        #expect(played.count == 1)
        #expect((played.first?.json?["offset"] as? [String: Int]) == ["position": 3])
    }

    @Test func emptyLikedSongsPlayNothing() async {
        spotify.stub("GET", "me/tracks", json: #"{"items": [], "total": 0}"#)
        let (model, _) = makeModel()

        await model.playLikedSongs()

        #expect(spotify.requests("PUT", "me/player/play").isEmpty)
    }

    // MARK: Recently played

    @Test func anOlderResponseCantClearARefreshedShelf() async {
        spotify.stub("GET", "me/player/recently-played", .fixture("recently_played"), .json(#"{"items":[]}"#))
        let (model, _) = makeModel()
        await spotify.tokens.hold()
        let initial = Task { await model.loadRecentlyPlayedIfNeeded() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        let refresh = Task { await model.reloadRecentlyPlayed() }
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        await spotify.tokens.releaseNewest()
        #expect(await waitUntil { model.recentlyPlayed.value?.count == 3 })
        await spotify.tokens.releaseAll()
        await refresh.value
        await initial.value

        #expect(model.recentlyPlayed.value?.map(\.track.id) == ["tr1", "tr2", "tr3"])
    }

    /// The refresh fails, then the load it overtook answers.
    @Test func aFailedRefreshDoesntThrowAwayTheShelfOnItsWay() async {
        spotify.stub("GET", "me/player/recently-played", .error(500), .fixture("recently_played"))
        let (model, _) = makeModel()
        await spotify.tokens.hold()
        let initial = Task { await model.loadRecentlyPlayedIfNeeded() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        let refresh = Task { await model.reloadRecentlyPlayed() }
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        await spotify.tokens.releaseNewest()
        await refresh.value
        await spotify.tokens.releaseAll()
        await initial.value

        #expect(model.recentlyPlayed.value?.count == 3)
    }

    @Test func recentlyPlayedKeepsTheNewestPlayOfEachSong() async {
        spotify.stub("GET", "me/player/recently-played", fixture: "recently_played")
        let (model, _) = makeModel()

        await model.loadRecentlyPlayedIfNeeded()
        await model.loadRecentlyPlayedIfNeeded()

        let items = model.recentlyPlayed.value ?? []
        #expect(items.map(\.track.id) == ["tr1", "tr2", "tr3"])
        // The newest play of tr1 was from its album.
        #expect(items[0].context?.type == "album")
        #expect(spotify.requests.count == 1)
    }

    @Test func recentlyPlayedIsCapped() {
        let items = (0..<30).map { index in
            PlayHistoryItem(track: Track(id: "t\(index)", name: "Song", durationMs: 1, artists: [], album: Album(name: "", images: [])))
        }

        #expect(LibraryModel.recentSongs(from: items).count == LibraryModel.recentlyPlayedCount)
    }

    @Test func aRecentSongReplaysWhereItWasPlayedFrom() async throws {
        spotify.stub("GET", "me/player/recently-played", fixture: "recently_played")
        spotify.stub("PUT", "me/player/play", .noContent)
        let (model, _) = makeModel()
        await model.loadRecentlyPlayedIfNeeded()
        let items = try #require(model.recentlyPlayed.value)

        // From its album, at that song.
        #expect(items[0].replay == .context(uri: "spotify:album:al1", offset: .uri("spotify:track:tr1")))
        // An artist context can't start at a song, so the song plays alone.
        #expect(items[1].replay == .tracks(["spotify:track:tr2"]))
        // From a playlist, at that song.
        #expect(items[2].replay == .context(uri: "spotify:playlist:pl1", offset: .uri("spotify:track:tr3")))

        await model.play(items[0].replay)
        let json = try #require(spotify.requests("PUT", "me/player/play").first?.json)
        #expect(json["context_uri"] as? String == "spotify:album:al1")
        #expect((json["offset"] as? [String: String]) == ["uri": "spotify:track:tr1"])
    }

    @Test func aFailedShelfLoadIsRemembered() async {
        spotify.stub("GET", "me/player/recently-played", .error(403, message: "Insufficient client scope"))
        let (model, _) = makeModel()

        await model.loadRecentlyPlayedIfNeeded()

        if case .failed = model.recentlyPlayed {} else {
            Issue.record("Expected a failure, got \(model.recentlyPlayed)")
        }
    }

    @Test func playingAPodcastPlaysTheShow() async throws {
        spotify.stub("GET", "me/shows", fixture: "saved_shows")
        spotify.stub("PUT", "me/player/play", .noContent)
        let (model, _) = makeModel()
        await model.load(.podcasts, sort: .recents)

        await model.playShow(model.shows.items[0].show)

        let json = try #require(spotify.requests("PUT", "me/player/play").first?.json)
        #expect(json["context_uri"] as? String == "spotify:show:sh1")
    }

    // MARK: Sorting and labels

    @Test func alphabeticalSortingIsNaturalAndCaseInsensitive() {
        let names = ["b side", "Track 10", "A side", "Track 2", "Ångström"]

        let sorted = LibraryModel.sorted(names, by: .alphabetical) { $0 }
        #expect(sorted == ["A side", "Ångström", "b side", "Track 2", "Track 10"])
        #expect(LibraryModel.sorted(names, by: .recents) { $0 } == names)
    }

    @Test func likedSongsSubtitle() {
        #expect(LibraryLikedSongsView.subtitle(total: nil) == "Songs you've liked")
        #expect(LibraryLikedSongsView.subtitle(total: 1) == "1 song")
        #expect(LibraryLikedSongsView.subtitle(total: 12) == "12 songs")
    }

    @Test func playlistSubtitleNamesTheOwnerAndCountsTheSongs() throws {
        let page = try Fixtures.decode(Page<SimplifiedPlaylist>.self, from: "playlists_page")

        #expect(LibraryView.playlistSubtitle(page.items[0]) == "Test User · 42 songs")
    }

    // MARK: Demo

    @Test func demoLibraryNeverCallsSpotify() async {
        let store = LibraryStore(api: spotify.api, isDemo: true)
        let model = LibraryModel(
            api: spotify.api,
            playService: PlayService(api: spotify.api) {},
            store: store,
            playlistService: spotify.playlistService(),
            isDemo: true
        )

        for filter in LibraryFilter.allCases {
            await model.load(filter, sort: .alphabetical)
        }
        await model.likedSongs.loadIfNeeded()
        await model.loadRecentlyPlayedIfNeeded()

        #expect(!model.playlists.items.isEmpty)
        #expect(!model.albums.items.isEmpty)
        #expect(!model.artists.items.isEmpty)
        #expect(!model.shows.items.isEmpty)
        #expect(!model.likedSongs.items.isEmpty)
        #expect(model.recentlyPlayed.value?.isEmpty == false)
        #expect(spotify.requests.isEmpty)
    }

    @Test func alphabeticalLoadWaitsForInFlightLoadMoreInsteadOfAborting() async {
        spotify.stub(
            "GET", "me/albums",
            .json(LibraryTestData.savedAlbumsPage(["Zebra", "Mango"], hasNext: true)),
            .json(LibraryTestData.savedAlbumsPage(["Apple"], hasNext: false))
        )
        let (model, _) = makeModel()
        await model.load(.albums, sort: .recents)
        #expect(model.albums.items.count == 2)

        await spotify.tokens.hold()
        let more = Task { await model.albums.loadMore() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        let alpha = Task {
            await model.load(.albums, sort: .alphabetical)
            return model.albums.items.count
        }
        for _ in 0..<5 {
            await Task.yield()
        }
        #expect(model.albums.items.count == 2)

        await spotify.tokens.releaseAll()
        _ = await more.value
        let countAfterAlpha = await alpha.value

        #expect(countAfterAlpha == 3)
        #expect(model.albums.items.count == 3)
        #expect(spotify.requests("GET", "me/albums").count == 2)
    }

    @Test func loadMoreDeduplicatesAcrossPages() async {
        spotify.stub(
            "GET", "me/albums",
            .json(LibraryTestData.savedAlbumsPage(["Alpha", "Beta"], hasNext: true)),
            .json(LibraryTestData.savedAlbumsPage(["Beta", "Gamma"], hasNext: false))
        )
        let (model, _) = makeModel()
        await model.load(.albums, sort: .recents)
        _ = await model.albums.loadMore()

        #expect(model.albums.items.count == 3)
    }
}
