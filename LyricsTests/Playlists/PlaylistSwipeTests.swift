import Foundation
import Testing
@testable import Lyrics

/// Swiping songs in a playlist (and in Liked Songs) as in Search: from the left to add them to
/// the queue, from the right to add them to Liked Songs, with Remove beside Like.
@MainActor
@Suite("Playlist swipe actions")
struct PlaylistSwipeTests {
    let spotify = StubSpotify()

    func song(_ id: String = "tr1", uri: String? = nil) -> Track {
        Track(id: id, name: "Song", durationMs: 1000, artists: [Artist(name: "A")], album: Album(name: "Album", images: []), uri: uri ?? "spotify:track:\(id)")
    }

    func entry(_ json: String) throws -> PlaylistItem {
        try JSONDecoder().decode(PlaylistItem.self, from: Data(json.utf8))
    }

    // MARK: Which swipes a row offers

    @Test func aSongInAPlaylistQueuesFromTheLeftAndLikesThenRemovesFromTheRight() throws {
        let item = try entry(#"{"is_local": false, "item": \#(PlaylistJSON.track("tr1"))}"#)

        let swipes = RowSwipes.playlistEntry(item, canEditSongs: true)

        #expect(swipes.leading == [.queue])
        // Like sits at the edge, as in Search; Remove comes after it.
        #expect(swipes.trailing == [.like, .remove])
        // A long swipe from the right likes, as in Search.
        #expect(swipes.allowsFullTrailingSwipe)
    }

    @Test func aSongThatCantBeRemovedStillQueuesAndLikes() throws {
        let item = try entry(#"{"is_local": false, "item": \#(PlaylistJSON.track("tr1"))}"#)

        let swipes = RowSwipes.playlistEntry(item, canEditSongs: false)

        #expect(swipes.leading == [.queue])
        #expect(swipes.trailing == [.like])
        #expect(swipes.allowsFullTrailingSwipe)
    }

    @Test func aLocalFileOffersNoSwipes() throws {
        // Spotify's queue takes only song and episode URIs, and the Web API can't like or
        // remove a local file.
        let item = try entry(#"{"is_local": true, "item": {"id": null, "name": "Demo", "duration_ms": 1000, "uri": "spotify:local:Me:Memos:Demo:1", "artists": [], "album": {"name": "", "images": []}}}"#)

        #expect(RowSwipes.playlistEntry(item, canEditSongs: true) == RowSwipes())
        #expect(RowSwipes.song(song("local", uri: "spotify:local:Me:Memos:Demo:1")) == RowSwipes())
    }

    @Test func theMenuOffersTheQueueOnlyForSongsSpotifyHas() {
        #expect(TrackRow.offersQueue(song()))
        #expect(!TrackRow.offersQueue(song("local", uri: "spotify:local:Me:Memos:Demo:1")))
    }

    @Test func inEditModeTheRightEdgeKeepsOnlyRemove() throws {
        // Tapping a row's red (−) button in Edit mode opens its right edge, whose edge button
        // is where Delete sits in other lists: it mustn't like the song instead.
        let item = try entry(#"{"is_local": false, "item": \#(PlaylistJSON.track("tr1"))}"#)

        let editing = RowSwipes.playlistEntry(item, canEditSongs: true).whileEditing(.on)

        #expect(editing.trailing == [.remove])
        #expect(editing.leading == [.queue])
        // And a long swipe from the right doesn't remove either.
        #expect(!editing.allowsFullTrailingSwipe)
    }

    @Test func outsideEditModeTheSwipesStayAsTheyAre() throws {
        let item = try entry(#"{"is_local": false, "item": \#(PlaylistJSON.track("tr1"))}"#)
        let swipes = RowSwipes.playlistEntry(item, canEditSongs: true)

        #expect(swipes.whileEditing(.off) == swipes)
    }

    @Test func anOrdinarySwipeKeepsLikeEvenInTheTemporaryEditMode() throws {
        // SwiftUI may switch a list to its temporary edit mode while a swipe lasts; that isn't
        // the Edit button, so a long swipe from the right still likes the song.
        let item = try entry(#"{"is_local": false, "item": \#(PlaylistJSON.track("tr1"))}"#)
        let swipes = RowSwipes.playlistEntry(item, canEditSongs: true)

        let swiping = swipes.whileEditing(.transient)

        #expect(swiping == swipes)
        #expect(swiping.trailing.contains(.like))
        #expect(swiping.allowsFullTrailingSwipe)
    }

    @Test func anEpisodeQueuesAndRemovesButNeverByALongSwipe() throws {
        let item = try entry(#"{"is_local": false, "item": {"type": "episode", "id": "ep1", "uri": "spotify:episode:ep1", "name": "Episode", "duration_ms": 1000, "images": []}}"#)

        let editable = RowSwipes.playlistEntry(item, canEditSongs: true)
        #expect(editable.leading == [.queue])
        // Episodes don't go in Liked Songs.
        #expect(editable.trailing == [.remove])
        // A long swipe from the right likes songs; on an episode it mustn't remove instead.
        #expect(!editable.allowsFullTrailingSwipe)

        let readOnly = RowSwipes.playlistEntry(item, canEditSongs: false)
        #expect(readOnly.leading == [.queue])
        #expect(readOnly.trailing.isEmpty)
    }

    @Test func aSongSpotifyNoLongerHasOffersNothing() throws {
        let item = try entry(#"{"is_local": false, "item": null}"#)

        #expect(RowSwipes.playlistEntry(item, canEditSongs: true) == RowSwipes())
    }

    @Test func likedSongsOnlyQueues() {
        // Every song in Liked Songs is liked already.
        let swipes = RowSwipes.song(song(), offersLike: false)

        #expect(swipes.leading == [.queue])
        #expect(swipes.trailing.isEmpty)
    }

    @Test func searchsSongsQueueAndLike() {
        let swipes = RowSwipes.song(song())

        #expect(swipes == RowSwipes(leading: [.queue], trailing: [.like]))
        #expect(swipes.allowsFullTrailingSwipe)
    }

    // MARK: Queueing an episode

    @Test func queueingAnEpisodeSendsItsURI() async throws {
        spotify.stub("POST", "me/player/queue", .noContent)
        let actions = SongQuickActions(
            playService: PlayService(api: spotify.api) {},
            library: LibraryStore(api: spotify.api, isDemo: false)
        )

        let queued = await actions.queue(uri: "spotify:episode:ep1")

        #expect(queued)
        #expect(spotify.requests("POST", "me/player/queue").first?.query["uri"] == "spotify:episode:ep1")
        #expect(actions.playService.confirmation == "Added to queue")
    }

    // MARK: Asking which songs are liked as rows show

    func makeBatcher(delay: Duration = .seconds(60)) -> (LikeCheckBatcher, LibraryStore) {
        let store = LibraryStore(api: spotify.api, isDemo: false)
        return (LikeCheckBatcher(library: store, delay: delay), store)
    }

    /// Answers each check from its own URIs: songs whose ID ends in an even digit are liked.
    func stubEvenSongsLiked() {
        spotify.stub("GET", "me/library/contains") { request in
            let uris = request.query["uris"]?.split(separator: ",") ?? []
            let answers = uris.map { uri in uri.last.flatMap { Int(String($0)) }.map { $0 % 2 == 0 } ?? false }
            return .json("[" + answers.map { $0 ? "true" : "false" }.joined(separator: ",") + "]")
        }
    }

    @Test func rowsShowingTogetherAreAskedAboutInOneRequest() async throws {
        stubEvenSongsLiked()
        let (batcher, store) = makeBatcher()
        store.remember(["spotify:track:known"], saved: true)

        batcher.rowAppeared(song("s1"))
        batcher.rowAppeared(song("s2"))
        batcher.rowAppeared(song("s1"))
        batcher.rowAppeared(song("known"))
        batcher.rowAppeared(song("local", uri: "spotify:local:Me:Memos:Demo:1"))
        batcher.rowAppeared(song("s3"))

        // Nothing goes out until the delay is up.
        #expect(spotify.requests.isEmpty)
        // Each song once; not the one already known, nor the local file.
        #expect(batcher.waiting == ["spotify:track:s1", "spotify:track:s2", "spotify:track:s3"])

        await batcher.send()

        let requests = spotify.requests("GET", "me/library/contains")
        #expect(requests.count == 1)
        #expect(requests.first?.query["uris"] == "spotify:track:s1,spotify:track:s2,spotify:track:s3")
        #expect(store.savedState(for: "spotify:track:s1") == false)
        #expect(store.savedState(for: "spotify:track:s2") == true)
        #expect(batcher.waiting.isEmpty)
    }

    @Test func theQuestionGoesOutOnItsOwnOnceTheDelayIsUp() async throws {
        stubEvenSongsLiked()
        let (batcher, store) = makeBatcher(delay: .milliseconds(20))

        batcher.rowAppeared(song("s2"))
        batcher.rowAppeared(song("s4"))

        let deadline = ContinuousClock.now + .seconds(5)
        while store.savedState(for: "spotify:track:s4") == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(store.savedState(for: "spotify:track:s2") == true)
        #expect(store.savedState(for: "spotify:track:s4") == true)
        #expect(spotify.requests("GET", "me/library/contains").count == 1)
    }

    @Test func songsAskedAboutArentAskedAgainWhenTheyShowAgain() async throws {
        stubEvenSongsLiked()
        let (batcher, _) = makeBatcher()

        batcher.rowAppeared(song("s1"))
        await batcher.send()
        // Scrolled away and back.
        batcher.rowAppeared(song("s1"))
        batcher.rowAppeared(song("s5"))
        await batcher.send()

        let asked = spotify.requests("GET", "me/library/contains").map { $0.query["uris"] }
        #expect(asked == ["spotify:track:s1", "spotify:track:s5"])
    }

    @Test func aLongScreenfulGoesFortyPerRequest() async throws {
        stubEvenSongsLiked()
        let (batcher, store) = makeBatcher()

        for index in 0..<45 { batcher.rowAppeared(song("s\(index)")) }
        await batcher.send()

        let sizes = spotify.requests("GET", "me/library/contains").compactMap { $0.query["uris"]?.split(separator: ",").count }
        #expect(sizes.sorted() == [5, 40])
        #expect(store.savedState(for: "spotify:track:s44") == true)
    }

    @Test func aFailedCheckLeavesTheSongsUnknownSoTheyreAskedAgain() async throws {
        spotify.stub("GET", "me/library/contains", .error(500, message: "Server error"), .json("[true]"))
        let (batcher, store) = makeBatcher()

        batcher.rowAppeared(song("s2"))
        await batcher.send()
        #expect(store.savedState(for: "spotify:track:s2") == nil)
        // Let the store let go of the failed check.
        for _ in 0..<10 { await Task.yield() }

        batcher.rowAppeared(song("s2"))
        #expect(batcher.waiting == ["spotify:track:s2"])
        await batcher.send()
        #expect(store.savedState(for: "spotify:track:s2") == true)
    }

    @Test func aRowAsksAboutTheSongsNearItToo() async throws {
        stubEvenSongsLiked()
        let (batcher, store) = makeBatcher()
        store.remember(["spotify:track:s2"], saved: true)

        batcher.rowAppeared(song("s0"), nearby: (1...5).map { song("s\($0)") })

        // Not the one already known.
        #expect(batcher.waiting == ["spotify:track:s0", "spotify:track:s1", "spotify:track:s3", "spotify:track:s4", "spotify:track:s5"])
        // A row whose song is on its way doesn't ask about the songs near it again.
        batcher.rowAppeared(song("s1"), nearby: [song("s6")])
        #expect(batcher.waiting.count == 5)
    }

    @Test func aRowTakesUpToFortyUnknownSongsAlong() async throws {
        let (batcher, store) = makeBatcher()
        let nearby = (1...60).map { song("s\($0)") }
        // Known songs don't use up the request: the next unknown ones take their place.
        store.remember((1...10).map { "spotify:track:s\($0)" }, saved: false)

        batcher.rowAppeared(song("s0"), nearby: nearby)

        #expect(batcher.waiting.count == LikeCheckBatcher.lookahead)
        #expect(batcher.waiting.first == "spotify:track:s0")
        #expect(batcher.waiting.last == "spotify:track:s49")
    }

    @Test func songsAroundARowComeAfterItFirstThenBeforeIt() {
        let songs: [Track?] = (0..<100).map { $0 == 52 ? nil : song("s\($0)") }

        let around = LikeCheckBatcher.songs(around: 50, count: songs.count) { songs[$0] }

        // 51...89 after it (less the row without a song), then 49 down to 11 before it.
        let expected = ([51] + Array(53...89) + Array((11...49).reversed())).map { "s\($0)" }
        #expect(around.map(\.id) == expected)
        #expect(LikeCheckBatcher.songs(around: 0, count: 3) { songs[$0] }.map(\.id) == ["s1", "s2"])
        #expect(LikeCheckBatcher.songs(around: 2, count: 3) { songs[$0] }.map(\.id) == ["s1", "s0"])
        #expect(LikeCheckBatcher.songs(around: 0, count: 1) { songs[$0] }.isEmpty)
        // A row the list no longer has (removed as it showed) asks about nothing more.
        #expect(LikeCheckBatcher.songs(around: 5, count: 3) { songs[$0] }.isEmpty)
    }

    /// Shows rows `order` one at a time, as a slow scroll does, each row's check going out on
    /// its own, and returns how many songs each request asked about.
    func scroll(_ batcher: LikeCheckBatcher, over songs: [Track], rows order: some Sequence<Int>, loaded: (Int) -> Int = { _ in .max }) async -> [Int] {
        for index in order {
            let count = min(songs.count, loaded(index))
            batcher.rowAppeared(songs[index], nearby: LikeCheckBatcher.songs(around: index, count: count) { songs[$0] })
            await batcher.send()
        }
        return spotify.requests("GET", "me/library/contains").compactMap { $0.query["uris"]?.split(separator: ",").count }
    }

    @Test func scrollingSlowlySendsAboutOneRequestPerFortySongs() async throws {
        stubEvenSongsLiked()
        let (batcher, _) = makeBatcher()
        let songs = (0..<100).map { song("s\($0)") }

        #expect(await scroll(batcher, over: songs, rows: songs.indices) == [40, 40, 20])
    }

    @Test func scrollingBackUpAsksFortyAtATimeToo() async throws {
        // Scrolled down a long playlist: the cache has let go of the songs at the top, and
        // still knows the ones just below where scrolling back up starts.
        stubEvenSongsLiked()
        let (batcher, store) = makeBatcher()
        let songs = (0..<100).map { song("s\($0)") }
        store.remember((60..<100).map { "spotify:track:s\($0)" }, saved: false)

        #expect(await scroll(batcher, over: songs, rows: songs.indices.reversed()) == [40, 20])
        #expect(store.savedState(for: "spotify:track:s0") == true)
    }

    @Test func aFailedCheckIsAskedAgainInOneRequestWhenScrolledBackOver() async throws {
        spotify.stub("GET", "me/library/contains", .error(500, message: "Server error"), .json("[" + Array(repeating: "true", count: 40).joined(separator: ",") + "]"))
        let (batcher, store) = makeBatcher()
        let songs = (0..<40).map { song("s\($0)") }

        _ = await scroll(batcher, over: songs, rows: [0])
        #expect(store.savedState(for: "spotify:track:s0") == nil)
        // Let the store let go of the failed check.
        for _ in 0..<10 { await Task.yield() }

        let sizes = await scroll(batcher, over: songs, rows: songs.indices.reversed())

        #expect(sizes == [40, 40])
        #expect(store.savedState(for: "spotify:track:s0") == true)
    }

    @Test func scrollingThroughPagesSendsAShortRequestWherePagesEnd() async throws {
        // Only loaded songs can be asked about. Pages of 50 load when the row 5 from the end
        // shows (`PlaylistPageModel.loadMore`), so the last 10 of each page go on their own.
        stubEvenSongsLiked()
        let (batcher, _) = makeBatcher()
        let songs = (0..<100).map { song("s\($0)") }

        let sizes = await scroll(batcher, over: songs, rows: songs.indices) { index in index < 45 ? 50 : 100 }

        #expect(sizes == [40, 10, 40, 10])
    }

    @Test func aRowDoesntAskAgainWhileItsQuestionIsOut() async throws {
        stubEvenSongsLiked()
        let (batcher, store) = makeBatcher()
        await spotify.tokens.hold()

        batcher.rowAppeared(song("s1"), nearby: [song("s2")])
        let first = Task { await batcher.send() }
        #expect(await waitUntil { await spotify.tokens.waiting >= 1 })
        // Scrolled away and back before the answer came.
        batcher.rowAppeared(song("s2"), nearby: [song("s3")])
        #expect(batcher.waiting.isEmpty)
        await spotify.tokens.releaseAll()
        await first.value

        #expect(spotify.requests("GET", "me/library/contains").count == 1)
        #expect(store.savedState(for: "spotify:track:s2") == true)
    }

    @Test func aSwipeSeesTheBatchsAnswer() async throws {
        // The row asked as it showed; a like then says "Already in Liked Songs" without
        // asking again.
        stubEvenSongsLiked()
        spotify.stub("PUT", "me/library", .noContent)
        let (batcher, store) = makeBatcher()
        let actions = SongQuickActions(playService: PlayService(api: spotify.api) {}, library: store)

        batcher.rowAppeared(song("s2"))
        await batcher.send()
        let outcome = await actions.like(song("s2"))

        #expect(outcome == .alreadyLiked)
        #expect(spotify.requests("GET", "me/library/contains").count == 1)
        #expect(actions.playService.confirmation == SongQuickActions.alreadyInLikedSongs)
    }

    // MARK: Demo playlist

    func demoPage(_ id: String) -> PlaylistPageModel {
        PlaylistPageModel(
            id: id,
            service: spotify.playlistService(),
            playService: PlayService(api: spotify.api, onPlaybackChanged: {}),
            isDemo: true
        )
    }

    @Test func demoPlaylistHasEveryKindOfRowWithoutSpotify() async throws {
        let model = demoPage("demo-pl1")

        await model.reload()

        #expect(spotify.requests.isEmpty)
        #expect(model.playlist?.name == "Road Trip")
        #expect(model.canEditSongs)
        #expect(!model.hasMore)
        let swipes = model.entries.map { RowSwipes.playlistEntry($0.item, canEditSongs: model.canEditSongs) }
        #expect(swipes.count == 11)
        // Songs, then an episode, a local file and a song Spotify no longer has.
        #expect(swipes[0] == RowSwipes(leading: [.queue], trailing: [.like, .remove]))
        #expect(swipes[6] == RowSwipes(leading: [.queue], trailing: [.remove]))
        #expect(swipes[7] == RowSwipes())
        #expect(swipes[8] == RowSwipes())
        #expect(swipes[10] == RowSwipes(leading: [.queue], trailing: [.like, .remove]))
    }

    @Test func demoPlaylistEditsArentSentToSpotify() async throws {
        let model = demoPage("demo-pl1")
        await model.reload()
        let second = model.entries[1].id

        model.remove(at: [0])
        model.move(from: [0], to: 2)
        await model.finishEdits()

        #expect(spotify.requests.isEmpty)
        #expect(model.editError == nil)
        #expect(model.entries.count == 10)
        #expect(model.entries[1].id == second)
        #expect(model.total == 10)
    }

    @Test func demoPlaylistDetailsArentSentToSpotify() async throws {
        let model = demoPage("demo-pl1")
        await model.reload()
        #expect(model.canEditDetails)

        let saved = await model.updateDetails(name: "Long Drive", description: "", isPublic: true)

        #expect(saved)
        #expect(spotify.requests.isEmpty)
        #expect(model.playlist?.name == "Long Drive")
        #expect(model.playlist?.isPublic == true)
    }

    @Test func aFriendsDemoPlaylistComesWithoutSongs() async throws {
        let model = demoPage("demo-pl3")

        await model.reload()

        #expect(spotify.requests.isEmpty)
        #expect(model.state.value == .hiddenBySpotify)
        #expect(!model.canEditSongs)
        #expect(model.total == 23)
    }
}
