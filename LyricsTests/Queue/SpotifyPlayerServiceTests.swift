import Foundation
import Testing
@testable import Lyrics

/// The player against a stubbed Spotify, polled by hand.
@MainActor
@Suite("Player commands and polls")
struct SpotifyPlayerServiceTests {
    final class Resolver {
        var device: String?
        var asked: [Bool] = []
    }

    let spotify = StubSpotify()
    let resolver = Resolver()

    func makePlayer(signedIn storage: MemoryTokenStorage = .signedIn()) -> SpotifyPlayerService {
        SpotifyPlayerService(
            api: spotify.api,
            auth: SpotifyAuthService(storage: storage, session: spotify.session),
            followsAppVisibility: false,
            resolveDevice: { [resolver] canAsk, _ in
                resolver.asked.append(canAsk)
                return resolver.device
            }
        )
    }

    static func state(
        _ id: String = "tr1",
        isPlaying: Bool = true,
        progressMs: Int = 60_000,
        shuffle: Bool = false,
        context: String? = "spotify:playlist:pl1"
    ) -> StubResponse {
        let contextJSON = context.map { #"{"type": "playlist", "uri": "\#($0)"}"# } ?? "null"
        return .json(#"""
        {"is_playing": \#(isPlaying), "progress_ms": \#(progressMs), "currently_playing_type": "track",
         "shuffle_state": \#(shuffle), "repeat_state": "off", "context": \#(contextJSON),
         "device": {"id": "d1", "name": "Phone", "type": "Smartphone", "is_active": true, "volume_percent": 40, "supports_volume": true},
         "item": {"id": "\#(id)", "uri": "spotify:track:\#(id)", "name": "Song", "duration_ms": 200000,
                  "artists": [{"name": "Artist"}], "album": {"name": "Album", "images": []}}}
        """#)
    }

    // MARK: Failed commands

    @Test func aRefusedPauseIsPutBackEvenWhenPollsFailToo() async {
        spotify.stub("GET", "me", json: #"{"id": "me"}"#)
        spotify.stub("GET", "me/player", Self.state())
        let player = makePlayer()
        await player.pollOnce()
        let before = player.interpolatedProgressMs
        // From here on Spotify answers nothing, polls included.
        spotify.stub("PUT", "me/player/pause", .rateLimited(retryAfter: 60))
        spotify.stub("GET", "me/player", .rateLimited(retryAfter: 60))

        player.togglePlayPause()
        #expect(!player.isPlaying)

        #expect(await waitUntil { player.commandError != nil })
        #expect(player.isPlaying)
        // Counting on from where it was, not from where it was "paused".
        try? await Task.sleep(for: .milliseconds(100))
        #expect(player.interpolatedProgressMs > before)
    }

    @Test func aRefusedSeekGoesBackToWhereTheSongIs() async {
        spotify.stub("GET", "me/player", Self.state())
        let player = makePlayer()
        await player.pollOnce()
        spotify.stub("PUT", "me/player/seek", .failure(.notConnectedToInternet))
        spotify.stub("GET", "me/player", .failure(.notConnectedToInternet))

        player.seek(to: 150_000)
        #expect(player.interpolatedProgressMs >= 150_000)

        #expect(await waitUntil { player.commandError != nil })
        #expect(player.interpolatedProgressMs < 70_000)
    }

    @Test func onlyTheFailedCommandIsPutBack() async {
        spotify.stub("GET", "me/player", Self.state())
        let player = makePlayer()
        await player.pollOnce()
        spotify.stub("PUT", "me/player/pause", .noContent)
        spotify.stub("PUT", "me/player/shuffle", .error(403, message: "Restriction violated"))
        spotify.stub("GET", "me/player", .failure(.notConnectedToInternet))

        player.togglePlayPause()
        player.setShuffle(true)
        #expect(player.options?.shuffle == true)

        #expect(await waitUntil { player.commandError != nil })
        #expect(player.options?.shuffle == false)
        #expect(!player.isPlaying)
    }

    /// Nothing reaches Spotify from here on, polls included.
    func refuseEverything() {
        for path in ["pause", "play", "seek", "shuffle", "volume"] {
            spotify.stub("PUT", "me/player/\(path)", .failure(.notConnectedToInternet))
        }
        spotify.stub("POST", "me/player/next", .failure(.notConnectedToInternet))
        spotify.stub("GET", "me/player", .failure(.notConnectedToInternet))
    }

    func playing() async -> SpotifyPlayerService {
        spotify.stub("GET", "me", json: #"{"id": "me"}"#)
        spotify.stub("GET", "me/player", Self.state())
        let player = makePlayer()
        await player.pollOnce()
        return player
    }

    /// Every command has been answered, and the poll after them too.
    func settled(_ player: SpotifyPlayerService) async -> Bool {
        let polls = spotify.requests("GET", "me/player").count
        return await waitUntil { spotify.requests("GET", "me/player").count > polls }
    }

    @Test func quickTapsThatAreAllRefusedGoBackToTheStart() async {
        let player = await playing()
        refuseEverything()

        player.togglePlayPause()
        player.togglePlayPause()
        player.setShuffle(true)
        player.setShuffle(false)
        player.setShuffle(true)
        for percent in [45, 60, 75] { player.setVolume(percent) }

        #expect(await settled(player))
        #expect(player.isPlaying)
        let position = player.interpolatedProgressMs
        try? await Task.sleep(for: .milliseconds(100))
        #expect(player.interpolatedProgressMs > position)
        #expect(player.options?.shuffle == false)
        #expect(player.options?.volumePercent == 40)
    }

    @Test func aRefusedPauseAndSkipLeaveTheSongPlaying() async {
        let player = await playing()
        refuseEverything()

        player.togglePlayPause()
        player.skipToNext()

        #expect(await settled(player))
        #expect(player.isPlaying)
    }

    @Test func aRefusedSeekLeavesThePauseBeforeItAlone() async {
        let player = await playing()
        refuseEverything()
        spotify.stub("PUT", "me/player/pause", .noContent)

        player.togglePlayPause()
        player.seek(to: 150_000)

        #expect(await settled(player))
        #expect(!player.isPlaying)
        #expect(player.progressMs < 70_000)
    }

    @Test func theSettingTheLastTapSetStays() async {
        let player = await playing()
        spotify.stub("PUT", "me/player/shuffle", .error(403, message: "Restriction violated"), .noContent)
        spotify.stub("GET", "me/player", .failure(.notConnectedToInternet))

        // Refused, never sent, accepted.
        player.setShuffle(true)
        player.setShuffle(false)
        player.setShuffle(true)

        #expect(await settled(player))
        #expect(spotify.requests("PUT", "me/player/shuffle").count == 2)
        #expect(player.options?.shuffle == true)
    }

    // MARK: Quick taps

    @Test func aSkipDropsWhatWasWaitingForTheSongBeforeIt() async {
        let player = await playing()
        for path in ["pause", "play", "seek"] { spotify.stub("PUT", "me/player/\(path)", .noContent) }
        spotify.stub("POST", "me/player/next", .noContent)

        await spotify.tokens.hold()
        player.seek(to: 100_000)
        player.seek(to: 130_000)
        player.togglePlayPause()
        player.togglePlayPause()
        player.skipToNext()
        // The first seek, the pause and the skip.
        #expect(await waitUntil { await spotify.tokens.waiting == 3 })
        await spotify.tokens.releaseAll()

        // Polls go on, so nothing is still counted as on its way.
        #expect(await settled(player))
        #expect(spotify.requests("PUT", "me/player/seek").count == 1)
        #expect(spotify.requests("PUT", "me/player/play").isEmpty)
        #expect(spotify.requests("POST", "me/player/next").count == 1)
    }

    @Test func pausePlayPausePausesOnce() async {
        let player = await playing()
        spotify.stub("PUT", "me/player/pause", .noContent, .error(403, message: "Restriction violated"))
        spotify.stub("GET", "me/player", Self.state(isPlaying: false))

        for _ in 0..<3 { player.togglePlayPause() }

        #expect(await settled(player))
        #expect(spotify.requests("PUT", "me/player/pause").count == 1)
        #expect(player.commandError == nil)
        #expect(!player.isPlaying)
    }

    @Test func aPauseAfterASkipIsSentThoughOneJustWas() async {
        let player = await playing()
        for path in ["pause", "play"] { spotify.stub("PUT", "me/player/\(path)", .noContent) }
        spotify.stub("POST", "me/player/next", .noContent)

        await spotify.tokens.hold()
        player.togglePlayPause()
        player.togglePlayPause()
        player.skipToNext()
        // The skip plays the next song, whatever the first pause did.
        player.togglePlayPause()
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        await spotify.tokens.releaseAll()

        #expect(await waitUntil { spotify.requests("PUT", "me/player/pause").count == 2 })
    }

    @Test func saysWhenSpotifyHasTurnedShuffleOn() async {
        let player = await playing()
        spotify.stub("PUT", "me/player/shuffle", .noContent, .failure(.timedOut), .error(403))
        var applied = 0
        let watcher = player.shuffleApplied.sink { applied += 1 }
        defer { watcher.cancel() }

        await spotify.tokens.hold()
        player.setShuffle(true)
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        #expect(applied == 0)
        await spotify.tokens.releaseAll()
        #expect(await waitUntil { applied == 1 })

        // It may have been, without an answer; refused, it wasn't.
        player.setShuffle(false)
        #expect(await waitUntil { applied == 2 })
        player.setShuffle(true)
        #expect(await waitUntil { spotify.requests("PUT", "me/player/shuffle").count == 3 })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(applied == 2)
    }

    @Test func aTimeoutIsLeftToTheNextPoll() {
        // Spotify may have done it.
        #expect(!SpotifyPlayerService.wasNotCarriedOut(URLError(.timedOut)))
        #expect(!SpotifyPlayerService.wasNotCarriedOut(URLError(.networkConnectionLost)))
        #expect(!SpotifyPlayerService.wasNotCarriedOut(SpotifyAPIError.server(502, "")))
        #expect(SpotifyPlayerService.wasNotCarriedOut(URLError(.notConnectedToInternet)))
        #expect(SpotifyPlayerService.wasNotCarriedOut(SpotifyAPIError.server(403, "")))
        #expect(SpotifyPlayerService.wasNotCarriedOut(SpotifyAPIError.premiumRequired))
        #expect(SpotifyPlayerService.wasNotCarriedOut(AuthError.missingToken))
    }

    // MARK: Resuming with no device

    @Test func playFindsADeviceWhenSpotifyWentIdle() async throws {
        spotify.stub("GET", "me/player", Self.state(isPlaying: false), .noContent)
        spotify.stub("PUT", "me/player/play", .error(404, reason: "NO_ACTIVE_DEVICE"), .noContent)
        let player = makePlayer()
        await player.pollOnce()
        resolver.device = "speaker"

        player.togglePlayPause()

        #expect(await waitUntil { spotify.requests("PUT", "me/player/play").count == 2 })
        #expect(resolver.asked == [true])
        let retry = try #require(spotify.requests("PUT", "me/player/play").last)
        #expect(retry.query["device_id"] == "speaker")
        #expect(retry.json?["context_uri"] as? String == "spotify:playlist:pl1")
        #expect((retry.json?["offset"] as? [String: String]) == ["uri": "spotify:track:tr1"])
        #expect(retry.json?["position_ms"] as? Int == 60_000)
        #expect(player.isPlaying)
        #expect(player.commandError == nil)
    }

    /// A seek meant for the song that's shown would land in the album's.
    @Test func theSongIsChangingUntilSpotifySaysWhatPlaysAfterAnAlbumStarts() async {
        spotify.stub("GET", "me", json: #"{"id": "me"}"#)
        spotify.stub("GET", "me/player", Self.state(isPlaying: true))
        spotify.stub("PUT", "me/player/play", .noContent)
        let player = makePlayer()
        player.start()
        defer { player.stop() }
        #expect(await waitUntil { player.track != nil })
        #expect(!player.isSongChanging)
        let playService = PlayService(api: spotify.api, onPlaybackChanged: { player.refreshSoon() })
        await spotify.tokens.hold()

        let album = Task { await playService.play(contextURI: "spotify:album:al1") }
        #expect(await waitUntil { playService.isStarting })
        await spotify.tokens.releaseAll()
        _ = await album.value
        #expect(!playService.isStarting)
        #expect(player.isSongChanging)
        #expect(await waitUntil { !player.isSongChanging })
    }

    /// The Pause was for the song before the album.
    @Test func startingAnAlbumDropsAPauseStillWaiting() async {
        spotify.stub("GET", "me", json: #"{"id": "me"}"#)
        spotify.stub("GET", "me/player", Self.state(isPlaying: false))
        spotify.stub("PUT", "me/player/play", .noContent)
        spotify.stub("PUT", "me/player/pause", .noContent)
        let player = makePlayer()
        player.start()
        defer { player.stop() }
        #expect(await waitUntil { player.track != nil })
        let playService = PlayService(api: spotify.api, onPlaybackChanged: { player.refreshSoon() })
        playService.onPlaybackStarting = { player.willStartPlayback() }
        await spotify.tokens.hold()
        let polls = await spotify.tokens.waiting

        player.togglePlayPause()
        #expect(await waitUntil { await spotify.tokens.waiting > polls })
        player.togglePlayPause()
        #expect(!player.isPlaying)
        let waiting = await spotify.tokens.waiting
        let album = Task { await playService.play(contextURI: "spotify:album:al1") }
        #expect(await waitUntil { await spotify.tokens.waiting > waiting })
        // The Play goes through first, which lets what waits behind it go.
        await spotify.tokens.releaseAll()
        _ = await album.value

        #expect(await waitUntil { spotify.requests("PUT", "me/player/play").count == 2 })
        try? await Task.sleep(for: .milliseconds(200))
        #expect(spotify.requests("PUT", "me/player/pause").isEmpty)
    }

    @Test func playWithNoDeviceToFindStaysPausedAndSaysWhy() async {
        spotify.stub("GET", "me/player", Self.state(isPlaying: false))
        spotify.stub("PUT", "me/player/play", .error(404, reason: "NO_ACTIVE_DEVICE"))
        let player = makePlayer()
        await player.pollOnce()

        player.togglePlayPause()

        #expect(await waitUntil { player.commandError != nil })
        #expect(player.commandError == SpotifyAPIError.noActiveDevice.localizedDescription)
        #expect(!player.isPlaying)
        #expect(spotify.requests("PUT", "me/player/play").count == 1)
    }

    @Test func aSongOutsideItsPlaylistResumesOnItsOwn() async throws {
        spotify.stub("PUT", "me/player/play", .error(404, message: "Not found"), .noContent)
        let song = UpNextTests.song("a")

        try await SpotifyPlayerService.resume(
            song,
            context: PlaybackContext(type: "playlist", uri: "spotify:playlist:pl1"),
            at: 5_000,
            on: "d1",
            api: spotify.api
        )

        let requests = spotify.requests("PUT", "me/player/play")
        #expect(requests.count == 2)
        #expect(requests.last?.json?["uris"] as? [String] == ["spotify:track:a"])
        #expect(requests.last?.json?["position_ms"] as? Int == 5_000)
    }

    // MARK: Polls

    @Test func anEarlierPollDoesntUndoALaterOne() async {
        let answers = Answers([Self.state("new"), Self.state("old")])
        spotify.stub("GET", "me/player", respond: { _ in answers.next() })
        let player = makePlayer()
        await spotify.tokens.hold()
        // The account is fetched first, once.
        let first = Task { await player.pollOnce() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        await spotify.tokens.releaseNewest()
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        let second = Task { await player.pollOnce() }
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })

        // The later one is answered first.
        await spotify.tokens.releaseNewest()
        await second.value
        #expect(player.track?.id == "new")
        await spotify.tokens.releaseAll()
        await first.value

        #expect(player.track?.id == "new")
    }

    /// Hands out responses in the order they're asked for.
    final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var responses: [StubResponse]
        init(_ responses: [StubResponse]) { self.responses = responses }
        func next() -> StubResponse { lock.withLock { responses.removeFirst() } }
    }

    @Test func saysWhetherSpotifyHasAnswered() async {
        spotify.stub("GET", "me/player", .failure(.notConnectedToInternet), Self.state())
        let player = makePlayer()

        await player.pollOnce()
        #expect(player.statusMessage != nil)
        #expect(!player.hasAnswered)

        await player.pollOnce()
        #expect(player.hasAnswered)
        player.stop()
        #expect(!player.hasAnswered)
    }

    /// The session ends, or Log Out is tapped, while the account is fetched.
    @Test(arguments: [true, false]) func signingOutDuringAPollLeavesNoMessage(isRevoked: Bool) async {
        let auth = SpotifyAuthService(storage: MemoryTokenStorage.signedIn(), session: spotify.session)
        let player = SpotifyPlayerService(api: spotify.api, auth: auth, followsAppVisibility: false)
        await spotify.tokens.hold()
        let poll = Task { await player.pollOnce() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        auth.logout()
        player.stop()
        if isRevoked { spotify.stub("GET", "me", .error(401)) }
        await spotify.tokens.releaseAll()
        await poll.value

        #expect(player.statusMessage == nil)
        #expect(spotify.requests("GET", "me/player").isEmpty)
    }

    @Test func aPollThatCantReachSpotifyDoesntAskTwice() async {
        spotify.stub("GET", "me", .failure(.timedOut))
        let player = makePlayer()

        await player.pollOnce()

        #expect(player.statusMessage != nil)
        #expect(spotify.requests("GET", "me/player").isEmpty)
    }

    /// For accounts missing from the app's user list.
    @Test func anAccountThatCantBeReadStillPolls() async {
        spotify.stub("GET", "me", .error(403))
        spotify.stub("GET", "me/player", Self.state())
        let player = makePlayer()

        await player.pollOnce()

        #expect(player.track?.id == "tr1")
    }

    @Test func aPodcastIsToldApartFromNothing() async {
        spotify.stub(
            "GET", "me/player",
            .json(#"{"is_playing": true, "progress_ms": 1000, "currently_playing_type": "episode", "item": null}"#),
            .json(#"{"is_playing": false, "progress_ms": 1000, "currently_playing_type": "episode", "item": null}"#)
        )
        let player = makePlayer()
        await player.pollOnce()
        #expect(player.isPlayingEpisode)
        await player.pollOnce()
        #expect(!player.isPlayingEpisode)
    }
}

@MainActor
@Suite("Command order")
struct CommandLanesTests {
    /// Commands that end when told to.
    final class Log {
        var started: [String] = []
        private var running: [String: CheckedContinuation<Void, Never>] = [:]

        func command(_ name: String) -> @MainActor () async -> Void {
            { @MainActor [self] in
                started.append(name)
                await withCheckedContinuation { running[name] = $0 }
            }
        }

        func end(_ name: String) {
            running.removeValue(forKey: name)?.resume()
        }
    }

    @Test func theNextWaitsAndOnlyTheNewestGoes() async {
        let lanes = CommandLanes()
        let log = Log()
        var dropped: [String] = []
        lanes.run(in: .volume, dropped: { dropped.append("10") }, log.command("10"))
        lanes.run(in: .volume, dropped: { dropped.append("20") }, log.command("20"))
        #expect(dropped.isEmpty)
        // 30 takes 20's place.
        lanes.run(in: .volume, dropped: { dropped.append("30") }, log.command("30"))
        #expect(dropped == ["20"])
        #expect(await waitUntil { log.started == ["10"] })

        log.end("10")
        #expect(await waitUntil { log.started == ["10", "30"] })
        log.end("30")

        #expect(await waitUntil { !lanes.isBusy(.volume) })
        lanes.run(in: .volume, log.command("40"))
        #expect(await waitUntil { log.started.last == "40" })
        log.end("40")
        #expect(dropped == ["20"])
    }

    @Test func kindsDontWaitForEachOther() async {
        let lanes = CommandLanes()
        let log = Log()
        lanes.run(in: .volume, log.command("volume"))
        lanes.run(in: .playPause, log.command("pause"))
        #expect(await waitUntil { Set(log.started) == ["volume", "pause"] })
        log.end("volume")
        log.end("pause")
    }

    @Test func loggingOutDropsWhatWaits() async {
        let lanes = CommandLanes()
        let log = Log()
        lanes.run(in: .seek, log.command("a"))
        var dropped = 0
        lanes.run(in: .seek, dropped: { dropped += 1 }, log.command("b"))
        lanes.dropAllWaiting()
        #expect(dropped == 1)
        #expect(await waitUntil { log.started == ["a"] })
        log.end("a")
        try? await Task.sleep(for: .milliseconds(30))
        #expect(log.started == ["a"])
    }
}

@MainActor
@Suite("Short messages")
struct MessageTimerTests {
    @Test func theSameMessageAgainStaysItsFullTimeAndIsReadOutAgain() async {
        var spoken: [String] = []
        let timer = MessageTimer(.milliseconds(300)) { spoken.append($0) }
        var isShown = true
        timer.shown("No device") { isShown = false }
        try? await Task.sleep(for: .milliseconds(200))
        timer.shown("No device") { isShown = false }

        // The first one's time is up.
        try? await Task.sleep(for: .milliseconds(180))
        #expect(isShown)
        #expect(await waitUntil { !isShown })
        #expect(spoken == ["No device", "No device"])
    }

    @Test func playbackErrorsShowInTheToastToo() {
        #expect(ToastMessage.shown(error: nil, playbackError: "No device", confirmation: "Added") == ToastMessage(text: "No device", isError: true))
        #expect(ToastMessage.shown(error: "Offline", playbackError: "No device", confirmation: nil)?.text == "Offline")
        #expect(ToastMessage.shown(error: nil, playbackError: nil, confirmation: "Added") == ToastMessage(text: "Added", isError: false))
        #expect(ToastMessage.shown(error: nil, playbackError: nil, confirmation: nil) == nil)
    }
}

@Suite("Progress bar drag")
struct ProgressScrubTests {
    @Test func lettingGoSeeksOnlyTheSongTheDragStartedOn() {
        let scrub = PlaybackProgressView.Scrub(trackID: "a", fraction: 0.4)
        #expect(scrub.seekTarget(trackID: "a", durationMs: 200_000) == 80_000)
        #expect(scrub.seekTarget(trackID: "b", durationMs: 100_000) == nil)
    }
}

#if os(macOS)
import AppKit

@Suite("Mac shortcuts")
struct TextCursorShortcutTests {
    @Test func onlyCommandWithASideArrowMovesTheCursor() {
        let arrowFlags: NSEvent.ModifierFlags = [.numericPad, .function]
        #expect(TextCursorShortcut.movesCursor(keyCode: 123, modifiers: arrowFlags.union(.command)))
        #expect(TextCursorShortcut.movesCursor(keyCode: 124, modifiers: arrowFlags.union(.command)))
        #expect(!TextCursorShortcut.movesCursor(keyCode: 124, modifiers: arrowFlags))
        #expect(!TextCursorShortcut.movesCursor(keyCode: 124, modifiers: arrowFlags.union([.command, .shift])))
        #expect(!TextCursorShortcut.movesCursor(keyCode: 49, modifiers: .command))
    }
}
#endif
