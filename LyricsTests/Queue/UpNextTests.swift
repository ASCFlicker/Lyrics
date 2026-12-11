import Foundation
import Testing
@testable import Lyrics

/// The app's own Up Next list: songs queued here wait until shortly before the playing song
/// ends, then go to Spotify one at a time.
@MainActor
@Suite("Up Next list")
struct UpNextTests {
    final class Clock {
        var now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
    }

    final class Messages {
        var all: [String] = []
    }

    static func song(_ id: String, durationMs: Int = 200_000) -> Track {
        Track(
            id: id,
            name: "Song \(id)",
            durationMs: durationMs,
            artists: [Artist(name: "Artist", id: "ar1", uri: "spotify:artist:ar1")],
            album: Album(name: "Album", images: [SpotifyImage(url: "https://i/1", width: 64, height: 64)], id: "al1", uri: "spotify:album:al1"),
            uri: "spotify:track:\(id)",
            explicit: true
        )
    }

    let spotify = StubSpotify()
    let clock = Clock()
    let messages = Messages()

    func makeUpNext(defaults: UserDefaults? = nil, isDemo: Bool = false) -> UpNext {
        UpNext(
            api: spotify.api,
            defaults: defaults,
            now: { [clock] in clock.now },
            isDemo: isDemo,
            report: { [messages] in messages.all.append($0) }
        )
    }

    /// `current` playing, `left` seconds from its end.
    static func playing(_ current: Track, left: Int, isPlaying: Bool = true, following: Bool = true) -> UpNextPlayerState {
        UpNextPlayerState(
            track: current,
            isPlaying: isPlaying,
            progressMs: current.durationMs - left * 1000,
            isFollowing: following
        )
    }

    var queued: [String?] {
        spotify.requests("POST", "me/player/queue").map { $0.query["uri"] }
    }

    // MARK: Holding

    @Test func nothingIsHeldWithNoSongLoaded() {
        let upNext = makeUpNext()
        upNext.update(UpNextPlayerState())

        #expect(upNext.hold(Self.song("a")) == false)
        #expect(upNext.songs.isEmpty)
    }

    @Test func songsAreHeldInOrderWhileOneIsLoaded() {
        let upNext = makeUpNext()
        upNext.update(Self.playing(Self.song("now"), left: 120))

        #expect(upNext.hold(Self.song("a")))
        #expect(upNext.hold(Self.song("b")))

        #expect(upNext.songs.map(\.trackID) == ["a", "b"])
        #expect(queued.isEmpty)
    }

    @Test func aPausedSongStillHoldsWhatsQueued() {
        let upNext = makeUpNext()
        upNext.update(Self.playing(Self.song("now"), left: 120, isPlaying: false))

        #expect(upNext.hold(Self.song("a")))
    }

    @Test func theSameSongCanBeHeldTwice() {
        let upNext = makeUpNext()
        upNext.update(Self.playing(Self.song("now"), left: 120))
        _ = upNext.hold(Self.song("a"))
        _ = upNext.hold(Self.song("a"))

        #expect(upNext.songs.count == 2)
        #expect(upNext.songs[0].id != upNext.songs[1].id)
    }

    @Test func theListIsThereAfterARelaunch() throws {
        let defaults = try #require(UserDefaults(suiteName: "UpNextTests-\(UUID().uuidString)"))
        let first = makeUpNext(defaults: defaults)
        first.update(Self.playing(Self.song("now"), left: 120))
        _ = first.hold(Self.song("a"))
        _ = first.hold(Self.song("b"))

        let relaunched = makeUpNext(defaults: defaults)

        #expect(relaunched.songs == first.songs)
    }

    @Test func aHeldSongKeepsWhatTheRowShows() {
        let original = Self.song("a")
        let held = QueuedSong(original)

        #expect(held.track == original)
    }

    // MARK: Handing over

