import Foundation
import Testing
@testable import Lyrics

@MainActor
@Suite("Album page")
struct AlbumPageModelTests {
    let spotify = StubSpotify()

    func makeModel(id: String = "al1") -> AlbumPageModel {
        AlbumPageModel(id: id, api: spotify.api, playService: PlayService(api: spotify.api) {})
    }

    @Test func loadsEveryPageOfTracks() async {
        spotify.stub("GET", "albums/al1", fixture: "album")
        spotify.stub("GET", "albums/al1/tracks", fixture: "album_tracks_page2")
        let model = makeModel()

        await model.load()

        #expect(model.state.value != nil)
        #expect(model.album?.name == "Night Drive")
        #expect(model.tracks.map(\.id) == ["tr1", "tr2", "tr3"])
        #expect(model.hasAllTracks)
        // Tracks from later pages get the album too, so "Go to Album" works on them.
        #expect(model.tracks.allSatisfy { $0.album.id == "al1" && $0.album.name == "Night Drive" })
        // The second page comes from the `next` URL Spotify gave.
        let pageRequest = spotify.requests("GET", "albums/al1/tracks").first
        #expect(pageRequest?.query["offset"] == "2")
    }

    /// Back at once, before the load that ended with the first visit has found out.
    @Test func leftWhileItLoadsItLoadsOnTheNextVisit() async {
        spotify.stub("GET", "albums/al1", fixture: "album")
        spotify.stub("GET", "albums/al1/tracks", fixture: "album_tracks_page2")
        let model = makeModel()
        await spotify.tokens.hold()
        let first = Task { await model.loadIfNeeded() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        first.cancel()
        let second = Task { await model.loadIfNeeded() }
        try? await Task.sleep(for: .milliseconds(50))
        await spotify.tokens.releaseAll()
        await first.value
        await second.value

        #expect(model.state.value != nil)
        #expect(model.tracks.count == 3)
    }

    @Test func comingStraightBackWhilePagingResumesFromTheLastLoadedTrack() async {
        spotify.stub("GET", "albums/al1", fixture: "album")
        spotify.stub("GET", "albums/al1/tracks", fixture: "album_tracks_page2")
        let model = makeModel()
        await spotify.tokens.hold(after: 1)
        let first = Task { await model.loadIfNeeded() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        #expect(model.isLoadingMoreTracks)
        first.cancel()
        let second = Task { await model.loadIfNeeded() }
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        await spotify.tokens.releaseAll()
        await first.value
        await second.value

        #expect(model.tracks.map(\.id) == ["tr1", "tr2", "tr3"])
        #expect(model.hasAllTracks)
        #expect(!model.isLoadingMoreTracks)
        #expect(spotify.requests("GET", "albums/al1").count == 1)
    }

    @Test func aMissingNextPageCanBeRetried() async {
        spotify.stub("GET", "albums/al1", fixture: "album")
        spotify.stub("GET", "albums/al1/tracks", .noContent, .fixture("album_tracks_page2"))
        let model = makeModel()
        await model.load()
        #expect(model.canRetryMoreTracks)
        await model.retryRemainingTracks()
        #expect(model.tracks.map(\.id) == ["tr1", "tr2", "tr3"])
        #expect(model.hasAllTracks)
    }

    @Test func groupsTracksByDisc() async {
        spotify.stub("GET", "albums/al1", fixture: "album")
        spotify.stub("GET", "albums/al1/tracks", fixture: "album_tracks_page2")
        let model = makeModel()

        await model.load()

        #expect(model.discs.map(\.number) == [1, 2])
        #expect(model.showsDiscHeaders)
        #expect(model.discs[0].tracks.map(\.number) == [1, 2])
        // Disc 2 starts again at 1, but keeps its place in the album for playing.
        #expect(model.discs[1].tracks.map(\.number) == [1])
        #expect(model.discs[1].tracks.map(\.index) == [2])
    }

    @Test func singleDiscHasNoHeaders() async {
        spotify.stub("GET", "albums/al1", .json(#"""
        {"id": "al1", "name": "EP", "album_type": "single", "release_date": "2021", "total_tracks": 1,
         "tracks": {"items": [{"id": "t", "name": "Only", "duration_ms": 1000, "artists": [], "disc_number": 1, "track_number": 1}], "next": null}}
        """#))
        let model = makeModel()

        await model.load()

        #expect(model.discs.count == 1)
        #expect(!model.showsDiscHeaders)
        #expect(model.album.map(model.notes) == ["Single", "2021", "1 song"])
        #expect(model.releaseDateText == "2021")
    }

    @Test func smallPrintShowsYearSongsAndTotalTime() async {
        spotify.stub("GET", "albums/al1", fixture: "album")
        spotify.stub("GET", "albums/al1/tracks", fixture: "album_tracks_page2")
        let model = makeModel()

        await model.load()

        // 187 s + 201.5 s + 211.5 s = 10 min.
        #expect(model.album.map(model.notes) == ["2024", "3 songs"])
        #expect(model.lengthText == "10 min")
        #expect(model.releaseDateText?.contains("2024") == true)
    }

    @Test func aFailedLaterPageKeepsWhatLoaded() async {
        spotify.stub("GET", "albums/al1", fixture: "album")
        spotify.stub("GET", "albums/al1/tracks", .error(500, message: "Oops"), .fixture("album_tracks_page2"))
        let model = makeModel()

        await model.load()

        #expect(model.state.value != nil)
        #expect(model.tracks.map(\.id) == ["tr1", "tr2"])
        #expect(!model.hasAllTracks)
        #expect(!model.isLoadingMoreTracks)
        #expect(model.canRetryMoreTracks)
        // Without every track, the total time isn't known, so it's left out.
        #expect(model.lengthText == nil)

        await model.retryRemainingTracks()
        #expect(model.tracks.map(\.id) == ["tr1", "tr2", "tr3"])
        #expect(model.hasAllTracks)
        #expect(!model.isLoadingMoreTracks)
        #expect(!model.canRetryMoreTracks)
    }

    @Test func refreshingWhileTracksLoadDoesNotRepeatThem() async {
        spotify.stub("GET", "albums/al1", fixture: "album")
        spotify.stub("GET", "albums/al1/tracks", fixture: "album_tracks_page2")
        let model = makeModel()
        // The album comes, and its second page of tracks waits.
        await spotify.tokens.hold(after: 1)
        let first = Task { await model.load() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        // Pull to refresh, whose album comes back before the first load's page does.
        let refresh = Task { await model.load() }
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        await spotify.tokens.releaseNewest()
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        await spotify.tokens.releaseAll()
        await first.value
        await refresh.value

        #expect(model.tracks.map(\.id) == ["tr1", "tr2", "tr3"])
        #expect(model.hasAllTracks)
    }

    @Test func aFailedAlbumShowsTheError() async {
        spotify.stub("GET", "albums/al1", .error(404, message: "Non existing id"))
        let model = makeModel()

        await model.load()

        guard case .failed(let message) = model.state else {
            Issue.record("Expected a failure, got \(model.state)")
            return
        }
        #expect(message.contains("404"))
    }

    @Test func tappingATrackPlaysTheAlbumFromThere() async throws {
        spotify.stub("GET", "albums/al1", fixture: "album")
        spotify.stub("GET", "albums/al1/tracks", fixture: "album_tracks_page2")
        spotify.stub("PUT", "me/player/play", .noContent)
        let model = makeModel()
        await model.load()

        await model.play(trackAt: 2)

        let json = try #require(spotify.requests("PUT", "me/player/play").first?.json)
        #expect(json["context_uri"] as? String == "spotify:album:al1")
        #expect((json["offset"] as? [String: Int]) == ["position": 2])
    }

    @Test func playAndShufflePlayTheAlbumContext() async throws {
        spotify.stub("GET", "albums/al1", fixture: "album")
        spotify.stub("GET", "albums/al1/tracks", fixture: "album_tracks_page2")
        spotify.stub("PUT", "me/player/play", .noContent)
        spotify.stub("PUT", "me/player/shuffle", .noContent)
        let model = makeModel()
        await model.load()

        await model.play()
        await model.shuffle()

        let plays = spotify.requests("PUT", "me/player/play").compactMap(\.json)
        #expect(plays.count == 2)
        #expect(plays.allSatisfy { $0["context_uri"] as? String == "spotify:album:al1" && $0["offset"] == nil })
        #expect(spotify.requests("PUT", "me/player/shuffle").first?.query["state"] == "true")
    }

    @Test func noSongPlaysBeforeTheAlbumLoads() async {
        let model = makeModel()

        await model.play(trackAt: 0)

        #expect(spotify.requests.isEmpty)
    }

    @Test(arguments: [
        (0, "0 min"),
        (20_000, "1 min"),
        (2_880_000, "48 min"),
        (3_600_000, "1 hr"),
        (4_320_000, "1 hr 12 min"),
    ])
    func totalTime(ms: Int, text: String) {
        #expect(AlbumPageModel.formatTotal(ms: ms) == text)
    }

    @Test func releaseDatesAreAsPreciseAsSpotifySays() {
        #expect(AlbumReleaseDate.text("2019", precision: "year") == "2019")
        #expect(AlbumReleaseDate.text("2017-03", precision: "month").contains("2017"))
        #expect(AlbumReleaseDate.text("2024-05-17", precision: "day").contains("2024"))
        // Something odd falls back to the year.
        #expect(AlbumReleaseDate.text("2024-xx", precision: "day") == "2024")
    }

    @Test func aFailedRefreshKeepsTheWayToTheMissingTracks() async {
        spotify.stub("GET", "albums/al1", .fixture("album"), .error(500))
        spotify.stub("GET", "albums/al1/tracks", .error(500), .fixture("album_tracks_page2"))
        let model = makeModel()
        await model.load()
        #expect(model.canRetryMoreTracks)

        await model.load()
        #expect(model.canRetryMoreTracks)
        #expect(model.tracks.count == 2)

        await model.retryRemainingTracks()
        #expect(model.tracks.map(\.id) == ["tr1", "tr2", "tr3"])
        #expect(model.hasAllTracks)
        #expect(!model.canRetryMoreTracks)
    }

    @Test func aRefreshThatFailsWhileTracksLoadOffersTheRest() async {
        spotify.stub("GET", "albums/al1", .fixture("album"), .error(500))
        spotify.stub("GET", "albums/al1/tracks", fixture: "album_tracks_page2")
        let model = makeModel()
        // The album comes, and its second page of tracks waits.
        await spotify.tokens.hold(after: 1)
        let first = Task { await model.load() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        let refresh = Task { await model.load() }
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        await spotify.tokens.releaseAll()
        await first.value
        await refresh.value

        #expect(model.tracks.count == 2)
        #expect(model.canRetryMoreTracks)
        #expect(!model.isLoadingMoreTracks)
    }

    @Test func anInterruptedRefreshGoesOnLoadingNextTime() async {
        spotify.stub("GET", "albums/al1", .fixture("album"), .failure(.cancelled))
        spotify.stub("GET", "albums/al1/tracks", .error(500), .fixture("album_tracks_page2"))
        let model = makeModel()
        await model.load()

        await model.load()
        #expect(!model.canRetryMoreTracks)

        await model.loadIfNeeded()
        #expect(model.tracks.map(\.id) == ["tr1", "tr2", "tr3"])
        #expect(spotify.requests("GET", "albums/al1").count == 2)
    }

    @Test func aFailedRefreshOfAWholeAlbumOffersNothing() async {
        spotify.stub("GET", "albums/al1", .fixture("album"), .error(500))
        spotify.stub("GET", "albums/al1/tracks", fixture: "album_tracks_page2")
        let model = makeModel()
        await model.load()

        await model.load()

        #expect(model.hasAllTracks)
        #expect(!model.canRetryMoreTracks)
        #expect(model.tracks.count == 3)
    }

    @Test(arguments: ["demo-al1", "demo-al2", "demo-al3"])
    func theDemoAlbumsNeverCallSpotify(_ id: String) async {
        let model = AlbumPageModel(id: id, api: spotify.api, playService: PlayService(api: spotify.api) {}, isDemo: true)

        await model.loadIfNeeded()

        #expect(model.album?.id == id)
        #expect(!model.tracks.isEmpty)
        #expect(model.hasAllTracks)
        #expect(spotify.requests.isEmpty)
    }
}
