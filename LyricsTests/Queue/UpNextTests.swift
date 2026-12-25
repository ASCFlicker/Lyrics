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

    @Test func aLocalFileGoesStraightToSpotify() {
        let upNext = makeUpNext()
        upNext.update(Self.playing(Self.song("now"), left: 120))
        let local = Track(
            id: "",
            name: "Home Recording",
            durationMs: 120_000,
            artists: [Artist(name: "Me")],
            album: Album(name: "Demos", images: []),
            uri: "spotify:local:Me:Demos:Home+Recording:120"
        )

        #expect(upNext.hold(local) == false)
        #expect(upNext.songs.isEmpty)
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

    @Test func aFailureWhileHandingThemAllOverKeepsTheOneThatWent() async {
        // a went; b failed and is back on top. Spotify still has a to play next, so that's
        // the one waited for, not nothing (which would show b as next and send it on Next).
        spotify.stub("POST", "me/player/queue") { request in
            request.query["uri"] == "spotify:track:b" ? .failure(.notConnectedToInternet) : .noContent
        }
        let upNext = heldList(["a", "b", "c"])

        let all = await upNext.handOffAll()

        #expect(!all)
        #expect(queued == ["spotify:track:a", "spotify:track:b"])
        #expect(upNext.handedOff?.song.trackID == "a")
        #expect(upNext.songs.map(\.trackID) == ["b", "c"])
    }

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

    /// Spotify's recently played songs: `id` played at `playedAt`.
    static func historyJSON(_ id: String, playedAt: Date) -> String {
        let date = playedAt.formatted(.iso8601)
        return #"{"items": [{"played_at": "\#(date)", "track": {"id": "\#(id)", "name": "Song \#(id)", "duration_ms": 200000, "uri": "spotify:track:\#(id)", "artists": [{"name": "Artist"}], "album": {"name": "Album", "images": []}}}]}"#
    }

    @Test func aSongThatPlayedUnseenButIsListedLaterIsFoundInRecentlyPlayed() async {
        // The song handed over is also a later song of the playlist playing, so Spotify's queue
        // still lists it after it played while the app was away.
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))
        _ = upNext.hold(Self.song("b"))
        _ = await upNext.update(Self.playing(current, left: 120, following: false))?.value
        let handedAt = clock.now
        clock.advance(400)

        // Back, with the playlist's next song playing.
        upNext.update(Self.playing(Self.song("y"), left: 150))
        upNext.spotifyQueueLoaded([Self.song("z"), Self.song("a")], at: clock.now)
        #expect(upNext.handedOff?.song.trackID == "a")

        // Played before the hand-off: not this copy.
        upNext.recentlyPlayedLoaded([PlayHistoryItem(track: Self.song("a"), playedAt: handedAt.addingTimeInterval(-60))])
        #expect(upNext.handedOff?.song.trackID == "a")

        upNext.recentlyPlayedLoaded([
            PlayHistoryItem(track: Self.song("now"), playedAt: handedAt.addingTimeInterval(100)),
            PlayHistoryItem(track: Self.song("a"), playedAt: handedAt.addingTimeInterval(300))
        ])
        #expect(upNext.handedOff == nil)

        // So b goes as y nears its end, rather than waiting for the playlist to reach a again.
        _ = await upNext.update(Self.playing(Self.song("y"), left: 20))?.value
        #expect(queued == ["spotify:track:a", "spotify:track:b"])
    }

    @Test func recentlyPlayedSaysNothingWhileTheSongItWasHandedOverDuringPlays() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))
        _ = await upNext.update(Self.playing(current, left: 20))?.value

        upNext.recentlyPlayedLoaded([PlayHistoryItem(track: Self.song("a"), playedAt: clock.now.addingTimeInterval(5))])

        #expect(upNext.handedOff?.song.trackID == "a")
    }

    @Test func recentlyPlayedSaysNothingForASongQueuedAgainWhileItPlayed() async {
        // The copy playing when it was handed over ends after the hand-off, so the history
        // can't tell it from the queued one: something queued in Spotify playing first mustn't
        // look like the queued copy played.
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(current)
        _ = await upNext.update(Self.playing(current, left: 20))?.value
        clock.advance(25)

        upNext.update(Self.playing(Self.song("q"), left: 150))
        upNext.recentlyPlayedLoaded([PlayHistoryItem(track: current, playedAt: clock.now.addingTimeInterval(-3))])

        #expect(upNext.handedOff?.song.trackID == "now")
    }

    @Test func aPlayCountsFromTheHandOffOn() {
        let at = Date(timeIntervalSinceReferenceDate: 5_000)
        let history = [PlayHistoryItem(track: Self.song("a"), playedAt: at), PlayHistoryItem(track: Self.song("b"))]

        #expect(UpNext.played("spotify:track:a", since: at, in: history))
        #expect(!UpNext.played("spotify:track:a", since: at.addingTimeInterval(1), in: history))
        // No date, no proof.
        #expect(!UpNext.played("spotify:track:b", since: .distantPast, in: history))
        #expect(!UpNext.played("spotify:track:c", since: .distantPast, in: history))
    }

    @Test func checkingRecentlyPlayedAsksSpotify() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))
        _ = await upNext.update(Self.playing(current, left: 120, following: false))?.value
        spotify.stub("GET", "me/player/recently-played", json: Self.historyJSON("a", playedAt: clock.now.addingTimeInterval(200)))
        clock.advance(400)
        upNext.update(Self.playing(Self.song("y"), left: 150))

        await upNext.checkRecentlyPlayed()

        #expect(spotify.requests("GET", "me/player/recently-played").count == 1)
        #expect(upNext.handedOff == nil)
    }

    // MARK: Failures

    static func queueJSON(_ ids: [String]) -> StubResponse {
        let items = ids.map { #"{"id": "\#($0)", "uri": "spotify:track:\#($0)", "name": "Song \#($0)", "duration_ms": 200000, "artists": [], "album": {"name": "Album", "images": []}}"# }
        return .json(#"{"queue": [\#(items.joined(separator: ","))]}"#)
    }

    /// Spotify's queue had a copy of the song next already, so seeing one there says nothing.
    @Test(arguments: [(["a", "b"], false), (["a", "a", "b"], true)])
    func aLostAnswerIsSettledByCountingCopies(queue: [String], wasTaken: Bool) async {
        spotify.stub("POST", "me/player/queue", .error(503, message: "Down"))
        spotify.stub("GET", "me/player/queue", Self.queueJSON(queue))
        let upNext = makeUpNext()
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        upNext.spotifyQueueLoaded([Self.song("a"), Self.song("b")], at: clock.now)
        _ = upNext.hold(Self.song("a"))

        let went = await upNext.update(Self.playing(current, left: 20))?.value

        #expect(went == wasTaken)
        #expect(upNext.songs.map(\.trackID) == (wasTaken ? [] : ["a"]))
    }

    /// A queue fetched before the song changed may list copies that have played since.
    @Test func aCopyListedBeforeTheSongChangedIsNotCounted() async {
        spotify.stub("POST", "me/player/queue", .error(503, message: "Down"))
        spotify.stub("GET", "me/player/queue", Self.queueJSON(["a", "b"]))
        let upNext = makeUpNext()
        upNext.update(Self.playing(Self.song("before"), left: 120))
        upNext.spotifyQueueLoaded([Self.song("a"), Self.song("b")], at: clock.now)
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))

        let went = await upNext.update(Self.playing(current, left: 20))?.value

        #expect(went == true)
        #expect(upNext.songs.isEmpty)
    }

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

    @Test func refusalsAboutThePlayerAreTriedAgain() {
        // These would refuse every song after it too.
        #expect(UpNext.retryDelay(after: SpotifyAPIError.server(403, "Player command failed: Restriction violated")) == 15)
        #expect(UpNext.retryDelay(after: SpotifyAPIError.server(404, "Device not found")) == 15)
    }

    @Test func aPlayerRefusalKeepsTheList() async {
        spotify.stub("POST", "me/player/queue", .error(403, message: "Player command failed: Restriction violated", reason: "UNKNOWN"))
        let upNext = makeUpNext()
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        for id in ["a", "b", "c"] { _ = upNext.hold(Self.song(id)) }

        _ = await upNext.update(Self.playing(current, left: 20))?.value
        _ = await upNext.handOffBeforeSkipping()

        #expect(upNext.songs.map(\.trackID) == ["a", "b", "c"])
        #expect(queued.count == 2)
        #expect(queued.allSatisfy { $0 == "spotify:track:a" })
        #expect(messages.all.count == 1)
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

    @Test func twoQuickSkipsSendTwoSongsInOrder() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        upNext.update(Self.playing(Self.song("now"), left: 120))
        for id in ["a", "b", "c"] { _ = upNext.hold(Self.song(id)) }

        // The second comes before a poll shows a playing: it skips past a, onto b.
        async let first = upNext.handOffBeforeSkipping()
        async let second = upNext.handOffBeforeSkipping()
        let sent = await [first, second]

        #expect(sent == [true, true])
        #expect(queued == ["spotify:track:a", "spotify:track:b"])
        #expect(upNext.handedOff?.song.trackID == "b")
        #expect(upNext.songs.map(\.trackID) == ["c"])
    }

    @Test func aSecondSkipAfterOneLandingOnTheSongSentSendsTheNext() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))
        _ = upNext.hold(Self.song("b"))
        _ = await upNext.update(Self.playing(current, left: 20))?.value

        #expect(await upNext.handOffBeforeSkipping() == false)
        #expect(await upNext.handOffBeforeSkipping())

        #expect(queued == ["spotify:track:a", "spotify:track:b"])
    }

    @Test func aSkipThatLandsOnAnotherSongLetsTheNextLandOnTheSongSent() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        upNext.update(Self.playing(Self.song("now"), left: 120))
        _ = upNext.hold(Self.song("a"))
        _ = upNext.hold(Self.song("b"))

        #expect(await upNext.handOffBeforeSkipping())
        // The skip landed on a song queued in Spotify itself, which plays before a.
        upNext.update(Self.playing(Self.song("s1"), left: 180))

        // This skip lands on a, so b stays in the list.
        #expect(await upNext.handOffBeforeSkipping() == false)
        #expect(queued == ["spotify:track:a"])
        #expect(upNext.songs.map(\.trackID) == ["b"])
    }

    @Test func anotherSongStartingFirstAsksForSpotifysQueue() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        var checks = 0
        upNext.onNeedsQueueCheck = { checks += 1 }
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))
        _ = await upNext.update(Self.playing(current, left: 20))?.value

        // Queued in Spotify itself before a, say.
        upNext.update(Self.playing(Self.song("x"), left: 180))
        upNext.update(Self.playing(Self.song("x"), left: 179))

        #expect(checks == 1)
        #expect(upNext.handedOff?.song.trackID == "a")
    }

    @Test func theSongPlayingQueuedAgainIsCheckedWhenItStartsOver() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        var checks = 0
        upNext.onNeedsQueueCheck = { checks += 1 }
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(current)
        _ = await upNext.update(Self.playing(current, left: 20))?.value

        upNext.update(Self.playing(current, left: 199))

        #expect(checks == 1)
    }

    @Test func spotifysQueueIsntTrustedWhileASongIsOnItsWay() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))

        let task = upNext.update(Self.playing(current, left: 20))
        upNext.spotifyQueueLoaded([], at: clock.now.addingTimeInterval(60))
        _ = await task?.value

        #expect(upNext.handedOff?.song.trackID == "a")
    }

    @Test func aHandOffOnItsWayAtSignOutIsForgotten() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))

        let task = upNext.update(Self.playing(current, left: 20))
        upNext.reset()
        _ = await task?.value

        #expect(upNext.handOffCount == 0)
        #expect(upNext.handedOff == nil)
        #expect(upNext.songs.isEmpty)
    }

    @Test func songsQueuedWithNothingLoadedWaitBehindTheHeldOnes() {
        let upNext = heldList(["a"])
        upNext.update(UpNextPlayerState())

        #expect(upNext.hold(Self.song("b")))
        #expect(upNext.songs.map(\.trackID) == ["a", "b"])
    }

    @Test func withoutPremiumNewSongsGoStraightToSpotify() async {
        spotify.stub("POST", "me/player/queue", .error(403, reason: "PREMIUM_REQUIRED"))
        let upNext = makeUpNext()
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))

        _ = await upNext.update(Self.playing(current, left: 20))?.value

        // Spotify then says it needs Premium, rather than "Added to queue" and nothing more.
        #expect(upNext.hold(Self.song("b")) == false)
        #expect(upNext.songs.map(\.trackID) == ["a"])
    }

    @Test func withoutPremiumHeldSongsStopGoingOnTheirOwn() async {
        spotify.stub("POST", "me/player/queue", .error(403, reason: "PREMIUM_REQUIRED"))
        let upNext = makeUpNext()
        var polling: [Bool] = []
        upNext.onNeedsPlayerChanged = { polling.append($0) }
        upNext.update(Self.playing(Self.song("now"), left: 120))
        _ = upNext.hold(Self.song("a"))

        _ = await upNext.update(Self.playing(Self.song("now"), left: 20))?.value

        // None of them can go, so the hidden Mac app stops polling for them.
        #expect(upNext.needsPlayer == false)
        #expect(polling.last == false)
        clock.advance(120)
        #expect(upNext.update(Self.playing(Self.song("next"), left: 20)) == nil)
        #expect(queued.count == 1)
        #expect(messages.all.count == 1)
    }

    // MARK: Accounts

    @Test func signingInAgainToTheSameAccountKeepsTheList() throws {
        let defaults = try #require(UserDefaults(suiteName: "UpNextTests-\(UUID().uuidString)"))
        let upNext = makeUpNext(defaults: defaults)
        upNext.signedIn(as: "me")
        upNext.update(Self.playing(Self.song("now"), left: 120))
        _ = upNext.hold(Self.song("a"))

        let relaunched = makeUpNext(defaults: defaults)
        relaunched.accountMayHaveChanged()
        relaunched.signedIn(as: "me")

        #expect(relaunched.songs.map(\.trackID) == ["a"])
        #expect(relaunched.accountID == "me")
    }

    @Test func anotherAccountStartsWithAnEmptyList() {
        let upNext = heldList(["a"])
        upNext.signedIn(as: "me")

        upNext.accountMayHaveChanged()
        upNext.signedIn(as: "someone else")

        #expect(upNext.songs.isEmpty)
        #expect(upNext.accountID == "someone else")
    }

    @Test func nothingGoesUntilItsKnownWhoSignedIn() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = heldList(["a"])
        upNext.signedIn(as: "me")
        upNext.accountMayHaveChanged()
        let current = Self.song("now")

        #expect(upNext.update(Self.playing(current, left: 20)) == nil)
        #expect(await upNext.handOffBeforeSkipping() == false)

        upNext.signedIn(as: "me")
        _ = await upNext.handOffBeforeSkipping()

        #expect(queued == ["spotify:track:a"])
    }

    @Test func aFailedAccountCheckKeepsTheOwnersListWaiting() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = heldList(["a"])
        upNext.signedIn(as: "me")
        upNext.accountMayHaveChanged()

        // Spotify wouldn't say who signed in: it may be someone else.
        upNext.signedIn(as: nil)

        #expect(upNext.isAwaitingAccount)
        #expect(upNext.update(Self.playing(Self.song("now"), left: 20)) == nil)
        #expect(await upNext.handOffBeforeSkipping() == false)
        #expect(queued.isEmpty)

        // The next try says it was.
        upNext.signedIn(as: "someone else")
        #expect(upNext.songs.isEmpty)
        #expect(!upNext.isAwaitingAccount)
    }

    @Test func aListWhoseAccountWasNeverKnownGoesAheadWhenSpotifyWontSay() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = heldList(["a"])
        upNext.accountMayHaveChanged()

        upNext.signedIn(as: nil)
        _ = await upNext.handOffBeforeSkipping()

        #expect(queued == ["spotify:track:a"])
    }

    @Test func songsQueuedSinceSigningInStayWithTheNewAccount() {
        // Queued while it's checked whose account signed in: they're the new account's.
        let upNext = heldList(["a"])
        upNext.signedIn(as: "me")
        upNext.accountMayHaveChanged()
        _ = upNext.hold(Self.song("b"))

        upNext.signedIn(as: "someone else")

        #expect(upNext.songs.map(\.trackID) == ["b"])
        #expect(upNext.accountID == "someone else")
        #expect(!upNext.isAwaitingAccount)
    }

    @Test func signingInAgainToTheSameAccountKeepsSongsFromBeforeAndSince() {
        let upNext = heldList(["a"])
        upNext.signedIn(as: "me")
        upNext.accountMayHaveChanged()
        _ = upNext.hold(Self.song("b"))

        upNext.signedIn(as: "me")

        #expect(upNext.songs.map(\.trackID) == ["a", "b"])
    }

    @Test func aSongOnItsWayAtSignInIsTheEarlierAccounts() async {
        // It fails and comes back to the list after the sign-in: still the earlier account's.
        spotify.stub("POST", "me/player/queue", .failure(.notConnectedToInternet))
        let upNext = heldList(["a"])
        upNext.signedIn(as: "me")
        let handOff = upNext.update(Self.playing(Self.song("now"), left: 20))

        upNext.accountMayHaveChanged()
        _ = await handOff?.value
        #expect(upNext.songs.map(\.trackID) == ["a"])

        upNext.signedIn(as: "someone else")
        #expect(upNext.songs.isEmpty)
    }

    @Test func aSignInTheAppQuitBeforeCheckingStillWaitsAtLaunch() async throws {
        spotify.stub("POST", "me/player/queue", .noContent)
        let defaults = try #require(UserDefaults(suiteName: "UpNextTests-\(UUID().uuidString)"))
        let upNext = makeUpNext(defaults: defaults)
        upNext.signedIn(as: "me")
        upNext.update(Self.playing(Self.song("now"), left: 120))
        _ = upNext.hold(Self.song("a"))
        upNext.accountMayHaveChanged()

        // Quit before Spotify said who it was.
        let relaunched = makeUpNext(defaults: defaults)
        #expect(relaunched.isAwaitingAccount)
        #expect(relaunched.update(Self.playing(Self.song("now"), left: 20)) == nil)
        relaunched.signedIn(as: nil)
        #expect(relaunched.isAwaitingAccount)
        #expect(queued.isEmpty)

        relaunched.signedIn(as: "someone else")
        #expect(relaunched.songs.isEmpty)
        #expect(!makeUpNext(defaults: defaults).isAwaitingAccount)
    }

    @Test func theAccountCheckIsTriedAgainLessAndLessOften() {
        let delays = (0..<7).map { PlaybackCoordinator.upNextAccountRetryDelay(attempt: $0) }

        #expect(delays == [0, 5, 15, 60, 300, 300, 300])
    }

    // MARK: Following the player

    @MainActor
    final class FakePlayer: UpNextPlayer {
        @Published var track: Track?
        @Published var isPlayingEpisode = false
        @Published var isPlaying = false
        @Published var interpolatedProgressMs = 0
        @Published var isLive = true
        var keepsPollingForUpNext = false
    }

    @Test func followingThePlayerHandsOverAsItsSongNearsItsEnd() async throws {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        let player = FakePlayer()
        upNext.follow(player, queue: PlayerQueue(api: spotify.api))
        let current = Self.song("now")
        player.track = current
        player.isPlaying = true
        player.interpolatedProgressMs = 10_000
        try await Task.sleep(for: .milliseconds(150))
        _ = upNext.hold(Self.song("a"))
        #expect(player.keepsPollingForUpNext)

        // Polls that find the song where expected leave its position alone; it's counted on.
        player.interpolatedProgressMs = current.durationMs - 15_000
        player.objectWillChange.send()
        for _ in 0..<40 where queued.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }

        #expect(queued == ["spotify:track:a"])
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

        #expect(taken?.song.trackID == "c")
        #expect(taken?.index == 1)
        #expect(upNext.songs.map(\.trackID) == ["a"])
        #expect(upNext.take(ids[2]) == nil)
    }

    @Test func aSongThatDidntPlayGoesBackWhereItWas() throws {
        let upNext = heldList(["a", "b", "c"])
        let taken = try #require(upNext.take(upNext.songs[1].id))

        upNext.putBack(taken.song, at: taken.index)
        upNext.putBack(taken.song, at: 0)

        #expect(upNext.songs.map(\.trackID) == ["a", "b", "c"])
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

    @Test func holdingTellsTheMacToKeepPollingUntilNothingIsHeld() {
        let upNext = makeUpNext()
        var needs: [Bool] = []
        upNext.onNeedsPlayerChanged = { needs.append($0) }
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))

        // Spotify stops: only a poll can tell when a song plays again.
        upNext.update(UpNextPlayerState())
        #expect(upNext.needsPlayer)
        upNext.update(Self.playing(current, left: 120))
        upNext.remove(upNext.songs[0].id)

        #expect(needs == [true, false])
    }

    /// The hidden Mac app is told nothing while it doesn't poll, so it has to go on polling
    /// through a stretch without a song to see the next one.
    @Test func aHiddenMacPicksUpAgainAfterAStretchWithoutASong() async throws {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = makeUpNext()
        let player = FakePlayer()
        upNext.follow(player, queue: PlayerQueue(api: spotify.api))
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))
        /// What a poll finds, if the app still polls.
        func poll(_ track: Track?, left: Int = 0) async throws {
            guard player.keepsPollingForUpNext else { return }
            player.track = track
            player.isPlaying = track != nil
            player.interpolatedProgressMs = track.map { $0.durationMs - left * 1000 } ?? 0
            try await Task.sleep(for: .milliseconds(100))
        }

        try await poll(current, left: 60)
        try await poll(nil)
        try await poll(Self.song("next"), left: 15)

        #expect(await waitUntil { queued == ["spotify:track:a"] })
    }

    // MARK: Podcasts

    static let episode = UpNextPlayerState(isPlayingEpisode: true, isPlaying: true)

    @Test func aPodcastGetsOneSongToPlayAfterIt() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = heldList(["a", "b"])

        _ = await upNext.update(Self.episode)?.value
        // The rest can still be moved, and wait for "a" to play.
        #expect(upNext.update(Self.episode) == nil)
        #expect(queued == ["spotify:track:a"])
        #expect(upNext.songs.map(\.trackID) == ["b"])

        upNext.update(Self.playing(Self.song("a"), left: 190))
        _ = await upNext.update(Self.playing(Self.song("a"), left: 15))?.value
        #expect(queued == ["spotify:track:a", "spotify:track:b"])
    }

    @Test func aSongQueuedDuringAPodcastGoesToSpotifyWithNothingHeld() {
        let upNext = makeUpNext()
        upNext.update(Self.episode)
        #expect(upNext.hold(Self.song("a")) == false)
    }

    @Test func aPodcastQueuedDuringAnotherStillFollowsTheHeldSongs() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = heldList(["a", "b"])
        upNext.update(Self.episode)

        #expect(await upNext.handOffAll())
        #expect(queued == ["spotify:track:a", "spotify:track:b"])
    }

    // MARK: Quitting

    @Test func quittingTheMacAppGivesSpotifyTheNextSong() async {
        spotify.stub("POST", "me/player/queue", .noContent)
        let upNext = heldList(["a", "b"])
        #expect(upNext.needsHandOffBeforeQuitting)

        await upNext.handOffBeforeQuitting()

        #expect(queued == ["spotify:track:a"])
        #expect(upNext.songs.map(\.trackID) == ["b"])
        // One waits there already.
        #expect(!upNext.needsHandOffBeforeQuitting)
        await upNext.handOffBeforeQuitting()
        #expect(queued.count == 1)
    }

    @Test func quittingWithNothingToHandOverDoesntWait() {
        #expect(!makeUpNext().needsHandOffBeforeQuitting)
        // Nothing loaded, so Spotify would queue it nowhere.
        let idle = heldList(["a"])
        idle.update(UpNextPlayerState())
        #expect(!idle.needsHandOffBeforeQuitting)
    }

    @Test func aSongThatCantGoBeforeQuittingStaysSaved() async throws {
        let defaults = try #require(UserDefaults(suiteName: "UpNextTests-\(UUID().uuidString)"))
        spotify.stub("POST", "me/player/queue", .failure(.notConnectedToInternet))
        let upNext = makeUpNext(defaults: defaults)
        upNext.update(Self.playing(Self.song("now"), left: 120))
        _ = upNext.hold(Self.song("a"))

        await upNext.handOffBeforeQuitting()

        #expect(makeUpNext(defaults: defaults).songs.map(\.trackID) == ["a"])
    }

    @Test func quittingDoesntWaitLongForAStalledRequest() async throws {
        let defaults = try #require(UserDefaults(suiteName: "UpNextTests-\(UUID().uuidString)"))
        spotify.stub("POST", "me/player/queue", .noContent)
        await spotify.tokens.hold()
        let upNext = makeUpNext(defaults: defaults)
        upNext.update(Self.playing(Self.song("now"), left: 120))
        _ = upNext.hold(Self.song("a"))
        _ = upNext.hold(Self.song("b"))

        await upNext.handOffBeforeQuitting(within: .milliseconds(50))
        #expect(makeUpNext(defaults: defaults).songs.map(\.trackID) == ["a", "b"])

        // Not quitting after all, and it got there: it isn't sent twice.
        await spotify.tokens.releaseAll()
        #expect(await waitUntil { upNext.songs.map(\.trackID) == ["b"] })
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

    @Test func theDemoCountsItsSongStartingOverAsTheNextPlaying() async {
        let upNext = makeUpNext(isDemo: true)
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))
        _ = upNext.hold(Self.song("b"))

        let sent = await upNext.update(Self.playing(current, left: 20))?.value
        // One at a time, as with Spotify, not the whole list at once.
        #expect(upNext.update(Self.playing(current, left: 19)) == nil)

        #expect(sent == true)
        #expect(queued.isEmpty)
        #expect(upNext.handedOff?.song.trackID == "a")
        #expect(upNext.songs.map(\.trackID) == ["b"])

        upNext.update(Self.playing(current, left: 200))

        #expect(upNext.handedOff == nil)
    }

    @Test func theDemosMadeUpQueueDoesntSendTheRestAlong() async {
        let upNext = makeUpNext(isDemo: true)
        let current = Self.song("now")
        upNext.update(Self.playing(current, left: 120))
        _ = upNext.hold(Self.song("a"))
        _ = upNext.hold(Self.song("b"))
        _ = await upNext.update(Self.playing(current, left: 20))?.value

        // An open queue loads the demo's queue, which never lists the songs handed over.
        clock.advance(UpNext.settleTime)
        upNext.spotifyQueueLoaded(PlayerQueue.demoQueue, at: clock.now)

        #expect(upNext.handedOff?.song.trackID == "a")
        #expect(upNext.songs.map(\.trackID) == ["b"])
        #expect(upNext.update(Self.playing(current, left: 15)) == nil)
    }

    @Test func demoRunsKeepTheirListToThemselves() throws {
        #expect(UpNext.storage(isDemo: true) == nil)
        #expect(UpNext.storage(isDemo: false) === UserDefaults.standard)

        let defaults = try #require(UserDefaults(suiteName: "UpNextTests-\(UUID().uuidString)"))
        let real = makeUpNext(defaults: defaults)
        real.update(Self.playing(Self.song("now"), left: 120))
        _ = real.hold(Self.song("a"))

        let demo = makeUpNext(defaults: UpNext.storage(isDemo: true), isDemo: true)
        #expect(demo.songs.isEmpty)
        demo.update(Self.playing(Self.song("now"), left: 120))
        _ = demo.hold(Self.song("demo"))

        #expect(makeUpNext(defaults: defaults).songs.map(\.trackID) == ["a"])
    }

    // MARK: Polling

    @Test func onlyTheMacKeepsPollingOffScreenForHeldSongs() {
        #expect(SpotifyPlayerService.isLive(inBackground: true, keepsPollingInBackground: false, holdsUpNext: true, isMac: true))
        #expect(!SpotifyPlayerService.isLive(inBackground: true, keepsPollingInBackground: false, holdsUpNext: true, isMac: false))
        #expect(!SpotifyPlayerService.isLive(inBackground: true, keepsPollingInBackground: false, holdsUpNext: false, isMac: true))
        #expect(SpotifyPlayerService.isLive(inBackground: false, keepsPollingInBackground: false, holdsUpNext: false, isMac: false))
    }

    @Test func aSleepingMacDoesntCountOnTheSong() {
        // Held songs would otherwise keep it "live", counting the sleep as playing time.
        #expect(!SpotifyPlayerService.isLive(inBackground: true, keepsPollingInBackground: false, holdsUpNext: true, isAsleep: true, isMac: true))
        #expect(!SpotifyPlayerService.isLive(inBackground: false, keepsPollingInBackground: false, holdsUpNext: false, isAsleep: true, isMac: true))
    }

    @Test func pollsSlowDownOutOfSight() {
        func interval(background: Bool = true, seen: Bool = false, held: Bool = false, playing: Bool = true, quiet: TimeInterval = 0) -> TimeInterval {
            SpotifyPlayerService.pollInterval(inBackground: background, isSeen: seen, holdsUpNext: held, isPlaying: playing, quietFor: quiet)
        }
        // Every second on screen, and in a floating window someone can see.
        #expect(interval(background: false, playing: false, quiet: 5_000) == 0)
        #expect(interval(seen: true) == 0)
        #expect(interval(seen: true, playing: false) == 5)
        // Locked, or a hidden Mac window: often enough to hand a held song over in time.
        #expect(interval() == 15)
        #expect(interval(held: true) * 2 < TimeInterval(UpNext.handOffLeadMs) / 1000)
        #expect(interval(held: true, playing: false, quiet: 30) == 10)
        #expect(interval(held: true, playing: false, quiet: 3_600) == 60)
    }
}
