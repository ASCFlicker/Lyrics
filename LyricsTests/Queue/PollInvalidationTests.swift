import Combine
import Foundation
import Testing
@testable import Lyrics

/// What a poll announces to the views following the player, and what `UpNext` still hears.
@MainActor
@Suite("Poll invalidations")
struct PollInvalidationTests {
    final class Count {
        var changes = 0
        var polls = 0
        var cancellables = Set<AnyCancellable>()

        @MainActor init(_ player: SpotifyPlayerService) {
            player.objectWillChange.sink { [weak self] _ in self?.changes += 1 }.store(in: &cancellables)
            player.polled.sink { [weak self] in self?.polls += 1 }.store(in: &cancellables)
        }
    }

    let spotify = StubSpotify()

    init() {
        spotify.stub("GET", "me", json: #"{"id": "me"}"#)
    }

    func makePlayer() -> SpotifyPlayerService {
        SpotifyPlayerService(
            api: spotify.api,
            auth: SpotifyAuthService(storage: MemoryTokenStorage.signedIn(), session: spotify.session),
            followsAppVisibility: false,
            resolveDevice: { _, _ in nil }
        )
    }

    /// Spotify playing on from `progressMs` as of now, so the position moves with every poll.
    func playOn(from progressMs: Int) {
        let start = Date()
        let body = String(decoding: SpotifyPlayerServiceTests.state(progressMs: 123_456).body, as: UTF8.self)
        spotify.stub("GET", "me/player") { _ in
            let now = progressMs + Int(Date().timeIntervalSince(start) * 1000)
            return .json(body.replacingOccurrences(of: "123456", with: String(now)))
        }
    }

    func stubOther(_ type: String, isPlaying: Bool = true, progressMs: Int = 1000) {
        spotify.stub("GET", "me/player", json: #"""
        {"is_playing": \#(isPlaying), "progress_ms": \#(progressMs), "currently_playing_type": "\#(type)", "item": null}
        """#)
    }

    @Test func pollsOfASongPlayingOnAnnounceNothing() async {
        playOn(from: 60_000)
        let player = makePlayer()
        await player.pollOnce()
        let count = Count(player)

        for _ in 0..<10 {
            await player.pollOnce()
            try? await Task.sleep(for: .milliseconds(10))
        }

        #expect(count.changes == 0)
        #expect(count.polls == 10)
        #expect(player.interpolatedProgressMs >= 60_100)
    }

    @Test func pollsOfAPausedSongAnnounceNothingEvenOnceSpotifyDropsIt() async {
        spotify.stub("GET", "me/player", SpotifyPlayerServiceTests.state(isPlaying: false))
        let player = makePlayer()
        await player.pollOnce()
        let count = Count(player)

        for _ in 0..<3 { await player.pollOnce() }
        spotify.stub("GET", "me/player", .noContent)
        for _ in 0..<3 { await player.pollOnce() }

        #expect(count.changes == 0)
        #expect(count.polls == 6)
        #expect(player.track?.id == "tr1")
        #expect(player.progressMs == 60_000)
    }

    @Test func failingPollsAnnounceTheErrorOnceButAreStillHeard() async {
        playOn(from: 60_000)
        let player = makePlayer()
        await player.pollOnce()
        spotify.stub("GET", "me/player", .failure(.notConnectedToInternet))
        let count = Count(player)

        for _ in 0..<3 { await player.pollOnce() }

        #expect(count.changes == 1)
        #expect(count.polls == 3)
        #expect(player.statusMessage != nil)
    }

    @Test func episodesAreToldFromAdsAndPauses() async {
        stubOther("episode")
        let player = makePlayer()
        await player.pollOnce()
        #expect(player.isPlayingEpisode)
        let count = Count(player)
        stubOther("episode", progressMs: 9000)
        await player.pollOnce()
        #expect(count.changes == 0)
        #expect(count.polls > 0)
        #expect(player.interpolatedProgressMs >= 9000)

        stubOther("ad")
        await player.pollOnce()
        #expect(!player.isPlayingEpisode)

        stubOther("episode")
        await player.pollOnce()
        #expect(player.isPlayingEpisode)

        spotify.stub("GET", "me/player/devices", json: #"{"devices": []}"#)
        stubOther("episode", isPlaying: false)
        await player.pollOnce()
        #expect(!player.isPlayingEpisode)
    }

    @Test func realChangesAreAnnounced() async {
        playOn(from: 60_000)
        let player = makePlayer()
        await player.pollOnce()
        let count = Count(player)
        func announces(_ response: StubResponse) async -> Bool {
            let before = count.changes
            spotify.stub("GET", "me/player", response)
            await player.pollOnce()
            return count.changes > before
        }

        #expect(await announces(SpotifyPlayerServiceTests.state(progressMs: 100_000)))
        #expect(abs(player.interpolatedProgressMs - 100_000) < 1000)
        #expect(await announces(SpotifyPlayerServiceTests.state(progressMs: 100_000, shuffle: true)))
        #expect(player.options?.shuffle == true)
        #expect(await announces(SpotifyPlayerServiceTests.state(isPlaying: false, progressMs: 100_000, shuffle: true)))
        #expect(!player.isPlaying)
        #expect(await announces(SpotifyPlayerServiceTests.state(isPlaying: false, progressMs: 90_000, shuffle: true)))
        #expect(player.progressMs == 90_000)
        // The same song with another name.
        let renamed = String(decoding: SpotifyPlayerServiceTests.state(isPlaying: false, progressMs: 90_000, shuffle: true).body, as: UTF8.self)
            .replacingOccurrences(of: #""name": "Song""#, with: #""name": "Renamed""#)
        #expect(await announces(.json(renamed)))
        #expect(player.track?.name == "Renamed")
    }

    /// A song starting over at the very position last published is still a new position.
    @Test func aRestartAtTheSamePositionIsAnnounced() async {
        spotify.stub("GET", "me/player", SpotifyPlayerServiceTests.state(progressMs: 1000))
        let player = makePlayer()
        await player.pollOnce()
        try? await Task.sleep(for: .milliseconds(700))
        let count = Count(player)

        await player.pollOnce()

        #expect(count.changes == 1)
        #expect(player.interpolatedProgressMs < 1500)
    }

    /// Equal polls are all that tell `UpNext` the song has come near its end.
    @Test func upNextHandsOverOnAPollThatAnnouncesNothing() async {
        final class Clock: @unchecked Sendable {
            private let lock = NSLock()
            private var current = Date()
            func now() -> Date { lock.withLock { current } }
            func advance(by seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
        }
        let clock = Clock()
        let start = clock.now()
        let body = String(decoding: SpotifyPlayerServiceTests.state(progressMs: 123_456).body, as: UTF8.self)
        spotify.stub("GET", "me/player") { _ in
            let now = 179_600 + Int(clock.now().timeIntervalSince(start) * 1000)
            return .json(body.replacingOccurrences(of: "123456", with: String(now)))
        }
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = UpNext(api: spotify.api, defaults: nil, now: { clock.now() }, isDemo: false, report: { _ in })
        let player = SpotifyPlayerService(
            api: spotify.api,
            auth: SpotifyAuthService(storage: MemoryTokenStorage.signedIn(), session: spotify.session),
            followsAppVisibility: false,
            resolveDevice: { _, _ in nil },
            now: { clock.now() }
        )
        upNext.follow(player, queue: PlayerQueue(api: spotify.api))
        // Hand-off is due with 20 s of the 200 left; hold before crossing 180 s so the
        // initial poll cannot already trigger it under main-actor load.
        await player.pollOnce()
        #expect(await waitUntil { upNext.player.track != nil })
        #expect(upNext.hold(UpNextTests.song("a")))
        #expect(spotify.requests("POST", "me/player/queue").isEmpty)
        clock.advance(by: 0.5)
        try? await Task.sleep(for: .milliseconds(500))
        #expect(spotify.requests("POST", "me/player/queue").isEmpty)
        let count = Count(player)

        let polledAt = ContinuousClock.now
        await player.pollOnce()

        #expect(count.changes == 0)
        #expect(await waitUntil { !spotify.requests("POST", "me/player/queue").isEmpty })
        #expect(ContinuousClock.now - polledAt >= .milliseconds(50))
    }
}
