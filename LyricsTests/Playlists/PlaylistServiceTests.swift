import Foundation
import Testing
@testable import Lyrics

@MainActor
@Suite("Playlist service and picker")
struct PlaylistServiceTests {
    let spotify = StubSpotify()

    @Test func theUserIsFetchedOncePerSignIn() async throws {
        spotify.stub("GET", "me", json: PlaylistJSON.me)
        final class Box { var generation = 0 }
        let box = Box()
        let service = spotify.playlistService { box.generation }

        #expect(await service.currentUserID() == "me")
        #expect(await service.currentUserID() == "me")
        #expect(spotify.requests("GET", "me").count == 1)

        box.generation += 1
        #expect(await service.currentUserID() == "me")
        #expect(spotify.requests("GET", "me").count == 2)
    }

    @Test func aUserFetchFromTheSignInBeforeDoesntAnswerForTheNext() async throws {
        spotify.stub("GET", "me", json: PlaylistJSON.me)
        final class Box { var generation = 0 }
        let box = Box()
        let service = spotify.playlistService { box.generation }
        await spotify.tokens.hold()

        let before = Task { await service.currentUserID() }
        while await spotify.tokens.waiting < 1 { await Task.yield() }
        // Signed in again while it was on its way: this sign-in asks for itself.
        box.generation += 1
        let after = Task { await service.currentUserID() }
        while await spotify.tokens.waiting < 2 { await Task.yield() }
        await spotify.tokens.releaseAll()

        #expect(await before.value == nil)
        #expect(await after.value == "me")
        #expect(spotify.requests("GET", "me").count == 2)
    }

    @Test func latePlaylistResponsesArentAnnouncedToTheNextAccount() async {
        spotify.stub("POST", "me/playlists", json: PlaylistJSON.playlist(id: "new", items: nil), status: 201)
        spotify.stub("POST", "playlists/pl1/items", .json(#"{"snapshot_id":"added"}"#))
        var signIn = 0
        let service = spotify.playlistService { signIn }
        var updates: [PlaylistUpdate] = []
        let listening = service.updates.sink { updates.append($0) }
        defer { listening.cancel() }
        await spotify.tokens.hold()
        let create = Task { try await service.create(name: "Mix", description: nil, isPublic: false) }
        let add = Task { try await service.add(uris: ["spotify:track:a"], to: "pl1") }
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })

        signIn += 1
        await spotify.tokens.releaseAll()
        _ = try? await create.value
        _ = try? await add.value
        #expect(updates.isEmpty)
        #expect(service.changes.isEmpty)
        #expect(service.addedSnapshots.isEmpty)
    }

