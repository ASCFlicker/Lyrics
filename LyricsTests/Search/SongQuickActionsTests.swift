import Foundation
import Testing
@testable import Lyrics

/// Search's swipe actions on a song: queue it (from the left) and add it to Liked Songs (from
/// the right), with the toast saying how it went.
@MainActor
@Suite("Search swipe actions")
struct SongQuickActionsTests {
    let spotify = StubSpotify()

    final class PickingResolver: ActiveDeviceResolver {
        let device: String?
        init(device: String?) { self.device = device }
        func resolveNoActiveDevice(isWanted: @escaping @MainActor () -> Bool) async -> String? { device }
    }

    func makeActions(resolver: ActiveDeviceResolver? = nil) -> SongQuickActions {
        SongQuickActions(
            playService: PlayService(api: spotify.api, deviceResolver: resolver) {},
            library: LibraryStore(api: spotify.api, isDemo: false)
        )
    }

    func song(_ id: String = "tr1", uri: String? = nil) -> Track {
        Track(id: id, name: "Song", durationMs: 1000, artists: [Artist(name: "A")], album: Album(name: "Album", images: []), uri: uri)
    }

    // MARK: Queue

    @Test func queueAddsTheSongToSpotifysQueue() async throws {
        spotify.stub("POST", "me/player/queue", .noContent)
        let actions = makeActions()

        let queued = await actions.queue(song(uri: "spotify:track:tr1"))

        #expect(queued)
        let request = try #require(spotify.requests("POST", "me/player/queue").first)
        #expect(request.query["uri"] == "spotify:track:tr1")
        #expect(actions.playService.confirmation == "Added to queue")
        #expect(actions.playService.errorMessage == nil)
    }

    @Test func queueUsesTheTrackURIWhenSpotifyGaveNone() async throws {
        spotify.stub("POST", "me/player/queue", .noContent)
        let actions = makeActions()

        await actions.queue(song("abc"))

        #expect(spotify.requests.first?.query["uri"] == "spotify:track:abc")
    }

    @Test func queueWithNoDeviceSaysSo() async throws {
        spotify.stub("POST", "me/player/queue", .error(404, message: "No active device found", reason: "NO_ACTIVE_DEVICE"))
        let actions = makeActions()

        let queued = await actions.queue(song())

        #expect(!queued)
        #expect(actions.playService.errorMessage == SpotifyAPIError.noActiveDevice.errorDescription)
        #expect(actions.playService.confirmation == nil)
    }

    @Test func queueRetriesOnTheDeviceThePickerChose() async throws {
        spotify.stub(
            "POST", "me/player/queue",
            .error(404, message: "No active device found", reason: "NO_ACTIVE_DEVICE"),
            .noContent
        )
        let actions = makeActions(resolver: PickingResolver(device: "phone"))

        let queued = await actions.queue(song())

        #expect(queued)
        let requests = spotify.requests("POST", "me/player/queue")
        #expect(requests.count == 2)
        #expect(requests.last?.query["device_id"] == "phone")
        #expect(actions.playService.confirmation == "Added to queue")
    }

    @Test func queueWithoutPremiumSaysSo() async throws {
        spotify.stub("POST", "me/player/queue", .error(403, message: "Premium required", reason: "PREMIUM_REQUIRED"))
        let actions = makeActions()

        let queued = await actions.queue(song())

        #expect(!queued)
        #expect(actions.playService.errorMessage == SpotifyAPIError.premiumRequired.errorDescription)
    }

    // MARK: Like

