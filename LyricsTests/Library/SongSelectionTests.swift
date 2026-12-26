import Foundation
import SwiftUI
import Testing
@testable import Lyrics

/// Most tests here are about songs.
private extension SongSelection {
    func select(_ track: Track, row: UUID, on page: AppRoute? = nil) {
        select(.track(track), row: row, on: page)
    }

    func state(of track: Track, row: UUID, on page: AppRoute? = nil, showsCurrent: Bool = true, isKnownCurrent: Bool = false) -> SongRowState {
        state(of: .track(track), row: row, on: page, showsCurrent: showsCurrent, isKnownCurrent: isKnownCurrent)
    }
}

@MainActor
@Suite("Song selection")
struct SongSelectionTests {
    static func song(_ id: String, name: String? = nil) -> Track {
        Track(
            id: id,
            name: name ?? "Song \(id)",
            durationMs: 200_000,
            artists: [Artist(name: "Artist")],
            album: Album(name: "Album", images: []),
            uri: "spotify:track:\(id)"
        )
    }

    static func episode(_ id: String) throws -> Episode {
        let json = #"{"id": "\#(id)", "name": "Episode \#(id)", "duration_ms": 1800000, "images": []}"#
        return try JSONDecoder().decode(Episode.self, from: Data(json.utf8))
    }

    private let selection = SongSelection()
    private let a = SongSelectionTests.song("a"), b = SongSelectionTests.song("b"), c = SongSelectionTests.song("c")
    private let row = UUID(), other = UUID()

    @Test func aTapShowsAtOnceAndGivesWayToTheSongPlaying() {
        selection.update(current: a, isPlaying: true)
        #expect(selection.state(of: a, row: other) == .playing)

        selection.select(b, row: row)
        #expect(selection.state(of: b, row: row) == .selected)
        #expect(selection.state(of: a, row: other) == .playing)

        selection.update(current: b, isPlaying: true)
        #expect(selection.selected == nil)
        #expect(selection.state(of: b, row: row) == .playing)
        #expect(selection.state(of: a, row: other) == .idle)

        selection.update(current: b, isPlaying: false)
        #expect(selection.state(of: b, row: row) == .paused)
        selection.update(current: nil, isPlaying: false)
        #expect(selection.state(of: b, row: row) == .idle)
    }

    @Test func onlyTheCopyTappedIsHighlighted() {
        selection.select(a, row: row)
        #expect(selection.state(of: a, row: row, showsCurrent: false) == .selected)
        #expect(selection.state(of: a, row: other, showsCurrent: false) == .idle)
        #expect(selection.state(of: a, row: other) == .idle)
    }

    @Test func songsToComeArentMarkedAsTheOnePlaying() {
        selection.update(current: a, isPlaying: true)
        #expect(selection.state(of: a, row: row, showsCurrent: false) == .idle)
        #expect(selection.state(of: a, row: other, showsCurrent: false, isKnownCurrent: true) == .playing)
        // Another copy of it can still be picked.
        selection.select(a, row: row)
        #expect(selection.state(of: a, row: row, showsCurrent: false) == .selected)
    }

    @Test func anEarlierPlayLandingLateKeepsTheNewerPick() {
        selection.select(a, row: row)
        selection.select(b, row: other)
        #expect(selection.state(of: a, row: row) == .idle)
        selection.update(current: a, isPlaying: true)
        #expect(selection.state(of: a, row: row) == .playing)
        #expect(selection.state(of: b, row: other) == .selected)
        selection.update(current: b, isPlaying: true)
        #expect(selection.state(of: a, row: row) == .idle)
        #expect(selection.state(of: b, row: other) == .playing)
    }

    /// Scrolled away, or on another tab: the same song there shows the pick, but not a queued copy.
    @Test func aPickOutlivesItsRow() {
        selection.select(a, row: row)
        selection.row(other, shows: nil)
        #expect(selection.state(of: a, row: other) == .idle)
        selection.row(row, shows: nil)
        #expect(selection.state(of: a, row: other) == .selected)
        #expect(selection.state(of: b, row: other) == .idle)
        #expect(selection.state(of: a, row: other, showsCurrent: false) == .idle)
        // Back on screen, it's the row tapped again.
        selection.row(row, shows: .track(a))
        #expect(selection.state(of: a, row: row) == .selected)
        #expect(selection.state(of: a, row: other) == .idle)
    }

