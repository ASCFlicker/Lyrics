import Foundation
import Testing
@testable import Lyrics

/// Where the app's held songs show among Spotify's queue, and which song plays next.
@MainActor
@Suite("Queue order with held songs")
struct QueueOrderTests {
    static func track(_ id: String) -> Track {
        Track(id: id, name: id, durationMs: 200_000, artists: [Artist(name: "A")], album: Album(name: "Album", images: []))
    }

    let spotify = [Self.track("s1"), Self.track("s2"), Self.track("s3")]
    let held = [QueuedSong(Self.track("h1")), QueuedSong(Self.track("h2"))]

    @Test func withNothingHandedOverHeldSongsComeFirst() {
        let next = QueueOrder.arrange(spotify: spotify, held: held, sent: nil)

        #expect(next.before.isEmpty)
        #expect(next.held == held)
        #expect(next.after.map(\.track.id) == ["s1", "s2", "s3"])
        #expect(next.rows.map(\.track.id) == ["h1", "h2", "s1", "s2", "s3"])
    }

    @Test func heldSongsFollowTheOneHandedOver() {
        // Spotify plays the handed-over song after what was queued in Spotify before it.
        let sent = QueuedSong(Self.track("s2"))

        let next = QueueOrder.arrange(spotify: spotify, held: held, sent: sent)

        #expect(next.before.map(\.track.id) == ["s1", "s2"])
        #expect(next.after.map(\.track.id) == ["s3"])
        #expect(next.rows.map(\.track.id) == ["s1", "s2", "h1", "h2", "s3"])
    }

    @Test func aSongHandedOverButNotInSpotifysQueueYetShowsFirst() {
        let sent = QueuedSong(Self.track("new"))

        let next = QueueOrder.arrange(spotify: spotify, held: held, sent: sent)

        #expect(next.before == [.sent(sent)])
        #expect(next.rows.map(\.track.id) == ["new", "h1", "h2", "s1", "s2", "s3"])
    }

    @Test func copiesOfOneSongAreToldApart() {
        let twice = [Self.track("s1"), Self.track("s1")]
        let copies = [QueuedSong(Self.track("h1")), QueuedSong(Self.track("h1"))]

        let rows = QueueOrder.arrange(spotify: twice, held: copies, sent: nil).rows

        #expect(Set(rows.map(\.id)).count == 4)
    }

    @Test func emptyWhenNothingIsQueued() {
        #expect(QueueOrder.arrange(spotify: [], held: [], sent: nil).isEmpty)
        #expect(!QueueOrder.arrange(spotify: [], held: held, sent: nil).isEmpty)
    }

    @Test func theNextSongsLyricsAreForTheTopHeldSong() {
        let upNext = UpNext(api: StubSpotify().api, defaults: nil, isDemo: false, report: { _ in })
        upNext.update(UpNextPlayerState(track: Self.track("now"), isPlaying: true, progressMs: 0))
        _ = upNext.hold(Self.track("h1"))

        #expect(QueueOrder.next(spotify: spotify, upNext: upNext)?.id == "h1")
    }

    @Test func withNothingHeldTheNextSongIsSpotifys() {
        let upNext = UpNext(api: StubSpotify().api, defaults: nil, isDemo: false, report: { _ in })

        #expect(QueueOrder.next(spotify: spotify, upNext: upNext)?.id == "s1")
    }

    // MARK: Like checks

    @Test func everyRowIsCheckedForLikeOnceInRowOrder() {
        // s2 is in Spotify's queue twice; the held songs come first.
        let spotify = [Self.track("s1"), Self.track("s2"), Self.track("s2")]

        let next = QueueOrder.arrange(spotify: spotify, held: held, sent: nil)

        #expect(next.likeCheckURIs == ["spotify:track:h1", "spotify:track:h2", "spotify:track:s1", "spotify:track:s2"])
    }

    @Test func localFilesArentCheckedForLike() {
        var local = Self.track("local")
        local.uri = "spotify:local:Me:Memos:Demo:1"

        let next = QueueOrder.arrange(spotify: [local, Self.track("s1")], held: [], sent: nil)

        #expect(next.likeCheckURIs == ["spotify:track:s1"])
    }
}
