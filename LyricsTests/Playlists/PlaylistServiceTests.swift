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

        #expect(await before.value == "me")
        #expect(await after.value == "me")
        #expect(spotify.requests("GET", "me").count == 2)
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

    @Test func aNewPlaylistGoesToTheTop() async throws {
        spotify.stub("GET", "me", json: PlaylistJSON.me)
        spotify.stub("GET", "me/playlists", json: PlaylistJSON.playlistsPage([PlaylistJSON.simplified(id: "mine", owner: "me")], offset: 0, next: false))
        let picker = PlaylistPickerModel(service: spotify.playlistService())
        await picker.loadIfNeeded()
        let created = try JSONDecoder().decode(SimplifiedPlaylist.self, from: Data(PlaylistJSON.simplified(id: "new1", owner: "me").utf8))

        picker.insert(created)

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
}