    /// Some lists tell their rows apart by position, so a change gives a row another song.
    @Test func aRowThatTakesAnotherSongLeavesThePickToTheSongsNewRow() {
        selection.select(a, row: row)
        selection.row(row, shows: .track(b))
        #expect(selection.state(of: b, row: row) == .idle)
        #expect(selection.state(of: a, row: other) == .selected)
    }

    @Test func aPausedSongPickedAgainShowsItAtOnce() {
        selection.update(current: a, isPlaying: false)
        #expect(selection.state(of: a, row: row) == .paused)
        selection.select(a, row: row)
        #expect(selection.state(of: a, row: row) == .selected)
        selection.update(current: a, isPlaying: true)
        #expect(selection.selected == nil)
        #expect(selection.state(of: a, row: row) == .playing)
    }

    // MARK: The same song twice

    @Test func onlyTheCopyPickedShowsAsPlaying() {
        selection.select(a, row: row)
        selection.update(current: a, isPlaying: true)
        #expect(selection.state(of: a, row: row) == .playing)
        #expect(selection.state(of: a, row: other) == .idle)
        // The song's row on another page shows it too.
        #expect(selection.state(of: a, row: other, on: .likedSongs) == .playing)
        // With that copy scrolled away, the one left does.
        selection.row(row, shows: nil)
        #expect(selection.state(of: a, row: other) == .playing)
        selection.row(row, shows: .track(a))
        #expect(selection.state(of: a, row: other) == .idle)
    }

    /// Spotify doesn't say which copy it is.
    @Test func everyCopyShowsAsPlayingWhenItWasntPickedHere() {
        selection.select(a, row: row)
        selection.update(current: a, isPlaying: true)
        selection.update(current: b, isPlaying: true)
        selection.update(current: a, isPlaying: true)
        #expect(selection.state(of: a, row: row) == .playing)
        #expect(selection.state(of: a, row: other) == .playing)
    }

    @Test func pickingAnotherCopyMovesTheMarkerThere() async {
        let selection = SongSelection(hold: .seconds(60), repeatHold: .milliseconds(20))
        selection.select(a, row: row)
        selection.update(current: a, isPlaying: true)
        selection.select(a, row: other)
        #expect(selection.state(of: a, row: row) == .playing)
        #expect(selection.state(of: a, row: other) == .selected)
        #expect(await waitUntil { selection.selected == nil })
        #expect(selection.state(of: a, row: row) == .idle)
        #expect(selection.state(of: a, row: other) == .playing)
    }

    // MARK: Podcast episodes

    /// Spotify says that an episode is playing, but not which one, so no row may claim to be it.
    @Test func anEpisodeOnlyEverShowsAsPicked() throws {
        let episode = PlayableItem.episode(try Self.episode("e"))
        selection.update(current: a, isPlaying: true)
        selection.select(episode, row: row)
        #expect(selection.state(of: episode, row: row) == .selected)
        #expect(selection.state(of: episode, row: other) == .idle)
        #expect(selection.state(of: a, row: other) == .playing)

        selection.update(current: nil, isPlaying: true)
        #expect(selection.selected == nil)
        #expect(selection.state(of: episode, row: row) == .idle)
        #expect(selection.state(of: a, row: other) == .idle)
        selection.update(current: nil, isPlaying: false)
        #expect(selection.state(of: episode, row: row) == .idle)
    }

    @Test func anEpisodeStartingWithNothingLoadedEndsItsPick() throws {
        selection.select(.episode(try Self.episode("e")), row: row)
        selection.update(current: nil, isPlaying: false)
        #expect(selection.selected != nil)
        selection.update(current: nil, isPlaying: true)
        #expect(selection.selected == nil)
    }

    /// Nothing tells one episode from the next.
    @Test func anEpisodePickedDuringAnotherLetsGoSoon() async throws {
        let selection = SongSelection(hold: .seconds(60), repeatHold: .milliseconds(20))
        let episode = PlayableItem.episode(try Self.episode("e"))
        selection.update(current: nil, isPlaying: true)
        selection.select(episode, row: row)
        #expect(selection.state(of: episode, row: row) == .selected)
        #expect(await waitUntil { selection.selected == nil })
    }

