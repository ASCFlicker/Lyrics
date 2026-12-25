import Foundation
import Testing
@testable import Lyrics

@MainActor
@Suite("PlayService")
struct PlayServiceTests {
    let spotify = StubSpotify()
    var nudges = Counter()

    final class Counter { var count = 0 }

    final class PickingResolver: ActiveDeviceResolver {
        var device: String?
        var calls = 0
        init(device: String?) { self.device = device }
        func resolveNoActiveDevice(isWanted: @escaping @MainActor () -> Bool) async -> String? {
            calls += 1
            return device
        }
    }

    func makeService(resolver: ActiveDeviceResolver? = nil) -> PlayService {
        let nudges = nudges
        return PlayService(api: spotify.api, deviceResolver: resolver) { nudges.count += 1 }
    }

    @Test func playContextFromATrack() async throws {
        spotify.stub("PUT", "me/player/play", .noContent)
        let service = makeService()

        await service.play(contextURI: "spotify:playlist:pl1", offset: .position(3))

        let json = try #require(spotify.requests.first?.json)
        #expect(json["context_uri"] as? String == "spotify:playlist:pl1")
        #expect((json["offset"] as? [String: Int]) == ["position": 3])
        #expect(service.errorMessage == nil)
        // Now Playing is asked to catch up.
        #expect(nudges.count == 1)
    }

    @Test func playTrackURIs() async throws {
        spotify.stub("PUT", "me/player/play", .noContent)
        let service = makeService()

        await service.play(trackURIs: ["spotify:track:a", "spotify:track:b"], startingAt: 1)

        let json = try #require(spotify.requests.first?.json)
        #expect(json["uris"] as? [String] == ["spotify:track:a", "spotify:track:b"])
        #expect((json["offset"] as? [String: Int]) == ["position": 1])
    }

    @Test func longListsAreCutToAWindowAroundTheStart() {
        let uris = (0..<250).map { "spotify:track:\($0)" }

        let start = PlayService.window(of: uris, around: 0)
        #expect(start.uris.count == PlayService.maxURIs)
        #expect(start.uris.first == "spotify:track:0")
        #expect(start.start == 0)

        let middle = PlayService.window(of: uris, around: 120)
        #expect(middle.uris.count == PlayService.maxURIs)
        #expect(middle.uris[middle.start] == "spotify:track:120")
        #expect(middle.start == 10)

        let end = PlayService.window(of: uris, around: 249)
        #expect(end.uris.last == "spotify:track:249")
        #expect(end.uris[end.start] == "spotify:track:249")

        let short = PlayService.window(of: ["a", "b"], around: 9)
        #expect(short.uris == ["a", "b"])
        #expect(short.start == 1)
    }

    @Test func addToQueueConfirmsWithoutNudging() async throws {
        spotify.stub("POST", "me/player/queue", .noContent)
        let service = makeService()

        await service.addToQueue(uri: "spotify:track:tr1")

        #expect(spotify.requests.first?.query["uri"] == "spotify:track:tr1")
        #expect(service.confirmation == "Added to queue")
        #expect(nudges.count == 0)
    }

    // MARK: Up Next

    static func song(_ id: String) -> Track {
        Track(id: id, name: id, durationMs: 200_000, artists: [Artist(name: "A")], album: Album(name: "Album", images: []))
    }

    @Test func aSongQueuedWhileOneIsLoadedWaitsInUpNext() async {
        let upNext = UpNext(api: spotify.api, defaults: nil, isDemo: false, report: { _ in })
        upNext.update(UpNextPlayerState(track: Self.song("now"), isPlaying: true, progressMs: 0))
        let service = PlayService(api: spotify.api, onPlaybackChanged: {}, upNext: upNext)

        let queued = await service.addToQueue(Self.song("a"))

        #expect(queued)
        #expect(spotify.requests.isEmpty)
        #expect(upNext.songs.map(\.trackID) == ["a"])
        #expect(service.confirmation == "Added to queue")
    }

    @Test func aSongQueuedWithNothingLoadedGoesStraightToSpotify() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = UpNext(api: spotify.api, defaults: nil, isDemo: false, report: { _ in })
        let service = PlayService(api: spotify.api, onPlaybackChanged: {}, upNext: upNext)

        let queued = await service.addToQueue(Self.song("a"))