    @Test func changingAccountsDuringCredentialLookupCannotSendAnEditWithTheNewToken() async {
        spotify.stub("POST", "playlists/pl1/items", .json(#"{"snapshot_id":"added"}"#))
        var account = 0
        let service = spotify.playlistService { account }
        await spotify.tokens.hold()
        let add = Task { try await service.add(uris: ["spotify:track:a"], to: "pl1") }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        account += 1
        await spotify.tokens.switchAccount()
        await spotify.tokens.releaseAll()
        await #expect(throws: CancellationError.self) { try await add.value }
        #expect(spotify.requests("POST", "playlists/pl1/items").isEmpty)
    }

    @Test func aFailedUserFetchIsTriedAgainNextTime() async throws {
        spotify.stub("GET", "me", .error(500), .json(PlaylistJSON.me))
        let service = spotify.playlistService()

        #expect(await service.currentUserID() == nil)
        #expect(await service.currentUserID() == "me")
    }

    @Test func createTrimsTheNameAndDropsAnEmptyDescription() async throws {
        spotify.stub("POST", "me/playlists", json: PlaylistJSON.playlist(id: "new1", items: nil), status: 201)
        let service = spotify.playlistService()

        let playlist = try await service.create(name: "  Mix  ", description: "  ", isPublic: true)

        #expect(playlist.id == "new1")
        let json = try #require(spotify.requests.first?.json)
        #expect(json as NSDictionary == ["name": "Mix", "public": true] as NSDictionary)
    }

    @Test func pickerListsOnlyPlaylistsTheUserCanAddTo() async throws {
        spotify.stub("GET", "me", json: PlaylistJSON.me)
        // Page one: mine, someone else's, a collaborative one. Page two: someone else's only.
        let first = PlaylistJSON.playlistsPage([
            PlaylistJSON.simplified(id: "mine", owner: "me"),
            PlaylistJSON.simplified(id: "theirs", owner: "someone"),
            PlaylistJSON.simplified(id: "shared", owner: "friend", collaborative: true),
        ], offset: 0, next: true)
        let second = PlaylistJSON.playlistsPage([
            PlaylistJSON.simplified(id: "theirs2", owner: "someone"),
        ], offset: 3, next: false)
        spotify.stub("GET", "me/playlists", .json(first), .json(second))
        let picker = PlaylistPickerModel(service: spotify.playlistService())

        await picker.loadIfNeeded()

        #expect(picker.state.value != nil)
        #expect(picker.playlists.map(\.id) == ["mine", "shared"])
        // Kept going to fill a screen, by offset, and stopped at the last page.
        let offsets = spotify.requests("GET", "me/playlists").map { $0.query["offset"] }
        #expect(offsets == ["0", "3"])
        #expect(!picker.hasMore)
    }

    @Test func pickerSkipsRepeatedPlaylistsWithoutChangingTheOffset() async {
        spotify.stub("GET", "me", json: PlaylistJSON.me)
        let mine = PlaylistJSON.simplified(id: "mine", owner: "me")
        let shared = PlaylistJSON.simplified(id: "shared", owner: "friend", collaborative: true)
        spotify.stub("GET", "me/playlists",
                     .json(PlaylistJSON.playlistsPage([mine, mine], offset: 0, next: true)),
                     .json(PlaylistJSON.playlistsPage([mine, shared, shared], offset: 2, next: false)))
        let picker = PlaylistPickerModel(service: spotify.playlistService())
        await picker.loadIfNeeded()

        #expect(picker.playlists.map(\.id) == ["mine", "shared"])
        #expect(spotify.requests("GET", "me/playlists").map { $0.query["offset"] } == ["0", "2"])
    }

    @Test func aPickerPageThatFailsSaysSoUntilItsTriedAgain() async throws {
        spotify.stub("GET", "me", json: PlaylistJSON.me)
        let first = (0..<PlaylistPickerModel.screenful).map { PlaylistJSON.simplified(id: "mine\($0)", owner: "me") }
        spotify.stub(
            "GET", "me/playlists",
            .json(PlaylistJSON.playlistsPage(first, offset: 0, next: true)),
            .error(500),
            .json(PlaylistJSON.playlistsPage([PlaylistJSON.simplified(id: "last", owner: "me")], offset: 20, next: false))
        )
        let picker = PlaylistPickerModel(service: spotify.playlistService())
        await picker.loadIfNeeded()

        await picker.loadMore(after: 19)
        #expect(picker.loadingMoreFailed)
        #expect(picker.playlists.count == 20)

        await picker.loadMore()
        #expect(!picker.loadingMoreFailed)
        #expect(picker.playlists.last?.id == "last")
        #expect(spotify.requests("GET", "me/playlists").map { $0.query["offset"] } == ["0", "20", "20"])
    }

    /// Closed while it was filling the first screen.
    @Test func aPickerInterruptedPartwayStartsFromTheFirstPageAgain() async {
        spotify.stub("GET", "me", json: PlaylistJSON.me)
        let first = StubResponse.json(PlaylistJSON.playlistsPage([PlaylistJSON.simplified(id: "mine1", owner: "me")], offset: 0, next: true))
        spotify.stub(
            "GET", "me/playlists",
            first, .failure(.cancelled), first,
            .json(PlaylistJSON.playlistsPage([PlaylistJSON.simplified(id: "mine2", owner: "me")], offset: 1, next: false))
        )
        let picker = PlaylistPickerModel(service: spotify.playlistService())
        await picker.loadIfNeeded()
        #expect(picker.state.isIdle)

        await picker.loadIfNeeded()

        #expect(picker.playlists.map(\.id) == ["mine1", "mine2"])
        #expect(spotify.requests("GET", "me/playlists").map { $0.query["offset"] } == ["0", "1", "0", "1"])
    }

    @Test func aNewPlaylistGoesToTheTop() async throws {
        spotify.stub("GET", "me", json: PlaylistJSON.me)
        spotify.stub("GET", "me/playlists", json: PlaylistJSON.playlistsPage([PlaylistJSON.simplified(id: "mine", owner: "me")], offset: 0, next: false))
        let service = spotify.playlistService()
        let picker = PlaylistPickerModel(service: service)
        await picker.loadIfNeeded()
        let created = try JSONDecoder().decode(SimplifiedPlaylist.self, from: Data(PlaylistJSON.simplified(id: "new1", owner: "me").utf8))

        service.updates.send(.created(created))

        #expect(picker.playlists.map(\.id) == ["new1", "mine"])
    }

    @Test func pickerReportsAFailure() async throws {
        spotify.stub("GET", "me", json: PlaylistJSON.me)
        spotify.stub("GET", "me/playlists", .error(500, message: "Down"))
        let picker = PlaylistPickerModel(service: spotify.playlistService())

        await picker.loadIfNeeded()

        guard case .failed(let message) = picker.state else {
            Issue.record("Expected a failure, got \(picker.state)")
            return
        }
        #expect(message.contains("Down"))
    }

    @Test func pickerTryAgainLoadsFromTheStart() async throws {
        spotify.stub("GET", "me", json: PlaylistJSON.me)
        let page = PlaylistJSON.playlistsPage([PlaylistJSON.simplified(id: "mine", owner: "me")], offset: 0, next: false)
        spotify.stub("GET", "me/playlists", .error(500, message: "Down"), .json(page))
        let picker = PlaylistPickerModel(service: spotify.playlistService())
        await picker.loadIfNeeded()
        #expect(picker.state.failure != nil)

        await picker.reload()

        #expect(picker.state.value != nil)
        #expect(picker.playlists.map(\.id) == ["mine"])
        #expect(spotify.requests("GET", "me/playlists").map { $0.query["offset"] } == ["0", "0"])
    }

    @Test func presenterIgnoresEmptyRequests() {
        let presenter = AddToPlaylistPresenter()
        presenter.present(uris: [])
        #expect(presenter.request == nil)
        presenter.present(uris: ["spotify:track:a"])
        #expect(presenter.request?.uris == ["spotify:track:a"])
    }

    @Test func pickerDoesntPassOffNotKnowingTheUserAsHavingNoPlaylists() async throws {
        spotify.stub("GET", "me", .error(500), .json(PlaylistJSON.me))
        let page = PlaylistJSON.playlistsPage([PlaylistJSON.simplified(id: "mine", owner: "me")], offset: 0, next: false)
        spotify.stub("GET", "me/playlists", json: page)
        let picker = PlaylistPickerModel(service: spotify.playlistService())

        await picker.loadIfNeeded()
        #expect(picker.state.failure == PlaylistPickerModel.unknownUserMessage)

        await picker.reload()
        #expect(picker.state.value != nil)
        #expect(picker.playlists.map(\.id) == ["mine"])
    }

    @Test func aPickerOpenedByThePreviousUserCannotListTheNextAccountsPlaylists() async {
        spotify.stub("GET", "me", json: PlaylistJSON.me)
        var account: Int? = 0
        let service = spotify.playlistService { account }
        let picker = PlaylistPickerModel(service: service)
        await spotify.tokens.hold()
        let loading = Task { await picker.loadIfNeeded() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        account = nil
        service.reset()
        await spotify.tokens.releaseAll()
        await loading.value
        #expect(picker.state.isIdle)
        #expect(!picker.isCurrentSignIn)
        #expect(spotify.requests("GET", "me/playlists").isEmpty)
    }

    @Test func aPickerClosedBeforeTheUserIsKnownStartsOver() async throws {
        spotify.stub("GET", "me", .error(500))
        let picker = PlaylistPickerModel(service: spotify.playlistService())
        await spotify.tokens.hold()

        let loading = Task { await picker.loadIfNeeded() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        loading.cancel()
        await spotify.tokens.releaseAll()
        await loading.value

        #expect(picker.state.isIdle)
    }

    @Test func createdPlaylistsAreAnnouncedForTheLibrary() async throws {
        spotify.stub("POST", "me/playlists", .json(PlaylistJSON.playlist(id: "new1", items: nil), status: 201), .error(500))
        let service = spotify.playlistService()
        var updates: [PlaylistUpdate] = []
        let listening = service.updates.sink { updates.append($0) }
        defer { listening.cancel() }

        let playlist = try await service.create(name: "Mix", description: nil, isPublic: false)
        _ = try? await service.create(name: "Refused", description: nil, isPublic: false)

        #expect(updates == [.created(playlist)])
    }

    @Test func aCreateCancelledWithItsFormGivesNoPlaylistToActOn() async throws {
        spotify.stub("POST", "me/playlists", json: PlaylistJSON.playlist(id: "new1", items: nil), status: 201)
        let service = spotify.playlistService()
        var updates = 0
        let listening = service.updates.sink { _ in updates += 1 }
        defer { listening.cancel() }
        PlaylistDetailsForm.lastError = nil
        await spotify.tokens.hold()

        let creating = Task { await PlaylistDetailsForm.create(name: "Mix", description: "", isPublic: false, service: service) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        creating.cancel()
        await spotify.tokens.releaseAll()
        #expect(await creating.value == nil)
        // But Spotify has it, so the Library shows it.
        #expect(updates == 1)
        // Cancelling isn't a failure to show the next time the form opens.
        #expect(PlaylistDetailsForm.lastError == nil)

        // Not cancelled, it gives the playlist, or says why there's none.
        #expect(await PlaylistDetailsForm.create(name: "Mix", description: "", isPublic: false, service: service)?.id == "new1")
        spotify.stub("POST", "me/playlists", .error(500, message: "Nope"))
        #expect(await PlaylistDetailsForm.create(name: "Mix", description: "", isPublic: false, service: service) == nil)
        #expect(PlaylistDetailsForm.lastError?.contains("Nope") == true)
        PlaylistDetailsForm.lastError = nil
    }

    // MARK: Demo

    @Test func theDemoMakesUpPlaylistsWithoutSpotify() async throws {
        let service = PlaylistService(api: spotify.api, signInGeneration: { 0 }, isDemo: true)

        // A name that would break JSON put together by hand.
        let made = try await service.create(name: #" My "Mix" "#, description: "Songs I <3 -> for driving", isPublic: true)
        try await service.add(uris: ["spotify:track:demo-tr1"], to: made.id)

        #expect(await service.currentUserID() == LibraryDemo.userID)
        #expect(service.changes[made.id] == 1)
        #expect(made.name == #"My "Mix""#)
        #expect(made.plainDescription == "Songs I <3 -> for driving")
        #expect(made.isOwned(byUserID: LibraryDemo.userID))
        // The Library lists it, and its page opens.
        #expect(LibraryDemo.playlists?.items.contains(made) == true)
        let page = PlaylistPageModel(id: made.id, service: service, playService: PlayService(api: spotify.api) {}, isDemo: true)
        await page.loadIfNeeded()
        #expect(page.state == .loaded(.visible))
        #expect(page.playlist == made)
        #expect(page.entries.isEmpty)
        #expect(spotify.requests.isEmpty)
    }

    @Test func theDemosPickerListsTheDemosPlaylists() async throws {
        let service = PlaylistService(api: spotify.api, signInGeneration: { 0 }, isDemo: true)
        let picker = PlaylistPickerModel(service: service)

        await picker.loadIfNeeded()

        #expect(picker.state.value != nil)
        #expect(picker.playlists.contains { $0.id == "demo-pl1" })
        // "A Friend"'s can't be added to.
        #expect(!picker.playlists.contains { $0.id == "demo-pl3" })
        #expect(!picker.hasMore)
        #expect(spotify.requests.isEmpty)
    }
}
