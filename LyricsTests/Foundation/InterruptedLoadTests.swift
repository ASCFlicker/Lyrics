import Foundation
import Testing
@testable import Lyrics

/// A load interrupted because the screen asking for it went away (a Library filter switched,
/// a page closed, a tab changed) isn't a failure: nothing shows "Couldn't Load", and the next
/// visit loads again. URLSession reports an interrupted request as `URLError(.cancelled)`,
/// not `CancellationError`, so both are covered.
@MainActor
@Suite("Interrupted loads")
struct InterruptedLoadTests {
    let spotify = StubSpotify()

    /// The two errors an interrupted load ends with.
    enum Interruption: CaseIterable, Sendable, CustomStringConvertible {
        case urlSession, swiftTask

        var error: any Error {
            switch self {
            case .urlSession: return URLError(.cancelled)
            case .swiftTask: return CancellationError()
            }
        }

        var description: String {
            switch self {
            case .urlSession: return "URLError(.cancelled)"
            case .swiftTask: return "CancellationError"
            }
        }
    }

    @Test func tellsInterruptionsFromFailures() {
        #expect(URLError(.cancelled).isCancellation)
        #expect(CancellationError().isCancellation)
        #expect(!URLError(.notConnectedToInternet).isCancellation)
        #expect(!URLError(.timedOut).isCancellation)
        #expect(!SpotifyAPIError.unauthorized.isCancellation)
    }

    @Test func anInterruptedRequestComesBackAsCancellation() async {
        spotify.stub("GET", "me/playlists", .failure(.cancelled))

        do {
            let _: Page<SimplifiedPlaylist>? = try await spotify.api.get("me/playlists")
            Issue.record("Expected the request to fail")
        } catch {
            #expect(error.isCancellation)
        }
    }

    // MARK: Library

    func makeLibraryPager() -> LibraryPager<SimplifiedPlaylist> {
        LibraryPager(api: spotify.api) { try await $0.get("me/playlists") }
    }

    @Test(arguments: Interruption.allCases)
    func librarySectionLoadsAgain(_ interruption: Interruption) async {
        spotify.stub("GET", "me/playlists", fixture: "playlists_page")
        let pager = makeLibraryPager()
        await spotify.tokens.fail(with: interruption.error)

        // Another filter chip was picked mid-load.
        await pager.loadIfNeeded()
        #expect(pager.state.isIdle)

        // Back on this filter.
        await spotify.tokens.fail(with: nil)
        await pager.loadIfNeeded()
        #expect(pager.items.map(\.id) == ["pl1", "pl2"])
        #expect(pager.state.value != nil)
    }