        #expect(queued)
        #expect(spotify.requests.first?.query["uri"] == "spotify:track:a")
        #expect(upNext.songs.isEmpty)
    }

    @Test func anEpisodeQueuedAfterHeldSongsGoesAfterThem() async {
        // Spotify adds to the end of its queue: the episode mustn't get there before songs
        // queued ahead of it.
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = UpNext(api: spotify.api, defaults: nil, isDemo: false, report: { _ in })
        upNext.update(UpNextPlayerState(track: Self.song("now"), isPlaying: true, progressMs: 0))
        let service = PlayService(api: spotify.api, onPlaybackChanged: {}, upNext: upNext)
        await service.addToQueue(Self.song("a"))
        await service.addToQueue(Self.song("b"))

        let queued = await service.addToQueue(uri: "spotify:episode:e")

        #expect(queued)
        #expect(spotify.requests("POST", "me/player/queue").map { $0.query["uri"] } == ["spotify:track:a", "spotify:track:b", "spotify:episode:e"])
        #expect(upNext.songs.isEmpty)
        #expect(upNext.handedOff?.song.trackID == "b")
    }

    @Test func anEpisodeWaitsForTheLastHeldSongOnItsWay() async {
        // The last held song left the list as it went, so the list is empty, but the episode
        // still goes after it, even when it fails and goes again.
        final class Attempts: @unchecked Sendable {
            let lock = NSLock()
            var count = 0
            func next() -> Int { lock.withLock { count += 1; return count } }
        }
        let attempts = Attempts()
        spotify.stub("POST", "me/player/queue") { request in
            guard request.query["uri"] == "spotify:track:a" else { return .noContent }
            return attempts.next() == 1 ? .failure(.notConnectedToInternet) : .noContent
        }
        let upNext = UpNext(api: spotify.api, defaults: nil, isDemo: false, report: { _ in })
        let current = Self.song("now")
        upNext.update(UpNextPlayerState(track: current, isPlaying: true, progressMs: 0))
        let service = PlayService(api: spotify.api, onPlaybackChanged: {}, upNext: upNext)
        await service.addToQueue(Self.song("a"))
        let handOff = upNext.update(UpNextPlayerState(track: current, isPlaying: true, progressMs: current.durationMs - 15_000))
        #expect(handOff != nil)
        #expect(upNext.songs.isEmpty)

        await service.addToQueue(uri: "spotify:episode:e")

        #expect(spotify.requests("POST", "me/player/queue").map { $0.query["uri"] } == ["spotify:track:a", "spotify:track:a", "spotify:episode:e"])
        #expect(upNext.songs.isEmpty)
    }

    @Test func aSongTheListWontTakeDoesntSendTheHeldOnes() async {
        // A local file goes to Spotify, which refuses it, without the held songs going first.
        spotify.stub("POST", "me/player/queue", .error(400, message: "Invalid URI"))
        let upNext = UpNext(api: spotify.api, defaults: nil, isDemo: false, report: { _ in })
        upNext.update(UpNextPlayerState(track: Self.song("now"), isPlaying: true, progressMs: 0))
        let service = PlayService(api: spotify.api, onPlaybackChanged: {}, upNext: upNext)
        await service.addToQueue(Self.song("a"))
        let local = Track(id: "", name: "Demo", durationMs: 1000, artists: [], album: Album(name: "", images: []), uri: "spotify:local:Me:Demos:Demo:1")

        await service.addToQueue(local)

        #expect(spotify.requests("POST", "me/player/queue").map { $0.query["uri"] } == ["spotify:local:Me:Demos:Demo:1"])
        #expect(upNext.songs.map(\.trackID) == ["a"])
    }

    @Test func withoutUpNextASongGoesStraightToSpotify() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let service = makeService()

        await service.addToQueue(Self.song("a"))

        #expect(spotify.requests.first?.query["uri"] == "spotify:track:a")
    }

    @Test func shuffleTurnsShuffleOnThenPlays() async throws {
        spotify.stub("PUT", "me/player/shuffle", .noContent)
        spotify.stub("PUT", "me/player/play", .noContent)
        let service = makeService()

        await service.shuffle(contextURI: "spotify:album:al1")

        #expect(spotify.requests.map(\.path) == ["me/player/shuffle", "me/player/play"])
        #expect(spotify.requests.first?.query["state"] == "true")
    }

    @Test func noActiveDeviceWithoutAResolverShowsTheMessage() async throws {
        spotify.stub("PUT", "me/player/play", .error(404, reason: "NO_ACTIVE_DEVICE"))
        let service = makeService()

        await service.play(contextURI: "spotify:album:al1")

        #expect(service.errorMessage == "Open Spotify on a device first")
        #expect(spotify.requests.count == 1)
        #expect(nudges.count == 0)
    }

    @Test func noActiveDeviceRetriesOnceOnTheResolvedDevice() async throws {
        spotify.stub("PUT", "me/player/play", .error(404, reason: "NO_ACTIVE_DEVICE"), .noContent)
        let resolver = PickingResolver(device: "phone")
        let service = makeService(resolver: resolver)

        await service.play(contextURI: "spotify:album:al1")

        #expect(resolver.calls == 1)
        #expect(spotify.requests.map { $0.query["device_id"] } == [nil, "phone"])
        #expect(service.errorMessage == nil)
        #expect(nudges.count == 1)
    }

    @Test func retryHappensOnlyOnce() async throws {
        spotify.stub("PUT", "me/player/play", .error(404, reason: "NO_ACTIVE_DEVICE"))
        let resolver = PickingResolver(device: "phone")
        let service = makeService(resolver: resolver)

        await service.play(contextURI: "spotify:album:al1")

        #expect(spotify.requests.count == 2)
        #expect(resolver.calls == 1)
        #expect(service.errorMessage == "Open Spotify on a device first")
    }

    @Test func otherErrorsSkipTheResolver() async throws {
        spotify.stub("PUT", "me/player/play", .error(403, reason: "PREMIUM_REQUIRED"))
        let resolver = PickingResolver(device: "phone")
        let service = makeService(resolver: resolver)

        await service.play(contextURI: "spotify:album:al1")

        #expect(resolver.calls == 0)
        #expect(service.errorMessage == "Playback control needs Spotify Premium")
    }

    @Test func emptyListDoesNothing() async {
        let service = makeService()
        await service.play(trackURIs: [])
        await service.shuffle(trackURIs: [])
        #expect(spotify.requests.isEmpty)
    }

    @Test func shuffleWithoutActiveDeviceResolvesOnceAndTargetsChosenDevice() async throws {
        spotify.stub("PUT", "me/player/shuffle", .error(404, message: "No active device"), .noContent)
        spotify.stub("PUT", "me/player/play", .noContent)
        let resolver = PickingResolver(device: "dev-1")
        let service = makeService(resolver: resolver)

        await service.shuffle(contextURI: "spotify:album:al1")

        #expect(resolver.calls == 1)
        let shuffleRequests = spotify.requests("PUT", "me/player/shuffle")
        #expect(shuffleRequests.count == 2)
        #expect(shuffleRequests.last?.query["device_id"] == "dev-1")
        let playRequest = try #require(spotify.requests("PUT", "me/player/play").first)
        #expect(playRequest.query["device_id"] == "dev-1")
    }

    // MARK: Toast timing

    @Test func aRepeatedConfirmationStaysItsFullTime() async throws {
        spotify.stub("POST", "me/player/queue", .noContent)
        let service = PlayService(api: spotify.api, onPlaybackChanged: {}, confirmationDuration: .milliseconds(1000))

        // Two songs queued 0.6 s apart from Search show the same words twice.
        await service.addToQueue(uri: "spotify:track:a")
        try await Task.sleep(for: .milliseconds(600))
        await service.addToQueue(uri: "spotify:track:b")

        // The first one's time is up, but the second's isn't.
        try await Task.sleep(for: .milliseconds(600))
        #expect(service.confirmation == "Added to queue")

        try await Task.sleep(for: .milliseconds(1000))
        #expect(service.confirmation == nil)
    }

    @Test func aRepeatedErrorStaysItsFullTime() async throws {
        let service = PlayService(api: spotify.api, onPlaybackChanged: {}, errorDuration: .milliseconds(1000))

        service.announce(error: "Couldn't add to Liked Songs.")
        try await Task.sleep(for: .milliseconds(600))
        service.announce(error: "Couldn't add to Liked Songs.")

        try await Task.sleep(for: .milliseconds(600))
        #expect(service.errorMessage == "Couldn't add to Liked Songs.")

        try await Task.sleep(for: .milliseconds(1000))
        #expect(service.errorMessage == nil)
    }
}