    @Test func nothingGoesWhileTheSongHasLongToGo() {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))

        let task = upNext.update(Self.playing(current, left: 21))

        #expect(task == nil)
        #expect(queued.isEmpty)
    }

    @Test func theTopSongGoesTwentySecondsBeforeTheEnd() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))
        _ = upNext.hold(Self.song("b"))

        let sent = await upNext.update(Self.playing(current, left: 20))?.value

        #expect(sent == true)
        #expect(queued == ["spotify:track:a"])
        #expect(upNext.songs.map(\.trackID) == ["b"])
        #expect(upNext.handedOff?.song.trackID == "a")
        #expect(upNext.handedOff?.during == "now")
        #expect(upNext.handOffCount == 1)
    }

    @Test func aSongQueuedInItsLastSecondsGoesAtOnce() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        upNext.update(Self.playing(Self.song("now"), left: 8))

        #expect(upNext.hold(Self.song("a")))
        // The hand-off started inside `hold`; a skip waits for it.
        #expect(await upNext.handOffBeforeSkipping())

        #expect(queued == ["spotify:track:a"])
    }

    @Test func aShortSongHandsOverAsItStarts() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        let short = Self.song("short", durationMs: 15_000)
        upNext.update(Self.playing(short, left: 15, isPlaying: false))
        _ = upNext.hold(Self.song("a"))

        let sent = await upNext.update(Self.playing(short, left: 15))?.value

        #expect(sent == true)
    }

    @Test func aPausedSongNearItsEndHandsNothingOver() {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))

        let task = upNext.update(Self.playing(current, left: 10, isPlaying: false))

        #expect(task == nil)
    }

    @Test func leavingTheScreenHandsTheTopSongOverAtOnce() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))
        _ = upNext.hold(Self.song("b"))

        let sent = await upNext.update(Self.playing(current, left: 120, following: false))?.value

        #expect(sent == true)
        #expect(queued == ["spotify:track:a"])
    }

    @Test func onlyOneSongIsWithSpotifyAtATime() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))
        _ = upNext.hold(Self.song("b"))
        _ = await upNext.update(Self.playing(current, left: 20))?.value

        // Later polls of the same song's end send nothing more.
        let again = upNext.update(Self.playing(current, left: 5))
        #expect(again == nil)

        // Song a starts: b waits for a's end.
        let a = Self.song("a")
        #expect(upNext.update(Self.playing(a, left: 190)) == nil)
        #expect(upNext.handedOff == nil)
        let sent = await upNext.update(Self.playing(a, left: 19))?.value

        #expect(sent == true)
        #expect(queued == ["spotify:track:a", "spotify:track:b"])
        #expect(upNext.songs.isEmpty)
    }

    @Test func queueingTheSongPlayingDoesntCountItAsPlayedAtOnce() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(current)
        _ = await upNext.update(Self.playing(current, left: 20))?.value

        upNext.update(Self.playing(current, left: 19))

        #expect(upNext.handedOff?.song.trackID == "now")
    }

    @Test func aSongThatPlayedUnseenIsFoundGoneFromSpotifysQueue() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))
        _ = await upNext.update(Self.playing(current, left: 120, following: false))?.value
        let handedAt = clock.now

        // Too soon after the hand-off: Spotify may not have applied it yet.
        upNext.spotifyQueueLoaded([Self.song("x")], at: handedAt.addingTimeInterval(1))
        #expect(upNext.handedOff != nil)
        // Still listed: still waiting.
        upNext.spotifyQueueLoaded([Self.song("a"), Self.song("x")], at: handedAt.addingTimeInterval(60))
        #expect(upNext.handedOff != nil)
        // Gone: it played while the app was away, or was removed in Spotify.
        upNext.spotifyQueueLoaded([Self.song("x")], at: handedAt.addingTimeInterval(60))
        #expect(upNext.handedOff == nil)
    }

    @Test func comingBackWithASongHandedOverAsksForSpotifysQueue() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        var checks = 0
        upNext.onNeedsQueueCheck = { checks += 1 }
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))
        _ = await upNext.update(Self.playing(current, left: 120, following: false))?.value

        upNext.update(Self.playing(Self.song("y"), left: 100))

        #expect(checks == 1)
    }

    // MARK: Failures

    @Test func aFailedHandOffPutsTheSongBackAndTriesAgainLater() async {
        spotify.stub("POST", "me/player/queue", .error(404, reason: "NO_ACTIVE_DEVICE"), .noContent)
        let upNext = makeUpNext()
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))
        _ = upNext.hold(Self.song("b"))

        let first = await upNext.update(Self.playing(current, left: 20))?.value

        #expect(first == false)
        #expect(upNext.songs.map(\.trackID) == ["a", "b"])
        #expect(upNext.handedOff == nil)
        #expect(messages.all.count == 1)

        // The next poll is too soon.
        clock.advance(1)
        #expect(upNext.update(Self.playing(current, left: 19)) == nil)

        clock.advance(15)
        let second = await upNext.update(Self.playing(current, left: 4))?.value

        #expect(second == true)
        #expect(queued == ["spotify:track:a", "spotify:track:a"])
        #expect(messages.all.count == 1)
    }

    @Test func aSongSpotifyRefusesIsDroppedAndTheNextGoes() async throws {
        spotify.stub("POST", "me/player/queue", .error(400, message: "Invalid URI"), .noContent)
        let upNext = makeUpNext()
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))
        _ = upNext.hold(Self.song("b"))

        _ = await upNext.update(Self.playing(current, left: 20))?.value
        // b went straight after; wait for it.
        _ = await upNext.handOffBeforeSkipping()

        #expect(queued == ["spotify:track:a", "spotify:track:b"])
        #expect(upNext.songs.isEmpty)
        #expect(upNext.handedOff?.song.trackID == "b")
        let message = try #require(messages.all.first)
        #expect(message.contains("Song a"))
    }

    @Test(arguments: [
        (SpotifyAPIError.rateLimited(seconds: 7), 7.0),
        (SpotifyAPIError.noActiveDevice, 15.0),
        (SpotifyAPIError.server(503, "Down"), 15.0),
        (SpotifyAPIError.premiumRequired, 60.0)
    ])
    func retriesWaitBySomeReason(error: SpotifyAPIError, delay: TimeInterval) {
        #expect(UpNext.retryDelay(after: error) == delay)
    }

    @Test func aSongSpotifyRefusesIsntTriedAgain() {
        #expect(UpNext.retryDelay(after: SpotifyAPIError.server(400, "Bad")) == nil)
        #expect(UpNext.retryDelay(after: URLError(.notConnectedToInternet)) == 10)
    }

    // MARK: Skipping

    @Test func skippingHandsTheTopSongOverFirst() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        upNext.update(Self.playing(Self.song("now"), left: 120))
        _ = upNext.hold(Self.song("a"))

        let sent = await upNext.handOffBeforeSkipping()

        #expect(sent)
        #expect(queued == ["spotify:track:a"])
    }

    @Test func skippingWithASongAlreadyWithSpotifySendsNothing() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))
        _ = upNext.hold(Self.song("b"))
        _ = await upNext.update(Self.playing(current, left: 20))?.value

        let sent = await upNext.handOffBeforeSkipping()

        #expect(sent == false)
        #expect(queued == ["spotify:track:a"])
    }

    @Test func skippingWithNothingHeldSendsNothing() async {
        let upNext = makeUpNext()
        upNext.update(Self.playing(Self.song("now"), left: 120))

        #expect(await upNext.handOffBeforeSkipping() == false)
        #expect(queued.isEmpty)
    }

    // MARK: Editing

    func heldList(_ ids: [String]) -> UpNext {
        let upNext = makeUpNext()
        upNext.update(Self.playing(Self.song("now"), left: 120))
        for id in ids { _ = upNext.hold(Self.song(id)) }
        return upNext
    }

    @Test func draggingSongsPutsThemBeforeTheOneDroppedOn() {
        let upNext = heldList(["a", "b", "c", "d"])
        let ids = upNext.songs.map(\.id)

        upNext.move([ids[3], ids[1]], before: ids[0])

        #expect(upNext.songs.map(\.trackID) == ["b", "d", "a", "c"])
    }

    @Test func droppingAtTheEndPutsThemLast() {
        let upNext = heldList(["a", "b", "c"])

        upNext.move([upNext.songs[0].id], before: nil)

        #expect(upNext.songs.map(\.trackID) == ["b", "c", "a"])
    }

    @Test func aMoveOfSongsNoLongerHeldDoesNothing() {
        let upNext = heldList(["a", "b"])

        upNext.move([UUID()], before: upNext.songs[0].id)

        #expect(upNext.songs.map(\.trackID) == ["a", "b"])
    }

    @Test func movingUpAndDownStopsAtTheEnds() {
        let upNext = heldList(["a", "b", "c"])
        let ids = upNext.songs.map(\.id)

        upNext.moveUp(ids[0])
        upNext.moveDown(ids[2])
        #expect(upNext.songs.map(\.trackID) == ["a", "b", "c"])

        upNext.moveDown(ids[0])
        upNext.moveUp(ids[2])
        #expect(upNext.songs.map(\.trackID) == ["b", "c", "a"])
    }

    @Test func removingAndTakingLeaveTheRestInOrder() {
        let upNext = heldList(["a", "b", "c"])
        let ids = upNext.songs.map(\.id)

        upNext.remove(ids[1])
        let taken = upNext.take(ids[2])

        #expect(taken?.trackID == "c")
        #expect(upNext.songs.map(\.trackID) == ["a"])
        #expect(upNext.take(ids[2]) == nil)
    }

    @Test func editsAreSaved() throws {
        let defaults = try #require(UserDefaults(suiteName: "UpNextTests-\(UUID().uuidString)"))
        let upNext = makeUpNext(defaults: defaults)
        upNext.update(Self.playing(Self.song("now"), left: 120))
        _ = upNext.hold(Self.song("a"))
        _ = upNext.hold(Self.song("b"))

        upNext.moveDown(upNext.songs[0].id)

        #expect(makeUpNext(defaults: defaults).songs.map(\.trackID) == ["b", "a"])
    }

    @Test func holdingTellsTheMacToKeepPolling() {
        let upNext = makeUpNext()
        var holding: [Bool] = []
        upNext.onHoldingChanged = { holding.append($0) }
        upNext.update(Self.playing(Self.song("now"), left: 120))

        _ = upNext.hold(Self.song("a"))
        upNext.remove(upNext.songs[0].id)

        #expect(holding == [true, false])
    }

    @Test func signingOutForgetsTheList() throws {
        let defaults = try #require(UserDefaults(suiteName: "UpNextTests-\(UUID().uuidString)"))
        let upNext = makeUpNext(defaults: defaults)
        upNext.update(Self.playing(Self.song("now"), left: 120))
        _ = upNext.hold(Self.song("a"))

        upNext.reset()

        #expect(upNext.songs.isEmpty)
        #expect(upNext.hold(Self.song("b")) == false)
        #expect(makeUpNext(defaults: defaults).songs.isEmpty)
    }

    // MARK: Demo

    @Test func theDemoCountsAHandOffAsPlayed() async {
        let upNext = makeUpNext(isDemo: true)
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))

        let sent = await upNext.update(Self.playing(current, left: 20))?.value

        #expect(sent == true)
        #expect(queued.isEmpty)
        #expect(upNext.handedOff == nil)
        #expect(upNext.songs.isEmpty)
    }

    // MARK: Polling

    @Test func onlyTheMacKeepsPollingOffScreenForHeldSongs() {
        #expect(SpotifyPlayerService.isLive(inBackground: true, keepsPollingInBackground: false, holdsUpNext: true, isMac: true))
        #expect(!SpotifyPlayerService.isLive(inBackground: true, keepsPollingInBackground: false, holdsUpNext: true, isMac: false))
        #expect(!SpotifyPlayerService.isLive(inBackground: true, keepsPollingInBackground: false, holdsUpNext: false, isMac: true))
        #expect(SpotifyPlayerService.isLive(inBackground: false, keepsPollingInBackground: false, holdsUpNext: false, isMac: false))
    }
}
