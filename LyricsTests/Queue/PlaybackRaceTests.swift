import Foundation
import Testing
@testable import Lyrics

/// Things that happen while a playback request is on its way.
@MainActor
@Suite("Playback races")
struct PlaybackRaceTests {
    final class Counter { var count = 0 }

    let spotify = StubSpotify()

    // MARK: Up Next

    @Test func aSongSeenPlayingIsntHeldAgainWhenItsAnswerIsLost() async {
        spotify.stub("POST", "me/player/queue", .failure(.networkConnectionLost))
        let upNext = UpNext(api: spotify.api, defaults: nil, isDemo: false, report: { _ in })
        let current = UpNextTests.song("now")
        let song = UpNextTests.song("a")
        upNext.update(UpNextTests.playing(current, left: 120))
        _ = upNext.hold(song)
        await spotify.tokens.hold()
        let handOff = upNext.update(UpNextTests.playing(current, left: 20))
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        upNext.update(UpNextTests.playing(song, left: 190))
        await spotify.tokens.releaseAll()
        let went = await handOff?.value

        #expect(went == true)
        #expect(upNext.songs.isEmpty)
        #expect(upNext.handedOff == nil)
    }

    /// Refused, so it was another copy of the song that played.
    @Test func aRefusedSongGoesBackThoughACopyOfItPlays() async {
        spotify.stub("POST", "me/player/queue", .error(403, message: "Restriction violated"))
        let upNext = UpNext(api: spotify.api, defaults: nil, isDemo: false, report: { _ in })
        let current = UpNextTests.song("now")
        let song = UpNextTests.song("a")
        upNext.update(UpNextTests.playing(current, left: 120))
        _ = upNext.hold(song)
        await spotify.tokens.hold()
        let handOff = upNext.update(UpNextTests.playing(current, left: 20))
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        upNext.update(UpNextTests.playing(song, left: 190))
        await spotify.tokens.releaseAll()
        _ = await handOff?.value

        #expect(upNext.songs.map(\.trackID) == ["a"])
    }

    @Test func aSongTakenToPlayDoesntComeBackToTheNextAccount() throws {
        let upNext = UpNext(api: spotify.api, defaults: nil, isDemo: false, report: { _ in })
        upNext.signedIn(as: "first")
        upNext.update(UpNextTests.playing(UpNextTests.song("now"), left: 120))
        _ = upNext.hold(UpNextTests.song("a"))
        let late = try #require(upNext.take(upNext.songs[0].id))
        upNext.reset()
        upNext.putBack(late.song, at: late.index)
        #expect(upNext.songs.isEmpty)

        // Put back before it's known who signed in, it goes with the earlier account's songs.
        upNext.signedIn(as: "first")
        upNext.update(UpNextTests.playing(UpNextTests.song("now"), left: 120))
        _ = upNext.hold(UpNextTests.song("b"))
        let early = try #require(upNext.take(upNext.songs[0].id))
        upNext.accountMayHaveChanged()
        upNext.putBack(early.song, at: early.index)
        #expect(upNext.songs.count == 1)
        upNext.signedIn(as: "second")
        #expect(upNext.songs.isEmpty)
    }

    /// Its playlist refused, and by then something else had been tapped, so it never played.
    @Test func aTappedSongOvertakenByAnotherPlayGoesBackInTheList() async throws {
        spotify.stub("PUT", "me/player/play") { request in
            request.json?["context_uri"] as? String == "spotify:playlist:pl1" ? .error(404, message: "Not found") : .noContent
        }
        let upNext = UpNext(api: spotify.api, defaults: nil, isDemo: false, report: { _ in })
        upNext.signedIn(as: "first")
        upNext.update(UpNextTests.playing(UpNextTests.song("now"), left: 120))
        for id in ["a", "b"] { _ = upNext.hold(UpNextTests.song(id)) }
        let service = PlayService(api: spotify.api, onPlaybackChanged: {}, currentSignIn: { 0 })
        let taken = try #require(upNext.take(upNext.songs[0].id))
        let context = PlaybackContext(type: "playlist", uri: "spotify:playlist:pl1")
        await spotify.tokens.hold()
        let tapped = Task { await upNext.playTaken(taken, context: context, with: service) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        let newer = Task { await service.play(contextURI: "spotify:album:al1") }
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        await spotify.tokens.releaseAll()
        await tapped.value

        #expect(await newer.value)
        #expect(spotify.requests("PUT", "me/player/play").allSatisfy { $0.json?["uris"] == nil })
        #expect(upNext.songs.map(\.trackID) == ["a", "b"])
    }

    // MARK: PlayService

    final class SignIn { var generation: Int? = 0 }

    /// Never answers, so a request stays on its way.
    final class SilentProtocol: URLProtocol {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var started = false
        static var hasStarted: Bool { lock.withLock { started } }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() { Self.lock.withLock { Self.started = true } }
        override func stopLoading() {}
    }

    /// Spotify may have started the song, so it mustn't go back in the list to play again.
    @Test func cancellingAPlayThatWasSentLeavesItsOutcomeUnknown() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SilentProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let service = PlayService(api: SpotifyAPI(session: session, tokens: spotify.tokens), onPlaybackChanged: {}, currentSignIn: { 0 })
        let play = Task { await service.playQueued(.track("spotify:track:a")) }
        #expect(await waitUntil { SilentProtocol.hasStarted })
        play.cancel()

        #expect(await play.value == .unknown)
    }

