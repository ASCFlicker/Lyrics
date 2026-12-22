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
            resolveDevice: { [resolver] canAsk in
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
        #expect(!lanes.run(in: .volume, log.command("10")))
        #expect(!lanes.run(in: .volume, log.command("20")))
        // 30 takes 20's place.
        #expect(lanes.run(in: .volume, log.command("30")))
        #expect(await waitUntil { log.started == ["10"] })

        log.end("10")
        #expect(await waitUntil { log.started == ["10", "30"] })
        log.end("30")

        // The lane is free again.
        #expect(await waitUntil { lanes.run(in: .volume, log.command("40")); return log.started.last == "40" })
        log.end("40")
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
        lanes.run(in: .seek, log.command("b"))
        #expect(lanes.dropWaiting() == 1)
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