    @Test func cancellingTheLoadLeavesNoError() async {
        spotify.stub("GET", "me/playlists", fixture: "playlists_page")
        let pager = makeLibraryPager()
        await spotify.tokens.hold()
        let load = Task { await pager.loadIfNeeded() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        // What SwiftUI does to a `.task` when its view goes away.
        load.cancel()
        await spotify.tokens.releaseAll()
        await load.value

        #expect(pager.state.isIdle)
        #expect(pager.items.isEmpty)
    }

    @Test func anInterruptedRefreshKeepsTheListAndLoadsItNextTime() async {
        spotify.stub("GET", "me/playlists", fixture: "playlists_page")
        let pager = makeLibraryPager()
        await pager.loadIfNeeded()
        // Something was saved, then the reload it set off was interrupted.
        pager.markStale()
        spotify.stub("GET", "me/playlists", fixture: "playlists_page2")
        await spotify.tokens.fail(with: URLError(.cancelled))

        await pager.loadIfNeeded()
        #expect(pager.items.map(\.id) == ["pl1", "pl2"])
        #expect(pager.state.value != nil)

        await spotify.tokens.fail(with: nil)
        await pager.loadIfNeeded()
        #expect(pager.items.map(\.id) == ["pl3"])
    }

    @Test(arguments: Interruption.allCases)
    func pagedListLoadsAgain(_ interruption: Interruption) async {
        spotify.stub("GET", "me/playlists", fixture: "playlists_page")
        let loader = PagedLoader<SimplifiedPlaylist>(api: spotify.api) { try await $0.get("me/playlists") }
        await spotify.tokens.fail(with: interruption.error)

        await loader.loadIfNeeded()
        #expect(loader.state.isIdle)

        await spotify.tokens.fail(with: nil)
        await loader.loadIfNeeded()
        #expect(loader.items.map(\.id) == ["pl1", "pl2"])
    }

    @Test func recentlyPlayedLoadsAgain() async {
        spotify.stub("GET", "me/player/recently-played", .failure(.cancelled), .fixture("recently_played"))
        let model = LibraryModel(
            api: spotify.api,
            playService: PlayService(api: spotify.api) {},
            store: LibraryStore(api: spotify.api, isDemo: false),
            playlistService: spotify.playlistService(),
            isDemo: false
        )

        await model.loadRecentlyPlayedIfNeeded()
        #expect(model.recentlyPlayed.isIdle)

        await model.loadRecentlyPlayedIfNeeded()
        #expect(model.recentlyPlayed.value?.map(\.track.id) == ["tr1", "tr2", "tr3"])
    }

    // MARK: Pages

    @Test func playlistLoadsAgain() async {
        spotify.stub("GET", "me", json: PlaylistJSON.me)
        spotify.stub("GET", "playlists/pl1", .failure(.cancelled), .fixture("playlist_owned"))
        let model = spotify.playlistPage()

        await model.loadIfNeeded()
        #expect(model.state == .idle)

        await model.loadIfNeeded()
        #expect(model.state == .loaded(.visible))
        #expect(model.entries.count == 4)
    }

    @Test func searchSeeAllLoadsAgain() async {
        spotify.stub("GET", "search", .failure(.cancelled), .fixture("search_all"))
        let loader = SearchCategoryLoader(query: "night", type: .artist, api: spotify.api)

        await loader.loadIfNeeded()
        #expect(loader.state.isIdle)

        await loader.loadIfNeeded()
        #expect(loader.items.map(\.title) == ["The Testers"])
    }

    @Test func addToPlaylistLoadsAgain() async {
        spotify.stub("GET", "me", json: PlaylistJSON.me)
        let page = PlaylistJSON.playlistsPage([PlaylistJSON.simplified(id: "mine", owner: "me")], offset: 0, next: false)
        spotify.stub("GET", "me/playlists", .failure(.cancelled), .json(page))
        let picker = PlaylistPickerModel(service: spotify.playlistService())

        await picker.loadIfNeeded()
        #expect(picker.state.isIdle)

        await picker.loadIfNeeded()
        #expect(picker.playlists.map(\.id) == ["mine"])
    }

    // MARK: Album

    func makeAlbumPage() -> AlbumPageModel {
        AlbumPageModel(id: "al1", api: spotify.api, playService: PlayService(api: spotify.api) {})
    }

    @Test func albumLoadsAgain() async {
        spotify.stub("GET", "albums/al1", .failure(.cancelled), .fixture("album"))
        spotify.stub("GET", "albums/al1/tracks", fixture: "album_tracks_page2")
        let model = makeAlbumPage()

        await model.loadIfNeeded()
        #expect(model.state.isIdle)

        await model.loadIfNeeded()
        #expect(model.tracks.map(\.id) == ["tr1", "tr2", "tr3"])
        #expect(model.hasAllTracks)
    }

    @Test func albumGoesOnLoadingTracksWhereItStopped() async {
        spotify.stub("GET", "albums/al1", fixture: "album")
        spotify.stub("GET", "albums/al1/tracks", .failure(.cancelled), .fixture("album_tracks_page2"))
        let model = makeAlbumPage()

        await model.loadIfNeeded()
        #expect(model.tracks.map(\.id) == ["tr1", "tr2"])
        #expect(!model.hasAllTracks)

        // Back on the page: the rest of the tracks load, and the album isn't asked for again.
        await model.loadIfNeeded()
        #expect(model.tracks.map(\.id) == ["tr1", "tr2", "tr3"])
        #expect(model.hasAllTracks)
        #expect(spotify.requests("GET", "albums/al1").count == 1)
        #expect(spotify.requests("GET", "albums/al1/tracks").map { $0.query["offset"] } == ["2", "2"])
    }

    // MARK: Artist

    func makeArtistPage() -> ArtistPageModel {
        ArtistPageModel(id: "ar1", api: spotify.api, playService: PlayService(api: spotify.api) {})
    }

    @Test func artistLoadsAgain() async {
        spotify.stub("GET", "artists/ar1", .failure(.cancelled), .fixture("artist"))
        spotify.stub("GET", "me/library/contains", json: "[true]")
        spotify.stub("GET", "artists/ar1/albums", ArtistPageModelTests.emptyPage)
        let model = makeArtistPage()

        await model.loadIfNeeded()
        #expect(model.state.isIdle)

        await model.loadIfNeeded()
        #expect(model.artist?.name == "The Testers")
        #expect(model.isFollowing == true)
    }

    @Test func artistFillsInTheSectionsAnInterruptionSkipped() async {
        spotify.stub("GET", "artists/ar1", fixture: "artist")
        spotify.stub("GET", "me/library/contains", json: "[false]")
        spotify.stub(
            "GET", "artists/ar1/albums",
            // Albums came, then the page closed while singles loaded.
            .fixture("artist_albums_album"),
            .failure(.cancelled),
            // The next visit.
            .fixture("artist_albums_album"),
            .fixture("artist_albums_single"),
            ArtistPageModelTests.emptyPage,
            .fixture("artist_albums_appears_on")
        )
        let model = makeArtistPage()

        await model.loadIfNeeded()
        #expect(model.state.value != nil)
        #expect(model.visibleGroups == [.album])
        #expect(!model.isLoadingShelves)

        await model.loadIfNeeded()
        #expect(model.visibleGroups == [.album, .single, .appearsOn])
        #expect(model.albums(in: .single).map(\.id) == ["sg1"])

        // Everything's there now, so another visit loads nothing.
        await model.loadIfNeeded()
        #expect(spotify.requests("GET", "artists/ar1").count == 2)
    }
}