    @Test func anEpisodeThatNeverStartsLetsGo() async throws {
        let episode = PlayableItem.episode(try Self.episode("e"))
        let alone = SongSelection(hold: .milliseconds(20))
        alone.select(episode, row: row)
        #expect(await waitUntil { alone.selected == nil })

        let overtaken = SongSelection(hold: .seconds(60), overtakenHold: .milliseconds(20))
        overtaken.select(episode, row: row)
        overtaken.update(current: b, isPlaying: true)
        #expect(overtaken.selected != nil)
        #expect(await waitUntil { overtaken.selected == nil })
    }

    @Test func anEpisodeStartingLateKeepsTheSongPickedAfterIt() {
        selection.select(a, row: row)
        selection.update(current: nil, isPlaying: true)
        #expect(selection.state(of: a, row: row) == .selected)
    }

    @Test func anEpisodesPickOutlivesItsRow() throws {
        let episode = PlayableItem.episode(try Self.episode("e"))
        selection.select(episode, row: row)
        selection.row(row, shows: nil)
        #expect(selection.state(of: episode, row: other) == .selected)
        #expect(selection.state(of: .episode(try Self.episode("f")), row: other) == .idle)
        selection.row(row, shows: episode)
        #expect(selection.state(of: episode, row: other) == .idle)
    }

    @Test func aSongPlayedUnderAnotherIDStillMarksTheOnePicked() {
        let listed = Self.song("old", name: "Same"), played = Self.song("new", name: "Same")
        selection.select(listed, row: row)
        selection.update(current: played, isPlaying: true)
        #expect(selection.selected == nil)
        #expect(selection.state(of: listed, row: row) == .playing)
        selection.update(current: c, isPlaying: true)
        #expect(selection.state(of: listed, row: row) == .idle)
    }

    @Test func aSongThatNeverStartsLetsGo() async {
        let selection = SongSelection(hold: .milliseconds(20))
        selection.select(a, row: row)
        #expect(await waitUntil { selection.selected == nil })
    }

    @Test func aSongReplacedByAnotherLetsGoSooner() async {
        let selection = SongSelection(hold: .seconds(60), overtakenHold: .milliseconds(20))
        selection.select(a, row: row)
        selection.update(current: b, isPlaying: true)
        #expect(selection.selected != nil)
        #expect(await waitUntil { selection.selected == nil })
    }

    @Test func playingTheSameSongAgainLetsGo() async {
        let selection = SongSelection(hold: .seconds(60), repeatHold: .milliseconds(20))
        selection.update(current: a, isPlaying: true)
        selection.select(a, row: row)
        #expect(selection.selected != nil)
        #expect(await waitUntil { selection.selected == nil })
        #expect(selection.state(of: a, row: row) == .playing)
    }

    /// A new pick mustn't go when the time of the one before it is up.
    @Test func aNewPickGetsItsOwnTime() async {
        let selection = SongSelection(hold: .seconds(60), repeatHold: .milliseconds(20))
        selection.update(current: a, isPlaying: true)
        selection.select(a, row: row)
        selection.select(b, row: other)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(selection.selected?.item == .track(b))
    }

    // MARK: Looks

    @Test func aHighlightShowsAtOnceAndOnlyFadesAway() {
        for state in [SongRowState.selected, .playing, .paused] {
            #expect(SongHighlight.animation(to: state, reduceMotion: false) == nil)
        }
        #expect(SongHighlight.animation(to: .idle, reduceMotion: false) != nil)
        #expect(SongHighlight.animation(to: .idle, reduceMotion: true) == nil)
    }

    @Test func everyHighlightHasASymbolAndWords() {
        for state in [SongRowState.selected, .playing, .paused] {
            #expect(state.isHighlighted)
            #expect(state.symbol != nil)
            #expect(!state.accessibilityValue.isEmpty)
        }
        #expect(!SongRowState.idle.isHighlighted)
        #expect(SongRowState.idle.symbol == nil)
    }

    #if os(macOS)
    // MARK: In a window

    private var label: String {
        "Song a, Artist, \(TrackRow.spokenDuration(ms: 200_000))"
    }

    @Test func clickingARowSelectsItBeforePlaying() async {
        var pickedAtPlay: [PlayableItem?] = []
        let window = await HostedWindow(size: CGSize(width: 400, height: 80)) {
            TrackRow(track: a) { pickedAtPlay.append(selection.selected?.item) }
                .padding()
                .environment(selection)
        }
        defer { window.close() }
        await window.click(CGPoint(x: 200, y: 40))
        #expect(pickedAtPlay == [.track(a)])
    }

