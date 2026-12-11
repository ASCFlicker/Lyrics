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

    @Test func aLocalFileQueuesButCantBeLikedOrRemoved() throws {
        let item = try entry(#"{"is_local": true, "item": {"id": null, "name": "Demo", "duration_ms": 1000, "uri": "spotify:local:Me:Memos:Demo:1", "artists": [], "album": {"name": "", "images": []}}}"#)

        let swipes = RowSwipes.playlistEntry(item, canEditSongs: true)

        #expect(swipes.leading == [.queue])
        #expect(swipes.trailing.isEmpty)
        #expect(!swipes.allowsFullTrailingSwipe)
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

    @Test func aRowAsksAboutTheSongsAfterItToo() async throws {
        stubEvenSongsLiked()
        let (batcher, store) = makeBatcher()
        store.remember(["spotify:track:s2"], saved: true)

        batcher.rowAppeared(song("s0"), followedBy: (1...5).map { song("s\($0)") })

        // Not the one already known.
        #expect(batcher.waiting == ["spotify:track:s0", "spotify:track:s1", "spotify:track:s3", "spotify:track:s4", "spotify:track:s5"])
        // A row whose song is on its way doesn't ask about the songs after it again.
        batcher.rowAppeared(song("s1"), followedBy: [song("s6")])
        #expect(batcher.waiting.count == 5)
    }

    @Test func scrollingSlowlySendsAboutOneRequestPerFortySongs() async throws {
        // The rows show one at a time, each long enough for its batch to go out alone.
        stubEvenSongsLiked()
        let (batcher, _) = makeBatcher()
        let songs = (0..<100).map { song("s\($0)") }

        for index in songs.indices {
            batcher.rowAppeared(songs[index], followedBy: Array(songs[(index + 1)...].prefix(LikeCheckBatcher.lookahead)))
            await batcher.send()
        }

        let sizes = spotify.requests("GET", "me/library/contains").map { $0.query["uris"]?.split(separator: ",").count }
        #expect(sizes == [40, 40, 20])
    }

    @Test func aRowDoesntAskAgainWhileItsQuestionIsOut() async throws {
        stubEvenSongsLiked()
        let (batcher, store) = makeBatcher()
        await spotify.tokens.hold()

        batcher.rowAppeared(song("s1"), followedBy: [song("s2")])
        let first = Task { await batcher.send() }
        while await spotify.tokens.waiting < 1 { await Task.yield() }
        // Scrolled away and back before the answer came.
        batcher.rowAppeared(song("s2"), followedBy: [song("s3")])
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
        #expect(swipes[7] == RowSwipes(leading: [.queue], trailing: []))
        #expect(swipes[8] == RowSwipes())
        #expect(swipes[10] == RowSwipes(leading: [.queue], trailing: [.like, .remove]))
    }

    @Test func demoPlaylistEditsStayOnTheDevice() async throws {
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

    @Test func demoPlaylistDetailsStayOnTheDevice() async throws {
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
