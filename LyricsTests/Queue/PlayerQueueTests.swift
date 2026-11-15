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
}
