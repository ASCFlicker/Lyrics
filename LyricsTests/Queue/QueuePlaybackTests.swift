import Foundation
import Testing
@testable import Lyrics

@MainActor
@Suite("Playing a queued song")
struct QueuePlaybackTests {
    let spotify = StubSpotify()

    static func track(_ id: String, album: String? = "al1") -> Track {
        Track(
            id: id,
            name: id,
            durationMs: 1000,
            artists: [Artist(name: "A")],
            album: Album(name: "Album", images: [], id: album, uri: album.map { "spotify:album:\($0)" }),
            uri: "spotify:track:\(id)"
        )
    }

    // MARK: Choosing how

    @Test func albumSongPlaysInTheAlbum() {
        let context = PlaybackContext(type: "album", uri: "spotify:album:al1")
        #expect(QueuePlayback.forQueued(Self.track("tr2"), context: context) == .context("spotify:album:al1", startingAt: "spotify:track:tr2"))
    }

    @Test func songQueuedFromAnotherAlbumPlaysOnItsOwn() {
        let context = PlaybackContext(type: "album", uri: "spotify:album:al1")
        #expect(QueuePlayback.forQueued(Self.track("tr9", album: "al9"), context: context) == .track("spotify:track:tr9"))
    }

    @Test func playlistSongPlaysInThePlaylist() {
        let context = PlaybackContext(type: "playlist", uri: "spotify:playlist:pl1")
        #expect(QueuePlayback.forQueued(Self.track("tr2"), context: context) == .context("spotify:playlist:pl1", startingAt: "spotify:track:tr2"))
    }

    @Test func artistContextCannotStartAtASong() {
        let context = PlaybackContext(type: "artist", uri: "spotify:artist:ar1")
        #expect(QueuePlayback.forQueued(Self.track("tr2"), context: context) == .track("spotify:track:tr2"))
    }

    @Test func noContextPlaysTheSongOnItsOwn() {
        #expect(QueuePlayback.forQueued(Self.track("tr2"), context: nil) == .track("spotify:track:tr2"))
    }

    @Test func localFilesPlayOnTheirOwn() {
        var local = Self.track("x")
        local.uri = "spotify:local:Artist:Album:Song:180"
        let context = PlaybackContext(type: "playlist", uri: "spotify:playlist:pl1")
        #expect(QueuePlayback.forQueued(local, context: context) == .track("spotify:local:Artist:Album:Song:180"))
    }

    // MARK: Playing

    func makeService() -> PlayService {
        PlayService(api: spotify.api) {}
    }

    @Test func contextPlayStartsAtTheSong() async throws {
        spotify.stub("PUT", "me/player/play", .noContent)

        await QueuePlayback.context("spotify:playlist:pl1", startingAt: "spotify:track:tr2").play(with: makeService())

        let requests = spotify.requests("PUT", "me/player/play")
        #expect(requests.count == 1)
        let json = try #require(requests.first?.json)
        #expect(json["context_uri"] as? String == "spotify:playlist:pl1")
        #expect((json["offset"] as? [String: String]) == ["uri": "spotify:track:tr2"])
    }

    @Test func songMissingFromThePlaylistPlaysOnItsOwn() async throws {
        spotify.stub("PUT", "me/player/play", .error(404, message: "Not found"), .noContent)
        let service = makeService()

        await QueuePlayback.context("spotify:playlist:pl1", startingAt: "spotify:track:tr9").play(with: service)

        let requests = spotify.requests("PUT", "me/player/play")
        #expect(requests.count == 2)
        #expect(requests[1].json?["uris"] as? [String] == ["spotify:track:tr9"])
        #expect(requests[1].json?["context_uri"] == nil)
        #expect(service.errorMessage == nil)
    }

    @Test func noDeviceIsNotRetriedAsASingleSong() async throws {
        spotify.stub("PUT", "me/player/play", .error(404, message: "Player command failed: No active device found", reason: "NO_ACTIVE_DEVICE"))
        let service = makeService()

        await QueuePlayback.context("spotify:album:al1", startingAt: "spotify:track:tr2").play(with: service)

        #expect(spotify.requests("PUT", "me/player/play").count == 1)
        #expect(service.errorMessage == SpotifyAPIError.noActiveDevice.errorDescription)
    }

    @Test func singleSongPlaysAsAList() async throws {
        spotify.stub("PUT", "me/player/play", .noContent)

        await QueuePlayback.track("spotify:track:tr3").play(with: makeService())

        let json = try #require(spotify.requests.first?.json)
        #expect(json["uris"] as? [String] == ["spotify:track:tr3"])
    }

    @Test(arguments: [URLError.Code.timedOut, .networkConnectionLost, .cancelled])
    func aLostReplyDoesNotRestartTheSongOnItsOwn(_ code: URLError.Code) async {
        spotify.stub("PUT", "me/player/play", .failure(code), .noContent)
        let playback = QueuePlayback.context("spotify:playlist:pl1", startingAt: "spotify:track:tr2")
        #expect(await playback.play(with: makeService()) == false)
        #expect(spotify.requests("PUT", "me/player/play").count == 1)
    }

    @Test func fallBackOnlyForErrorsASingleSongCouldFix() {
        #expect(QueuePlayback.shouldFallBack(after: SpotifyAPIError.server(404, "Not found")))
        #expect(QueuePlayback.shouldFallBack(after: SpotifyAPIError.server(400, "Invalid offset")))
        #expect(!QueuePlayback.shouldFallBack(after: SpotifyAPIError.server(403, "Insufficient scope")))
        #expect(!QueuePlayback.shouldFallBack(after: SpotifyAPIError.server(503, "Unavailable")))
        #expect(!QueuePlayback.shouldFallBack(after: SpotifyAPIError.premiumRequired))
        #expect(!QueuePlayback.shouldFallBack(after: SpotifyAPIError.unauthorized))
        #expect(!QueuePlayback.shouldFallBack(after: SpotifyAPIError.rateLimited(seconds: 7)))
    }
}
