import Foundation
import Testing
@testable import Lyrics

@MainActor
@Suite("Player queue")
struct PlayerQueueTests {
    let spotify = StubSpotify()

    final class Clock {
        var now = Date(timeIntervalSince1970: 1_000_000)
    }

    func makeQueue(clock: Clock = Clock()) -> PlayerQueue {
        PlayerQueue(api: spotify.api, now: { clock.now })
    }

    @Test func skipsEpisodesTheQueueCannotShow() async throws {
        spotify.stub("GET", "me/player/queue", fixture: "queue")
        let queue = makeQueue()

        let tracks = try await queue.upcoming(after: "tr1", maxAge: 10)

        #expect(tracks.map(\.id) == ["tr2", "tr3"])
        #expect(queue.upNext.map(\.id) == ["tr2", "tr3"])
        #expect(queue.loadedFor == "tr1")
        #expect(queue.hasLoaded)
        #expect(!queue.isLoading)
    }

    /// Next would play the episode, not the first song shown.
    @Test(arguments: [true, false]) func anEpisodeThatComesFirstIsWhatsNext(isFirst: Bool) async throws {
        let song = #"{"id": "a", "uri": "spotify:track:a", "name": "A", "duration_ms": 1000, "artists": [], "album": {"name": "Album", "images": []}}"#
        let episode = #"{"id": "ep1", "uri": "spotify:episode:ep1", "name": "Episode", "duration_ms": 1000, "type": "episode"}"#
        spotify.stub("GET", "me/player/queue", json: #"{"queue": [\#((isFirst ? [episode, song] : [song, episode]).joined(separator: ","))]}"#)
        let queue = makeQueue()

        _ = try await queue.upcoming(after: "now", maxAge: 0)

        #expect(queue.upNext.map(\.id) == ["a"])
        #expect(queue.next?.id == (isFirst ? nil : "a"))
        queue.reset()
        #expect(queue.next == nil)
    }

    @Test func freshAnswerIsReused() async throws {
        spotify.stub("GET", "me/player/queue", fixture: "queue")
        let clock = Clock()
        let queue = makeQueue(clock: clock)

        _ = try await queue.upcoming(after: "tr1", maxAge: 30)
        clock.now += 20
        _ = try await queue.upcoming(after: "tr1", maxAge: 30)

        #expect(spotify.requests("GET", "me/player/queue").count == 1)

        // Too old for this caller.
        _ = try await queue.upcoming(after: "tr1", maxAge: 3)
        #expect(spotify.requests("GET", "me/player/queue").count == 2)
    }

    @Test func newSongFetchesAgain() async throws {
        spotify.stub("GET", "me/player/queue", fixture: "queue")
        let queue = makeQueue()

        _ = try await queue.upcoming(after: "tr1", maxAge: 30)
        _ = try await queue.upcoming(after: "tr2", maxAge: 30)

        #expect(spotify.requests("GET", "me/player/queue").count == 2)
        #expect(queue.loadedFor == "tr2")
    }

    @Test func invalidateForcesAFetch() async throws {
        spotify.stub("GET", "me/player/queue", fixture: "queue")
        let queue = makeQueue()

        _ = try await queue.upcoming(after: "tr1", maxAge: 30)
        queue.invalidate()
        _ = try await queue.upcoming(after: "tr1", maxAge: 30)

        #expect(spotify.requests("GET", "me/player/queue").count == 2)
    }

    @Test func aNewOrderReplacesTheOldAnswerEvenOneOnItsWay() async throws {
        spotify.stub(
            "GET", "me/player/queue",
            .fixture("queue"),
            .json(#"{"queue": []}"#)
        )
        let queue = makeQueue()
        await spotify.tokens.hold()
        // Asked before shuffle was turned on.
        let old = Task { try? await queue.upcoming(after: "tr1", maxAge: 30) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        queue.orderChanged()
        #expect(queue.orderCount == 1)
        await spotify.tokens.releaseAll()
        #expect(await old.value == nil)
        #expect(!queue.isLoading)

        _ = try await queue.upcoming(after: "tr1", maxAge: 30)
        queue.orderChanged()
        let before = spotify.requests("GET", "me/player/queue").count
        _ = try await queue.upcoming(after: "tr1", maxAge: 30)
        #expect(spotify.requests("GET", "me/player/queue").count == before + 1)
    }

    @Test func callersAskingTogetherShareOneRequest() async throws {
        spotify.stub("GET", "me/player/queue", fixture: "queue")
        let queue = makeQueue()

        async let sheet = queue.upcoming(after: "tr1", maxAge: 0)
        async let coordinator = queue.upcoming(after: "tr1", maxAge: 0)
        let (a, b) = try await (sheet, coordinator)

        #expect(a == b)
        #expect(spotify.requests("GET", "me/player/queue").count == 1)
    }

    @Test func failureKeepsTheLastAnswer() async throws {
        spotify.stub("GET", "me/player/queue", .fixture("queue"), .error(500, message: "Server error"))
        let queue = makeQueue()

        _ = try await queue.upcoming(after: "tr1", maxAge: 0)
        await #expect(throws: SpotifyAPIError.self) {
            try await queue.upcoming(after: "tr1", maxAge: 0)
        }

        #expect(queue.upNext.map(\.id) == ["tr2", "tr3"])
        #expect(!queue.isLoading)
    }

    @Test func resetForgetsEverything() async throws {
        spotify.stub("GET", "me/player/queue", fixture: "queue")
        let queue = makeQueue()
        _ = try await queue.upcoming(after: "tr1", maxAge: 30)

        queue.reset()

        #expect(queue.upNext.isEmpty)
        #expect(!queue.hasLoaded)
        #expect(queue.loadedFor == nil)
    }

    @Test func trackChangeDuringInFlightFetchReplacesStaleRequest() async throws {
        spotify.stub("GET", "me/player/queue", .json(#"{"queue": []}"#))
        let queue = makeQueue()
        await spotify.tokens.hold()

        let first = Task { try? await queue.upcoming(after: "tr1", maxAge: 3) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        let second = Task { try await queue.upcoming(after: "tr2", maxAge: 3) }
        for _ in 0..<5 {
            await Task.yield()
        }
        await spotify.tokens.releaseAll()

        let firstTracks = await first.value
        let secondTracks = try await second.value
        #expect(firstTracks == nil)
        #expect(secondTracks.isEmpty)
        #expect(queue.loadedFor == "tr2")
        #expect(!queue.isLoading)
    }

    @Test func resetTellsAnOpenQueueToLoadAgain() async throws {
        spotify.stub("GET", "me/player/queue", fixture: "queue")
        let queue = makeQueue()
        _ = try await queue.upcoming(after: "tr1", maxAge: 30)
        let before = queue.resetCount

        queue.reset()

        #expect(queue.resetCount == before + 1)
        // The queue view loads again for the same song, and it goes to Spotify.
        _ = try await queue.upcoming(after: "tr1", maxAge: 3)
        #expect(spotify.requests("GET", "me/player/queue").count == 2)
        #expect(queue.loadedFor == "tr1")
    }
}