    /// The queue's row for the song playing does nothing when it's clicked.
    @Test func clickingARowThatOnlyShowsItsSongKeepsThePick() async {
        selection.select(b, row: other)
        let window = await HostedWindow(size: CGSize(width: 400, height: 80)) {
            TrackRow(track: a, isPlaying: true, onPlay: nil)
                .padding()
                .environment(selection)
        }
        defer { window.close() }
        await window.click(CGPoint(x: 200, y: 40))
        #expect(selection.selected?.item == .track(b))
        #expect(selection.selected?.row == other)
    }

    @Test func clickingAnEpisodeSelectsItBeforePlaying() async throws {
        let episode = try Self.episode("e")
        var pickedAtPlay: [PlayableItem?] = []
        let window = await HostedWindow(size: CGSize(width: 400, height: 80)) {
            EpisodeRow(episode: episode, onPlay: { pickedAtPlay.append(selection.selected?.item) })
                .padding()
                .environment(selection)
        }
        defer { window.close() }
        await window.click(CGPoint(x: 200, y: 40))
        #expect(pickedAtPlay == [.episode(episode)])
    }

    @Test func voiceOverSelectsAnEpisodeBeforePlaying() async throws {
        let episode = try Self.episode("e")
        var pickedAtPlay: [PlayableItem?] = []
        let window = await HostedWindow(size: CGSize(width: 400, height: 80), readsAccessibility: true) {
            EpisodeRow(episode: episode, onPlay: { pickedAtPlay.append(selection.selected?.item) })
                .padding()
                .environment(selection)
        }
        defer { window.close() }
        #expect(await window.press("Episode e, Podcast episode, \(TrackRow.spokenDuration(ms: episode.durationMs))"))
        #expect(pickedAtPlay == [.episode(episode)])
    }

    /// The highlight goes around the row, which mustn't take its swipes away.
    @Test func aHighlightedEpisodeCanBeSwiped() async throws {
        let episode = try Self.episode("e")
        selection.select(.episode(episode), row: other)
        selection.row(other, shows: nil)
        let window = await HostedWindow(size: CGSize(width: 400, height: 200)) {
            List {
                EpisodeRow(episode: episode, swipes: RowSwipes(leading: [.queue], trailing: [.remove]), onPlay: {})
            }
            .environment(selection)
        }
        defer { window.close() }
        let list = try #require(window.views(NSTableView.self).first)
        func swipes(_ edge: NSTableView.RowActionEdge) -> [String]? {
            list.delegate?.tableView?(list, rowActionsForRow: 0, edge: edge).map(\.title)
        }
        #expect(swipes(.leading) == ["Queue"])
        #expect(swipes(.trailing) == ["Remove"])
    }

    @Test func voiceOverSelectsARowBeforePlaying() async {
        var pickedAtPlay: [PlayableItem?] = []
        let window = await HostedWindow(size: CGSize(width: 400, height: 80), readsAccessibility: true) {
            TrackRow(track: a) { pickedAtPlay.append(selection.selected?.item) }
                .padding()
                .environment(selection)
        }
        defer { window.close() }
        #expect(await window.press(label))
        #expect(pickedAtPlay == [.track(a)])
    }

    @Test func aSidewaysDragDoesntSelect() async {
        let window = await HostedWindow(size: CGSize(width: 400, height: 80)) {
            TrackRow(track: a) {}
                .padding()
                .environment(selection)
        }
        defer { window.close() }
        await window.drag(from: CGPoint(x: 100, y: 40), by: CGSize(width: 150, height: 0))
        #expect(selection.selected == nil)
    }

    @Observable
    final class Account {
        var signIn = 0
    }

    private struct Followed: View {
        let selection: SongSelection
        let track: Track
        let service: PlayService
        let account: Account

        var body: some View {
            Color.clear.modifier(SongSelectionUpdates(
                selection: selection, track: track, isPlaying: true, signIn: account.signIn, playService: service
            ))
        }
    }

    private func followed(_ service: PlayService, account: Account = Account()) async -> HostedWindow {
        await HostedWindow(size: CGSize(width: 100, height: 100)) {
            Followed(selection: selection, track: c, service: service, account: account)
        }
    }

