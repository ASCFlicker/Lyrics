import Foundation
import Testing
@testable import Lyrics

@MainActor
@Suite("Tapping a queue row")
struct QueueRowTapTests {
    let spotify = StubSpotify()
    let handOff = UpNext.HandOff(song: QueuedSong(UpNextTests.song("a")), at: .now, during: "now", isSkippedTo: false)

    // MARK: When Next plays the tapped copy

    @Test func onlyTheFirstSpotifyCopyUsesNext() {
        let track = handOff.song.track
        let rows = QueueOrder.arrange(spotify: [track, track], held: [QueuedSong(track)], sent: handOff.song).rows

        #expect(rows.filter { $0.isNextHandOff(handOff, first: track) } == [.spotify(track, position: 0)])
    }

    @Test func aSentRowUsesNextWhenTheRefreshFindsItFirst() {
        let track = handOff.song.track
        let row = QueueOrder.Row.sent(handOff.song)

        #expect(row.isNextHandOff(handOff, first: track))
        #expect(!row.isNextHandOff(handOff, first: nil))
        #expect(!QueueOrder.Row.sent(QueuedSong(track)).isNextHandOff(handOff, first: track))
        #expect(!QueueOrder.Row.held(handOff.song).isNextHandOff(handOff, first: track))
    }

    @Test func nextRequiresTheSameFirstSongAndAPendingHandOff() {
        let track = handOff.song.track
        let other = UpNextTests.song("other")
        var skipped = handOff
        skipped.isSkippedTo = true

        for row in [QueueOrder.Row.spotify(track, position: 0), .sent(handOff.song)] {
            #expect(!row.isNextHandOff(handOff, first: other))
            #expect(!row.isNextHandOff(nil, first: track))
            #expect(!row.isNextHandOff(skipped, first: track))
        }
        #expect(!QueueOrder.Row.spotify(other, position: 0).isNextHandOff(handOff, first: track))
    }

    // MARK: Playing a held song

    func heldList() throws -> UpNext {
        let upNext = UpNext(api: spotify.api, defaults: nil, isDemo: false, report: { _ in })
        upNext.signedIn(as: "first")
        upNext.update(UpNextTests.playing(UpNextTests.song("now"), left: 120))
        for id in ["a", "b", "c"] {
            try #require(upNext.hold(UpNextTests.song(id)))
        }
        return upNext
    }

    func playMiddleSong(_ response: StubResponse) async throws -> (before: [QueuedSong], after: [QueuedSong]) {
        spotify.stub("PUT", "me/player/play", response)
        let upNext = try heldList()
        let before = upNext.songs
        let taken = try #require(upNext.take(before[1].id))
        let service = PlayService(api: spotify.api, onPlaybackChanged: {}, currentSignIn: { 0 })

        await upNext.playTaken(taken, context: nil, with: service)

        let requests = spotify.requests("PUT", "me/player/play")
        #expect(requests.count == 1)
        #expect(requests.first?.json?["uris"] as? [String] == [before[1].uri])
        return (before, upNext.songs)
    }

    @Test func aRefusedPlayRestoresTheSameCopyWhereItWas() async throws {
        let (before, after) = try await playMiddleSong(.error(403, message: "Restriction violated"))
        #expect(after == before)
    }

    @Test func anAcceptedPlayLeavesTheSongOutOfTheList() async throws {
        let (before, after) = try await playMiddleSong(.noContent)
        #expect(after == [before[0], before[2]])
    }

    /// The token's refresh failed, so the play never went out.
    @Test(arguments: [URLError.Code.timedOut, .networkConnectionLost, .cancelled])
    func aSignInThatDoesntAnswerRestoresTheSong(_ code: URLError.Code) async throws {
        let upNext = try heldList()
        let before = upNext.songs
        let taken = try #require(upNext.take(before[1].id))
        let service = PlayService(api: spotify.api, onPlaybackChanged: {}, currentSignIn: { 0 })
        await spotify.tokens.fail(with: URLError(code))

        await upNext.playTaken(taken, context: nil, with: service)

        #expect(spotify.requests("PUT", "me/player/play").isEmpty)
        #expect(upNext.songs == before)
    }

    @Test(arguments: [URLError.Code.timedOut, .networkConnectionLost])
    func aLostReplyDoesntRequeueASongThatMayBePlaying(_ code: URLError.Code) async throws {
        let (before, after) = try await playMiddleSong(.failure(code))
        #expect(after == [before[0], before[2]])
    }

    @Test func aLateRefusalAfterResetLeavesTheNewAccountsListAlone() async throws {
        spotify.stub("PUT", "me/player/play", .error(403, message: "Restriction violated"))
        let upNext = try heldList()
        let taken = try #require(upNext.take(upNext.songs[1].id))
        let service = PlayService(api: spotify.api, onPlaybackChanged: {}, currentSignIn: { 0 })
        await spotify.tokens.hold()
        let play = Task { await upNext.playTaken(taken, context: nil, with: service) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        upNext.reset()
        upNext.signedIn(as: "second")
        upNext.update(UpNextTests.playing(UpNextTests.song("now"), left: 120))
        #expect(upNext.hold(UpNextTests.song("new")))
        let newList = upNext.songs
        await spotify.tokens.releaseAll()
        await play.value

        #expect(spotify.requests("PUT", "me/player/play").count == 1)
        #expect(upNext.songs == newList)
    }
}