    @Test func changingAccountsWhileCheckingALikeCannotSaveToTheNewLibrary() async {
        spotify.stub("GET", "me/library/contains", json: "[false]")
        spotify.stub("PUT", "me/library", .noContent)
        let actions = makeActions()
        await spotify.tokens.hold()
        let like = Task { await actions.like(song()) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        actions.library.clear()
        await spotify.tokens.releaseAll()
        #expect(await like.value == .failed)
        #expect(spotify.requests("PUT", "me/library").isEmpty)
        #expect(actions.playService.confirmation == nil)
    }

    @Test func changingAccountsDuringALikeDoesNotAnnounceItToTheNewAccount() async {
        let actions = makeActions()
        let track = song()
        actions.library.remember([track.playURI], saved: false)
        spotify.stub("PUT", "me/library", .noContent)
        await spotify.tokens.hold()
        let like = Task { await actions.like(track) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        actions.library.clear()
        await spotify.tokens.releaseAll()
        #expect(await like.value == .failed)
        #expect(actions.playService.confirmation == nil)
        #expect(actions.library.savedState(for: track.playURI) == nil)
    }

    @Test func likeSavesTheSongToLikedSongs() async throws {
        spotify.stub("PUT", "me/library", .noContent)
        let actions = makeActions()

        let outcome = await actions.like(song(uri: "spotify:track:tr1"))

        #expect(outcome == .added)
        let request = try #require(spotify.requests("PUT", "me/library").first)
        #expect(request.query["uris"] == "spotify:track:tr1")
        #expect(actions.playService.confirmation == SongQuickActions.addedToLikedSongs)
        #expect(actions.playService.errorMessage == nil)
    }

    @Test func likeUpdatesTheLibrarySoLikedSongsAndTheHeartFollow() async throws {
        spotify.stub("PUT", "me/library", .noContent)
        let actions = makeActions()
        let heart = LikedTracks(api: spotify.api, store: actions.library)
        #expect(actions.library.revision == 0)

        await actions.like(song(uri: "spotify:track:tr1"))

        #expect(actions.library.savedState(for: "spotify:track:tr1") == true)
        // Liked Songs reloads when the revision goes up.
        #expect(actions.library.revision == 1)
        // Now Playing's heart reads the same answer.
        #expect(heart.isSaved("spotify:track:tr1") == true)
        #expect(!heart.needsCheck("spotify:track:tr1"))
    }

    @Test func likeOfASongKnownLikedSaysSoAndStillSaves() async throws {
        // The app's answer may be stale (removed in Spotify since), and saving again is harmless.
        spotify.stub("PUT", "me/library", .noContent)
        let actions = makeActions()
        actions.library.remember(["spotify:track:tr1"], saved: true)

        let outcome = await actions.like(song(uri: "spotify:track:tr1"))

        #expect(outcome == .alreadyLiked)
        #expect(spotify.requests("PUT", "me/library").first?.query["uris"] == "spotify:track:tr1")
        #expect(actions.playService.confirmation == SongQuickActions.alreadyInLikedSongs)
        #expect(actions.library.savedState(for: "spotify:track:tr1") == true)
    }

    @Test func likeOfASongNotKnownAsksFirstSoItCanSayItWasThere() async throws {
        // The swipe came before Search's check of its songs got back, and it was liked already.
        spotify.stub("GET", "me/library/contains", json: "[true]")
        spotify.stub("PUT", "me/library", .noContent)
        let actions = makeActions()

        let outcome = await actions.like(song(uri: "spotify:track:tr1"))

        #expect(outcome == .alreadyLiked)
        #expect(actions.playService.confirmation == SongQuickActions.alreadyInLikedSongs)
        // Asked first, then saved anyway (the answer could be stale by the time it's read).
        #expect(spotify.requests.map(\.method) == ["GET", "PUT"])
        #expect(actions.library.savedState(for: "spotify:track:tr1") == true)
    }

    @Test func likeOfASongNotKnownThatWasntLikedSaysAdded() async throws {
        spotify.stub("GET", "me/library/contains", json: "[false]")
        spotify.stub("PUT", "me/library", .noContent)
        let actions = makeActions()

        #expect(await actions.like(song(uri: "spotify:track:tr1")) == .added)
        #expect(actions.playService.confirmation == SongQuickActions.addedToLikedSongs)
    }

    @Test func likeStillSavesWhenTheCheckFails() async throws {
        spotify.stub("GET", "me/library/contains", .failure(.notConnectedToInternet))
        spotify.stub("PUT", "me/library", .noContent)
        let actions = makeActions()

        #expect(await actions.like(song(uri: "spotify:track:tr1")) == .added)
        #expect(spotify.requests("PUT", "me/library").count == 1)
        #expect(actions.library.savedState(for: "spotify:track:tr1") == true)
    }

    @Test func likeWaitsForACheckAlreadyOnItsWay() async throws {
        // Search asked about the song as it showed; the swipe uses that answer instead of
        // asking again.
        spotify.stub("GET", "me/library/contains", json: "[true]")
        spotify.stub("PUT", "me/library", .noContent)
        let actions = makeActions()
        await spotify.tokens.hold()

        let check = Task { try await actions.library.refresh(["spotify:track:tr1"]) }
        while await spotify.tokens.waiting < 1 { await Task.yield() }
        let like = Task { await actions.like(song(uri: "spotify:track:tr1")) }
        for _ in 0..<20 { await Task.yield() }
        // Nothing more was sent while the check was out.
        #expect(await spotify.tokens.waiting == 1)
        await spotify.tokens.releaseAll()

        #expect(await like.value == .alreadyLiked)
        try await check.value
        #expect(spotify.requests("GET", "me/library/contains").count == 1)
        #expect(spotify.requests("PUT", "me/library").count == 1)
        #expect(actions.library.savedState(for: "spotify:track:tr1") == true)
    }

    @Test func searchChecksItsSongsButNotLocalFilesOrOtherResults() {
        let results = LibraryDemo.search("Harbour")
        let uris = SongQuickActions.urisToCheck(in: results[.track].items + results[.artist].items)
        #expect(uris == ["spotify:track:demo-tr3", "spotify:track:demo-tr4"])
        let local = SearchItem.track(song(uri: "spotify:local:Artist:Album:Song:200"))
        #expect(SongQuickActions.urisToCheck(in: [local]).isEmpty)
    }

    @Test func likeOfASongKnownNotLikedSavesIt() async throws {
        spotify.stub("PUT", "me/library", .noContent)
        let actions = makeActions()
        actions.library.remember(["spotify:track:tr1"], saved: false)

        let outcome = await actions.like(song(uri: "spotify:track:tr1"))

        #expect(outcome == .added)
        #expect(actions.library.savedState(for: "spotify:track:tr1") == true)
    }

    @Test func failedLikeShowsAnErrorAndPutsTheStateBack() async throws {
        spotify.stub("PUT", "me/library", .error(403, message: "Insufficient client scope"))
        let actions = makeActions()

        let outcome = await actions.like(song(uri: "spotify:track:tr1"))

        #expect(outcome == .failed)
        let message = try #require(actions.playService.errorMessage)
        #expect(message.hasPrefix("Couldn't add to Liked Songs."))
        #expect(message.contains("Insufficient client scope"))
        #expect(actions.playService.confirmation == nil)
        // Not known, as before, so the next swipe tries again.
        #expect(actions.library.savedState(for: "spotify:track:tr1") == nil)
        #expect(actions.library.revision == 0)
    }

    @Test func failedLikeOfASongKnownNotLikedKeepsItNotLiked() async throws {
        spotify.stub("PUT", "me/library", .failure(.notConnectedToInternet))
        let actions = makeActions()
        actions.library.remember(["spotify:track:tr1"], saved: false)

        let outcome = await actions.like(song(uri: "spotify:track:tr1"))

        #expect(outcome == .failed)
        #expect(actions.library.savedState(for: "spotify:track:tr1") == false)
        #expect(actions.playService.errorMessage?.hasPrefix("Couldn't add to Liked Songs.") == true)
    }

    @Test func likeAfterAFailureTriesAgain() async throws {
        spotify.stub("PUT", "me/library", .error(500, message: "Server error"), .noContent)
        let actions = makeActions()

        #expect(await actions.like(song(uri: "spotify:track:tr1")) == .failed)
        #expect(await actions.like(song(uri: "spotify:track:tr1")) == .added)

        #expect(spotify.requests("PUT", "me/library").count == 2)
        #expect(actions.playService.errorMessage == nil)
        #expect(actions.playService.confirmation == SongQuickActions.addedToLikedSongs)
    }

    @Test func secondLikeWhileTheFirstIsOnItsWaySendsOnce() async throws {
        spotify.stub("GET", "me/library/contains", json: "[false]")
        spotify.stub("PUT", "me/library", .noContent)
        let actions = makeActions()
        // The first swipe's check goes through; its save is held.
        await spotify.tokens.hold(after: 1)

        let first = Task { await actions.like(song(uri: "spotify:track:tr1")) }
        while await spotify.tokens.waiting == 0 { await Task.yield() }
        // The first swipe shows the song as liked straight away.
        #expect(actions.library.savedState(for: "spotify:track:tr1") == true)
        let second = await actions.like(song(uri: "spotify:track:tr1"))
        await spotify.tokens.releaseAll()

        #expect(second == .alreadyLiked)
        #expect(await first.value == .added)
        #expect(spotify.requests("PUT", "me/library").count == 1)
        #expect(!actions.library.isChanging("spotify:track:tr1"))
    }

    @Test func localFilesCantBeLiked() async throws {
        let local = song(uri: "spotify:local:Artist:Album:Song:200")
        #expect(!SongQuickActions.canLike(local))
        #expect(SongQuickActions.canLike(song()))
        let actions = makeActions()

        let outcome = await actions.like(local)

        #expect(outcome == .failed)
        #expect(spotify.requests.isEmpty)
        #expect(actions.playService.errorMessage != nil)
    }

    // MARK: Toast

    @Test func aNewConfirmationReplacesAnOlderError() async throws {
        spotify.stub("POST", "me/player/queue", .error(404, message: "No active device found", reason: "NO_ACTIVE_DEVICE"))
        spotify.stub("PUT", "me/library", .noContent)
        let actions = makeActions()

        await actions.queue(song())
        #expect(actions.playService.errorMessage != nil)
        await actions.like(song())

        // The toast shows an error before a confirmation, so the old error has to go.
        #expect(actions.playService.errorMessage == nil)
        #expect(actions.playService.confirmation == SongQuickActions.addedToLikedSongs)
    }

    @Test func aNewErrorReplacesAnOlderConfirmation() async throws {
        spotify.stub("POST", "me/player/queue", .noContent)
        spotify.stub("PUT", "me/library", .error(500, message: "Server error"))
        let actions = makeActions()

        await actions.queue(song())
        #expect(actions.playService.confirmation == "Added to queue")
        await actions.like(song())

        #expect(actions.playService.confirmation == nil)
        #expect(actions.playService.errorMessage?.hasPrefix("Couldn't add to Liked Songs.") == true)
    }

    @Test func theToastMovesBelowSearchsOpenField() {
        // On iPhone and iPad the open field moves up to where the toast shows; the results
        // start just below it.
        #if os(iOS)
        #expect(SearchView.toastClearance(isFieldActive: true, contentTop: 105) == 105)
        #else
        #expect(SearchView.toastClearance(isFieldActive: true, contentTop: 105) == nil)
        #endif
        #expect(SearchView.toastClearance(isFieldActive: false, contentTop: 105) == nil)

        // iPhone 18 Pro: status bar on top (62), field down to 105.
        #expect(ToastClearanceKey.inset(clearBelow: 105, top: 62) == 43)
        // Closed iPhone Duo: no status bar on top, and the field starts lower.
        #expect(ToastClearanceKey.inset(clearBelow: 67, top: 0) == 67)
        // Nothing to clear, or nothing below the top.
        #expect(ToastClearanceKey.inset(clearBelow: nil, top: 62) == 0)
        #expect(ToastClearanceKey.inset(clearBelow: 40, top: 62) == 0)
    }

    // MARK: Demo

    @Test func demoSearchFindsMadeUpSongsWithoutSpotify() async throws {
        let model = SearchModel(api: spotify.api, history: makeSearchHistory(), debounce: .milliseconds(1), isDemo: true)

        model.query = "paper"
        await model.waitForSearch()

        #expect(spotify.requests.isEmpty)
        let songs = try #require(model.state.value?[.track].items)
        #expect(songs.map(\.title) == ["Paper Planes"])
        #expect(songs.first?.uri == "spotify:track:demo-tr4")
        #expect(model.state.value?[.album].items.map(\.title) == ["Paper Planes"])
        #expect(model.state.value?[.track].hasMore == false)
    }

    @Test func demoSearchShowsNothingForAnUnknownWord() async throws {
        #expect(LibraryDemo.search("zzzz").isEmpty)
        #expect(LibraryDemo.search("The Testers")[.track].items.count == 3)
        #expect(LibraryDemo.search("The Testers")[.artist].items.map(\.title) == ["The Testers"])
    }

    @Test func demoLikeIsRememberedWithoutSpotify() async throws {
        let actions = SongQuickActions(
            playService: PlayService(api: spotify.api) {},
            library: LibraryStore(api: spotify.api, isDemo: true)
        )
        let song = try #require(LibraryDemo.search("Streetlights")[.track].items.first)
        guard case .track(let track) = song else {
            Issue.record("Not a song: \(song)")
            return
        }

        // The demo's own songs are its Liked Songs.
        #expect(await actions.like(track) == .alreadyLiked)
        let other = self.song(uri: "spotify:track:other")
        #expect(await actions.like(other) == .added)
        #expect(await actions.like(other) == .alreadyLiked)

        #expect(spotify.requests.isEmpty)
        #expect(actions.library.savedState(for: other.playURI) == true)
    }
}