    @Test func aFailedPlayClearsThePick() async throws {
        let spotify = StubSpotify()
        spotify.stub("PUT", "me/player/play", .error(403, reason: "PREMIUM_REQUIRED"))
        let service = PlayService(api: spotify.api, onPlaybackChanged: {})
        let window = await followed(service)
        defer { window.close() }
        #expect(selection.current == c)

        // The song twice, as the second time the same message shows.
        for item in [PlayableItem.track(a), .track(a), .episode(try Self.episode("e"))] {
            selection.select(item, row: row)
            await service.play(trackURIs: [item.uri])
            #expect(service.errorMessage != nil)
            #expect(await waitUntil { selection.selected == nil })
        }
    }

    /// They say nothing of the song picked, which may still start.
    @Test func otherFailuresKeepThePick() async throws {
        let spotify = StubSpotify()
        let service = PlayService(api: spotify.api, onPlaybackChanged: {})
        let window = await followed(service)
        defer { window.close() }
        selection.select(a, row: row)

        func keepsThePick(_ message: String, _ fail: () async -> Void) async {
            await fail()
            #expect(await waitUntil { service.errorMessage?.hasPrefix(message) == true }, "\(message)")
            await window.settle()
            #expect(selection.selected?.item == .track(a), "\(message)")
        }

        spotify.stub("PUT", "me/library", .error(500))
        let actions = SongQuickActions(playService: service, library: LibraryStore(api: spotify.api, isDemo: false))
        await keepsThePick("Couldn't add to Liked Songs") { await actions.like(b) }
        var local = b
        local.uri = "spotify:local:Me:Memos:Demo:1"
        await keepsThePick("Local files can't be added") { await actions.like(local) }

        spotify.stub("GET", "me", json: PlaylistJSON.me)
        _ = StubPlaylist(spotify, songs: ["a", "b"])
        let playlist = spotify.playlistPage(playService: service)
        await playlist.loadIfNeeded()
        // Off screen, where a failed change shows here rather than in an alert on the page.
        let page = UUID()
        playlist.appeared(page)
        playlist.disappeared(page)
        spotify.stub("DELETE", "playlists/pl1/items", .error(500))
        await keepsThePick("Couldn't change ") {
            playlist.remove(at: [0])
            await playlist.finishEdits()
        }
        spotify.stub("GET", "playlists/pl1", .error(500))
        await keepsThePick("Couldn't refresh the playlist") { await playlist.reload() }

        for (status, message) in [(500, "Couldn't give Spotify your next song"), (400, "Spotify couldn't queue ")] {
            spotify.stub("POST", "me/player/queue", .error(status))
            let upNext = UpNext(api: spotify.api, defaults: nil, isDemo: false, report: { service.announce(error: $0) })
            upNext.update(UpNextTests.playing(c, left: 120))
            #expect(upNext.hold(b))
            await keepsThePick(message) { upNext.update(UpNextTests.playing(c, left: 1)) }
        }

        // The song's own failure still ends it.
        spotify.stub("PUT", "me/player/play", .error(403, reason: "PREMIUM_REQUIRED"))
        await service.play(trackURIs: [a.playURI])
        #expect(await waitUntil { selection.selected == nil })
    }

    @Test func anotherSignInClearsThePick() async throws {
        let account = Account()
        let window = await followed(PlayService(api: StubSpotify().api, onPlaybackChanged: {}), account: account)
        defer { window.close() }
        for item in [PlayableItem.track(a), .episode(try Self.episode("e"))] {
            selection.select(item, row: row)
            account.signIn += 1
            #expect(await waitUntil { selection.selected == nil })
        }
    }

    /// A queued song outside its playlist fails there first, then plays on its own.
    @Test func aPlayThatFallsBackKeepsThePick() async {
        let spotify = StubSpotify()
        spotify.stub("PUT", "me/player/play", .error(404, message: "Not found"), .noContent)
        let service = PlayService(api: spotify.api, onPlaybackChanged: {})
        let window = await followed(service)
        defer { window.close() }

        selection.select(a, row: row)
        await QueuePlayback.context("spotify:playlist:p", startingAt: a.playURI).play(with: service)
        await window.settle()
        #expect(spotify.requests("PUT", "me/player/play").count == 2)
        #expect(selection.selected?.item == .track(a))
    }
    #endif
}