    @Test func aLateNoDeviceErrorDoesNotAskTheNewAccountForADevice() async {
        spotify.stub("PUT", "me/player/play", .error(404, reason: "NO_ACTIVE_DEVICE"))
        let signIn = SignIn()
        let resolver = PlayServiceTests.PickingResolver(device: "other")
        let service = PlayService(api: spotify.api, deviceResolver: resolver, onPlaybackChanged: {},
                                  currentSignIn: { signIn.generation })
        await spotify.tokens.hold()
        let play = Task { await service.play(contextURI: "spotify:album:al1") }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        signIn.generation = 2
        await spotify.tokens.releaseAll()
        #expect(await play.value == false)
        #expect(resolver.calls == 0)
    }

    @Test func aStalePlaylistResumeCannotStartTheTrackOnAnotherAccount() async {
        spotify.stub("PUT", "me/player/play", .error(404, message: "Not found"), .noContent)
        await #expect(throws: (any Error).self) {
            try await SpotifyPlayerService.resume(
                UpNextTests.song("a"), context: PlaybackContext(type: "playlist", uri: "spotify:playlist:pl1"),
                at: 5_000, on: "d1", api: spotify.api, isCurrent: { false }
            )
        }
        #expect(spotify.requests("PUT", "me/player/play").count == 1)
    }

    /// Something else was tapped before Spotify had turned shuffle on.
    @Test(arguments: [true, false]) func aShuffleOvertakenByAnotherPlayDoesntReplaceIt(isContext: Bool) async {
        spotify.stub("PUT", "me/player/shuffle", .noContent)
        spotify.stub("PUT", "me/player/play", .noContent)
        let service = PlayService(api: spotify.api, onPlaybackChanged: {}, currentSignIn: { 0 })
        await spotify.tokens.hold()
        let shuffle = Task {
            if isContext {
                await service.shuffle(contextURI: "spotify:album:al1")
            } else {
                await service.shuffle(trackURIs: ["spotify:track:a", "spotify:track:b"])
            }
        }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        let play = Task { await service.play(contextURI: "spotify:album:al2") }
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        await spotify.tokens.releaseAll()
        await shuffle.value

        #expect(await play.value)
        #expect(spotify.requests("PUT", "me/player/play").map { $0.json?["context_uri"] as? String } == ["spotify:album:al2"])
    }

    @Test func aShuffleEndingAfterAnotherSignInPlaysNothing() async {
        spotify.stub("PUT", "me/player/shuffle", .noContent)
        spotify.stub("PUT", "me/player/play", .noContent)
        let signIn = SignIn()
        let nudges = Counter()
        let service = PlayService(
            api: spotify.api,
            onPlaybackChanged: { nudges.count += 1 },
            currentSignIn: { signIn.generation }
        )
        await spotify.tokens.hold()
        let shuffle = Task { await service.shuffle(contextURI: "spotify:album:al1") }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        signIn.generation = 2
        await spotify.tokens.releaseAll()
        await shuffle.value

        #expect(spotify.requests("PUT", "me/player/play").isEmpty)
        #expect(nudges.count == 0)
    }

    @Test func aFailureAfterAnotherSignInSaysNothing() async {
        spotify.stub("PUT", "me/player/play", .error(500, message: "Oops"))
        let signIn = SignIn()
        let service = PlayService(api: spotify.api, onPlaybackChanged: {}, currentSignIn: { signIn.generation })
        await spotify.tokens.hold()
        let play = Task { await service.play(contextURI: "spotify:album:al1") }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        signIn.generation = 2
        await spotify.tokens.releaseAll()

        #expect(await play.value == false)
        #expect(service.errorMessage == nil)
    }

    @Test func anotherErrorDoesntStopAShuffle() async {
        spotify.stub("PUT", "me/player/shuffle", .noContent)
        spotify.stub("PUT", "me/player/play", .noContent)
        let service = PlayService(api: spotify.api, onPlaybackChanged: {})
        await spotify.tokens.hold()
        let shuffle = Task { await service.shuffle(contextURI: "spotify:album:al1") }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        service.announce(error: "Couldn't add to Liked Songs.")
        await spotify.tokens.releaseAll()
        await shuffle.value

        #expect(spotify.requests("PUT", "me/player/play").count == 1)
    }

    @Test func anotherErrorDoesntReplayAQueuedSongOnItsOwn() async {
        spotify.stub("PUT", "me/player/play", .noContent)
        let service = PlayService(api: spotify.api, onPlaybackChanged: {})
        let playback = QueuePlayback.context("spotify:playlist:pl1", startingAt: "spotify:track:a")
        await spotify.tokens.hold()
        let play = Task { await playback.play(with: service) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        service.announce(error: "Couldn't give Spotify your next song.")
        await spotify.tokens.releaseAll()

        #expect(await play.value)
        #expect(spotify.requests("PUT", "me/player/play").count == 1)
    }

    @Test func aLateQueueFailureCannotRetryOnTheNextAccount() async {
        spotify.stub("PUT", "me/player/play", .error(404, message: "Not found"), .noContent)
        let signIn = SignIn()
        let service = PlayService(api: spotify.api, onPlaybackChanged: {}, currentSignIn: { signIn.generation })
        let playback = QueuePlayback.context("spotify:playlist:pl1", startingAt: "spotify:track:song")
        await spotify.tokens.hold()
        let playing = Task { await playback.play(with: service) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        signIn.generation = 2
        service.announce(error: "Couldn't add to Liked Songs.")
        await spotify.tokens.releaseAll()

        #expect(await playing.value == false)
        #expect(spotify.requests("PUT", "me/player/play").count == 1)
        #expect(service.errorMessage == "Couldn't add to Liked Songs.")
    }

    // MARK: Queue

    @Test func aFetchFromBeforePlaybackChangedIsReplaced() async throws {
        spotify.stub("GET", "me/player/queue", fixture: "queue")
        let queue = PlayerQueue(api: spotify.api)
        await spotify.tokens.hold()
        let first = Task { try? await queue.upcoming(after: "tr1", maxAge: 30) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        queue.invalidate()
        // So an open queue that was waiting for it loads again.
        #expect(queue.orderCount == 1)
        let second = Task { try await queue.upcoming(after: "tr1", maxAge: 30) }
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        await spotify.tokens.releaseAll()

        #expect(await first.value == nil)
        #expect(try await second.value.map(\.id) == ["tr2", "tr3"])
        #expect(!queue.isLoading)
    }

    @Test func aFetchFromBeforePlaybackChangedIsntReusedLater() async throws {
        spotify.stub("GET", "me/player/queue", fixture: "queue")
        let queue = PlayerQueue(api: spotify.api)
        await spotify.tokens.hold()
        var published = false
        queue.onLoad = { _, _ in published = true }
        let first = Task { try? await queue.upcoming(after: "tr1", maxAge: 30) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        queue.invalidate()
        await spotify.tokens.releaseAll()
        #expect(await first.value == nil)
        #expect(!published)
        #expect(!queue.hasLoaded)
        _ = try await queue.upcoming(after: "tr1", maxAge: 30)

        #expect(spotify.requests("GET", "me/player/queue").count == 2)
    }

    // MARK: Devices

    func makeStore(nudges: Counter = Counter()) -> DeviceStore {
        DeviceStore(
            api: spotify.api,
            isThisDevice: { _ in false },
            refreshAfterTransfer: nil,
            onPlaybackChanged: { nudges.count += 1 }
        )
    }

    @Test func aListFromBeforeATransferKeepsTheNewDeviceActive() async throws {
        spotify.stub("GET", "me/player/devices", fixture: "devices")
        spotify.stub("PUT", "me/player", .noContent)
        let store = makeStore()
        await store.refresh()
        let phone = try #require(store.devices.first { $0.deviceID == "dev-phone" })
        await spotify.tokens.hold()
        let reload = Task { await store.refresh(force: true) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        // The transfer goes through while the list is still on its way.
        await spotify.tokens.hold(after: 1)
        #expect(await store.transfer(to: phone, play: false))
        await spotify.tokens.releaseAll()
        await reload.value

        #expect(store.activeDevice?.deviceID == "dev-phone")
        #expect(store.devices.filter(\.isActive).count == 1)
    }

    /// Someone else signs in while the picker is up.
    final class SwitchingChooser: DeviceChooser {
        func chooseDevice(from store: DeviceStore) async -> ConnectDevice? {
            let device = store.playableDevices.first
            store.reset()
            return device
        }
    }

    @Test func aDevicePickedForAnEarlierAccountIsntUsed() async {
        spotify.stub("GET", "me/player/devices", fixture: "devices")
        spotify.stub("PUT", "me/player", .noContent)
        let resolver = ConnectDeviceResolver(store: makeStore(), chooser: SwitchingChooser())

        #expect(await resolver.resolveNoActiveDevice() == nil)
        #expect(spotify.requests("PUT", "me/player").isEmpty)
    }

    /// Two transfers at once: the first is still on its way when the second ends.
    func overlap(first: StubResponse, second: StubResponse) async throws -> DeviceStore {
        spotify.stub("GET", "me/player/devices", fixture: "devices")
        spotify.stub("PUT", "me/player") { request in
            (request.json?["device_ids"] as? [String]) == ["dev-phone"] ? first : second
        }
        let store = makeStore()
        await store.refresh()
        let phone = try #require(store.devices.first { $0.deviceID == "dev-phone" })
        let other = try #require(store.devices.first { $0.deviceID == "dev-mystery" })
        await spotify.tokens.hold()
        let earlier = Task { await store.transfer(to: phone, play: false) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        await spotify.tokens.hold(after: 1)
        await store.transfer(to: other, play: false)
        await spotify.tokens.releaseAll()
        _ = await earlier.value
        return store
    }

    @Test func anEarlierTransfersFailureDoesntOverwriteALaterSuccess() async throws {
        let store = try await overlap(first: .error(404, message: "Device not found"), second: .noContent)

        #expect(store.errorMessage == nil)
        #expect(store.activeDevice?.deviceID == "dev-mystery")
    }

    @Test func anEarlierTransfersSuccessDoesntClearALaterFailure() async throws {
        let store = try await overlap(first: .noContent, second: .error(404, message: "Device not found"))

        #expect(store.errorMessage?.contains("Device not found") == true)
    }

    @Test func anOldListFailureDoesntHideANewerSuccessfulTransfer() async throws {
        spotify.stub("GET", "me/player/devices", fixture: "devices")
        spotify.stub("PUT", "me/player", .noContent)
        let store = makeStore()
        await store.refresh()
        let phone = try #require(store.devices.first { $0.deviceID == "dev-phone" })
        spotify.stub("GET", "me/player/devices", .failure(.timedOut))
        await spotify.tokens.hold()
        let reload = Task { await store.refresh(force: true) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        await spotify.tokens.hold(after: 1)
        #expect(await store.transfer(to: phone, play: false))
        await spotify.tokens.releaseAll()
        await reload.value
        #expect(store.activeDevice?.deviceID == "dev-phone")
        #expect(store.errorMessage == nil)
    }

    @Test func anOvertakenTransferDoesntNudgePlaybackOrScheduleARefresh() async throws {
        spotify.stub("GET", "me/player/devices", fixture: "devices")
        spotify.stub("PUT", "me/player", .error(404, message: "Device not found"), .noContent)
        let nudges = Counter()
        let store = DeviceStore(api: spotify.api, refreshAfterTransfer: .milliseconds(10)) { nudges.count += 1 }
        await store.refresh()
        let phone = try #require(store.devices.first { $0.deviceID == "dev-phone" })
        let other = try #require(store.devices.first { $0.deviceID == "dev-mystery" })
        await spotify.tokens.hold()
        let first = Task { await store.transfer(to: phone, play: false) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        await spotify.tokens.hold(after: 1)
        #expect(await store.transfer(to: other, play: false) == false)
        await spotify.tokens.releaseAll()
        #expect(await first.value == false)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(nudges.count == 0)
        #expect(store.errorMessage?.contains("Device not found") == true)
        #expect(spotify.requests("GET", "me/player/devices").count == 1)
    }

    @Test func aListFromBeforeAFailedTransferKeepsItsError() async throws {
        spotify.stub("GET", "me/player/devices", fixture: "devices")
        spotify.stub("PUT", "me/player", .error(404, message: "Device not found"))
        let store = makeStore()
        await store.refresh()
        let phone = try #require(store.devices.first { $0.deviceID == "dev-phone" })
        await spotify.tokens.hold()
        let reload = Task { await store.refresh(force: true) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        await spotify.tokens.hold(after: 1)
        await store.transfer(to: phone, play: false)
        await spotify.tokens.releaseAll()
        await reload.value

        #expect(store.errorMessage?.contains("Device not found") == true)
    }

    @Test func aTransferEndingAfterSigningOutLeavesNothingBehind() async throws {
        spotify.stub("GET", "me/player/devices", fixture: "devices")
        spotify.stub("PUT", "me/player", .error(404, message: "Device not found"))
        let nudges = Counter()
        let store = makeStore(nudges: nudges)
        await store.refresh()
        let phone = try #require(store.devices.first { $0.deviceID == "dev-phone" })
        await spotify.tokens.hold()
        let transfer = Task { await store.transfer(to: phone, play: false) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        store.reset()
        await spotify.tokens.releaseAll()

        #expect(await transfer.value == false)
        #expect(store.errorMessage == nil)
        #expect(store.transferringTo == nil)
        #expect(nudges.count == 0)
    }
}
