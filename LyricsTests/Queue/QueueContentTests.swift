import Foundation
import Testing
@testable import Lyrics

@Suite("Queue in place of the lyrics")
struct QueueContentTests {
    static func track(_ id: String) -> Track {
        Track(id: id, name: id, durationMs: 1000, artists: [Artist(name: "A")], album: Album(name: "Album", images: []))
    }

    let playing = Self.track("tr1")
    let upNext = [Self.track("tr2"), Self.track("tr3")]

    @Test func nothingPlayingShowsNoQueue() {
        let content = QueueContent.make(track: nil, hasLoaded: true, loadedFor: "tr1", isLoading: false, upNext: upNext, error: nil)
        #expect(content == .nothingPlaying)
    }

    @Test func firstLoadShowsASpinner() {
        let content = QueueContent.make(track: playing, hasLoaded: false, loadedFor: nil, isLoading: true, upNext: [], error: nil)
        #expect(content == .loading)
    }

    @Test func loadedQueueListsTheSongThenWhatsNext() {
        let content = QueueContent.make(track: playing, hasLoaded: true, loadedFor: "tr1", isLoading: false, upNext: upNext, error: nil)
        #expect(content == .tracks(current: playing, upNext: upNext, error: nil))
    }

    @Test func emptyQueueStillShowsTheSongPlaying() {
        let content = QueueContent.make(track: playing, hasLoaded: true, loadedFor: "tr1", isLoading: false, upNext: [], error: nil)
        #expect(content == .tracks(current: playing, upNext: [], error: nil))
    }

    @Test func queueFromThePreviousSongIsNotShown() {
        // The song moved on to tr2; the old answer still lists tr2 as next.
        let next = Self.track("tr2")
        let content = QueueContent.make(track: next, hasLoaded: true, loadedFor: "tr1", isLoading: true, upNext: upNext, error: nil)
        #expect(content == .loading)
    }

    @Test func failedFirstLoadOffersTryAgain() {
        let content = QueueContent.make(track: playing, hasLoaded: false, loadedFor: nil, isLoading: false, upNext: [], error: "Offline")
        #expect(content == .failed("Offline"))
    }

    @Test func failedLoadForANewSongOffersTryAgain() {
        let next = Self.track("tr2")
        let content = QueueContent.make(track: next, hasLoaded: true, loadedFor: "tr1", isLoading: false, upNext: upNext, error: "Offline")
        #expect(content == .failed("Offline"))
    }

    @Test func retryingShowsTheSpinnerAgain() {
        let content = QueueContent.make(track: playing, hasLoaded: false, loadedFor: nil, isLoading: true, upNext: [], error: "Offline")
        #expect(content == .loading)
    }

    @Test func failedRefreshKeepsTheListWithANote() {
        let content = QueueContent.make(track: playing, hasLoaded: true, loadedFor: "tr1", isLoading: false, upNext: upNext, error: "Offline")
        #expect(content == .tracks(current: playing, upNext: upNext, error: "Offline"))
    }

    // MARK: Held songs while Spotify's queue loads

    @Test func heldSongsShowWhileSpotifysQueueLoads() {
        let next = Self.track("tr2")
        let content = QueueContent.make(track: next, hasLoaded: true, loadedFor: "tr1", isLoading: true, upNext: upNext, error: nil, hasHeld: true)

        #expect(content == .held(current: next, error: nil))
        // A list, with no songs of Spotify's yet, and a spinner where they'll go.
        let list = content.list
        #expect(list?.current == next)
        #expect(list?.spotify == [])
        #expect(list?.isLoadingSpotify == true)
    }

    @Test func heldSongsStayWhenSpotifysQueueFails() {
        // They can still be moved or removed before one goes to Spotify. The error shows under
        // them with Try Again, which the full-screen error had (the Mac has no pull to refresh).
        let content = QueueContent.make(track: playing, hasLoaded: false, loadedFor: nil, isLoading: false, upNext: [], error: "Offline", hasHeld: true)

        #expect(content == .held(current: playing, error: "Offline"))
        #expect(content.list?.error == "Offline")
        #expect(content.list?.isLoadingSpotify == false)
    }

    @Test func tryingAgainWithHeldSongsShowsTheSpinnerNotTheError() {
        let content = QueueContent.make(track: playing, hasLoaded: false, loadedFor: nil, isLoading: true, upNext: [], error: "Offline", hasHeld: true)

        #expect(content == .held(current: playing, error: nil))
        #expect(content.list?.isLoadingSpotify == true)
    }

    @Test func aLoadedQueueIsTheSameListWithOrWithoutHeldSongs() {
        let held = QueueContent.make(track: playing, hasLoaded: true, loadedFor: "tr1", isLoading: false, upNext: upNext, error: nil, hasHeld: true)
        let without = QueueContent.make(track: playing, hasLoaded: true, loadedFor: "tr1", isLoading: false, upNext: upNext, error: nil)

        #expect(held == without)
        #expect(held.list?.spotify == upNext)
        #expect(held.list?.isLoadingSpotify == false)
    }

    @Test func statesWithoutAListShowNone() {
        #expect(QueueContent.nothingPlaying.list == nil)
        #expect(QueueContent.loading.list == nil)
        #expect(QueueContent.failed("Offline").list == nil)
    }
}
