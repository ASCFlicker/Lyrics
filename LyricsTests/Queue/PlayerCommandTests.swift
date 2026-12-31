import Foundation
import Testing
@testable import Lyrics

/// Commands made while a skip, or a change of account, is under way.
@MainActor
@Suite("Player command order")
struct PlayerCommandTests {
    final class SignIn {
        var generation: Int? = 0
    }

    let spotify = StubSpotify()
    let signIn = SignIn()

    init() {
        spotify.stub("GET", "me", json: #"{"id": "me"}"#)
        spotify.stub("GET", "me/player", SpotifyPlayerServiceTests.state())
        spotify.stub("POST", "me/player/queue", .noContent)
        spotify.stub("POST", "me/player/next", .noContent)
        spotify.stub("POST", "me/player/previous", .noContent)
        for path in ["play", "pause", "seek", "volume"] {
            spotify.stub("PUT", "me/player/\(path)", .noContent)
        }
    }

    /// A player with a song playing, and `held` in Up Next.
    func playing(held: [String] = []) async -> SpotifyPlayerService {
        let upNext = UpNext(api: spotify.api, defaults: nil, isDemo: false, report: { _ in })
        upNext.update(UpNextTests.playing(UpNextTests.song("now"), left: 120))
        for id in held { _ = upNext.hold(UpNextTests.song(id)) }
        let player = SpotifyPlayerService(
            api: spotify.api,
            auth: SpotifyAuthService(storage: MemoryTokenStorage.signedIn(), session: spotify.session),
            followsAppVisibility: false,
            resolveDevice: { _, _ in nil },
            upNext: { upNext },
            currentSignIn: { [signIn] in signIn.generation }
        )
        await player.pollOnce()
        return player
    }

    /// The commands sent, without the polls around them.
    var commands: [String] {
        spotify.requests.filter { $0.method != "GET" }.map { $0.path.replacingOccurrences(of: "me/player/", with: "") }
    }

    func settled() async -> Bool {
        let polls = spotify.requests("GET", "me/player").count
        return await waitUntil(timeout: .seconds(5)) { spotify.requests("GET", "me/player").count > polls }
    }

    // MARK: Order

    @Test func seekingDuringASkipCannotMoveTheAlbumThatSupersededIt() async {
        let player = await playing(held: ["a"])
        await spotify.tokens.hold()
        player.skipToNext()
        player.seek(to: 150_000)
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        player.willStartPlayback()
        await spotify.tokens.releaseAll()

        #expect(await settled())
        #expect(commands == ["queue"])
    }

    @Test func previousWhileSkippingGoesBackInsteadOfSeekingTheOldSong() async {
        let player = await playing()
        player.skipToNext()
        player.skipToPrevious()
        #expect(await settled())
        #expect(commands == ["next", "previous"])
    }

    @Test func startingAnAlbumWhileFindingADeviceDropsTheOldResume() async {
        spotify.stub("GET", "me/player", SpotifyPlayerServiceTests.state(isPlaying: false))
        spotify.stub("PUT", "me/player/play", .error(404, reason: "NO_ACTIVE_DEVICE"), .noContent)
        final class Selection {
            weak var player: SpotifyPlayerService?
            var asked = false
        }
        let selection = Selection()
        let player = SpotifyPlayerService(
            api: spotify.api,
            auth: SpotifyAuthService(storage: MemoryTokenStorage.signedIn(), session: spotify.session),
            followsAppVisibility: false,
            resolveDevice: { _, _ in
                selection.asked = true
                selection.player?.willStartPlayback()
                return "other"
            }
        )
        selection.player = player
        await player.pollOnce()
        player.togglePlayPause()
        #expect(await settled())
        #expect(selection.asked)
        #expect(commands == ["play"])
    }

    /// The second tap overtakes the first, and shares its look for a device.
    @Test func playTappedAgainWhileFindingADeviceStillPlays() async {
        spotify.stub("GET", "me/player", SpotifyPlayerServiceTests.state(isPlaying: false))
        spotify.stub("GET", "me/player/devices", json: ConnectDeviceResolverTests.oneDevice)
        spotify.stub("PUT", "me/player", .noContent)
        spotify.stub("PUT", "me/player/play") { request in
            request.query["device_id"] == nil ? .error(404, reason: "NO_ACTIVE_DEVICE") : .noContent
        }
        // Hold only DeviceStore's requests so a post-command poll after tap 1 cannot steal a pass.
        let deviceTokens = StubTokens()
        let deviceAPI = SpotifyAPI(session: spotify.session, tokens: deviceTokens)
        let store = DeviceStore(api: deviceAPI, isThisDevice: { _ in false }, refreshAfterTransfer: nil, onPlaybackChanged: {})
        let resolver = ConnectDeviceResolver(store: store, chooser: ConnectDeviceResolverTests.FakeChooser { _ in nil })
        var resolveCalls = 0
        let player = SpotifyPlayerService(
            api: spotify.api,
            auth: SpotifyAuthService(storage: MemoryTokenStorage.signedIn(), session: spotify.session),
            followsAppVisibility: false,
            resolveDevice: {
                resolveCalls += 1
                return await resolver.resolveNoActiveDevice(canAsk: $0, isWanted: $1)
            }
        )
        await player.pollOnce()
        // Play goes out and is refused; the list of devices waits.
        await deviceTokens.hold()
        player.togglePlayPause()
        #expect(await waitUntil { await deviceTokens.waiting == 1 })
        #expect(!player.isPlaying)
        player.togglePlayPause()
        #expect(await waitUntil { resolveCalls == 2 })
        #expect(spotify.requests("PUT", "me/player/play").count == 2)
        await deviceTokens.releaseAll()

        #expect(await waitUntil { spotify.requests("PUT", "me/player/play").count == 3 })
        #expect(spotify.requests("PUT", "me/player/play").last?.query["device_id"] == "only")
        #expect(spotify.requests("GET", "me/player/devices").count == 1)
        #expect(player.commandError == nil)
        #expect(await settled())
        // Once, though it was tapped twice.
        #expect(commands.filter { $0 == "play" }.count == 3)
    }

    /// An album was tapped, then Play on the player, and both look for a device.
    @Test func resumingOvertakesAnAlbumStillLookingForADevice() async {
        spotify.stub("GET", "me/player", SpotifyPlayerServiceTests.state(isPlaying: false))
        spotify.stub("GET", "me/player/devices", json: ConnectDeviceResolverTests.oneDevice)
        spotify.stub("PUT", "me/player", .noContent)
        spotify.stub("PUT", "me/player/play") { request in
            request.query["device_id"] == nil ? .error(404, reason: "NO_ACTIVE_DEVICE") : .noContent
        }
        let store = DeviceStore(api: spotify.api, isThisDevice: { _ in false }, refreshAfterTransfer: nil, onPlaybackChanged: {})
        let resolver = ConnectDeviceResolver(store: store, chooser: ConnectDeviceResolverTests.FakeChooser { _ in nil })
        let player = SpotifyPlayerService(
            api: spotify.api,
            auth: SpotifyAuthService(storage: MemoryTokenStorage.signedIn(), session: spotify.session),
            followsAppVisibility: false,
            resolveDevice: { await resolver.resolveNoActiveDevice(canAsk: $0, isWanted: $1) }
        )
        let service = PlayService(api: spotify.api, deviceResolver: resolver, onPlaybackChanged: {}, currentSignIn: { 0 })
        service.onPlaybackStarting = { player.willStartPlayback() }
        player.onResuming = { service.wasOvertaken() }
        await player.pollOnce()
        await spotify.tokens.hold(after: 1)
        let album = Task { await service.play(contextURI: "spotify:album:al1") }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        await spotify.tokens.hold(after: 1)
        player.togglePlayPause()
        #expect(await waitUntil { spotify.requests("PUT", "me/player/play").count == 2 })
        try? await Task.sleep(for: .milliseconds(50))
        await spotify.tokens.releaseAll()

        #expect(await album.value == false)
        #expect(await waitUntil { spotify.requests("PUT", "me/player/play").count == 3 })
        #expect(await settled())
        let played = spotify.requests("PUT", "me/player/play").filter { $0.query["device_id"] != nil }
        #expect(played.map { $0.json?["context_uri"] as? String } == ["spotify:playlist:pl1"])
        #expect(service.errorMessage == nil)
        #expect(player.commandError == nil)
    }

    @Test func aPauseAfterNextWaitsForTheSkip() async {
        let player = await playing(held: ["a"])

        // Next first gives Spotify the held song and a moment to take it.
        player.skipToNext()
        player.togglePlayPause()

        #expect(await settled())
        #expect(commands == ["queue", "next", "pause"])
    }

    @Test func aPauseGoesOutAfterASkipThatFailed() async {
        spotify.stub("POST", "me/player/next", .error(500, message: "Oops"))
        let player = await playing()

        player.skipToNext()
        player.togglePlayPause()

        #expect(await settled())
        #expect(commands == ["next", "pause"])
    }

    @Test func volumeDoesntWaitForASkip() async {
        let player = await playing()
        await spotify.tokens.hold()

        player.skipToNext()
        player.setVolume(70)

        // Both are on their way.
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        await spotify.tokens.releaseAll()
        #expect(await settled())
    }

    @Test func skipsGoOutOneAfterAnother() async {
        spotify.stub("GET", "me/player", SpotifyPlayerServiceTests.state(progressMs: 1_000))
        let player = await playing(held: ["a"])

        player.skipToNext()
        player.skipToPrevious()

        #expect(await settled())
        #expect(commands == ["queue", "next", "previous"])
    }

    @Test func aPauseRefusedAfterSkippingDoesntFreezePlaybackWhenTheNextPollFails() async {
        let player = await playing()
        spotify.stub("PUT", "me/player/pause", .error(403))
        spotify.stub("GET", "me/player", .failure(.notConnectedToInternet))
        player.skipToNext()
        player.togglePlayPause()
        #expect(await settled())
        #expect(commands == ["next", "pause"])
        #expect(player.isPlaying)
    }

    @Test func aSecondSkipDropsThePauseWaitingForTheFirst() async {
        let player = await playing()
        spotify.stub("GET", "me/player", .failure(.notConnectedToInternet))

        player.skipToNext()
        player.togglePlayPause()
        player.skipToNext()

        #expect(await settled())
        #expect(commands == ["next", "next"])
        #expect(player.isPlaying)
    }

    @Test func aSeekAfterNextIsntMadeInTheSongAfterIt() async {
        let player = await playing(held: ["a"])

        player.skipToNext()
        player.seek(to: 150_000)

        #expect(await settled())
        #expect(commands == ["queue", "next"])
    }

    @Test func aSeekAfterARefusedNextIsMade() async {
        spotify.stub("POST", "me/player/next", .error(403, message: "Restriction violated"))
        let player = await playing()

        player.skipToNext()
        player.seek(to: 150_000)

        #expect(await settled())
        #expect(commands == ["next", "seek"])
    }

    /// It would skip the album's first song.
    @Test func startingAnAlbumDropsASkipNotSentYet() async {
        let player = await playing(held: ["a"])
        await spotify.tokens.hold()
        player.skipToNext()
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        player.willStartPlayback()
        await spotify.tokens.releaseAll()

        #expect(await settled())
        #expect(commands == ["queue"])
        #expect(player.commandError == nil)
    }

    @Test func startingPlaybackBeforeTheOldResumeFailsDoesntAskForADevice() async {
        spotify.stub("GET", "me/player", SpotifyPlayerServiceTests.state(isPlaying: false))
        spotify.stub("PUT", "me/player/play", .error(404, reason: "NO_ACTIVE_DEVICE"), .noContent)
        let player = SpotifyPlayerService(
            api: spotify.api,
            auth: SpotifyAuthService(storage: MemoryTokenStorage.signedIn(), session: spotify.session),
            followsAppVisibility: false,
            resolveDevice: { _, _ in Issue.record("The old play request was superseded"); return "other" }
        )
        await player.pollOnce()
        await spotify.tokens.hold()
        player.togglePlayPause()
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        player.willStartPlayback()
        await spotify.tokens.releaseAll()
        #expect(await settled())
        #expect(commands == ["play"])
        #expect(player.commandError == nil)
    }

    // MARK: Another account

    @Test func aStoppedSessionsUnansweredCommandDoesntBlockTheNextAccountsPoll() async {
        let player = await playing()
        await spotify.tokens.hold()
        player.togglePlayPause()
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        signIn.generation = 2
        player.stop()
        #expect(player.track == nil)
        await spotify.tokens.releaseAll()
        await player.pollOnce()
        #expect(player.track != nil)
        #expect(player.hasAnswered)
    }

    @Test func aPersistentUnauthorizedResponseIsVisible() async {
        let player = await playing()
        spotify.stub("GET", "me/player", .error(401))
        await player.pollOnce()
        #expect(player.statusMessage != nil)
    }

    @Test func anotherSignInDuringAHandOffDropsTheSkipAndWhatWaitsForIt() async {
        let player = await playing(held: ["a"])
        await spotify.tokens.hold()
        player.skipToNext()
        player.togglePlayPause()
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        signIn.generation = 2
        await spotify.tokens.releaseAll()

        #expect(await settled())
        #expect(commands == ["queue"])
    }

    @Test func anotherSignInDropsWaitingCommandsAndTheErrorsOfOlderOnes() async {
        spotify.stub("PUT", "me/player/pause", .error(500, message: "Oops"))
        let player = await playing()
        await spotify.tokens.hold()
        player.togglePlayPause()
        player.togglePlayPause()
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        // "Sign in again", without logging out first.
        signIn.generation = 2
        await spotify.tokens.releaseAll()

        #expect(await settled())
        #expect(commands == ["pause"])
        #expect(player.commandError == nil)
    }

    @Test func aCommandFailingAfterLoggingOutSaysNothing() async {
        spotify.stub("POST", "me/player/next", .error(500, message: "Oops"))
        let player = await playing()
        await spotify.tokens.hold()
        player.skipToNext()
        player.togglePlayPause()
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        signIn.generation = nil
        player.stop()
        await spotify.tokens.releaseAll()
        #expect(await waitUntil { commands == ["next"] })
        try? await Task.sleep(for: .milliseconds(200))

        #expect(commands == ["next"])
        #expect(player.commandError == nil)
    }

    @Test func aPollFailingAfterAnotherSignInSaysNothing() async {
        let player = await playing()
        spotify.stub("GET", "me/player", .error(500, message: "Oops"))
        await spotify.tokens.hold()
        let poll = Task { await player.pollOnce() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        signIn.generation = 2
        await spotify.tokens.releaseAll()
        await poll.value

        #expect(player.statusMessage == nil)
    }
}
